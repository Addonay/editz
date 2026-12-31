//! Which part of the text each row on screen shows. Folded blocks leave lines
//! out, and long lines can take several rows. A run of rows that starts at one
//! line's beginning and ends at a line's end is called a run here; without
//! folds every line is its own.
const std = @import("std");
const doc_mod = @import("doc.zig");
const term = @import("../screen/term.zig");
const Doc = doc_mod.Doc;

/// Columns of the dots that stand for hidden text.
pub const dots = 2;

/// Text that is hidden, from one end up to the other.
pub const Fold = struct { lo: usize, hi: usize };

/// Rows above a line that are not part of the text: what was there before a
/// change. `hunk` says which one.
pub const Ghost = struct { line: usize, rows: usize, hunk: usize };

/// How many such rows are above a line.
pub fn over(d: *const Doc, line: usize) usize {
    for (d.ghosts.items) |g| if (g.line == line) return g.rows;
    return 0;
}
/// The same for all lines before one, but for those that are folded away.
fn overBefore(d: *const Doc, line: usize) usize {
    var n: usize = 0;
    for (d.ghosts.items) |g| {
        if (g.line >= line) break;
        if (headOf(d, g.line) == g.line) n += g.rows;
    }
    return n;
}

/// A stretch of one line on one row.
pub const Piece = struct {
    line: usize,
    start: usize,
    end: usize,
    from: usize,
    to: usize,
    /// The line that the run starts with.
    head: usize,
    /// Counted from the run that was asked for.
    y: usize,
    /// How many rows above it are not text; see `Ghost`.
    over: usize = 0,
    /// The column of `from` in its line, and what hints before it take.
    col: usize = 0,
    extra: usize = 0,
    /// A column of the line shows this much further left.
    left: isize = 0,
    /// The start and the end of a run.
    first: bool,
    last: bool,
    /// The hidden text after it.
    fold: ?Fold = null,

    pub fn has(p: Piece, pos: usize) bool {
        return pos >= p.from and (pos < p.to or pos == p.to and (p.last or p.fold != null));
    }
    /// The column on its row that `from` has.
    pub fn x(p: Piece) isize {
        return @as(isize, @intCast(p.col + p.extra)) - p.left;
    }
};

/// Goes through the rows of a text from a line on, which has to start a run.
pub const Walk = struct {
    d: *const Doc,
    line: usize,
    pos: usize = 0,
    head: usize,
    y: usize = 0,
    x: usize = 0,
    col: usize = 0,
    extra: usize = 0,
    /// Where the rows after the first begin.
    indent: usize = 0,
    fresh: bool = true,
    count: usize,

    pub fn init(d: *const Doc, head: usize) Walk {
        return .{ .d = d, .line = head, .head = head, .count = d.buf.lineCount() };
    }

    pub fn next(w: *Walk) ?Piece {
        const d = w.d;
        if (w.line >= w.count) return null;
        const start = d.buf.lineStart(w.line);
        const end = d.lineEnd(w.line);
        const first = w.fresh;
        const above = if (first) over(d, w.line) else 0;
        if (first) {
            w.y += above;
            w.pos = start;
            w.head = w.line;
            w.x = 0;
            w.col = 0;
            w.extra = 0;
            w.fresh = false;
            if (d.wrap > 0) w.indent = @min(indentOf(d, w.line) orelse 0, d.wrap / 2);
        }
        const fold = foldFrom(d, w.pos, end);
        var p: Piece = .{ .line = w.line, .start = start, .end = end, .from = w.pos, .to = if (fold) |f| f.lo else end, .head = w.head, .y = w.y, .over = above, .col = w.col, .extra = w.extra, .first = first, .last = false };
        if (d.wrap > 0 and end - start <= doc_mod.huge_line) if (w.cut(&p)) return p;
        p.left = @as(isize, @intCast(w.col + w.extra)) - @as(isize, @intCast(w.x));
        if (fold) |f| {
            p.fold = f;
            const width = d.colOf(p.to) + d.hintsBefore(p.to) - w.col - w.extra;
            w.x += width + dots;
            w.pos = f.hi;
            w.line = d.buf.lineOf(f.hi);
            w.col = d.colOf(f.hi);
            w.extra = d.hintsBefore(f.hi);
        } else {
            p.last = true;
            w.line += 1;
            w.y += 1;
            w.fresh = true;
        }
        return p;
    }

    /// End the row where the width does. False when the rest fits.
    fn cut(w: *Walk, p: *Piece) bool {
        const d = w.d;
        var tmp: [8192]u8 = undefined;
        const s = d.buf.read(p.from, tmp[0..@min(tmp.len, p.to - p.from)]);
        const Spot = struct { i: usize, col: usize, extra: usize };
        const hints = d.hintsFrom(p.from);
        var h: usize = 0;
        while (true) {
            const base = @as(isize, @intCast(w.col + w.extra)) - @as(isize, @intCast(w.x));
            const edge = base + @as(isize, @intCast(d.wrap));
            var now: Spot = .{ .i = 0, .col = w.col, .extra = w.extra };
            var gap: ?Spot = null;
            h = 0;
            while (now.i < s.len) {
                while (h < hints.len and hints[h].pos <= p.from + now.i) : (h += 1) now.extra += hints[h].width;
                const c = term.decodeChar(s[now.i..]);
                const adv = d.advanceOf(c, now.col);
                const blank = c.cp == ' ' or c.cp == '\t';
                if (!blank and @as(isize, @intCast(now.col + now.extra + adv)) > edge) break;
                now.i += c.len;
                now.col += adv;
                if (blank or c.cp == '-' or c.cp == '/') gap = now;
            } else if (p.from + s.len >= p.to) return false;
            // Break after a blank, if there is one on this row.
            const at = gap orelse now;
            if (at.i == 0) {
                if (w.x <= w.indent) {
                    // Not even one character fits: show it all the same.
                    const c = term.decodeChar(s);
                    now = .{ .i = c.len, .col = w.col + d.advanceOf(c, w.col), .extra = now.extra };
                    if (p.from + now.i >= p.to) return false;
                    return w.brk(p, base, now.i, now.col, now.extra);
                }
                // Nothing fits after a fold.
                w.y += 1;
                w.x = w.indent;
                p.y = w.y;
                continue;
            }
            if (p.from + at.i >= p.to) return false;
            return w.brk(p, base, at.i, at.col, at.extra);
        }
    }
    fn brk(w: *Walk, p: *Piece, base: isize, n: usize, col: usize, extra: usize) bool {
        p.left = base;
        p.to = p.from + n;
        w.pos = p.to;
        w.col = col;
        w.extra = extra;
        w.x = w.indent;
        w.y += 1;
        return true;
    }
};

/// Nothing is hidden and every line is one row.
pub fn plain(d: *const Doc) bool {
    return d.folds.items.len == 0 and d.wrap == 0 and d.ghosts.items.len == 0;
}

// ---- folds -----------------------------------------------------------------

/// The next hidden text on a line, from `pos` up to its end.
fn foldFrom(d: *const Doc, pos: usize, end: usize) ?Fold {
    const f = d.folds.items;
    if (f.len == 0) return null;
    const i = std.sort.lowerBound(Fold, f, pos, struct {
        fn cmp(p: usize, x: Fold) std.math.Order {
            return std.math.order(p, x.lo);
        }
    }.cmp);
    return if (i < f.len and f[i].lo <= end) f[i] else null;
}

/// The line that starts the run this one is in.
pub fn headOf(d: *const Doc, line: usize) usize {
    var l = line;
    var i = d.folds.items.len;
    while (i > 0) {
        i -= 1;
        const f = d.folds.items[i];
        const s = d.buf.lineStart(l);
        if (f.lo < s and f.hi >= s) l = d.buf.lineOf(f.lo);
    }
    return l;
}

/// Folds that are not inside another one, in order.
const Outer = struct {
    d: *const Doc,
    i: usize = 0,
    past: usize = 0,
    fn next(o: *Outer) ?struct { line: usize, lines: usize } {
        while (o.i < o.d.folds.items.len) {
            const f = o.d.folds.items[o.i];
            o.i += 1;
            if (f.lo < o.past) continue;
            o.past = f.hi;
            const l = o.d.buf.lineOf(f.lo);
            return .{ .line = l, .lines = o.d.buf.lineOf(f.hi) - l };
        }
        return null;
    }
};
/// How many runs there are.
pub fn count(d: *const Doc) usize {
    var n = d.buf.lineCount();
    var it: Outer = .{ .d = d };
    while (it.next()) |f| n -= f.lines;
    return n;
}
/// How many runs come before this line's.
pub fn before(d: *const Doc, line: usize) usize {
    var n: usize = 0;
    var it: Outer = .{ .d = d };
    while (it.next()) |f| {
        if (f.line >= line) break;
        if (line <= f.line + f.lines) return f.line - n;
        n += f.lines;
    }
    return line - n;
}
/// The line that starts run `n`.
pub fn lineAt(d: *const Doc, n: usize) usize {
    var line = n;
    var it: Outer = .{ .d = d };
    while (it.next()) |f| {
        if (line <= f.line) break;
        line += f.lines;
    }
    return @min(line, d.buf.lineCount() - 1);
}

/// Columns before the text of a line; null when it is blank.
fn indentOf(d: *const Doc, line: usize) ?usize {
    var tmp: [512]u8 = undefined;
    var col: usize = 0;
    for (d.lineHead(line, &tmp)) |c| switch (c) {
        ' ', '\t' => col += d.advance(c, col),
        '\r', '\n' => return null,
        else => return col,
    };
    return null;
}

/// The next line has something further in than this one.
pub fn foldable(d: *const Doc, line: usize) bool {
    if (d.binary) return false;
    const own = indentOf(d, line) orelse return false;
    const last = @min(d.buf.lineCount(), line + 200);
    var l = line + 1;
    while (l < last) : (l += 1) if (indentOf(d, l)) |n| return n > own;
    return false;
}

/// Where the text of a line starts, if that is a closing bracket.
fn closing(d: *const Doc, line: usize) ?usize {
    if (d.lang.bare()) return null;
    var tmp: [512]u8 = undefined;
    for (d.lineHead(line, &tmp), 0..) |c, i| switch (c) {
        ' ', '\t' => {},
        '}', ')', ']' => return d.buf.lineStart(line) + i,
        else => return null,
    };
    return null;
}

const reach = 200_000;

/// What folding at a line would hide.
pub fn block(d: *const Doc, line: usize) ?Fold {
    if (!foldable(d, line)) return null;
    const own = indentOf(d, line) orelse return null;
    const n = d.buf.lineCount();
    var last = line;
    var l = line + 1;
    while (l < n and l < line + reach) : (l += 1) {
        const in = indentOf(d, l) orelse continue;
        if (in <= own) return .{ .lo = d.lineEnd(line), .hi = closing(d, l) orelse d.lineEnd(last) };
        last = l;
    }
    return .{ .lo = d.lineEnd(line), .hi = d.lineEnd(last) };
}

pub fn folded(d: *const Doc, line: usize) bool {
    const end = d.lineEnd(line);
    return foldFrom(d, d.buf.lineStart(line), end) != null;
}

fn less(_: void, x: Fold, y: Fold) bool {
    return x.lo < y.lo or x.lo == y.lo and x.hi > y.hi;
}
pub fn hide(d: *Doc, f: Fold) !void {
    for (d.folds.items) |x| if (std.meta.eql(x, f)) return;
    const at = std.sort.lowerBound(Fold, d.folds.items, f, struct {
        fn cmp(p: Fold, x: Fold) std.math.Order {
            return if (less({}, x, p)) .gt else .lt;
        }
    }.cmp);
    try d.folds.insert(d.gpa, at, f);
    settle(d);
}
/// Cursors cannot be in hidden text.
fn settle(d: *Doc) void {
    for (d.sels.items) |*s| {
        const x: doc_mod.Sel = .{ .anchor = outside(d, s.anchor), .head = outside(d, s.head) };
        if (x.anchor != s.anchor or x.head != s.head) s.* = x;
    }
    d.normalize();
}
fn outside(d: *const Doc, pos: usize) usize {
    for (d.folds.items) |f| if (pos > f.lo and pos < f.hi) return f.lo;
    return pos;
}
/// A cursor that moved into hidden text goes on to its other end.
pub fn skip(d: *const Doc, pos: usize, forward: bool) usize {
    for (d.folds.items) |f| if (pos > f.lo and pos < f.hi) return if (forward) f.hi else f.lo;
    return pos;
}

/// Show what is hidden between two places again. True if anything was.
pub fn unhide(d: *Doc, lo: usize, hi: usize) bool {
    var n: usize = 0;
    for (d.folds.items) |f| if (f.hi < lo or f.lo > hi) {
        d.folds.items[n] = f;
        n += 1;
    };
    defer d.folds.items.len = n;
    return n < d.folds.items.len;
}
/// Show everything around a place.
pub fn uncover(d: *Doc, pos: usize) void {
    var n: usize = 0;
    for (d.folds.items) |f| if (pos <= f.lo or pos >= f.hi) {
        d.folds.items[n] = f;
        n += 1;
    };
    d.folds.items.len = n;
}

/// Fold the block that starts at a line, or show it again.
pub fn toggle(d: *Doc, line: usize) !void {
    const end = d.lineEnd(line);
    if (foldFrom(d, d.buf.lineStart(line), end)) |f| {
        var i: usize = 0;
        while (i < d.folds.items.len) if (d.folds.items[i].lo == f.lo) {
            _ = d.folds.orderedRemove(i);
        } else {
            i += 1;
        };
    } else if (block(d, line)) |f| try hide(d, f);
}

/// Fold the smallest open block around each cursor.
pub fn close(d: *Doc) !void {
    const sels = try d.gpa.dupe(doc_mod.Sel, d.sels.items);
    defer d.gpa.free(sels);
    for (sels) |s| {
        const at = headOf(d, d.buf.lineOf(s.lo()));
        const end = d.buf.lineStart(at);
        var line = at;
        var in: usize = std.math.maxInt(usize);
        while (true) {
            // Only lines further out can hold this one.
            if (indentOf(d, line)) |n| if (n < in) {
                if (!folded(d, line)) if (block(d, line)) |f| if (line == at or f.hi >= end) {
                    try hide(d, f);
                    break;
                };
                if (line != at or n == 0) in = n;
            };
            if (line == 0 or at - line > reach or in == 0) break;
            line -= 1;
        }
    }
    d.reveal = .yes;
}
/// The whole runs that the selections touch.
fn around(d: *const Doc, s: doc_mod.Sel) [2]usize {
    const lo = d.buf.lineStart(headOf(d, d.buf.lineOf(s.lo())));
    var w: Walk = .init(d, headOf(d, d.buf.lineOf(s.hi())));
    while (w.next()) |p| if (p.last) return .{ lo, p.to };
    return .{ lo, d.buf.len() };
}
pub fn open(d: *Doc) bool {
    var any = false;
    for (d.sels.items) |s| {
        const r = around(d, s);
        // One level at a time: what is inside stays folded.
        var i: usize = 0;
        var past: usize = 0;
        while (i < d.folds.items.len) {
            const f = d.folds.items[i];
            if (f.lo >= past and f.lo >= r[0] and f.lo <= r[1]) {
                past = f.hi;
                any = true;
                _ = d.folds.orderedRemove(i);
            } else i += 1;
        }
    }
    d.reveal = .yes;
    return any;
}
/// Fold every block, or those at one depth, inside `span` if that is given.
pub fn closeAll(d: *Doc, depth: ?usize, span: ?[2]usize) !void {
    const Open = struct { line: usize, in: usize };
    var stack: std.ArrayList(Open) = .empty;
    defer stack.deinit(d.gpa);
    const n = @min(d.buf.lineCount(), reach);
    if (depth == null and span == null) d.folds.clearRetainingCapacity();
    var last: usize = 0;
    for (0..n + 1) |l| {
        const in = if (l == n) 0 else indentOf(d, l) orelse continue;
        while (stack.items.len > 0 and stack.items[stack.items.len - 1].in >= in) {
            const o = stack.pop().?;
            if (last == o.line or depth != null and depth.? != stack.items.len + 1) continue;
            const f: Fold = .{ .lo = d.lineEnd(o.line), .hi = (if (l < n) closing(d, l) else null) orelse d.lineEnd(last) };
            if (span) |s| if (f.lo < s[0] or f.lo > s[1]) continue;
            try d.folds.append(d.gpa, f);
        }
        if (l == n) break;
        try stack.append(d.gpa, .{ .line = l, .in = in });
        last = l;
    }
    std.mem.sort(Fold, d.folds.items, {}, less);
    var k: usize = 0;
    for (d.folds.items) |f| if (k == 0 or !std.meta.eql(d.folds.items[k - 1], f)) {
        d.folds.items[k] = f;
        k += 1;
    };
    d.folds.items.len = k;
    settle(d);
    d.reveal = .yes;
}
/// Fold the block around the cursor and all blocks in it, or show them.
pub fn deep(d: *Doc, shut: bool) !void {
    if (!shut) {
        for (d.sels.items) |s| {
            const r = around(d, s);
            _ = unhide(d, r[0], r[1]);
        }
        d.reveal = .yes;
        return;
    }
    const line = headOf(d, d.buf.lineOf(d.main().head));
    const f = block(d, line) orelse return close(d);
    try closeAll(d, null, .{ f.lo, f.hi });
}

/// Folds stay with their text while it changes.
pub fn follow(folds: *std.ArrayList(Fold), edits: []const doc_mod.Edit) void {
    var n: usize = 0;
    next: for (folds.items) |f| {
        var lo: isize = @intCast(f.lo);
        var hi: isize = @intCast(f.hi);
        for (edits) |e| {
            if (e.lo >= f.hi) break;
            const by = @as(isize, @intCast(e.text.len)) - @as(isize, @intCast(e.hi - e.lo));
            if (e.hi <= f.lo) {
                lo += by;
                hi += by;
            } else if (e.lo >= f.lo and e.hi <= f.hi) hi += by else continue :next;
        }
        if (hi <= lo) continue;
        folds.items[n] = .{ .lo = @intCast(lo), .hi = @intCast(hi) };
        n += 1;
    }
    folds.items.len = n;
}

// ---- places ----------------------------------------------------------------

/// A row: `y` rows below the start of the run at line `head`.
pub const Row = struct {
    head: usize,
    y: usize,
    fn after(r: Row, o: Row) bool {
        return r.head > o.head or r.head == o.head and r.y > o.y;
    }
};

/// The piece that shows a position, from the start of its run.
pub fn find(d: *const Doc, pos: usize) Piece {
    var w: Walk = .init(d, headOf(d, d.buf.lineOf(@min(pos, d.buf.len()))));
    while (w.next()) |p| if (p.has(pos) or p.last or pos < p.from or p.fold != null and pos < p.fold.?.hi) return p;
    unreachable;
}
pub fn rowOf(d: *const Doc, pos: usize) Row {
    const p = find(d, pos);
    return .{ .head = p.head, .y = p.y };
}
pub fn height(d: *const Doc, head: usize) usize {
    var w: Walk = .init(d, head);
    while (w.next()) |p| if (p.last) return p.y + 1;
    return 1;
}
/// `n` rows up or down, as far as there are any.
pub fn step(d: *const Doc, r: Row, n: usize, up: bool) Row {
    if (!up) {
        var w: Walk = .init(d, r.head);
        var at: Row = r;
        var base: usize = 0;
        while (w.next()) |p| {
            if (p.first) base = p.y - p.over;
            if (p.y > r.y + n) {
                if (p.over > 0 and base <= r.y + n) at = .{ .head = p.head, .y = r.y + n - base };
                break;
            }
            if (p.y >= r.y) at = .{ .head = p.head, .y = p.y - base };
        }
        return at;
    }
    var left = n;
    var at = r;
    while (left > at.y) {
        if (at.head == 0) return .{ .head = 0, .y = 0 };
        left -= at.y + 1;
        at.head = headOf(d, at.head - 1);
        at.y = height(d, at.head) - 1;
    }
    at.y -= left;
    return at;
}

/// The first row of every line while lines are wrapped, and the number of rows
/// at the end. After an edit only the lines it touched are looked at again.
pub const Starts = struct {
    list: std.ArrayList(u32) = .empty,
    /// The width and all else that they depend on, besides the text.
    key: u64 = 0,
    /// The version of the text that `head` and `tail` lead up to.
    version: u64 = 0,
    /// Lines at both ends that are the same since they were worked out.
    head: usize = 0,
    tail: usize = 0,

    pub fn touch(s: *Starts, version: u64, head: usize, tail: usize) void {
        if (s.version != version) return;
        s.version = version + 1;
        s.head = @min(s.head, head);
        s.tail = @min(s.tail, tail);
    }

    /// False when it has to be done from scratch.
    fn mend(s: *Starts, d: *const Doc, n: usize) bool {
        const m = s.list.items.len;
        const tail = s.tail;
        const head = s.head;
        if (d.folds.items.len > 0 or d.ghosts.items.len > 0 or m == 0 or head + tail + 1 >= @min(m, n)) return false;
        const old = m - 1 - tail; // where the rest begins
        const new = n - 1 - tail;
        const was = s.list.items[old];
        const y = s.list.items[head];
        if (n > m) {
            s.list.resize(d.gpa, n) catch return false;
            std.mem.copyBackwards(u32, s.list.items[new..n], s.list.items[old..m]);
        } else {
            std.mem.copyForwards(u32, s.list.items[new..n], s.list.items[old..m]);
            s.list.items.len = n;
        }
        var w: Walk = .init(d, head);
        var last: usize = 0;
        while (w.next()) |p| {
            if (p.line >= new) break;
            if (p.first) s.list.items[p.line] = @intCast(y + p.y);
            last = p.y;
        }
        const now: u32 = @intCast(y + last + 1);
        if (now != was) for (s.list.items[new..]) |*x| {
            x.* = x.* - was + now;
        };
        return true;
    }
};

/// Null when it is not worth knowing: long lines are not wrapped, or the text
/// is too big to go through.
fn starts(d: *Doc) ?[]const u32 {
    if (d.wrap == 0 or d.buf.len() > 1 << 20) return null;
    var h: std.hash.Wyhash = .init(d.wrap);
    h.update(std.mem.asBytes(&d.hints_version));
    h.update(std.mem.asBytes(&d.indent));
    h.update(std.mem.sliceAsBytes(d.folds.items));
    h.update(std.mem.sliceAsBytes(d.ghosts.items));
    const key = h.final();
    const s = &d.starts;
    const n = d.buf.lineCount() + 1;
    if (s.key == key and s.version == d.version and s.list.items.len > 0) {
        if (s.head == std.math.maxInt(usize) and s.list.items.len == n) return s.list.items;
        if (s.head != std.math.maxInt(usize) and s.mend(d, n)) {
            s.head = std.math.maxInt(usize);
            s.tail = s.head;
            return s.list.items;
        }
    }
    s.key = 0;
    s.list.resize(d.gpa, n) catch return null;
    var w: Walk = .init(d, 0);
    var filled: usize = 0;
    var y: usize = 0;
    while (w.next()) |p| {
        if (p.first) {
            @memset(s.list.items[filled .. p.line + 1], @intCast(y));
            filled = p.line + 1;
            s.list.items[p.line] = @intCast(p.y - p.over);
        }
        y = p.y;
    }
    @memset(s.list.items[filled..], @intCast(y + 1));
    s.key = key;
    s.version = d.version;
    s.head = std.math.maxInt(usize);
    s.tail = s.head;
    return s.list.items;
}
/// Where the view is for a scrollbar: rows above it, and rows in all.
pub fn progress(d: *Doc) [2]usize {
    if (starts(d)) |s| return .{ s[d.top] + d.skip, s[s.len - 1] };
    return .{ before(d, d.top) + overBefore(d, d.top) + d.skip, count(d) + overBefore(d, d.buf.lineCount()) };
}
/// How many rows come before a line, wrapped ones counted each.
pub fn rowsBefore(d: *Doc, line: usize) usize {
    if (starts(d)) |s| return s[@min(line, s.len - 1)];
    return before(d, line) + overBefore(d, line);
}
pub fn rowAt(d: *Doc, n: usize) Row {
    const s = starts(d) orelse {
        var gone: usize = 0;
        for (d.ghosts.items) |g| {
            if (headOf(d, g.line) != g.line) continue;
            const at = before(d, g.line) + gone;
            if (n < at) break;
            if (n < at + g.rows) return .{ .head = g.line, .y = n - at };
            gone += g.rows;
        }
        const head = lineAt(d, n - gone);
        return .{ .head = head, .y = over(d, head) };
    };
    const at = std.sort.upperBound(u32, s[0 .. s.len - 1], n, struct {
        fn cmp(p: usize, x: u32) std.math.Order {
            return std.math.order(p, x);
        }
    }.cmp);
    const head = headOf(d, at -| 1);
    return .{ .head = head, .y = n -| s[head] };
}

/// The column of a position on its own row, hints included.
pub fn colOn(d: *const Doc, p: Piece, pos: usize) usize {
    const c = @as(isize, @intCast(d.colOf(pos) + d.hintsBefore(pos))) - p.left;
    return @intCast(@max(c, 0));
}
/// The position at a column of a piece, or the closest it has.
pub fn posIn(d: *const Doc, p: Piece, x: isize) usize {
    var want: usize = @intCast(@max(x + p.left, 0));
    if (d.hints.items.len > 0) {
        // Take out the hints in front of it.
        var gone: usize = 0;
        for (d.hintsFrom(p.start)) |h| {
            if (h.pos > p.end) break;
            const col = d.colOf(h.pos) + gone;
            if (want <= col) break;
            if (want < col + h.width) return std.math.clamp(h.pos, p.from, p.to);
            gone += h.width;
        }
        want -= gone;
    }
    const at = std.math.clamp(d.posAt(p.line, want), p.from, p.to);
    // The end of a row that goes on belongs to the next one.
    return if (at == p.to and !p.last and p.fold == null and at > p.from) @max(d.prev(at), p.from) else at;
}
/// The position at a column of a row.
pub fn posOn(d: *const Doc, r: Row, x: isize) usize {
    var w: Walk = .init(d, r.head);
    var best: ?Piece = null;
    while (w.next()) |p| {
        if (p.y > r.y or best != null and best.?.last) break;
        // Beside the mark for hidden text it is the text after that.
        if (p.y == r.y and (best == null or p.x() <= x)) best = p;
        if (p.last) break;
    }
    return posIn(d, best orelse find(d, d.buf.lineStart(r.head)), x);
}

/// Put `top` on a row that can be the first one.
pub fn fixTop(d: *Doc) void {
    d.top = @min(d.top, d.buf.lineCount() - 1);
    if (plain(d)) {
        d.skip = 0;
        return;
    }
    const h = headOf(d, d.top);
    if (h != d.top) d.skip = 0;
    d.top = h;
    if (d.skip > 0) d.skip = @min(d.skip, height(d, h) - 1);
}

/// Bring a position into view, with some rows around it.
pub fn reveal(d: *Doc, pos: usize, rows: usize, margin: usize, center: bool) void {
    fixTop(d);
    const r = rowOf(d, pos);
    var w: Walk = .init(d, d.top);
    var y: ?usize = null;
    while (w.next()) |p| {
        if (p.y >= d.skip + rows) break;
        if (p.y >= d.skip and p.has(pos)) y = p.y - d.skip;
    }
    const top: Row = .{ .head = d.top, .y = d.skip };
    const above = if (y) |v| v < margin else top.after(r);
    // How many rows should be above it.
    const want = if (y != null and y.? >= margin and y.? + margin < rows) return else if (y == null and center) rows / 2 else if (above) margin else rows - 1 - margin;
    var to = step(d, r, want, true);
    if (y == null and !center) {
        // Far away: in the middle.
        const far = step(d, top, 2 * rows, above);
        if (if (above) far.after(r) else r.after(far)) to = step(d, r, rows / 2, true);
    }
    d.top = to.head;
    d.skip = to.y;
}

/// Move the view by rows; `keep` of them always show text.
pub fn scroll(d: *Doc, n: usize, up: bool, keep: usize) void {
    if (plain(d)) {
        d.skip = 0;
        const most = d.buf.lineCount() -| keep;
        if (up) d.top -|= n else d.top = @max(@min(d.top + n, most), @min(d.top, d.buf.lineCount() - 1));
        return;
    }
    fixTop(d);
    const now: Row = .{ .head = d.top, .y = d.skip };
    var to = step(d, now, n, up);
    if (!up) {
        const last = rowOf(d, d.buf.len());
        const most = step(d, last, keep -| 1, true);
        if (to.after(most)) to = if (now.after(most)) now else most;
    }
    d.top = to.head;
    d.skip = to.y;
}

const testing = std.testing;

fn expectRows(d: *const Doc, want: []const u8) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var w: Walk = .init(d, 0);
    var y: usize = 0;
    while (w.next()) |p| {
        if (p.y > y) try out.append(testing.allocator, '\n');
        y = p.y;
        if (p.x() > 0 and !p.first) if (out.items.len == 0 or out.items[out.items.len - 1] == '\n') try out.appendNTimes(testing.allocator, ' ', @intCast(p.x()));
        var tmp: [256]u8 = undefined;
        try out.appendSlice(testing.allocator, d.buf.read(p.from, tmp[0 .. p.to - p.from]));
        if (p.fold != null) try out.appendSlice(testing.allocator, "~");
    }
    try testing.expectEqualStrings(want, out.items);
}

test "folding hides a block and keeps its closing bracket" {
    const d = try doc_mod.testDoc("fn a() {\n    if (x) {\n        y;\n    }\n}\n\nfn b() {\n    z;\n}\n", "a.zig");
    defer d.destroy();
    try testing.expect(foldable(d, 0) and !foldable(d, 2) and !foldable(d, 4) and !foldable(d, 5));
    try toggle(d, 1);
    try expectRows(d, "fn a() {\n    if (x) {~}\n}\n\nfn b() {\n    z;\n}\n");
    try toggle(d, 0);
    try expectRows(d, "fn a() {~}\n\nfn b() {\n    z;\n}\n");
    try testing.expectEqual(6, count(d));
    try testing.expectEqual(2, before(d, 6));
    try testing.expectEqual(0, before(d, 3));
    try testing.expectEqual(6, lineAt(d, 2));
    try testing.expectEqual(5, lineAt(d, 1));
    try testing.expectEqual(0, headOf(d, 3));
    // The inner one stays folded.
    try toggle(d, 0);
    try expectRows(d, "fn a() {\n    if (x) {~}\n}\n\nfn b() {\n    z;\n}\n");
    d.folds.clearRetainingCapacity();
    try closeAll(d, null, null);
    try testing.expectEqual(3, d.folds.items.len);
    try expectRows(d, "fn a() {~}\n\nfn b() {~}\n");
    // Down goes over what is hidden, and so do left and right.
    d.select(.at(3));
    d.move(.down, false, 1);
    try testing.expectEqual(5, d.buf.lineOf(d.main().head));
    d.select(.at(8));
    d.move(.right, false, 1);
    try testing.expectEqual('}', d.buf.byte(d.main().head).?);
    d.move(.left, false, 1);
    try testing.expectEqual(8, d.main().head);
    // Typing in front of it leaves it closed.
    try d.typed(" //");
    try expectRows(d, "fn a() { //~}\n\nfn b() {~}\n");
    _ = try d.undo();
    try expectRows(d, "fn a() {~}\n\nfn b() {~}\n");
}

test "folding without brackets ends at the last line with text" {
    const d = try doc_mod.testDoc("def a():\n    x\n    y\n\n\ndef b():\n    z\n", "a.py");
    defer d.destroy();
    d.select(.at(16));
    try close(d);
    try expectRows(d, "def a():~\n\n\ndef b():\n    z\n");
    try testing.expectEqual(8, d.main().head);
    try testing.expect(open(d));
    try testing.expectEqual(0, d.folds.items.len);
}

test "rows that are not text are passed over" {
    const d = try doc_mod.testDoc("a\nbb\ncc\ndd\nee", "a.txt");
    defer d.destroy();
    try d.ghosts.append(d.gpa, .{ .line = 0, .rows = 1, .hunk = 0 });
    try d.ghosts.append(d.gpa, .{ .line = 2, .rows = 3, .hunk = 1 });
    for ([_]usize{ 0, 40 }) |wrap| {
        d.wrap = wrap;
        // 0 is not text, 1 a, 2 bb, 3 to 5 are not, 6 cc, 7 dd, 8 ee
        try testing.expectEqual(9, progress(d)[1]);
        const want = [_]Row{ .{ .head = 0, .y = 0 }, .{ .head = 0, .y = 1 }, .{ .head = 1, .y = 0 }, .{ .head = 2, .y = 0 }, .{ .head = 2, .y = 1 }, .{ .head = 2, .y = 2 }, .{ .head = 2, .y = 3 }, .{ .head = 3, .y = 0 }, .{ .head = 4, .y = 0 } };
        for (want, 0..) |r, n| {
            try testing.expectEqual(r, rowAt(d, n));
            try testing.expectEqual(r, step(d, want[0], n, false));
            try testing.expectEqual(want[0], step(d, r, n, true));
            try testing.expectEqual(want[8], step(d, r, 8 - n, false));
            d.top = r.head;
            d.skip = r.y;
            try testing.expectEqual(n, progress(d)[0]);
        }
        try testing.expectEqual(6, find(d, 6).y + rowsBefore(d, 2) - 0);
        // The cursor only stops at text, both ways.
        d.select(.at(0));
        for ([_]usize{ 2, 5, 8, 11 }) |at| {
            d.move(.down, false, 1);
            try testing.expectEqual(at, d.main().head);
        }
        for ([_]usize{ 8, 5, 2, 0, 0 }) |at| {
            d.move(.up, false, 1);
            try testing.expectEqual(at, d.main().head);
        }
    }
}

test "long lines go on below, at their own indentation" {
    const d = try doc_mod.testDoc("  one two three four\nabcdefghijklmnop\nx", "a.md");
    defer d.destroy();
    d.wrap = 10;
    try expectRows(d, "  one two \n  three \n  four\nabcdefghij\nklmnop\nx");
    // Up and down go by rows and remember the column.
    d.select(.at(6));
    d.move(.down, false, 1);
    try testing.expectEqual(14, d.main().head);
    d.move(.down, false, 1);
    try testing.expectEqual(20, d.main().head);
    d.move(.down, false, 1);
    try testing.expectEqual(21 + 6, d.main().head);
    d.move(.up, false, 1);
    d.move(.up, false, 1);
    try testing.expectEqual(14, d.main().head);
    scroll(d, 4, false, 2);
    try testing.expectEqual(1, d.top);
    try testing.expectEqual(1, d.skip);
    scroll(d, 3, true, 2);
    try testing.expectEqual(0, d.top);
    try testing.expectEqual(1, d.skip);
}

test "rows are kept up to date by edits" {
    const d = try doc_mod.testDoc("one two three four five\nsix\n\nseven eight nine ten eleven twelve\nx\n  and some more of it\n", "a.md");
    defer d.destroy();
    d.wrap = 10;
    var rng: std.Random.DefaultPrng = .init(7);
    const r = rng.random();
    for (0..600) |i| {
        const len = d.buf.len();
        for (0..r.uintLessThan(usize, 3)) |_| {
            const lo = r.uintAtMost(usize, d.buf.len());
            const hi = @min(lo + if (r.boolean()) 0 else r.uintLessThan(usize, 40), d.buf.len());
            try d.change(&.{.{ .lo = lo, .hi = hi, .text = ([_][]const u8{ "", "x", "\n", "a long bit of text\nand more\n\n", "\n\nzz" })[r.uintLessThan(usize, if (len > 900) 3 else 5)] }});
        }
        if (i % 9 == 0) _ = try d.undo();
        if (i % 50 == 49) d.wrap = 6 + r.uintLessThan(usize, 20);
        const got = try testing.allocator.dupe(u32, starts(d).?);
        defer testing.allocator.free(got);
        d.starts.key = 0;
        try testing.expectEqualSlices(u32, starts(d).?, got);
    }
}

test "every position is on exactly one row" {
    const d = try doc_mod.testDoc("fn a() {\n\tlong words that wrap \xe4\xbd\xa0\xe5\xa5\xbd here and there\n\n    if (x) {\n        y;\n    }\n}\nlast", "a.zig");
    defer d.destroy();
    for ([_]usize{ 0, 1, 3, 7, 12, 40 }) |wrap| for (0..3) |k| {
        d.wrap = wrap;
        d.folds.clearRetainingCapacity();
        if (k == 1) try toggle(d, 3);
        if (k == 2) try closeAll(d, null, null);
        var at: usize = 0;
        while (true) {
            if (outside(d, at) == at) {
                const p = find(d, at);
                try testing.expect(p.has(at));
                try testing.expectEqual(at, posIn(d, p, @intCast(colOn(d, p, at))));
            }
            const n = d.next(at);
            if (n == at) break;
            at = n;
        }
        // Down from the top and up from the end pass every row once.
        const last = rowOf(d, d.buf.len());
        var r: Row = .{ .head = 0, .y = 0 };
        var n: usize = 0;
        while (last.after(r)) : (n += 1) {
            const q = step(d, r, 1, false);
            try testing.expect(q.after(r));
            try testing.expectEqual(r, step(d, q, 1, true));
            r = q;
        }
        try testing.expectEqual(last, step(d, .{ .head = 0, .y = 0 }, n, false));
        try testing.expectEqual(@as(Row, .{ .head = 0, .y = 0 }), step(d, last, n, true));
    };
}
