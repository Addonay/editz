//! Code in a size or font of its own, drawn as one picture per line.
const std = @import("std");
const term = @import("../screen/term.zig");
const gui = @import("../screen/gui.zig");
const gfx = @import("../screen/gfx.zig");

const App = @import("ui.zig").App;
const Box = @import("ui.zig").Box;

/// The font size for code when it is not the terminal's text.
pub fn codeSize(a: *App) ?f32 {
    const own = a.store.texts.get(.code_font).len > 0;
    if (!a.t.graphics or !a.t.files or (a.set.code_size == 0 and !own) or !a.g.ready(a)) return null;
    const wide = a.g.width(.code, 100, "0") / 100;
    if (wide <= 0) return null;
    return if (a.set.code_size > 0) @floatFromInt(std.math.clamp(a.set.code_size, 6, 72)) else a.t.cw / wide;
}

/// Send what is drawn next to the code's grid, if it has one.
pub fn openGrid(a: *App, body: Box) void {
    const size = a.codeSize() orelse return;
    const area = a.px(body);
    const cw = @max(@round(a.g.width(.code, size, "0")), 3);
    const ch = if (a.set.code_size > 0) @max(@round(size * a.set.lineHeight()), 6) else a.t.ch;
    const g = &a.p.grid;
    g.cols = @intFromFloat(@max(@floor(area.w / cw), 1));
    g.rows = @intFromFloat(@max(@floor(area.h / ch), 1));
    g.size = size;
    g.cells.clearRetainingCapacity();
    g.cells.appendNTimes(a.gpa, .{}, @intCast(g.cols * g.rows)) catch return;
    a.p.text = .{ .x = area.x, .y = area.y, .cw = cw, .ch = ch };
    a.p.code = .{ .x = 0, .y = 0, .w = g.cols, .h = g.rows };
    a.in_grid = true;
    a.outside = a.cursor;
    a.cursor = null;
}
pub fn closeGrid(a: *App) void {
    if (!a.in_grid) return;
    // A field in the sidebar keeps the cursor.
    defer if (a.outside) |c| {
        a.cursor = c;
    };
    // The terminal's own cursor only fits its own cells.
    if (a.cursor) |c| {
        a.cursor = null;
        const r = a.px(.{ .x = c[0], .y = c[1], .w = 1, .h = 1 });
        const k = a.u();
        const on = !a.set.blink or @mod(@divFloor(a.t.now() - a.last_input, 530), 2) == 0;
        if (on) switch (a.set.cursor) {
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
    const on = a.p.text.x != 0 or a.p.text.y != 0 or a.p.text.cw != a.t.cw or a.p.text.ch != a.t.ch;
    const rows: usize = if (on and a.doc() != null) @intCast(g.rows) else 0;
    if (a.force or g.at[0] != a.p.text.x or g.at[1] != a.p.text.y) {
        for (g.shown.items, 0..) |id, y| if (id != 0) try a.t.unplace(id, @intCast(y + 1));
        g.shown.clearRetainingCapacity();
        g.at = .{ a.p.text.x, a.p.text.y };
    }
    while (g.shown.items.len > rows) {
        const id = g.shown.pop().?;
        if (id != 0) try a.t.unplace(id, @intCast(g.shown.items.len + 1));
    }
    while (g.shown.items.len < rows) try g.shown.append(a.gpa, 0);
    for (0..rows) |y| {
        const cells = g.cells.items[y * @as(usize, @intCast(g.cols)) ..][0..@intCast(g.cols)];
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
        if (g.shown.items[y] == id) continue;
        if (g.shown.items[y] != 0) try a.t.unplace(g.shown.items[y], @intCast(y + 1));
        if (id != 0) try a.t.place(id, @intCast(y + 1), -20, a.p.text.x, a.p.text.y + @as(f32, @floatFromInt(y)) * a.p.text.ch);
        g.shown.items[y] = id;
    }
    // Keep a few screens' worth, for scrolling back.
    if (g.strips.count() > @max(4 * rows, 8)) {
        var gone: std.ArrayList(u64) = .empty;
        var it = g.strips.iterator();
        while (it.next()) |e| if (e.value_ptr.frame + 60 < g.frame or rows == 0) try gone.append(a.frame.allocator(), e.key_ptr.*);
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
    const face = a.g.faces.getPtr(.code);
    const slanted = a.g.faces.getPtr(.italic);
    const line = face.baseline(g.size, m.ch);
    const thick = @max(@round(g.size / 14), 1);
    a.paintRuns(cells, face, slanted, line);
    for (cells, 0..) |c, i| {
        const x = @as(f32, @floatFromInt(i)) * m.cw;
        if (c.style.curl) |ink| {
            var p: f32 = 0;
            while (p < m.cw) : (p += 1) {
                const y = @min(line + thick * 2 + @sin((x + p) * std.math.tau / @max(g.size * 0.42, 4)) * thick, m.ch - thick);
                g.paint.shape(.{ .rect = .{ .x = x + p, .y = y, .w = 1, .h = thick }, .color = ink }, 0, 0);
            }
        }
        if (c.style.underline) g.paint.shape(.{ .rect = .{ .x = x, .y = @min(line + thick * 2, m.ch - thick), .w = m.cw, .h = thick }, .color = c.style.fg }, 0, 0);
        if (c.cp == 0 or c.cp == ' ') continue;
        if (!plain(c)) {
            const f = if (c.style.italic and slanted.fonts.items.len > 0) slanted else face;
            var buf: [8]u8 = undefined;
            var n: usize = std.unicode.utf8Encode(c.cp, &buf) catch continue;
            const cells_wide: f32 = @floatFromInt(@max(term.charWidth(c.cp), 1));
            const pad = (cells_wide * m.cw - f.width(g.size, buf[0..n])) / 2;
            if (c.mark != 0) n += std.unicode.utf8Encode(c.mark, buf[n..]) catch 0;
            _ = f.draw(&g.paint, g.size, x + pad, line, c.style.fg, buf[0..n], gui.everywhere);
            if (c.style.bold) _ = f.draw(&g.paint, g.size, x + pad + 0.5, line, c.style.fg, buf[0..n], gui.everywhere);
        }
        if (c.style.strike) g.paint.shape(.{ .rect = .{ .x = x, .y = line - @round(g.size * 0.28), .w = m.cw, .h = thick }, .color = c.style.fg }, 0, 0);
    }
}

/// One cell, one character: what ligatures can be made of.
fn plain(c: term.Cell) bool {
    return c.cp != 0 and c.mark == 0 and term.charWidth(c.cp) == 1;
}
/// Draw the plain cells, those beside each other in one go.
pub fn paintRuns(a: *App, cells: []const term.Cell, face: *gfx.Face, slanted: *gfx.Face, line: f32) void {
    const g = &a.p.grid;
    const cw = a.p.text.cw;
    var glyphs: [gfx.Face.run_max]u16 = undefined;
    var i: usize = 0;
    while (i < cells.len) {
        if (!plain(cells[i])) {
            i += 1;
            continue;
        }
        const first = i;
        const italic = cells[i].style.italic;
        const f = if (italic and slanted.fonts.items.len > 0) slanted else face;
        const font, _ = f.glyphOf(cells[i].cp);
        while (i < cells.len and i - first < glyphs.len) : (i += 1) {
            const c = cells[i];
            if (!plain(c) or c.style.italic != italic) break;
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
                x = @as(f32, @floatFromInt(first + q.at)) * cw + (cw - own) / 2;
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
pub fn zoom(a: *App, by: i32) void {
    if (!a.t.files) return a.say(false, "This terminal cannot show code in another size", .{});
    if (by == 0) a.set.code_size = 0 else {
        const wide = if (a.g.ready(a)) a.g.width(.code, 100, "0") / 100 else 0.5;
        const now: i32 = if (a.set.code_size > 0) a.set.code_size else @intFromFloat(@round(a.t.cw / @max(wide, 0.2)));
        a.set.code_size = std.math.clamp(now + by, 6, 72);
    }
}
