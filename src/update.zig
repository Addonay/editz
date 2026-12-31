//! Newer versions of Editz. A copy that comes from a release looks on GitHub
//! now and then, fetches what is newer and puts it in its own place; the
//! window goes on with the old one until it is reloaded. A copy that somebody
//! built is never replaced: it only tells what there is.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const build = @import("build");
const window = @import("ui/window.zig");
const settings = @import("settings/settings.zig");
const gui = @import("screen/gui.zig");
const term = @import("screen/term.zig");
const App = @import("ui/ui.zig").App;
const Box = @import("ui/ui.zig").Box;
const log = std.log.scoped(.update);

pub const version: []const u8 = build.version;
const latest = "https://api.github.com/repos/Addonay/editz/releases/latest";
const releases = "https://github.com/Addonay/editz/releases";
/// What curl may speak, also after it is sent elsewhere.
const protocols = "=https";
/// The archive of a version, as .github/workflows/release.yml names it.
fn assetOf(al: Allocator, of: []const u8) ![]const u8 {
    return std.fmt.allocPrint(al, "editz-{s}-{s}-linux.tar.gz", .{ of, @tagName(@import("builtin").cpu.arch) });
}

const minute = 60 * std.time.ms_per_s;
const pause = 60 * minute;
/// Rather let the first files open in peace.
const first = 5 * std.time.ms_per_s;

pub const Act = enum { press, dismiss };

pub const State = struct {
    shown: enum { nothing, checking, found, loading, placing, ready, updated, failed } = .nothing,
    /// Which version that is about.
    name_buf: [32]u8 = undefined,
    name_len: usize = 0,
    /// Someone asked, and wants an answer in any case.
    asked: bool = false,
    percent: u8 = 0,
    /// When to look again; null for never.
    next: ?i64 = null,
    job: ?*Job = null,

    pub fn deinit(s: *State) void {
        if (s.job) |j| j.end();
        s.job = null;
    }
    fn name(s: *const State) []const u8 {
        return s.name_buf[0..s.name_len];
    }
    fn call(s: *State, v: []const u8) void {
        s.name_len = @min(v.len, s.name_buf.len);
        @memcpy(s.name_buf[0..s.name_len], v[0..s.name_len]);
    }
};

/// At the start: whether this is a newer version than the last time.
pub fn begin(a: *App) void {
    if (!build.release) return;
    a.update.next = a.t.now() + first;
    const dir = a.state_dir orelse return;
    const al = a.frame.allocator();
    const path = std.fs.path.join(al, &.{ dir, "version" }) catch return;
    const before = std.mem.trim(u8, Io.Dir.cwd().readFileAlloc(a.io, path, al, .limited(64)) catch "", " \n");
    if (std.mem.eql(u8, before, version)) return;
    if (newer(version, before)) {
        a.update.shown = .updated;
        a.update.call(version);
        window.refresh(a.io, al, a.env) catch |e| log.warn("The desktop's entry is still the old one: {s}", .{@errorName(e)});
    }
    settings.replaceFile(a.gpa, a.io, path, version ++ "\n") catch {}; // it is only told once more
}

/// Whether `x` comes after `y`. Not when one of them makes no sense.
fn newer(x: []const u8, y: []const u8) bool {
    const l = std.SemanticVersion.parse(x) catch return false;
    const r = std.SemanticVersion.parse(y) catch return false;
    return l.order(r) == .gt;
}

/// Look for a newer version now.
pub fn check(a: *App) void {
    const s = &a.update;
    s.asked = true;
    if (s.job == null) start(a);
    if (s.job != null and s.shown != .loading and s.shown != .placing) s.shown = .checking;
}

fn start(a: *App) void {
    const s = &a.update;
    s.next = a.t.now() + pause;
    s.job = Job.create(a, if (s.shown == .ready) s.name() else version) catch |e| {
        if (s.asked) a.say(true, "Cannot look for updates: {s}", .{App.explain(e)});
        s.asked = false;
        return;
    };
}

/// How long the loop may sleep.
pub fn patience(a: *const App) i32 {
    return if (a.update.shown == .loading) 200 else 1000;
}

/// True when the screen may differ.
pub fn tick(a: *App) bool {
    const s = &a.update;
    const j = s.job orelse {
        if (a.set.auto_update) if (s.next) |at| if (a.t.now() >= at) start(a);
        return false;
    };
    if (!j.done.load(.acquire)) {
        const step = j.step.load(.acquire);
        if (step == .looking) return false;
        const before = .{ s.shown, s.percent };
        s.shown = if (step == .loading) .loading else .placing;
        s.call(j.found);
        s.percent = j.percent();
        return !std.meta.eql(before, .{ s.shown, s.percent });
    }
    defer {
        s.job = null;
        s.asked = false;
        j.end();
    }
    const was_ready = j.known.len > 0 and !std.mem.eql(u8, j.known, version);
    switch (j.end_as) {
        .current => {
            s.shown = if (was_ready) .ready else .nothing;
            if (s.asked) if (was_ready) a.say(false, "Editz {s} is ready, reload to use it", .{j.known}) else a.say(false, "Editz {s} is the newest version", .{version});
        },
        .found => {
            s.shown = .found;
            s.call(j.found);
        },
        .ready => {
            s.shown = .ready;
            s.call(j.found);
            log.info("Editz {s} is in place, for the next start", .{j.found});
            if (!a.set.status) a.say(false, "Editz {s} is ready, reload to use it", .{j.found});
        },
        .busy => {
            s.shown = .nothing;
            s.next = a.t.now() + minute;
            if (s.asked) a.say(false, "Another window is fetching the update", .{});
        },
        .failed => {
            // Nobody has to know that the computer is offline.
            const quiet = !s.asked and j.step.load(.acquire) == .looking;
            s.shown = if (was_ready) .ready else if (quiet) .nothing else .failed;
            log.warn("No update: {s}", .{j.why});
            if (!quiet) a.say(true, "No update: {s}", .{j.why});
        },
    }
    return true;
}

pub fn click(a: *App, act: Act) !void {
    const s = &a.update;
    const now = s.shown;
    if (act == .dismiss) {
        s.shown = .nothing;
        return;
    }
    switch (now) {
        .nothing, .checking, .loading, .placing => {},
        .ready => try a.command(.reload),
        .found, .updated => {
            if (now == .updated) s.shown = .nothing;
            try notes(a, s.name());
        },
        .failed => {
            s.shown = .nothing;
            try a.command(.log);
        },
    }
}

/// Show what is new in a version, on the web.
pub fn notes(a: *App, of: []const u8) !void {
    try @import("preview/page.zig").openWeb(a, a.print(releases ++ "/tag/v{s}", .{of}));
}

/// In the status bar, ending at column `right`. Returns the columns used.
pub fn draw(a: *App, right: i32, left: i32, y: i32) i32 {
    const s = &a.update;
    const f = a.th;
    const v = s.name();
    const icon: gui.Sym, const text: []const u8 = switch (s.shown) {
        .nothing => return 0,
        .checking => .{ .restart, "Looking for updates" },
        .found => .{ .download, a.print("Editz {s} is available", .{v}) },
        .loading => .{ .download, a.print("Downloading {s}  {d}%", .{ v, s.percent }) },
        .placing => .{ .download, a.print("Installing {s}", .{v}) },
        .ready => .{ .restart, a.print("Reload to update to {s}", .{v}) },
        .updated => .{ .check, a.print("Updated to {s}, see what is new", .{v}) },
        .failed => .{ .warning, "Update failed, open log" },
    };
    const rests = s.shown == .checking or s.shown == .loading or s.shown == .placing;
    const n = term.width(text);
    const w = n + 5 + @as(i32, if (rests) 0 else 3);
    if (right - w < left) return 0;
    const at: Box = .{ .x = right - w, .y = y, .w = w, .h = 1 };
    const r = a.px(at).inset(2);
    const round: [4]f32 = @splat(4 * a.u());
    const over = !rests and a.hovered(.{ .update = .press });
    // Only what waits for an answer stands out.
    const strong = s.shown == .ready;
    if (strong) a.shape(.under, r, round, f.bg.mix(f.accent, if (over) 0.36 else 0.24)) else if (over or rests) a.shape(.under, r, round, f.bg.mix(f.fg, if (over) 0.12 else 0.06));
    if (s.shown == .loading and s.percent > 3) a.shape(.under, .{ .x = r.x, .y = r.y, .w = @round(r.w * @as(f32, @floatFromInt(s.percent)) / 100), .h = r.h }, round, f.bg.mix(f.accent, 0.3));
    const ink = if (strong or over) f.fg else f.dim;
    a.sym(.under, at.x + 1, y, icon, if (s.shown == .failed) f.warn else if (strong or s.shown == .updated) f.accent else ink, "*");
    _ = a.put(at.x + 4, y, n, ink, text);
    if (!rests) {
        a.hit(at, .{ .update = .press });
        const x = at.x + w - 3;
        a.sym(.under, x, y, .close, if (a.hovered(.{ .update = .dismiss })) f.fg else f.dim, "×");
        a.hit(.{ .x = x - 1, .y = y, .w = 4, .h = 1 }, .{ .update = .dismiss });
    }
    return w + 1;
}

/// All that happens beside the editor, in a thread.
const Job = struct {
    arena: std.heap.ArenaAllocator,
    io: Io,
    env: *const std.process.Environ.Map,
    wake: i32,
    /// The version that is there already.
    known: []const u8,
    thread: ?std.Thread = null,
    child: std.atomic.Value(i32) = .init(0),
    closing: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),

    step: std.atomic.Value(enum(u8) { looking, loading, placing }) = .init(.looking),
    /// Written before the step that tells of them.
    found: []const u8 = "",
    archive: []const u8 = "",
    size: u64 = 0,

    end_as: enum { current, found, ready, busy, failed } = .failed,
    why: []const u8 = "",

    fn create(a: *App, known: []const u8) !*Job {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        errdefer arena.deinit();
        const j = try arena.allocator().create(Job);
        const own = try arena.allocator().dupe(u8, known);
        j.* = .{ .arena = arena, .io = a.io, .env = a.env, .known = own, .wake = a.intel.client.wake };
        j.thread = try std.Thread.spawn(.{}, run, .{j});
        return j;
    }

    /// Stop it if it still runs, and forget it.
    fn end(j: *Job) void {
        j.closing.store(true, .seq_cst);
        const id = j.child.load(.seq_cst);
        if (id > 0) _ = linux.kill(id, .KILL);
        if (j.thread) |t| t.join();
        var arena = j.arena;
        arena.deinit();
    }

    fn percent(j: *Job) u8 {
        if (j.step.load(.acquire) != .loading) return 100;
        const st = Io.Dir.cwd().statFile(j.io, j.archive, .{}) catch return 0;
        return @intCast(@min(100 * st.size / @max(j.size, 1), 100));
    }

    fn run(j: *Job) void {
        j.work() catch |e| {
            j.end_as = .failed;
            if (j.why.len == 0) j.why = App.explain(e);
        };
        j.done.store(true, .release);
        const n: u64 = 1;
        if (j.wake >= 0) _ = linux.write(j.wake, @ptrCast(&n), 8);
    }

    fn fail(j: *Job, comptime fmt: []const u8, args: anytype) error{Told} {
        j.why = std.fmt.allocPrint(j.arena.allocator(), fmt, args) catch "out of memory";
        return error.Told;
    }

    /// The output of a program that has to succeed.
    fn call(j: *Job, argv: []const []const u8) ![]const u8 {
        const al = j.arena.allocator();
        var child = std.process.spawn(j.io, .{ .argv = argv, .environ_map = j.env, .stdin = .ignore, .stdout = .pipe, .stderr = .ignore }) catch |e|
            return j.fail("cannot run {s}: {s}", .{ std.fs.path.basename(argv[0]), App.explain(e) });
        defer child.kill(j.io);
        j.child.store(@intCast(child.id.?), .seq_cst);
        defer j.child.store(0, .seq_cst);
        if (j.closing.load(.seq_cst)) return error.Closing;
        var buf: [4096]u8 = undefined;
        var r = child.stdout.?.reader(j.io, &buf);
        const out = try r.interface.allocRemaining(al, .limited(4 << 20));
        j.child.store(0, .seq_cst);
        const t = try child.wait(j.io);
        if (t.success()) return out;
        if (std.mem.eql(u8, argv[0], "curl") and t == .exited) return switch (t.exited) {
            5, 6, 7 => j.fail("cannot reach GitHub", .{}),
            28 => j.fail("the connection is too slow", .{}),
            else => j.fail("curl ended with {d}", .{t.exited}),
        };
        return j.fail("{s} did not work", .{std.fs.path.basename(argv[0])});
    }

    fn work(j: *Job) !void {
        const al = j.arena.allocator();
        const cwd = Io.Dir.cwd();
        const said = try j.call(&(curl ++ .{ "--max-time", "20", "-H", "Accept: application/vnd.github+json", "-w", "\n%{http_code}", "--url", latest }));
        const cut = std.mem.findScalarLast(u8, said, '\n') orelse return error.BadAnswer;
        const code = said[cut + 1 ..];
        if (std.mem.eql(u8, code, "404")) return j.fail("there is no release yet", .{});
        if (std.mem.eql(u8, code, "403") or std.mem.eql(u8, code, "429")) return j.fail("GitHub wants us to ask later", .{});
        if (!std.mem.eql(u8, code, "200")) return j.fail("GitHub answers with {s}", .{code});
        const r = try read(al, said[0..cut]);
        if (!newer(r.version, j.known)) {
            j.end_as = .current;
            return;
        }
        j.found = r.version;
        if (!build.release) {
            j.end_as = .found;
            return;
        }
        const own = try window.self(j.io, al);
        // Another window may have been here before.
        if (j.versionOf(own)) |v| if (!newer(r.version, v)) {
            j.end_as = .ready;
            return;
        };
        const file = r.file orelse return j.fail("Editz {s} has no file for this computer", .{r.version});

        // Beside the program, so that it can change places in one step.
        const home = std.fs.path.dirname(own) orelse return error.FileNotFound;
        const dir = try std.fs.path.join(al, &.{ home, ".editz-update" });
        cwd.createDir(j.io, dir, .default_dir) catch |e| switch (e) {
            error.PathAlreadyExists => {
                const st = try cwd.statFile(j.io, dir, .{});
                const age = Io.Clock.real.now(j.io).nanoseconds - st.mtime.nanoseconds;
                if (age < 15 * std.time.ns_per_min) {
                    j.end_as = .busy;
                    return;
                }
                // Left behind by one that did not get to its end.
                try cwd.deleteTree(j.io, dir);
                try cwd.createDir(j.io, dir, .default_dir);
            },
            else => {
                j.step.store(.placing, .release);
                return j.fail("cannot write in {s}: {s}", .{ home, App.explain(e) });
            },
        };
        defer cwd.deleteTree(j.io, dir) catch {};
        j.archive = try std.fs.path.join(al, &.{ dir, "editz.tar.gz" });
        j.size = file.size;
        j.step.store(.loading, .release);
        log.info("Fetching Editz {s}: {d} bytes", .{ r.version, file.size });
        _ = try j.call(&(curl ++ .{ "--fail", "--max-time", "840", "--speed-limit", "1000", "--speed-time", "30", "--max-filesize", "200000000", "-o", j.archive, "--url", file.url }));
        j.step.store(.placing, .release);
        if (!std.mem.eql(u8, &try hashOf(j.io, j.archive), file.sha256)) return j.fail("the download is damaged", .{});
        _ = try j.call(&.{ "tar", "-xzf", j.archive, "-C", dir, "--no-same-owner", "editz" });
        const fresh = try std.fs.path.join(al, &.{ dir, "editz" });
        // It also has to run here.
        const v = j.versionOf(fresh) orelse return j.fail("Editz {s} does not run on this computer", .{r.version});
        if (!std.mem.eql(u8, v, r.version)) return j.fail("the download is Editz {s}, not {s}", .{ v, r.version });
        if (j.closing.load(.seq_cst)) return error.Closing;
        cwd.rename(fresh, cwd, own, j.io) catch |e| return j.fail("cannot replace {s}: {s}", .{ own, App.explain(e) });
        j.end_as = .ready;
    }

    /// What a copy of Editz says that it is.
    fn versionOf(j: *Job, exe: []const u8) ?[]const u8 {
        const said = j.call(&.{ exe, "--version" }) catch {
            j.why = "";
            return null;
        };
        const start_ = "editz ";
        if (!std.mem.startsWith(u8, said, start_)) return null;
        return std.mem.trim(u8, said[start_.len..], " \n");
    }
};

const curl = [_][]const u8{ "curl", "-q", "--silent", "--location", "--max-redirs", "5", "--proto", protocols, "--proto-redir", protocols, "--connect-timeout", "10", "--globoff", "--user-agent", "editz" };

fn hashOf(io: Io, path: []const u8) ![64]u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var h: std.crypto.hash.sha2.Sha256 = .init(.{});
    var buf: [1 << 16]u8 = undefined;
    var at: u64 = 0;
    while (true) {
        const n = try file.readPositionalAll(io, &buf, at);
        h.update(buf[0..n]);
        at += n;
        if (n < buf.len) return std.fmt.bytesToHex(h.finalResult(), .lower);
    }
}

const Release = struct {
    version: []const u8,
    file: ?struct { url: []const u8, size: u64, sha256: []const u8 } = null,
};
/// What GitHub tells about a release.
fn read(al: Allocator, json: []const u8) !Release {
    const v = std.json.parseFromSliceLeaky(struct {
        tag_name: []const u8,
        assets: []const struct { name: []const u8, size: u64, digest: ?[]const u8 = null, browser_download_url: []const u8 } = &.{},
    }, al, json, .{ .ignore_unknown_fields = true }) catch return error.BadAnswer;
    var out: Release = .{ .version = std.mem.trimStart(u8, v.tag_name, "v") };
    _ = std.SemanticVersion.parse(out.version) catch return error.BadAnswer;
    if (out.version.len > 32) return error.BadAnswer;
    const wanted = try assetOf(al, out.version);
    for (v.assets) |x| if (std.mem.eql(u8, x.name, wanted)) {
        const start_ = "sha256:";
        const sum = x.digest orelse continue;
        if (!std.mem.startsWith(u8, sum, start_)) continue;
        out.file = .{ .url = x.browser_download_url, .size = x.size, .sha256 = sum[start_.len..] };
    };
    return out;
}

test newer {
    const t = std.testing;
    try t.expect(newer("0.10.0", "0.9.9"));
    try t.expect(newer("1.0.0", "1.0.0-rc.1"));
    try t.expect(!newer("0.1.0", "0.1.0") and !newer("0.1.0", "0.2.0"));
    try t.expect(!newer("0.1.0", "") and !newer("latest", "0.1.0"));
}
test read {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const r = try read(al, try std.mem.replaceOwned(u8, al,
        \\{"tag_name": "v1.2.3", "draft": false, "assets": [
        \\  {"name": "other", "size": 1, "browser_download_url": "https://x/other"},
        \\  {"name": "mine", "size": 42, "digest": "sha256:abc", "browser_download_url": "https://x/mine"}]}
    , "mine", try assetOf(al, "1.2.3")));
    try t.expectEqualStrings("1.2.3", r.version);
    try t.expectEqual(42, r.file.?.size);
    try t.expectEqualStrings("abc", r.file.?.sha256);
    // Without a sum there is no way to tell that it arrived whole.
    try t.expect((try read(al, try std.mem.replaceOwned(u8, al, "{\"tag_name\": \"1.0.0\", \"assets\": [{\"name\": \"mine\", \"size\": 1, \"browser_download_url\": \"u\"}]}", "mine", try assetOf(al, "1.0.0")))).file == null);
    try t.expectError(error.BadAnswer, read(al, "{\"tag_name\": \"nightly\"}"));
    try t.expectError(error.BadAnswer, read(al, "{\"message\": \"Not Found\"}"));
}
