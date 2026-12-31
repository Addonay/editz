//! Code on screen: lines, cursors, selections, hints, problems and the minimap.
const std = @import("std");
const links = @import("../lsp/links.zig");
const term = @import("../screen/term.zig");
const bidi = @import("../text/bidi.zig");
const canvas = @import("../screen/canvas.zig");
const syntax = @import("../syntax/syntax.zig");
const doc_mod = @import("../text/doc.zig");
const folding = @import("../text/rows.zig");
const Doc = doc_mod.Doc;
const Sel = doc_mod.Sel;
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const marks = @import("marks.zig");
const bars = @import("bars.zig");
const Rect = canvas.Rect;
const Style = term.Style;

const Act = @import("ui.zig").Act;
const App = @import("ui.zig").App;
const Box = @import("ui.zig").Box;
const map_image = @import("ui.zig").map_image;

/// One piece of a line, read for drawing. `y` counts rows from the top.
pub const Line = struct {
    p: folding.Piece,
    y: i32,
    start: usize,
    end: usize,
    text: []const u8,
    from: usize,
    base: usize,
    hints: []const doc_mod.Hint,
    /// The column of the line at the left edge of the view.
    left: isize,

    fn huge(l: Line) bool {
        return l.end - l.start > doc_mod.huge_line;
    }
    /// Where a column of the line is in the view.
    fn see(l: Line, col: usize) isize {
        return @as(isize, @intCast(col)) - l.left;
    }
};

/// Column of an offset within a line that has been read for drawing.
fn colIn(d: *const Doc, l: Line, pos: usize) usize {
    var extra: usize = 0;
    for (l.hints) |h| {
        if (h.pos >= pos) break;
        extra += h.width;
    }
    return textCol(d, l, pos) + extra;
}
fn textCol(d: *const Doc, l: Line, pos: usize) usize {
    if (pos <= l.from) return l.base;
    const huge = l.huge();
    // What comes before the piece is known.
    const known = !huge and pos >= l.p.from and l.p.col > 0;
    var col = if (known) l.p.col else l.base;
    var i: usize = if (known) @min(l.p.from - l.from, l.text.len) else 0;
    const stop = @min(pos - l.from, l.text.len);
    while (i < stop) {
        const c = term.decodeChar(l.text[i..]);
        col += if (huge) c.len else d.advanceOf(c, col);
        i += c.len;
    }
    return col;
}

/// Whether long lines of a file go on below.
pub fn wraps(a: *const App, d: *const Doc) bool {
    if (d.owner != null or d.binary) return false;
    return d.wrapped orelse switch (a.set.wrap) {
        .never => false,
        .always => true,
        .markdown => d.lang.style == .markdown,
    };
}

pub fn drawCode(a: *App, d: *Doc, b: Box) void {
    const alloc = a.frame.allocator();
    const count = d.buf.lineCount();
    const digits: i32 = @intCast(@max(std.fmt.count("{d}", .{count}), 3));
    const cell_of_note = d.owner != null;
    a.p.gutter = if (cell_of_note) 2 else if (a.set.numbers == .off) 4 else digits + 4;
    const map_w: i32 = if (a.set.minimap and a.t.graphics and b.w >= 80) 13 else 0;
    const bar_w: i32 = if (cell_of_note) @intFromBool(a.set.scrollbar) else marks.columns(a, a.px(b).right());
    const w = b.w - a.p.gutter - map_w - bar_w;
    d.wrap = if (w >= 8 and a.wraps(d)) @intCast(w - 1) else 0;
    if (d.wrap > 0) d.left = 0;
    changes.lay(a, d);
    folding.fixTop(d);
    if (d.reveal != .no) {
        folding.uncover(d, d.main().head);
        d.saw(d.colOf(d.main().head) + d.hintsBefore(d.main().head));
    }
    const beyond = d.maxLeft(@intCast(@max(w, 1)));
    // Without images the bar at the bottom needs a row of its own.
    const h = b.h - @intFromBool(beyond > 0 and a.set.scrollbar and !a.t.graphics);
    if (!a.passive) a.hit(b, .code);
    if (w < 4 or h < 1) return;
    const rows: usize = @intCast(h);
    // Those that can be seen from top to bottom.
    const whole: usize = @intCast(@max(h - a.p.extra, 1));
    const fit: usize = @intCast(w);
    if (d.owner == null) a.p.wide = fit;
    const seeking = d.reveal != .no;

    // Bring the cursor into view.
    if (d.reveal != .no) {
        const head = d.main().head;
        const margin: usize = @min(@as(usize, @intCast(a.set.margin)), (whole - 1) / 2);
        if (folding.plain(d)) {
            const line = d.buf.lineOf(head);
            const far = line + whole < d.top or line > d.top + 2 * whole;
            const away = line < d.top or line >= d.top + whole;
            if ((d.reveal == .center and away) or far) {
                d.top = line -| whole / 2;
            } else {
                if (line < d.top + margin) d.top = line -| margin;
                if (line + margin >= d.top + whole) d.top = @min(line + margin + 1 - whole, count - 1);
            }
        } else folding.reveal(d, head, whole, margin, d.reveal == .center);
        const width = fit;
        if (d.wrap == 0) {
            const col = folding.colOn(d, folding.find(d, head), head);
            if (col < d.left) d.left = col -| 8;
            if (col + 2 > d.left + width) d.left = col + 10 - width;
        }
        d.reveal = .no;
    }
    d.left = @min(d.left, beyond);

    const x0 = b.x + a.p.gutter;
    // The text moves sideways by pixels, below the numbers' right edge.
    if (seeking or d.wrap > 0 or d.owner != null or d.left >= beyond or !bars.level(a, d)) {
        if (d.owner == null) a.p.slip_x = 0;
    }
    if (d.owner == null and a.in_grid and (d.left > 0 or a.p.slip_x > 0)) {
        a.p.grid.split = x0;
        a.p.text.from = x0;
        a.p.text.edge = a.p.text.x + @as(f32, @floatFromInt(x0 + w)) * a.p.text.cw;
        a.p.text.slide = @round(a.p.slip_x);
    }
    const slide = a.p.text.slide;
    // Then a part of one more column shows.
    const width = fit + @intFromBool(slide > 0);
    const current = d.buf.lineOf(d.main().head);
    const home = folding.headOf(d, current);
    var state: syntax.State = .{};
    const kinds = alloc.alloc(syntax.Kind, doc_mod.lex_limit) catch return;
    var guide_cols: usize = 0;
    var list: std.ArrayList(Line) = .empty;
    var walk: folding.Walk = .init(d, d.top);
    var read: ?usize = null;
    var l: Line = undefined;
    var colored = false;
    while (walk.next()) |piece| {
        if (piece.over > 0) changes.drawOld(a, d, piece, .{ .x = b.x, .y = b.y, .w = b.w, .h = h }, x0, w);
        if (piece.y < d.skip) continue;
        if (piece.y >= d.skip + rows) break;
        const n = piece.line;
        const huge = piece.end - piece.start > doc_mod.huge_line;
        if (read != n) {
            if (read == null or read.? + 1 != n) state = d.stateAt(n);
            read = n;
            l.start = piece.start;
            l.end = piece.end;
            l.hints = if (huge) &.{} else d.hintsFrom(l.start);
            for (l.hints, 0..) |q, j| if (q.pos > l.end) {
                l.hints = l.hints[0..j];
                break;
            };
            l.from = if (huge) @min(l.start + d.left, l.end) else l.start;
            l.base = if (huge) d.left else 0;
            const size = @min(l.end - l.from, if (huge) width else doc_mod.huge_line);
            l.text = d.buf.read(l.from, alloc.alloc(u8, size) catch return);
            colored = l.text.len < doc_mod.lex_limit and !huge;
            if (colored) state = syntax.line(d.lang, state, l.text, kinds);
        }
        l.p = piece;
        l.y = @intCast(piece.y - d.skip);
        l.left = piece.left + @as(isize, @intCast(d.left));
        list.append(alloc, l) catch return;
        const y = b.y + l.y;
        if (piece.first and a.set.numbers != .off) {
            const num = a.print("{d}", .{if (a.set.numbers == .relative and n != home) @max(n, home) - @min(n, home) else n + 1});
            _ = a.put(b.x + 1 + digits - @as(i32, @intCast(num.len)), y, digits, if (n == home) a.th.fg else a.th.number, num);
        }
        if (piece.first and !cell_of_note) {
            const shut = piece.fold != null;
            if (shut or (a.over_gutter or n == home) and folding.foldable(d, n)) {
                const act: Act = .{ .crease = n };
                a.sym(.guides, x0 - 3, y, if (shut) .fold_shut else .fold_open, if (shut) a.th.accent else if (a.hovered(act)) a.th.fg else a.th.dim, if (shut) "▸" else "▾");
                a.hit(.{ .x = x0 - 3, .y = y, .w = 3, .h = 1 }, act);
            }
        }
        d.saw(if (colored) @intCast(@max(l.see(colIn(d, l, piece.to)) + @as(isize, @intCast(d.left)), 0)) else l.end - l.start);

        var p: usize = if (huge) 0 else @min(piece.from - l.from, l.text.len);
        const stop = @min(piece.to -| l.from, l.text.len);
        // Tabs are measured without the hints in between.
        var plain = if (huge) l.base else piece.col;
        var col = plain + piece.extra;
        var next_hint: usize = 0;
        while (next_hint < l.hints.len and l.hints[next_hint].pos < piece.from) next_hint += 1;
        var last: ?*term.Cell = null;
        while (l.see(col) < width) {
            while (next_hint < l.hints.len and l.hints[next_hint].pos <= l.from + p and (l.from + p < piece.to or piece.last or piece.fold != null)) : (next_hint += 1) {
                a.drawHint(l.hints[next_hint], x0, y, l.see(col), width);
                col += l.hints[next_hint].width;
                last = null;
            }
            if (p >= stop or l.see(col) >= width) break;
            const c = term.decodeChar(l.text[p..]);
            const adv = if (huge) c.len else d.advanceOf(c, plain);
            defer {
                p += c.len;
                col += adv;
                plain += adv;
            }
            if (adv == 0) {
                if (last) |q| if (term.isMark(c.cp)) term.addMark(q, c.cp);
                continue;
            }
            const sx = l.see(col);
            if (sx < 0) continue;
            const cx = x0 + @as(i32, @intCast(sx));
            if (c.cp == ' ' or c.cp == '\t') {
                if (a.set.whitespace == .never) continue;
                if (a.set.whitespace == .selection) {
                    const at = l.from + p;
                    for (d.sels.items) |s| {
                        if (at >= s.lo() and at < s.hi()) break;
                    } else continue;
                }
                if (a.cell(cx, y)) |q| q.* = .{ .cp = if (c.cp == ' ') '·' else '→', .style = .{ .fg = a.th.bg.mix(a.th.fg, 0.3) } };
                continue;
            }
            const odd = c.cp < ' ' or c.cp == 0x7f or c.cp == 0xfffd or (c.cp >= 0x80 and c.cp < 0xa0);
            const kind = if (colored) kinds[p] else .text;
            const style: Style = if (odd) .{ .fg = a.th.faint } else a.codeStyle(kind);
            last = a.cell(cx, y);
            if (last) |q| q.* = .{ .cp = if (odd) '·' else c.cp, .mark = if (odd or c.cp < 0x300) 0 else term.markOf(l.text[p..][0..c.len]), .style = style };
            if (c.width() == 2 and !odd) {
                if (sx + 1 < width) {
                    if (a.cell(cx + 1, y)) |q| q.* = .{ .cp = 0, .style = style };
                } else if (last) |q| {
                    q.cp = ' ';
                }
            }
        }
        if (piece.fold) |f| {
            // What stands for the hidden text; a click brings it back.
            const at = l.see(colIn(d, l, piece.to) + hintsAt(l, piece.to));
            if (at >= 0 and at < width) {
                const chip: Box = .{ .x = x0 + @as(i32, @intCast(at)), .y = y, .w = folding.dots, .h = 1 };
                const act: Act = .{ .unfold = f.lo };
                const over = a.hovered(act);
                if (over) a.shape(.guides, a.px(chip), @splat(2 * a.u()), a.th.bg.mix(a.th.fg, 0.2));
                const ink = if (over) a.th.fg else a.th.bg.mix(a.th.fg, 0.55);
                if (a.t.graphics) {
                    const r = a.px(chip);
                    const size = @max(@round(r.h / 11), 2);
                    for (0..3) |i| a.shape(.guides, .{ .x = @round(r.x + r.w * (0.22 + 0.28 * @as(f32, @floatFromInt(i))) - size / 2), .y = @round(r.y + (r.h - size) / 2), .w = size, .h = size }, @splat(size / 2), ink);
                } else _ = a.put(chip.x, chip.y, 2, ink, "⋯");
                a.hit(chip, act);
            }
        }
        if (links.shown(a, d)) |r| if (r[0] < piece.to and r[1] > piece.from and !huge) {
            const from = @max(r[0], piece.from);
            var at = @max(l.see(textCol(d, l, from) + hintsUpTo(l, from)), 0);
            const end = @min(l.see(colIn(d, l, @min(r[1], piece.to))), @as(isize, @intCast(width)));
            while (at < end) : (at += 1) if (a.cell(x0 + @as(i32, @intCast(at)), y)) |q| {
                q.style.fg = a.th.accent;
                q.style.underline = true;
            };
        };
        const told = d.diags.items.len > 0 and !huge and a.drawDiags(d, l, x0, y, width);
        if (n == current and piece.last and !told and !a.passive and !huge and l.end > l.start) {
            const end = l.see(colIn(d, l, l.end) + hintsAt(l, l.end) + 6);
            if (end >= 0 and end < width) changes.drawBlame(a, d, n, x0 + @as(i32, @intCast(end)), y, @intCast(@as(isize, @intCast(width)) - end));
        }
        // Indent guides; blank lines continue the ones above.
        if (!piece.first and piece.x() > guide_cols) continue;
        var lead: usize = 0;
        var blank = true;
        for (l.text) |c| {
            if (c != ' ' and c != '\t') {
                blank = false;
                break;
            }
            lead += d.advance(c, lead);
        }
        if (!blank) guide_cols = lead;
        var g: usize = 0;
        while (a.set.guides and g < guide_cols and !huge) : (g += d.indent) {
            if (g < d.left or g >= d.left + width) continue;
            const cx = x0 + @as(i32, @intCast(g - d.left));
            if (a.t.files) {
                const r = a.px(.{ .x = cx, .y = y, .w = 1, .h = 1 });
                const prev = a.layer(.guides).shapes.items;
                // Join with the line above.
                for (prev) |*s| {
                    if (s.rect.x == r.x and s.rect.w == 1 and s.rect.bottom() == r.y) {
                        s.rect.h += r.h;
                        break;
                    }
                } else a.shape(.guides, .{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, @splat(0), a.th.bg.mix(a.th.fg, 0.16));
            } else if (a.cell(cx, y)) |q| if (q.cp == ' ') {
                q.* = .{ .cp = '│', .style = .{ .fg = a.th.ghost } };
            };
        }
    }
    if (a.set.ruler > 0 and a.set.ruler >= d.left and a.set.ruler < d.left + width) {
        const r = a.px(.{ .x = x0 + a.set.ruler - @as(i32, @intCast(d.left)), .y = b.y, .w = 1, .h = h });
        if (a.t.graphics) a.shape(.guides, .{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, @splat(0), a.th.bg.mix(a.th.fg, 0.16)) else a.shape(.guides, r, @splat(0), a.th.bg.mix(a.th.fg, 0.07));
    }
    changes.drawMarks(a, d, list.items, b.x, b.y);
    changes.drawNew(a, d, list.items, b.x, x0, b.y, width);
    if (!a.passive) a.highlight(d, list.items, x0, b.y, width, home);
    if (d.owner == null) @import("follow.zig").draw(a, d, .{ .x = x0, .y = b.y, .w = w, .h = h });
    if (d.owner == null and a.zeta.current != null) @import("../zeta/view.zig").draw(a, d, .{ .x = x0, .y = b.y, .w = w, .h = h });
    // What comes now stays where it is.
    a.p.text.slide = 0;
    defer a.p.text.slide = slide;
    a.drawBar(d, .{ .x = b.x + b.w - map_w - bar_w, .y = b.y, .w = map_w + bar_w, .h = b.h }, map_w, rows);
    const past = d.maxLeft(fit);
    a.addBarAt(.{ .of = .code_x }, a.lane(.{ .x = x0, .y = b.y + b.h - 1, .w = w, .h = 1 }), true, @as(f32, @floatFromInt(d.left)) + slide / a.p.text.cw, past, @as(f32, @floatFromInt(fit)) / @as(f32, @floatFromInt(fit + past)));
}

pub fn drawHint(a: *App, h: doc_mod.Hint, x0: i32, y: i32, at: isize, width: usize) void {
    const color = a.th.roles.get(.hint);
    var col = at;
    var i: usize = 0;
    while (i < h.text.len) {
        const c = term.decodeChar(h.text[i..]);
        const w: isize = c.width();
        if (w > 0 and col >= 0 and col + w <= width) {
            const x = x0 + @as(i32, @intCast(col));
            if (a.cell(x, y)) |q| q.* = .{ .cp = c.cp, .style = .{ .fg = color } };
            if (w == 2) if (a.cell(x + 1, y)) |q| {
                q.* = .{ .cp = 0, .style = .{ .fg = color } };
            };
        }
        col += w;
        i += c.len;
    }
}

/// Underline problems on a line and say what the worst one is after it.
pub fn drawDiags(a: *App, d: *const Doc, l: Line, x0: i32, y: i32, width: usize) bool {
    var bad: ?doc_mod.Diag = null;
    for (d.diags.items) |x| {
        if (x.lo > l.end) break;
        if (x.hi < l.start or (x.hi == l.start and x.lo < x.hi)) continue;
        // The message belongs to the line it starts on.
        if (x.lo >= l.start and x.level < 4 and (bad == null or x.level < bad.?.level)) bad = x;
        if (x.hi < l.p.from or x.lo > l.p.to) continue;
        const from = @max(x.lo, l.p.from);
        const c0 = l.see(textCol(d, l, from) + hintsUpTo(l, from));
        const c1 = @max(l.see(colIn(d, l, @min(x.hi, l.p.to))), c0 + 1);
        var c = @max(c0, 0);
        while (c < @min(c1, @as(isize, @intCast(width)))) : (c += 1) if (a.cell(x0 + @as(i32, @intCast(c)), y)) |q| {
            // Unused code fades, and needs no line unless that is a mistake.
            if (x.unused) q.style.fg = a.th.bg.mix(q.style.fg, 0.7);
            if (q.cp != 0 and !(x.unused and x.level > 2)) {
                if (q.cp == ' ') q.style.fg = a.th.fg;
                q.style.curl = intel.levelColor(a, x.level);
            }
        };
    }
    const x = bad orelse return false;
    const color = intel.levelColor(a, x.level);
    if (a.set.inline_errors == .off or (a.set.inline_errors == .errors and x.level > 1)) return false;
    if (!l.p.last) return true;
    const end = l.see(colIn(d, l, l.end) + hintsAt(l, l.end) + 5);
    if (end < 1 or end + 8 > width) return true;
    const first = x.text[0 .. std.mem.findScalar(u8, x.text, '\n') orelse x.text.len];
    const room: i32 = @intCast(@as(isize, @intCast(width)) - end - 1);
    const at = x0 + @as(i32, @intCast(end));
    const n = a.put(at, y, room, color, first);
    // On a patch in its colour, with some room at both ends.
    const r = a.px(.{ .x = at, .y = y, .w = n, .h = 1 });
    const side = @round(a.p.text.cw * 0.6);
    const back = a.th.marks[x.level - 1].back;
    a.shape(.under, .{ .x = r.x - side, .y = r.y, .w = r.w + 2 * side, .h = r.h }, @splat(0), if (a.th.glass) back.alpha(0.35) else a.th.bg.mix(back, 0.35));
    return true;
}
/// Columns of the hints up to and at `pos`.
fn hintsUpTo(l: Line, pos: usize) usize {
    var n: usize = 0;
    for (l.hints) |h| {
        if (h.pos > pos) break;
        n += h.width;
    }
    return n;
}
fn hintsAt(l: Line, pos: usize) usize {
    var n: usize = 0;
    for (l.hints) |h| if (h.pos == pos) {
        n += h.width;
    };
    return n;
}

/// Everything that is painted behind the code.
/// Mark the matches of what is looked for.
pub fn markFound(a: *App, d: *Doc, lines: []const Line, x0: i32, y0: i32, width: usize) !void {
    const k = 2 * a.u();
    const fi = &a.finder;
    const here = d.main();
    if (fi.fresh(d) and !fi.scanning()) {
        var i = fi.from(lines[0].p.from);
        while (i < fi.count()) : (i += 1) {
            const m = fi.nth(i);
            if (m.at > lines[lines.len - 1].p.to) break;
            if (m.at == here.lo() and m.at + m.size == here.hi()) continue;
            for (lines) |l| if (a.span(d, l, m.at, m.at + m.size, x0, y0, width)) |r| a.shape(.under, r, @splat(k), a.th.match);
        }
        return;
    }
    // Not known yet, or a cell of a notebook.
    for (lines) |l| {
        var p: usize = 0;
        while (try fi.q.find(l.text, p, true)) |m| {
            p = m.end;
            if (l.from + m.at == here.lo() and l.from + m.end == here.hi()) continue;
            if (a.span(d, l, l.from + m.at, l.from + m.end, x0, y0, width)) |r| a.shape(.under, r, @splat(k), a.th.match);
        }
    }
}

pub fn highlight(a: *App, d: *Doc, lines: []const Line, x0: i32, y0: i32, width: usize, home: usize) void {
    const k = a.u();
    const one = d.sels.items.len == 1 and d.main().empty();
    if (lines.len == 0) return;
    if (one and a.set.current_line and changes.openAt(a, d, home) == null and !std.meta.eql(a.th.line, a.th.bg)) {
        var y: ?[2]i32 = null;
        for (lines) |l| if (l.p.head == home) {
            // Taken out first: writing `y` would change what is read.
            const from = if (y) |v| v[0] else l.y;
            y = .{ from, l.y };
        };
        if (y) |v| {
            const r = a.px(.{ .x = a.p.code.x, .y = y0 + v[0], .w = a.p.gutter + @as(i32, @intCast(a.p.wide)), .h = v[1] - v[0] + 1 });
            a.shape(.under, .{ .x = r.x + k, .y = r.y, .w = r.w - k, .h = r.h }, @splat(3 * k), a.th.line);
        }
    }
    // What the card is about.
    if (a.intel.card) |c| if (c.doc == d.uid and c.view == a.p.slot and c.hi > c.lo) for (lines) |l| {
        if (a.span(d, l, c.lo, c.hi, x0, y0, width)) |r| a.shape(.under, r, @splat(2 * k), a.th.bg.mix(a.th.fg, 0.2));
    };
    const lo = lines[0].p.from;
    const hi = lines[lines.len - 1].p.to;

    if (a.p.find_open and a.finder.q.usable()) a.markFound(d, lines, x0, y0, width) catch {};
    // Where else the selected text appears.
    const m0 = d.main();
    const size = m0.hi() - m0.lo();
    var tmp: [100]u8 = undefined;
    if (marks.selected(a, d, &tmp)) |want| for (lines) |l| {
        var p: usize = 0;
        while (std.mem.findPos(u8, l.text, p, want)) |m| {
            p = m + size;
            if (l.from + m == m0.lo()) continue;
            if (a.span(d, l, l.from + m, l.from + m + size, x0, y0, width)) |r| a.shape(.under, r, @splat(2 * k), a.th.bg.mix(a.th.fg, 0.16));
        }
    };
    // A suggested name moves the rest of its line, and these would not follow.
    const still = one and a.follow.aim == null and !@import("../zeta/view.zig").showing(a, d);
    if (still and !a.p.find_open) for (intel.sameOf(a, d)) |x| {
        if (x[1] < lo or x[0] > hi) continue;
        for (lines) |l| if (a.span(d, l, x[0], x[1], x0, y0, width)) |r| a.shape(.under, r, @splat(2 * k), a.th.bg.mix(a.th.fg, 0.13));
    };
    if (still and a.set.brackets and a.focus == .code) if (d.brackets()) |pair| for (pair) |p| for (lines) |l| if (p >= l.p.from and p < l.p.to) {
        if (a.span(d, l, p, p + 1, x0, y0, width)) |r| a.shape(.under, r, @splat(2 * k), a.th.bg.mix(a.th.fg, 0.32));
    };
    for (d.sels.items, 0..) |s, si| {
        if (!s.empty() and s.hi() >= lo and s.lo() <= hi) a.selection(d, s, lines, x0, y0, width);
        // Only where typing goes is there a cursor.
        if (a.focus != .code or s.head < lo or s.head > hi) continue;
        for (lines) |l| {
            if (!l.p.has(s.head)) continue;
            const col = l.see(colIn(d, l, s.head));
            if (col < 0 or col >= width) break;
            const c = [2]i32{ x0 + @as(i32, @intCast(col)), y0 + l.y };
            if (si == d.primary) {
                a.cursor = c;
            } else {
                const r = a.px(.{ .x = if (a.in_grid) a.p.grid.across(c[0], c[1], true) else c[0], .y = c[1], .w = 1, .h = 1 });
                a.shape(.under, .{ .x = r.x, .y = r.y, .w = if (a.t.graphics) @max(k, 2) else r.w, .h = r.h }, @splat(0), a.th.cursor);
            }
            break;
        }
    }
}

/// Pixels covered by [s, e) on a piece of a line, if any are in view.
pub fn span(a: *App, d: *const Doc, l: Line, s: usize, e: usize, x0: i32, y0: i32, width: usize) ?Rect {
    const from = @max(s, l.p.from);
    const to = @min(e, l.p.to);
    if (to < from or s >= e) return null;
    const c0 = @max(l.see(textCol(d, l, from) + hintsUpTo(l, from)), 0);
    var c1 = l.see(colIn(d, l, to));
    // The mark for hidden text goes with what it stands for.
    if (l.p.fold) |f| if (e >= f.hi and s <= f.lo) {
        c1 = l.see(colIn(d, l, to) + hintsAt(l, to)) + folding.dots;
    };
    c1 = @min(c1, @as(isize, @intCast(width)));
    if (c1 <= c0) return null;
    // Part of a word that is written from right to left.
    if (a.in_grid) {
        const cells = a.p.grid.line(y0 + l.y);
        const first: usize = @intCast(@max(x0 + @as(i32, @intCast(c0)), 0));
        const n: usize = @intCast(c1 - c0);
        if (bidi.stretch(cells, first)) |r| if (first + n <= r[1]) return a.px(.{ .x = @intCast(r[0] + r[1] - first - n), .y = y0 + l.y, .w = @intCast(n), .h = 1 });
    }
    return a.px(.{ .x = x0 + @as(i32, @intCast(c0)), .y = y0 + l.y, .w = @intCast(c1 - c0), .h = 1 });
}

pub fn selection(a: *App, d: *const Doc, s: Sel, lines: []const Line, x0: i32, y0: i32, width: usize) void {
    const rects = a.frame.allocator().alloc(?Rect, lines.len) catch return;
    @memset(rects, null);
    for (lines, rects) |l, *out| {
        if (s.hi() < l.p.from or s.lo() > l.p.to) continue;
        var r = a.span(d, l, s.lo(), s.hi(), x0, y0, width);
        // Show that the line break is part of it.
        if (l.p.last and s.hi() > l.end) {
            const col = @max(l.see(colIn(d, l, l.end)), 0);
            if (col < width) {
                const tail = a.px(.{ .x = x0 + @as(i32, @intCast(col)), .y = y0 + l.y, .w = 1, .h = 1 });
                if (r) |*q| q.w = tail.x + tail.w * 0.6 - q.x else r = .{ .x = tail.x, .y = tail.y, .w = tail.w * 0.6, .h = tail.h };
            }
        }
        out.* = r;
    }
    const q = 3 * a.u();
    for (rects, 0..) |m, i| {
        const r = m orelse continue;
        // Round only the corners that no neighbour covers.
        a.shape(.under, r, .{
            if (near(rects, lines, i, -1, r.x + 1)) 0 else q,
            if (near(rects, lines, i, -1, r.right() - 1)) 0 else q,
            if (near(rects, lines, i, 1, r.right() - 1)) 0 else q,
            if (near(rects, lines, i, 1, r.x + 1)) 0 else q,
        }, a.th.selection);
    }
}
/// Something is selected at `x` one row above or below piece `i`.
fn near(rects: []const ?Rect, lines: []const Line, i: usize, by: i32, x: f32) bool {
    const y = lines[i].y + by;
    var j = i;
    while (true) {
        if (lines[j].y == y) if (rects[j]) |r| if (x >= r.x and x <= r.right()) return true;
        if (by < 0) {
            if (j == 0 or lines[j].y < y) return false;
            j -= 1;
        } else {
            j += 1;
            if (j >= lines.len or lines[j].y > y) return false;
        }
    }
}

pub fn drawBar(a: *App, d: *Doc, b: Box, map_w: i32, lines: usize) void {
    const k = a.u();
    const r = a.px(b);
    const rows: f32 = @floatFromInt(b.h);
    const total: f32 = @floatFromInt(folding.count(d));
    const max: f32 = @floatFromInt(@max(a.maxTop(d), 1));
    const top: f32 = @floatFromInt(folding.before(d, d.top));
    const at = @min(top / max, 1);
    if (map_w > 0) {
        const m: Rect = .{ .x = r.x + a.p.text.cw * 0.5, .y = r.y, .w = @as(f32, @floatFromInt(map_w - 1)) * a.p.text.cw, .h = r.h };
        a.p.map = m;
        a.p.map_pitch = if (a.p.text.cw >= 14) 5 else 3;
        const fit = @floor(m.h / a.p.map_pitch);
        a.p.map_first = if (total <= fit) 0 else @intFromFloat(@round((total - fit + rows / 2) * at));
        const y = m.y + (top - @as(f32, @floatFromInt(a.p.map_first))) * a.p.map_pitch;
        const on = a.hovered(.map) or a.drag == .map;
        if (total > rows) a.shape(.thumb, .{ .x = m.x - k, .y = y, .w = m.w + 2 * k, .h = @min(rows * a.p.map_pitch, m.y + m.h - y) }, @splat(2 * k), a.th.bg.mix(a.th.fg, if (on) 0.2 else 0.12));
        a.hit(.{ .x = b.x, .y = b.y, .w = map_w, .h = b.h }, .map);
    }
    if (d.owner == null) marks.draw(a, d, lines);
}

/// The minimap is its own image, repainted when typing pauses.
pub fn drawMap(a: *App) !void {
    a.p.map_late = false;
    const r = a.p.map orelse {
        if (a.p.map_shown) try a.t.removeImage(map_image + a.p.slot);
        a.p.map_shown = false;
        a.p.map_hash = 0;
        return;
    };
    const d = a.doc().?;
    var h: std.hash.Wyhash = .init(0);
    for ([_]u64{ @intFromPtr(d), d.version, a.p.map_first, folding.count(d), @intFromFloat(r.x), @intFromFloat(r.w), @intFromFloat(r.h) }) |v| h.update(std.mem.asBytes(&v));
    const hash = h.final();
    if (hash == a.p.map_hash and !a.force) return;
    const typing = a.focus == .code and a.p.map_shown and a.drag == .none and a.t.now() - a.last_input < 35;
    if (typing and !a.force) {
        a.p.map_late = true;
        return;
    }
    a.p.map_hash = hash;
    a.p.map_shown = true;
    try a.paint.reset(@intFromFloat(r.w), @intFromFloat(r.h));
    const pitch: usize = @intFromFloat(a.p.map_pitch);
    const wide: usize = if (a.t.cw >= 14) 2 else 1;
    const cols = a.paint.w / wide;
    var state = d.stateAt(folding.lineAt(d, a.p.map_first));
    var buf: [doc_mod.lex_limit]u8 = undefined;
    var kinds: [doc_mod.lex_limit]syntax.Kind = undefined;
    const n = @min(a.paint.h / pitch, folding.count(d) -| a.p.map_first);
    const solid = d.folds.items.len == 0;
    for (0..n) |i| {
        const line = if (solid) a.p.map_first + i else folding.lineAt(d, a.p.map_first + i);
        if (!solid) state = d.stateAt(line);
        const s = d.lineHead(line, &buf);
        if (s.len < buf.len) state = syntax.line(d.lang, state, s, &kinds) else @memset(&kinds, .text);
        var col: usize = 0;
        for (s, 0..) |c, j| {
            if (col >= cols) break;
            if (c & 0xc0 == 0x80) continue;
            if (c > ' ') {
                const color = a.th.kinds[@backingInt(kinds[j])].alpha(if (c == '.' or c == ',' or c == '-' or c == '_') 0.3 else 0.62);
                for (0..pitch - 1 - (pitch - 1) / 3) |y| @memset(a.paint.px[(i * pitch + y) * a.paint.w + col * wide ..][0..wide], color);
            }
            col += if (c == '\t') d.indent - col % d.indent else 1;
        }
    }
    try a.t.image(map_image + a.p.slot, -44, @round(r.x), r.y, &a.paint);
}
