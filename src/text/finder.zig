//! Find in one document, a slice of time at a go, so the editor stays
//! responsive and the first match shows at once even in huge files.
const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");
const Regex = @import("regex.zig");
const Doc = @import("doc.zig").Doc;
const Settings = @import("../settings/settings.zig").Settings;

/// What to look for, ready for use.
pub const Query = struct {
    gpa: Allocator,
    needle: std.ArrayList(u8) = .empty,
    nocase: bool = true,
    word: bool = false,
    regex: ?Regex = null,
    room: Regex.Room = .{},
    /// Why the pattern cannot be used.
    wrong: ?[]const u8 = null,

    /// `open` tells that more text could change the answer; an empty match
    /// then only says that one may begin there.
    pub const Match = struct { at: usize, end: usize, open: bool = false };

    pub fn deinit(q: *Query) void {
        if (q.regex) |*r| r.deinit(q.gpa);
        q.room.deinit(q.gpa);
        q.needle.deinit(q.gpa);
    }

    pub fn set(q: *Query, needle: []const u8, nocase: bool, word: bool, regex: bool) !void {
        q.needle.clearRetainingCapacity();
        try q.needle.appendSlice(q.gpa, needle);
        q.nocase = nocase;
        q.word = word;
        if (q.regex) |*r| r.deinit(q.gpa);
        q.regex = null;
        q.wrong = null;
        if (!regex or needle.len == 0) return;
        const p = if (word) try std.mem.concat(q.gpa, u8, &.{ "\\b(?:", needle, ")\\b" }) else needle;
        defer if (word) q.gpa.free(p);
        q.regex = Regex.compile(q.gpa, p, nocase) catch |e| {
            q.wrong = Regex.why(e);
            return;
        };
    }

    pub fn usable(q: *const Query) bool {
        return q.needle.items.len > 0 and q.wrong == null;
    }

    /// The first match in `s` from `from`. Matches without text do not count.
    pub fn find(q: *Query, s: []const u8, from: usize, whole: bool) !?Match {
        if (!q.usable()) return null;
        var i = from;
        if (q.regex) |*r| while (i <= s.len) {
            const m = try r.find(q.gpa, &q.room, s, i, whole, null) orelse return null;
            if (m.end > m.at or m.open) return .{ .at = m.at, .end = m.end, .open = m.open };
            i = m.at + 1;
            while (i < s.len and s[i] & 0xc0 == 0x80) i += 1;
        } else return null;
        const n = q.needle.items;
        while (text.find(s[i..], n, q.nocase)) |k| {
            const at = i + k;
            const end = at + n.len;
            if (!q.word) return .{ .at = at, .end = end };
            const left = at > 0 and wordy(n[0]) and wordy(s[at - 1]);
            const right = end < s.len and wordy(n[n.len - 1]) and wordy(s[end]);
            if (!left and !right) return .{ .at = at, .end = end, .open = end == s.len and !whole };
            i = at + 1;
        }
        return null;
    }
    fn wordy(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
    }
};

pub const Finder = struct {
    gpa: Allocator,
    q: Query,
    case: @FieldType(Settings, "search_case") = .smart,
    /// Chosen in the bar, over the setting.
    exact: ?bool = null,
    word: bool = false,
    regex: bool = false,
    /// Look only here.
    within: ?[2]usize = null,
    doc: ?*const Doc = null,
    version: u64 = 0,
    /// The scan goes from here to the end, then from the start to here.
    origin: usize = 0,
    after: List = .{},
    before: List = .{},
    pos: usize = 0,
    phase: enum { after, before, done } = .done,
    full: bool = false,

    pub const limit = 5_000_000;
    /// The sizes are only kept when they differ.
    const List = struct {
        at: std.ArrayList(usize) = .empty,
        size: std.ArrayList(u32) = .empty,
        fn clear(l: *List) void {
            l.at.clearRetainingCapacity();
            l.size.clearRetainingCapacity();
        }
        fn deinit(l: *List, gpa: Allocator) void {
            l.at.deinit(gpa);
            l.size.deinit(gpa);
        }
    };
    pub const Match = struct { at: usize, size: usize };

    pub fn init(gpa: Allocator) Finder {
        return .{ .gpa = gpa, .q = .{ .gpa = gpa } };
    }
    pub fn deinit(f: *Finder) void {
        f.q.deinit();
        f.after.deinit(f.gpa);
        f.before.deinit(f.gpa);
    }

    pub fn start(f: *Finder, d: *const Doc, needle: []const u8, origin: usize) !void {
        try f.aim(needle);
        f.after.clear();
        f.before.clear();
        f.doc = d;
        f.version = d.version;
        const w = f.range();
        f.origin = std.math.clamp(origin, w[0], @min(w[1], d.buf.len()));
        f.pos = f.origin;
        f.full = false;
        f.phase = if (!f.q.usable()) .done else .after;
    }
    /// Take what is asked for, without looking yet.
    pub fn aim(f: *Finder, needle: []const u8) !void {
        const own = try f.gpa.dupe(u8, needle);
        defer f.gpa.free(own);
        try f.q.set(own, f.ignores(own), f.word, f.regex);
    }
    fn range(f: *const Finder) [2]usize {
        const w = f.within orelse return .{ 0, std.math.maxInt(usize) };
        return if (f.doc) |d| .{ @min(w[0], d.buf.len()), w[1] } else w;
    }

    pub fn ignores(f: *const Finder, needle: []const u8) bool {
        if (f.exact) |x| return !x;
        return switch (f.case) {
            .ignore => true,
            .match => false,
            .smart => for (needle, 0..) |c, i| {
                // \\W and the like are no capitals.
                if (std.ascii.isUpper(c) and !(f.regex and i > 0 and needle[i - 1] == '\\')) break false;
            } else true,
        };
    }

    pub fn fresh(f: *const Finder, d: *const Doc) bool {
        return f.doc == d and f.version == d.version;
    }
    pub fn scanning(f: *const Finder) bool {
        return f.phase != .done;
    }
    pub fn count(f: *const Finder) usize {
        return f.after.at.items.len + f.before.at.items.len;
    }

    /// Scan one piece of the text.
    pub fn step(f: *Finder, buf: []u8) !void {
        const d = f.doc.?;
        const w = f.range();
        const total = d.buf.len();
        const stop = if (f.phase == .before) f.origin else @min(w[1], total);
        const list = if (f.phase == .before) &f.before else &f.after;
        // One byte more in front, for matches that look at what is before.
        const lead: usize = @intFromBool(f.pos > 0);
        const got = d.buf.read(f.pos - lead, buf);
        const end = f.pos - lead + got.len >= total;
        var s = got;
        // Patterns are matched on whole lines.
        if (!end and f.q.regex != null) if (std.mem.findScalarLast(u8, got, '\n')) |x| if (x >= lead) {
            s = got[0 .. x + 1];
        };
        const cut = f.q.regex != null and !f.q.regex.?.lines and s.len < got.len;
        const base = f.pos - lead;
        var i: usize = lead;
        // Where to go on: a match may begin near the end of this piece.
        var on = base + (if (f.q.regex != null or end) s.len else @max(lead + 1, s.len -| (f.q.needle.items.len - 1)));
        while (try f.q.find(s, i, end or cut)) |m| {
            const at = base + m.at;
            if (at >= stop) break;
            if (m.open and at > f.pos) {
                on = at;
                break;
            }
            // The whole lines were too little for this one.
            if (m.open and s.len < got.len) {
                s = got;
                on = base + s.len;
                continue;
            }
            if (m.end == m.at) break;
            if (base + m.end <= w[1]) {
                try list.at.append(f.gpa, at);
                if (f.q.regex != null) try list.size.append(f.gpa, @intCast(@min(m.end - m.at, std.math.maxInt(u32))));
            }
            i = m.end;
            if (f.count() >= limit) {
                f.full = true;
                f.phase = .done;
                return;
            }
        }
        // Searching a large file must not leave all of it in memory.
        if (f.pos / (64 << 20) != on / (64 << 20) or end) d.relax();
        f.pos = @max(on, base + i, f.pos + 1);
        if (!(end and on >= total) and f.pos < stop) return;
        if (f.phase == .after and f.origin > w[0]) {
            f.phase = .before;
            f.pos = w[0];
        } else f.phase = .done;
    }

    pub const Answer = union(enum) { none, wait, at: Match };

    fn matchAt(f: *const Finder, l: *const List, i: usize) Match {
        return .{ .at = l.at.items[i], .size = if (l.size.items.len > 0) l.size.items[i] else f.q.needle.items.len };
    }

    /// First match at or after `p`, wrapping around.
    pub fn next(f: *const Finder, p: usize) Answer {
        const a = &f.after;
        const b = &f.before;
        if (p >= f.origin) {
            const i = lower(a.at.items, p);
            if (i < a.at.items.len) return .{ .at = f.matchAt(a, i) };
            if (f.phase == .after) return .wait;
            if (b.at.items.len > 0) return .{ .at = f.matchAt(b, 0) };
        } else {
            const i = lower(b.at.items, p);
            if (i < b.at.items.len) return .{ .at = f.matchAt(b, i) };
        }
        if (f.phase != .done) return .wait;
        return if (a.at.items.len > 0) .{ .at = f.matchAt(a, 0) } else if (b.at.items.len > 0) .{ .at = f.matchAt(b, 0) } else .none;
    }

    /// Last match before `p`, wrapping around.
    pub fn prev(f: *const Finder, p: usize) Answer {
        if (f.phase != .done) return .wait;
        const a = &f.after;
        const b = &f.before;
        const na = a.at.items.len;
        const nb = b.at.items.len;
        const i = lower(a.at.items, p);
        if (i > 0) return .{ .at = f.matchAt(a, i - 1) };
        const k = lower(b.at.items, p);
        if (k > 0) return .{ .at = f.matchAt(b, k - 1) };
        return if (na > 0) .{ .at = f.matchAt(a, na - 1) } else if (nb > 0) .{ .at = f.matchAt(b, nb - 1) } else .none;
    }

    /// Position of the match at `p` among all, from 1.
    pub fn rank(f: *const Finder, p: usize) ?usize {
        if (f.phase != .done) return null;
        const b = f.before.at.items;
        const i = lower(b, p);
        if (i < b.len and b[i] == p) return i + 1;
        const k = lower(f.after.at.items, p);
        return if (k < f.after.at.items.len and f.after.at.items[k] == p) b.len + k + 1 else null;
    }
    /// Match number `i` in the order of the text, from 0.
    pub fn nth(f: *const Finder, i: usize) Match {
        const n = f.before.at.items.len;
        return if (i < n) f.matchAt(&f.before, i) else f.matchAt(&f.after, i - n);
    }
    /// The number of the first match that ends after `p`.
    pub fn from(f: *const Finder, p: usize) usize {
        var lo: usize = 0;
        var hi = f.count();
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const m = f.nth(mid);
            if (m.at + m.size > p) hi = mid else lo = mid + 1;
        }
        return lo;
    }

    pub const All = struct {
        at: []usize,
        /// Empty when all are as long as the query.
        size: []u32,
        pub fn free(l: All, gpa: Allocator) void {
            gpa.free(l.at);
            gpa.free(l.size);
        }
    };
    /// Every match in order; owned by the caller.
    pub fn all(f: *const Finder, gpa: Allocator) !All {
        // The two scans may meet inside one match ("aaa").
        const k = f.before.at.items.len;
        var skip: usize = 0;
        if (k > 0) {
            const last = f.matchAt(&f.before, k - 1);
            while (skip < f.after.at.items.len and f.after.at.items[skip] < last.at + last.size) skip += 1;
        }
        const at = try std.mem.concat(gpa, usize, &.{ f.before.at.items, f.after.at.items[skip..] });
        errdefer gpa.free(at);
        return .{ .at = at, .size = if (f.q.regex == null) &.{} else try std.mem.concat(gpa, u32, &.{ f.before.size.items, f.after.size.items[skip..] }) };
    }

    /// What replaces a match, when the query is a pattern.
    pub fn becomes(f: *Finder, d: *const Doc, m: Match, with: []const u8, out: *std.ArrayList(u8)) !void {
        const r = if (f.q.regex) |*x| x else return out.appendSlice(f.gpa, with);
        const lead: usize = @intFromBool(m.at > 0);
        const buf = try f.gpa.alloc(u8, m.size + lead + 5);
        defer f.gpa.free(buf);
        const s = d.buf.read(m.at - lead, buf);
        var g: Regex.Groups = undefined;
        const got = try r.find(f.gpa, &f.q.room, s, lead, m.at - lead + s.len >= d.buf.len(), &g);
        if (got == null or got.?.at != lead) g = @splat(@splat(Regex.none));
        g[0] = .{ lead, lead + m.size };
        try Regex.expand(f.gpa, out, with, s, &g);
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
    var f: Finder = .init(gpa);
    defer f.deinit();
    try f.start(d, "cat", 5);
    try std.testing.expectEqual(.wait, f.next(5));
    // A tiny buffer exercises matches across reads.
    var buf: [7]u8 = undefined;
    while (f.scanning()) try f.step(&buf);
    try std.testing.expectEqual(4, f.count());
    try std.testing.expectEqual(8, f.next(5).at.at);
    try std.testing.expectEqual(0, f.next(17).at.at);
    try std.testing.expectEqual(16, f.prev(0).at.at);
    try std.testing.expectEqual(3, f.rank(12).?);
    const all = try f.all(gpa);
    defer all.free(gpa);
    try d.replaceAll(all.at, 3, "ox");
    var out: [32]u8 = undefined;
    try std.testing.expectEqualStrings("ox dog ox\nox ox", d.buf.read(0, &out));
    try std.testing.expect(!f.fresh(d));
    try f.start(d, "Ox", 0);
    while (f.scanning()) try f.step(&buf);
    try std.testing.expectEqual(.none, f.next(0));
}

test "patterns, words and parts of a text, in pieces of any size" {
    const gpa = std.testing.allocator;
    const d = try Doc.create(gpa, std.testing.io);
    defer d.destroy();
    const s = "let one = 1;\nlet two = oneone;\none\n\nlet three = one2;\n// one\n";
    d.buf.insert(0, s);
    var f: Finder = .init(gpa);
    defer f.deinit();
    const Case = struct { []const u8, bool, bool, []const []const u8 };
    const cases = [_]Case{
        .{ "one", false, false, &.{ "one", "one", "one", "one", "one", "one" } },
        .{ "one", true, false, &.{ "one", "one", "one" } },
        .{ "let (\\w+)", false, true, &.{ "let one", "let two", "let three" } },
        .{ "one$", false, true, &.{ "one", "one" } },
        .{ "^one", false, true, &.{"one"} },
        .{ "\\w+;\\s*", false, true, &.{ "1;\n", "oneone;\n", "one2;\n" } },
        .{ "\\n+l", false, true, &.{ "\nl", "\n\nl" } },
        .{ "o|one", true, true, &.{ "one", "one", "one" } },
        .{ "x*", false, true, &.{} },
    };
    var buf: [200]u8 = undefined;
    for (cases) |c| for ([_]usize{ 20, 27, 200 }) |size| for ([_]usize{ 0, 14, 40 }) |origin| {
        f.word = c[1];
        f.regex = c[2];
        try f.start(d, c[0], origin);
        while (f.scanning()) try f.step(buf[0..size]);
        const got = try f.all(gpa);
        defer got.free(gpa);
        errdefer std.debug.print("{s} in {d} from {d}\n", .{ c[0], size, origin });
        try std.testing.expectEqual(c[3].len, got.at.len);
        for (c[3], 0..) |w, i| try std.testing.expectEqualStrings(w, s[got.at[i]..][0..if (c[2]) got.size[i] else c[0].len]);
    };
    // Only a part of it.
    f.word = false;
    f.regex = false;
    f.within = .{ 13, 35 };
    try f.start(d, "one", 20);
    while (f.scanning()) try f.step(&buf);
    try std.testing.expectEqual(3, f.count());
    f.within = null;
    // Groups in the replacement.
    f.regex = true;
    try f.start(d, "let (\\w+) = (.*);", 0);
    while (f.scanning()) try f.step(&buf);
    const got = try f.all(gpa);
    defer got.free(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var ends: [3]usize = undefined;
    for (&ends, 0..) |*e, i| {
        try f.becomes(d, f.nth(i), "$2 -> $1", &out);
        e.* = out.items.len;
    }
    try d.replaceEach(got.at, got.size, 0, &.{ out.items[0..ends[0]], out.items[ends[0]..ends[1]], out.items[ends[1]..ends[2]] });
    try std.testing.expectEqualStrings("1 -> one\noneone -> two\none\n\none2 -> three\n// one\n", d.buf.read(0, &buf));
}
