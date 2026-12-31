//! Zeta v3 uses UTF-8 byte offsets within a cursor excerpt, not LSP positions.
//! Keep only bounded windows, even when the document is a memory-mapped file.
const std = @import("std");
const doc = @import("../text/doc.zig");
const syntax = @import("../syntax/syntax.zig");
const filter = @import("filter.zig");
const related = @import("related.zig");
const App = @import("../ui/ui.zig").App;
const Doc = doc.Doc;
const Allocator = std.mem.Allocator;

pub const Range = struct { start: usize, end: usize };
const Rows = struct {
    lo: usize,
    hi: usize, // inclusive

    fn bytes(r: Rows, d: *Doc, base: usize) Range {
        return .{ .start = d.buf.lineStart(r.lo) - base, .end = d.lineEnd(r.hi) - base };
    }
};

fn tokens(d: *Doc, row: usize) usize {
    return @max(1, (d.lineEnd(row) - d.buf.lineStart(row)) / 3);
}

fn expand(d: *Doc, r: *Rows, budget: *usize, up: bool, symmetric: bool) void {
    const last = d.buf.lineCount() - 1;
    while (budget.* > 0) {
        const before = budget.*;
        for ([_]bool{ up, !up }) |above| {
            if (if (above) r.lo == 0 else r.hi >= last) continue;
            const cost = tokens(d, if (above) r.lo - 1 else r.hi + 1);
            if (cost > budget.*) {
                if (symmetric) return;
                continue;
            }
            budget.* -= cost;
            if (above) r.lo -= 1 else r.hi += 1;
        }
        if (budget.* == before) break;
    }
}

fn symmetricRows(d: *Doc, row: usize, budget: *usize) Rows {
    var r: Rows = .{ .lo = row, .hi = row };
    budget.* -|= tokens(d, row);
    expand(d, &r, budget, false, true);
    return r;
}

/// The editor has a stateful lexer. Use its balanced delimiters as the
/// containing syntax nodes, ignoring delimiters inside strings and comments.
fn syntaxRanges(al: Allocator, d: *Doc, start_row: usize, text: []const u8, cursor: usize) ![]const Range {
    var stack: std.ArrayList(usize) = .empty;
    var ranges: std.ArrayList(Range) = .empty;
    var st = d.stateAt(start_row);
    var kinds: [doc.lex_limit]syntax.Kind = undefined;
    var it = std.mem.splitScalar(u8, text, '\n');
    var off: usize = 0;
    while (it.next()) |line| {
        defer off += line.len + 1;
        if (line.len > kinds.len) break;
        st = syntax.line(d.lang, st, line, &kinds);
        for (line, kinds[0..line.len], off..) |c, kind, pos| {
            if (kind == .comment or kind == .string or kind == .escape) continue;
            if (std.mem.findScalar(u8, "([{", c) != null) {
                try stack.append(al, pos);
            } else if (std.mem.findScalar(u8, ")]}", c)) |i| {
                const at = stack.pop() orelse continue;
                if (text[at] == "([{"[i] and at <= cursor and pos >= cursor) {
                    try ranges.append(al, .{ .start = at, .end = pos + 1 });
                    if (ranges.items.len == 64) break;
                }
            }
        }
        if (ranges.items.len == 64) break;
    }
    return ranges.items;
}

const Excerpt = struct {
    d: *Doc,
    base: usize,
    row: usize,
    text: []const u8,
    cursor: usize,
    nodes: []const Range,

    pub fn init(al: Allocator, d: *Doc) !Excerpt {
        const pos = d.main().head;
        const row = d.buf.lineOf(pos);
        var budget: usize = 8192;
        const rows = symmetricRows(d, row, &budget);
        const span = rows.bytes(d, 0);
        if (span.end - span.start > 48 * 1024 or pos > span.end) return error.LineTooLong;
        const text = try read(al, d, span);
        const cursor = pos - span.start;
        return .{ .d = d, .row = rows.lo, .base = span.start, .text = text, .cursor = cursor, .nodes = try syntaxRanges(al, d, rows.lo, text, cursor) };
    }

    fn fit(e: Excerpt, rows: *Rows, budget: *usize) void {
        for (e.nodes) |node| {
            const lo = @min(rows.lo, e.d.buf.lineOf(e.base + node.start));
            const hi = @max(rows.hi, e.d.buf.lineOf(e.base + node.end));
            var need: usize = 0;
            for (lo..rows.lo) |i| need += tokens(e.d, i);
            for (rows.hi + 1..hi + 1) |i| need += tokens(e.d, i);
            if (need > budget.*) break;
            budget.* -= need;
            rows.* = .{ .lo = lo, .hi = hi };
        }
    }

    fn editable(e: Excerpt, total: usize) Rows {
        const initial = total * 3 / 4;
        var budget = initial;
        var rows = symmetricRows(e.d, e.d.buf.lineOf(e.base + e.cursor), &budget);
        budget += total - initial;
        const before = rows;
        e.fit(&rows, &budget);
        expand(e.d, &rows, &budget, before.lo - rows.lo <= rows.hi - before.hi, false);
        return rows;
    }

    fn range(e: Excerpt, rows: Rows, extra: usize) Range {
        var r = rows;
        var budget = extra;
        e.fit(&r, &budget);
        if (std.meta.eql(r, rows)) expand(e.d, &r, &budget, true, false);
        r.lo = @max(r.lo, e.row);
        r.hi = @min(r.hi, e.d.buf.lineOf(e.base + e.text.len));
        return r.bytes(e.d, e.base);
    }

    fn ranges(e: Excerpt) Ranges {
        const a = e.editable(150);
        const b = e.editable(180);
        const c = e.editable(350);
        return .{
            .editable_150 = e.range(a, 0),
            .editable_180 = e.range(b, 0),
            .editable_350 = e.range(c, 0),
            .editable_512 = e.range(e.editable(512), 0),
            .editable_150_context_350 = e.range(a, 350),
            .editable_180_context_350 = e.range(b, 350),
            .editable_350_context_150 = e.range(c, 150),
            .editable_350_context_512 = e.range(c, 512),
            .editable_350_context_1024 = e.range(c, 1024),
            .context_4096 = e.range(c, 4096),
            .context_8192 = e.range(c, 8192),
        };
    }
};

const Ranges = struct {
    editable_150: Range,
    editable_180: Range,
    editable_350: Range,
    editable_512: Range,
    editable_150_context_350: Range,
    editable_180_context_350: Range,
    editable_350_context_150: Range,
    editable_350_context_512: Range,
    editable_350_context_1024: Range,
    context_4096: Range,
    context_8192: Range,
};

fn read(al: Allocator, d: *Doc, span: Range) ![]const u8 {
    const s = d.buf.read(span.start, try al.alloc(u8, span.end - span.start));
    if (!std.unicode.utf8ValidateSlice(s)) return error.InvalidUtf8;
    return s;
}

const Diagnostic = struct {
    severity: u8,
    message: []const u8,
    snippet: []const u8,
    snippet_buffer_row_range: Range,
    diagnostic_range_in_snippet: Range,
};

fn diagnostics(al: Allocator, d: *Doc) ![]const Diagnostic {
    const row = d.buf.lineOf(d.main().head);
    var nearest: [20]doc.Diag = undefined;
    var distance: [20]usize = undefined;
    var n: usize = 0;
    for (d.diags.items) |x| {
        if (x.hi > d.buf.len() or x.lo > x.hi) continue;
        const from = d.buf.lineOf(x.lo);
        if (from > row + 20 or from + 20 < row) continue;
        const dist = @max(row, from) - @min(row, from);
        var i = n;
        while (i > 0 and distance[i - 1] > dist) : (i -= 1) {
            if (i == nearest.len) continue;
            nearest[i] = nearest[i - 1];
            distance[i] = distance[i - 1];
        }
        if (i == nearest.len) continue;
        nearest[i] = x;
        distance[i] = dist;
        n = @min(n + 1, nearest.len);
    }
    const out = try al.alloc(Diagnostic, n);
    for (nearest[0..n], out) |x, *y| {
        var rows: Rows = .{ .lo = d.buf.lineOf(x.lo), .hi = d.buf.lineOf(x.hi) };
        const extent: Range = .{ .start = rows.lo, .end = rows.hi };
        var budget: usize = 100;
        expand(d, &rows, &budget, true, false);
        const span = rows.bytes(d, 0);
        const snippet = if (span.end - span.start > 1536 or span.end - span.start == d.buf.len()) "" else try read(al, d, span);
        var size = @min(x.text.len, 1536);
        while (size > 0 and size < x.text.len and x.text[size] & 0xc0 == 0x80) size -= 1;
        y.* = .{ .severity = x.level, .message = x.text[0..size], .snippet = snippet, .snippet_buffer_row_range = extent, .diagnostic_range_in_snippet = .{ .start = @min(x.lo - span.start, snippet.len), .end = @min(x.hi - span.start, snippet.len) } };
    }
    return out;
}

pub fn send(a: *App, d: *Doc, trigger: []const u8) !Range {
    const al = a.frame.allocator();
    const e = try Excerpt.init(al, d);
    try a.zeta.worker.?.notify("predict", .{
        .mode = @tagName(a.set.prediction_mode),
        .trigger = trigger,
        .input = .{
            .cursor_path = filter.cursorPath(a, d),
            .cursor_excerpt = e.text,
            .cursor_offset_in_excerpt = e.cursor,
            .excerpt_start_row = e.row,
            .events = a.zeta.history.events.items,
            .related_files = try related.collect(a, d, e.row, d.buf.lineOf(e.base + e.text.len)),
            .active_buffer_diagnostics = try diagnostics(al, d),
            .excerpt_ranges = e.ranges(),
            .syntax_ranges = e.nodes,
            .in_open_source_repo = false,
            .can_collect_data = false,
        },
    });
    return .{ .start = e.base, .end = e.base + e.text.len };
}

test "Zeta offsets are bytes and syntax ranges run inside out" {
    const d = try doc.testDoc("fn a() {\n  test(α, \"}\");\n}\n", "a.zig");
    defer d.destroy();
    d.select(.at(18));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const e = try Excerpt.init(arena.allocator(), d);
    try std.testing.expectEqual(18, e.cursor);
    try std.testing.expectEqual(2, e.nodes.len);
    try std.testing.expect(e.nodes[0].start > e.nodes[1].start);
    try std.testing.expectEqual(e.text.len, e.ranges().context_8192.end);
}
