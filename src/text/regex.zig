//! Regular expressions in the style of the common ones: `(a|b)`, `[^x]`,
//! `\w+?`, `^…$` at each line, groups. Matching takes time in proportion to
//! the text, whatever the pattern, since every way to match is followed at
//! once instead of one after the other.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Regex = @This();

pub const groups_max = 20;
/// Start and end of each group; group 0 is the whole match.
pub const Groups = [groups_max][2]usize;
pub const none = std.math.maxInt(usize);

pub const Error = error{ OutOfMemory, Unclosed, Unopened, NothingToRepeat, BadRange, BadRepeat, BadEscape, LookAround, BackReference, TooLong, BadFlag };

pub fn why(e: Error) []const u8 {
    return switch (e) {
        error.OutOfMemory => "Out of memory",
        error.Unclosed => "A group or a class is not closed",
        error.Unopened => "There is a ) without its (",
        error.NothingToRepeat => "Nothing to repeat",
        error.BadRange => "A range in a class is the wrong way round",
        error.BadRepeat => "This repetition cannot be read",
        error.BadEscape => "Unknown escape",
        error.LookAround => "Look-around is not supported",
        error.BackReference => "Back-references are not supported",
        error.TooLong => "The pattern is too big",
        error.BadFlag => "Unknown flag",
    };
}

const Range = struct { lo: u21, hi: u21 };
const Look = enum { line_start, line_end, text_start, text_end, word, not_word };
const Op = union(enum) {
    char: u21,
    /// Part of `ranges`.
    class: struct { from: u32, to: u32, not: bool },
    any,
    /// Tried in this order.
    split: [2]u32,
    jump: u32,
    save: u32,
    look: Look,
    match,
};
const most_ops = 20_000;

ops: std.ArrayList(Op) = .empty,
ranges: std.ArrayList(Range) = .empty,
nocase: bool = false,
groups: u32 = 1,
/// Bytes that a match can start with.
first: std.StaticBitSet(256) = .full,
/// It may match beyond one line.
lines: bool = false,

pub fn deinit(r: *Regex, gpa: Allocator) void {
    r.ops.deinit(gpa);
    r.ranges.deinit(gpa);
}

pub fn compile(gpa: Allocator, pattern: []const u8, nocase: bool) Error!Regex {
    var r: Regex = .{ .nocase = nocase };
    errdefer r.deinit(gpa);
    var p: Parser = .{ .r = &r, .gpa = gpa, .s = pattern };
    try p.op(.{ .save = 0 });
    try p.choice(0);
    if (p.i < pattern.len) return error.Unopened;
    try p.op(.{ .save = 1 });
    try p.op(.match);
    r.starts();
    return r;
}

const Parser = struct {
    r: *Regex,
    gpa: Allocator,
    s: []const u8,
    i: usize = 0,

    fn at(p: *const Parser) u32 {
        return @intCast(p.r.ops.items.len);
    }
    fn op(p: *Parser, o: Op) Error!void {
        if (p.r.ops.items.len >= most_ops) return error.TooLong;
        try p.r.ops.append(p.gpa, o);
    }
    fn next(p: *Parser) u21 {
        const c = decode(p.s, p.i);
        p.i += c.n;
        return c.cp;
    }
    fn eat(p: *Parser, s: []const u8) bool {
        if (!std.mem.startsWith(u8, p.s[p.i..], s)) return false;
        p.i += s.len;
        return true;
    }

    fn choice(p: *Parser, depth: u32) Error!void {
        if (depth > 100) return error.TooLong;
        const start = p.at();
        try p.sequence(depth);
        if (!p.eat("|")) return;
        // split L1, L2; L1: the first; jump out; L2: the rest
        try p.insert(start, .{ .split = .{ start + 1, 0 } });
        const out = p.at();
        try p.op(.{ .jump = 0 });
        p.r.ops.items[start].split[1] = p.at();
        try p.choice(depth + 1);
        p.r.ops.items[out].jump = p.at();
    }

    /// Put in an instruction and move the targets after it.
    fn insert(p: *Parser, where: u32, o: Op) Error!void {
        if (p.r.ops.items.len >= most_ops) return error.TooLong;
        try p.r.ops.insert(p.gpa, where, o);
        for (p.r.ops.items[where + 1 ..]) |*x| switch (x.*) {
            .split => |*t| for (t) |*v| {
                if (v.* >= where) v.* += 1;
            },
            .jump => |*v| if (v.* >= where) {
                v.* += 1;
            },
            else => {},
        };
    }

    fn sequence(p: *Parser, depth: u32) Error!void {
        while (p.i < p.s.len and p.s[p.i] != '|' and p.s[p.i] != ')') {
            const start = p.at();
            const group = p.r.groups;
            try p.atom(depth);
            while (p.i < p.s.len) {
                var lo: u32 = 0;
                var hi: ?u32 = null;
                switch (p.s[p.i]) {
                    '*' => p.i += 1,
                    '+' => {
                        lo = 1;
                        p.i += 1;
                    },
                    '?' => {
                        hi = 1;
                        p.i += 1;
                    },
                    '{' => {
                        const end = std.mem.findScalarPos(u8, p.s, p.i, '}') orelse return error.BadRepeat;
                        const t = p.s[p.i + 1 .. end];
                        const comma = std.mem.findScalar(u8, t, ',');
                        lo = std.fmt.parseInt(u32, t[0 .. comma orelse t.len], 10) catch return error.BadRepeat;
                        hi = if (comma) |c| (if (c + 1 == t.len) null else std.fmt.parseInt(u32, t[c + 1 ..], 10) catch return error.BadRepeat) else lo;
                        if (hi != null and hi.? < lo) return error.BadRepeat;
                        if (lo > 1000 or (hi orelse 0) > 1000) return error.TooLong;
                        p.i = end + 1;
                    },
                    else => break,
                }
                const lazy = p.eat("?");
                try p.repeat(start, lo, hi, lazy);
            }
            _ = group;
        }
    }

    /// Repeat what has been written since `start`.
    fn repeat(p: *Parser, start: u32, lo: u32, hi: ?u32, lazy: bool) Error!void {
        const size = p.at() - start;
        const unit = try p.gpa.dupe(Op, p.r.ops.items[start..]);
        defer p.gpa.free(unit);
        p.r.ops.shrinkRetainingCapacity(start);
        for (0..lo) |_| try p.copy(unit, start);
        if (hi) |h| {
            // Each one more is optional, inside the one before.
            const from = p.at();
            for (0..h - lo) |_| {
                try p.op(.{ .split = .{ 0, 0 } });
                try p.copy(unit, start);
            }
            var at_op = from;
            while (at_op < p.at()) : (at_op += size + 1) p.r.ops.items[at_op].split = if (lazy) .{ p.at(), at_op + 1 } else .{ at_op + 1, p.at() };
        } else {
            const top = p.at();
            try p.op(.{ .split = .{ 0, 0 } });
            try p.copy(unit, start);
            try p.op(.{ .jump = top });
            p.r.ops.items[top].split = if (lazy) .{ p.at(), top + 1 } else .{ top + 1, p.at() };
        }
    }
    fn copy(p: *Parser, unit: []const Op, from: u32) Error!void {
        const base = p.at();
        for (unit) |o| try p.op(switch (o) {
            .split => |t| .{ .split = .{ t[0] - from + base, t[1] - from + base } },
            .jump => |t| .{ .jump = t - from + base },
            else => o,
        });
    }

    fn atom(p: *Parser, depth: u32) Error!void {
        const c = p.next();
        switch (c) {
            '(' => {
                var slot: ?u32 = null;
                if (p.eat("?")) {
                    if (p.eat("=") or p.eat("!") or p.eat("<=") or p.eat("<!")) return error.LookAround;
                    if (p.eat("P<") or p.eat("<")) {
                        p.i = (std.mem.findScalarPos(u8, p.s, p.i, '>') orelse return error.Unclosed) + 1;
                        slot = p.r.groups;
                    } else if (!p.eat(":")) {
                        // (?i) at the front, for the whole pattern.
                        if (p.eat("i)")) p.r.nocase = true else if (!p.eat("m)")) return error.BadFlag;
                        return;
                    }
                } else slot = p.r.groups;
                if (slot) |n| {
                    p.r.groups += 1;
                    if (n < groups_max) try p.op(.{ .save = n * 2 });
                }
                try p.choice(depth + 1);
                if (!p.eat(")")) return error.Unclosed;
                if (slot) |n| if (n < groups_max) try p.op(.{ .save = n * 2 + 1 });
            },
            '[' => try p.class(),
            '.' => try p.op(.any),
            '^' => try p.op(.{ .look = .line_start }),
            '$' => try p.op(.{ .look = .line_end }),
            '*', '+', '?' => return error.NothingToRepeat,
            '\\' => {
                if (p.i == p.s.len) return error.BadEscape;
                const e = p.s[p.i];
                const look: ?Look = switch (e) {
                    'b' => .word,
                    'B' => .not_word,
                    'A' => .text_start,
                    'z' => .text_end,
                    else => null,
                };
                if (look) |l| {
                    p.i += 1;
                    return p.op(.{ .look = l });
                }
                const from: u32 = @intCast(p.r.ranges.items.len);
                if (try p.set()) |not| {
                    if (e == 's' or e == 'D' or e == 'W') p.r.lines = true;
                    return p.op(.{ .class = .{ .from = from, .to = @intCast(p.r.ranges.items.len), .not = not } });
                }
                if (e >= '1' and e <= '9') return error.BackReference;
                try p.op(.{ .char = try p.escaped() });
            },
            else => try p.op(.{ .char = c }),
        }
        switch (p.r.ops.getLast()) {
            .char => |*x| if (x.* == '\n') {
                p.r.lines = true;
            },
            else => {},
        }
    }

    /// After a backslash: \d, \w and \s. Tells whether it is the opposite.
    fn set(p: *Parser) Error!?bool {
        const e = p.s[p.i];
        const list: []const Range = switch (e) {
            'd', 'D' => &.{.{ .lo = '0', .hi = '9' }},
            'w', 'W' => &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = '_', .hi = '_' }, .{ .lo = 'a', .hi = 'z' }, .{ .lo = 0xaa, .hi = 0xaa }, .{ .lo = 0xb5, .hi = 0xb5 }, .{ .lo = 0xba, .hi = 0xba }, .{ .lo = 0xc0, .hi = 0xd6 }, .{ .lo = 0xd8, .hi = 0xf6 }, .{ .lo = 0xf8, .hi = 0x1fff }, .{ .lo = 0x2c00, .hi = 0x2dff }, .{ .lo = 0x3040, .hi = 0xd7ff }, .{ .lo = 0xf900, .hi = 0xfdff }, .{ .lo = 0x10000, .hi = 0x1efff }, .{ .lo = 0x20000, .hi = 0x3ffff } },
            's', 'S' => &.{ .{ .lo = '\t', .hi = '\r' }, .{ .lo = ' ', .hi = ' ' }, .{ .lo = 0xa0, .hi = 0xa0 }, .{ .lo = 0x2000, .hi = 0x200a }, .{ .lo = 0x3000, .hi = 0x3000 } },
            else => return null,
        };
        p.i += 1;
        try p.r.ranges.appendSlice(p.gpa, list);
        return std.ascii.isUpper(e);
    }

    fn escaped(p: *Parser) Error!u21 {
        const e = p.next();
        return switch (e) {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            'f' => 0x0c,
            'v' => 0x0b,
            '0' => 0,
            'x', 'u' => {
                var hex: []const u8 = undefined;
                if (p.eat("{")) {
                    const end = std.mem.findScalarPos(u8, p.s, p.i, '}') orelse return error.BadEscape;
                    hex = p.s[p.i..end];
                    p.i = end + 1;
                } else {
                    const n: usize = if (e == 'x') 2 else 4;
                    if (p.i + n > p.s.len) return error.BadEscape;
                    hex = p.s[p.i..][0..n];
                    p.i += n;
                }
                const v = std.fmt.parseInt(u21, hex, 16) catch return error.BadEscape;
                return if (v > 0x10ffff) error.BadEscape else v;
            },
            else => if (e < 128 and std.ascii.isAlphanumeric(@intCast(e))) error.BadEscape else e,
        };
    }

    fn class(p: *Parser) Error!void {
        const not = p.eat("^");
        const from: u32 = @intCast(p.r.ranges.items.len);
        var begun = false;
        while (true) {
            if (p.i >= p.s.len) return error.Unclosed;
            if (p.s[p.i] == ']' and begun) break;
            begun = true;
            if (p.eat("[:")) {
                const end = std.mem.findPos(u8, p.s, p.i, ":]") orelse return error.Unclosed;
                const names = [_]struct { []const u8, []const Range }{
                    .{ "alpha", &.{ .{ .lo = 'a', .hi = 'z' }, .{ .lo = 'A', .hi = 'Z' } } },
                    .{ "digit", &.{.{ .lo = '0', .hi = '9' }} },
                    .{ "alnum", &.{ .{ .lo = 'a', .hi = 'z' }, .{ .lo = 'A', .hi = 'Z' }, .{ .lo = '0', .hi = '9' } } },
                    .{ "space", &.{ .{ .lo = '\t', .hi = '\r' }, .{ .lo = ' ', .hi = ' ' } } },
                    .{ "upper", &.{.{ .lo = 'A', .hi = 'Z' }} },
                    .{ "lower", &.{.{ .lo = 'a', .hi = 'z' }} },
                    .{ "punct", &.{ .{ .lo = '!', .hi = '/' }, .{ .lo = ':', .hi = '@' }, .{ .lo = '[', .hi = '`' }, .{ .lo = '{', .hi = '~' } } },
                };
                for (names) |n| {
                    if (!std.mem.eql(u8, n[0], p.s[p.i..end])) continue;
                    try p.r.ranges.appendSlice(p.gpa, n[1]);
                    break;
                } else return error.BadEscape;
                p.i = end + 2;
                continue;
            }
            const lo = (try p.member()) orelse continue;
            if (p.i + 1 < p.s.len and p.s[p.i] == '-' and p.s[p.i + 1] != ']') {
                p.i += 1;
                const hi = (try p.member()) orelse return error.BadRange;
                if (hi < lo) return error.BadRange;
                try p.r.ranges.append(p.gpa, .{ .lo = lo, .hi = hi });
            } else try p.r.ranges.append(p.gpa, .{ .lo = lo, .hi = lo });
        }
        p.i += 1;
        const o: Op = .{ .class = .{ .from = from, .to = @intCast(p.r.ranges.items.len), .not = not } };
        if (p.r.takes(o, '\n')) p.r.lines = true;
        try p.op(o);
    }
    /// One character of a class; null when it was a set of them.
    fn member(p: *Parser) Error!?u21 {
        const c = p.next();
        if (c != '\\') return c;
        if (p.i == p.s.len) return error.Unclosed;
        const from = p.r.ranges.items.len;
        const not = (try p.set()) orelse {
            if (p.s[p.i] == 'b') {
                p.i += 1;
                return 8;
            }
            return try p.escaped();
        };
        if (!not) return null;
        // The opposite: the gaps between the ranges, which are in order.
        const list = try p.gpa.dupe(Range, p.r.ranges.items[from..]);
        defer p.gpa.free(list);
        p.r.ranges.shrinkRetainingCapacity(from);
        var lo: u21 = 0;
        for (list) |x| {
            if (x.lo > lo) try p.r.ranges.append(p.gpa, .{ .lo = lo, .hi = x.lo - 1 });
            lo = x.hi + 1;
        }
        try p.r.ranges.append(p.gpa, .{ .lo = lo, .hi = 0x10ffff });
        return null;
    }
};

const Char = struct { cp: u21, n: u3 };
/// Bytes that are no text count as one character each, unlike any other.
fn decode(s: []const u8, i: usize) Char {
    const b = s[i];
    if (b < 0x80) return .{ .cp = b, .n = 1 };
    const n = std.unicode.utf8ByteSequenceLength(b) catch return .{ .cp = 0x1f0000 + @as(u21, b), .n = 1 };
    if (i + n > s.len) return .{ .cp = 0x1f0000 + @as(u21, b), .n = 1 };
    const cp = std.unicode.utf8Decode(s[i..][0..n]) catch return .{ .cp = 0x1f0000 + @as(u21, b), .n = 1 };
    return .{ .cp = cp, .n = n };
}

fn fold(c: u21) u21 {
    return switch (c) {
        'A'...'Z' => c + 32,
        // Latin, Greek and Cyrillic capitals.
        0xc0...0xd6, 0xd8...0xde => c + 32,
        0x391...0x3a1, 0x3a3...0x3a9, 0x410...0x42f => c + 32,
        0x400...0x40f => c + 80,
        else => c,
    };
}
fn unfold(c: u21) u21 {
    return switch (c) {
        'a'...'z' => c - 32,
        0xe0...0xf6, 0xf8...0xfe => c - 32,
        0x3b1...0x3c1, 0x3c3...0x3c9, 0x430...0x44f => c - 32,
        0x450...0x45f => c - 80,
        else => c,
    };
}

fn takes(r: *const Regex, o: Op, c: u21) bool {
    return switch (o) {
        .char => |x| x == c or (r.nocase and fold(x) == fold(c)),
        .any => c != '\n' and c != '\r',
        .class => |k| {
            const list = r.ranges.items[k.from..k.to];
            const in = for (list) |x| {
                if (c >= x.lo and c <= x.hi) break true;
                if (r.nocase) {
                    const a = fold(c);
                    const b = unfold(c);
                    if ((a >= x.lo and a <= x.hi) or (b >= x.lo and b <= x.hi)) break true;
                }
            } else false;
            return in != k.not;
        },
        else => false,
    };
}

/// Find the bytes that a match can start with, to run over the others.
fn starts(r: *Regex) void {
    var seen: std.StaticBitSet(most_ops) = .empty;
    var stack: [256]u32 = undefined;
    var n: usize = 1;
    stack[0] = 0;
    var set: std.StaticBitSet(256) = .empty;
    while (n > 0) {
        n -= 1;
        const i = stack[n];
        if (seen.isSet(i)) continue;
        seen.set(i);
        if (n + 2 > stack.len) return;
        switch (r.ops.items[i]) {
            .match => return,
            .split => |t| {
                stack[n] = t[0];
                stack[n + 1] = t[1];
                n += 2;
            },
            .jump => |t| {
                stack[n] = t;
                n += 1;
            },
            .save, .look => {
                stack[n] = i + 1;
                n += 1;
            },
            else => |o| {
                for (0..128) |b| if (r.takes(o, @intCast(b))) set.set(b);
                for (128..256) |b| set.set(b);
            },
        }
    }
    r.first = set;
}

fn wordy(c: u21) bool {
    return switch (c) {
        '0'...'9', 'A'...'Z', '_', 'a'...'z' => true,
        else => c >= 0xc0 and c != 0xd7 and c != 0xf7 and !(c >= 0x2000 and c < 0x2c00) and !(c >= 0x3000 and c < 0x3040) and c < 0x1f0000,
    };
}
/// The character that ends at `i`.
fn before(s: []const u8, i: usize) ?u21 {
    if (i == 0) return null;
    var k = i - 1;
    while (k > 0 and i - k < 4 and s[k] & 0xc0 == 0x80) k -= 1;
    const c = decode(s, k);
    return if (k + c.n == i) c.cp else decode(s, i - 1).cp;
}

/// Reusable space for matching.
pub const Room = struct {
    lists: [2]std.ArrayList(Thread) = @splat(.empty),
    saves: [2]std.ArrayList(usize) = @splat(.empty),
    mark: std.ArrayList(u32) = .empty,
    turn: u32 = 0,
    stack: std.ArrayList(Task) = .empty,
    now: std.ArrayList(usize) = .empty,

    const Thread = u32;
    const Task = union(enum) { go: u32, put_back: struct { slot: u32, was: usize } };

    pub fn deinit(m: *Room, gpa: Allocator) void {
        for (&m.lists) |*l| l.deinit(gpa);
        for (&m.saves) |*l| l.deinit(gpa);
        m.mark.deinit(gpa);
        m.stack.deinit(gpa);
        m.now.deinit(gpa);
    }
};

/// The leftmost match in `s` from `from`. `s` starts at a line or a character
/// that is only looked at, never matched, when `from` is over 0. With `whole`
/// false there is more text after `s`; `open` then tells that it would matter,
/// and an empty match that one may begin there.
pub fn find(r: *const Regex, gpa: Allocator, m: *Room, s: []const u8, from: usize, whole: bool, groups: ?*Groups) !?struct { at: usize, end: usize, open: bool } {
    const slots: usize = if (groups != null) @min(r.groups, groups_max) * 2 else 2;
    if (m.mark.items.len < r.ops.items.len) {
        const old = m.mark.items.len;
        try m.mark.resize(gpa, r.ops.items.len);
        @memset(m.mark.items[old..], 0);
    }
    try m.now.resize(gpa, slots);
    for (&m.lists) |*l| l.clearRetainingCapacity();
    for (&m.saves) |*l| l.clearRetainingCapacity();
    var best: ?[2]usize = null;
    var cur: usize = 0;
    var i = from;
    while (true) {
        const list = &m.lists[cur];
        if (list.items.len == 0) {
            if (best != null) break;
            while (i < s.len and !r.first.isSet(s[i])) i += 1;
            // Inside a character nothing starts.
            if (i > s.len) break;
        }
        m.turn +%= 1;
        if (m.turn == 0) {
            @memset(m.mark.items, 0);
            m.turn = 1;
        }
        // The threads were added for this place already; mark them as there.
        for (list.items) |t| m.mark.items[t] = m.turn;
        if (best == null) {
            @memset(m.now.items, none);
            try r.add(gpa, m, cur, 0, s, i, whole, slots);
        }
        const c: ?Char = if (i < s.len) decode(s, i) else null;
        const next = 1 - cur;
        m.lists[next].clearRetainingCapacity();
        m.saves[next].clearRetainingCapacity();
        m.turn +%= 1;
        if (m.turn == 0) {
            @memset(m.mark.items, 0);
            m.turn = 1;
        }
        for (list.items, 0..) |t, k| {
            const o = r.ops.items[t];
            const saved = m.saves[cur].items[k * slots ..][0..slots];
            if (o == .match) {
                best = .{ saved[0], i };
                if (groups) |g| {
                    g.* = @splat(@splat(none));
                    for (0..slots / 2) |n| g[n] = .{ saved[n * 2], saved[n * 2 + 1] };
                    g[0] = .{ saved[0], i };
                }
                break; // the ones after it count for less
            }
            if (c) |x| if (r.takes(o, x.cp)) {
                @memcpy(m.now.items, saved);
                try r.add(gpa, m, next, t + 1, s, i + x.n, whole, slots);
            };
        }
        if (c == null) {
            // Something was still going on where the text ends.
            if (best) |b| return .{ .at = b[0], .end = b[1], .open = !whole };
            if (whole) return null;
            var least: usize = none;
            for (0..list.items.len) |k| least = @min(least, m.saves[cur].items[k * slots]);
            return if (least < s.len) .{ .at = least, .end = least, .open = true } else null;
        }
        i += c.?.n;
        cur = next;
    }
    const b = best orelse return null;
    return .{ .at = b[0], .end = b[1], .open = false };
}

/// Follow everything that takes no text, in order.
fn add(r: *const Regex, gpa: Allocator, m: *Room, list: usize, start: u32, s: []const u8, i: usize, whole: bool, slots: usize) !void {
    m.stack.clearRetainingCapacity();
    try m.stack.append(gpa, .{ .go = start });
    while (m.stack.pop()) |task| switch (task) {
        .put_back => |b| m.now.items[b.slot] = b.was,
        .go => |pc| {
            if (m.mark.items[pc] == m.turn) continue;
            m.mark.items[pc] = m.turn;
            switch (r.ops.items[pc]) {
                .jump => |t| try m.stack.append(gpa, .{ .go = t }),
                .split => |t| {
                    try m.stack.append(gpa, .{ .go = t[1] });
                    try m.stack.append(gpa, .{ .go = t[0] });
                },
                .save => |n| {
                    if (n < slots) {
                        try m.stack.append(gpa, .{ .put_back = .{ .slot = n, .was = m.now.items[n] } });
                        m.now.items[n] = i;
                    }
                    try m.stack.append(gpa, .{ .go = pc + 1 });
                },
                .look => |l| {
                    const ok = switch (l) {
                        .line_start => i == 0 or s[i - 1] == '\n',
                        .line_end => if (i == s.len) whole else s[i] == '\n' or (s[i] == '\r' and i + 1 < s.len and s[i + 1] == '\n'),
                        .text_start => i == 0,
                        .text_end => i == s.len and whole,
                        .word, .not_word => ((if (before(s, i)) |c| wordy(c) else false) != (i < s.len and wordy(decode(s, i).cp))) == (l == .word),
                    };
                    if (ok) try m.stack.append(gpa, .{ .go = pc + 1 });
                },
                else => {
                    try m.lists[list].append(gpa, pc);
                    try m.saves[list].appendSlice(gpa, m.now.items);
                },
            }
        },
    };
}

/// What to put in place of a match: `$1` and `${1}` are its groups, `$$` a
/// dollar, `\n` and `\t` as usual.
pub fn expand(gpa: Allocator, out: *std.ArrayList(u8), with: []const u8, s: []const u8, g: *const Groups) !void {
    var i: usize = 0;
    while (i < with.len) {
        const c = with[i];
        if (c == '\\' and i + 1 < with.len) {
            const e: ?u8 = switch (with[i + 1]) {
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                '\\' => '\\',
                '$' => '$',
                else => null,
            };
            if (e) |x| {
                try out.append(gpa, x);
                i += 2;
                continue;
            }
        }
        if (c == '$' and i + 1 < with.len) {
            if (with[i + 1] == '$') {
                try out.append(gpa, '$');
                i += 2;
                continue;
            }
            const braces = with[i + 1] == '{';
            const from = i + 1 + @intFromBool(braces);
            var to = from;
            while (to < with.len and to - from < 2 and std.ascii.isDigit(with[to])) to += 1;
            if (to > from and (!braces or (to < with.len and with[to] == '}'))) {
                const n = std.fmt.parseInt(usize, with[from..to], 10) catch 0;
                if (n < groups_max and g[n][0] != none and g[n][1] != none) try out.appendSlice(gpa, s[g[n][0]..g[n][1]]);
                i = to + @intFromBool(braces);
                continue;
            }
        }
        try out.append(gpa, c);
        i += 1;
    }
}

fn check(pattern: []const u8, nocase: bool, s: []const u8, want: ?[]const u8) !void {
    const gpa = std.testing.allocator;
    var r = try compile(gpa, pattern, nocase);
    defer r.deinit(gpa);
    var m: Room = .{};
    defer m.deinit(gpa);
    var g: Groups = undefined;
    const got = try r.find(gpa, &m, s, 0, true, &g);
    const fast = try r.find(gpa, &m, s, 0, true, null);
    try std.testing.expectEqual(got, fast);
    errdefer std.debug.print("pattern {s}\n", .{pattern});
    if (want) |w| try std.testing.expectEqualStrings(w, s[(got orelse return error.NoMatch).at..got.?.end]) else try std.testing.expectEqual(null, got);
}

test "patterns" {
    try check("b+", false, "aabbbc", "bbb");
    try check("b+?", false, "aabbbc", "b");
    try check("a|ab", false, "xab", "a");
    try check("(?:ab|a)(c|bcd)", false, "abcd", "abc");
    try check("x*", false, "aax", "");
    try check("[^a-c]+", false, "abcxyz", "xyz");
    try check("[]a]+", false, "x]a]", "]a]");
    try check("[a\\-z]+", false, "b-az", "-az");
    try check("\\d{2,3}", false, "1 22 4444", "22");
    try check("\\d{3}", false, "1 22 4444", "444");
    try check("(a{2}){2}", false, "aaaaa", "aaaa");
    try check("\\bfoo\\b", false, "food foo", "foo");
    try check("^b.*$", false, "ab\nbcd\nx", "bcd");
    try check("^b.*$", false, "ab\r\nbcd\r\nx", "bcd");
    try check("c$", false, "c \nabc", "c");
    try check("\\x41\\u{e9}", false, "xAé", "Aé");
    try check(".", false, "é", "é");
    try check("É+", true, "xéÉ", "éÉ");
    try check("HELLO", true, "say Hello", "Hello");
    try check("[A-F]+", true, "xabcz", "abc");
    try check("(?i)abc", false, "xABC", "ABC");
    try check("a\\nb", false, "xa\nb", "a\nb");
    try check("[\\W]+", false, "ab, c", ", ");
    try check("[[:digit:]]+", false, "ab12", "12");
    try check("(a*)*b", false, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaac", null);
    try check("(x+x+)+y", false, "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", null);
    try check("foo.*bar|foo", false, "foo ba", "foo");
    const bad = [_]struct { []const u8, Error }{ .{ "(a", error.Unclosed }, .{ "a)", error.Unopened }, .{ "[a", error.Unclosed }, .{ "*a", error.NothingToRepeat }, .{ "[z-a]", error.BadRange }, .{ "a{2", error.BadRepeat }, .{ "(?=a)", error.LookAround }, .{ "(a)\\1", error.BackReference }, .{ "\\q", error.BadEscape }, .{ "a\\", error.BadEscape }, .{ "((a{1000}){1000}){1000}", error.TooLong } };
    for (bad) |b| try std.testing.expectError(b[1], compile(std.testing.allocator, b[0], false));
}

test "groups and replacements" {
    const gpa = std.testing.allocator;
    var r = try compile(gpa, "(\\w+)@(\\w+)(!)?", false);
    defer r.deinit(gpa);
    var m: Room = .{};
    defer m.deinit(gpa);
    var g: Groups = undefined;
    const s = "to me@home now";
    _ = (try r.find(gpa, &m, s, 0, true, &g)).?;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try expand(gpa, &out, "${2}1.$1$3 $$5\\t$9 $x", s, &g);
    try std.testing.expectEqualStrings("home1.me $5\t $x", out.items);
}

test "nothing breaks on odd patterns" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(7);
    const rand = prng.random();
    const parts = "ab(|)[]^$.*+?{2,}\\dwb-é\n";
    var m: Room = .{};
    defer m.deinit(gpa);
    for (0..4000) |_| {
        var p: [12]u8 = undefined;
        var t: [30]u8 = undefined;
        for (&p) |*c| c.* = parts[rand.uintLessThan(usize, parts.len)];
        for (&t) |*c| c.* = parts[rand.uintLessThan(usize, parts.len)];
        var r = compile(gpa, p[0..rand.intRangeAtMost(usize, 1, p.len)], rand.boolean()) catch continue;
        defer r.deinit(gpa);
        var g: Groups = undefined;
        if (try r.find(gpa, &m, &t, 0, true, &g)) |x| {
            try std.testing.expect(x.at <= x.end and x.end <= t.len);
            // A search from the match itself has to find it again.
            const again = (try r.find(gpa, &m, &t, x.at, true, null)).?;
            try std.testing.expectEqual(x.at, again.at);
            try std.testing.expectEqual(x.end, again.end);
        }
    }
}
