//! Turn v3 replacements into the closest group of line edits, trimming the
//! common part on both sides to show ordinary insertions as ghost text.
const std = @import("std");
const git = @import("../git/git.zig");
const doc = @import("../text/doc.zig");
const Doc = doc.Doc;
const Range = @import("context.zig").Range;
const Allocator = std.mem.Allocator;
const testing = std.testing;

pub const Response = struct {
    request_id: []const u8,
    model_version: ?[]const u8 = null,
    editable_range: Range,
    output: []const u8,
    cursor_offset: ?usize = null,
};

pub const Part = enum { full, word, line };

pub const Proposal = struct {
    lo: usize,
    hi: usize,
    text: []const u8,
    cursor: usize,

    pub fn jump(p: Proposal, d: *Doc) bool {
        const row = d.buf.lineOf(d.main().head);
        return row + 2 < d.buf.lineOf(p.lo) or row > d.buf.lineOf(p.hi) + 2;
    }

    pub fn insertion(p: Proposal, pos: usize) bool {
        return p.lo == pos and p.lo == p.hi;
    }

    /// Keep the untyped suffix when the user types through a suggestion.
    /// The caller checks the *entire* document length and the version too.
    pub fn consume(p: *Proposal, d: *Doc, pos: usize, len: usize) bool {
        const head = d.main().head;
        if (!p.insertion(pos) or head <= pos or head - pos > p.text.len or
            d.buf.len() != len + head - pos) return false;
        const n = head - pos;
        var tmp: [4096]u8 = undefined;
        if (n > tmp.len or !std.mem.eql(u8, d.buf.read(pos, tmp[0..n]), p.text[0..n])) return false;
        p.lo = head;
        p.hi = head;
        p.text = p.text[n..];
        return true;
    }

    pub fn apply(p: *Proposal, d: *Doc, part: Part) !bool {
        const n = if (p.insertion(d.main().head)) portion(p.text, part) else p.text.len;
        const done = n == p.text.len;
        try d.apply(.none, &.{.{ .lo = p.lo, .hi = p.hi, .text = p.text[0..n] }}, false);
        d.select(.at(if (done) p.cursor else p.lo + n));
        if (!done) {
            p.lo += n;
            p.hi = p.lo;
            p.text = p.text[n..];
        }
        return done;
    }
};

fn portion(text: []const u8, part: Part) usize {
    switch (part) {
        .full => return text.len,
        .line => return if (std.mem.findScalar(u8, text, '\n')) |i| i + 1 else text.len,
        .word => {
            if (text.len == 0) return 0;
            const alpha = std.ascii.isAlphabetic(text[0]) or text[0] >= 0x80;
            for (text, 0..) |c, i| if ((std.ascii.isAlphabetic(c) or c >= 0x80) != alpha) return i;
            return text.len;
        },
    }
}

fn boundary(s: []const u8, at: usize) bool {
    return at == s.len or (at < s.len and s[at] & 0xc0 != 0x80 and
        !(at > 0 and s[at - 1] == '\r' and s[at] == '\n'));
}

fn offset(text: []const u8, row: usize) usize {
    var pos: usize = 0;
    for (0..row) |_| pos = (std.mem.findScalarPos(u8, text, pos, '\n') orelse return text.len) + 1;
    return pos;
}

/// Hunks at most a line apart belong together.
fn grouped(hunks: []git.Hunk) []git.Hunk {
    var n: usize = 0;
    for (hunks) |h| {
        if (n > 0 and h.a0 <= hunks[n - 1].a1 + 1) {
            hunks[n - 1].a1 = h.a1;
            hunks[n - 1].b1 = h.b1;
        } else {
            hunks[n] = h;
            n += 1;
        }
    }
    return hunks[0..n];
}

/// All that one reply changes: what is closest to the cursor, and the others
/// in the order of the text, to go on with when that is accepted.
pub const Set = struct {
    first: Proposal,
    rest: []Proposal,

    /// The text got longer or shorter by `by` at `pos`.
    pub fn shift(s: *Set, pos: usize, was: usize, is: usize) void {
        for (s.rest) |*p| if (p.lo > pos) {
            p.lo = p.lo + is - was;
            p.hi = p.hi + is - was;
            p.cursor = p.cursor + is - was;
        };
    }
    /// Take the one after the first, around the end.
    pub fn advance(s: *Set) bool {
        if (s.rest.len == 0) return false;
        const at = for (s.rest, 0..) |p, i| {
            if (p.lo > s.first.lo) break i;
        } else 0;
        s.first = s.rest[at];
        @memmove(s.rest[at .. s.rest.len - 1], s.rest[at + 1 ..]);
        s.rest.len -= 1;
        return true;
    }
};

pub const Small = struct { lo: usize, hi: usize, text: []const u8 };

fn tokens(al: Allocator, s: []const u8, ends: *std.ArrayList(usize)) ![]const u64 {
    var out: std.ArrayList(u64) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const from = i;
        if (std.mem.startsWith(u8, s[i..], "@\"")) {
            const end = std.mem.findAnyPos(u8, s, i + 2, "\"\n") orelse s.len;
            i = if (end < s.len and s[end] == '"') end + 1 else i + 1;
        } else {
            const c = s[i];
            i += 1;
            const wordy = std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
            if (wordy) while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '_' or s[i] >= 0x80)) {
                i += 1;
            };
        }
        try out.append(al, std.hash.Wyhash.hash(0, s[from..i]));
        try ends.append(al, i);
    }
    return out.items;
}

/// A replacement as changes of single words, when lines stay lines and most
/// of them stays as it is. Null when it is better shown as a whole.
pub fn small(al: Allocator, d: *Doc, p: Proposal) !?[]const Small {
    if (p.hi - p.lo > 8192 or p.text.len > 8192) return null;
    if (p.lo == p.hi) {
        if (std.mem.findAny(u8, p.text, "\r\n\t") != null) return null;
        return try al.dupe(Small, &.{.{ .lo = p.lo, .hi = p.hi, .text = p.text }});
    }
    // Whole words, though the ends that are the same were taken off.
    const lines = [2]usize{ d.buf.lineStart(d.buf.lineOf(p.lo)), d.lineEnd(d.buf.lineOf(p.hi)) };
    if (lines[1] - lines[0] > 16384) return null;
    const old = d.buf.read(lines[0], try al.alloc(u8, lines[1] - lines[0]));
    const new = try std.mem.concat(al, u8, &.{ old[0 .. p.lo - lines[0]], p.text, old[p.hi - lines[0] ..] });
    if (std.mem.countScalar(u8, old, '\n') != std.mem.countScalar(u8, new, '\n')) return null;
    var a_ends: std.ArrayList(usize) = .empty;
    var b_ends: std.ArrayList(usize) = .empty;
    const a = try tokens(al, old, &a_ends);
    const b = try tokens(al, new, &b_ends);
    var hunks: std.ArrayList(git.Hunk) = .empty;
    try git.diff(al, a, b, &hunks);
    var out: std.ArrayList(Small) = .empty;
    var last: [2]usize = .{ 0, 0 };
    var gone: usize = 0;
    var words: usize = 0;
    for (hunks.items) |h| {
        const from = [2]usize{ if (h.a0 == 0) 0 else a_ends.items[h.a0 - 1], if (h.b0 == 0) 0 else b_ends.items[h.b0 - 1] };
        const to = [2]usize{ if (h.a1 == 0) 0 else a_ends.items[h.a1 - 1], if (h.b1 == 0) 0 else b_ends.items[h.b1 - 1] };
        gone += to[0] - from[0];
        const joins = out.items.len > 0 and from[0] <= last[0] + 1 and from[0] - last[0] == from[1] - last[1] and
            std.mem.findScalar(u8, old[last[0]..from[0]], '\n') == null;
        if (joins) {
            const x = &out.items[out.items.len - 1];
            x.hi = lines[0] + to[0];
            x.text = new[@intFromPtr(x.text.ptr) - @intFromPtr(new.ptr) .. to[1]];
        } else {
            try out.append(al, .{ .lo = lines[0] + from[0], .hi = lines[0] + to[0], .text = new[from[1]..to[1]] });
            words += 1;
        }
        last = to;
    }
    if (out.items.len == 0 or gone * 5 > old.len * 3 or words > 6 * (1 + std.mem.countScalar(u8, old, '\n'))) return null;
    for (out.items) |x| {
        if (std.mem.findAny(u8, x.text, "\r\n\t") != null) return null;
        if (std.mem.findScalar(u8, old[x.lo - lines[0] .. x.hi - lines[0]], '\n') != null) return null;
    }
    return out.items;
}

/// The returned text lives in the caller's arena.
pub fn compute(al: Allocator, d: *Doc, excerpt: Range, response: Response) !?Set {
    const span = response.editable_range;
    if (excerpt.end > d.buf.len() or excerpt.start > excerpt.end or span.start > span.end or
        span.end > excerpt.end - excerpt.start or response.output.len > 64 * 1024) return error.InvalidPrediction;
    const start = excerpt.start + span.start;
    const end = excerpt.start + span.end;
    const raw = response.output;
    if (!std.unicode.utf8ValidateSlice(raw)) return error.InvalidPrediction;
    for (raw, 0..) |c, i| if ((c < 32 and c != '\t' and c != '\n' and !(c == '\r' and i + 1 < raw.len and raw[i + 1] == '\n')) or c == 127) return error.InvalidPrediction;
    if (response.cursor_offset) |c| if (!boundary(raw, c)) return error.InvalidPrediction;
    for ([_]usize{ start, end }) |pos| if (d.buf.byte(pos)) |c| {
        if (c & 0xc0 == 0x80 or (c == '\n' and pos > 0 and d.buf.byte(pos - 1) == '\r')) return error.InvalidPrediction;
    };
    const old = d.buf.read(start, try al.alloc(u8, end - start));
    // Preserve the document's line endings and translate the predicted byte offset.
    var result: std.ArrayList(u8) = .empty;
    var cursor: ?usize = null;
    for (raw, 0..) |c, i| {
        if (response.cursor_offset == i) cursor = result.items.len;
        if (c == '\r') continue;
        if (d.crlf and c == '\n') try result.append(al, '\r');
        try result.append(al, c);
    }
    if (response.cursor_offset == raw.len) cursor = result.items.len;
    var new = result.items;
    // Zed diffs with a virtual final line break on both sides.
    if (!std.mem.endsWith(u8, old, "\n") and std.mem.endsWith(u8, new, "\n")) {
        new = new[0 .. new.len - @as(usize, if (d.crlf) 2 else 1)];
        if (cursor) |c| cursor = @min(c, new.len);
    } else if (std.mem.endsWith(u8, old, "\n") and new.len != 0 and !std.mem.endsWith(u8, new, "\n")) {
        try result.appendSlice(al, if (d.crlf) "\r\n" else "\n");
        new = result.items;
    }
    var hunks: std.ArrayList(git.Hunk) = .empty;
    // The scratch space for Myers can be much larger than the prediction.
    var scratch = std.heap.ArenaAllocator.init(d.gpa);
    defer scratch.deinit();
    const tmp = scratch.allocator();
    try git.diff(tmp, try git.hashLines(tmp, old), try git.hashLines(tmp, new), &hunks);
    if (hunks.items.len == 0) return null;
    const row = d.buf.lineOf(d.main().head) -| d.buf.lineOf(start);
    var out: std.ArrayList(Proposal) = .empty;
    var best: usize = 0;
    var distance: usize = std.math.maxInt(usize);
    for (grouped(hunks.items)) |h| {
        const p = proposal(start, old, new, h, cursor, hunks.items.len == 1) orelse continue;
        const dist = (h.a0 -| row) + (row -| (h.a1 -| 1));
        if (dist < distance) {
            distance = dist;
            best = out.items.len;
        }
        try out.append(al, p);
    }
    if (out.items.len == 0) return null;
    const first = out.orderedRemove(best);
    return .{ .first = first, .rest = out.items };
}

fn proposal(start: usize, old: []const u8, new: []const u8, group: git.Hunk, cursor: ?usize, alone: bool) ?Proposal {
    const a = offset(old, group.a0);
    const b = offset(new, group.b0);
    const was = old[a..offset(old, group.a1)];
    const now = new[b..offset(new, group.b1)];
    var prefix = std.mem.findDiff(u8, was, now) orelse return null;
    while (prefix > 0 and (!boundary(was, prefix) or !boundary(now, prefix))) prefix -= 1;
    var tail: usize = 0;
    while (tail < @min(was.len, now.len) - prefix and was[was.len - tail - 1] == now[now.len - tail - 1]) tail += 1;
    while (tail > 0 and (!boundary(was, was.len - tail) or !boundary(now, now.len - tail))) tail -= 1;
    const target = if (cursor) |c| blk: {
        if (alone) break :blk start + c;
        if (c >= b and c <= b + now.len) break :blk start + a + (c - b);
        break :blk start + a + now.len - tail;
    } else start + a + now.len - tail;
    return .{ .lo = start + a + prefix, .hi = start + a + was.len - tail, .text = now[prefix .. now.len - tail], .cursor = target };
}

fn propose(al: Allocator, d: *Doc, text: []const u8, cursor: ?usize) !?Proposal {
    const span: Range = .{ .start = 0, .end = d.buf.len() };
    return if (try compute(al, d, span, .{ .request_id = "id", .editable_range = span, .output = text, .cursor_offset = cursor })) |s| s.first else null;
}

test "partial predictions, typed prefixes and one-step undo" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const d = try doc.testDoc("let x = ;", "a.rs");
    defer d.destroy();
    d.select(.at(8));
    var p = (try propose(arena.allocator(), d, "let x = alpha() +\n    beta();\n", 13)).?;
    try testing.expect(p.insertion(8));
    try d.typed("a");
    try testing.expect(p.consume(d, 8, 9));
    try testing.expect(!try p.apply(d, .word));
    try doc.expectText(d, "let x = alpha;");
    try testing.expect(!try p.apply(d, .line));
    try doc.expectText(d, "let x = alpha() +\n;");
    try testing.expect(try p.apply(d, .full));
    try testing.expectEqual(13, d.main().head);
    try doc.expectText(d, "let x = alpha() +\n    beta();");
    try testing.expect(try d.undo());
    try doc.expectText(d, "let x = alpha() +\n;");
}

test "UTF-8 replacement, deletion, no-op and malformed offsets" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const d = try doc.testDoc("π = 1", "a.py");
    defer d.destroy();
    try testing.expect(try propose(al, d, "π = 1\n", null) == null);
    try testing.expectError(error.InvalidPrediction, propose(al, d, "θ", 1));
    try testing.expectError(error.InvalidPrediction, propose(al, d, "\x1b[31m", null));
    try testing.expectError(error.InvalidPrediction, compute(al, d, .{ .start = 0, .end = 3 }, .{
        .request_id = "",
        .editable_range = .{ .start = 1, .end = 99 },
        .output = "",
    }));
    var p = (try propose(al, d, "θ = 1", null)).?;
    try testing.expect(try p.apply(d, .full));
    try doc.expectText(d, "θ = 1");
    p = (try propose(al, d, "", null)).?;
    try testing.expect(try p.apply(d, .word));
    try doc.expectText(d, "");
}

test "only the nearby hunk changes, distant edits require a jump" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const d = try doc.testDoc("a\nb\nc\nd\ne", "a.zig");
    defer d.destroy();
    var p = (try propose(al, d, "A\nb\nc\nd\nE", null)).?;
    try testing.expect(try p.apply(d, .full));
    try doc.expectText(d, "A\nb\nc\nd\ne");
    p = (try propose(al, d, "A\nb\nc\nd\nE", null)).?;
    try testing.expect(p.jump(d));
}

test "one reply goes on to its other changes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const d = try doc.testDoc("a\nb\nc\nd\ne\nf\nf\ng", "a.zig");
    defer d.destroy();
    d.select(.at(8));
    const span: Range = .{ .start = 0, .end = d.buf.len() };
    var s = (try compute(arena.allocator(), d, span, .{ .request_id = "", .editable_range = span, .output = "AAA\nb\nc\nd\nEEE\nf\nf\nGGG" })).?;
    try testing.expectEqual(2, s.rest.len);
    while (true) {
        const was = d.buf.len();
        try testing.expect(try s.first.apply(d, .full));
        s.shift(s.first.lo, was, d.buf.len());
        if (!s.advance()) break;
    }
    try doc.expectText(d, "AAA\nb\nc\nd\nEEE\nf\nf\nGGG");
}

test "only the words that change, or the whole when most does" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const d = try doc.testDoc("if (total < 0) total = 0;\nreturn total + tax;", "a.zig");
    defer d.destroy();
    var p = (try propose(al, d, "if (@\"total\" < 0) @\"total\" = 0;\nreturn @\"total\" + tax;", null)).?;
    const list = (try small(al, d, p)).?;
    try testing.expectEqual(3, list.len);
    for (list) |x| {
        try testing.expectEqualStrings("@\"total\"", x.text);
        try testing.expectEqual(5, x.hi - x.lo);
    }
    p = (try propose(al, d, "while (more()) next();\nbreak;", null)).?;
    try testing.expect(try small(al, d, p) == null);
    p = (try propose(al, d, "if (total < 0) {\n    total = 0;\n}\nreturn total + tax;", null)).?;
    try testing.expect(try small(al, d, p) == null);
}

test "CRLF translation preserves a predicted cursor inside an insertion" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const d = try doc.testDoc("foo\r\nbar", "a.zig");
    defer d.destroy();
    d.crlf = true;
    d.select(.at(3));
    var p = (try propose(arena.allocator(), d, "foo\nhello\nbar\n", 7)).?;
    try testing.expect(try p.apply(d, .full));
    try doc.expectText(d, "foo\r\nhello\r\nbar");
    try testing.expectEqual(8, d.main().head);
    try testing.expect(try d.undo());
    try doc.expectText(d, "foo\r\nbar");
    try testing.expectEqual(3, d.main().head);
}
