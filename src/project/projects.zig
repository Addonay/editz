//! Folders that were opened before, with the files that were open in each.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const replaceFile = @import("../settings/settings.zig").replaceFile;

pub const File = struct { path: []const u8, line: usize = 0 };
pub const Project = struct {
    path: []const u8,
    /// Seconds since 1970.
    at: i64 = 0,
    active: usize = 0,
    files: []const File = &.{},
    /// What was looked at last, also when it is closed.
    recent: []const File = &.{},
    /// How they were arranged, when there was more than one view.
    views: ?@import("../ui/panes.zig").Saved = null,
};

const limit = 100;

/// Most recent first. Empty when there is no usable file.
pub fn load(a: Allocator, io: Io, path: []const u8) []Project {
    const s = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 << 20)) catch return &.{};
    return std.json.parseFromSliceLeaky([]Project, a, s, .{ .ignore_unknown_fields = true }) catch &.{};
}

/// Put `p` first. Without files, those from last time are kept. The file is
/// read again first, as another window may have added to it.
pub fn remember(gpa: Allocator, io: Io, path: []const u8, p: Project, keep_files: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(Project) = .empty;
    try out.append(a, p);
    for (load(a, io, path)) |old| {
        if (std.mem.eql(u8, old.path, p.path)) {
            if (keep_files) {
                out.items[0].files = old.files;
                out.items[0].recent = old.recent;
                out.items[0].active = old.active;
                out.items[0].views = old.views;
            }
        } else if (out.items.len < limit) try out.append(a, old);
    }
    var w: Io.Writer.Allocating = .init(a);
    try std.json.Stringify.value(out.items, .{ .whitespace = .indent_1 }, &w.writer);
    try replaceFile(gpa, io, path, w.written());
}

/// Take a project off the list.
pub fn forget(gpa: Allocator, io: Io, path: []const u8, project: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(Project) = .empty;
    for (load(a, io, path)) |p| if (!std.mem.eql(u8, p.path, project)) try out.append(a, p);
    var w: Io.Writer.Allocating = .init(a);
    try std.json.Stringify.value(out.items, .{ .whitespace = .indent_1 }, &w.writer);
    try replaceFile(gpa, io, path, w.written());
}

test "recent projects" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPathFile(t.io, ".", &buf)];
    const path = try std.fs.path.join(t.allocator, &.{ dir, "x/projects.json" });
    defer t.allocator.free(path);
    try remember(t.allocator, t.io, path, .{ .path = "/a", .at = 1, .files = &.{.{ .path = "/a/f", .line = 7 }} }, false);
    try remember(t.allocator, t.io, path, .{ .path = "/b", .at = 2 }, false);
    try remember(t.allocator, t.io, path, .{ .path = "/a", .at = 3 }, true);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const l = load(arena.allocator(), t.io, path);
    try t.expectEqual(2, l.len);
    try t.expectEqualStrings("/a", l[0].path);
    try t.expectEqual(7, l[0].files[0].line);
    try forget(t.allocator, t.io, path, "/a");
    try t.expectEqual(1, load(arena.allocator(), t.io, path).len);
}
