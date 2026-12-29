//! Ligatures: a font's own rules (its GSUB table) for which glyphs change
//! next to others, such as `->` and `!=`.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// A glyph, and the character of the run that it is drawn at.
pub const Item = struct { glyph: u16, at: u16 };
pub const Items = std.ArrayList(Item);

const Lookup = struct {
    index: u16,
    /// The glyphs that it can begin at.
    begins: std.DynamicBitSetUnmanaged,
};

pub const Shaper = struct {
    data: []const u8,
    lookups: usize,
    used: []Lookup,

    /// Null when the font has no such rules.
    pub fn init(gpa: Allocator, data: []const u8, table: usize, glyphs: usize) !?Shaper {
        var s: Shaper = .{ .data = data, .lookups = table + 0, .used = &.{} };
        s.lookups = table + s.word(table + 8);
        const features = table + s.word(table + 6);
        const language = s.languageOf(table + s.word(table + 4)) orelse return null;
        var wanted: std.AutoArrayHashMapUnmanaged(u16, void) = .empty;
        defer wanted.deinit(gpa);
        const must = s.word(language + 2);
        for (0..s.many(language + 4) + 1) |i| {
            const n = if (i == 0) must else s.word(language + 4 + 2 * i);
            if (n >= s.word(features)) continue;
            const rec = features + 2 + 6 * @as(usize, n);
            if (rec + 6 > data.len) continue;
            // What is on without being asked for.
            const on = i == 0 or for ([_][]const u8{ "calt", "liga", "clig", "rlig", "rclt", "ccmp" }) |x| {
                if (std.mem.eql(u8, x, data[rec..][0..4])) break true;
            } else false;
            if (!on) continue;
            const f = features + s.word(rec + 4);
            for (0..s.many(f + 2)) |k| try wanted.put(gpa, s.word(f + 4 + 2 * k), {});
        }
        if (wanted.count() == 0) return null;
        std.mem.sort(u16, wanted.keys(), {}, std.sort.asc(u16));
        var list: std.ArrayList(Lookup) = .empty;
        errdefer {
            for (list.items) |*l| l.begins.deinit(gpa);
            list.deinit(gpa);
        }
        for (wanted.keys()) |n| {
            var set: std.DynamicBitSetUnmanaged = try .initEmpty(gpa, @max(glyphs, 1));
            {
                errdefer set.deinit(gpa);
                try list.ensureUnusedCapacity(gpa, 1);
            }
            var it = s.tables(n);
            while (it.next()) |t| s.note(&set, if (t.kind >= 5 and t.kind <= 6 and s.word(t.at) == 3) s.input3(t) else t.at + s.word(t.at + 2));
            list.appendAssumeCapacity(.{ .index = n, .begins = set });
        }
        s.used = try list.toOwnedSlice(gpa);
        return s;
    }
    pub fn deinit(s: *Shaper, gpa: Allocator) void {
        for (s.used) |*l| l.begins.deinit(gpa);
        gpa.free(s.used);
    }

    fn word(s: *const Shaper, at: usize) u16 {
        return if (at + 2 <= s.data.len) std.mem.readInt(u16, s.data[at..][0..2], .big) else 0;
    }
    /// How many two-byte things follow, by what the font says and by what
    /// can be there.
    fn many(s: *const Shaper, at: usize) usize {
        return @min(s.word(at), (s.data.len -| at) / 2);
    }
    fn long(s: *const Shaper, at: usize) usize {
        return @as(usize, s.word(at)) << 16 | s.word(at + 2);
    }

    /// The rules for Latin, or for any script.
    fn languageOf(s: *const Shaper, scripts: usize) ?usize {
        var any: ?usize = null;
        for (0..s.many(scripts)) |i| {
            const rec = scripts + 2 + 6 * i;
            if (rec + 6 > s.data.len) break;
            const at = scripts + s.word(rec + 4);
            const language = if (s.word(at) == 0) continue else at + s.word(at);
            if (std.mem.eql(u8, s.data[rec..][0..4], "latn")) return language;
            if (std.mem.eql(u8, s.data[rec..][0..4], "DFLT")) any = language;
        }
        return any;
    }

    const Table = struct { kind: u16, at: usize };
    const Tables = struct {
        s: *const Shaper,
        at: usize,
        i: usize = 0,
        fn next(t: *Tables) ?Table {
            if (t.i >= t.s.many(t.at + 4)) return null;
            const kind = t.s.word(t.at);
            const at = t.at + t.s.word(t.at + 6 + 2 * t.i);
            t.i += 1;
            // One that is further away than two bytes can say.
            if (kind == 7) return .{ .kind = t.s.word(at + 2), .at = at + t.s.long(at + 4) };
            return .{ .kind = kind, .at = at };
        }
    };
    fn tables(s: *const Shaper, n: usize) Tables {
        const known = n < s.word(s.lookups);
        return .{ .s = s, .at = if (known) s.lookups + s.word(s.lookups + 2 + 2 * n) else s.data.len };
    }

    /// Where a glyph is in a coverage table.
    fn covered(s: *const Shaper, at: usize, g: u16) ?usize {
        const n: usize = s.word(at + 2);
        var lo: usize = 0;
        var hi = n;
        if (s.word(at) == 1) {
            while (lo < hi) {
                const m = (lo + hi) / 2;
                const x = s.word(at + 4 + 2 * m);
                if (x == g) return m;
                if (x < g) lo = m + 1 else hi = m;
            }
            return null;
        }
        while (lo < hi) {
            const m = (lo + hi) / 2;
            const r = at + 4 + 6 * m;
            if (g < s.word(r)) hi = m else if (g > s.word(r + 2)) lo = m + 1 else return @as(usize, s.word(r + 4)) + g - s.word(r);
        }
        return null;
    }
    fn note(s: *const Shaper, set: *std.DynamicBitSetUnmanaged, at: usize) void {
        for (0..s.many(at + 2)) |i| {
            const ranges = s.word(at) == 2;
            const r = at + 4 + (if (ranges) 6 else @as(usize, 2)) * i;
            if (r >= s.data.len) return;
            const last: usize = s.word(if (ranges) r + 2 else r);
            for (s.word(r)..@max(last + 1, s.word(r))) |g| if (g < set.bit_length) set.set(g);
        }
    }
    fn classOf(s: *const Shaper, at: usize, g: u16) u16 {
        if (s.word(at) == 1) {
            const first = s.word(at + 2);
            return if (g >= first and g - first < s.word(at + 4)) s.word(at + 6 + 2 * @as(usize, g - first)) else 0;
        }
        var lo: usize = 0;
        var hi: usize = s.word(at + 2);
        while (lo < hi) {
            const m = (lo + hi) / 2;
            const r = at + 4 + 6 * m;
            if (g < s.word(r)) hi = m else if (g > s.word(r + 2)) lo = m + 1 else return s.word(r + 4);
        }
        return 0;
    }
    /// The coverage of the first glyph, for rules that list one per glyph.
    fn input3(s: *const Shaper, t: Table) usize {
        if (t.kind == 5) return t.at + s.word(t.at + 6);
        const back: usize = s.word(t.at + 2);
        return t.at + s.word(t.at + 6 + 2 * back);
    }

    /// Change the glyphs of a run.
    pub fn apply(s: *const Shaper, gpa: Allocator, items: *Items) !void {
        // Broken fonts have rules that go on calling each other.
        var left: usize = 4000 * items.items.len + 10_000;
        for (s.used) |l| {
            const any = for (items.items) |x| {
                if (x.glyph < l.begins.bit_length and l.begins.isSet(x.glyph)) break true;
            } else false;
            if (!any) continue;
            var it = s.tables(l.index);
            if (it.next()) |t| if (t.kind == 8) {
                // These go from the end to the start.
                var i = items.items.len;
                while (i > 0) {
                    i -= 1;
                    _ = try s.change(gpa, items, l.index, i, 0, &left);
                }
                continue;
            };
            var i: usize = 0;
            while (i < items.items.len) {
                const g = items.items[i].glyph;
                const can = g < l.begins.bit_length and l.begins.isSet(g);
                i = if (can) try s.change(gpa, items, l.index, i, 0, &left) orelse i + 1 else i + 1;
            }
        }
    }

    /// Try a lookup at one place. Returns where to go on if it changed or
    /// matched something.
    fn change(s: *const Shaper, gpa: Allocator, items: *Items, n: usize, i: usize, depth: u8, left: *usize) Allocator.Error!?usize {
        if (depth > 6 or i >= items.items.len or left.* == 0) return null;
        left.* -= 1;
        var it = s.tables(n);
        while (it.next()) |t| {
            if (left.* == 0) return null;
            left.* -= 1;
            if (try s.changeBy(gpa, items, t, i, depth, left)) |end| return end;
        }
        return null;
    }

    fn changeBy(s: *const Shaper, gpa: Allocator, items: *Items, t: Table, i: usize, depth: u8, left: *usize) !?usize {
        const g = items.items[i].glyph;
        const o = t.at;
        const form = s.word(o);
        if ((t.kind == 5 or t.kind == 6) and form == 3) {
            var p = o + 2;
            const back: Side = if (t.kind == 6) s.side(&p, 0) else .{};
            var inner: Side = undefined;
            var ahead: Side = .{};
            var count: usize = undefined;
            if (t.kind == 6) {
                inner = s.side(&p, 0);
                ahead = s.side(&p, 0);
                count = s.word(p);
                p += 2;
            } else {
                inner = .{ .n = s.word(p), .at = p + 4 };
                count = s.word(p + 2);
                p += 4 + 2 * inner.n;
            }
            if (!s.fits(items.items, i, back, inner, ahead, 0, .{ .coverage = o }, .{ .coverage = o }, .{ .coverage = o })) return null;
            return try s.nested(gpa, items, i, inner.n, p, count, depth, left);
        }
        const k = s.covered(o + s.word(o + 2), g) orelse return null;
        switch (t.kind) {
            1 => {
                items.items[i].glyph = if (form == 1) g +% s.word(o + 4) else if (k < s.word(o + 4)) s.word(o + 6 + 2 * k) else return null;
                return i + 1;
            },
            2 => {
                const q = o + s.word(o + 6 + 2 * k);
                const count = s.word(q);
                if (count > 64 or items.items.len > 4096) return null;
                var new: [64]Item = undefined;
                for (new[0..count], 0..) |*x, j| x.* = .{ .glyph = s.word(q + 2 + 2 * j), .at = items.items[i].at };
                try items.replaceRange(gpa, i, 1, new[0..count]);
                return i + count;
            },
            3 => {
                const q = o + s.word(o + 6 + 2 * k);
                if (s.word(q) == 0) return null;
                items.items[i].glyph = s.word(q + 2);
                return i + 1;
            },
            4 => {
                const set = o + s.word(o + 6 + 2 * k);
                for (0..s.many(set)) |j| {
                    if (left.* == 0) return null;
                    left.* -= 1;
                    const q = set + s.word(set + 2 + 2 * j);
                    const count: usize = s.word(q + 2);
                    if (count == 0 or i + count > items.items.len) continue;
                    const same = for (1..count) |c| {
                        if (items.items[i + c].glyph != s.word(q + 2 + 2 * c)) break false;
                    } else true;
                    if (!same) continue;
                    items.items[i].glyph = s.word(q);
                    items.replaceRangeAssumeCapacity(i + 1, count - 1, &.{});
                    return i + 1;
                }
                return null;
            },
            5, 6 => {
                if (form != 1 and form != 2) return null;
                const chain = t.kind == 6;
                // How the numbers in the rules are meant.
                const heads: usize = if (form == 1) 4 else if (chain) 10 else 6;
                const as: [3]Match = if (form == 1) @splat(.glyph) else if (chain)
                    .{ .{ .class = o + s.word(o + 4) }, .{ .class = o + s.word(o + 6) }, .{ .class = o + s.word(o + 8) } }
                else
                    @splat(.{ .class = o + s.word(o + 4) });
                const which: usize = if (form == 1) k else s.classOf(as[1].class, g);
                if (which >= s.word(o + heads) or s.word(o + heads + 2 + 2 * which) == 0) return null;
                const set = o + s.word(o + heads + 2 + 2 * which);
                for (0..s.many(set)) |j| {
                    if (left.* == 0) return null;
                    left.* -= 1;
                    var p = set + s.word(set + 2 + 2 * j);
                    const back: Side = if (chain) s.side(&p, 0) else .{};
                    var inner: Side = undefined;
                    var ahead: Side = .{};
                    var count: usize = undefined;
                    if (chain) {
                        inner = s.side(&p, 1);
                        ahead = s.side(&p, 0);
                        count = s.word(p);
                        p += 2;
                    } else {
                        inner = .{ .n = s.word(p), .at = p + 4 };
                        count = s.word(p + 2);
                        p += 4 + 2 * (inner.n -| 1);
                    }
                    if (inner.n == 0 or !s.fits(items.items, i, back, inner, ahead, 1, as[0], as[1], as[2])) continue;
                    return try s.nested(gpa, items, i, inner.n, p, count, depth, left);
                }
                return null;
            },
            8 => {
                var p = o + 4;
                const back = s.side(&p, 0);
                const ahead = s.side(&p, 0);
                if (!s.fits(items.items, i, back, .{ .n = 1 }, ahead, 1, .{ .coverage = o }, .glyph, .{ .coverage = o })) return null;
                if (k >= s.word(p)) return null;
                items.items[i].glyph = s.word(p + 2 + 2 * k);
                return i + 1;
            },
            else => return null,
        }
    }

    /// Numbers of a rule: how many glyphs it is about, and where they are.
    const Side = struct { n: usize = 0, at: usize = 0 };
    fn side(s: *const Shaper, p: *usize, less: usize) Side {
        const n: usize = s.word(p.*);
        defer p.* += 2 + 2 * (n -| less);
        return .{ .n = n, .at = p.* + 2 };
    }
    const Match = union(enum) { glyph, class: usize, coverage: usize };
    fn is(s: *const Shaper, how: Match, g: u16, v: u16) bool {
        return switch (how) {
            .glyph => g == v,
            .class => |c| s.classOf(c, g) == v,
            .coverage => |b| s.covered(b + v, g) != null,
        };
    }
    /// The first `known` glyphs of the middle are not listed in the rule.
    fn fits(s: *const Shaper, l: []const Item, i: usize, back: Side, inner: Side, ahead: Side, known: usize, a: Match, b: Match, c: Match) bool {
        if (i < back.n or i + inner.n + ahead.n > l.len) return false;
        for (known..@max(inner.n, known)) |j| if (!s.is(b, l[i + j].glyph, s.word(inner.at + 2 * (j - known)))) return false;
        for (0..back.n) |j| if (!s.is(a, l[i - 1 - j].glyph, s.word(back.at + 2 * j))) return false;
        for (0..ahead.n) |j| if (!s.is(c, l[i + inner.n + j].glyph, s.word(ahead.at + 2 * j))) return false;
        return true;
    }

    fn nested(s: *const Shaper, gpa: Allocator, items: *Items, i: usize, n: usize, records: usize, count: usize, depth: u8, left: *usize) !usize {
        var len = n;
        for (0..count) |r| {
            if (left.* == 0) break;
            const place = s.word(records + 4 * r);
            if (place >= len) continue;
            const before = items.items.len;
            _ = try s.change(gpa, items, s.word(records + 4 * r + 2), i + place, depth + 1, left);
            len = (len + items.items.len) -| before;
        }
        return @max(i + len, i + 1);
    }
};

test "broken rules do no harm" {
    const t = std.testing;
    var rand: std.Random.DefaultPrng = .init(7);
    const r = rand.random();
    var data: [600]u8 = undefined;
    for (0..1000) |_| {
        // Small numbers lead somewhere more often.
        for (&data, 0..) |*b, i| b.* = if (i % 2 == 0 and r.int(u8) < 240) 0 else r.int(u8) % 90;
        for ([_]usize{ 0, 6 }) |i| @memcpy(data[60 + i ..][0..4], if (i == 0) "latn" else "calt");
        @memcpy(data[4..10], &[_]u8{ 0, 20, 0, 40, 0, 80 });
        @memcpy(data[20..30], &[_]u8{ 0, 1, 'l', 'a', 't', 'n', 0, 8, 0, 4 });
        @memcpy(data[32..38], &[_]u8{ 0, 0, 0xff, 0xff, 0, 1 });
        @memcpy(data[38..40], &[_]u8{ 0, 0 });
        @memcpy(data[40..48], &[_]u8{ 0, 1, 'c', 'a', 'l', 't', 0, 12 });
        var s = try Shaper.init(t.allocator, &data, 0, 90) orelse continue;
        defer s.deinit(t.allocator);
        var items: Items = .empty;
        defer items.deinit(t.allocator);
        for (0..12) |i| try items.append(t.allocator, .{ .glyph = r.int(u8) % 90, .at = @intCast(i) });
        try s.apply(t.allocator, &items);
        for (items.items) |x| try t.expect(x.at < 12);
    }
}
