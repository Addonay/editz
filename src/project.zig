//! Only expanded directories are read for the sidebar. The file picker
//! builds a separate inventory on demand and skips generated directories.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const fs = std.fs.path;
const eql = std.mem.eql;

pub const Entry = struct {
    path: []const u8,
    dir: bool,
    depth: usize,

    pub fn name(e: Entry) []const u8 {
        return fs.basename(e.path);
    }
    fn before(_: void, a: Entry, b: Entry) bool {
        if (a.dir != b.dir) return a.dir;
        return std.ascii.lessThanIgnoreCase(a.name(), b.name());
    }
};

fn ignored(name: []const u8) bool {
    for ([_][]const u8{ ".git", ".zig-cache", "zig-out", "zig-pkg", "node_modules", "target", ".venv" }) |n| {
        if (eql(u8, name, n)) return true;
    }
    return false;
}

pub const Tree = struct {
    root: []const u8,
    io: Io,
    arena: std.heap.ArenaAllocator,
    expanded: std.StringHashMapUnmanaged(void) = .empty,
    rows: std.ArrayList(Entry) = .empty,
    first: usize = 0,

    pub fn init(gpa: Allocator, io: Io, root: []const u8) !Tree {
        var tree: Tree = .{ .root = root, .io = io, .arena = .init(gpa) };
        errdefer tree.deinit();
        try tree.expand(root);
        try tree.refresh();
        return tree;
    }

    pub fn deinit(t: *Tree) void {
        const gpa = t.arena.child_allocator;
        var it = t.expanded.keyIterator();
        while (it.next()) |key| gpa.free(key.*);
        t.expanded.deinit(gpa);
        t.arena.deinit();
    }

    fn expand(t: *Tree, path: []const u8) !void {
        if (t.expanded.contains(path)) return;
        const gpa = t.arena.child_allocator;
        const own = try gpa.dupe(u8, path);
        errdefer gpa.free(own);
        try t.expanded.put(gpa, own, {});
    }

    pub fn reveal(t: *Tree, path: []const u8) !void {
        if (t.relative(path).len == path.len) return;
        var parent = fs.dirname(path);
        while (parent) |p| : (parent = fs.dirname(p)) {
            try t.expand(p);
            if (eql(u8, p, t.root)) break;
        }
        try t.refresh();
    }

    pub fn relative(t: *const Tree, path: []const u8) []const u8 {
        if (!std.mem.startsWith(u8, path, t.root) or path.len <= t.root.len) return path;
        if (t.root.len == 1) return path[1..];
        if (path[t.root.len] != '/') return path;
        return path[t.root.len + 1 ..];
    }

    pub fn toggle(t: *Tree, path: []const u8) !void {
        if (t.expanded.fetchRemove(path)) |kv| t.arena.child_allocator.free(kv.key) else try t.expand(path);
        try t.refresh();
    }

    pub fn refresh(t: *Tree) !void {
        _ = t.arena.reset(.retain_capacity);
        t.rows = .empty;
        try t.visit(.{ .path = t.root, .dir = true, .depth = 0 });
        t.first = @min(t.first, t.rows.items.len -| 1);
    }

    fn visit(t: *Tree, e: Entry) !void {
        const alloc = t.arena.allocator();
        try t.rows.append(alloc, e);
        if (!e.dir or !t.expanded.contains(e.path) or e.depth >= 64) return;
        var dir = Io.Dir.openDirAbsolute(t.io, e.path, .{ .iterate = true }) catch return;
        defer dir.close(t.io);
        var children: std.ArrayList(Entry) = .empty;
        var it = dir.iterate();
        while (try it.next(t.io)) |child| {
            if (child.kind != .file and child.kind != .directory) continue;
            if (!std.unicode.utf8ValidateSlice(child.name)) continue;
            if (child.kind == .directory and ignored(child.name)) continue;
            try children.append(alloc, .{ .path = try fs.join(alloc, &.{ e.path, child.name }), .dir = child.kind == .directory, .depth = e.depth + 1 });
        }
        std.mem.sort(Entry, children.items, {}, Entry.before);
        for (children.items) |child| try t.visit(child);
    }

    pub fn inventory(t: *const Tree, alloc: Allocator) ![]const []const u8 {
        var dir = try Io.Dir.openDirAbsolute(t.io, t.root, .{ .iterate = true });
        defer dir.close(t.io);
        var walker = try dir.walkSelectively(alloc);
        defer walker.deinit();
        defer while (walker.stack.items.len > 0) walker.leave(t.io);
        var paths: std.ArrayList([]const u8) = .empty;
        while (paths.items.len < 20000) {
            const e = try walker.next(t.io) orelse break;
            if (!std.unicode.utf8ValidateSlice(e.path)) continue;
            if (e.kind == .directory and !ignored(e.basename) and e.depth() < 64)
                walker.enter(t.io, e) catch continue
            else if (e.kind == .file)
                try paths.append(alloc, try alloc.dupe(u8, e.path));
        }
        std.mem.sort([]const u8, paths.items, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.ascii.lessThanIgnoreCase(a, b);
            }
        }.less);
        return paths.items;
    }
};

pub fn matches(s: []const u8, query: []const u8) bool {
    var n: usize = 0;
    for (s) |c| {
        if (n == query.len) break;
        if (std.ascii.toLower(c) == std.ascii.toLower(query[n])) n += 1;
    }
    return n == query.len;
}

test "picker matches a subsequence in path order" {
    try std.testing.expect(matches("src/main.zig", "MnZ"));
    try std.testing.expect(!matches("src/main.zig", "zim"));
}
