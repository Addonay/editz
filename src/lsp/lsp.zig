//! Language servers: finding them, running them and exchanging messages. One
//! thread per server moves bytes, so a slow or stuck server never holds up
//! typing. What the messages mean is up to `intel.zig`.
const std = @import("std");
const log = std.log.scoped(.lsp);
const Io = std.Io;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// How to start the server of some languages. Programs are looked for on the
/// PATH, then among those Zed has installed; `*` stands for a version.
pub const Config = struct {
    name: []const u8,
    langs: []const []const u8,
    /// Endings the server gets when the language alone says too much.
    only: []const []const u8 = &.{},
    exe: []const u8,
    args: []const []const u8 = &.{},
    zed: []const u8 = "",
    /// Runs beside the language's main server, for what that one lacks.
    helper: bool = false,

    pub fn covers(c: *const Config, lang: []const u8, path: []const u8) bool {
        for (c.langs) |l| {
            if (std.mem.eql(u8, l, lang)) break;
        } else return false;
        if (c.only.len == 0) return true;
        for (c.only) |e| if (std.mem.endsWith(u8, path, e)) return true;
        return false;
    }
};
pub const configs = [_]Config{
    .{ .name = "zls", .langs = &.{"Zig"}, .exe = "zls" },
    .{ .name = "rust-analyzer", .langs = &.{"Rust"}, .exe = "rust-analyzer", .zed = "rust-analyzer/rust-analyzer-*" },
    .{ .name = "clangd", .langs = &.{ "C", "C++" }, .only = &.{ ".c", ".h", ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".cu" }, .exe = "clangd", .zed = "clangd/clangd_*/bin/clangd" },
    .{ .name = "gopls", .langs = &.{"Go"}, .exe = "gopls", .zed = "gopls/gopls_*" },
    .{ .name = "vtsls", .langs = &.{ "TypeScript", "JavaScript" }, .exe = "vtsls", .args = &.{"--stdio"}, .zed = "vtsls/node_modules/.bin/vtsls" },
    .{ .name = "typescript-language-server", .langs = &.{ "TypeScript", "JavaScript" }, .exe = "typescript-language-server", .args = &.{"--stdio"} },
    .{ .name = "ty", .langs = &.{"Python"}, .exe = "ty", .args = &.{"server"}, .zed = "ty/ty-*/ty-*/ty" },
    .{ .name = "ruff", .langs = &.{"Python"}, .exe = "ruff", .args = &.{"server"}, .zed = "ruff/ruff-*/ruff-*/ruff", .helper = true },
    .{ .name = "basedpyright", .langs = &.{"Python"}, .exe = "basedpyright-langserver", .args = &.{"--stdio"}, .zed = "basedpyright/node_modules/.bin/basedpyright-langserver" },
    .{ .name = "pyright", .langs = &.{"Python"}, .exe = "pyright-langserver", .args = &.{"--stdio"}, .zed = "pyright/node_modules/.bin/pyright-langserver" },
    .{ .name = "json-language-server", .langs = &.{"JSON"}, .only = &.{ ".json", ".jsonc" }, .exe = "vscode-json-language-server", .args = &.{"--stdio"}, .zed = "json-language-server/node_modules/.bin/vscode-json-language-server" },
    .{ .name = "yaml-language-server", .langs = &.{"YAML"}, .exe = "yaml-language-server", .args = &.{"--stdio"}, .zed = "yaml-language-server/node_modules/.bin/yaml-language-server" },
    .{ .name = "bash-language-server", .langs = &.{"Shell"}, .only = &.{ ".sh", ".bash", ".bashrc", ".profile", "PKGBUILD" }, .exe = "bash-language-server", .args = &.{"start"}, .zed = "bash-language-server/node_modules/.bin/bash-language-server" },
    .{ .name = "css-language-server", .langs = &.{"CSS"}, .exe = "vscode-css-language-server", .args = &.{"--stdio"}, .zed = "vscode-css-language-server/node_modules/.bin/vscode-css-language-server" },
    .{ .name = "html-language-server", .langs = &.{"HTML"}, .only = &.{ ".html", ".htm" }, .exe = "vscode-html-language-server", .args = &.{"--stdio"}, .zed = "vscode-css-language-server/node_modules/.bin/vscode-html-language-server" },
    .{ .name = "svelte-language-server", .langs = &.{"Svelte"}, .exe = "svelteserver", .args = &.{"--stdio"}, .zed = "../extensions/work/svelte/node_modules/.bin/svelteserver" },
    .{ .name = "lua-language-server", .langs = &.{"Lua"}, .exe = "lua-language-server" },
};

/// What the protocol calls a language.
pub fn languageId(lang: []const u8, path: []const u8) []const u8 {
    const by_ending = [_][2][]const u8{ .{ ".tsx", "typescriptreact" }, .{ ".jsx", "javascriptreact" }, .{ ".scss", "scss" }, .{ ".less", "less" }, .{ ".jsonc", "jsonc" }, .{ "/settings.json", "jsonc" }, .{ ".cu", "cuda" } };
    for (by_ending) |e| if (std.mem.endsWith(u8, path, e[0])) return e[1];
    const by_name = [_][2][]const u8{ .{ "Zig", "zig" }, .{ "Rust", "rust" }, .{ "C", "c" }, .{ "C++", "cpp" }, .{ "Go", "go" }, .{ "TypeScript", "typescript" }, .{ "JavaScript", "javascript" }, .{ "Python", "python" }, .{ "JSON", "json" }, .{ "YAML", "yaml" }, .{ "Shell", "shellscript" }, .{ "CSS", "css" }, .{ "HTML", "html" }, .{ "Lua", "lua" }, .{ "Svelte", "svelte" }, .{ "Vue", "vue" }, .{ "Astro", "astro" } };
    for (by_name) |e| if (std.mem.eql(u8, lang, e[0])) return e[1];
    return "plaintext";
}

/// Something that arrived from a server.
pub const Msg = struct {
    next: ?*Msg = null,
    kind: enum { message, log, exit },
    bytes: []u8,
};

/// Many can push, one takes everything, in order.
const Queue = struct {
    head: std.atomic.Value(?*Msg) = .init(null),

    fn push(q: *Queue, m: *Msg) void {
        var old = q.head.load(.monotonic);
        while (true) {
            m.next = old;
            old = q.head.cmpxchgWeak(old, m, .release, .monotonic) orelse return;
        }
    }
    pub fn take(q: *Queue) ?*Msg {
        var m = q.head.swap(null, .acquire);
        var out: ?*Msg = null;
        while (m) |x| {
            m = x.next;
            x.next = out;
            out = x;
        }
        return out;
    }
};

pub const Kind = enum { symbols, all_symbols, marks, initialize, hover, hints, completion, resolve, late, signature, definition, link, prediction_context, prediction_type, references, format, format_actions, format_edit, format_ran, rename, actions, action, other };
/// Messages that a server may leave unread before it gets no more changes.
pub const backlog_limit = 16 << 20;
/// `{}`; an untyped empty literal would be written as `[]`.
pub const Empty = struct {};
pub const About = struct { doc: usize = 0, version: u64 = 0, pos: usize = 0 };
/// A request that has not been answered.
pub const Pending = struct { id: i64, kind: Kind, doc: usize = 0, version: u64 = 0, pos: usize = 0 };

pub const Server = struct {
    gpa: Allocator,
    io: Io,
    config: *const Config,
    child: ?std.process.Child = null,
    thread: ?std.Thread = null,
    /// Wakes the server's thread.
    event: i32 = -1,
    /// Wakes the editor.
    wake: i32,
    quit: std.atomic.Value(bool) = .init(false),
    gone: std.atomic.Value(bool) = .init(false),
    out: Queue = .{},
    in: Queue = .{},

    state: enum { starting, running, stopped, failed } = .starting,
    /// How often it ended by itself.
    crashes: u32 = 0,
    version: []const u8 = "",
    caps: std.EnumSet(Kind) = .empty,
    /// Characters that ask for completions by themselves.
    triggers: []const u8 = "",
    /// The same for the parameters of a call.
    calls: []const u8 = "",
    utf16: bool = true,
    /// Takes changes instead of whole texts.
    partial: bool = false,
    notebooks: bool = false,
    /// Wants to hear about files that change on disk.
    watches: bool = false,
    /// Bytes on their way to it.
    waiting_bytes: std.atomic.Value(usize) = .init(0),
    /// What it is busy with, if it says so.
    progress: []const u8 = "",
    log: std.ArrayList(u8) = .empty,
    pending: std.ArrayList(Pending) = .empty,
    last_id: i64 = 0,

    pub fn name(s: *const Server) []const u8 {
        return s.config.name;
    }

    /// Resident memory in bytes.
    pub fn memory(s: *const Server) u64 {
        const c = s.child orelse return 0;
        const id = c.id orelse return 0;
        var path: [40]u8 = undefined;
        var buf: [4096]u8 = undefined;
        const p = std.fmt.bufPrint(&path, "/proc/{d}/statm", .{id}) catch return 0;
        const t = Io.Dir.cwd().readFile(s.io, p, &buf) catch return 0;
        var it = std.mem.tokenizeScalar(u8, t, ' ');
        _ = it.next();
        return (std.fmt.parseInt(u64, it.next() orelse return 0, 10) catch 0) * std.heap.pageSize();
    }

    pub fn start(s: *Server, env: *const std.process.Environ.Map, root: []const u8) !void {
        s.state = .failed;
        const exe = try find(s.gpa, s.io, env, s.config) orelse return error.NotInstalled;
        defer s.gpa.free(exe);
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(s.gpa);
        try argv.append(s.gpa, exe);
        try argv.appendSlice(s.gpa, s.config.args);
        const ev = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(ev) != .SUCCESS) return error.SystemResources;
        s.event = @intCast(ev);
        errdefer {
            _ = linux.close(s.event);
            s.event = -1;
        }
        var child = try std.process.spawn(s.io, .{ .argv = argv.items, .cwd = .{ .path = root }, .environ_map = env, .stdin = .pipe, .stdout = .pipe, .stderr = .pipe, .pgid = 0 });
        errdefer child.kill(s.io);
        // A full pipe must not stop the thread from reading.
        const fd = child.stdin.?.handle;
        const flags = linux.fcntl(fd, linux.F.GETFL, 0);
        _ = linux.fcntl(fd, linux.F.SETFL, flags | @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
        s.quit.store(false, .release);
        s.gone.store(false, .release);
        s.child = child;
        errdefer s.child = null;
        s.thread = try std.Thread.spawn(.{}, run, .{s});
        s.state = .starting;
        s.last_id = 0;
        log.info("{s} starts: {s}, process {d}", .{ s.name(), exe, child.id orelse 0 });
    }

    /// End the process and everything that belongs to it.
    pub fn stop(s: *Server) void {
        if (s.thread) |t| {
            if (s.state == .running and !s.gone.load(.acquire)) {
                _ = s.request(.other, "shutdown", .{}, null) catch {};
                s.notify("exit", null) catch {};
                var n: usize = 0;
                while (n < 15 and !s.gone.load(.acquire)) : (n += 1) s.io.sleep(.fromMilliseconds(10), .awake) catch break;
            }
            s.quit.store(true, .release);
            signal(s.event);
            t.join();
            s.thread = null;
        }
        if (s.child) |*c| {
            log.info("{s} is stopped", .{s.name()});
            // Its helpers are in the same process group.
            if (c.id) |id| _ = linux.kill(-id, .KILL);
            c.kill(s.io);
            s.child = null;
        }
        if (s.event >= 0) _ = linux.close(s.event);
        s.event = -1;
        drain(s.gpa, s.in.take());
        drain(s.gpa, s.out.take());
        s.pending.clearRetainingCapacity();
        s.gpa.free(s.progress);
        s.progress = "";
        s.waiting_bytes.store(0, .monotonic);
        s.state = .stopped;
    }

    fn drain(gpa: Allocator, list: ?*Msg) void {
        var m = list;
        while (m) |x| {
            m = x.next;
            gpa.free(x.bytes);
            gpa.destroy(x);
        }
    }

    // ---- sending ---------------------------------------------------------

    /// Send a message; `params` is any value `std.json` can write.
    fn send(s: *Server, id: ?Value, method: ?[]const u8, field: []const u8, params: anytype) !void {
        var w: Io.Writer.Allocating = .init(s.gpa);
        errdefer w.deinit();
        var j: std.json.Stringify = .{ .writer = &w.writer, .options = .{ .emit_null_optional_fields = false } };
        try j.beginObject();
        try j.objectField("jsonrpc");
        try j.write("2.0");
        if (id) |x| {
            try j.objectField("id");
            try j.write(x);
        }
        if (method) |m| {
            try j.objectField("method");
            try j.write(m);
        }
        // An absent `params` is fine; an absent `result` is not.
        if (@TypeOf(params) != @TypeOf(null) or method == null) {
            try j.objectField(field);
            try j.write(params);
        }
        try j.endObject();
        const m = try s.gpa.create(Msg);
        errdefer s.gpa.destroy(m);
        m.* = .{ .kind = .message, .bytes = try w.toOwnedSlice() };
        _ = s.waiting_bytes.fetchAdd(m.bytes.len, .monotonic);
        s.out.push(m);
        signal(s.event);
    }
    /// It does not keep up with what it is sent.
    pub fn behind(s: *const Server) bool {
        return s.waiting_bytes.load(.monotonic) > backlog_limit;
    }
    pub fn notify(s: *Server, method: []const u8, params: anytype) !void {
        if (s.event < 0) return;
        try s.send(null, method, "params", params);
    }
    pub fn reply(s: *Server, id: Value, result: anytype) !void {
        try s.send(id, null, "result", result);
    }
    pub fn request(s: *Server, kind: Kind, method: []const u8, about: About, params: anytype) !void {
        if (s.event < 0) return;
        s.last_id += 1;
        // Only the newest question of a kind matters.
        if (kind != .other and kind != .initialize) {
            var i: usize = 0;
            while (i < s.pending.items.len) if (s.pending.items[i].kind == kind) {
                // Those are about many names at once, and stay useful.
                if (kind == .prediction_context or kind == .prediction_type) {
                    i += 1;
                    continue;
                }
                const old = s.pending.swapRemove(i);
                try s.notify("$/cancelRequest", .{ .id = old.id });
            } else {
                i += 1;
            };
        }
        try s.pending.append(s.gpa, .{ .id = s.last_id, .kind = kind, .doc = about.doc, .version = about.version, .pos = about.pos });
        try s.send(.{ .integer = s.last_id }, method, "params", params);
    }
    /// The request a response belongs to; it is then forgotten.
    pub fn answered(s: *Server, id: i64) ?Pending {
        for (s.pending.items, 0..) |p, i| if (p.id == id) return s.pending.swapRemove(i);
        return null;
    }
    pub fn waiting(s: *const Server, kind: Kind) bool {
        for (s.pending.items) |p| if (p.kind == kind) return true;
        return false;
    }

    pub fn addLog(s: *Server, line: []const u8) void {
        if (s.log.items.len > 256 * 1024) {
            const half = s.log.items.len / 2;
            std.mem.copyForwards(u8, s.log.items[0..half], s.log.items[s.log.items.len - half ..]);
            s.log.items.len = half;
        }
        s.log.appendSlice(s.gpa, std.mem.trimEnd(u8, line, "\n")) catch return;
        s.log.append(s.gpa, '\n') catch {};
    }

    // ---- the server's thread ---------------------------------------------

    fn tell(s: *Server, kind: @FieldType(Msg, "kind"), bytes: []const u8) void {
        const m = s.gpa.create(Msg) catch return;
        m.* = .{ .kind = kind, .bytes = s.gpa.dupe(u8, bytes) catch {
            s.gpa.destroy(m);
            return;
        } };
        s.in.push(m);
        signal(s.wake);
    }

    fn run(s: *Server) void {
        s.pump() catch {};
        s.gone.store(true, .release);
        s.tell(.exit, "");
    }

    fn pump(s: *Server) !void {
        const c = &s.child.?;
        var got: std.ArrayList(u8) = .empty;
        defer got.deinit(s.gpa);
        var due: std.ArrayList(u8) = .empty;
        defer due.deinit(s.gpa);
        var sent: usize = 0;
        var held: usize = 0;
        var fds = [_]linux.pollfd{
            .{ .fd = s.event, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = c.stdout.?.handle, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = c.stderr.?.handle, .events = linux.POLL.IN, .revents = 0 },
            .{ .fd = -1, .events = linux.POLL.OUT, .revents = 0 },
        };
        var tmp: [64 * 1024]u8 = undefined;
        while (!s.quit.load(.acquire)) {
            fds[3].fd = if (sent < due.items.len) c.stdin.?.handle else -1;
            const r = linux.poll(&fds, fds.len, -1);
            switch (linux.errno(r)) {
                .SUCCESS => {},
                .INTR => continue,
                else => return,
            }
            if (fds[0].revents != 0) {
                var n: u64 = 0;
                _ = linux.read(s.event, @ptrCast(&n), 8);
                var m = s.out.take();
                while (m) |x| {
                    m = x.next;
                    if (sent == due.items.len) {
                        due.clearRetainingCapacity();
                        sent = 0;
                    }
                    try due.print(s.gpa, "Content-Length: {d}\r\n\r\n", .{x.bytes.len});
                    try due.appendSlice(s.gpa, x.bytes);
                    held += x.bytes.len;
                    s.gpa.free(x.bytes);
                    s.gpa.destroy(x);
                }
            }
            if (fds[3].revents != 0) {
                const n = linux.write(c.stdin.?.handle, due.items[sent..].ptr, due.items.len - sent);
                switch (linux.errno(n)) {
                    .SUCCESS => {
                        sent += n;
                        if (sent == due.items.len) {
                            _ = s.waiting_bytes.fetchSub(held, .monotonic);
                            held = 0;
                        }
                    },
                    .AGAIN, .INTR => {},
                    else => return,
                }
            }
            if (fds[2].revents != 0) {
                const n = linux.read(c.stderr.?.handle, &tmp, tmp.len);
                if (linux.errno(n) != .SUCCESS or n == 0) fds[2].fd = -1 else s.tell(.log, tmp[0..n]);
            }
            if (fds[1].revents != 0) {
                const n = linux.read(c.stdout.?.handle, &tmp, tmp.len);
                if (linux.errno(n) == .INTR) continue;
                if (linux.errno(n) != .SUCCESS or n == 0) return;
                try got.appendSlice(s.gpa, tmp[0..n]);
                var at: usize = 0;
                while (try frame(got.items[at..])) |f| {
                    s.tell(.message, got.items[at..][f.start..f.end]);
                    at += f.end;
                }
                const left = got.items.len - at;
                std.mem.copyForwards(u8, got.items[0..left], got.items[at..]);
                got.items.len = left;
            }
        }
    }
};

fn signal(fd: i32) void {
    if (fd < 0) return;
    const one: u64 = 1;
    _ = linux.write(fd, @ptrCast(&one), 8);
}

/// The first complete message in `b`.
fn frame(b: []const u8) !?struct { start: usize, end: usize } {
    const head = std.mem.find(u8, b, "\r\n\r\n") orelse return if (b.len > 64 * 1024) error.BadHeader else null;
    var it = std.mem.splitSequence(u8, b[0..head], "\r\n");
    const size = while (it.next()) |l| {
        const name = "content-length:";
        if (std.ascii.startsWithIgnoreCase(l, name)) break std.fmt.parseInt(usize, std.mem.trim(u8, l[name.len..], " "), 10) catch return error.BadHeader;
    } else return error.BadHeader;
    if (size > 256 << 20) return error.BadHeader;
    return if (b.len < head + 4 + size) null else .{ .start = head + 4, .end = head + 4 + size };
}

/// Where a server's program is, or null when it is not installed.
fn find(gpa: Allocator, io: Io, env: *const std.process.Environ.Map, c: *const Config) !?[]u8 {
    if (std.mem.findScalar(u8, c.exe, '/') != null) return if (runs(io, c.exe)) try gpa.dupe(u8, c.exe) else null;
    var dirs = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", ':');
    while (dirs.next()) |d| {
        const p = try std.fs.path.join(gpa, &.{ d, c.exe });
        if (runs(io, p)) return p;
        gpa.free(p);
    }
    if (c.zed.len == 0) return null;
    const home = env.get("HOME") orelse return null;
    var path = try std.fs.path.join(gpa, &.{ home, ".local/share/zed/languages" });
    errdefer gpa.free(path);
    var parts = std.mem.splitScalar(u8, c.zed, '/');
    while (parts.next()) |part| {
        const star = std.mem.findScalar(u8, part, '*');
        var best: ?[]u8 = null;
        defer if (best) |b| gpa.free(b);
        if (star) |i| {
            var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch {
                gpa.free(path);
                return null;
            };
            defer dir.close(io);
            var it = dir.iterate();
            while (try it.next(io)) |e| {
                if (!std.mem.startsWith(u8, e.name, part[0..i]) or std.mem.endsWith(u8, e.name, ".metadata")) continue;
                // The newest version.
                if (best) |b| if (!std.mem.lessThan(u8, b, e.name)) continue;
                const own = try gpa.dupe(u8, e.name);
                if (best) |b| gpa.free(b);
                best = own;
            }
        }
        const step = if (star == null) part else best orelse {
            gpa.free(path);
            return null;
        };
        const longer = try std.fs.path.join(gpa, &.{ path, step });
        gpa.free(path);
        path = longer;
    }
    if (runs(io, path)) return path;
    gpa.free(path);
    return null;
}
fn runs(io: Io, path: []const u8) bool {
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .file and st.permissions.toMode() & 0o111 != 0;
}

pub const Client = struct {
    gpa: Allocator,
    io: Io,
    env: *const std.process.Environ.Map,
    /// The project's folder; owned by the app.
    root: []const u8,
    /// Read this to notice that messages have arrived.
    wake: i32,
    servers: std.ArrayList(*Server) = .empty,
    /// Servers that turned out not to be installed.
    missing: std.StaticBitSet(configs.len) = .empty,

    pub fn init(gpa: Allocator, io: Io, env: *const std.process.Environ.Map, root: []const u8) Client {
        const fd = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        return .{ .gpa = gpa, .io = io, .env = env, .root = root, .wake = if (linux.errno(fd) == .SUCCESS) @intCast(fd) else -1 };
    }
    pub fn deinit(c: *Client) void {
        c.clear();
        c.servers.deinit(c.gpa);
        if (c.wake >= 0) _ = linux.close(c.wake);
    }
    /// Stop and forget everything, for a change of project.
    pub fn clear(c: *Client) void {
        for (c.servers.items) |s| {
            s.stop();
            c.gpa.free(s.version);
            c.gpa.free(s.triggers);
            c.gpa.free(s.calls);
            s.log.deinit(c.gpa);
            s.pending.deinit(c.gpa);
            c.gpa.destroy(s);
        }
        c.servers.clearRetainingCapacity();
    }

    /// The servers for a file, started when needed: the first main one that
    /// is installed, and a helper.
    pub fn serve(c: *Client, lang: []const u8, path: []const u8) [2]?*Server {
        return .{ c.one(lang, path, false), c.one(lang, path, true) };
    }
    fn one(c: *Client, lang: []const u8, path: []const u8, helper: bool) ?*Server {
        for (&configs, 0..) |*k, i| {
            if (c.missing.isSet(i) or k.helper != helper or !k.covers(lang, path)) continue;
            for (c.servers.items) |s| if (s.config == k) return s;
            const s = c.gpa.create(Server) catch return null;
            s.* = .{ .gpa = c.gpa, .io = c.io, .config = k, .wake = c.wake };
            c.launch(s) catch |e| {
                if (e == error.NotInstalled) {
                    c.gpa.destroy(s);
                    c.missing.set(i);
                    continue;
                }
                s.addLog(@errorName(e));
            };
            c.servers.append(c.gpa, s) catch {
                s.stop();
                c.gpa.destroy(s);
                return null;
            };
            return s;
        }
        return null;
    }

    pub fn launch(c: *Client, s: *Server) !void {
        s.start(c.env, c.root) catch |e| {
            log.warn("{s} cannot start: {s}", .{ s.name(), @errorName(e) });
            return e;
        };
        const root = try uri(c.gpa, c.root);
        defer c.gpa.free(root);
        const md: []const []const u8 = &.{ "markdown", "plaintext" };
        // The others look at the disk themselves unless they are offered this.
        s.watches = false;
        const offer = std.mem.eql(u8, s.name(), "ty") or std.mem.eql(u8, s.name(), "ruff");
        try s.request(.initialize, "initialize", .{}, .{
            .processId = linux.getpid(),
            .clientInfo = .{ .name = "editz" },
            .rootUri = root,
            .workspaceFolders = &.{.{ .uri = root, .name = std.fs.path.basename(c.root) }},
            .capabilities = .{
                .general = .{ .positionEncodings = &.{ "utf-8", "utf-16" } },
                .window = .{ .workDoneProgress = true },
                .workspace = .{ .symbol = Empty{}, .configuration = true, .workspaceFolders = true, .workspaceEdit = .{ .documentChanges = true }, .inlayHint = .{ .refreshSupport = true }, .didChangeWatchedFiles = .{ .dynamicRegistration = offer, .relativePatternSupport = offer } },
                .notebookDocument = .{ .synchronization = Empty{} },
                .textDocument = .{
                    .signatureHelp = .{ .signatureInformation = .{ .documentationFormat = md, .activeParameterSupport = true, .parameterInformation = .{ .labelOffsetSupport = true } } },
                    .codeAction = .{ .isPreferredSupport = true, .dataSupport = true, .resolveSupport = .{ .properties = @as([]const []const u8, &.{"edit"}) }, .codeActionLiteralSupport = .{ .codeActionKind = .{ .valueSet = @as([]const []const u8, &.{ "quickfix", "refactor", "source" }) } } },
                    .synchronization = .{ .didSave = true },
                    .publishDiagnostics = .{ .versionSupport = true, .dataSupport = true, .codeDescriptionSupport = true, .tagSupport = .{ .valueSet = @as([]const u32, &.{1}) } },
                    .hover = .{ .contentFormat = md },
                    .definition = .{ .linkSupport = true },
                    .typeDefinition = .{ .linkSupport = true },
                    .references = Empty{},
                    .documentSymbol = .{ .hierarchicalDocumentSymbolSupport = true },
                    .documentHighlight = Empty{},
                    .rename = Empty{},
                    .formatting = Empty{},
                    .inlayHint = Empty{},
                    .completion = .{ .completionItem = .{ .snippetSupport = true, .documentationFormat = md, .insertReplaceSupport = false, .labelDetailsSupport = true, .resolveSupport = .{ .properties = @as([]const []const u8, &.{ "documentation", "detail", "additionalTextEdits" }) } } },
                },
            },
        });
    }

    /// Forget the wake-up call, before looking at what arrived.
    pub fn listen(c: *Client) void {
        if (c.wake < 0) return;
        var n: u64 = 0;
        _ = linux.read(c.wake, @ptrCast(&n), 8);
    }
};

// ---- addresses of files ----------------------------------------------------

pub fn uri(gpa: Allocator, path: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "file://");
    for (path) |ch| {
        if (std.ascii.isAlphanumeric(ch) or std.mem.findScalar(u8, "/-_.~", ch) != null) try out.append(gpa, ch) else try out.print(gpa, "%{X:0>2}", .{ch});
    }
    return out.toOwnedSlice(gpa);
}

/// Null for anything that is not a file on this computer.
pub fn pathOf(gpa: Allocator, u: []const u8) !?[]u8 {
    if (!std.mem.startsWith(u8, u, "file:///")) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 7;
    while (i < u.len) : (i += 1) {
        if (u[i] == '%' and i + 2 < u.len) if (std.fmt.parseInt(u8, u[i + 1 ..][0..2], 16)) |ch| {
            try out.append(gpa, ch);
            i += 2;
            continue;
        } else |_| {};
        try out.append(gpa, u[i]);
    }
    return try out.toOwnedSlice(gpa);
}

test "file addresses" {
    const t = std.testing;
    for ([_][]const u8{ "/a/b.zig", "/with space/ü#?.c", "/100%/x" }) |p| {
        const u = try uri(t.allocator, p);
        defer t.allocator.free(u);
        const back = (try pathOf(t.allocator, u)).?;
        defer t.allocator.free(back);
        try t.expectEqualStrings(p, back);
    }
    try t.expectEqual(null, try pathOf(t.allocator, "untitled:x"));
}

test "message frames" {
    const t = std.testing;
    try t.expectEqual(null, try frame("Content-Le"));
    try t.expectEqual(null, try frame("Content-Length: 5\r\n\r\nabc"));
    const f = (try frame("X: 1\r\ncontent-length: 3\r\n\r\nabcdef")).?;
    try t.expectEqual(3, f.end - f.start);
    try t.expectError(error.BadHeader, frame("X: 1\r\n\r\nabc"));
    try t.expectError(error.BadHeader, frame("Content-Length: -3\r\n\r\nabc"));
}

test "a server that only listens, and one that ends at once" {
    const t = std.testing;
    var env: std.process.Environ.Map = .init(t.allocator);
    defer env.deinit();
    try env.put("PATH", "/usr/bin:/bin");
    for ([_][]const u8{ "cat", "true" }) |exe| {
        const k: Config = .{ .name = "x", .langs = &.{}, .exe = exe };
        var s: Server = .{ .gpa = t.allocator, .io = t.io, .config = &k, .wake = -1 };
        try s.start(&env, "/tmp");
        try s.notify("hello", .{ .a = 1 });
        // `cat` sends it straight back.
        var back: ?*Msg = null;
        while (back == null) {
            back = s.in.take();
            try std.Thread.yield();
        }
        if (std.mem.eql(u8, exe, "cat")) try t.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"hello\",\"params\":{\"a\":1}}", back.?.bytes) else try t.expect(back.?.kind == .exit);
        Server.drain(t.allocator, back);
        s.stop();
        s.pending.deinit(t.allocator);
        s.log.deinit(t.allocator);
    }
}
