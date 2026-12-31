//! Private worker mode of Editz. Credentials stay in this process and the
//! desktop keyring. Only framed messages pass between it and the editor.
const std = @import("std");
const linux = std.os.linux;
const Value = std.json.Value;
const Str = []const u8;
const get = @import("../lsp/positions.zig").get;
const str = @import("../lsp/positions.zig").str;
const arr = @import("../lsp/positions.zig").arr;
const int = @import("../lsp/positions.zig").int;
const version = "1.33.0";
const secret = [_]Str{ "application", "editz", "service", "https://zed.dev" };
const tool = "/usr/bin/secret-tool";
const ssl = "/usr/bin/openssl";
var io: std.Io = undefined;
// Each RPC owns one temporary arena. Persistent state uses fixed bounds.
var al: std.mem.Allocator = undefined;

fn fmt(comptime f: Str, args: anytype) !Str {
    return std.fmt.allocPrint(al, f, args);
}
fn json(v: anytype) !Str {
    return std.json.Stringify.valueAlloc(al, v, .{});
}
fn parse(s: Str) !Value {
    return std.json.parseFromSliceLeaky(Value, al, s, .{});
}
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
fn yes(v: ?Value) bool {
    return if (v) |x| x == .bool and x.bool else false;
}
fn now() i64 {
    return @intCast(@divFloor(std.Io.Clock.awake.now(io).nanoseconds, std.time.ns_per_ms));
}

fn write(fd: i32, bytes: Str) !void {
    var s = bytes;
    while (s.len > 0) {
        const n = linux.write(fd, s.ptr, s.len);
        if (linux.errno(n) == .INTR) continue;
        if (n == 0 or n > s.len) return error.WriteFailed;
        s = s[n..];
    }
}
fn memory(data: Str) !i32 {
    const fd = linux.memfd_create("editz", 0);
    if (linux.errno(fd) != .SUCCESS) return error.NoFile;
    const f: i32 = @intCast(fd);
    errdefer _ = linux.close(f);
    try write(f, data);
    if (linux.lseek(f, 0, 0) != 0) return error.NoFile;
    return f;
}
fn file(fd: i32) std.Io.File {
    return .{ .handle = fd, .flags = .{ .nonblocking = false } };
}
fn run(args: []const Str, input: Str) !Str {
    const src = try memory(input);
    defer _ = linux.close(src);
    var child = try std.process.spawn(io, .{ .argv = args, .stdin = .{ .file = file(src) }, .stdout = .pipe, .stderr = .ignore });
    defer child.kill(io);
    var result: std.ArrayList(u8) = .empty;
    var buf: [8192]u8 = undefined;
    while (true) {
        const n = child.stdout.?.readStreaming(io, &.{&buf}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) break;
        if (result.items.len + n > 2 << 20) return error.OversizedResponse;
        try result.appendSlice(al, buf[0..n]);
    }
    const term = try child.wait(io);
    if (!term.success()) {
        if (term == .exited and term.exited == 28) return error.Timeout;
        return error.ToolFailed;
    }
    return result.items;
}

const Header = struct {
    status: usize,
    headers: Str,
    body: Str,
    fn field(h: Header, name: Str) ?Str {
        var lines = std.mem.splitScalar(u8, h.headers, '\n');
        while (lines.next()) |line| {
            const key = std.mem.sliceTo(line, ':');
            if (key.len < line.len and std.ascii.eqlIgnoreCase(key, name)) return std.mem.trim(u8, line[key.len + 1 ..], " \r\t");
        }
        return null;
    }
    fn check(h: Header) !void {
        switch (h.status) {
            200...299 => {},
            401 => return error.Unauthorized,
            408 => return error.Timeout,
            429 => return error.PredictionLimit,
            else => return error.ServerError,
        }
    }
};
fn request(path: Str, auth: Str, body: ?Str, extra: Str) !Header {
    if (std.mem.findAny(u8, auth, "\r\n") != null) return error.InvalidCredentials;
    // Inherit only anonymous memory files. Keep tokens and code out of argv.
    const headers = try memory(try fmt("Authorization: {s}\nContent-Type: application/json\nX-Zed-Version: {s}\n{s}", .{ auth, version, extra }));
    defer _ = linux.close(headers);
    const base = [_]Str{ "/usr/bin/curl", "-q", "-s", "--max-time", "8", "--max-filesize", "1048576", "--suppress-connect-headers", "-i", "-H", try fmt("@/proc/self/fd/{d}", .{headers}), try fmt("https://cloud.zed.dev{s}", .{path}) };
    const raw = if (body) |data| try run(&(base ++ [_]Str{ "--data-binary", "@-" }), data) else try run(&base, "");
    var rest = raw;
    while (true) {
        const i = std.mem.find(u8, rest, "\r\n\r\n") orelse return error.BadResponse;
        var words = std.mem.tokenizeScalar(u8, rest[0..i], ' ');
        _ = words.next();
        const status = try std.fmt.parseInt(usize, std.mem.sliceTo(words.next() orelse return error.BadResponse, '\r'), 10);
        const h: Header = .{ .status = status, .headers = rest[0..i], .body = rest[i + 4 ..] };
        if (status >= 200) return h;
        rest = h.body;
    }
}

const Client = struct {
    auth_buf: [4096]u8 = undefined,
    auth: Str = "",
    org_buf: [256]u8 = undefined,
    org: Str = "",
    token_buf: [16384]u8 = undefined,
    token: Str = "",
    status_buf: [128]u8 = undefined,
    status: Str = "Sign in to Zed",
    ready: bool = false,
    session_only: bool = false,

    fn setAuth(c: *Client, id: Str, token: Str) !void {
        _ = try std.fmt.parseInt(u64, id, 10);
        if (token.len == 0 or std.mem.findAny(u8, token, "\r\n") != null) return error.InvalidCredentials;
        c.auth = try std.fmt.bufPrint(&c.auth_buf, "{s} {s}", .{ id, token });
    }
    fn usage(c: *Client, used: i64, limit: Str) !void {
        if (eq(limit, "unlimited")) {
            c.status = "Unlimited predictions";
            return;
        }
        const n = try std.fmt.parseInt(u64, limit, 10);
        c.status = try std.fmt.bufPrint(&c.status_buf, "{d} of {d} predictions used", .{ used, n });
    }
    fn account(c: *Client, data: Value) !void {
        const plan = get(data, "plan");
        const orgs = arr(get(data, "organizations"));
        const selected = str(get(data, "default_organization_id")) orelse "";
        if (orgs.len == 0) {
            c.status = "No Zed organization";
            return;
        }
        var org = orgs[0];
        for (orgs) |o| if (eq(str(get(o, "id")) orelse "", selected)) {
            org = o;
            break;
        };
        c.org = try std.fmt.bufPrint(&c.org_buf, "{s}", .{str(get(org, "id")) orelse return error.BadResponse});
        const config = get(get(data, "configuration_by_organization"), c.org);
        const sub = str(get(get(data, "plans_by_organization"), c.org));
        const paid = for ([_]Str{ "zed_pro", "zed_pro_trial", "zed_business", "zed_vip", "zed_student", "zed_trial", "zed_pay_as_you_go" }) |name| {
            if (eq(name, sub orelse "")) break true;
        } else false;
        c.status = if (config != null and !yes(get(get(config, "edit_prediction"), "is_enabled"))) "Organization disabled predictions" else if (sub == null) "No active Zed subscription" else if (!paid) "Predictions unavailable on this plan" else if (yes(get(plan, "is_account_too_young")) and yes(get(org, "is_personal"))) "GitHub account too new" else if (yes(get(plan, "has_overdue_invoices"))) "Overdue Zed invoices" else "";
        if (c.status.len != 0) return;
        const u = get(get(plan, "usage"), "edit_predictions");
        const limit = get(u, "limit");
        try c.usage(int(get(u, "used")) orelse 0, str(limit) orelse try fmt("{d}", .{int(get(limit, "limited")) orelse return error.BadResponse}));
        c.ready = true;
    }
    fn api(c: *Client, path: Str, body: ?Str) !Value {
        const h = try request(path, c.auth, body, "");
        if (h.status == 401) {
            c.* = .{};
            _ = run(&([_]Str{ tool, "clear" } ++ secret), "") catch {};
        }
        try h.check();
        return parse(h.body);
    }
    fn reload(c: *Client) !void {
        c.ready = false;
        c.token = "";
        try c.account(try c.api("/client/users/me", null));
    }
    fn login(c: *Client, interactive: bool) !void {
        c.* = .{};
        const saved = run(&([_]Str{ tool, "lookup" } ++ secret), "") catch "";
        const pair = arr(parse(saved) catch null);
        if (pair.len == 2) c.setAuth(str(pair[0]) orelse "", str(pair[1]) orelse "") catch {};
        if (c.auth.len > 0) {
            c.reload() catch |err| if (err != error.Unauthorized or !interactive) return err;
            if (c.auth.len > 0) return;
        }
        if (!interactive) return;
        const fresh = try signIn();
        try c.setAuth(fresh[0], fresh[1]);
        try c.reload();
        _ = run(&([_]Str{ tool, "store", "--label=Editz – Zed account" } ++ secret), try json(fresh)) catch {
            c.session_only = true;
        };
    }
    fn post(c: *Client, path: Str, data: Str, extra: Str) !Str {
        if (!c.ready) return error.SignInRequired;
        for (0..2) |_| {
            if (c.token.len == 0) {
                const v = try c.api("/client/llm_tokens", try json(.{ .organization_id = c.org }));
                c.token = try std.fmt.bufPrint(&c.token_buf, "Bearer {s}", .{str(get(v, "token")) orelse return error.BadResponse});
            }
            const h = try request(path, c.token, data, extra);
            if (h.status == 401 or h.field("x-zed-expired-token") != null or h.field("x-zed-outdated-token") != null) {
                c.token = "";
                continue;
            }
            if (h.field("x-zed-minimum-required-version")) |v| {
                if ((try std.SemanticVersion.parse(v)).order(try std.SemanticVersion.parse(version)) == .gt) {
                    c.ready = false;
                    c.status = "Update Editz for Zed";
                    return error.UpdateRequired;
                }
            }
            try h.check();
            if (h.field("x-zed-edit-predictions-usage-amount")) |used| if (h.field("x-zed-edit-predictions-usage-limit")) |limit| try c.usage(try std.fmt.parseInt(i64, used, 10), limit);
            return h.body;
        }
        return error.Unauthorized;
    }
    fn handle(c: *Client, method: Str, p: ?Value) !?Value {
        if (eq(method, "logout")) {
            c.* = .{};
            _ = try run(&([_]Str{ tool, "clear" } ++ secret), "");
        } else if (eq(method, "login") or eq(method, "restore")) try c.login(eq(method, "login")) else if (eq(method, "refresh")) try c.reload() else if (eq(method, "accept")) {
            _ = try c.post("/predict_edits/accept", try json(p), "");
        } else if (eq(method, "predict")) {
            var input = get(p, "input") orelse return error.BadRequest;
            if (input != .object) return error.BadRequest;
            try input.object.put(al, "can_collect_data", .{ .bool = false });
            try input.object.put(al, "in_open_source_repo", .{ .bool = false });
            _ = input.object.swapRemove("repo_url");
            const data = try run(&.{ "/usr/bin/zstd", "-q", "-3", "-c" }, try json(input));
            var id: [16]u8 = undefined;
            io.random(&id);
            id[6] = (id[6] & 15) | 64;
            id[8] = (id[8] & 63) | 128;
            const mode = str(get(p, "mode")) orelse "eager";
            const trigger = str(get(p, "trigger")) orelse "other";
            for ([_]Str{ mode, trigger }) |field| {
                for (field) |ch| if (!std.ascii.isAlphabetic(ch) and ch != '_') return error.BadRequest;
            }
            const extra = try fmt("Content-Encoding: zstd\nX-Zed-Predict-Edits-Mode: {s}\nX-Zed-Predict-Edits-Trigger: {s}\nX-Zed-Predict-Edits-Request-Id: {x}-{x}-{x}-{x}-{x}\n", .{ mode, trigger, id[0..4], id[4..6], id[6..8], id[8..10], id[10..16] });
            return try parse(try c.post("/predict_edits/v3", data, extra));
        }
        return null;
    }
};

fn readable(fd: i32, ms: i32) bool {
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    return linux.poll(&fds, 1, ms) == 1;
}
fn query(url: Str, name: Str) !Str {
    var parts = std.mem.tokenizeAny(u8, url, "?& ");
    while (parts.next()) |part| {
        const key = std.mem.sliceTo(part, '=');
        if (eq(key, name) and key.len < part.len) return std.mem.replaceOwned(u8, al, part[key.len + 1 ..], "%3D", "=");
    }
    return error.BadCallback;
}
fn callback(fd: i32, key: i32) ![2]Str {
    var buf: [8192]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len and readable(fd, 2000)) {
        const size = linux.read(fd, buf[n..].ptr, buf.len - n);
        if (size == 0 or size > buf.len - n) break;
        n += size;
        if (std.mem.find(u8, buf[0..n], "\r\n\r\n") != null) break;
    }
    const line = std.mem.sliceTo(buf[0..n], '\r');
    const user = try query(line, "user_id");
    _ = try std.fmt.parseInt(u64, user, 10);
    const token = try query(line, "access_token");
    const dec = std.base64.url_safe.Decoder;
    const data = try al.alloc(u8, try dec.calcSizeForSlice(token));
    try dec.decode(data, token);
    const plain = try run(&.{ ssl, "pkeyutl", "-decrypt", "-inkey", try fmt("/proc/self/fd/{d}", .{key}), "-pkeyopt", "rsa_padding_mode:oaep", "-pkeyopt", "rsa_oaep_md:sha256", "-pkeyopt", "rsa_mgf1_md:sha256" }, data);
    write(fd, "HTTP/1.1 302 Found\r\nLocation: https://zed.dev/native_app_signin_succeeded\r\nReferrer-Policy: no-referrer\r\nContent-Length: 0\r\n\r\n") catch {};
    return .{ user, plain };
}
fn signIn() ![2]Str {
    const key = try run(&.{ ssl, "genrsa", "2048" }, "");
    const der = try run(&.{ ssl, "rsa", "-RSAPublicKey_out", "-outform", "DER" }, key);
    const enc = std.base64.url_safe.Encoder;
    const pubkey = enc.encode(try al.alloc(u8, enc.calcSize(der.len)), der);
    const sock = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(sock) != .SUCCESS) return error.NoSocket;
    const fd: i32 = @intCast(sock);
    defer _ = linux.close(fd);
    var addr: linux.sockaddr.in = .{ .addr = @bitCast([4]u8{ 127, 0, 0, 1 }), .port = 0 };
    var len: linux.socklen_t = @sizeOf(@TypeOf(addr));
    if (linux.bind(fd, @ptrCast(&addr), len) != 0 or linux.listen(fd, 4) != 0 or linux.getsockname(fd, @ptrCast(&addr), &len) != 0) return error.NoSocket;
    const url = try fmt("https://zed.dev/native_app_signin?native_app_port={d}&native_app_public_key={s}", .{ std.mem.bigToNative(u16, addr.port), try std.mem.replaceOwned(u8, al, pubkey, "=", "%3D") });
    var opener = try std.process.spawn(io, .{ .argv = &.{ "/usr/bin/xdg-open", url }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = 0 });
    defer opener.kill(io);
    const private = try memory(key);
    defer _ = linux.close(private);
    const deadline = now() + 100000;
    while (now() < deadline) {
        if (!readable(fd, 1000)) continue;
        const conn = linux.accept4(fd, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(conn) != .SUCCESS) continue;
        defer _ = linux.close(@intCast(conn));
        return callback(@intCast(conn), private) catch continue;
    }
    return error.SignInTimeout;
}

fn readExact(buf: []u8) !void {
    var i: usize = 0;
    while (i < buf.len) {
        const n = linux.read(0, buf[i..].ptr, buf.len - i);
        if (n == 0 or n > buf.len - i) return error.EndOfStream;
        i += n;
    }
}
fn message() !Value {
    var header: [128]u8 = undefined;
    for (1..header.len) |n| {
        try readExact(header[n - 1 .. n]);
        if (std.mem.endsWith(u8, header[0..n], "\r\n\r\n")) {
            if (!std.mem.startsWith(u8, header[0..n], "Content-Length: ")) return error.BadRequest;
            const size = try std.fmt.parseInt(usize, std.mem.trim(u8, header["Content-Length: ".len..n], "\r\n "), 10);
            if (size > 2 << 20) return error.BadRequest;
            const body = try al.alloc(u8, size);
            try readExact(body);
            return parse(body);
        }
    }
    return error.BadRequest;
}

pub fn main(runtime: std.Io) !void {
    io = runtime;
    var c: Client = .{};
    var rejected: std.ArrayList(u8) = .empty;
    const heap = std.heap.page_allocator;
    defer rejected.deinit(heap);
    var count: usize = 0;
    var due: i64 = 0;
    while (true) {
        var arena = std.heap.ArenaAllocator.init(heap);
        defer arena.deinit();
        al = arena.allocator();
        if (count > 0 and (count >= 50 or !readable(0, @intCast(@max(0, due - now()))))) {
            if (c.ready) _ = c.post("/predict_edits/reject", try fmt("{{\"rejections\":[{s}]}}", .{rejected.items}), "") catch "";
            rejected.clearRetainingCapacity();
            count = 0;
            continue;
        }
        const msg = message() catch return;
        const method = str(get(msg, "method")) orelse return;
        const p = get(msg, "params");
        if (eq(method, "exit") or eq(method, "shutdown")) return;
        if (eq(method, "reject")) {
            if (count > 0) try rejected.append(heap, ',');
            try rejected.appendSlice(heap, try json(p));
            count += 1;
            due = now() + 15000;
            continue;
        }
        if (!eq(method, "predict") and !eq(method, "accept")) {
            count = 0;
            rejected.clearRetainingCapacity();
        }
        var failure: ?Str = null;
        var timeout = false;
        const prediction = c.handle(method, p) catch |err| blk: {
            timeout = err == error.Timeout;
            failure = switch (err) {
                error.Timeout => "Zed timed out. Pausing for 10 seconds",
                error.Unauthorized => "Sign in to Zed again",
                error.UpdateRequired => "Update Editz for Zed",
                error.PredictionLimit => "Zed prediction limit reached",
                error.ToolFailed => "Cannot reach Zed or run a required tool",
                else => @errorName(err),
            };
            break :blk null;
        };
        if (eq(method, "accept") and c.ready) continue;
        const raw = try json(.{ .method = method, .signed = c.auth.len > 0, .ready = c.ready, .status = c.status, .session_only = c.session_only, .@"error" = failure, .timeout = timeout, .prediction = prediction });
        try write(1, try fmt("Content-Length: {d}\r\n\r\n", .{raw.len}));
        try write(1, raw);
    }
}
