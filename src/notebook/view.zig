//! Drawing notebooks, and their pictures.
const std = @import("std");
const ui = @import("../ui/ui.zig");
const doc_mod = @import("../text/doc.zig");
const term = @import("../screen/term.zig");
const pages = @import("../preview/page.zig");
const pictures = @import("../preview/pictures.zig");
const canvas = @import("../screen/canvas.zig");
const gui = @import("../screen/gui.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Box = ui.Box;

const of = @import("format.zig").of;
const startKernel = @import("kernel.zig").startKernel;
const Act = @import("notebook.zig").Act;
const Cell = @import("notebook.zig").Cell;
const edited = @import("notebook.zig").edited;
const gone = @import("notebook.zig").gone;
const itemRows = @import("outputs.zig").itemRows;
const itemsFor = @import("outputs.zig").itemsFor;
const pictureSize = @import("outputs.zig").pictureSize;

pub const Placed = struct { id: u32, x: f32, y: f32, cols: u32, rows: u32, sy: u32, sh: u32, sw: u32, sx: u32 = 0, copy: u32 = 1 };
pub const View = struct { shown: std.ArrayList(Placed) = .empty, next: std.ArrayList(Placed) = .empty };

pub fn draw(a: *App, d: *Doc, b: Box) void {
    const f = a.th;
    const k = a.u();
    const al = a.frame.allocator();
    const n = of(a, d) catch return;
    a.hit(b, .{ .note = .nothing });
    if (n.broken) |why| {
        _ = a.put(b.x + 3, b.y + 1, b.w - 4, f.warn, why);
        _ = a.put(b.x + 3, b.y + 2, b.w - 4, f.dim, "“Show as text” in the command list opens the file itself");
        return;
    }
    if (n.python and !n.begun and n.kernel == null) {
        // Ready by the time the first cell is run.
        n.begun = true;
        _ = startKernel(a, d, n) catch |e| a.say(true, "Cannot start Python: {s}", .{@errorName(e)});
    }
    // Buttons.
    var x = b.x + 2;
    var busy = false;
    for (n.cells.items) |c| if (c.state != .idle) {
        busy = true;
    };
    const Button = struct { act: Act, sym: gui.Sym, plain: []const u8, title: []const u8 };
    const buttons = [_]Button{
        if (busy) .{ .act = .interrupt, .sym = .stop, .plain = "■", .title = "Stop" } else .{ .act = .run_all, .sym = .play_all, .plain = "▶", .title = "Run all" },
        .{ .act = .restart, .sym = .restart, .plain = "↻", .title = "Restart" },
        .{ .act = .clear, .sym = .broom, .plain = "∅", .title = "Clear outputs" },
        .{ .act = .add_code, .sym = .plus, .plain = "+", .title = "Code" },
        .{ .act = .add_text, .sym = .plus, .plain = "+", .title = "Text" },
    };
    for (buttons) |q| {
        const wide = term.width(q.title) + 5;
        const at: Box = .{ .x = x, .y = b.y, .w = wide, .h = 1 };
        if (x + wide > b.x + b.w) break;
        const over = a.hovered(.{ .note = q.act });
        a.shape(.under, a.px(at).inset(1), @splat(3 * k), f.bg.mix(f.fg, if (over) 0.18 else 0.07));
        const ink = if (q.act == .interrupt) f.failure else if (q.act == .run_all) f.good else if (over) f.fg else f.dim;
        a.sym(.under, x + 1, b.y, q.sym, ink, q.plain);
        _ = a.put(x + 4, b.y, wide, if (over) f.fg else f.dim, q.title);
        a.hit(at, .{ .note = q.act });
        x += wide + 1;
    }
    const state, const light = if (n.kernel) |q| switch (q.state) {
        .starting => .{ "starting Python", f.warn },
        .running => if (busy) .{ a.print("{s}, running", .{n.kernel_name}), f.warn } else .{ n.kernel_name, f.good },
        else => .{ "Python stopped", f.failure },
    } else if (n.python) .{ "Python not started", f.faint } else .{ "read and edit only", f.faint };
    const sw = term.width(state);
    if (x + sw + 5 < b.x + b.w) {
        a.sym(.under, b.x + b.w - sw - 5, b.y, .dot, light, "●");
        _ = a.put(b.x + b.w - sw - 2, b.y, sw, f.dim, state);
    }

    const body: Box = .{ .x = b.x, .y = b.y + 2, .w = b.w, .h = b.h - 2 };
    if (body.h < 1 or body.w < 20) return;
    const left: i32 = 9;
    const w = body.w - left - 3;
    const room = @as(f32, @floatFromInt(w - 2)) * a.p.text.cw;
    const h: usize = @intCast(body.h);

    // Heights first, then where to look.
    const Place = struct { top: usize, source: usize, out: usize, md: []const pages.Row };
    const places = al.alloc(Place, n.cells.items.len) catch return;
    var at: usize = 0;
    for (n.cells.items, places, 0..) |c, *p, i| {
        const rendered = c.kind == .markdown and !(n.editing and i == n.sel) and c.doc.buf.len() > 0;
        const md: []const pages.Row = if (rendered) pages.lay(al, pages.markdown(al, c.text(al) catch "") catch &.{}, w - 2) catch &.{} else &.{};
        var out: usize = 0;
        for (itemsFor(a, c, w - 3)) |it| out += itemRows(a, c, it, room);
        out += @intFromBool(out > 0);
        p.* = .{ .top = at, .source = if (rendered) md.len else c.lines(), .out = out, .md = md };
        at += p.source + out + 1;
    }
    const total = at;
    if (n.sel < places.len) {
        const p = places[n.sel];
        const c = n.cells.items[n.sel];
        if (n.editing and c.doc.reveal != .no) {
            const line = p.top + c.doc.buf.lineOf(@min(c.doc.main().head, c.doc.buf.len()));
            if (line < n.top + 1) n.top = line -| 1;
            if (line + 2 > n.top + h) n.top = line + 2 - h;
        } else if (n.seek) {
            const end = p.top + p.source + @min(p.out, 6);
            if (end > n.top + h) n.top = end - h;
            if (p.top < n.top) n.top = p.top;
        }
        n.seek = false;
    }
    n.top = @min(n.top, total -| @divFloor(h, 2));

    for (n.cells.items) |c| c.y = gone;
    for (n.cells.items, places, 0..) |c, p, i| {
        const bottom = p.top + p.source + p.out;
        if (bottom < n.top) continue;
        if (p.top >= n.top + h) break;
        const on = i == n.sel;
        const editing = on and n.editing;
        const y0 = body.y + @as(i32, @intCast(p.top)) - @as(i32, @intCast(n.top));
        c.y = y0;
        c.out_y = y0 + @as(i32, @intCast(p.source));
        const out_room: usize = @intCast(@max(w - 3, 1));
        for (p.md) |l| c.out_wide = @max(c.out_wide, @as(usize, @intCast(pages.rowWidth(l))));
        c.out_left = @min(c.out_left, c.out_wide -| out_room);
        n.code_x = body.x + left;
        const source_room: usize = @intCast(@max(w - 3, 1));
        const src = clipRows(body, .{ .x = body.x + left, .y = y0, .w = w, .h = @intCast(p.source) });
        if (src) |r| {
            const px = a.px(r);
            if (c.kind == .code or editing) a.shape(.card, .{ .x = px.x, .y = px.y - 3 * k, .w = px.w, .h = px.h + 6 * k }, @splat(4 * k), f.bg.mix(f.fg, if (editing) 0.075 else 0.05));
            a.hit(.{ .x = body.x + 1, .y = r.y, .w = body.w - 2, .h = r.h }, .{ .note = .{ .cell = i } });
        }
        if (on) {
            const all = clipRows(body, .{ .x = body.x + 1, .y = y0, .w = 1, .h = @intCast(p.source + p.out) });
            if (all) |r| {
                const px = a.px(r);
                a.shape(.guides, .{ .x = px.x + a.p.text.cw * 0.2, .y = px.y - 2 * k, .w = @max(1.5 * k, 2), .h = px.h + 4 * k }, @splat(k), if (a.focus == .code) f.accent else f.faint);
            }
        }
        // Number, state and the button to run.
        if (c.kind == .code and y0 >= body.y and y0 < body.y + body.h) {
            const box: Box = .{ .x = body.x + 5, .y = y0, .w = 4, .h = 1 };
            const over = a.hovered(.{ .note = .{ .run = i } });
            if (c.count) |q| {
                const s = a.print("{d}", .{q});
                _ = a.put(body.x + 5 - @min(term.width(s), 3), y0, 3, if (on) f.fg else f.number, s);
            }
            if (over) a.shape(.under, a.px(box).inset(1), @splat(3 * k), f.bg.mix(f.fg, 0.14));
            switch (c.state) {
                .running => a.sym(.under, box.x + 1, y0, .stop, f.warn, "■"),
                .queued => a.sym(.under, box.x + 1, y0, .clock, f.dim, "…"),
                .idle => a.sym(.under, box.x + 1, y0, .play_fill, if (!c.ok) f.failure else if (over or on) f.good else f.good.mix(f.bg, 0.45), "▶"),
            }
            a.hit(box, .{ .note = .{ .run = i } });
        }
        if (src) |r| {
            const hidden: usize = @intCast(r.y - y0);
            if (editing or p.md.len == 0 and c.doc.buf.len() > 0) {
                const keep = a.set;
                const code = a.p.code;
                const gutter = a.p.gutter;
                const reveal = c.doc.reveal;
                a.set.numbers = .off;
                a.set.minimap = false;
                a.set.scrollbar = false;
                a.set.margin = 0;
                a.set.current_line = false;
                a.set.ruler = 0;
                a.passive = !editing;
                if (!editing) c.doc.reveal = .no;
                c.doc.top = hidden;
                a.p.code = r;
                a.drawCode(c.doc, r);
                a.set = keep;
                a.passive = false;
                // Only the cell being edited is where the mouse and keys go.
                if (!editing) {
                    a.p.code = code;
                    a.p.gutter = gutter;
                    c.doc.reveal = reveal;
                }
            } else if (p.md.len > 0) {
                for (p.md[@min(hidden, p.md.len)..][0..@min(@as(usize, @intCast(r.h)), p.md.len -| hidden)], 0..) |l, j| pages.drawRow(a, l, .{ .x = r.x + 2, .y = r.y + @as(i32, @intCast(j)), .w = r.w - 2, .h = 1 }, c.out_left);
            } else {
                _ = a.put(r.x + 2, r.y, r.w - 2, f.faint, if (c.kind == .code) "" else "Empty text cell");
            }
        }
        // Bars for what is wider than the cell.
        if (p.md.len == 0 and c.out_y > body.y and c.out_y < body.y + body.h) {
            const past = c.doc.maxLeft(source_room);
            a.addBar(.{ .of = .cell_x, .i = i }, a.below(.{ .x = body.x + left + 2, .y = c.out_y, .w = w - 4, .h = 1 }), true, c.doc.left, past, @as(f32, @floatFromInt(source_room)) / @as(f32, @floatFromInt(source_room + past)));
        }
        // How long it took, on the right of the last line.
        if (c.kind == .code and c.seconds >= 0.05 and c.state == .idle) {
            const y = y0 + @as(i32, @intCast(p.source)) - 1;
            const s = if (c.seconds < 60) a.print("{d:.1} s", .{c.seconds}) else a.print("{d:.1} min", .{c.seconds / 60});
            if (y >= body.y and y < body.y + body.h and !editing) _ = a.put(body.x + left + w - term.width(s) - 1, y, 10, f.faint, s);
        }
        // Outputs.
        var y = y0 + @as(i32, @intCast(p.source)) + 1;
        for (itemsFor(a, c, w - 3)) |it| {
            const rows: i32 = @intCast(itemRows(a, c, it, room));
            defer y += rows;
            if (y >= body.y + body.h or y + rows <= body.y) continue;
            switch (it) {
                .line => |l| {
                    const ink = switch (l.ink) {
                        .plain => f.fg.mix(f.bg, 0.18),
                        .failure => f.failure.mix(f.fg, 0.15),
                        .quiet => f.dim,
                    };
                    c.out_wide = @max(c.out_wide, @as(usize, @intCast(term.width(l.text))));
                    _ = a.put(body.x + left + 2, y, w - 3, ink, pages.skipCols(l.text, c.out_left));
                },
                .row => |l| {
                    c.out_wide = @max(c.out_wide, @as(usize, @intCast(pages.rowWidth(l))));
                    pages.drawRow(a, l, .{ .x = body.x + left + 2, .y = y, .w = w - 3, .h = 1 }, c.out_left);
                },
                .picture => |pi| place(a, c.pictures.items[pi], a.px(.{ .x = body.x + left + 2, .y = y, .w = 1, .h = 1 }), a.px(body), room),
            }
        }
        const end = if (p.md.len > 0) c.out_y else y;
        if (end > body.y and end < body.y + body.h) a.addBar(.{ .of = .out_x, .i = i }, a.below(.{ .x = body.x + left + 2, .y = end, .w = w - 4, .h = 1 }), true, c.out_left, c.out_wide -| out_room, @as(f32, @floatFromInt(out_room)) / @as(f32, @floatFromInt(@max(c.out_wide, 1))));
    }
    // A replacement preview may need more rows than the edited cell has.
    if (a.zeta.current != null or a.follow.aim != null) if (edited(d)) |cell| {
        @import("../ui/follow.zig").draw(a, cell, .{ .x = body.x + left, .y = body.y, .w = w, .h = body.h });
        @import("../zeta/view.zig").draw(a, cell, .{ .x = body.x + left, .y = body.y, .w = w, .h = body.h });
    };
    if (total > h) a.addBar(.{ .of = .note }, a.column(body), false, n.top, total - h, @as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(total)));
}

fn clipRows(body: Box, r: Box) ?Box {
    const y0 = @max(r.y, body.y);
    const y1 = @min(r.y + r.h, body.y + body.h);
    return if (y1 <= y0) null else .{ .x = r.x, .y = y0, .w = r.w, .h = y1 - y0 };
}

/// Move the cell under the mouse sideways, or its outputs.
pub fn slide(a: *App, d: *Doc, left: bool) bool {
    const n = d.note orelse return false;
    const row: i32 = @intFromFloat(@floor((a.mouse.y - a.p.text.y) / a.p.text.ch));
    var under: ?*Cell = null;
    for (n.cells.items) |c| if (c.y <= row and c.y != gone) {
        under = c;
    };
    const c = under orelse return false;
    const x = if (row >= c.out_y or (c.kind == .markdown and edited(d) != c.doc)) &c.out_left else &c.doc.left;
    if (left) x.* -|= 6 else x.* += 6;
    return true;
}

/// Show a picture with its corner at `at`, cut to what is inside `body`.
fn place(a: *App, p: pictures.Source, at: canvas.Rect, body: canvas.Rect, room: f32) void {
    const size = pictureSize(a, p, room);
    if (size[0] == 0) {
        const s = a.pics.get(p);
        const m = a.p.text;
        _ = a.put(@intFromFloat(@round((at.x - m.x) / m.cw)), @intFromFloat(@round((at.y - m.y) / m.ch)), 60, a.th.faint, if (s == null or s.?.failed()) "This picture cannot be shown; that needs ImageMagick" else "Loading the picture…");
        return;
    }
    _ = show(a, p, .{ .x = at.x, .y = at.y, .w = size[0], .h = size[1] }, body);
}

/// Show a picture in `r`, cut to what is inside `body`.
pub fn show(a: *App, p: pictures.Source, r: canvas.Rect, body: canvas.Rect) bool {
    if (a.pics.sized(p, r.w, r.h)) |s| return putShot(a, s, true, r, body);
    // Until then, or without ImageMagick, the terminal scales it to cells.
    const s = a.pics.get(p) orelse return false;
    return s.ready() and putShot(a, s, false, r, body);
}
/// The first pixel to show of a picture that starts at `start`, seen from `from`. Rounding can put
/// `from` a little before the picture, which counts for several pixels when it is drawn smaller.
pub fn cropStart(from: f32, start: f32, scale: f32, size: f32) f32 {
    return std.math.clamp((from - start) * scale, 0, @max(size - 1, 0));
}
/// One that is ready: pixel for pixel when it has the size of `r`.
pub fn putShot(a: *App, s: *pictures.Shot, exact: bool, r: canvas.Rect, body: canvas.Rect) bool {
    const x0 = @round(@max(r.x, body.x));
    const x1 = @round(@min(r.right(), body.right()));
    const y0 = @round(@max(r.y, body.y));
    const y1 = @round(@min(r.bottom(), body.bottom()));
    if (y1 - y0 < 1 or x1 - x0 < 1) return false;
    var x: Placed = .{ .id = s.id, .x = x0, .y = y0, .cols = 0, .rows = 0, .sy = 0, .sh = 0, .sw = 0 };
    s.send(a.t) catch return false;
    if (exact) {
        x.sx = @intFromFloat(@min(x0 - @round(r.x), s.w - 1));
        x.sw = @intFromFloat(@max(@min(x1 - x0, s.w - @as(f32, @floatFromInt(x.sx))), 1));
        x.sy = @intFromFloat(@min(y0 - @round(r.y), s.h - 1));
        x.sh = @intFromFloat(@max(@min(y1 - y0, s.h - @as(f32, @floatFromInt(x.sy))), 1));
    } else {
        const rows = @floor((y1 - y0) / a.t.ch + 0.01);
        if (rows < 1) return false;
        const across = s.w / r.w;
        const down = s.h / r.h;
        const sy = cropStart(y0, r.y, down, s.h);
        const sx = cropStart(x0, r.x, across, s.w);
        x.y = @floor(y0 / a.t.ch) * a.t.ch;
        if (x.y < y0 - 0.5) x.y += a.t.ch;
        x.x = @round(x0 / a.t.cw) * a.t.cw;
        const cols = @max(@round((x1 - x0) / a.t.cw), 1);
        x.cols = @intFromFloat(cols);
        x.rows = @intFromFloat(rows);
        x.sx = @intFromFloat(sx);
        x.sw = @intFromFloat(@max(@min((x1 - x0) * across, s.w - sx), 1));
        x.sy = @intFromFloat(sy);
        x.sh = @intFromFloat(@max(@min(rows * a.t.ch * down, s.h - sy), 1));
    }
    // One place for each picture on a page, so number the copies.
    for (a.note_view.next.items) |o| if (o.id == x.id) {
        x.copy = @max(x.copy, o.copy + 1);
    };
    a.note_view.next.append(a.gpa, x) catch return false;
    return true;
}

/// The terminal has lost every picture.
pub fn unsent(a: *App) void {
    a.note_view.shown.clearRetainingCapacity();
}

pub fn flush(a: *App) !void {
    const v = &a.note_view;
    for (v.shown.items) |old| {
        const still = for (v.next.items) |x| {
            if (x.id == old.id and x.copy == old.copy) break true;
        } else false;
        if (!still) try a.t.unplace(old.id, old.copy);
    }
    for (v.next.items) |x| {
        const same = for (v.shown.items) |old| {
            if (std.meta.eql(old, x)) break true;
        } else false;
        if (!same or a.force) try a.t.placePart(x.id, x.copy, -20, x.x, x.y, x.cols, x.rows, x.sx, x.sy, x.sw, x.sh);
    }
    std.mem.swap(std.ArrayList(Placed), &v.shown, &v.next);
    v.next.clearRetainingCapacity();
}

/// For the status bar.
pub fn describe(a: *App, d: *Doc) []const u8 {
    const n = d.note orelse return "";
    return a.print("cell {d} of {d}", .{ @min(n.sel + 1, n.cells.items.len), n.cells.items.len });
}

test "a picture drawn smaller is not cut before its start" {
    // The picture starts at 10.4 and the first row at 10, with three pixels for each one shown.
    try std.testing.expectEqual(0, cropStart(10, 10.4, 3, 900));
    try std.testing.expectEqual(30, cropStart(20, 10, 3, 900));
    try std.testing.expectEqual(899, cropStart(500, 10, 3, 900));
}
