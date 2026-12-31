//! The commands that were run from the list of all commands, how often, and
//! what was typed for each. They are kept from one start to the next.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const replaceFile = @import("../settings/settings.zig").replaceFile;

pub const Entry = struct {
    cmd: []const u8,
    times: u32 = 1,
    /// What was typed when it was run last.
    typed: []const u8 = "",
};

pub const Used = struct {
    arena: std.heap.ArenaAllocator,
    /// The latest first.
    list: []const Entry = &.{},

    pub fn init(gpa: Allocator) Used {
        return .{ .arena = .init(gpa) };
    }
    pub fn deinit(u: *Used) void {
        u.arena.deinit();
    }

    /// Other windows may have added to the file. What is known stays when
    /// there is none.
    pub fn load(u: *Used, io: Io, path: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(u.arena.child_allocator);
        const a = arena.allocator();
        if (Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20))) |s| {
            if (std.json.parseFromSliceLeaky([]Entry, a, s, .{ .ignore_unknown_fields = true })) |list| {
                u.arena.deinit();
                u.* = .{ .arena = arena, .list = list };
                return;
            } else |_| {}
        } else |_| {}
        arena.deinit();
    }

    /// Put a command first and count it.
    pub fn add(u: *Used, cmd: []const u8, typed: []const u8) !void {
        const a = u.arena.allocator();
        const times = if (u.find(cmd)) |i| u.list[i].times +| 1 else 1;
        var out: std.ArrayList(Entry) = try .initCapacity(a, u.list.len + 1);
        out.appendAssumeCapacity(.{ .cmd = try a.dupe(u8, cmd), .times = times, .typed = try a.dupe(u8, typed) });
        for (u.list) |e| if (!std.mem.eql(u8, e.cmd, cmd)) out.appendAssumeCapacity(e);
        u.list = out.items;
    }
    pub fn save(u: *const Used, gpa: Allocator, io: Io, path: []const u8) !void {
        var w: Io.Writer.Allocating = .init(gpa);
        defer w.deinit();
        try std.json.Stringify.value(u.list, .{ .whitespace = .indent_1 }, &w.writer);
        try replaceFile(gpa, io, path, w.written());
    }

    pub fn find(u: *const Used, cmd: []const u8) ?usize {
        for (u.list, 0..) |e, i| if (std.mem.eql(u8, e.cmd, cmd)) return i;
        return null;
    }
    /// How far up a command goes while nothing is typed: the one that was run
    /// most often is first, and of equals the latest.
    pub fn rank(u: *const Used, cmd: []const u8) i32 {
        const i = u.find(cmd) orelse return 0;
        return @as(i32, @intCast(@min(u.list[i].times, 1_000_000))) * 1000 - @as(i32, @intCast(@min(i, 999)));
    }
    /// What was typed before, the latest being number 0.
    pub fn recent(u: *const Used, n: usize) ?[]const u8 {
        var left = n;
        for (u.list, 0..) |e, i| {
            if (e.typed.len == 0) continue;
            const again = for (u.list[0..i]) |x| {
                if (std.mem.eql(u8, x.typed, e.typed)) break true;
            } else false;
            if (again) continue;
            if (left == 0) return e.typed;
            left -= 1;
        }
        return null;
    }
};

test "commands that were used" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPathFile(t.io, ".", &buf)];
    const path = try std.fs.path.join(t.allocator, &.{ dir, "x/commands.json" });
    defer t.allocator.free(path);
    {
        var u: Used = .init(t.allocator);
        defer u.deinit();
        u.load(t.io, path); // not there yet
        try u.add("save", "sa");
        try u.add("save", "sav");
        try u.add("quit", "");
        try u.add("find", "fi");
        try u.save(t.allocator, t.io, path);
    }
    var u: Used = .init(t.allocator);
    defer u.deinit();
    u.load(t.io, path);
    try t.expectEqual(3, u.list.len);
    // Most often, then latest, then never.
    try t.expect(u.rank("save") > u.rank("find"));
    try t.expect(u.rank("find") > u.rank("quit"));
    try t.expect(u.rank("quit") > u.rank("grep"));
    try t.expectEqualStrings("fi", u.recent(0).?);
    try t.expectEqualStrings("sav", u.recent(1).?);
    try t.expectEqual(null, u.recent(2));
}
