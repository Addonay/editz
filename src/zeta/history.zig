//! A project-local, in-memory history. Capture a few lines around the
//! cursor, never an undo root or the contents of an entire large file.
const std = @import("std");
const Doc = @import("../text/doc.zig").Doc;
const Range = @import("context.zig").Range;
const Allocator = std.mem.Allocator;
const cap = 6144;

const Event = struct {
    event: []const u8 = "BufferChange",
    path: []const u8,
    old_path: []const u8,
    diff: []const u8,
    old_range: Range,
    new_range: Range,
    predicted: bool,
    in_open_source_repo: bool = false,

    fn free(e: Event, al: Allocator) void {
        al.free(e.path);
        al.free(e.diff);
    }
};

const Window = struct {
    id: usize,
    version: u64,
    row: usize,
    start: usize,
    tail: usize,
    text: []const u8,
    latest: ?[]const u8 = null,
    time: i64 = 0,

    fn capture(al: Allocator, d: *Doc) !?Window {
        const row = d.buf.lineOf(d.main().head);
        const first = row -| 3;
        const start = d.buf.lineStart(first);
        const end = d.lineEnd(@min(d.buf.lineCount() - 1, row + 3));
        if (end - start > cap) return null;
        const text = try al.alloc(u8, end - start);
        _ = d.buf.read(start, text);
        return .{ .id = d.uid, .version = d.version, .row = first, .start = start, .tail = d.buf.len() - end, .text = text };
    }
};

pub const History = struct {
    events: std.ArrayList(Event) = .empty,
    before: ?Window = null,

    pub fn reset(h: *History, al: Allocator) void {
        if (h.before) |w| {
            al.free(w.text);
            if (w.latest) |text| al.free(text);
        }
        h.before = null;
    }

    pub fn clear(h: *History, al: Allocator) void {
        h.reset(al);
        for (h.events.items) |e| e.free(al);
        h.events.deinit(al);
        h.* = .{};
    }

    pub fn observe(h: *History, al: Allocator, d: *Doc, path: []const u8, now: i64, predicted: bool) !void {
        if (h.before) |*w| {
            const end = d.buf.len() -| w.tail;
            const head = d.main().head;
            if (w.id == d.uid and head >= w.start and head <= end and end - w.start <= cap) {
                if (w.version == d.version) return;
                var tmp: [cap]u8 = undefined;
                const after = d.buf.read(w.start, tmp[0 .. end - w.start]);
                if (std.unicode.utf8ValidateSlice(w.text) and std.unicode.utf8ValidateSlice(after)) {
                    const merge = w.latest != null and now - w.time <= 1000 and !predicted;
                    if (!merge) {
                        // A pause or accepting a prediction starts a fresh diff
                        // at the end of the previous one.
                        if (w.latest) |text| {
                            al.free(w.text);
                            w.text = text;
                            w.latest = null;
                        }
                    }
                    const edit = try change(al, w.*, after, path, predicted);
                    if (merge) h.events.pop().?.free(al);
                    if (edit) |event| {
                        errdefer event.free(al);
                        if (h.events.items.len == 10) h.events.orderedRemove(0).free(al);
                        try h.events.append(al, event);
                        if (!predicted) {
                            const latest = al.dupe(u8, after) catch {
                                h.reset(al);
                                return;
                            };
                            if (w.latest) |text| al.free(text);
                            w.latest = latest;
                            w.version = d.version;
                            w.time = now;
                            return;
                        }
                    }
                }
            }
        }
        h.reset(al);
        h.before = try Window.capture(al, d);
    }
};

fn change(al: Allocator, w: Window, after: []const u8, path: []const u8, predicted: bool) !?Event {
    const old = w.text;
    var start = std.mem.findDiff(u8, old, after) orelse return null;
    while (start > 0 and start < old.len and old[start] & 0xc0 == 0x80) start -= 1;
    var tail: usize = 0;
    while (tail < @min(old.len, after.len) - start and old[old.len - tail - 1] == after[after.len - tail - 1]) tail += 1;
    while (tail > 0 and old[old.len - tail] & 0xc0 == 0x80) tail -= 1;
    const first = if (std.mem.findLast(u8, old[0..start], "\n")) |i| i + 1 else 0;
    const common = old[old.len - tail ..];
    const last = if (std.mem.findScalar(u8, common, '\n')) |i| tail - i - 1 else 0;
    var diff: std.ArrayList(u8) = .empty;
    defer diff.deinit(al);
    try diff.print(al, "@@ -{d},{d} +{d},{d} @@\n", .{
        w.row + 1, 1 + std.mem.countScalar(u8, old, '\n'), w.row + 1, 1 + std.mem.countScalar(u8, after, '\n'),
    });
    try lines(&diff, al, ' ', old[0..first]);
    try lines(&diff, al, '-', old[first .. old.len - last]);
    try lines(&diff, al, '+', after[first .. after.len - last]);
    try lines(&diff, al, ' ', after[after.len - last ..]);
    if (diff.items.len > cap) return null;
    const name = try al.dupe(u8, path);
    errdefer al.free(name);
    return .{ .path = name, .old_path = name, .diff = try diff.toOwnedSlice(al), .old_range = .{ .start = w.start + start, .end = w.start + old.len - tail }, .new_range = .{ .start = w.start + start, .end = w.start + after.len - tail }, .predicted = predicted };
}

fn lines(out: *std.ArrayList(u8), al: Allocator, prefix: u8, text: []const u8) !void {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |s| {
        if (it.index == null and s.len == 0 and (prefix == ' ' or text.len > 0)) break;
        try out.print(al, "{c}{s}\n", .{ prefix, s });
    }
}

test "typing makes a single history event, clearing drops the baseline too" {
    const al = std.testing.allocator;
    const d = try @import("../text/doc.zig").testDoc("ab", "a.zig");
    defer d.destroy();
    var history: History = .{};
    defer history.clear(al);
    try history.observe(al, d, "a.zig", 0, false);
    try d.typed("x");
    try history.observe(al, d, "a.zig", 100, false);
    try d.typed("y");
    try history.observe(al, d, "a.zig", 250, false);
    try std.testing.expectEqual(1, history.events.items.len);
    try std.testing.expectEqualStrings("@@ -1,1 +1,1 @@\n-ab\n+xyab\n", history.events.items[0].diff);
    try d.typed("z");
    try history.observe(al, d, "a.zig", 2000, false);
    try d.typed("a");
    try history.observe(al, d, "a.zig", 2100, true);
    try std.testing.expectEqual(3, history.events.items.len);
    try std.testing.expectEqualStrings("@@ -1,1 +1,1 @@\n-xyzab\n+xyzaab\n", history.events.items[2].diff);
    try std.testing.expect(history.events.items[2].predicted);
    history.clear(al);
    try std.testing.expect(history.before == null);
}
