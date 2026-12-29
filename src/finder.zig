//! Find in one document, a slice of time at a go, so the editor stays
//! responsive and the first match shows at once even in huge files.
const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");
const Doc = @import("doc.zig").Doc;
const Settings = @import("settings.zig").Settings;

pub const Finder = struct {
    gpa: Allocator,
    needle: std.ArrayList(u8) = .empty,
    nocase: bool = true,
    case: @FieldType(Settings, "search_case") = .smart,
    doc: ?*const Doc = null,
    version: u64 = 0,
    /// The scan goes from here to the end, then from the start to here.
    origin: usize = 0,
    after: std.ArrayList(usize) = .empty,
    before: std.ArrayList(usize) = .empty,
    pos: usize = 0,
    phase: enum { after, before, done } = .done,
    full: bool = false,

    pub const limit = 5_000_000;

    pub fn deinit(f: *Finder) void {
        f.needle.deinit(f.gpa);
        f.after.deinit(f.gpa);
        f.before.deinit(f.gpa);
    }

    pub fn start(f: *Finder, d: *const Doc, needle: []const u8, origin: usize) !void {
        if (needle.ptr != f.needle.items.ptr) {
            f.needle.clearRetainingCapacity();
            try f.needle.appendSlice(f.gpa, needle);
        }
        f.nocase = f.ignores(f.needle.items);
        f.after.clearRetainingCapacity();
        f.before.clearRetainingCapacity();
        f.doc = d;
        f.version = d.version;
        f.origin = origin;
        f.pos = origin;
        f.full = false;
        f.phase = if (f.needle.items.len == 0) .done else .after;
    }

    pub fn ignores(f: *const Finder, needle: []const u8) bool {
        return switch (f.case) {
            .ignore => true,
            .match => false,
            .smart => !@import("files.zig").hasUpper(needle),
        };
    }

    pub fn fresh(f: *const Finder, d: *const Doc) bool {
        return f.doc == d and f.version == d.version;
    }
    pub fn scanning(f: *const Finder) bool {
        return f.phase != .done;
    }
    pub fn count(f: *const Finder) usize {
        return f.after.items.len + f.before.items.len;
    }

    /// Scan one piece of the text.
    pub fn step(f: *Finder, buf: []u8) !void {
        const n = f.needle.items.len;
        const d = f.doc.?;
        const s = d.buf.read(f.pos, buf);
        const stop = if (f.phase == .before) f.origin else std.math.maxInt(usize);
        const list = if (f.phase == .before) &f.before else &f.after;
        var i: usize = 0;
        while (text.find(s[i..], f.needle.items, f.nocase)) |k| {
            const at = f.pos + i + k;
            if (at >= stop) break;
            try list.append(f.gpa, at);
            i += k + n;
            if (f.count() >= limit) {
                f.full = true;
                f.phase = .done;
                return;
            }
        }
        const end = s.len < buf.len;
        // Searching a large file must not leave all of it in memory.
        if (f.pos / (64 << 20) != (f.pos + s.len) / (64 << 20) or end) d.relax();
        f.pos += if (end) s.len else @max(i, s.len - n + 1);
        if (!end and f.pos < stop) return;
        if (f.phase == .after and f.origin > 0) {
            f.phase = .before;
            f.pos = 0;
        } else f.phase = .done;
    }

    pub const Answer = union(enum) { none, wait, at: usize };

    /// First match at or after `p`, wrapping around.
    pub fn next(f: *const Finder, p: usize) Answer {
        const a = f.after.items;
        const b = f.before.items;
        if (p >= f.origin) {
            const i = lower(a, p);
            if (i < a.len) return .{ .at = a[i] };
            if (f.phase == .after) return .wait;
            if (b.len > 0) return .{ .at = b[0] };
        } else {
            const i = lower(b, p);
            if (i < b.len) return .{ .at = b[i] };
        }
        if (f.phase != .done) return .wait;
        return if (a.len > 0) .{ .at = a[0] } else if (b.len > 0) .{ .at = b[0] } else .none;
    }

    /// Last match before `p`, wrapping around.
    pub fn prev(f: *const Finder, p: usize) Answer {
        if (f.phase != .done) return .wait;
        const a = f.after.items;
        const b = f.before.items;
        const i = lower(a, p);
        if (i > 0) return .{ .at = a[i - 1] };
        const k = lower(b, p);
        if (k > 0) return .{ .at = b[k - 1] };
        return if (a.len > 0) .{ .at = a[a.len - 1] } else if (b.len > 0) .{ .at = b[b.len - 1] } else .none;
    }

    /// Position of the match at `p` among all, from 1.
    pub fn rank(f: *const Finder, p: usize) ?usize {
        if (f.phase != .done) return null;
        const b = f.before.items;
        const i = lower(b, p);
        if (i < b.len and b[i] == p) return i + 1;
        const k = lower(f.after.items, p);
        return if (k < f.after.items.len and f.after.items[k] == p) b.len + k + 1 else null;
    }

    /// Every match in order; owned by the caller.
    pub fn all(f: *const Finder, gpa: Allocator) ![]usize {
        const out = try std.mem.concat(gpa, usize, &.{ f.before.items, f.after.items });
        // The two scans may meet inside one match ("aaa").
        const k = f.before.items.len;
        const n = f.needle.items.len;
        var skip: usize = 0;
        while (k > 0 and k + skip < out.len and out[k + skip] < out[k - 1] + n) skip += 1;
        std.mem.copyForwards(usize, out[k .. out.len - skip], out[k + skip ..]);
        return if (skip == 0) out else gpa.realloc(out, out.len - skip);
    }

    fn lower(list: []const usize, p: usize) usize {
        return std.sort.lowerBound(usize, list, p, struct {
            fn order(x: usize, item: usize) std.math.Order {
                return std.math.order(x, item);
            }
        }.order);
    }
};

test "find wraps, ranks and replaces" {
    const gpa = std.testing.allocator;
    const d = try Doc.create(gpa, std.testing.io);
    defer d.destroy();
    d.buf.insert(0, "Cat dog cat\ncat CAT");
    var f: Finder = .{ .gpa = gpa };
    defer f.deinit();
    try f.start(d, "cat", 5);
    try std.testing.expectEqual(.wait, f.next(5));
    // A tiny buffer exercises matches across reads.
    var buf: [7]u8 = undefined;
    while (f.scanning()) try f.step(&buf);
    try std.testing.expectEqual(4, f.count());
    try std.testing.expectEqual(8, f.next(5).at);
    try std.testing.expectEqual(0, f.next(17).at);
    try std.testing.expectEqual(16, f.prev(0).at);
    try std.testing.expectEqual(3, f.rank(12).?);
    const all = try f.all(gpa);
    defer gpa.free(all);
    try d.replaceAll(all, 3, "ox");
    var out: [32]u8 = undefined;
    try std.testing.expectEqualStrings("ox dog ox\nox ox", d.buf.read(0, &out));
    try std.testing.expect(!f.fresh(d));
    try f.start(d, "Ox", 0);
    while (f.scanning()) try f.step(&buf);
    try std.testing.expectEqual(.none, f.next(0));
}
