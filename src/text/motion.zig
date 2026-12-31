//! Moving around in the text, and selecting parts of it.
const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("text.zig");
const syntax = @import("../syntax/syntax.zig");
const rows = @import("rows.zig");

const Doc = @import("doc.zig").Doc;
const Motion = @import("doc.zig").Motion;
const Sel = @import("doc.zig").Sel;
const lex_limit = @import("doc.zig").lex_limit;

/// Go to the bracket that belongs to the one at the cursor, or to the next.
pub fn toBracket(d: *Doc) void {
    const head = d.main().head;
    if (d.brackets()) |pair| {
        const at = if (isBracket(d.buf.byte(head))) head else head - 1;
        return d.select(.at(if (pair[0] == at) pair[1] else pair[0]));
    }
    var tmp: [4096]u8 = undefined;
    for (d.buf.read(head, &tmp), head..) |c, i| if (isBracket(c)) return d.select(.at(i));
}

/// Select what is around the selection: the word, what is in brackets,
/// the brackets too, the line, everything.
pub fn grow(d: *Doc) !void {
    const now = d.main();
    const lo = now.lo();
    const hi = now.hi();
    var best: Sel = .{ .anchor = 0, .head = d.buf.len() };
    const try_ = struct {
        fn f(b: *Sel, l: usize, h: usize, x: usize, y: usize) void {
            if (x <= l and y >= h and y - x > h - l and y - x < b.hi() - b.lo()) b.* = .{ .anchor = x, .head = y };
        }
    }.f;
    const word = d.wordAt(lo);
    if (d.buf.byte(word.lo())) |c| if (std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80) try_(&best, lo, hi, word.lo(), word.hi());
    const first = d.buf.lineOf(lo);
    const last = d.buf.lineOf(hi);
    const start = d.buf.lineStart(first);
    const end = d.lineEnd(last);
    try_(&best, lo, hi, d.leading(start, end), end);
    try_(&best, lo, hi, start, d.buf.after(last) orelse end);
    if (d.around(lo, hi)) |p| {
        try_(&best, lo, hi, p[0] + 1, p[1]);
        try_(&best, lo, hi, p[0], p[1] + 1);
    }
    if (best.hi() - best.lo() == hi - lo) return;
    if (d.grown.items.len == 0 or d.grown_to.lo() != lo or d.grown_to.hi() != hi or d.grown_of != d.version) d.grown.clearRetainingCapacity();
    try d.grown.append(d.gpa, now);
    d.grown_to = best;
    d.grown_of = d.version;
    d.select(best);
}
/// Take back one step of `grow`.
pub fn shrink(d: *Doc) void {
    const now = d.main();
    if (d.grown_of != d.version or d.grown_to.lo() != now.lo() or d.grown_to.hi() != now.hi()) return;
    d.grown_to = d.grown.pop() orelse return;
    d.select(d.grown_to);
}
/// The nearest brackets around [lo, hi).
pub fn around(d: *const Doc, lo: usize, hi: usize) ?[2]usize {
    var tmp: [32 * 1024]u8 = undefined;
    const from = lo -| tmp.len;
    const before = d.buf.read(from, tmp[0 .. lo - from]);
    var i = before.len;
    var depth: usize = 0;
    const left = while (i > 0) {
        i -= 1;
        switch (before[i]) {
            ')', ']', '}' => depth += 1,
            '(', '[', '{' => if (depth == 0) break from + i else {
                depth -= 1;
            },
            else => {},
        }
    } else return null;
    depth = 0;
    for (d.buf.read(hi, &tmp), hi..) |c, p| switch (c) {
        '(', '[', '{' => depth += 1,
        ')', ']', '}' => if (depth == 0) return .{ left, p } else {
            depth -= 1;
        },
        else => {},
    };
    return null;
}

pub fn class(c: u8) u2 {
    return switch (c) {
        ' ', '\t' => 0,
        '\r', '\n' => 1,
        'a'...'z', 'A'...'Z', '0'...'9', '_', 0x80...0xff => 2,
        else => 3,
    };
}

pub fn wordRight(d: *const Doc, from: usize) usize {
    var p = from;
    var c = class(d.buf.byte(p) orelse return p);
    if (c == 1) return d.next(p);
    while (c == 0) {
        p += 1;
        c = class(d.buf.byte(p) orelse return p);
    }
    while (p < from + 100_000 and class(d.buf.byte(p) orelse return p) == c and c != 1) p += 1;
    return p;
}
pub fn wordLeft(d: *const Doc, from: usize) usize {
    if (from == 0) return 0;
    var p = from;
    if (class(d.buf.byte(p - 1).?) == 1) return d.prev(p);
    while (p > 0 and class(d.buf.byte(p - 1).?) == 0) p -= 1;
    if (p == 0) return 0;
    const c = class(d.buf.byte(p - 1).?);
    while (p > 0 and p + 100_000 > from and c != 1 and class(d.buf.byte(p - 1).?) == c) p -= 1;
    return p;
}

pub fn wordAt(d: *const Doc, pos: usize) Sel {
    var lo = pos;
    var hi = pos;
    const c = class(d.buf.byte(pos) orelse if (pos > 0) d.buf.byte(pos - 1).? else return .at(pos));
    const k = if (c != 2 and pos > 0 and class(d.buf.byte(pos - 1).?) == 2) 2 else c;
    if (k == 1) return .at(pos);
    while (hi < pos + 100_000 and class(d.buf.byte(hi) orelse '\n') == k) hi += 1;
    while (lo > 0 and lo + 100_000 > pos and class(d.buf.byte(lo - 1).?) == k) lo -= 1;
    return .{ .anchor = lo, .head = hi };
}

/// Where a selection's head goes; `page` is in lines.
pub fn target(d: *const Doc, s: Sel, m: Motion, page: usize) Sel {
    const p = s.head;
    const line = d.buf.lineOf(p);
    if (!d.buf.settled(line)) switch (m) {
        // Which line this is will be known soon.
        .end => return .at(d.search(p, p + (1 << 20), "\n", false) orelse p),
        .home, .up, .down, .page_up, .page_down => return s,
        else => {},
    };
    switch (m) {
        .left => return .at(rows.skip(d, d.prev(p), false)),
        .right => return .at(rows.skip(d, d.next(p), true)),
        .word_left => return .at(rows.skip(d, d.wordLeft(p), false)),
        .word_right => return .at(rows.skip(d, d.wordRight(p), true)),
        .home => {
            const start = d.buf.lineStart(line);
            const first = d.leading(start, @min(d.lineEnd(line), start + 4096));
            return .at(if (p == first) start else first);
        },
        .end => return .at(d.lineEnd(line)),
        .start => return .at(0),
        .finish => return .at(if (d.buf.indexing()) d.buf.lineStart(d.buf.lineCount() - 1) else d.buf.len()),
        .up, .down, .page_up, .page_down => {
            const n = if (m == .up or m == .down) 1 else page;
            if (!rows.plain(d)) {
                const up = m == .up or m == .page_up;
                const at = rows.find(d, p);
                const goal = s.goal orelse rows.colOn(d, at, p);
                const from: rows.Row = .{ .head = at.head, .y = at.y };
                var to = rows.step(d, from, n, up);
                // Rows above a line that are not text are no place to stop.
                if (up and to.head == at.head and to.y < rows.over(d, to.head)) to = if (to.head == 0) from else rows.step(d, .{ .head = to.head, .y = 0 }, 1, true);
                const q = if (std.meta.eql(from, to)) (if (up) 0 else d.buf.len()) else rows.posOn(d, to, @intCast(goal));
                return .{ .anchor = q, .head = q, .goal = goal };
            }
            const goal = s.goal orelse d.colOf(p);
            const last = d.buf.lineCount() - 1;
            if (m == .up or m == .page_up) {
                if (line == 0) return .{ .anchor = 0, .head = 0, .goal = goal };
                const q = d.posAt(line -| n, goal);
                return .{ .anchor = q, .head = q, .goal = goal };
            }
            const q = if (line >= last) d.lineEnd(last) else d.posAt(@min(line + n, last), goal);
            return .{ .anchor = q, .head = q, .goal = goal };
        },
    }
}

pub fn move(d: *Doc, m: Motion, extend: bool, page: usize) void {
    for (d.sels.items) |*s| {
        if (!extend and !s.empty() and (m == .left or m == .right)) {
            s.* = .at(if (m == .left) s.lo() else s.hi());
            continue;
        }
        const t = d.target(s.*, m, page);
        s.* = .{ .anchor = if (extend) s.anchor else t.head, .head = t.head, .goal = t.goal };
    }
    d.normalize();
    d.group = .none;
    d.reveal = .yes;
}

pub fn addAbove(d: *Doc, below: bool) !void {
    const s = d.sels.items[if (below) d.sels.items.len - 1 else 0];
    const t = d.target(s, if (below) .down else .up, 0);
    if (!std.meta.eql(rows.rowOf(d, t.head), rows.rowOf(d, s.head))) try d.add(t);
    d.reveal = .yes;
}

/// The most rows of a block.
const block_limit = 20_000;

/// Select the same columns of all rows between two places; each is a position
/// on its row and a column, which can be past the end. Rows that do not reach
/// the block are left out.
pub fn selectBlock(d: *Doc, from: usize, from_x: isize, to: usize, to_x: isize) !void {
    const a = rows.rowOf(d, from);
    const b = rows.rowOf(d, to);
    const up = a.head > b.head or a.head == b.head and a.y > b.y;
    const last = if (up) a else b;
    var r = if (up) b else a;
    var n: usize = 0;
    d.select(.at(to));
    d.sels.clearRetainingCapacity();
    while (n < block_limit) : (n += 1) {
        const lo = rows.posOn(d, r, @min(from_x, to_x));
        const hi = rows.posOn(d, r, @max(from_x, to_x));
        const p = rows.find(d, lo);
        const short = p.last and lo == p.to and rows.colOn(d, p, lo) < @min(from_x, to_x);
        if (!short) {
            if (std.meta.eql(r, b)) d.primary = d.sels.items.len;
            try d.sels.append(d.gpa, if (from_x <= to_x) .{ .anchor = lo, .head = hi } else .{ .anchor = hi, .head = lo });
        }
        if (std.meta.eql(r, last)) break;
        const next = rows.step(d, r, 1, false);
        if (std.meta.eql(next, r)) break;
        r = .{ .head = next.head, .y = @max(next.y, rows.over(d, next.head)) };
    }
    if (d.sels.items.len == 0) try d.sels.append(d.gpa, .at(@min(to, d.buf.len())));
    d.normalize();
    d.reveal = .no;
}

test selectBlock {
    const doc = @import("doc.zig");
    const t = std.testing;
    const d = try doc.testDoc("abcdef\nab\n\tcdef\nabcdef\n", "a.txt");
    defer d.destroy();
    // Lines that end before it stay out; a tab counts for its width.
    try d.selectBlock(4, 4, 16, 6);
    try t.expectEqual(3, d.sels.items.len);
    try t.expectEqual(4, d.sels.items[0].anchor);
    try t.expectEqual(6, d.sels.items[0].head);
    try t.expectEqual(11, d.sels.items[1].anchor);
    try t.expectEqual(13, d.sels.items[1].head);
    try t.expectEqual(2, d.primary);
    // From below and from the right.
    try d.selectBlock(20, 2, 0, 0);
    try t.expectEqual(4, d.sels.items.len);
    try t.expect(d.sels.items[0].head == 0 and d.sels.items[0].anchor == 2);
    try t.expectEqual(0, d.primary);
    // Beyond all of them there is still a cursor.
    try d.selectBlock(6, 30, 9, 40);
    try t.expectEqual(1, d.sels.items.len);
}

/// Select the word under the cursor, then further occurrences one by one.
pub fn addNext(d: *Doc, all: bool) !bool {
    if (d.main().empty()) {
        const w = d.wordAt(d.main().head);
        if (w.empty()) return false;
        d.sels.items[d.primary] = w;
        d.group = .none;
        if (!all) return true;
    }
    var tmp: [1024]u8 = undefined;
    const s = d.main();
    if (s.hi() - s.lo() > tmp.len) return false;
    const needle = d.buf.read(s.lo(), tmp[0 .. s.hi() - s.lo()]);
    if (all) {
        d.select(s);
        var p: usize = 0;
        while (d.search(p, d.buf.len(), needle, false)) |at| {
            p = at + needle.len;
            if (at != s.lo()) try d.sels.append(d.gpa, .{ .anchor = at, .head = p });
            if (d.sels.items.len > 10_000) break;
        }
        d.normalize();
        d.reveal = .no;
        return true;
    }
    // On from the newest one, once around, past those that are selected.
    var p = s.hi();
    var around_once = false;
    while (true) {
        const at = d.search(p, if (around_once) s.lo() else d.buf.len(), needle, false) orelse {
            if (around_once) return false;
            around_once = true;
            p = 0;
            continue;
        };
        p = at + needle.len;
        const taken = for (d.sels.items) |x| {
            if (x.lo() < p and at < x.hi()) break true;
        } else false;
        if (taken) continue;
        try d.add(.{ .anchor = at, .head = p });
        d.reveal = .yes;
        return true;
    }
}

/// Look for a match that starts in [from, to), at most 256 MB ahead.
pub fn search(d: *const Doc, from: usize, to: usize, needle: []const u8, nocase: bool) ?usize {
    var tmp: [64 * 1024]u8 = undefined;
    var p = from;
    const stop = @min(to, from +| (256 << 20));
    while (p < stop) {
        const s = d.buf.read(p, &tmp);
        if (text.find(s, needle, nocase)) |i| return if (p + i < stop) p + i else null;
        if (s.len < tmp.len) return null;
        p += s.len - needle.len + 1;
    }
    return null;
}

/// The bracket at or just before the cursor and its partner.
/// Those in strings and comments only count for each other.
pub fn brackets(d: *Doc) ?[2]usize {
    const p = d.main().head;
    const at = if (isBracket(d.buf.byte(p))) p else if (p > 0 and isBracket(d.buf.byte(p - 1))) p - 1 else return null;
    const home_line = d.buf.lineOf(at);
    var tmp: [lex_limit]u8 = undefined;
    var kinds: [lex_limit]syntax.Kind = undefined;
    {
        const s = d.lineHead(home_line, &tmp);
        const i = at - d.buf.lineStart(home_line);
        if (i >= s.len or s.len == tmp.len) return d.bracketsIn(null);
        _ = syntax.line(d.lang, d.stateAt(home_line), s, &kinds);
        if (silent(kinds[i])) return d.bracketsIn(home_line);
    }
    const c = d.buf.byte(at).?;
    const k = std.mem.findScalar(u8, "([{)]}", c).?;
    const forward = k < 3;
    const mate = "([{)]}"[(k + 3) % 6];
    var depth: usize = 0;
    var seen: usize = 0;
    var l = home_line;
    while (seen < 64 * 1024) {
        const start = d.buf.lineStart(l);
        const s = d.lineHead(l, &tmp);
        seen += s.len + 1;
        if (std.mem.findAny(u8, s, &.{ c, mate }) != null) {
            _ = syntax.line(d.lang, d.stateAt(l), s, &kinds);
            for (0..s.len) |n| {
                const i = if (forward) n else s.len - 1 - n;
                if (if (forward) start + i < at else start + i > at) continue;
                if (s[i] != c and s[i] != mate or silent(kinds[i])) continue;
                if (s[i] == c) {
                    depth += 1;
                    continue;
                }
                depth -= 1;
                if (depth == 0) return if (forward) .{ at, start + i } else .{ start + i, at };
            }
        }
        if (forward) l += 1 else if (l == 0) return null else l -= 1;
        if (l >= d.buf.lineCount()) return null;
    }
    return null;
}
fn silent(k: syntax.Kind) bool {
    return k == .string or k == .comment or k == .escape;
}
/// The same by looking at bytes only, in the whole text or in one line.
pub fn bracketsIn(d: *const Doc, only: ?usize) ?[2]usize {
    const min = if (only) |l| d.buf.lineStart(l) else 0;
    const max = if (only) |l| d.lineEnd(l) else d.buf.len();
    const p = d.main().head;
    const at = if (isBracket(d.buf.byte(p))) p else if (p > 0 and isBracket(d.buf.byte(p - 1))) p - 1 else return null;
    const c = d.buf.byte(at).?;
    const k = std.mem.findScalar(u8, "([{)]}", c).?;
    const forward = k < 3;
    const mate = "([{)]}"[(k + 3) % 6];
    var tmp: [32 * 1024]u8 = undefined;
    var depth: usize = 0;
    if (forward) {
        for (d.buf.read(at, tmp[0..@min(tmp.len, max - at)]), at..) |x, i| {
            if (x == c) depth += 1;
            if (x == mate) {
                depth -= 1;
                if (depth == 0) return .{ at, i };
            }
        }
        return null;
    }
    const from = @max((at + 1) -| tmp.len, min);
    const s = d.buf.read(from, tmp[0 .. at + 1 - from]);
    var i = s.len;
    while (i > 0) {
        i -= 1;
        if (s[i] == c) depth += 1;
        if (s[i] == mate) {
            depth -= 1;
            if (depth == 0) return .{ from + i, at };
        }
    }
    return null;
}
fn isBracket(c: ?u8) bool {
    return std.mem.findScalar(u8, "([{)]}", c orelse return false) != null;
}

/// Selected text, one entry per selection; whole lines when empty.
pub fn copy(d: *const Doc, gpa: Allocator) !struct { text: []u8, lines: bool } {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const lines = for (d.sels.items) |s| {
        if (!s.empty()) break false;
    } else true;
    var prev_line: ?usize = null;
    for (d.sels.items, 0..) |s, i| {
        var lo = s.lo();
        var hi = s.hi();
        if (lines) {
            const l = d.buf.lineOf(lo);
            if (prev_line == l) continue;
            prev_line = l;
            lo = d.buf.lineStart(l);
            hi = d.lineEnd(l);
        } else if (i > 0) try out.append(gpa, '\n');
        if (out.items.len + (hi - lo) > 256 << 20) return error.TooMuchToCopy;
        _ = d.buf.read(lo, try out.addManyAsSlice(gpa, hi - lo));
        if (lines) try out.append(gpa, '\n');
    }
    return .{ .text = try out.toOwnedSlice(gpa), .lines = lines };
}
