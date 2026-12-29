//! The project on disk: the sidebar's tree, a background list of every file
//! for the file picker, and background text search through all of them.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Finder = @import("../text/finder.zig").Finder;
const Query = @import("../text/finder.zig").Query;
const text = @import("../text/text.zig");

const skip = [_][]const u8{ ".git", ".hg", ".svn", ".jj", ".zig-cache", "zig-cache", "zig-out", "node_modules", "target", "__pycache__", ".venv", "venv", ".next", ".turbo", ".cache", ".mypy_cache", ".pytest_cache", ".gradle", ".idea", "dist-newstyle" };

pub fn skipped(name: []const u8) bool {
    for (skip) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

pub const Row = struct {
    path: []const u8,
    name: []const u8,
    depth: u16,
    dir: bool,
    open: bool,
    /// Build output and the like, shown dimmed.
    quiet: bool,
};

pub const Tree = struct {
    gpa: Allocator,
    io: Io,
    root: []const u8,
    arena: std.heap.ArenaAllocator,
    rows: []Row = &.{},
    expanded: std.StringHashMapUnmanaged(void) = .empty,
    hash: u64 = 0,
    /// Also list names that start with a dot.
    hidden: bool = true,
    /// Whether the root itself, the first row, is closed.
    folded: bool = false,

    pub fn init(gpa: Allocator, io: Io, root: []const u8) Tree {
        return .{ .gpa = gpa, .io = io, .root = root, .arena = .init(gpa) };
    }

    pub fn deinit(t: *Tree) void {
        var it = t.expanded.keyIterator();
        while (it.next()) |k| t.gpa.free(k.*);
        t.expanded.deinit(t.gpa);
        t.arena.deinit();
    }

    pub fn setOpen(t: *Tree, path: []const u8, open: bool) !void {
        if (std.mem.eql(u8, path, t.root)) {
            t.folded = !open;
            return;
        }
        if (!open) {
            if (t.expanded.fetchRemove(path)) |kv| t.gpa.free(kv.key);
        } else if (!t.expanded.contains(path)) {
            const p = try t.gpa.dupe(u8, path);
            errdefer t.gpa.free(p);
            try t.expanded.put(t.gpa, p, {});
        }
    }

    /// Open every folder above `path`.
    pub fn reveal(t: *Tree, path: []const u8) !void {
        if (relative(t.root, path) == null) return;
        t.folded = false;
        var dir = std.fs.path.dirname(path) orelse return;
        while (dir.len > t.root.len) {
            try t.setOpen(dir, true);
            dir = std.fs.path.dirname(dir) orelse break;
        }
    }

    /// Read the open folders again. True when something looks different.
    pub fn refresh(t: *Tree) !bool {
        var arena: std.heap.ArenaAllocator = .init(t.gpa);
        errdefer arena.deinit();
        var rows: std.ArrayList(Row) = .empty;
        const own = try arena.allocator().dupe(u8, t.root);
        const base = std.fs.path.basename(own);
        try rows.append(arena.allocator(), .{ .path = own, .name = if (base.len > 0) base else own, .depth = 0, .dir = true, .open = !t.folded, .quiet = false });
        if (!t.folded) try t.walk(arena.allocator(), &rows, t.root, 1);
        var h: std.hash.Wyhash = .init(0);
        for (rows.items) |r| {
            h.update(r.path);
            h.update(&.{ @intFromBool(r.dir), @intFromBool(r.open), 0 });
        }
        const hash = h.final();
        if (hash == t.hash) {
            arena.deinit();
            return false;
        }
        t.arena.deinit();
        t.arena = arena;
        t.rows = rows.items;
        t.hash = hash;
        return true;
    }

    fn walk(t: *Tree, a: Allocator, rows: *std.ArrayList(Row), path: []const u8, depth: u16) !void {
        var dir = Io.Dir.openDirAbsolute(t.io, path, .{ .iterate = true }) catch return;
        defer dir.close(t.io);
        var here: std.ArrayList(Row) = .empty;
        var it = dir.iterate();
        while (it.next(t.io) catch null) |e| {
            if (std.mem.eql(u8, e.name, ".git") or here.items.len >= 20_000) continue;
            if (!t.hidden and e.name[0] == '.') continue;
            const p = try std.fs.path.join(a, &.{ path, e.name });
            const is_dir = e.kind == .directory or (e.kind == .sym_link and if (dir.statFile(t.io, e.name, .{})) |st| st.kind == .directory else |_| false);
            try here.append(a, .{
                .path = p,
                .name = p[p.len - e.name.len ..],
                .depth = depth,
                .dir = is_dir,
                .open = is_dir and t.expanded.contains(p),
                .quiet = skipped(e.name),
            });
        }
        std.mem.sort(Row, here.items, {}, struct {
            fn less(_: void, x: Row, y: Row) bool {
                if (x.dir != y.dir) return x.dir;
                return switch (std.ascii.orderIgnoreCase(x.name, y.name)) {
                    .eq => std.mem.lessThan(u8, x.name, y.name),
                    else => |o| o == .lt,
                };
            }
        }.less);
        for (here.items) |r| {
            try rows.append(a, r);
            if (r.open and depth < 40) try t.walk(a, rows, r.path, depth + 1);
        }
    }
};

/// `path` below `root`, or null when it is elsewhere.
pub fn relative(root: []const u8, path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, path, root)) return null;
    if (std.mem.eql(u8, root, "/")) return path[1..];
    if (path.len <= root.len or path[root.len] != '/') return null;
    return path[root.len + 1 ..];
}

/// A list that one thread appends to while another reads.
fn Feed(comptime T: type) type {
    return struct {
        const Self = @This();
        items: []T,
        n: std.atomic.Value(usize) = .init(0),

        fn push(f: *Self, x: T) bool {
            const i = f.n.load(.monotonic);
            if (i == f.items.len) return false;
            f.items[i] = x;
            f.n.store(i + 1, .release);
            return true;
        }
        pub fn slice(f: *const Self) []const T {
            return f.items[0..f.n.load(.acquire)];
        }
    };
}

/// Lists every file under a folder, relative to it.
pub const Walker = struct {
    gpa: Allocator,
    io: Io,
    root: []const u8,
    arena: std.heap.ArenaAllocator,
    found: Feed([]const u8),
    stop: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    pub fn start(gpa: Allocator, io: Io, root: []const u8) !*Walker {
        const w = try gpa.create(Walker);
        errdefer gpa.destroy(w);
        w.* = .{ .gpa = gpa, .io = io, .root = root, .arena = .init(gpa), .found = .{ .items = try gpa.alloc([]const u8, 300_000) } };
        errdefer gpa.free(w.found.items);
        w.thread = try std.Thread.spawn(.{}, run, .{w});
        return w;
    }

    pub fn destroy(w: *Walker) void {
        w.stop.store(true, .monotonic);
        if (w.thread) |t| t.join();
        w.arena.deinit();
        w.gpa.free(w.found.items);
        w.gpa.destroy(w);
    }

    fn run(w: *Walker) void {
        defer w.done.store(true, .release);
        w.walk() catch {};
    }

    /// Breadth first, so nearby files come up first.
    fn walk(w: *Walker) !void {
        const a = w.arena.allocator();
        var queue: std.ArrayList([]const u8) = .empty;
        try queue.append(a, "");
        var i: usize = 0;
        while (i < queue.items.len) : (i += 1) {
            const rel = queue.items[i];
            const abs = try std.fs.path.join(w.gpa, &.{ w.root, rel });
            defer w.gpa.free(abs);
            var dir = Io.Dir.openDirAbsolute(w.io, abs, .{ .iterate = true }) catch continue;
            defer dir.close(w.io);
            var it = dir.iterate();
            while (it.next(w.io) catch null) |e| {
                if (w.stop.load(.monotonic)) return;
                if (e.kind == .directory) {
                    if (skipped(e.name)) continue;
                    try queue.append(a, try std.fs.path.join(a, &.{ rel, e.name }));
                } else if (e.kind == .file or e.kind == .sym_link) {
                    if (!w.found.push(try std.fs.path.join(a, &.{ rel, e.name }))) return;
                }
            }
        }
    }
};

pub const Match = struct { path: []const u8, line: usize, col: usize, len: usize, text: []const u8, mark: usize };

/// Searches the text of every file a walker finds.
pub const Grep = struct {
    gpa: Allocator,
    io: Io,
    walker: *Walker,
    q: Query,
    arena: std.heap.ArenaAllocator,
    found: Feed(Match),
    stop: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// Files over `most` that were not searched.
    large: std.atomic.Value(u32) = .init(0),
    thread: ?std.Thread = null,
    /// Open files with changes: what is on the screen counts, not the disk.
    live: []const Live = &.{},
    pub const most = 16 << 20;
    pub const Live = struct { path: []const u8, text: []const u8 };

    pub fn start(gpa: Allocator, io: Io, walker: *Walker, needle: []const u8, like: *const Finder, live: []const Live) !*Grep {
        const g = try gpa.create(Grep);
        errdefer gpa.destroy(g);
        var q: Query = .{ .gpa = gpa };
        errdefer q.deinit();
        try q.set(needle, like.ignores(needle), like.word, like.regex);
        g.* = .{ .gpa = gpa, .io = io, .walker = walker, .q = q, .arena = .init(gpa), .found = .{ .items = try gpa.alloc(Match, 5000) } };
        errdefer gpa.free(g.found.items);
        errdefer g.arena.deinit();
        const own = try g.arena.allocator().dupe(Live, live);
        for (own) |*x| x.* = .{ .path = try g.arena.allocator().dupe(u8, x.path), .text = try g.arena.allocator().dupe(u8, x.text) };
        g.live = own;
        g.thread = try std.Thread.spawn(.{}, run, .{g});
        return g;
    }

    pub fn destroy(g: *Grep) void {
        g.stop.store(true, .monotonic);
        if (g.thread) |t| t.join();
        g.arena.deinit();
        g.gpa.free(g.found.items);
        g.q.deinit();
        g.gpa.destroy(g);
    }

    fn run(g: *Grep) void {
        defer g.done.store(true, .release);
        const buf = g.gpa.alloc(u8, most) catch return;
        defer g.gpa.free(buf);
        var i: usize = 0;
        while (!g.stop.load(.monotonic)) {
            const finished = g.walker.done.load(.acquire);
            const list = g.walker.found.slice();
            if (i == list.len) {
                if (finished) return;
                g.io.sleep(.fromMilliseconds(5), .awake) catch return;
                continue;
            }
            const more = g.file(list[i], buf) catch true;
            if (!more) return;
            i += 1;
        }
    }

    fn file(g: *Grep, rel: []const u8, buf: []u8) !bool {
        for (g.live) |x| if (std.mem.eql(u8, x.path, rel)) return g.look(rel, x.text);
        const abs = try std.fs.path.join(g.gpa, &.{ g.walker.root, rel });
        defer g.gpa.free(abs);
        const f = try Io.Dir.openFileAbsolute(g.io, abs, .{});
        defer f.close(g.io);
        const st = try f.stat(g.io);
        if (st.kind != .file) return true;
        if (st.size > buf.len) {
            _ = g.large.fetchAdd(1, .monotonic);
            return true;
        }
        return g.look(rel, buf[0..try f.readPositionalAll(g.io, buf, 0)]);
    }

    fn look(g: *Grep, rel: []const u8, s: []const u8) !bool {
        const a = g.arena.allocator();
        if (std.mem.findScalar(u8, s[0..@min(s.len, 1024)], 0) != null) return true;
        var at: usize = 0;
        var line: usize = 0;
        var counted: usize = 0;
        while (try g.q.find(s, at, true)) |m| {
            if (g.stop.load(.monotonic)) return false;
            const p = m.at;
            line += text.countNewlines(s[counted..p]);
            counted = p;
            const b = if (std.mem.findScalarLast(u8, s[0..p], '\n')) |x| x + 1 else 0;
            const e = std.mem.findScalarPos(u8, s, p, '\n') orelse s.len;
            // Keep the match in view on very long lines.
            const from = if (p - b > 200) p - 40 else b;
            const row = s[from..@min(e, from + 300)];
            const shown = std.mem.trim(u8, row, " \t\r");
            const pad = @intFromPtr(shown.ptr) - @intFromPtr(row.ptr);
            if (!g.found.push(.{ .path = rel, .line = line, .col = p - b, .len = m.end - m.at, .text = try a.dupe(u8, shown), .mark = @min((p - from) -| pad, shown.len) })) return false;
            at = @max(e, m.end);
        }
        return true;
    }
};

pub fn hasUpper(s: []const u8) bool {
    for (s) |c| if (std.ascii.isUpper(c)) return true;
    return false;
}

/// How well `query` matches as a subsequence; null if it does not. Matches in
/// the file name, at word starts and in a row count for more.
pub fn fuzzy(query: []const u8, s: []const u8) ?i32 {
    if (query.len == 0) return 0;
    const base = if (std.mem.findScalarLast(u8, s, '/')) |i| i + 1 else 0;
    const short: i32 = @intCast(@min(s.len, 400) / 4);
    if (score(query, s, base)) |x| return x + 60 - short;
    return if (score(query, s, 0)) |x| x - short else null;
}

/// Which letters of `s` were typed; empty when that is unknown.
pub fn marks(a: Allocator, query: []const u8, s: []const u8) []const bool {
    if (query.len == 0) return &.{};
    const base = if (std.mem.findScalarLast(u8, s, '/')) |i| i + 1 else 0;
    const from = if (score(query, s, base) != null) base else if (score(query, s, 0) != null) 0 else return &.{};
    const on = a.alloc(bool, s.len) catch return &.{};
    @memset(on, false);
    // Better all together, where they are.
    if (text.find(s[from..], query, true)) |k| {
        @memset(on[from + k ..][0..query.len], true);
        return on;
    }
    var q: usize = 0;
    for (s[from..], from..) |c, i| {
        while (q < query.len and query[q] == ' ') q += 1;
        if (q == query.len) break;
        if (std.ascii.toLower(c) != std.ascii.toLower(query[q])) continue;
        on[i] = true;
        q += 1;
    }
    return on;
}
pub fn fuzzyIn(query: []const u8, s: []const u8) bool {
    return score(query, s, 0) != null;
}

fn score(query: []const u8, s: []const u8, from: usize) ?i32 {
    var total: i32 = 0;
    var q: usize = 0;
    var last: usize = std.math.maxInt(usize) - 1;
    for (s[from..], from..) |c, i| {
        while (q < query.len and query[q] == ' ') q += 1;
        if (q == query.len) break;
        if (std.ascii.toLower(c) != std.ascii.toLower(query[q])) continue;
        total += 1;
        if (last + 1 == i) total += 8;
        if (i == from or std.mem.findScalar(u8, "/_-. ", s[i - 1]) != null or (std.ascii.isUpper(c) and std.ascii.isLower(s[i - 1]))) total += 6;
        if (c == query[q]) total += 1;
        last = i;
        q += 1;
    }
    while (q < query.len and query[q] == ' ') q += 1;
    return if (q == query.len) total else null;
}

test "fuzzy prefers names and word starts" {
    try std.testing.expect(fuzzy("main", "src/main.zig").? > fuzzy("main", "docs/my-animation.md").?);
    try std.testing.expect(fuzzy("ui", "src/ui.zig").? > fuzzy("ui", "build.zig").?);
    try std.testing.expectEqual(null, fuzzy("xyz", "src/ui.zig"));
}

test "tree, walker and grep" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "src/deep");
    try tmp.dir.createDirPath(io, "node_modules/x");
    try tmp.dir.writeFile(io, .{ .sub_path = "src/deep/a.txt", .data = "one\n  Needle two\nneedle needle\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "node_modules/x/b.txt", .data = "needle" });
    try tmp.dir.writeFile(io, .{ .sub_path = "README", .data = "hi" });
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];

    var t: Tree = .init(gpa, io, root);
    defer t.deinit();
    try std.testing.expect(try t.refresh());
    try std.testing.expect(!try t.refresh());
    try std.testing.expectEqual(4, t.rows.len);
    try std.testing.expect(t.rows[0].dir and t.rows[0].open and std.mem.eql(u8, t.rows[0].path, root));
    try std.testing.expect(t.rows[1].quiet and t.rows[2].dir and !t.rows[3].dir);
    try t.setOpen(root, false);
    try std.testing.expect(try t.refresh());
    try std.testing.expectEqual(1, t.rows.len);
    const deep = try std.fs.path.join(gpa, &.{ root, "src/deep/a.txt" });
    defer gpa.free(deep);
    try t.reveal(deep);
    _ = try t.refresh();
    try std.testing.expectEqual(6, t.rows.len);
    try std.testing.expectEqual(3, t.rows[4].depth);

    const w = try Walker.start(gpa, io, root);
    defer w.destroy();
    var like: Finder = .init(gpa);
    defer like.deinit();
    const g = try Grep.start(gpa, io, w, "needle", &like, &.{});
    defer g.destroy();
    while (!g.done.load(.acquire)) try std.Thread.yield();
    try std.testing.expectEqual(2, w.found.slice().len);
    const m = g.found.slice();
    try std.testing.expectEqual(2, m.len);
    try std.testing.expectEqual(1, m[0].line);
    try std.testing.expectEqual(2, m[0].col);
    try std.testing.expectEqualStrings("Needle two", m[0].text);
}
