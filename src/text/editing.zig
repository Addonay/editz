//! Changing the text: typing, erasing, and commands on whole lines.
const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("../syntax/syntax.zig");
const rows = @import("rows.zig");
const doc_mod = @import("doc.zig");
const tags = @import("tags.zig");

const Doc = @import("doc.zig").Doc;
const Edit = @import("doc.zig").Edit;
const Group = @import("doc.zig").Group;
const Motion = @import("doc.zig").Motion;
const Sel = @import("doc.zig").Sel;
const expectText = @import("doc.zig").expectText;
const line_limit = @import("doc.zig").line_limit;
const testDoc = @import("doc.zig").testDoc;
const testing = @import("doc.zig").testing;

/// Apply sorted, separate edits as one undo step. With `carets`, edit `i`
/// belongs to selection `i` and leaves its cursor behind; otherwise the
/// selections move along with the text around them.
pub fn apply(d: *Doc, group: Group, edits: []const Edit, carets: bool) !void {
    if (edits.len == 0) return;
    try d.begin(group, edits[0].lo);
    var i = edits.len;
    while (i > 0) {
        i -= 1;
        d.buf.delete(edits[i].lo, edits[i].hi);
        d.buf.insert(edits[i].lo, edits[i].text);
    }
    if (carets) {
        var shift: isize = 0;
        for (edits, d.sels.items) |e, *s| {
            s.* = .at(moved(e.lo, shift) + (e.caret orelse e.text.len));
            shift += diff(e);
        }
    } else for (d.sels.items) |*s| {
        s.* = .{ .anchor = follow(edits, s.anchor), .head = follow(edits, s.head) };
    }
    for (d.stops.items, 0..) |*s, at| {
        // Typing at the current place makes it longer.
        const lo = if (at == d.stop and edits[0].lo >= s.lo()) s.lo() else follow(edits, s.lo());
        // Worked out first: writing one end would change what the other reads.
        const hi = @max(follow(edits, s.hi()), lo);
        s.* = .{ .anchor = lo, .head = hi };
    }
    // What the server said stays with its text until it says more.
    for (d.hints.items) |*h| h.pos = follow(edits, h.pos);
    rows.follow(&d.folds, edits);
    d.followSeats(edits);
    for (d.diags.items) |*x| {
        x.lo = follow(edits, x.lo);
        x.hi = @max(follow(edits, x.hi), x.lo);
    }
    d.changedIn(edits[0].lo, follow(edits, edits[edits.len - 1].hi));
    d.normalize();
    d.reveal = .yes;
}

/// Apply sorted, separate edits as one undo step; the cursor stays with
/// its text.
pub fn change(d: *Doc, edits: []const Edit) !void {
    const reveal = d.reveal;
    try d.apply(.none, edits, false);
    d.reveal = reveal;
}
/// Put the only cursor's new text in place of `e`.
/// `extra` edits elsewhere, such as an import, belong to the same step.
pub fn complete(d: *Doc, e: Edit, extra: []const Edit) !void {
    const all = try d.gpa.alloc(Edit, extra.len + 1);
    defer d.gpa.free(all);
    var n: usize = 0;
    for (extra) |x| if (x.hi <= e.lo and (n == 0 or x.lo >= all[n - 1].hi)) {
        all[n] = x;
        n += 1;
    };
    var shift: isize = 0;
    for (all[0..n]) |x| shift += diff(x);
    all[n] = e;
    n += 1;
    for (extra) |x| if (x.hi > e.lo and x.lo >= all[n - 1].hi) {
        all[n] = x;
        n += 1;
    };
    d.select(.at(e.hi));
    try d.apply(.none, all[0..n], false);
    d.select(.at(moved(e.lo, shift) + (e.caret orelse e.text.len)));
}

/// Go to the next place to fill in, or the one before.
pub fn nextStop(d: *Doc, back: bool) bool {
    const n = d.stops.items.len;
    if (n == 0) return false;
    const here = d.stops.items[d.stop];
    const head = d.main().head;
    if (d.sels.items.len != 1 or head < here.lo() or head > here.hi()) {
        d.stops.clearRetainingCapacity();
        return false;
    }
    if (back) d.stop -|= 1 else d.stop += 1;
    if (d.stop >= n) {
        d.stops.clearRetainingCapacity();
        return false;
    }
    d.select(d.stops.items[d.stop]);
    if (d.stop + 1 == n) d.stops.clearRetainingCapacity();
    return true;
}

fn diff(e: Edit) isize {
    return @as(isize, @intCast(e.text.len)) - @as(isize, @intCast(e.hi - e.lo));
}
pub fn moved(p: usize, by: isize) usize {
    return @intCast(@as(isize, @intCast(p)) + by);
}
pub fn follow(edits: []const Edit, p: usize) usize {
    var shift: isize = 0;
    for (edits) |e| {
        if (p < e.lo) break;
        if (p < e.hi) return moved(e.lo, shift) + @min(p - e.lo, e.text.len);
        shift += diff(e);
    }
    return moved(p, shift);
}

/// Sort selections and merge the ones that touch.
pub fn normalize(d: *Doc) void {
    const s = d.sels.items;
    if (s.len < 2) {
        d.primary = 0;
        return;
    }
    const head = s[@min(d.primary, s.len - 1)].head;
    std.mem.sort(Sel, s, {}, struct {
        fn less(_: void, a: Sel, b: Sel) bool {
            return a.lo() < b.lo();
        }
    }.less);
    var n: usize = 0;
    for (s[1..]) |x| {
        const last = &s[n];
        if (x.lo() < last.hi() or (x.lo() == last.hi() and (x.empty() or last.empty()))) {
            const lo = last.lo();
            const hi = @max(last.hi(), x.hi());
            const back = last.head < last.anchor or x.head < x.anchor;
            last.* = if (back) .{ .anchor = hi, .head = lo } else .{ .anchor = lo, .head = hi };
        } else {
            n += 1;
            s[n] = x;
        }
    }
    d.sels.items.len = n + 1;
    d.primary = 0;
    for (d.sels.items, 0..) |x, i| if (x.lo() <= head and head <= x.hi()) {
        d.primary = i;
    };
}

/// Replace every selection; `parts` has one text for all, or one each.
pub fn insert(d: *Doc, group: Group, parts: []const []const u8) !void {
    const edits = try d.gpa.alloc(Edit, d.sels.items.len);
    defer d.gpa.free(edits);
    for (edits, d.sels.items, 0..) |*e, s, i| e.* = .{ .lo = s.lo(), .hi = s.hi(), .text = if (parts.len == edits.len) parts[i] else parts[0] };
    try d.apply(group, edits, true);
}

pub fn closer(d: *const Doc, c: u8) ?u8 {
    if (doc_mod.prefs.close_brackets) switch (c) {
        '(' => return ')',
        '[' => return ']',
        '{' => return '}',
        else => {},
    };
    if (!doc_mod.prefs.close_quotes or (c != '"' and c != '\'' and c != '`')) return null;
    if (c == '\'' and std.mem.eql(u8, d.lang.name, "Rust")) return null; // lifetimes
    const known = std.mem.findScalar(u8, d.lang.quotes, c) != null or for (d.lang.multi) |m| {
        if (m.len == 1 and m[0] == c) break true;
    } else false;
    return if (known) c else null;
}

/// Brackets and quotes in pairs. False when `c` is just a character here.
pub fn paired(d: *Doc, c: u8) !bool {
    const sels = d.sels.items;
    const quote = c == '"' or c == '\'' or c == '`';
    const ends = (doc_mod.prefs.close_brackets and (c == ')' or c == ']' or c == '}')) or (quote and d.closer(c) != null);
    if (ends) {
        // Typing what is already there steps over it.
        const over = for (sels) |s| {
            if (!s.empty() or d.buf.byte(s.head) != c) break false;
        } else true;
        if (over) {
            for (sels) |*s| s.* = .at(s.head + 1);
            d.normalize();
            d.reveal = .yes;
            return true;
        }
    }
    const close = d.closer(c) orelse return false;
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const wrap = for (sels) |s| {
        if (s.empty()) break false;
    } else true;
    if (wrap) {
        const edits = try a.alloc(Edit, sels.len * 2);
        for (sels, 0..) |s, i| {
            edits[2 * i] = .{ .lo = s.lo(), .hi = s.lo(), .text = &.{c} };
            edits[2 * i + 1] = .{ .lo = s.hi(), .hi = s.hi(), .text = &.{close} };
        }
        try d.apply(.none, edits, false);
        // The end moved past the closing one; keep the same text selected.
        for (d.sels.items) |*s| if (s.head > s.anchor) {
            s.head -= 1;
        } else {
            s.anchor -= 1;
        };
        return true;
    }
    for (sels) |s| {
        if (!s.empty()) return false;
        const after = d.buf.byte(s.head) orelse ' ';
        if (std.mem.findScalar(u8, " \t\r\n)]},;:.", after) == null) return false;
        const before = if (s.head > 0) d.buf.byte(s.head - 1).? else ' ';
        if (quote and (std.ascii.isAlphanumeric(before) or before == '_' or before == c or before == '\\' or before >= 0x80)) return false;
    }
    const edits = try a.alloc(Edit, sels.len);
    for (edits, sels) |*e, s| e.* = .{ .lo = s.head, .hi = s.head, .text = &.{ c, close }, .caret = 1 };
    try d.apply(.typing, edits, true);
    return true;
}

pub fn typed(d: *Doc, s: []const u8) !void {
    if (s.len == 1 and try d.paired(s[0])) return;
    if (s.len == 1 and s[0] == '>' and try tags.closeTag(d)) return;
    if (s.len == 1 and std.mem.findScalar(u8, "})]", s[0]) != null) {
        // On an otherwise blank line a closing bracket steps back out.
        const edits = try d.gpa.alloc(Edit, d.sels.items.len);
        defer d.gpa.free(edits);
        for (edits, d.sels.items, 0..) |*e, x, i| {
            e.* = .{ .lo = x.lo(), .hi = x.hi(), .text = s };
            const start = d.buf.lineStart(d.buf.lineOf(e.lo));
            if (e.lo > start and e.lo - start < 512 and d.leading(start, e.lo) == e.lo) e.lo -= d.unitBefore(start, e.lo);
            if (i > 0) e.lo = @max(e.lo, edits[i - 1].hi);
        }
        return d.apply(.typing, edits, true);
    }
    if (s[0] == ' ' and d.group == .typing) d.group = .none; // undo word by word
    try d.insert(.typing, &.{s});
}

/// End of the blanks that begin a line.
pub fn leading(d: *const Doc, start: usize, limit: usize) usize {
    var p = start;
    while (p < limit) : (p += 1) {
        const c = d.buf.byte(p) orelse break;
        if (c != ' ' and c != '\t') break;
    }
    return p;
}

/// Bytes of one indentation step that end at `pos`.
pub fn unitBefore(d: *const Doc, start: usize, pos: usize) usize {
    if (pos == start) return 0;
    if (d.buf.byte(pos - 1) == '\t') return 1;
    const n = (pos - start - 1) % d.indent + 1;
    for (0..n) |i| if (d.buf.byte(pos - 1 - i) != ' ') return i;
    return n;
}

pub fn unit(d: *const Doc) []const u8 {
    const blanks: [8]u8 = @splat(' ');
    return if (d.tabs) "\t" else (&struct {
        const s = blanks;
    }.s)[0..@min(d.indent, 8)];
}

pub fn newline(d: *Doc) !void {
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const edits = try a.alloc(Edit, d.sels.items.len);
    const eol: []const u8 = if (d.crlf) "\r\n" else "\n";
    if (!doc_mod.prefs.auto_indent) return d.insert(.none, &.{eol});
    for (edits, d.sels.items) |*e, s| {
        const start = d.buf.lineStart(d.buf.lineOf(s.lo()));
        const lead = try a.alloc(u8, d.leading(start, @min(s.lo(), start + 1024)) - start);
        _ = d.buf.read(start, lead);
        var p = s.lo();
        while (p > start and p + 256 > s.lo() and d.buf.byte(p - 1) == ' ') p -= 1;
        const opener = if (p > start) d.buf.byte(p - 1).? else 0;
        const inside = s.empty() and tags.between(d, s.head);
        const deeper = inside or opener != 0 and std.mem.findScalar(u8, d.lang.indent_after, opener) != null;
        const first = try std.mem.concat(a, u8, &.{ eol, lead, if (deeper) d.unit() else "" });
        e.* = .{ .lo = s.lo(), .hi = s.hi(), .text = first };
        const after = d.buf.byte(s.hi()) orelse 0;
        if (deeper and (inside or after == '}' or after == ')' or after == ']')) {
            e.text = try std.mem.concat(a, u8, &.{ first, eol, lead });
            e.caret = first.len;
        }
    }
    try d.apply(.none, edits, true);
}

/// Delete selections, or what `motion` would pass over.
pub fn erase(d: *Doc, motion: Motion) !void {
    const edits = try d.gpa.alloc(Edit, d.sels.items.len);
    defer d.gpa.free(edits);
    var any = false;
    var end: usize = 0;
    for (edits, d.sels.items) |*e, s| {
        var lo = s.lo();
        var hi = s.hi();
        if (s.empty()) {
            const start = d.buf.lineStart(d.buf.lineOf(lo));
            if (motion == .left and lo - start < 512 and d.leading(start, lo) == lo and lo > start) {
                lo -= d.unitBefore(start, lo);
            } else {
                const to = d.target(s, motion, 0).head;
                // An empty pair goes as a whole.
                if (motion == .left and to + 1 == lo) if (d.closer(d.buf.byte(to).?)) |c| if (d.buf.byte(hi) == c) {
                    hi += 1;
                };
                lo = @min(lo, to);
                hi = @max(hi, to);
            }
        }
        lo = @max(lo, end);
        hi = @max(hi, lo);
        end = hi;
        any = any or hi > lo;
        e.* = .{ .lo = lo, .hi = hi };
    }
    if (!any) return;
    try d.apply(switch (motion) {
        .left => .backspace,
        .right => .delete,
        else => .none,
    }, edits, true);
}

pub const Span = struct { first: usize, last: usize };

/// Runs of lines touched by the selections.
pub fn spans(d: *const Doc, a: Allocator) ![]Span {
    var out: std.ArrayList(Span) = .empty;
    var total: usize = 0;
    for (d.sels.items) |s| {
        const first = d.buf.lineOf(s.lo());
        var last = d.buf.lineOf(s.hi());
        if (last > first and d.buf.lineStart(last) == s.hi()) last -= 1;
        if (!d.buf.settled(last)) return error.StillCounting;
        total += last - first + 1;
        if (total > line_limit) return error.TooManyLines;
        if (out.items.len > 0 and first <= out.items[out.items.len - 1].last + 1) {
            const p = &out.items[out.items.len - 1];
            p.last = @max(p.last, last);
        } else try out.append(a, .{ .first = first, .last = last });
    }
    return out.items;
}

pub fn tab(d: *Doc, back: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var edits: std.ArrayList(Edit) = .empty;
    const multi = for (d.sels.items) |s| {
        if (d.buf.lineOf(s.lo()) != d.buf.lineOf(s.hi())) break true;
    } else false;
    if (!back and !multi) {
        for (d.sels.items) |s| {
            const u = d.unit();
            try edits.append(a, .{ .lo = s.lo(), .hi = s.hi(), .text = if (d.tabs) u else u[0..@max(u.len - @min(d.colOf(s.lo()) % d.indent, u.len - 1), 1)] });
        }
        return d.apply(.none, edits.items, true);
    }
    for (try d.spans(a)) |sp| for (sp.first..sp.last + 1) |l| {
        const start = d.buf.lineStart(l);
        const end = d.lineEnd(l);
        if (!back) {
            if (end > start) try edits.append(a, .{ .lo = start, .hi = start, .text = d.unit() });
            continue;
        }
        var p = start;
        while (p < end and p - start < d.indent) : (p += 1) {
            const c = d.buf.byte(p).?;
            if (c == '\t') {
                p += 1;
                break;
            }
            if (c != ' ') break;
        }
        if (p > start) try edits.append(a, .{ .lo = start, .hi = p });
    };
    try d.apply(.none, edits.items, false);
}

pub fn toggleComment(d: *Doc) !void {
    // In a file with several languages, the one that is here.
    const lang = syntax.around(d.lang, d.stateAt(d.buf.lineOf(d.main().lo())));
    const block = lang.line.len == 0;
    const mark = if (!block) lang.line[0] else if (lang.open.len > 0) lang.open else return error.NoComments;
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try d.spans(a);
    var column: usize = std.math.maxInt(usize);
    var all = true;
    var tmp: [1024]u8 = undefined;
    for (list) |sp| for (sp.first..sp.last + 1) |l| {
        const s = d.lineHead(l, &tmp);
        const n = std.mem.findNone(u8, s, " \t") orelse continue;
        column = @min(column, n);
        if (!std.mem.startsWith(u8, s[n..], mark)) all = false;
    };
    if (column == std.math.maxInt(usize)) return;
    var edits: std.ArrayList(Edit) = .empty;
    const opening = try std.mem.concat(a, u8, &.{ mark, " " });
    const closing = try std.mem.concat(a, u8, &.{ " ", lang.close });
    for (list) |sp| for (sp.first..sp.last + 1) |l| {
        const s = d.lineHead(l, &tmp);
        const n = std.mem.findNone(u8, s, " \t") orelse continue;
        const start = d.buf.lineStart(l);
        const end = d.lineEnd(l);
        if (!all) {
            try edits.append(a, .{ .lo = start + column, .hi = start + column, .text = opening });
            if (block) try edits.append(a, .{ .lo = end, .hi = end, .text = closing });
            continue;
        }
        const space = @intFromBool(n + mark.len < s.len and s[n + mark.len] == ' ');
        try edits.append(a, .{ .lo = start + n, .hi = start + n + mark.len + space });
        if (block and s.len < tmp.len and std.mem.endsWith(u8, s, lang.close)) {
            const cut = if (std.mem.endsWith(u8, s, closing) and s.len >= n + mark.len + space + closing.len) closing.len else lang.close.len;
            if (s.len >= n + mark.len + space + cut) try edits.append(a, .{ .lo = end - cut, .hi = end });
        }
    };
    try d.apply(.none, edits.items, false);
}

pub fn moveLines(d: *Doc, down: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try d.spans(a);
    const sp: Span = .{ .first = list[0].first, .last = list[list.len - 1].last };
    if (list.len > 1) return error.OneBlockAtATime;
    if (if (down) sp.last + 1 >= d.buf.lineCount() else sp.first == 0) return;
    // Carry the neighbouring line over to the other side.
    const other = if (down) sp.last + 1 else sp.first - 1;
    const lo = d.buf.lineStart(other);
    const hi = d.lineEnd(other);
    if (hi - lo > 1 << 20) return error.LineTooLong;
    const line = try a.alloc(u8, hi - lo);
    _ = d.buf.read(lo, line);
    const eol: []const u8 = if (d.crlf) "\r\n" else "\n";
    const start = d.buf.lineStart(sp.first);
    const end = d.lineEnd(sp.last);
    const keep = try d.gpa.dupe(Sel, d.sels.items);
    defer d.gpa.free(keep);
    const shift: isize = if (down) @intCast(line.len + eol.len) else -@as(isize, @intCast(start - lo));
    const edits: [2]Edit = if (down) .{
        .{ .lo = start, .hi = start, .text = try std.mem.concat(a, u8, &.{ line, eol }) },
        .{ .lo = end, .hi = hi },
    } else .{
        .{ .lo = lo, .hi = start },
        .{ .lo = end, .hi = end, .text = try std.mem.concat(a, u8, &.{ eol, line }) },
    };
    try d.apply(.none, &edits, false);
    for (d.sels.items, keep[0..d.sels.items.len]) |*s, k| s.* = .{
        .anchor = @min(moved(k.anchor, shift), d.buf.len()),
        .head = @min(moved(k.head, shift), d.buf.len()),
    };
}

/// Copy the lines of each selection, and go on in the copy above or below.
pub fn duplicate(d: *Doc, up: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var edits: std.ArrayList(Edit) = .empty;
    const eol: []const u8 = if (d.crlf) "\r\n" else "\n";
    for (try d.spans(a)) |sp| {
        const lo = d.buf.lineStart(sp.first);
        const hi = d.lineEnd(sp.last);
        if (hi - lo > 64 << 20) return error.TooManyLines;
        const s = try a.alloc(u8, hi - lo);
        _ = d.buf.read(lo, s);
        // Above, so the cursor ends up in the lower copy.
        try edits.append(a, .{ .lo = lo, .hi = lo, .text = try std.mem.concat(a, u8, &.{ s, eol }) });
    }
    const old = try a.dupe(Sel, d.sels.items);
    const first = d.primary;
    try d.apply(.none, edits.items, false);
    if (!up) return;
    // The copies are the same, so only the selections differ.
    for (d.sels.items, old) |*x, o| {
        // Copies of lines further up move it; its own one does not.
        var by: usize = 0;
        var own: usize = 0;
        for (edits.items) |e| if (e.lo <= o.lo()) {
            by += own;
            own = e.text.len;
        };
        x.* = .{ .anchor = o.anchor + by, .head = o.head + by };
    }
    d.primary = first;
}

/// Start a new line below or above the one with the cursor.
pub fn openLine(d: *Doc, above: bool) !void {
    for (d.sels.items) |*x| {
        const n = d.buf.lineOf(x.head);
        const start = d.buf.lineStart(n);
        const end = d.lineEnd(n);
        x.* = .at(if (above) d.leading(start, end) else end);
    }
    d.normalize();
    if (!above) return d.newline();
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const edits = try a.alloc(Edit, d.sels.items.len);
    for (edits, d.sels.items) |*e, x| {
        const start = d.buf.lineStart(d.buf.lineOf(x.head));
        const lead = try a.alloc(u8, x.head - start);
        _ = d.buf.read(start, lead);
        // The text moves down behind a copy of its own indentation.
        e.* = .{ .lo = x.head, .hi = x.head, .text = try std.mem.concat(a, u8, &.{ if (d.crlf) "\r\n" else "\n", lead }), .caret = 0 };
    }
    try d.apply(.none, edits, true);
}

pub fn deleteLines(d: *Doc) !void {
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var edits: std.ArrayList(Edit) = .empty;
    for (try d.spans(a)) |sp| {
        var lo = d.buf.lineStart(sp.first);
        const next_line = d.buf.after(sp.last);
        const hi = next_line orelse d.buf.len();
        if (next_line == null and sp.first > 0) lo = d.lineEnd(sp.first - 1);
        try edits.append(a, .{ .lo = @max(lo, if (edits.items.len > 0) edits.items[edits.items.len - 1].hi else 0), .hi = hi });
    }
    try d.apply(.none, edits.items, false);
}

/// Replace all `matches` (sorted offsets of `size` bytes) in one step.
pub fn replaceAll(d: *Doc, matches: []const usize, size: usize, with: []const u8) !void {
    return d.replaceEach(matches, &.{}, size, &.{with});
}
pub fn replaceEach(d: *Doc, matches: []const usize, sizes: []const u32, size: usize, with: []const []const u8) !void {
    if (matches.len == 0) return;
    const shifts = try d.gpa.alloc(isize, matches.len + 1);
    defer d.gpa.free(shifts);
    const m: Swaps = .{ .at = matches, .sizes = sizes, .size = size, .with = with, .shifts = shifts };
    shifts[0] = 0;
    for (0..matches.len) |i| shifts[i + 1] = shifts[i] + @as(isize, @intCast(m.new(i))) - @as(isize, @intCast(m.old(i)));
    try d.begin(.none, matches[0]);
    try d.buf.replaceEach(matches, sizes, size, with);
    m.sels(d.sels.items);
    for (d.sels.items) |*s| s.anchor = s.head;
    m.sels(d.stops.items);
    m.folds(&d.folds);
    for (d.hints.items) |*h| h.pos = m.follow(h.pos);
    for (d.diags.items) |*x| {
        x.lo = m.follow(x.lo);
        x.hi = @max(m.follow(x.hi), x.lo);
    }
    for (d.seats.items) |*x| {
        m.sels(x.sels.items);
        m.folds(&x.folds);
        x.at = m.follow(x.at);
    }
    d.changedFrom(matches[0]);
    d.normalize();
}
/// Many replacements at once, and where they leave everything else.
const Swaps = struct {
    at: []const usize,
    sizes: []const u32,
    size: usize,
    with: []const []const u8,
    /// How far the text moved after so many of them.
    shifts: []isize,

    fn old(m: Swaps, i: usize) usize {
        return if (m.sizes.len > 0) m.sizes[i] else m.size;
    }
    fn new(m: Swaps, i: usize) usize {
        return m.with[if (m.with.len == 1) 0 else i].len;
    }
    fn follow(m: Swaps, p: usize) usize {
        const n = std.sort.upperBound(usize, m.at, p, struct {
            fn order(x: usize, y: usize) std.math.Order {
                return std.math.order(x, y);
            }
        }.order);
        if (n == 0) return p;
        const lo = m.at[n - 1];
        if (p < lo + m.old(n - 1)) return moved(lo, m.shifts[n - 1]) + @min(p - lo, m.new(n - 1));
        return moved(p, m.shifts[n]);
    }
    fn sels(m: Swaps, list: []Sel) void {
        for (list) |*s| {
            const to: Sel = .{ .anchor = m.follow(s.anchor), .head = m.follow(s.head) };
            s.* = to;
        }
    }
    fn folds(m: Swaps, list: *std.ArrayList(rows.Fold)) void {
        var n: usize = 0;
        for (list.items) |f| {
            const to: rows.Fold = .{ .lo = m.follow(f.lo), .hi = m.follow(f.hi) };
            if (to.hi <= to.lo) continue;
            list.items[n] = to;
            n += 1;
        }
        list.items.len = n;
    }
};

test "typing, undo groups and dirty state" {
    const d = try testDoc("", "a.zig");
    defer d.destroy();
    for ("if (x) {") |c| try d.typed(&.{c});
    try d.newline();
    try expectText(d, "if (x) {\n    ");
    try d.typed("}");
    try expectText(d, "if (x) {\n}");
    while (try d.undo()) {}
    try expectText(d, "");
    try testing.expect(!d.dirty());
    while (try d.redo()) {}
    try expectText(d, "if (x) {\n}");
    try testing.expect(d.dirty());
}

test "several cursors" {
    const d = try testDoc("foo bar foo\nfoo", "a.txt");
    defer d.destroy();
    try testing.expect(try d.addNext(false));
    try testing.expect(try d.addNext(false));
    try testing.expect(try d.addNext(false));
    try testing.expect(!try d.addNext(false));
    try d.typed("x");
    try expectText(d, "x bar x\nx");
    try d.typed("yz");
    try expectText(d, "xyz bar xyz\nxyz");
    try d.erase(.word_left);
    try expectText(d, " bar \n");
    _ = try d.undo();
    _ = try d.undo();
    try expectText(d, "foo bar foo\nfoo");
    try testing.expectEqual(3, d.sels.items.len);
}

test "line commands" {
    const d = try testDoc("one\n  two\nthree", "a.zig");
    defer d.destroy();
    d.select(.{ .anchor = 1, .head = 7 });
    try d.toggleComment();
    try expectText(d, "// one\n//   two\nthree");
    try d.toggleComment();
    try expectText(d, "one\n  two\nthree");
    try d.moveLines(true);
    try expectText(d, "three\none\n  two");
    try testing.expectEqual(7, d.main().anchor);
    try d.moveLines(false);
    try expectText(d, "one\n  two\nthree");
    try d.tab(false);
    try expectText(d, "    one\n      two\nthree");
    try d.tab(true);
    try expectText(d, "one\n  two\nthree");
    d.select(.at(0));
    try d.duplicate(false);
    try expectText(d, "one\none\n  two\nthree");
    d.move(.finish, false, 0);
    try d.deleteLines();
    try expectText(d, "one\none\n  two");
    const css = try testDoc("a {}", "a.css");
    defer css.destroy();
    try css.toggleComment();
    try expectText(css, "/* a {} */");
    try css.toggleComment();
    try expectText(css, "a {}");
}

test "pairs of brackets and quotes" {
    doc_mod.prefs.close_brackets = true;
    doc_mod.prefs.close_quotes = true;
    defer doc_mod.prefs = .{};
    const d = try testDoc("", "a.zig");
    defer d.destroy();
    for ("f(\"a\")") |c| try d.typed(&.{c});
    try expectText(d, "f(\"a\")");
    try testing.expectEqual(6, d.main().head);
    d.select(.at(1));
    try d.typed("[");
    try expectText(d, "f[(\"a\")"); // text follows, so no pair
    d.select(.at(8));
    try d.typed("{");
    try expectText(d, "f[(\"a\"){}");
    try d.erase(.left);
    try expectText(d, "f[(\"a\")");
    d.select(.{ .anchor = 0, .head = 1 });
    try d.typed("(");
    try expectText(d, "(f)[(\"a\")");
    try testing.expectEqual(Sel{ .anchor = 1, .head = 2 }, Sel{ .anchor = d.main().anchor, .head = d.main().head });
}

test "tidy" {
    const d = try testDoc("a  \n\t\nb \tc \t", "a.txt");
    defer d.destroy();
    d.select(.at(d.buf.len()));
    try d.tidy(true, true);
    try expectText(d, "a\n\nb \tc\n");
    try testing.expectEqual(d.buf.len() - 1, d.main().head);
    const id = d.id;
    try d.tidy(true, true);
    try testing.expectEqual(id, d.id);
}

test "copies, new lines and growing selections" {
    const d = try testDoc("a\n  foo(bar, [x])\nb\n", "a.txt");
    defer d.destroy();
    d.select(.at(4));
    try d.duplicate(false);
    try testing.expectEqual(2, d.buf.lineOf(d.main().head));
    try d.duplicate(true);
    try testing.expectEqual(2, d.buf.lineOf(d.main().head));
    try testing.expectEqual(6, d.buf.lineCount());
    _ = try d.undo();
    _ = try d.undo();
    // New lines keep the indentation.
    d.select(.at(8));
    try d.openLine(false);
    try d.typed("n");
    var tmp: [64]u8 = undefined;
    try testing.expectEqualStrings("a\n  foo(bar, [x])\n  n\nb\n", d.buf.read(0, &tmp));
    d.select(.at(8));
    try d.openLine(true);
    try d.typed("m");
    try testing.expectEqualStrings("a\n  m\n  foo(bar, [x])\n  n\nb\n", d.buf.read(0, &tmp));
    const at = std.mem.find(u8, d.buf.read(0, &tmp), "bar").?;
    d.select(.at(at + 1));
    for ([_][]const u8{ "bar", "bar, [x]", "(bar, [x])", "foo(bar, [x])" }) |want| {
        try d.grow();
        try testing.expectEqualStrings(want, d.buf.read(d.main().lo(), tmp[0 .. d.main().hi() - d.main().lo()]));
    }
    for (0..4) |_| d.shrink();
    try testing.expect(d.main().empty() and d.main().head == at + 1);
    d.select(.at(at - 1));
    d.toBracket();
    try testing.expectEqual(')', d.buf.byte(d.main().head).?);
    d.toBracket();
    try testing.expectEqual(at - 1, d.main().head);
}

test "Tab leaves the brackets of a completed call without touching what follows" {
    const d = try testDoc("fo\n\nx\n", "a.txt");
    defer d.destroy();
    d.select(.at(2));
    try d.complete(.{ .lo = 0, .hi = 2, .text = "foo()" }, &.{});
    d.stops.clearRetainingCapacity();
    d.stop = 0;
    try d.stops.append(d.gpa, .at(4));
    try d.stops.append(d.gpa, .at(5));
    d.select(.at(4));
    try d.typed("7");
    try testing.expect(d.nextStop(false));
    try testing.expect(d.main().empty());
    try d.typed(";");
    var tmp: [32]u8 = undefined;
    try testing.expectEqualStrings("foo(7);\n\nx\n", d.buf.read(0, &tmp));
}
