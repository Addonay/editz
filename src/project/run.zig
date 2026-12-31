//! Running the current file or project, with what it prints in a panel below
//! the code. This is not a terminal: programs get no input.
const std = @import("std");
const linux = std.os.linux;
const ui = @import("../ui/ui.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const files = @import("files.zig");
const terminal = @import("terminal.zig");
const Doc = @import("../text/doc.zig").Doc;
const syntax = @import("../syntax/syntax.zig");
const App = ui.App;
const Box = ui.Box;
const Color = canvas.Color;
const Allocator = std.mem.Allocator;

pub const Act = struct { do: enum { nothing, open, close, stop, again, copy, edge, text, link }, at: usize = 0 };

/// Output that is kept; the oldest half goes when there is more.
const most = 4 << 20;
/// What a program may be ahead of the screen before it has to wait.
const ahead = 256 << 10;
/// Milliseconds between two pictures of what arrives.
const frame = 33;
/// A longer line is shown as several.
const long = 8000;

const Look = struct { fg: u32 = 0, bold: bool = false, italic: bool = false, dim: bool = false };
const Span = struct { at: usize, look: Look };

/// What has been printed, without the codes for colors in it.
pub const Output = struct {
    gpa: Allocator,
    text: std.ArrayList(u8) = .empty,
    lines: std.ArrayList(usize) = .empty,
    spans: std.ArrayList(Span) = .empty,
    /// The beginning of something that has not arrived in full.
    part: std.ArrayList(u8) = .empty,
    look: Look = .{},
    /// The next text goes over the line.
    over: bool = false,
    /// How much was thrown away, in lines.
    lost: usize = 0,

    pub fn deinit(o: *Output) void {
        o.text.deinit(o.gpa);
        o.lines.deinit(o.gpa);
        o.spans.deinit(o.gpa);
        o.part.deinit(o.gpa);
    }
    pub fn clear(o: *Output) void {
        o.text.clearRetainingCapacity();
        o.lines.clearRetainingCapacity();
        o.spans.clearRetainingCapacity();
        o.part.clearRetainingCapacity();
        o.look = .{};
        o.over = false;
        o.lost = 0;
    }
    pub fn count(o: *const Output) usize {
        const n = o.lines.items.len;
        return if (n > 0 and o.lines.items[n - 1] == o.text.items.len) n - 1 else n;
    }
    pub fn line(o: *const Output, i: usize) [2]usize {
        const lo = o.lines.items[i];
        var hi = if (i + 1 < o.lines.items.len) o.lines.items[i + 1] else o.text.items.len;
        if (hi > lo and o.text.items[hi - 1] == '\n') hi -= 1;
        return .{ lo, hi };
    }
    fn lookAt(o: *const Output, at: usize) usize {
        var lo: usize = 0;
        var hi = o.spans.items.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (o.spans.items[mid].at <= at) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    pub fn add(o: *Output, new: []const u8) !void {
        if (o.part.items.len == 0) return o.eat(new);
        try o.part.appendSlice(o.gpa, new);
        var all = o.part;
        o.part = .empty;
        defer all.deinit(o.gpa);
        try o.eat(all.items);
    }

    fn eat(o: *Output, b: []const u8) !void {
        if (o.lines.items.len == 0) try o.lines.append(o.gpa, 0);
        var i: usize = 0;
        while (i < b.len) switch (b[i]) {
            0x1b => {
                const n = code(b[i..]);
                if (n == 0) {
                    // Nothing sensible is this long.
                    if (b.len - i > 4096) {
                        i += 1;
                        continue;
                    }
                    return o.part.appendSlice(o.gpa, b[i..]);
                }
                const s = b[i..][0..n];
                if (s.len > 2 and s[1] == '[' and s[n - 1] == 'm') paint(&o.look, s[2 .. n - 1]);
                i += n;
            },
            '\r' => {
                o.over = true;
                i += 1;
            },
            '\n' => {
                o.over = false;
                try o.text.append(o.gpa, '\n');
                try o.lines.append(o.gpa, o.text.items.len);
                i += 1;
            },
            '\t' => {
                const from = o.lines.items[o.lines.items.len - 1];
                const w: usize = @intCast(term.width(o.text.items[from..]));
                try o.put("        "[0 .. 8 - w % 8]);
                i += 1;
            },
            0...8, 11, 12, 14...26, 28...31, 127 => i += 1,
            else => {
                var j = i;
                while (j < b.len and b[j] >= 32 and b[j] != 127 and j - i < long) j += 1;
                // Not between the bytes of one character.
                if (j == b.len or j - i == long) {
                    var k = j;
                    while (k > i and j - k < 4 and b[k - 1] & 0xc0 == 0x80) k -= 1;
                    if (k > i and b[k - 1] >= 0xc0 and (std.unicode.utf8ByteSequenceLength(b[k - 1]) catch 1) > j - k + 1) {
                        if (k - 1 == i) if (j == b.len) return o.part.appendSlice(o.gpa, b[i..]) else {} else j = k - 1;
                    }
                }
                try o.put(b[i..j]);
                i = j;
            },
        };
        if (o.text.items.len > most) o.halve();
    }

    fn put(o: *Output, s: []const u8) !void {
        const last = o.lines.items[o.lines.items.len - 1];
        if (o.over) {
            o.over = false;
            o.text.shrinkRetainingCapacity(last);
            while (o.spans.items.len > 0 and o.spans.items[o.spans.items.len - 1].at > last) _ = o.spans.pop();
        }
        if (o.text.items.len - last > long) try o.lines.append(o.gpa, o.text.items.len);
        const n = o.spans.items.len;
        if (!std.meta.eql(if (n > 0) o.spans.items[n - 1].look else Look{}, o.look)) try o.spans.append(o.gpa, .{ .at = o.text.items.len, .look = o.look });
        try o.text.appendSlice(o.gpa, s);
    }

    fn halve(o: *Output) void {
        var l: usize = 0;
        while (l + 1 < o.lines.items.len and o.lines.items[l] < o.text.items.len / 2) l += 1;
        const cut = o.lines.items[l];
        o.text.replaceRangeAssumeCapacity(0, cut, "");
        o.lines.replaceRangeAssumeCapacity(0, l, &.{});
        for (o.lines.items) |*x| x.* -= cut;
        const k = o.lookAt(cut) -| 1;
        o.spans.replaceRangeAssumeCapacity(0, k, &.{});
        for (o.spans.items) |*x| x.at -|= cut;
        o.lost += l;
    }
};

/// The length of an escape code; 0 when it is not complete.
fn code(s: []const u8) usize {
    if (s.len < 2) return 0;
    switch (s[1]) {
        '[' => for (s[2..], 2..) |c, i| {
            if (c >= 0x40 and c <= 0x7e) return i + 1;
        },
        ']', 'P', '_', '^' => for (s[2..], 2..) |c, i| {
            if (c == 7) return i + 1;
            if (c == '\\' and s[i - 1] == 0x1b) return i + 1;
        },
        '(', ')', '#' => return if (s.len > 2) 3 else 0,
        else => return 2,
    }
    return 0;
}

fn paint(l: *Look, codes: []const u8) void {
    var it = std.mem.splitAny(u8, codes, ";:");
    while (it.next()) |x| {
        const n = std.fmt.parseInt(u8, if (x.len == 0) "0" else x, 10) catch return;
        switch (n) {
            0 => l.* = .{},
            1 => l.bold = true,
            2 => l.dim = true,
            3 => l.italic = true,
            22 => {
                l.bold = false;
                l.dim = false;
            },
            23 => l.italic = false,
            30...37 => l.fg = n - 29,
            90...97 => l.fg = n - 81,
            39 => l.fg = 0,
            38, 48 => {
                const how = it.next() orelse return;
                var v: [3]u8 = @splat(0);
                const many: usize = if (std.mem.eql(u8, how, "5")) 1 else 3;
                for (v[0..many]) |*c| c.* = std.fmt.parseInt(u8, it.next() orelse return, 10) catch 0;
                if (n == 48) continue;
                l.fg = if (many == 3) rgb(v[0], v[1], v[2]) else if (v[0] < 16) @as(u32, v[0]) + 1 else if (v[0] < 232) cube: {
                    const c = v[0] - 16;
                    const steps = [_]u8{ 0, 95, 135, 175, 215, 255 };
                    break :cube rgb(steps[c / 36], steps[c / 6 % 6], steps[c % 6]);
                } else grey: {
                    const g = 8 + 10 * (v[0] - 232);
                    break :grey rgb(g, g, g);
                };
            },
            else => {},
        }
    }
}
fn rgb(r: u32, g: u32, b: u32) u32 {
    return 1 << 24 | r << 16 | g << 8 | b;
}

pub const Link = struct { lo: usize, hi: usize, path: [2]usize, line: usize, col: usize };

/// The next place in a file that `s` names, like `src/a.zig:3:5`.
pub fn link(s: []const u8, from: usize) ?Link {
    var i = from;
    while (i < s.len) : (i += 1) {
        // Python has its own way.
        if (std.mem.startsWith(u8, s[i..], "File \"")) if (std.mem.findPos(u8, s, i + 6, "\", line ")) |q| {
            const n = number(s, q + 8);
            if (n[1] > q + 8 and std.mem.findScalar(u8, s[i + 6 .. q], '"') == null) return .{ .lo = i + 6, .hi = n[1], .path = .{ i + 6, q }, .line = n[0], .col = 0 };
        };
        if (s[i] != ':') continue;
        const l = number(s, i + 1);
        if (l[1] == i + 1 or l[0] == 0) continue;
        var lo = i;
        while (lo > from and std.mem.findScalar(u8, " \t\"'`()[]{}<>|,=", s[lo - 1]) == null) lo -= 1;
        // A drive or address is no file.
        const p = s[lo..i];
        const dot = std.mem.findScalarLast(u8, p, '.') orelse continue;
        if (dot + 1 >= p.len or !std.ascii.isAlphabetic(p[dot + 1]) or std.mem.find(u8, p, "://") != null or std.mem.findScalar(u8, p[dot..], '/') != null) continue;
        var hi = l[1];
        var col: usize = 0;
        if (hi < s.len and s[hi] == ':') {
            const c = number(s, hi + 1);
            if (c[1] > hi + 1) {
                col = c[0];
                hi = c[1];
            }
        }
        return .{ .lo = lo, .hi = hi, .path = .{ lo, i }, .line = l[0], .col = col };
    }
    return null;
}
fn number(s: []const u8, at: usize) [2]usize {
    var i = at;
    var n: usize = 0;
    while (i < s.len and std.ascii.isDigit(s[i]) and i < at + 9) : (i += 1) n = n * 10 + s[i] - '0';
    return .{ n, i };
}

const Chunk = struct { next: ?*Chunk = null, bytes: []u8 };

/// A program that runs. Its thread reads what it prints.
pub const Job = struct {
    gpa: Allocator,
    io: std.Io,
    child: std.process.Child,
    pipe: i32,
    bell: i32,
    wake: i32,
    head: std.atomic.Value(?*Chunk) = .init(null),
    held: std.atomic.Value(usize) = .init(0),
    quit: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// Taken from the thread, the oldest first.
    ready: ?*Chunk = null,
    end: ?std.process.Child.Term = null,
    thread: ?std.Thread = null,
    pid: i32,

    fn work(j: *Job) void {
        j.read();
        j.end = j.child.wait(j.io) catch null;
        j.done.store(true, .release);
        ring(j.wake);
    }
    fn read(j: *Job) void {
        var tmp: [64 << 10]u8 = undefined;
        var fds = [_]linux.pollfd{ .{ .fd = j.pipe, .events = linux.POLL.IN, .revents = 0 }, .{ .fd = j.bell, .events = linux.POLL.IN, .revents = 0 } };
        while (!j.quit.load(.acquire)) {
            const full = j.held.load(.acquire) > ahead;
            fds[0].fd = if (full) -1 else j.pipe;
            switch (linux.errno(linux.poll(&fds, 2, if (full) 5 else -1))) {
                .SUCCESS => {},
                .INTR => continue,
                else => return,
            }
            if (fds[1].revents != 0) return;
            if (full or fds[0].revents == 0) continue;
            const n = linux.read(j.pipe, &tmp, tmp.len);
            if (linux.errno(n) == .INTR or linux.errno(n) == .AGAIN) continue;
            if (linux.errno(n) != .SUCCESS or n == 0) return;
            const c = j.gpa.create(Chunk) catch return;
            c.* = .{ .bytes = j.gpa.dupe(u8, tmp[0..n]) catch return j.gpa.destroy(c) };
            _ = j.held.fetchAdd(n, .acq_rel);
            var old = j.head.load(.monotonic);
            while (true) {
                c.next = old;
                old = j.head.cmpxchgWeak(old, c, .release, .monotonic) orelse break;
            }
            // One call is enough for all that waits.
            if (old == null) ring(j.wake);
        }
    }
    /// Start a program and read `from`, which is closed at the end.
    pub fn start(a: *App, how: std.process.SpawnOptions, from: i32) !*Job {
        const bell = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(bell) != .SUCCESS) return error.SystemResources;
        errdefer _ = linux.close(@intCast(bell));
        const j = try a.gpa.create(Job);
        errdefer a.gpa.destroy(j);
        j.* = .{ .gpa = a.gpa, .io = a.io, .child = try std.process.spawn(a.io, how), .pipe = from, .bell = @intCast(bell), .wake = a.intel.client.wake, .pid = undefined };
        j.pid = @intCast(j.child.id.?);
        std.log.scoped(.run).info("{s} starts in {s}, process {d}", .{ how.argv[how.argv.len - 1], how.cwd.path, j.pid });
        errdefer j.child.kill(a.io);
        j.thread = try std.Thread.spawn(.{}, work, .{j});
        return j;
    }
    /// What was printed since the last call, one piece at a time.
    pub fn next(j: *Job) ?*Chunk {
        if (j.ready == null) {
            // The newest is first in what the thread leaves.
            var c = j.head.swap(null, .acquire);
            while (c) |x| {
                c = x.next;
                x.next = j.ready;
                j.ready = x;
            }
        }
        const x = j.ready orelse return null;
        j.ready = x.next;
        return x;
    }
    pub fn free(j: *Job, x: *Chunk) void {
        _ = j.held.fetchSub(x.bytes.len, .acq_rel);
        j.gpa.free(x.bytes);
        j.gpa.destroy(x);
    }
    pub fn waiting(j: *const Job) bool {
        return j.held.load(.acquire) > 0;
    }
    pub fn wait(j: *Job, ms: usize) void {
        for (0..ms / 10) |_| {
            if (j.done.load(.acquire)) return;
            j.io.sleep(.fromMilliseconds(10), .awake) catch return;
        }
    }
    pub fn signal(j: *Job, s: linux.SIG) void {
        if (!j.done.load(.acquire)) _ = linux.kill(-j.pid, s);
    }
    pub fn destroy(j: *Job) void {
        j.signal(.KILL);
        j.quit.store(true, .release);
        ring(j.bell);
        if (j.thread) |t| t.join();
        while (j.next()) |x| j.free(x);
        _ = linux.close(j.pipe);
        _ = linux.close(j.bell);
        j.gpa.destroy(j);
    }
};
fn ring(fd: i32) void {
    const one: u64 = 1;
    if (fd >= 0) _ = linux.write(fd, @ptrCast(&one), 8);
}

const Row = struct { lo: usize, hi: usize, y: i32 };

pub const State = struct {
    open: bool = false,
    out: Output,
    job: ?*Job = null,
    /// What runs, for running it again.
    arena: std.heap.ArenaAllocator,
    argv: []const []const u8 = &.{},
    cwd: []const u8 = "",
    title: []const u8 = "",
    /// The file in front when it was started.
    file: []const u8 = "",
    /// Files are being saved first.
    due: bool = false,
    began: i64 = 0,
    ended: i64 = 0,
    end: ?std.process.Child.Term = null,
    failed: bool = false,
    /// Asked to end, and when.
    asked: i64 = 0,
    stopped: bool = false,

    follow: bool = true,
    top: usize = 0,
    skip: usize = 0,
    box: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    rows: std.ArrayList(Row) = .empty,
    marked: [2]usize = .{ 0, 0 },
    second: i64 = 0,
    /// There is output that is not on the screen yet.
    unseen: bool = false,
    /// Names in the output that are files, by hash.
    known: std.AutoHashMapUnmanaged(u64, bool) = .empty,

    pub fn init(gpa: Allocator) State {
        return .{ .out = .{ .gpa = gpa }, .arena = .init(gpa) };
    }
    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.job) |j| j.destroy();
        s.out.deinit();
        s.rows.deinit(gpa);
        s.known.deinit(gpa);
        s.arena.deinit();
    }
};

// ---- what to run -----------------------------------------------------------

fn there(a: *App, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(a.io, path, .{}) catch return false;
    return true;
}
/// The nearest folder around `path`, inside the project, that has `name`.
fn above(a: *App, path: []const u8, name: []const u8) ?[]const u8 {
    var dir = std.fs.path.dirname(path);
    while (dir) |d| : (dir = std.fs.path.dirname(d)) {
        if (there(a, a.print("{s}/{s}", .{ d, name }))) return d;
        if (std.mem.eql(u8, d, a.root)) return null;
    }
    return null;
}
fn installed(a: *App, name: []const u8) bool {
    var it = std.mem.splitScalar(u8, a.env.get("PATH") orelse "", ':');
    while (it.next()) |d| if (d.len > 0 and there(a, a.print("{s}/{s}", .{ d, name }))) return true;
    return false;
}

const Plan = struct { argv: []const []const u8, cwd: []const u8, title: []const u8 };

fn planFile(a: *App, path: []const u8) !?Plan {
    const al = a.frame.allocator();
    const ext = std.fs.path.extension(path);
    const base = std.fs.path.basename(path);
    const stem = std.fs.path.stem(path);
    const within = files.relative(a.root, path);
    const dir = if (within != null) a.root else std.fs.path.dirname(path) orelse "/";
    const rel = within orelse base;
    const is = struct {
        fn is(e: []const u8, list: []const u8) bool {
            var it = std.mem.splitScalar(u8, list, ' ');
            while (it.next()) |x| if (std.mem.eql(u8, e, x)) return true;
            return false;
        }
    }.is;
    var argv: std.ArrayList([]const u8) = .empty;
    if (is(ext, ".zig")) {
        try argv.appendSlice(al, &.{ "zig", "run", rel });
    } else if (is(ext, ".rs")) {
        if (above(a, path, "Cargo.toml")) |root| {
            const in = std.fs.path.basename(std.fs.path.dirname(path) orelse "");
            try argv.appendSlice(al, &.{ "cargo", "run" });
            if (std.mem.eql(u8, in, "bin")) try argv.appendSlice(al, &.{ "--bin", stem });
            if (std.mem.eql(u8, in, "examples")) try argv.appendSlice(al, &.{ "--example", stem });
            return .{ .argv = argv.items, .cwd = root, .title = try std.mem.join(al, " ", argv.items) };
        }
        const exe = a.print("{s}/editz-{x}", .{ a.env.get("XDG_RUNTIME_DIR") orelse "/tmp", std.hash.Wyhash.hash(0, path) });
        try argv.appendSlice(al, &.{ "sh", "-c", "rustc --edition 2021 -o \"$2\" \"$1\" && { \"$2\"; e=$?; rm -f \"$2\"; exit $e; }", "sh", rel, exe });
        return .{ .argv = argv.items, .cwd = dir, .title = a.print("rustc {s}", .{rel}) };
    } else if (is(ext, ".js .mjs .cjs .jsx .ts .mts .cts .tsx")) {
        try argv.appendSlice(al, &.{ if (installed(a, "bun")) "bun" else "node", rel });
    } else if (is(ext, ".py")) {
        var exe: []const u8 = "python3";
        for ([_][]const u8{ ".venv/bin/python", "venv/bin/python" }) |p| if (above(a, path, p)) |d| {
            exe = a.print("{s}/{s}", .{ d, p });
            break;
        } else {} else if (a.env.get("VIRTUAL_ENV")) |v| exe = a.print("{s}/bin/python", .{v});
        try argv.appendSlice(al, &.{ exe, rel });
        return .{ .argv = argv.items, .cwd = dir, .title = a.print("python {s}", .{rel}) };
    } else if (is(ext, ".go")) {
        try argv.appendSlice(al, &.{ "go", "run", rel });
    } else if (is(ext, ".sh .bash")) {
        try argv.appendSlice(al, &.{ "bash", rel });
    } else if (is(ext, ".fish")) {
        try argv.appendSlice(al, &.{ "fish", rel });
    } else return null;
    return .{ .argv = argv.items, .cwd = dir, .title = try std.mem.join(al, " ", argv.items) };
}

fn planProject(a: *App, path: ?[]const u8) ?Plan {
    const from = path orelse a.print("{s}/x", .{a.root});
    const zig = above(a, from, "build.zig");
    const rust = above(a, from, "Cargo.toml");
    // The nearer of the two.
    if (zig != null and (rust == null or zig.?.len >= rust.?.len)) return .{ .argv = &.{ "zig", "build", "run" }, .cwd = zig.?, .title = "zig build run" };
    if (rust) |d| return .{ .argv = &.{ "cargo", "run" }, .cwd = d, .title = "cargo run" };
    return null;
}

/// Whether there is a way to run this file.
pub fn canRun(a: *App, whole: bool) bool {
    const d = a.file() orelse return whole and planProject(a, null) != null;
    if (whole) return planProject(a, d.path) != null;
    const p = d.path orelse return false;
    return (planFile(a, p) catch null) != null;
}

pub fn start(a: *App, whole: bool) !void {
    const s = &a.run;
    const d = a.file();
    const path = if (d) |x| x.path else null;
    const plan = (if (whole) planProject(a, path) else if (path) |p| try planFile(a, p) else null) orelse {
        if (whole) return a.say(false, "There is no build.zig or Cargo.toml here to run", .{});
        if (d != null and path == null) return a.say(false, "Save the file first, so that it can be run", .{});
        return a.say(false, "There is no known way to run this file", .{});
    };
    _ = s.arena.reset(.retain_capacity);
    const al = s.arena.allocator();
    const argv = try al.alloc([]const u8, plan.argv.len);
    for (argv, plan.argv) |*to, x| to.* = try al.dupe(u8, x);
    s.argv = argv;
    s.cwd = try al.dupe(u8, plan.cwd);
    s.title = try al.dupe(u8, plan.title);
    s.file = if (path) |p| try al.dupe(u8, p) else "";
    try again(a);
}

pub fn again(a: *App) anyerror!void {
    const s = &a.run;
    if (s.argv.len == 0) return start(a, false);
    // What runs is what is on the screen.
    s.due = false;
    for (a.docs.items) |d| if (d.path != null and d.dirty() and d.image == null and partOf(a, d)) {
        if (!try a.save(d, false)) return;
    };
    show(a);
    s.due = true;
    _ = try tick(a);
}

/// Whether a file with changes may matter to what runs: the program itself and
/// what it may read. Notes and other texts stay as they are.
fn partOf(a: *const App, d: *const Doc) bool {
    const p = d.path.?;
    if (std.mem.eql(u8, p, a.run.file)) return true;
    if (files.relative(a.root, p) == null and files.relative(a.run.cwd, p) == null) return false;
    return !d.lang.bare() and !std.mem.eql(u8, d.lang.name, "Markdown");
}

/// Another project was opened.
pub fn forget(a: *App) void {
    const s = &a.run;
    if (s.job) |j| {
        j.signal(.TERM);
        j.destroy();
    }
    s.job = null;
    s.due = false;
    s.open = false;
    s.argv = &.{};
    s.out.clear();
    s.known.clearRetainingCapacity();
}

fn launch(a: *App) !void {
    const s = &a.run;
    if (s.job) |j| {
        j.signal(.TERM);
        var n: usize = 0;
        while (n < 20 and !j.done.load(.acquire)) : (n += 1) a.io.sleep(.fromMilliseconds(10), .awake) catch break;
        j.destroy();
        s.job = null;
    }
    s.out.clear();
    s.known.clearRetainingCapacity();
    s.marked = .{ 0, 0 };
    s.follow = true;
    s.top = 0;
    s.skip = 0;
    s.end = null;
    s.failed = false;
    s.asked = 0;
    s.stopped = false;
    s.began = a.t.now();
    s.ended = s.began;
    s.second = 0;
    spawn(a) catch |e| {
        s.failed = true;
        try s.out.add(switch (e) {
            error.FileNotFound => a.print("{s} is not installed, or not in PATH\n", .{s.argv[0]}),
            else => a.print("Cannot start {s}: {s}\n", .{ s.argv[0], @errorName(e) }),
        });
    };
}

fn spawn(a: *App) !void {
    const s = &a.run;
    var env = try a.env.clone(a.gpa);
    defer env.deinit();
    // Colors, and every line as soon as it is printed.
    for ([_][2][]const u8{ .{ "FORCE_COLOR", "1" }, .{ "CLICOLOR_FORCE", "1" }, .{ "CARGO_TERM_COLOR", "always" }, .{ "CARGO_TERM_PROGRESS_WHEN", "never" }, .{ "PYTHONUNBUFFERED", "1" }, .{ "PWD", s.cwd } }) |x| try env.put(x[0], x[1]);
    _ = env.swapRemove("NO_COLOR");
    var ends: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&ends, .{ .CLOEXEC = true })) != .SUCCESS) return error.SystemResources;
    errdefer _ = linux.close(ends[0]);
    const to: std.Io.File = .{ .handle = ends[1], .flags = .{ .nonblocking = false } };
    defer to.close(a.io);
    s.job = try Job.start(a, .{ .argv = s.argv, .cwd = .{ .path = s.cwd }, .environ_map = &env, .stdin = .ignore, .stdout = .{ .file = to }, .stderr = .{ .file = to }, .pgid = 0 }, ends[0]);
}

pub fn stop(a: *App) void {
    const s = &a.run;
    const j = s.job orelse return;
    // Asking twice ends it for certain.
    j.signal(if (s.asked == 0) .TERM else .KILL);
    s.stopped = true;
    if (s.asked == 0) s.asked = a.t.now();
}

pub fn patience(a: *App) i32 {
    const s = &a.run;
    if (s.due) return 30;
    const j = s.job orelse return 1000;
    if (s.unseen or j.held.load(.acquire) > 0) return @intCast(std.math.clamp(frame - (a.t.now() - a.last_draw), 1, frame));
    return if (s.asked != 0) 100 else @intCast(1000 - @mod(a.t.now() - s.began, 1000));
}

pub fn tick(a: *App) !bool {
    const s = &a.run;
    if (s.due) {
        for (a.docs.items) |d| if (d.job != null) return false;
        s.due = false;
        try launch(a);
        return true;
    }
    const j = s.job orelse return false;
    var changed = false;
    const done = j.done.load(.acquire);
    while (j.next()) |x| {
        const lost = s.out.lost;
        s.out.add(x.bytes) catch {};
        j.free(x);
        if (s.out.lost != lost) {
            s.top -|= s.out.lost - lost;
            s.marked = .{ 0, 0 };
        }
        s.unseen = s.open;
    }
    // Often enough for the eye.
    if (s.unseen and a.t.now() - a.last_draw >= frame) {
        s.unseen = false;
        changed = true;
    }
    if (done) {
        s.ended = a.t.now();
        s.end = j.end;
        j.destroy();
        s.job = null;
        s.unseen = false;
        a.git.stale = true;
        _ = try a.checkDisk();
        return true;
    }
    if (s.asked != 0 and a.t.now() - s.asked > 1500) j.signal(.KILL);
    const now = @divFloor(a.t.now() - s.began, 1000);
    if (now != s.second) {
        s.second = now;
        changed = true;
    }
    return changed;
}

// ---- using it --------------------------------------------------------------

pub fn click(a: *App, x: Act, times: usize) !void {
    const s = &a.run;
    switch (x.do) {
        .nothing => {},
        .open => show(a),
        .close => s.open = false,
        .stop => stop(a),
        .again => try again(a),
        .copy => {
            try a.toClipboard(s.out.text.items);
            a.say(false, "Copied the output", .{});
        },
        .edge => a.drag = .run_edge,
        .text => {
            const at = spot(a);
            s.marked = .{ at, at };
            if (times == 2) {
                const t = s.out.text.items;
                var lo = @min(at, t.len);
                var hi = lo;
                while (lo > 0 and part(t[lo - 1])) lo -= 1;
                while (hi < t.len and part(t[hi])) hi += 1;
                s.marked = .{ lo, hi };
            } else if (times == 3) {
                for (0..s.out.count()) |i| {
                    const l = s.out.line(i);
                    if (at >= l[0] and at <= l[1]) s.marked = l;
                }
            } else a.drag = .run_text;
        },
        .link => {
            for (0..s.out.count()) |i| {
                const l = s.out.line(i);
                if (x.at < l[0] or x.at > l[1]) continue;
                const str = s.out.text.items[l[0]..l[1]];
                var from: usize = 0;
                while (link(str, from)) |k| : (from = k.hi) if (l[0] + k.lo == x.at) {
                    const p = try a.gpa.dupe(u8, find(a, str[k.path[0]..k.path[1]]) orelse return);
                    defer a.gpa.free(p);
                    a.focus = .code;
                    try a.openAt(p, k.line);
                    if (k.col > 1) if (a.doc()) |d| a.jump(d, k.line - 1, k.col - 1, 0);
                    return;
                };
            }
        },
    }
}
fn part(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

/// Where the file is that a program calls `name`.
fn find(a: *App, name: []const u8) ?[]const u8 {
    if (std.fs.path.isAbsolute(name)) return if (there(a, name)) name else null;
    for ([_][]const u8{ a.run.cwd, a.root }) |d| {
        const p = std.fs.path.resolve(a.frame.allocator(), &.{ d, name }) catch return null;
        if (there(a, p)) return p;
    }
    return null;
}
fn real(a: *App, name: []const u8) bool {
    const s = &a.run;
    const h = std.hash.Wyhash.hash(0, name);
    if (s.known.get(h)) |x| return x;
    const x = find(a, name) != null;
    s.known.put(a.gpa, h, x) catch {};
    return x;
}

/// The text under the mouse.
fn spot(a: *App) usize {
    const s = &a.run;
    const y: i32 = @intFromFloat(@floor(a.mouse.y / a.t.ch));
    const x: i32 = @intFromFloat(@round(a.mouse.x / a.t.cw));
    if (s.rows.items.len == 0) return 0;
    for (s.rows.items) |r| {
        if (r.y < y) continue;
        if (r.y > y) return r.lo;
        var w: i32 = s.box.x + 2;
        var i = r.lo;
        while (i < r.hi) {
            const c = term.decodeChar(s.out.text.items[i..r.hi]);
            const n = term.charWidth(c.cp);
            if (w + n > x) break;
            w += n;
            i += c.len;
        }
        return i;
    }
    return s.rows.items[s.rows.items.len - 1].hi;
}
pub fn dragText(a: *App) void {
    const s = &a.run;
    const y = a.mouse.y / a.t.ch;
    if (y < @as(f32, @floatFromInt(s.box.y + 1))) scroll(a, true, 1) else if (y >= @as(f32, @floatFromInt(s.box.y + s.box.h))) scroll(a, false, 1);
    s.marked[1] = spot(a);
}
pub fn dragEdge(a: *App) void {
    const s = &a.run;
    const y: i32 = @intFromFloat(@round(a.mouse.y / a.t.ch));
    const rows = std.math.clamp(s.box.y + s.box.h - y, 3, @max(@as(i32, @intCast(a.t.rows)) - 8, 3));
    if (rows == s.box.h) return;
    if (a.filled == .terminal) a.filled = .none;
    a.set.terminal_height = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(rows)) * a.t.ch / a.t.scale), 60, 2000));
}
/// Copy what is marked. False when nothing is.
pub fn copy(a: *App) !bool {
    const s = &a.run;
    if (!s.open or s.marked[0] == s.marked[1]) return false;
    try a.toClipboard(s.out.text.items[@min(s.marked[0], s.marked[1])..@max(s.marked[0], s.marked[1])]);
    a.say(false, "Copied", .{});
    return true;
}

/// The end of the row that begins at `at`.
fn wrap(t: []const u8, at: usize, hi: usize, w: i32) usize {
    var i = at;
    var n: i32 = 0;
    while (i < hi) {
        const c = term.decodeChar(t[i..hi]);
        n += term.charWidth(c.cp);
        if (n > w and i > at) break;
        i += c.len;
    }
    return i;
}
fn rowsOf(s: *const State, l: [2]usize, w: i32) usize {
    var n: usize = 1;
    var i = wrap(s.out.text.items, l[0], l[1], w);
    while (i < l[1]) : (n += 1) i = wrap(s.out.text.items, i, l[1], w);
    return n;
}
fn inside(s: *const State) [2]i32 {
    return .{ @max(s.box.w - 4, 1), @max(s.box.h - 1, 1) };
}

pub fn scroll(a: *App, up: bool, by: usize) void {
    const s = &a.run;
    const n = s.out.count();
    if (n == 0) return;
    const w = inside(s)[0];
    for (0..by) |_| if (up) {
        s.follow = false;
        if (s.skip > 0) s.skip -= 1 else if (s.top > 0) {
            s.top -= 1;
            s.skip = rowsOf(s, s.out.line(s.top), w) - 1;
        }
    } else {
        s.skip += 1;
        if (s.skip >= rowsOf(s, s.out.line(@min(s.top, n - 1)), w)) {
            s.skip = 0;
            s.top += 1;
        }
    };
}
/// The first row of the last screen.
fn end(s: *const State, w: i32, h: i32) [2]usize {
    var left: usize = @intCast(h);
    var i = s.out.count();
    while (i > 0) {
        i -= 1;
        const n = rowsOf(s, s.out.line(i), w);
        if (n >= left) return .{ i, n - left };
        left -= n;
    }
    return .{ 0, 0 };
}

/// There is one panel at the bottom, for this or for the terminal.
pub fn show(a: *App) void {
    if (a.set.terminal_dock == .bottom) terminal.hide(a);
    if (a.filled == .view) a.filled = .none;
    a.run.open = true;
}
pub fn height(a: *const App, room: i32, shell: bool) i32 {
    if (!a.run.open and !shell or room < 10) return 0;
    // The tabs of files stay, as the window's own buttons are beside them.
    if (shell and a.filled == .terminal) return room - 1;
    return std.math.clamp(@as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(a.set.terminal_height)) * a.t.scale / a.t.ch))), 3, room - 6);
}

fn tint(a: *const App, l: Look) Color {
    const f = a.th;
    const base = if (l.fg == 0) f.fg.mix(f.bg, 0.12) else if (l.fg >= 1 << 24) Color.hex(@intCast(l.fg & 0xffffff)) else switch ((l.fg - 1) % 8) {
        0 => f.faint,
        1 => f.failure,
        2 => f.good,
        3 => f.warn,
        4 => f.accent,
        5 => a.codeStyle(.keyword).fg,
        6 => a.codeStyle(.escape).fg,
        else => f.fg,
    };
    return if (l.dim) base.mix(f.bg, 0.4) else base;
}

fn took(a: *App, ms: i64) []const u8 {
    const s: f64 = @as(f64, @floatFromInt(ms)) / 1000;
    if (ms < 60_000) return a.print("{d:.1} s", .{s});
    return a.print("{d} min {d} s", .{ @divFloor(ms, 60_000), @divFloor(@mod(ms, 60_000), 1000) });
}

pub fn draw(a: *App, b: Box) void {
    const s = &a.run;
    const f = a.th;
    const k = a.u();
    s.box = b;
    const r = a.toEdge(b);
    a.shape(.under, .{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, @splat(0), if (a.hovered(.{ .run = .{ .do = .edge } }) or a.drag == .run_edge) f.accent else f.border);
    a.hit(b, .{ .run = .{ .do = .text } });
    const head: Box = .{ .x = b.x, .y = b.y, .w = b.w, .h = 1 };
    a.hit(head, .{ .run = .{ .do = .nothing } });
    if (!a.t.graphics) for (0..@intCast(b.w)) |i| if (a.cell(b.x + @as(i32, @intCast(i)), b.y)) |c| {
        c.style.bg = f.card.mix(f.fg, 0.08);
    };

    // The name, how it goes, and what can be done.
    const running = s.job != null or s.due;
    const bad = s.failed or !running and !s.stopped and (s.end == null or s.end.? != .exited or s.end.?.exited != 0);
    a.sym(.under, b.x + 1, b.y, if (running) .play else if (s.stopped) .stop else if (bad) .failure else .circle_check, if (running) f.accent else if (s.stopped) f.dim else if (bad) f.failure else f.good, if (running) "▶" else if (bad) "×" else "✓");
    var x = b.x + 4;
    x += a.t.put(x, b.y, @max(b.w - 40, 10), .{ .fg = f.fg }, s.title) + 2;
    const news = if (running) a.print("{d} s", .{@max(s.second, 0)}) else if (s.stopped) a.print("Stopped after {s}", .{took(a, s.ended - s.began)}) else if (s.failed) "Not started" else if (s.end) |e| switch (e) {
        .exited => |c| if (c == 0) took(a, s.ended - s.began) else a.print("Exit code {d} after {s}", .{ c, took(a, s.ended - s.began) }),
        .signal => |c| a.print("Crashed ({s}) after {s}", .{ std.enums.tagName(@TypeOf(c), c) orelse "signal", took(a, s.ended - s.began) }),
        else => "Ended",
    } else "Ended";
    _ = a.put(x, b.y, @max(b.x + b.w - 18 - x, 0), if (bad) f.failure else f.dim, news);
    x = b.x + b.w - 17;
    if (running) a.symButton(.under, x, b.y, .stop, false, .{ .run = .{ .do = .stop } }, "■");
    a.symButton(.under, x + 4, b.y, .restart, false, .{ .run = .{ .do = .again } }, "↻");
    a.symButton(.under, x + 8, b.y, .copy, false, .{ .run = .{ .do = .copy } }, "⧉");
    a.symButton(.under, x + 12, b.y, .close, false, .{ .run = .{ .do = .close } }, "×");

    const size = inside(s);
    const w = size[0];
    const h = size[1];
    s.rows.clearRetainingCapacity();
    const n = s.out.count();
    const last = end(s, w, h);
    if (s.follow or s.top > last[0] or s.top == last[0] and s.skip >= last[1]) {
        s.top = last[0];
        s.skip = last[1];
        s.follow = true;
    }
    if (n == 0 and !running) _ = a.put(b.x + 2, b.y + 1, w, f.faint, "It printed nothing");
    const mark = [2]usize{ @min(s.marked[0], s.marked[1]), @max(s.marked[0], s.marked[1]) };
    const t = s.out.text.items;
    var y = b.y + 1;
    var i = s.top;
    var skip = s.skip;
    while (i < n and y < b.y + b.h) : (i += 1) {
        const l = s.out.line(i);
        const str = t[l[0]..l[1]];
        const first = y;
        const seen = s.rows.items.len;
        var lo = l[0];
        while (true) {
            const hi = wrap(t, lo, l[1], w);
            if (skip > 0) skip -= 1 else {
                s.rows.append(a.gpa, .{ .lo = lo, .hi = hi, .y = y }) catch return;
                y += 1;
            }
            lo = hi;
            if (lo >= l[1] or y >= b.y + b.h) break;
        }
        skip = 0;
        _ = first;
        for (s.rows.items[seen..]) |row| {
            if (mark[1] > row.lo and mark[0] <= row.hi and mark[0] != mark[1]) {
                const from = @max(mark[0], row.lo);
                const upto = @min(mark[1], row.hi);
                const at: Box = .{ .x = b.x + 2 + term.width(t[row.lo..from]), .y = row.y, .w = term.width(t[from..upto]) + @as(i32, @intFromBool(mark[1] > row.hi)), .h = 1 };
                a.shape(.under, a.px(at), @splat(0), f.selection);
            }
            var at = row.lo;
            var px = b.x + 2;
            var which = s.out.lookAt(at);
            while (at < row.hi) {
                const upto = if (which < s.out.spans.items.len) @min(s.out.spans.items[which].at, row.hi) else row.hi;
                const look: Look = if (which == 0) .{} else s.out.spans.items[which - 1].look;
                px += a.t.put(px, row.y, w, .{ .fg = tint(a, look), .bold = look.bold, .italic = look.italic }, t[at..upto]);
                at = upto;
                which += 1;
            }
        }
        // Places in files can be pressed.
        var from: usize = 0;
        while (link(str, from)) |x1| : (from = x1.hi) {
            if (!real(a, str[x1.path[0]..x1.path[1]])) continue;
            const act: ui.Act = .{ .run = .{ .do = .link, .at = l[0] + x1.lo } };
            const over = a.hovered(act);
            for (s.rows.items[seen..]) |row| {
                const p = @max(l[0] + x1.lo, row.lo);
                const q = @min(l[0] + x1.hi, row.hi);
                if (p >= q) continue;
                const at: Box = .{ .x = b.x + 2 + term.width(t[row.lo..p]), .y = row.y, .w = term.width(t[p..q]), .h = 1 };
                a.hit(at, act);
                for (0..@intCast(at.w)) |c| if (a.cell(at.x + @as(i32, @intCast(c)), at.y)) |cell| {
                    cell.style.underline = true;
                    if (over) cell.style.fg = f.accent;
                };
            }
        }
    }
    if (last[0] > 0) {
        const track = a.px(.{ .x = b.x + b.w - 1, .y = b.y + 1, .w = 1, .h = b.h - 1 });
        a.addBar(.{ .of = .run }, track, false, s.top, last[0], @as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(last[0] + @as(usize, @intCast(h)))));
    }
    // The edge is easier to take when it is thicker than it looks.
    a.hitRect(.{ .x = r.x, .y = r.y - 3 * k, .w = r.w, .h = 6 * k }, .{ .run = .{ .do = .edge } });
}

/// Shown at the bottom while the panel is closed. Returns its width.
pub fn drawChip(a: *App, x: i32, y: i32) i32 {
    const s = &a.run;
    if (s.open or s.job == null) return 0;
    const act: ui.Act = .{ .run = .{ .do = .open } };
    const n = @min(term.width(s.title), 30);
    const at: Box = .{ .x = x, .y = y, .w = n + 5, .h = 1 };
    const over = a.hovered(act);
    if (over) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), a.th.bg.mix(a.th.fg, 0.12));
    a.sym(.under, x + 1, y, .play, a.th.good, "▶");
    _ = a.put(x + 4, y, n, if (over) a.th.fg else a.th.dim, s.title);
    a.hit(at, act);
    return n + 6;
}

const testing = std.testing;
test "printed text" {
    var o: Output = .{ .gpa = testing.allocator };
    defer o.deinit();
    const all = "a\x1b[1;31mred\x1b[0m\tb\r\nold\rnew\n\x1b]8;;http://x\x1b\\é\x1b[38;5;196mz\x1b[2Kq";
    // The same in one piece and byte by byte.
    for (0..2) |k| {
        o.clear();
        if (k == 0) try o.add(all) else for (0..all.len) |i| try o.add(all[i..][0..1]);
        try testing.expectEqualStrings("ared    b\nnew\nézq", o.text.items);
        try testing.expectEqual(3, o.count());
        try testing.expectEqual(1, o.spans.items[0].at);
        try testing.expectEqual(2, o.spans.items[0].look.fg);
        try testing.expect(o.spans.items[0].look.bold);
        try testing.expectEqual(rgb(255, 0, 0), o.look.fg);
    }
    try testing.expectEqualStrings("new", o.text.items[o.line(1)[0]..o.line(1)[1]]);
    o.clear();
    for (0..300_000) |_| try o.add("0123456789abcdef\n");
    try testing.expect(o.text.items.len <= most and o.text.items.len > most / 3);
    try testing.expectEqualStrings("0123456789abcdef", o.text.items[o.line(0)[0]..o.line(0)[1]]);
    try testing.expectEqual(300_000, o.lost + o.count());
}
test "places in files" {
    const s = "error at src/a.zig:12:5: no; File \"/x y/b.py\", line 7, in f (c.js:3)";
    const one = link(s, 0).?;
    try testing.expectEqualStrings("src/a.zig", s[one.path[0]..one.path[1]]);
    try testing.expectEqual(12, one.line);
    try testing.expectEqual(5, one.col);
    const two = link(s, one.hi).?;
    try testing.expectEqualStrings("/x y/b.py", s[two.path[0]..two.path[1]]);
    try testing.expectEqual(7, two.line);
    const three = link(s, two.hi).?;
    try testing.expectEqualStrings("c.js", s[three.path[0]..three.path[1]]);
    try testing.expectEqual(null, link(s, three.hi));
    try testing.expectEqual(null, link("http://localhost.com:3000 at 12:30 and :5", 0));
}
