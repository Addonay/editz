//! The project on disk: the sidebar's tree, a background list of every file
//! for the file picker, and background text search through all of them.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Finder = @import("../text/finder.zig").Finder;
const Query = @import("../text/finder.zig").Query;
const text = @import("../text/text.zig");
const term = @import("../screen/term.zig");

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
    /// What `width` found for these rows.
    measured: ?struct { step: i32, wide: i32 } = null,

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

    /// The columns that the widest row below the first takes, when each level
    /// is `step` further in and a picture as wide as that is before the name.
    pub fn width(t: *Tree, step: i32) i32 {
        if (t.measured) |m| if (m.step == step) return m.wide;
        var wide: i32 = 0;
        for (t.rows[@min(1, t.rows.len)..]) |r| wide = @max(wide, (@as(i32, r.depth) + 1) * step + term.width(r.name));
        t.measured = .{ .step = step, .wide = wide };
        return wide;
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
        t.measured = null;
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

    fn before(_: void, x: []const u8, y: []const u8) bool {
        return switch (std.ascii.orderIgnoreCase(x, y)) {
            .lt => true,
            .gt => false,
            .eq => std.mem.order(u8, x, y) == .lt,
        };
    }

    /// Breadth first, so nearby files come up first.
    fn walk(w: *Walker) !void {
        const a = w.arena.allocator();
        var queue: std.ArrayList([]const u8) = .empty;
        try queue.append(a, "");
        var names: std.ArrayList([]const u8) = .empty;
        defer names.deinit(w.gpa);
        var i: usize = 0;
        while (i < queue.items.len) : (i += 1) {
            const rel = queue.items[i];
            const abs = try std.fs.path.join(w.gpa, &.{ w.root, rel });
            defer w.gpa.free(abs);
            var dir = Io.Dir.openDirAbsolute(w.io, abs, .{ .iterate = true }) catch continue;
            defer dir.close(w.io);
            var it = dir.iterate();
            const folders = queue.items.len;
            names.clearRetainingCapacity();
            while (it.next(w.io) catch null) |e| {
                if (w.stop.load(.monotonic)) return;
                if (e.kind == .directory) {
                    if (skipped(e.name)) continue;
                    try queue.append(a, try std.fs.path.join(a, &.{ rel, e.name }));
                } else if (e.kind == .file or e.kind == .sym_link) {
                    try names.append(w.gpa, try std.fs.path.join(a, &.{ rel, e.name }));
                }
            }
            // A folder gives its names in no order.
            std.mem.sort([]const u8, queue.items[folders..], {}, before);
            std.mem.sort([]const u8, names.items, {}, before);
            for (names.items) |n| if (!w.found.push(n)) return;
        }
    }
};

/// Searches the text of every file a walker finds.
pub const Grep = struct {
    gpa: Allocator,
    io: Io,
    walker: *Walker,
    q: Query,
    o: Options,
    arena: std.heap.ArenaAllocator,
    found: Feed(Found),
    stop: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// There were more matches than are kept.
    full: std.atomic.Value(bool) = .init(false),
    /// Files over `most` that were not searched.
    large: std.atomic.Value(u32) = .init(0),
    thread: ?std.Thread = null,
    count: usize = 0,

    pub const most = 16 << 20;
    pub const most_matches = 20_000;
    /// Lines shown before and after each match.
    const around = 2;

    pub const Live = struct { path: []const u8, text: []const u8 };
    pub const Options = struct {
        /// Open files with changes: what is on the screen counts, not the disk.
        live: []const Live = &.{},
        /// Patterns with commas between them; only files that fit one.
        only: []const u8 = "",
        except: []const u8 = "",
        /// Files and folders to leave out.
        ignored: []const []const u8 = &.{},
    };
    /// One line of a file. `from` is where `text` begins in a long one.
    pub const Line = struct { no: usize, from: usize, text: []const u8, gap: bool };
    /// `row` is its line among those that are kept.
    pub const Match = struct { row: u32, line: usize, col: usize, len: usize };
    pub const Found = struct { path: []const u8, lines: []const Line, matches: []const Match };

    pub fn start(gpa: Allocator, io: Io, walker: *Walker, needle: []const u8, like: *const Finder, o: Options) !*Grep {
        const g = try gpa.create(Grep);
        errdefer gpa.destroy(g);
        var q: Query = .{ .gpa = gpa };
        errdefer q.deinit();
        try q.set(needle, like.ignores(needle), like.word, like.regex);
        g.* = .{ .gpa = gpa, .io = io, .walker = walker, .q = q, .o = o, .arena = .init(gpa), .found = .{ .items = try gpa.alloc(Found, 10_000) } };
        errdefer gpa.free(g.found.items);
        errdefer g.arena.deinit();
        const al = g.arena.allocator();
        const live = try al.dupe(Live, o.live);
        for (live) |*x| x.* = .{ .path = try al.dupe(u8, x.path), .text = try al.dupe(u8, x.text) };
        const ignored = try al.dupe([]const u8, o.ignored);
        for (ignored) |*x| x.* = try al.dupe(u8, x.*);
        std.mem.sort([]const u8, ignored, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        g.o = .{ .live = live, .ignored = ignored, .only = try al.dupe(u8, o.only), .except = try al.dupe(u8, o.except) };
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
            const more = !g.wanted(list[i]) or (g.file(list[i], buf) catch true);
            if (!more) return;
            i += 1;
        }
    }

    fn wanted(g: *const Grep, rel: []const u8) bool {
        if (g.o.only.len > 0 and !anyFits(g.o.only, rel)) return false;
        if (anyFits(g.o.except, rel)) return false;
        // The file itself or a folder above it.
        var part: ?[]const u8 = rel;
        while (part) |p| : (part = std.fs.path.dirname(p)) {
            if (std.sort.binarySearch([]const u8, g.o.ignored, p, struct {
                fn order(x: []const u8, item: []const u8) std.math.Order {
                    return std.mem.order(u8, x, item);
                }
            }.order) != null) return false;
        }
        return true;
    }

    fn file(g: *Grep, rel: []const u8, buf: []u8) !bool {
        for (g.o.live) |x| if (std.mem.eql(u8, x.path, rel)) return g.look(rel, x.text);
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

    /// Collect the matches of one file with the lines around them. False when
    /// that is enough.
    fn look(g: *Grep, rel: []const u8, s: []const u8) !bool {
        if (std.mem.findScalar(u8, s[0..@min(s.len, 1024)], 0) != null) return true;
        var hit = try g.q.find(s, 0, true) orelse return true;
        const a = g.arena.allocator();
        var lines: std.ArrayList(Line) = .empty;
        var matches: std.ArrayList(Match) = .empty;
        var more = true;
        var line: usize = 0;
        var counted: usize = 0;
        // The first line that is not kept yet, and where it begins; null when
        // the text is over.
        var no: usize = 0;
        var at: ?usize = 0;
        while (true) {
            if (g.stop.load(.monotonic)) return false;
            line += text.countNewlines(s[counted..hit.at]);
            counted = hit.at;
            const b = if (std.mem.findScalarLast(u8, s[0..hit.at], '\n')) |x| x + 1 else 0;
            if (line >= no) {
                var from = b;
                var first = line;
                for (0..around) |_| if (first > no) {
                    from = if (std.mem.findScalarLast(u8, s[0 .. from - 1], '\n')) |x| x + 1 else 0;
                    first -= 1;
                };
                const gap = lines.items.len > 0 and first > no;
                no = first;
                at = from;
                while (at != null and no <= line) try keep(a, &lines, s, &no, &at, if (no == line) hit.at - b else 0);
                lines.items[lines.items.len - 1 - (line - first)].gap = gap;
            }
            while (at != null and no <= line + around) try keep(a, &lines, s, &no, &at, 0);
            try matches.append(a, .{ .row = @intCast(lines.items.len - (no - line)), .line = line, .col = hit.at - b, .len = hit.end - hit.at });
            g.count += 1;
            if (g.count == most_matches) {
                more = false;
                g.full.store(true, .monotonic);
                break;
            }
            hit = try g.q.find(s, hit.end, true) orelse break;
        }
        if (!g.found.push(.{ .path = rel, .lines = lines.items, .matches = matches.items })) {
            g.full.store(true, .monotonic);
            return false;
        }
        return more;
    }
    /// Keep the line that begins at `at` and go on to the next one. Of a very
    /// long line, only the part around `col` is kept.
    fn keep(a: Allocator, lines: *std.ArrayList(Line), s: []const u8, no: *usize, at: *?usize, col: usize) !void {
        const b = at.*.?;
        const end = std.mem.findScalarPos(u8, s, b, '\n');
        const row = s[b .. end orelse s.len];
        var from = if (col > 300) col - 60 else 0;
        while (from > 0 and row[from] & 0xc0 == 0x80) from -= 1;
        var to = @min(from + 500, row.len);
        while (to < row.len and to > from and row[to] & 0xc0 == 0x80) to -= 1;
        try lines.append(a, .{ .no = no.*, .from = from, .text = try a.dupe(u8, std.mem.trimEnd(u8, row[from..to], "\r")), .gap = false });
        no.* += 1;
        at.* = if (end) |e| e + 1 else null;
    }
};

/// Whether a path fits one of the patterns, which have commas between them.
/// `*` stands for part of a name, `**` for folders, and a plain name for
/// a file or folder anywhere.
pub fn anyFits(patterns: []const u8, path: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, patterns, ", ");
    while (it.next()) |raw| {
        const p = std.mem.trim(u8, if (std.mem.startsWith(u8, raw, "./")) raw[2..] else raw, "/");
        if (p.len == 0) continue;
        // From any folder on, and with everything that is inside.
        var from: usize = 0;
        while (true) {
            const rest = path[from..];
            if (fits(p, rest)) return true;
            var end: usize = 0;
            while (std.mem.findScalarPos(u8, rest, end, '/')) |e| : (end = e + 1) if (fits(p, rest[0..e])) return true;
            from = (std.mem.findScalarPos(u8, path, from, '/') orelse break) + 1;
        }
    }
    return false;
}
fn fits(p: []const u8, s: []const u8) bool {
    if (p.len == 0) return s.len == 0;
    if (std.mem.startsWith(u8, p, "**")) {
        const rest = std.mem.trimStart(u8, p[2..], "/");
        for (0..s.len + 1) |i| if ((i == 0 or i == s.len or s[i - 1] == '/' or rest.len == p.len - 2) and fits(rest, s[i..])) return true;
        return false;
    }
    if (p[0] == '*') {
        var i: usize = 0;
        while (true) : (i += 1) {
            if (fits(p[1..], s[i..])) return true;
            if (i == s.len or s[i] == '/') return false;
        }
    }
    if (s.len == 0 or (p[0] == '?' and s[0] == '/') or (p[0] != '?' and p[0] != s[0])) return false;
    return fits(p[1..], s[1..]);
}

test "patterns of paths" {
    const t = std.testing;
    try t.expect(anyFits("*.zig", "src/ui/a.zig"));
    try t.expect(anyFits("src/**/*.zig", "src/ui/deep/a.zig"));
    try t.expect(anyFits("src/**/*.zig", "src/a.zig"));
    try t.expect(anyFits("node_modules", "x/node_modules/y/z.js"));
    try t.expect(anyFits("*.c, ui/", "src/ui/a.zig"));
    try t.expect(!anyFits("*.zig", "src/a.zig.txt"));
    try t.expect(!anyFits("src/*.zig", "src/ui/a.zig"));
    try t.expect(!anyFits("", "a"));
}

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
    // "a.txt" is the furthest in, but "node_modules" is longer.
    try std.testing.expectEqual(4 * 4 + 5, t.width(4));
    try std.testing.expectEqual(2 * 2 + 12, t.width(2));
    try t.setOpen(root, false);
    _ = try t.refresh();
    try std.testing.expectEqual(0, t.width(3));
    try t.setOpen(root, true);
    _ = try t.refresh();

    const w = try Walker.start(gpa, io, root);
    defer w.destroy();
    var like: Finder = .init(gpa);
    defer like.deinit();
    const g = try Grep.start(gpa, io, w, "needle", &like, .{});
    defer g.destroy();
    while (!g.done.load(.acquire)) try std.Thread.yield();
    try std.testing.expectEqual(2, w.found.slice().len);
    const m = g.found.slice();
    try std.testing.expectEqual(1, m.len);
    try std.testing.expectEqual(3, m[0].matches.len);
    try std.testing.expectEqual(Grep.Match{ .row = 1, .line = 1, .col = 2, .len = 6 }, m[0].matches[0]);
    try std.testing.expectEqual(Grep.Match{ .row = 2, .line = 2, .col = 7, .len = 6 }, m[0].matches[2]);
    try std.testing.expectEqual(4, m[0].lines.len);
    try std.testing.expectEqualStrings("  Needle two", m[0].lines[1].text);
}

test "lines around far matches" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a", .data = "x\n1\n2\n3\n4\nx\n6\n7\n8\n9\n10\n11\nx" });
    var buf: [4096]u8 = undefined;
    const w = try Walker.start(gpa, io, buf[0..try tmp.dir.realPath(io, &buf)]);
    defer w.destroy();
    var like: Finder = .init(gpa);
    defer like.deinit();
    const g = try Grep.start(gpa, io, w, "x", &like, .{});
    defer g.destroy();
    while (!g.done.load(.acquire)) try std.Thread.yield();
    const f = g.found.slice()[0];
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for (f.lines) |l| try out.print(gpa, "{s}{d} ", .{ if (l.gap) "|" else "", l.no });
    try std.testing.expectEqualStrings("0 1 2 3 4 5 6 7 |10 11 12 ", out.items);
    for (f.matches) |m| try std.testing.expectEqual(m.line, f.lines[m.row].no);
}
