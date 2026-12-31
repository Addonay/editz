//! Pages in rows of cells, for notebooks.
const std = @import("std");
const Allocator = std.mem.Allocator;
const canvas = @import("../screen/canvas.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Box = ui.Box;
const Rect = canvas.Rect;

const Alert = @import("blocks.zig").Alert;
const Align = @import("blocks.zig").Align;
const Block = @import("blocks.zig").Block;
const Span = @import("blocks.zig").Span;
const Spans = @import("blocks.zig").Spans;
const plain = @import("blocks.zig").plain;
const Layout = @import("layout.zig").Layout;

/// One row of cells.
pub const Row = struct {
    kind: enum { text, heading, code, rule, cells } = .text,
    spans: []const Span = &.{},
    indent: i32 = 0,
    marker: []const u8 = "",
    quote: u8 = 0,
    alert: Alert = .none,
    title: bool = false,
    // A line of code.
    text: []const u8 = "",
    lang: *const syntax.Lang = &syntax.Lang.plain,
    state: syntax.State = .{},
    // A row of a table.
    cells: []const []const u8 = &.{},
    widths: []const u16 = &.{},
    aligns: []const Align = &.{},
    head: bool = false,
    /// Columns that did not fit.
    left_out: usize = 0,
    odd: bool = false,
    sub: bool = false,
    lead: usize = 0,
    first: bool = false,
    last: bool = false,
};

/// Wrap blocks to a number of columns.
pub fn lay(al: Allocator, blocks: []const Block, cols: i32) Allocator.Error![]const Row {
    var out: std.ArrayList(Row) = .empty;
    for (blocks, 0..) |b, n| {
        if (n > 0 and !b.tight and !sizeOf(al, blocks[n - 1], b)) try out.append(al, .{});
        const indent = @as(i32, b.quote) * 2 + @max(@as(i32, b.indent) - 1, 0) * 2 + if (b.indent > 0) @max(term.width(b.marker), 1) + 1 else @as(i32, 0);
        switch (b.kind) {
            .rule => try out.append(al, .{ .kind = .rule }),
            .image => try out.append(al, .{ .spans = try al.dupe(Span, &.{.{ .text = if (b.lang.len > 0) b.lang else std.fs.path.basename(b.text), .mark = .{ .italic = true } }}) }),
            .code => {
                const lang = syntax.byName(b.lang);
                var state: syntax.State = .{};
                var it = std.mem.splitScalar(u8, b.text, '\n');
                while (it.next()) |l| {
                    try out.append(al, .{ .kind = .code, .text = l, .lang = lang, .state = state, .indent = indent });
                    if (l.len < 4096) {
                        const kinds = try al.alloc(syntax.Kind, l.len);
                        state = syntax.line(lang, state, l, kinds);
                    }
                }
            },
            .table => try layTable(al, &out, b, cols),
            .text, .heading => {
                var row: Row = .{ .kind = if (b.kind == .heading) .heading else .text, .indent = indent, .marker = b.marker, .quote = b.quote, .alert = b.alert, .title = b.title };
                var line: Spans = .empty;
                var used: i32 = 0;
                const room = @max(cols - indent, 8);
                const quiet = n > 0 and sizeOf(al, blocks[n - 1], b);
                for (b.spans) |s| {
                    var i: usize = 0;
                    while (i < s.text.len) {
                        if (s.text[i] == '\n') {
                            row.spans = try line.toOwnedSlice(al);
                            try out.append(al, row);
                            row.marker = "";
                            used = 0;
                            i += 1;
                            continue;
                        }
                        const j = nextWord(s.text, i);
                        const word = s.text[i..j];
                        i = j;
                        const w = term.width(word);
                        if (used > 0 and used + term.width(std.mem.trimEnd(u8, word, " ")) > room) {
                            row.spans = try line.toOwnedSlice(al);
                            try out.append(al, row);
                            row.marker = "";
                            used = 0;
                        }
                        if (used == 0 and std.mem.trim(u8, word, " ").len == 0) continue;
                        used += w;
                        var mark = s.mark;
                        mark.small = mark.small or quiet;
                        try line.append(al, .{ .text = word, .mark = mark, .href = s.href });
                    }
                }
                row.spans = line.items;
                if (row.spans.len > 0 or row.marker.len > 0) try out.append(al, row);
            },
        }
    }
    return out.items;
}

/// The size of a table, written next to it, belongs to it.
fn sizeOf(al: Allocator, one: Block, two: Block) bool {
    const words = if (one.kind == .table and two.kind == .text) two else if (one.kind == .text and two.kind == .table) one else return false;
    const s = plain(al, words.spans) catch return false;
    return s.len < 60 and (std.mem.startsWith(u8, s, "shape: (") or std.mem.endsWith(u8, s, " columns") and std.ascii.isDigit(s[0]));
}

/// The end of the word at `i`, with the spaces after it.
pub fn nextWord(s: []const u8, i: usize) usize {
    var j = i;
    while (j < s.len and s[j] != ' ' and s[j] != '\n') j += 1;
    while (j < s.len and s[j] == ' ') j += 1;
    return @max(j, i + 1);
}

fn layTable(al: Allocator, out: *std.ArrayList(Row), b: Block, cols: i32) !void {
    if (b.rows.len == 0) return;
    const most = 120;
    const shown = b.rows[0..@min(b.rows.len, most + 1)];
    // A table wider than its place can be moved sideways.
    const n = b.rows[0].cells.len;
    const fit = @min(n, 200);
    const texts = try al.alloc([]const []const u8, shown.len);
    const widths = try al.alloc(u16, fit);
    @memset(widths, 1);
    for (shown, texts) |r, *t| {
        const cells = try al.alloc([]const u8, fit);
        for (cells, 0..) |*c, i| {
            c.* = if (i < r.cells.len) try plain(al, r.cells[i]) else "";
            widths[i] = @intCast(std.math.clamp(term.width(c.*), widths[i], 1000));
        }
        t.* = cells;
    }
    // Long columns get what the others leave, and never less than this.
    const least = 48;
    var rest = cols;
    var long: i32 = 0;
    for (widths) |w| {
        rest -= between + if (w > least) 0 else @as(i32, w);
        long += @intFromBool(w > least);
    }
    if (long > 0) for (widths) |*w| if (w.* > least) {
        const share = @max(@divFloor(rest, long), least);
        w.* = @intCast(@min(@as(i32, w.*), share));
        rest -= w.*;
        long -= 1;
    };
    var odd = false;
    for (shown, texts, 0..) |r, t, i| {
        const top = r.head or r.sub;
        try out.append(al, .{
            .kind = .cells,
            .cells = t,
            .widths = widths,
            .aligns = b.aligns[0..@min(fit, b.aligns.len)],
            .head = r.head,
            .sub = r.sub,
            .lead = r.lead,
            .left_out = n - fit,
            .odd = odd,
            .first = i == 0,
            .last = i + 1 == shown.len,
        });
        odd = !odd and !top;
    }
    if (b.rows.len > shown.len) try out.append(al, .{ .spans = try al.dupe(Span, &.{.{ .text = try std.fmt.allocPrint(al, "… and {d} more rows", .{b.rows.len - shown.len}), .mark = .{ .small = true } }}) });
}
/// Cells between the texts of two columns.
const between = 3;

/// What is left of `s` without its first columns.
pub fn skipCols(s: []const u8, n: usize) []const u8 {
    var i: usize = 0;
    var col: usize = 0;
    while (i < s.len and col < n) {
        const c = term.decodeChar(s[i..]);
        col += @intCast(term.charWidth(c.cp));
        i += c.len;
    }
    return s[i..];
}

/// The columns that a row of a table needs; others always fit.
pub fn rowWidth(r: Row) i32 {
    if (r.kind != .cells) return 0;
    var total = r.indent;
    for (r.widths) |w| total += w + between;
    return total;
}

/// Tables start at column `left`; the rest is wrapped and stays.
pub fn drawRow(a: *App, r: Row, b: Box, left: usize) void {
    const f = a.th;
    var x = b.x + r.indent;
    const end = b.x + b.w;
    for (0..r.quote) |q| _ = a.put(b.x + @as(i32, @intCast(q)) * 2, b.y, 1, if (r.alert == .none or q + 1 < r.quote) f.faint else Layout.tintOf(f, r.alert), "│");
    if (r.marker.len > 0) _ = a.put(x - term.width(r.marker) - 1, b.y, 4, f.accent, r.marker);
    switch (r.kind) {
        .rule => {
            const q = a.px(b);
            a.shape(.guides, .{ .x = q.x, .y = q.y + q.h / 2, .w = q.w, .h = 1 }, @splat(0), f.border);
        },
        .code => {
            const at: Box = .{ .x = x, .y = b.y, .w = end - x, .h = 1 };
            a.shape(.card, a.px(at), @splat(0), f.bg.mix(f.fg, 0.05));
            _ = @import("../git/changes.zig").drawSource(a, .{ .x = x + 1, .y = b.y, .w = at.w - 1, .h = 1 }, r.lang, r.state, r.text, 4, 0, 0, 0);
        },
        .cells => {
            const from = x;
            x -= @intCast(left);
            const total = rowWidth(r) - r.indent;
            const right = @min(x + total, end);
            const top = r.head or r.sub;
            const line = f.bg.mix(f.fg, 0.14);
            const fill = f.bg.mix(f.fg, if (top) 0.085 else if (r.odd and !a.t.graphics) 0.05 else 0.025);
            const row = a.px(.{ .x = from, .y = b.y, .w = @max(right - from, 0), .h = 1 });
            if (a.t.graphics) {
                // A frame around all rows; the lines are half a cell beside the text.
                const half = @round(a.px(.{ .x = 0, .y = 0, .w = 1, .h = 1 }).w / 2);
                const open_left = left > 0;
                const open_right = x + total > end;
                const q: Rect = .{ .x = row.x - half, .y = row.y, .w = row.w + if (open_right) half else 0, .h = row.h };
                const k = 5 * a.u();
                var round: [4]f32 = @splat(0);
                if (r.first and !open_left) round[0] = k;
                if (r.first and !open_right) round[1] = k;
                if (r.last and !open_right) round[2] = k;
                if (r.last and !open_left) round[3] = k;
                a.shape(.card, q, round, line);
                const x0: f32 = if (open_left) 0 else 1;
                const x1: f32 = if (open_right) 0 else 1;
                const y0: f32 = @floatFromInt(@intFromBool(r.first));
                for (&round) |*c| c.* = @max(c.* - 1, 0);
                // What is left of the lower edge divides the rows.
                a.shape(.card, .{ .x = q.x + x0, .y = q.y + y0, .w = q.w - x0 - x1, .h = q.h - y0 - 1 }, round, f.bg);
                a.shape(.card, .{ .x = q.x + x0, .y = q.y + y0, .w = q.w - x0 - x1, .h = q.h - y0 - 1 }, round, fill);
                var at = x;
                for (r.widths[0 .. r.widths.len - 1]) |w| {
                    at += w + between;
                    if (at <= from) continue;
                    if (at >= end) break;
                    a.shape(.card, .{ .x = a.px(.{ .x = at, .y = b.y, .w = 1, .h = 1 }).x - half, .y = q.y, .w = 1, .h = q.h }, @splat(0), f.bg.mix(f.fg, 0.08));
                }
            } else a.shape(.card, row, @splat(0), fill);
            for (r.cells, r.widths, 0..) |c, w, i| {
                if (x >= end) break;
                defer x += w + between;
                if (!a.t.graphics and i > 0 and x - 1 >= from) _ = a.put(x - 1, b.y, 1, f.bg.mix(f.fg, 0.25), "│");
                if (x + w + between <= from) continue;
                var s = std.mem.trim(u8, c, " ");
                const n = @min(term.width(s), w);
                const al: Align = if (i < r.aligns.len) r.aligns[i] else .left;
                var at = x + 1 + switch (al) {
                    .left => 0,
                    .center => @divFloor(w - n, 2),
                    .right => w - n,
                };
                var most = @as(i32, w);
                if (at < from) {
                    // Its start is out of view.
                    s = skipCols(s, @intCast(from - at));
                    most -= from - at;
                    at = from;
                }
                const empty = std.ascii.eqlIgnoreCase(s, "nan") or std.mem.eql(u8, s, "null") or std.mem.eql(u8, s, "None") or std.mem.eql(u8, s, "NaT") or std.mem.eql(u8, s, "<NA>");
                const ink = if (r.head) f.fg else if (r.sub or i < r.lead) f.dim else if (empty) f.faint else f.fg.mix(f.bg, 0.12);
                if (most > 0) _ = a.write(at, b.y, @min(most, end - at), .{ .fg = ink, .bold = r.head, .italic = empty and !top }, s);
            }
            if (r.head and r.left_out > 0) _ = a.put(x + 1, b.y, end - x, f.faint, a.print("+{d}", .{r.left_out}));
        },
        .text, .heading => for (r.spans) |s| {
            if (x >= end) break;
            const ink = if (s.href.len > 0) f.accent else if (s.mark.code) f.kinds[@backingInt(syntax.Kind.string)] else if (r.kind == .heading) f.kinds[@backingInt(syntax.Kind.heading)] else if (r.title) Layout.tintOf(f, r.alert) else if (r.quote > 0 and r.alert == .none or s.mark.small) f.dim else f.fg;
            x += a.write(x, b.y, end - x, .{ .fg = ink, .bg = if (s.mark.marked) f.bg.mix(f.kinds[@backingInt(syntax.Kind.type)], 0.35) else null, .bold = s.mark.bold or r.kind == .heading, .italic = s.mark.italic, .strike = s.mark.strike, .underline = s.href.len > 0 }, s.text);
        },
    }
}
