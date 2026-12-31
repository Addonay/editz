//! Code in a size or font of its own, drawn as one picture per line.
const std = @import("std");
const term = @import("../screen/term.zig");
const bidi = @import("../text/bidi.zig");
const others = @import("../screen/others.zig");
const gui = @import("../screen/gui.zig");
const gfx = @import("../screen/gfx.zig");
const canvas = @import("../screen/canvas.zig");

const everywhere = @import("../screen/canvas.zig").everywhere;
const Doc = @import("../text/doc.zig").Doc;
const bars = @import("bars.zig");

const App = @import("ui.zig").App;
const Box = @import("ui.zig").Box;

/// The font size of code, which has cells of its own.
pub fn codeSize(a: *App) ?f32 {
    if (!a.g.ready(a) or a.g.width(.code, 100, "0") <= 0) return null;
    const points: i32 = if (a.set.code_size > 0) std.math.clamp(a.set.code_size, 6, 72) else auto_size;
    return @as(f32, @floatFromInt(points)) * a.t.scale;
}

const auto_size = 18;

/// Send what is drawn next to the code's grid, if it has one.
pub fn openGrid(a: *App, body: Box, d: *const Doc) void {
    const size = a.codeSize() orelse return;
    const area = a.px(body);
    const cw = @max(@round(a.g.width(.code, size, "0")), 3);
    const ch = @max(@round(size * a.set.lineHeight()), 6);
    const g = &a.p.grid;
    g.cols = @intFromFloat(@max(@floor(area.w / cw), 1));
    g.rows = @intFromFloat(@max(@floor(area.h / ch), 1));
    // Code can stop between two rows, and goes on to the end of the view.
    const slides = d.view == .text or d.view == .table;
    if (!slides or d.reveal != .no or !bars.still(a, d)) a.p.slip = 0;
    a.p.slip = @min(a.p.slip, ch - 1);
    const slip = @round(a.p.slip);
    a.p.extra = if (slides) @as(i32, @intFromFloat(@ceil((area.h + slip) / ch))) - g.rows else 0;
    g.rows += a.p.extra;
    const cols = g.cols;
    // What is moved sideways goes on behind the edge.
    g.cols += if (d.view == .table) @import("../preview/table.zig").widest + 4 else 1;
    g.split = 0;
    g.size = size;
    g.cells.clearRetainingCapacity();
    g.cells.appendNTimes(a.gpa, .{}, @intCast(g.cols * g.rows)) catch return;
    a.p.text = .{ .x = area.x, .y = if (d.view == .table) area.y else area.y - slip, .cw = cw, .ch = ch, .drop = if (d.view == .table) slip else 0 };
    a.bounds = a.toEdge(body);
    a.p.seen = a.bounds;
    a.p.code = .{ .x = 0, .y = 0, .w = cols, .h = g.rows };
    a.in_grid = true;
    g.open = true;
    a.outside = a.cursor;
    a.cursor = null;
}
pub fn closeGrid(a: *App) void {
    if (!a.in_grid) return;
    defer a.bounds = everywhere;
    // A field in the sidebar keeps the cursor.
    defer if (a.outside) |c| {
        a.cursor = c;
    };
    // The window's own cursor only fits its own cells.
    if (a.cursor) |c| {
        a.cursor = null;
        const m = a.p.text;
        const hidden = c[0] >= m.from and m.slide > 0 and m.at(c[0]) < m.x + @as(f32, @floatFromInt(m.from)) * m.cw - 1;
        const r = a.px(.{ .x = a.p.grid.across(c[0], c[1], a.set.cursor == .bar), .y = c[1], .w = 1, .h = 1 });
        const k = a.u();
        a.t.caret = r;
        const on = !a.set.blink or @mod(@divFloor(a.t.now() - a.last_input, 530), 2) == 0;
        if (on and !hidden) switch (a.set.cursor) {
            .bar => a.shape(.guides, .{ .x = r.x, .y = r.y + 1, .w = @max(k, 2), .h = r.h - 2 }, @splat(1), a.th.cursor),
            .underline => a.shape(.guides, .{ .x = r.x, .y = r.bottom() - @max(k, 2) - 1, .w = r.w, .h = @max(k, 2) }, @splat(1), a.th.cursor),
            .block => {
                a.shape(.guides, r, @splat(1), a.th.cursor);
                if (a.cell(c[0], c[1])) |q| q.style.fg = a.th.bg;
            },
        };
    }
    a.in_grid = false;
    a.p.grid.frame += 1;
}

pub fn flushGrid(a: *App) !void {
    const g = &a.p.grid;
    const m = a.p.text;
    const moved: [4]f32 = .{ @floatFromInt(g.split), m.slide, m.drop, m.edge };
    const rows: usize = if (g.open and (a.p.slot >= @import("panes.zig").shells or a.doc() != null)) @intCast(g.rows) else 0;
    // Lines that are shown already keep to the part of the window that there
    // was for them, so another one is a reason to place them anew.
    if (a.force or g.at[0] != a.p.text.x or g.at[1] != a.p.text.y or !std.meta.eql(g.within, a.p.seen) or !std.meta.eql(g.moved, moved)) {
        for (g.shown.items, 0..) |id, y| if (id != 0) try a.t.unplace(id, @intCast(y + 1));
        g.moved = moved;
        g.shown.clearRetainingCapacity();
        g.at = .{ a.p.text.x, a.p.text.y };
        g.within = a.p.seen;
    }
    while (g.shown.items.len > 2 * rows) {
        const id = g.shown.pop().?;
        if (id != 0) try a.t.unplace(id, @intCast(g.shown.items.len + 1));
    }
    while (g.shown.items.len < 2 * rows) try g.shown.append(a.gpa, 0);
    const split: usize = @intCast(g.split);
    for (0..2 * rows) |i| {
        const y = i / 2;
        const row = g.cells.items[y * @as(usize, @intCast(g.cols)) ..][0..@intCast(g.cols)];
        const cells = if (i % 2 == 0) row[0..split] else row[split..];
        var n = cells.len;
        while (n > 0 and cells[n - 1].cp == ' ' and cells[n - 1].style.curl == null) n -= 1;
        var id: u32 = 0;
        if (n > 0) {
            var h: std.hash.Wyhash = .init(3);
            h.update(std.mem.asBytes(&[_]f32{ g.size, a.p.text.cw, a.p.text.ch }));
            h.update(std.mem.asBytes(&a.g.version));
            h.update(&.{@intFromBool(a.set.ligatures)});
            for (cells[0..n]) |c| {
                h.update(std.mem.asBytes(&[_]u32{ c.cp, c.mark }));
                h.update(&.{ c.style.fg.r, c.style.fg.g, c.style.fg.b, @intFromBool(c.style.bold), @intFromBool(c.style.italic), @intFromBool(c.style.strike), @intFromBool(c.style.underline) });
                if (c.style.curl) |q| h.update(&.{ 1, q.r, q.g, q.b }) else h.update(&.{0});
            }
            const e = try g.strips.getOrPut(a.gpa, h.final());
            if (!e.found_existing) {
                errdefer _ = g.strips.removeByPtr(e.key_ptr);
                a.last_strip += 1;
                e.value_ptr.* = .{ .id = a.last_strip, .frame = g.frame };
                try a.paintStrip(cells[0..n]);
                try a.t.upload(a.last_strip, &g.paint);
            }
            e.value_ptr.frame = g.frame;
            id = e.value_ptr.id;
        }
        if (g.shown.items[i] == id) continue;
        if (g.shown.items[i] != 0) try a.t.unplace(g.shown.items[i], @intCast(i + 1));
        if (id != 0) {
            var x = m.x;
            var clip = a.p.seen;
            if (i % 2 == 1 and split > 0) {
                const left = m.x + @as(f32, @floatFromInt(split)) * m.cw;
                x = left - m.slide;
                clip.w = @min(clip.right(), if (m.slide > 0) m.edge else clip.right()) - left;
                clip.x = left;
            }
            var top = m.y + @as(f32, @floatFromInt(y)) * m.ch;
            if (m.drop > 0 and y > 0) {
                top -= m.drop;
                clip.h = clip.bottom() - (m.y + m.ch);
                clip.y = m.y + m.ch;
            }
            if (clip.w > 0 and clip.h > 0) try a.t.place(id, @intCast(i + 1), -20, x, top, clip);
        }
        g.shown.items[i] = id;
    }
    // Keep a few screens' worth, for scrolling back.
    if (g.strips.count() > @max(6 * rows, 8)) {
        var gone: std.ArrayList(u64) = .empty;
        var it = g.strips.iterator();
        while (it.next()) |e| if (e.value_ptr.frame + 20 < g.frame or rows == 0) try gone.append(a.frame.allocator(), e.key_ptr.*);
        for (gone.items) |k| {
            try a.t.removeImage(g.strips.get(k).?.id);
            _ = g.strips.remove(k);
        }
    }
}

pub fn paintStrip(a: *App, cells: []const term.Cell) !void {
    const g = &a.p.grid;
    const m = a.p.text;
    try g.paint.reset(@intFromFloat(@as(f32, @floatFromInt(cells.len)) * m.cw + m.cw / 2), @intFromFloat(m.ch));
    // Where each cell shows, and whether other fonts draw it.
    const al = a.frame.allocator();
    const seen = try al.alloc(usize, cells.len);
    const foreign = try al.alloc(bool, cells.len);
    const face = a.g.faces.getPtr(g.faces[0]);
    const slanted = a.g.faces.getPtr(g.faces[1]);
    const line = face.baseline(g.size, m.ch);
    const thick = @max(@round(g.size / 14), 1);
    var any = false;
    for (cells, seen, foreign, 0..) |c, *at, *other, i| {
        at.* = if (c.cp < 0x300 and c.cp != ' ' and c.cp != '.' and c.cp != '-') i else bidi.seen(cells, i);
        const f = if (c.style.italic and slanted.fonts.items.len > 0) slanted else face;
        other.* = if (f.others) |o| o.wants(f, c) else false;
        any = any or other.*;
    }
    if (any) paintOthers(a, cells, seen, foreign, line);
    a.paintRuns(cells, seen, foreign, face, slanted, line);
    for (cells, 0..) |c, i| {
        const x = @as(f32, @floatFromInt(seen[i])) * m.cw;
        if (c.style.curl) |ink| {
            wave(&g.paint, x, m.cw, line, g.size, ink);
        }
        if (c.style.underline) g.paint.shape(.{ .rect = .{ .x = x, .y = @min(line + thick * 2, m.ch - thick), .w = m.cw, .h = thick }, .color = c.style.fg }, 0, 0);
        if (c.cp == 0 or c.cp == ' ') continue;
        if (!plain(c) and !foreign[i]) {
            const f = if (c.style.italic and slanted.fonts.items.len > 0) slanted else face;
            var buf: [8]u8 = undefined;
            const s = term.textOf(c, &buf);
            if (s.len == 0) continue;
            const cells_wide: f32 = if (i + 1 < cells.len and cells[i + 1].cp == 0) 2 else @floatFromInt(@max(term.charWidth(c.cp), 1));
            const pad = (cells_wide * m.cw - f.width(g.size, s[0..term.decodeOne(s).len])) / 2;
            _ = f.draw(&g.paint, g.size, x + pad, line, c.style.fg, s, gui.everywhere);
            if (c.style.bold) _ = f.draw(&g.paint, g.size, x + pad + 0.5, line, c.style.fg, s, gui.everywhere);
        }
        if (c.style.strike) g.paint.shape(.{ .rect = .{ .x = x, .y = line - @round(g.size * 0.28), .w = m.cw, .h = thick }, .color = c.style.fg }, 0, 0);
    }
}

/// A thin smooth wave below the letters, like the one in Zed: nine times as
/// long as it is thick.
fn wave(c: *canvas.Canvas, x: f32, w: f32, line: f32, size: f32, ink: canvas.Color) void {
    const thick = @max(@round(size / 24), 1);
    const high = thick * 0.8;
    const step = std.math.tau / (thick * 9);
    const mid = @min(@round(line + size * 0.13) + thick * 1.5, @as(f32, @floatFromInt(c.h)) - high - thick);
    var px = @max(@round(x), 0);
    while (px < @min(@round(x + w), @as(f32, @floatFromInt(c.w)))) : (px += 1) {
        const at = (px + 0.5) * step;
        const y = mid + @sin(at) * high;
        // How far the row is from the curve, not just from its height here.
        const slope = @cos(at) * high * step;
        const lean = @sqrt(1 + slope * slope);
        var py = @max(@floor(y - 2 * thick), 0);
        while (py < @min(@ceil(y + 2 * thick), @as(f32, @floatFromInt(c.h)))) : (py += 1) {
            const cov = std.math.clamp(thick / 2 + 0.5 - @abs(py + 0.5 - y) / lean, 0, 1);
            if (cov > 0) canvas.Canvas.blend(&c.px[@as(usize, @intFromFloat(py)) * c.w + @as(usize, @intFromFloat(px))], ink, cov);
        }
    }
}

/// Whether nothing shows at a place. Blanks stay among their neighbours.
fn blankAt(cells: []const term.Cell, seen: []const usize, x: usize) bool {
    for (cells, seen) |c, at| if (at == x) return c.cp == ' ';
    return true;
}
/// Draw the characters that need other fonts.
pub fn paintOthers(a: *App, cells: []const term.Cell, seen: []const usize, foreign: []const bool, line: f32) void {
    const g = &a.p.grid;
    const o = a.g.others orelse return;
    const cw = a.p.text.cw;
    const al = a.frame.allocator();
    var i: usize = 0;
    while (i < cells.len) {
        if (!foreign[i]) {
            i += 1;
            continue;
        }
        const first = i;
        const cp = cells[i].cp;
        var s: std.ArrayList(u8) = .empty;
        // The cell of each byte.
        var from: std.ArrayList(u32) = .empty;
        const word = others.joins(cp);
        while (i < cells.len and foreign[i]) {
            const c = cells[i];
            if (i > first and (!word or !others.joins(c.cp) or bidi.rtl(c.cp) != bidi.rtl(cp) or bidi.digit(c.cp) != bidi.digit(cp) or o.pick(c.cp, false) != o.pick(cp, false))) break;
            var buf: [8]u8 = undefined;
            const t = term.textOf(c, &buf);
            s.appendSlice(al, t) catch return;
            from.appendNTimes(al, @intCast(i), t.len) catch return;
            i += 1;
        }
        // The other half of a wide one.
        if (i < cells.len and cells[i].cp == 0) i += 1;
        const r = o.shape(s.items) orelse continue;
        if (r.w <= 0) continue;
        const own = @as(f32, @floatFromInt(i - first)) * cw;
        // A blank on each side can give a quarter of itself.
        const lo = @min(seen[first], seen[i - 1]);
        const hi = lo + (i - first);
        const spare = lo > 0 and blankAt(cells, seen, lo - 1) and (hi >= cells.len or blankAt(cells, seen, hi));
        const room = if (spare) own + cw / 2 else own;
        // Letters of any width have to do with the cells there are.
        const size = g.size * @min(room / (r.w * g.size), @as(f32, if (word) 1.15 else 1));
        const x = @as(f32, @floatFromInt(lo)) * cw + (own - r.w * size) / 2;
        for (r.glyphs) |q| {
            const style = cells[from.items[@min(q.at, from.items.len - 1)]].style;
            o.one(&g.paint, r, q, size, x, line, style.fg, gui.everywhere);
            if (style.bold and r.font != 0) o.one(&g.paint, r, q, size, x + 0.5, line, style.fg, gui.everywhere);
        }
    }
}

/// One cell, one character: what ligatures can be made of.
fn plain(c: term.Cell) bool {
    return c.cp != 0 and c.mark == 0 and term.charWidth(c.cp) == 1;
}
/// Draw the plain cells, those beside each other in one go.
pub fn paintRuns(a: *App, cells: []const term.Cell, seen: []const usize, foreign: []const bool, face: *gfx.Face, slanted: *gfx.Face, line: f32) void {
    const g = &a.p.grid;
    const cw = a.p.text.cw;
    var glyphs: [gfx.Face.run_max]u16 = undefined;
    var i: usize = 0;
    while (i < cells.len) {
        if (!plain(cells[i]) or foreign[i]) {
            i += 1;
            continue;
        }
        const first = i;
        const italic = cells[i].style.italic;
        const f = if (italic and slanted.fonts.items.len > 0) slanted else face;
        const font, _ = f.glyphOf(cells[i].cp);
        while (i < cells.len and i - first < glyphs.len) : (i += 1) {
            const c = cells[i];
            if (!plain(c) or foreign[i] or c.style.italic != italic) break;
            if (i > first and seen[i] != seen[i - 1] + 1) break;
            // A block cursor shows the character that it is on.
            if (i > first and (a.under(c) or a.under(cells[i - 1]))) break;
            const from, const glyph = f.glyphOf(c.cp);
            if (from != font) break;
            glyphs[i - first] = @truncate(glyph);
        }
        var last: ?u16 = null;
        var x: f32 = 0;
        for (f.shaped(font, glyphs[0 .. i - first])) |q| {
            const c = cells[first + q.at];
            const step = f.fonts.items[font].advance(q.glyph) * g.size;
            if (last != q.at) {
                const own = f.fonts.items[font].advance(glyphs[q.at]) * g.size;
                x = @as(f32, @floatFromInt(seen[first + q.at])) * cw + (cw - own) / 2;
            }
            last = q.at;
            defer x += step;
            if (c.cp == ' ') continue;
            f.one(&g.paint, font, q.glyph, g.size, x, line, c.style.fg, gui.everywhere);
            if (c.style.bold) f.one(&g.paint, font, q.glyph, g.size, x + 0.5, line, c.style.fg, gui.everywhere);
        }
    }
}
/// Whether the block cursor is on this cell.
pub fn under(a: *const App, c: term.Cell) bool {
    return a.set.cursor == .block and std.meta.eql(c.style.fg, a.th.bg);
}

/// Change the size of code by a pixel, or back to automatic.
/// The whole window: menus, sidebar and code.
pub fn zoomAll(a: *App, by: i32) void {
    a.zoom(by);
    a.set.ui_size = if (by == 0) 0 else std.math.clamp((if (a.set.ui_size > 0) a.set.ui_size else 14) + by, 9, 48);
}
pub fn zoom(a: *App, by: i32) void {
    if (by == 0) a.set.code_size = 0 else {
        const now: i32 = if (a.set.code_size > 0) a.set.code_size else auto_size;
        a.set.code_size = std.math.clamp(now + by, 6, 72);
    }
}
