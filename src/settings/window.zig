//! The settings window, drawn in pixels: pages and sections on the left, and
//! what can be set on the right, arranged as in Zed. `panel.zig` holds what
//! it does.
const std = @import("std");
const ui = @import("../ui/ui.zig");
const gui = @import("../screen/gui.zig");
const term = @import("../screen/term.zig");
const panel = @import("panel.zig");
const settings = @import("settings.zig");
const theme = @import("../screen/theme.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Rect = canvas.Rect;
const Color = canvas.Color;
const Page = settings.Page;

/// Text size in pixels: the one that the sidebar and the tabs have.
pub fn textSize(a: *const App) f32 {
    return a.t.labelSize();
}
/// What one pixel is of a design whose text has 93 % of 16 px, as the lists
/// and the settings have it. Their text is as large as any other then.
pub fn panelUnit(a: *const App) f32 {
    return textSize(a) / 0.93 / 16;
}
/// What one pixel of a design for 16 px text is here.
pub fn unit(a: *const App) f32 {
    return textSize(a) / 16;
}

const Look = struct {
    a: *App,
    g: *gui.Gui,
    u: f32,
    size: f32,
    small: f32,
    pop: Color,
    fg: Color,
    dim: Color,
    faint: Color,
    accent: Color,
    line: Color,
    /// Buttons, and what is chosen in lists.
    fill: Color,

    fn init(a: *App) Look {
        const f = a.th;
        return .{
            .a = a,
            .g = &a.g,
            .u = panelUnit(a),
            .size = textSize(a),
            .small = 16 * panelUnit(a) * 0.8,
            .pop = f.bg,
            .fg = f.fg.mix(if (f.dark) .hex(0xffffff) else .hex(0), 0.35),
            .dim = f.bg.mix(f.fg, 0.75),
            .faint = f.bg.mix(f.fg, 0.52),
            .accent = f.accent,
            .line = f.border,
            .fill = f.bg.mix(f.fg, if (f.dark) 0.19 else 0.08).mix(f.accent, 0.05),
        };
    }
    fn has(l: *const Look, act: panel.Act) bool {
        return l.a.hovered(.{ .panel = act });
    }
    fn hit(l: *const Look, r: Rect, act: panel.Act) void {
        l.g.hit(r, .{ .panel = act });
    }
    fn text(l: *const Look, face: gui.FaceName, size: f32, r: Rect, al: gui.Align, color: Color, s: []const u8) f32 {
        return l.g.text(l.a, face, size, r, al, color, s);
    }
    /// The background with some of the text colour in it.
    fn tone(l: *const Look, k: f32) Color {
        return l.pop.mix(l.fg, k);
    }
    fn flat(l: *const Look, x: f32, y: f32, w: f32) void {
        l.g.shape(.{ .x = @round(x), .y = @round(y), .w = @round(w), .h = 1 }, 0, l.line);
    }
};

fn cut(r: Rect, left: f32, top: f32, right: f32, bottom: f32) Rect {
    return .{ .x = r.x + left, .y = r.y + top, .w = @max(r.w - left - right, 0), .h = @max(r.h - top - bottom, 0) };
}
/// `h` high around the middle `y`.
fn around(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = @round(y - h / 2), .w = w, .h = @round(h) };
}

pub fn draw(a: *App) void {
    const l: Look = .init(a);
    const u = l.u;
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const w = @round(@min(W - 2 * a.t.cw, 880 * u));
    const h = @round(@min(H - a.t.ch, 730 * u));
    const win: Rect = .{ .x = @round((W - w) / 2), .y = @round((H - h) / 2), .w = w, .h = h };
    const r8 = 8 * u;
    l.g.surfaceOf(a, win, r8, l.pop);
    l.hit(win, .nothing);
    // The strip on top, as of a window.
    const strip: Rect = .{ .x = win.x, .y = win.y, .w = w, .h = @round(29.5 * u) };
    const bar = if (a.th.glass) l.pop else a.th.card;
    l.g.corners(cut(strip, 1, 1, 1, 0), .{ r8 - 1, r8 - 1, 0, 0 }, bar);
    l.flat(win.x + 1, strip.bottom() - 1, w - 2);
    const shut = around(win.right() - 33 * u, strip.y + strip.h / 2, 21 * u, 21 * u);
    if (l.has(.close)) l.g.shape(shut, 4 * u, l.tone(0.13));
    l.g.sym(a, .close, shut, 14.5 * u, l.fg);
    l.hit(shut, .close);
    const under = cut(win, 0, strip.h, 0, 0);
    const nav_w: f32 = if (w > 560 * u) @round(201 * u) else 0;
    a.panel.nav_box.w = 0;
    body(&l, cut(under, nav_w, 0, 0, 0), nav_w == 0);
    if (nav_w > 0) {
        const r: Rect = .{ .x = under.x, .y = under.y, .w = nav_w, .h = under.h };
        l.g.corners(cut(r, 1, 0, 0, 1), .{ 0, 0, 0, r8 - 1 }, bar);
        l.g.shape(.{ .x = r.right(), .y = r.y, .w = 1, .h = r.h - 1 }, 0, l.line);
        nav(&l, r);
    }
    if (a.panel.menu != null) menu(&l, win);
}

// ---- left side -------------------------------------------------------------

fn field(l: *const Look, r: Rect, in: *const ui.Input, focused: bool, hint: []const u8, sym: bool, ringed: bool) void {
    const u = l.u;
    l.g.box(r, 4 * u, if (focused and ringed) l.pop.mix(l.accent, 0.6) else l.tone(0.13), l.pop);
    var t = cut(r, 8 * u, 0, 8 * u, 0);
    if (sym) {
        l.g.sym(l.a, .search, .{ .x = t.x, .y = t.y, .w = 14 * u, .h = t.h }, 14 * u, l.dim);
        t = cut(t, 21 * u, 0, 0, 0);
    }
    @import("../ui/search.zig").input(l.a, .ui, l.size, t, in, focused, hint, l.fg);
}
/// Around what the keyboard is on.
fn ring(l: *const Look, r: Rect) void {
    const o = r.inset(-1);
    l.g.box(o, 5 * l.u, l.pop.mix(l.accent, 0.8), l.pop);
}

fn nav(l: *const Look, r: Rect) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    const in = cut(r, 10 * u, 0, 10 * u, 0);
    const find: Rect = .{ .x = in.x, .y = r.y + 10 * u, .w = in.w, .h = @round(27.5 * u) };
    const free = !p.editing and !p.typing and p.menu == null and !p.keyed and !p.in_nav;
    field(l, find, &p.query, free, "Search settings…", true, false);
    l.hit(find, .search);

    // What the keys do, at the bottom.
    const foot = r.bottom() - 42 * u;
    l.flat(in.x, foot, in.w);
    const s = "Ctrl-Shift-E";
    const small = l.small * 0.92;
    const kw = l.g.width(.ui, small, s) + 8 * u;
    const chip = around(in.x + 8 * u, foot + 20 * u, kw, 18 * u);
    l.g.box(chip, 3 * u, l.tone(0.13), l.tone(0.05));
    _ = l.text(.ui, small, chip, .center, l.fg, s);
    _ = l.text(.ui, small, .{ .x = chip.right() + 5 * u, .y = chip.y, .w = r.right() - chip.right() - 8 * u, .h = chip.h }, .left, l.dim, if (p.in_nav) "Focus Content" else "Focus Navbar");

    p.nav_box = r;
    const rows = panel.navRows(a);
    const at = panel.navAt(a, rows);
    const h = @round(27.5 * u);
    const view: Rect = .{ .x = in.x - 1, .y = find.bottom() + 11 * u, .w = in.w + 2, .h = foot - find.bottom() - 15 * u };
    const total = h * @as(f32, @floatFromInt(rows.len));
    if (p.nav_follow) {
        const y = h * @as(f32, @floatFromInt(at));
        if (y < p.nav_scroll) p.nav_scroll = y;
        if (y + h > p.nav_scroll + view.h) p.nav_scroll = y + h - view.h;
        p.nav_follow = false;
    }
    p.nav_scroll = @round(std.math.clamp(p.nav_scroll, 0, @max(total - view.h, 0)));
    l.g.clip = view;
    var first: ?f32 = null;
    for (rows, 0..) |x, i| {
        const row: Rect = .{ .x = in.x, .y = view.y + h * @as(f32, @floatFromInt(i)) - p.nav_scroll, .w = in.w, .h = h };
        // The line beside the sections of a page.
        if (x.section != null and first == null) first = row.y;
        if (first) |y0| if (i + 1 == rows.len or rows[i + 1].section == null) {
            const g: Rect = .{ .x = @round(in.x + 12.5 * u), .y = y0, .w = 1, .h = row.bottom() - y0 };
            first = null;
            l.g.shape(g, 0, l.line);
        };
        if (row.bottom() < view.y or row.y > view.bottom()) continue;
        const act: panel.Act = if (x.section) |n| .{ .section = n } else .{ .page = x.page };
        const on = i == at;
        if (on) {
            if (p.in_nav) ring(l, row.inset(1));
            l.g.shape(if (p.in_nav) row.inset(1) else row, 4 * u, l.fill.mix(l.pop, 0.25));
        } else if (l.has(act)) l.g.shape(row, 4 * u, l.tone(0.07));
        l.hit(row, act);
        if (x.section) |n| {
            _ = l.text(.ui, l.size, cut(row, 31 * u, 0, 4 * u, 0), .left, l.dim, settings.sections[n].title);
            continue;
        }
        const arrow: Rect = .{ .x = row.x + 4 * u, .y = row.y, .w = 18 * u, .h = h };
        l.g.sym(a, if (p.unfolded.contains(x.page)) .down else .right, arrow, 13 * u, l.dim);
        l.hit(cut(arrow, -4 * u, 0, 0, 0), .{ .unfold = x.page });
        _ = l.text(.ui, l.size, cut(row, 32 * u, 0, 4 * u, 0), .left, if (on) l.fg else l.dim, settings.pageTitle(x.page));
    }
    l.g.clip = gui.everywhere;
    if (total > view.h) {
        const size = @max(view.h * view.h / total, 24 * u);
        l.g.shape(.{ .x = view.right() - 5 * u, .y = view.y + (view.h - size) * p.nav_scroll / (total - view.h), .w = 5 * u, .h = size }, 2.5 * u, l.fg.alpha(0.16));
    }
}

// ---- right side ------------------------------------------------------------

/// The lines that a text takes in this width, each drawn if `y` is given.
fn wrap(l: *const Look, size: f32, w: f32, s: []const u8, at: ?[2]f32, pitch: f32, color: Color) usize {
    var n: usize = 0;
    var from: usize = 0;
    while (from < s.len) {
        var end = from;
        // As many words as fit, but at least one.
        while (true) {
            const next = std.mem.findScalarPos(u8, s, @min(end + 1, s.len), ' ') orelse s.len;
            if (end > from and l.g.width(.ui, size, s[from..next]) > w) break;
            end = next;
            if (end == s.len) break;
        }
        if (at) |p| _ = l.text(.ui, size, around(p[0], p[1] + pitch * @as(f32, @floatFromInt(n)), w + 2, pitch), .left, color, s[from..end]);
        n += 1;
        from = @min(end + 1, s.len);
        if (end == s.len) break;
    }
    return @max(n, 1);
}

fn words(e: panel.Entry) [2][]const u8 {
    return switch (e) {
        .setting => |i| .{ settings.infos[i].title, settings.infos[i].about },
        .text => |t| settings.textTitle(t),
        .keys => panel.keys_title,
        .file => |f| settings.fileTitle(f),
        .color => |r| .{ theme.roleTitle(r), "" },
    };
}
/// How far what belongs to another setting is moved in.
fn indent(l: *const Look, e: panel.Entry) f32 {
    return if (panel.inside(e)) 16 * l.u else 0;
}
fn heightOf(l: *const Look, e: panel.Entry, i: usize, w: f32) f32 {
    const p = &l.a.panel;
    if (e == .color) return l.u * @as(f32, if (p.editing and i == p.row) 190 else 38);
    const lines = wrap(l, l.small * 1.04, (w - 2 * indent(l, e)) * 0.667, words(e)[1], null, 0, l.dim);
    return @round(l.u * (74.6 + 19.5 * @as(f32, @floatFromInt(lines - 1))));
}

fn body(l: *const Look, r: Rect, narrow: bool) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    const side = @round((if (narrow) @as(f32, 16) else 32) * u);
    // Whose settings, and the file they are in.
    const mid = r.y + 36 * u;
    const label = "Edit in settings.json";
    const bw = l.g.width(.ui, l.size, label) + 9 * u;
    const file = around(r.right() - side - bw, mid, bw, 22 * u);
    l.g.box(file, 4 * u, l.tone(0.14), if (l.has(.file)) l.tone(0.08) else l.pop);
    _ = l.text(.ui, l.size, file, .center, l.fg, label);
    l.hit(file, .file);
    var note: Rect = undefined;
    if (narrow) {
        const free = !p.editing and !p.typing and p.menu == null and !p.keyed;
        const find = around(r.x + side, mid, @max(file.x - r.x - side - 10 * u, 60 * u), 26 * u);
        field(l, find, &p.query, free, "Search settings…", true, false);
        l.hit(find, .search);
        note = around(find.x, mid + 22 * u, r.w - 2 * side, 18 * u);
    } else {
        const s = "User";
        const at = around(r.x + side, mid, l.g.width(.ui, l.size, s) + 7 * u, 22 * u);
        if (!a.th.dark) l.g.shape(at, 4 * u, l.pop.mix(l.accent, 0.16));
        _ = l.text(.ui, l.size, at, .center, l.accent, s);
        note = around(at.right() + 14 * u, mid, file.x - at.right() - 24 * u, 22 * u);
    }
    if (a.msg_len > 0) _ = l.text(.ui, l.small, note, .left, if (a.msg_bad) a.th.warn else l.dim, a.msg[0..a.msg_len]);

    const view = cut(r, side, 58 * u, side, 1);
    const items = p.entries.items;
    if (items.len == 0) {
        _ = l.text(.ui, l.size, around(view.x, view.y + view.h * 0.4, view.w, 24 * u), .center, l.fg, "No Results");
        _ = l.text(.ui, l.small, around(view.x, view.y + view.h * 0.4 + 24 * u, view.w, 20 * u), .center, l.dim, a.print("No settings match \"{s}\"", .{p.query.buf.items}));
        return;
    }

    // Place everything first, so that the selected row can be scrolled to.
    const at = a.frame.allocator().alloc(Rect, items.len) catch return;
    // The title of the page scrolls along.
    var y: f32 = 41 * u;
    var last: ?u8 = null;
    var heading_y: f32 = 0;
    for (items, at, 0..) |e, *q, i| {
        const sec = p.section.items[i];
        if (last != sec) {
            if (last != null) y += 26 * u;
            if (i <= p.row) heading_y = if (last == null) 0 else y;
            y += 34 * u;
        }
        last = sec;
        const h = heightOf(l, e, i, view.w);
        q.* = .{ .x = view.x, .y = @round(y), .w = view.w, .h = h };
        y = q.bottom();
    }
    const total = y + 28 * u;
    if (p.to_heading) p.scroll = heading_y else if (p.follow) {
        const q = at[p.row];
        // The heading comes along with the first row of a section.
        const top = if (p.row == 0 or p.section.items[p.row] != p.section.items[p.row - 1]) heading_y else q.y - 6 * u;
        if (top < p.scroll) p.scroll = top;
        if (q.bottom() + 8 * u > p.scroll + view.h) p.scroll = q.bottom() + 8 * u - view.h;
    }
    p.scroll = @round(std.math.clamp(p.scroll, 0, @max(total - view.h, 0)));
    // The list on the left shows what is at the top here.
    if (!p.to_heading and !p.in_nav) {
        const was = p.at;
        if (p.scroll == 0) {
            if (total > view.h) p.at = null;
        } else if (p.scroll < @max(total - view.h, 0)) p.at = for (at, 0..) |q, i| {
            if (q.bottom() > p.scroll + 40 * u) break p.section.items[i];
        } else null;
        if (!std.meta.eql(was, p.at)) p.nav_follow = true;
    }
    p.to_heading = false;
    p.follow = false;

    l.g.clip = .{ .x = r.x + 1, .y = view.y, .w = r.w - 2, .h = view.h };
    defer l.g.clip = gui.everywhere;
    const dy = view.y - p.scroll;
    _ = l.text(.ui, l.size * 1.08, around(view.x, dy + 25 * u, view.w, 24 * u), .left, l.fg, settings.pageTitle(p.page));
    last = null;
    for (items, at, 0..) |e, q0, i| {
        const sec = p.section.items[i];
        const new = last != sec;
        last = sec;
        var q = q0;
        q.y += dy;
        if (q.y - 40 * u > view.bottom()) break;
        if (new) {
            _ = l.text(.ui, l.small * 0.98, around(q.x, q.y - 17 * u, q.w, 18 * u), .left, l.dim, settings.sections[sec].title);
            l.flat(q.x, q.y - 1, q.w);
        }
        if (q.bottom() < view.y) continue;
        if (e == .color) {
            colorRow(l, q, i, e.color, i == p.row);
            continue;
        }
        const dx = indent(l, e);
        if (dx > 0) l.g.shape(cut(q, 0, 0, 0, 1), 0, l.tone(0.035));
        l.flat(q.x, q.bottom() - 1, q.w);
        const in = cut(q, dx, 0, dx, 0);
        l.hit(q, .{ .row = i });
        const t = words(e);
        const n = l.text(.ui, l.size, around(in.x, q.y + 28.4 * u, in.w * 0.667, 20 * u), .left, l.fg, t[0]);
        undo(l, around(in.x + n + 5 * u, q.y + 28 * u, 18 * u, 18 * u), i);
        _ = wrap(l, l.small * 1.04, in.w * 0.667, t[1], .{ in.x, q.y + 48.8 * u }, 19.5 * u, l.dim);
        control(l, in, i, e);
    }
    l.g.clip = gui.everywhere;
    if (total > view.h) scrollbar(l, .{ .x = r.right() - 8 * u, .y = view.y + 2 * u, .w = 5 * u, .h = view.h - 6 * u }, p.scroll, view.h, total, .settings);
}

fn scrollbar(l: *const Look, r: Rect, at: f32, seen: f32, total: f32, of: @FieldType(ui.BarId, "of")) void {
    const h = @max(r.h * seen / total, 24 * l.u);
    const thumb: Rect = .{ .x = r.x, .y = r.y + (r.h - h) * at / @max(total - seen, 1), .w = r.w, .h = h };
    const id: ui.BarId = .{ .of = of };
    const on = l.a.hovered(.{ .bar = id }) or (l.a.drag == .bar and l.a.held.of == of);
    l.g.shape(thumb, r.w / 2, l.fg.alpha(if (on) 0.3 else 0.16));
    const wide: Rect = .{ .x = r.x - 4 * l.u, .y = r.y, .w = r.w + 7 * l.u, .h = r.h };
    l.a.noteBar(.{ .id = id, .track = r, .thumb = thumb, .max = total - seen, .across = false });
    l.g.hit(wide, .{ .bar = id });
}

/// An arrow back to the default, on what differs from it.
fn undo(l: *const Look, r: Rect, i: usize) void {
    if (!panel.isChanged(l.a, l.a.panel.entries.items[i])) return;
    const over = l.has(.{ .reset = i });
    if (over) l.g.shape(r, 4 * l.u, l.tone(0.14));
    l.g.sym(l.a, .reset, r, 13 * l.u, if (over) l.fg else l.dim);
    l.hit(r, .{ .reset = i });
}

/// What changes the value, at the right end of its row.
fn control(l: *const Look, q: Rect, i: usize, e: panel.Entry) void {
    const a = l.a;
    const u = l.u;
    const p = &a.panel;
    const mid = q.y + q.h / 2;
    const on = i == p.row and p.keyed;
    switch (e) {
        .color => {},
        .text => |t| _ = pick(l, q, i, panel.textValue(a, t), on),
        .keys => leave(l, q, "Open Keymap", .keymap, on),
        .file => leave(l, q, "Edit in settings.json", .{ .in_file = i }, on),
        .setting => |n| {
            const s = settings.infos[n];
            const v = settings.get(&a.set, s.field);
            if (settings.isToggle(s)) {
                const act: panel.Act = .{ .toggle = i };
                const r = around(q.right() - 36 * u, mid, 36 * u, 23 * u);
                const over = l.has(act);
                if (on) ring(l, r.inset(-1));
                l.g.box(r, r.h / 2, l.tone(if (over) 0.3 else 0.16), l.pop);
                const track = r.inset(@round(2 * u));
                l.g.shape(track, track.h / 2, if (v != 0) l.pop.mix(l.accent, if (over) 0.62 else 0.5) else l.tone(if (over) 0.13 else 0.07));
                const d = @round(track.h * 0.62);
                const in = (track.h - d) / 2;
                l.g.shape(.{ .x = if (v != 0) track.right() - d - in else track.x + in, .y = track.y + in, .w = d, .h = d }, d / 2, if (v != 0) (if (a.th.dark) l.fg else .hex(0xffffff)) else l.tone(0.5));
                l.hit(r.inset(-5 * u), act);
            } else if (s.labels.len > 0) {
                _ = pick(l, q, i, s.labels[@intCast(v)], on);
            } else number(l, q, i, s, v, on);
        },
    }
}

/// A button that goes to another place.
fn leave(l: *const Look, q: Rect, s: []const u8, act: panel.Act, on: bool) void {
    const u = l.u;
    const w = l.g.width(.ui, l.size, s) + 32 * u;
    const r = around(q.right() - w, q.y + q.h / 2, w, 27.5 * u);
    if (on) ring(l, r);
    l.g.box(r, 4 * u, l.tone(0.16), if (l.has(act)) l.tone(0.1) else l.pop);
    _ = l.text(.ui, l.size, cut(r, 8 * u, 0, 0, 0), .left, l.fg, s);
    l.g.sym(l.a, .out, .{ .x = r.right() - 21 * u, .y = r.y, .w = 14 * u, .h = r.h }, 13 * u, l.dim);
    l.hit(r, act);
}

/// A button with the value, which opens a menu.
fn pick(l: *const Look, q: Rect, i: usize, s: []const u8, on: bool) f32 {
    const u = l.u;
    const w = @round(@min(l.g.width(.ui, l.size, s) + 32 * u, q.w * 0.33 - 6 * u));
    const r = around(q.right() - w, q.y + q.h / 2, w, 27.5 * u);
    const act: panel.Act = .{ .choose = i };
    const p = &l.a.panel;
    const open = p.menu != null and p.row == i;
    if (open) p.button = r;
    if (on) ring(l, r);
    l.g.box(r, 4 * u, l.tone(0.17), if (open or l.has(act)) l.fill.mix(l.fg, 0.1) else l.fill);
    _ = l.text(.ui, l.size, cut(r, 8 * u, 0, 22 * u, 0), .left, if (open) l.accent else l.fg, s);
    l.g.sym(l.a, .up_down, .{ .x = r.right() - 20 * u, .y = r.y, .w = 13 * u, .h = r.h }, 12 * u, l.dim);
    l.hit(r, act);
    return w;
}

fn number(l: *const Look, q: Rect, i: usize, s: settings.Info, v: i32, on: bool) void {
    const u = l.u;
    const p = &l.a.panel;
    const typing = p.typing and p.row == i;
    const value = if (typing) p.number.buf.items else l.a.print("{s}{s}", .{ s.show(l.a.frame.allocator(), v), if (v == 0 and s.zero.len > 0) "" else s.unit });
    const inner = @round(@max(l.g.width(.ui, l.size, value) + 18 * u, 56 * u));
    const b = @round(27.5 * u);
    const r = around(q.right() - inner - 2 * b, q.y + q.h / 2, inner + 2 * b, 27.5 * u);
    if (on and !typing) ring(l, r);
    l.g.box(r, 4 * u, if (typing) l.pop.mix(l.accent, 0.7) else l.tone(0.17), l.pop);
    for ([_]bool{ false, true }) |more| {
        const c: Rect = .{ .x = if (more) r.right() - b else r.x, .y = r.y, .w = b, .h = r.h };
        const act: panel.Act = .{ .step = .{ .row = i, .up = more } };
        const stuck = if (more) v >= s.max else v <= s.min;
        const z = 3 * u;
        l.g.corners(cut(c, if (more) 0 else 1, 1, if (more) 1 else 0, 1), if (more) .{ 0, z, z, 0 } else .{ z, 0, 0, z }, if (l.has(act) and !stuck) l.fill.mix(l.fg, 0.1) else l.fill);
        l.g.sym(l.a, if (more) .plus else .minus, c, 13 * u, if (stuck) l.tone(0.3) else l.fg);
        l.g.shape(.{ .x = if (more) c.x else c.right() - 1, .y = c.y + 1, .w = 1, .h = r.h - 2 }, 0, l.tone(0.17));
        l.hit(c, act);
    }
    const box = cut(r, b, 0, b, 0);
    const act: panel.Act = .{ .number = i };
    const vw = l.g.width(.ui, l.size, value);
    const vx = @round(box.x + (box.w - vw) / 2);
    if (typing and p.number.all) l.g.shape(.{ .x = vx - 2 * u, .y = r.y + 5 * u, .w = vw + 4 * u, .h = r.h - 10 * u }, 2 * u, l.pop.mix(l.accent, 0.4));
    _ = l.text(.ui, l.size, box, .center, l.fg, value);
    if (typing) l.g.shape(.{ .x = @round(vx + l.g.width(.ui, l.size, value[0..p.number.cur])), .y = r.y + 5 * u, .w = @max(@round(1.5 * u), 1), .h = r.h - 10 * u }, 0, l.accent);
    l.hit(box, act);
}

// ---- colours ---------------------------------------------------------------

fn colorRow(l: *const Look, q: Rect, i: usize, role: theme.Role, on: bool) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    const c = a.th.roles.get(role);
    const open = on and p.editing;
    const row: Rect = .{ .x = q.x, .y = q.y, .w = q.w, .h = 38 * u };
    const pill = cut(row, -10 * u, 2 * u, -10 * u, 2 * u);
    if (l.has(.{ .choose = i }) and !open) l.g.shape(pill, 4 * u, l.tone(0.05));
    if (on and a.panel.keyed) ring(l, pill);
    l.hit(pill, .{ .choose = i });
    l.g.box(.{ .x = row.x, .y = row.y + 9 * u, .w = 32 * u, .h = 20 * u }, 4 * u, l.tone(0.35), c);
    const n = l.text(.ui, l.size, cut(row, 46 * u, 0, 130 * u, 0), .left, l.fg, theme.roleTitle(role));
    undo(l, .{ .x = row.x + 52 * u + n, .y = row.y + 9 * u, .w = 20 * u, .h = 20 * u }, i);
    var tmp: [7]u8 = undefined;
    if (!open) {
        _ = l.text(.code, l.small, row, .right, l.dim, a.print("{s}", .{panel.hexOf(c, &tmp)}));
        return;
    }
    if (p.hsl_of != role) {
        p.hsl = theme.toHsl(c);
        p.hsl_of = role;
    }
    // Large sample, value and contrast on the left, sliders on the right.
    const area = cut(q, 46 * u, 44 * u, 0, 12 * u);
    const big: Rect = .{ .x = area.x, .y = area.y, .w = 150 * u, .h = 60 * u };
    l.g.box(big, 7 * u, l.tone(0.3), c);
    const hex: Rect = .{ .x = area.x, .y = big.bottom() + 8 * u, .w = big.w, .h = 30 * u };
    field(l, hex, &p.hex, true, "#rrggbb", false, true);
    l.hit(hex, .hex);
    const ground = role == .background or role == .panel or role == .current_line or role == .selection or role == .match;
    const ratio = theme.contrast(c, if (ground) a.th.fg else a.th.bg);
    _ = l.text(.ui, l.small, .{ .x = area.x, .y = hex.bottom() + 6 * u, .w = big.w, .h = 18 * u }, .left, if (ratio < 3) a.th.warn else l.dim, a.print("{d:.1}:1 {s}", .{ ratio, if (ratio < 3) "hard to read" else "contrast" }));
    const names = [_][]const u8{ "Hue", "Saturation", "Lightness" };
    const lane = cut(area, big.w + 34 * u, 0, 4 * u, 0);
    for (names, 0..) |s, k| {
        const y = area.y + 42 * u * @as(f32, @floatFromInt(k));
        const now = p.bar == k;
        const top: Rect = .{ .x = lane.x, .y = y, .w = lane.w, .h = 18 * u };
        _ = l.text(.ui, l.small, top, .left, if (now) l.accent else l.dim, s);
        _ = l.text(.ui, l.small, top, .right, l.dim, if (k == 0) a.print("{d:.0}°", .{p.hsl[0] * 360}) else a.print("{d:.0}%", .{p.hsl[k] * 100}));
        const track: Rect = .{ .x = lane.x, .y = y + 22 * u, .w = lane.w, .h = 10 * u };
        const parts = 64;
        for (0..parts) |j| {
            const x = @round(track.x + track.w * @as(f32, @floatFromInt(j)) / parts);
            const end = @round(track.x + track.w * @as(f32, @floatFromInt(j + 1)) / parts);
            var v = p.hsl;
            v[k] = (@as(f32, @floatFromInt(j)) + 0.5) / parts;
            if (k == 0) v = .{ v[0], 0.8, 0.6 };
            const e = track.h / 2;
            l.g.corners(.{ .x = x, .y = track.y, .w = end - x, .h = track.h }, .{ if (j == 0) e else 0, if (j + 1 == parts) e else 0, if (j + 1 == parts) e else 0, if (j == 0) e else 0 }, theme.fromHsl(v));
        }
        const d = @round(18 * u);
        const knob: Rect = .{ .x = @round(track.x + track.w * p.hsl[k] - d / 2), .y = @round(track.y + (track.h - d) / 2), .w = d, .h = d };
        l.g.shape(knob.inset(-1), d / 2 + 1, Color.hex(0).alpha(0.45));
        l.g.shape(knob, d / 2, if (now) l.accent else .hex(0xffffff));
        l.g.shape(knob.inset(3 * u), d / 2, if (k == 0) theme.fromHsl(.{ p.hsl[0], 0.8, 0.6 }) else c);
        p.sliders[k] = track;
        l.hit(cut(track, -8 * u, -8 * u, -8 * u, -8 * u), .{ .slider = k });
    }
}

// ---- menus -----------------------------------------------------------------

fn menu(l: *const Look, win: Rect) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    const m = p.menu.?;
    const items = p.menu_items.items;
    const count: f32 = @floatFromInt(@max(items.len, 1));
    const plain = m == .setting;
    const icons = m == .text and m.text == .icon_theme;
    const row_h = @round((if (plain) @as(f32, 22.5) else 29.3) * u);
    const head_h = if (plain) 0 else @round(36.5 * u);
    const pad = @round(4 * u);
    var w: f32 = if (plain) @max(p.button.w, 120 * u) else 210 * u;
    for (items[0..@min(items.len, 400)]) |s| w = @max(w, l.g.width(.ui, l.size, s) + (if (plain) @as(f32, 48) else if (icons) @as(f32, 104) else 40) * u);
    w = @round(@min(w, 380 * u));
    const list_h = @min(row_h * count, 320 * u);
    const h = head_h + list_h + 2 * pad;
    const b = p.button;
    // Under the button, or above it when there is more room.
    const down = b.bottom() + 4 * u + h <= win.bottom() - 6 * u or b.y - win.y < h + 10 * u;
    const y = if (down) @min(b.bottom() + 4 * u, win.bottom() - h - 6 * u) else b.y - h - 4 * u;
    const x = if (plain) b.right() - w else @min(b.x, win.right() - w - 11 * u);
    const r: Rect = .{ .x = @round(x), .y = @round(y), .w = w, .h = @round(h) };
    // A click anywhere else puts it away.
    l.hit(win, .menu_close);
    l.hit(b, .{ .choose = p.row });
    l.g.surfaceOf(a, r, 6 * u, a.th.pop);
    l.hit(r, .nothing);
    if (!plain) {
        const hint = switch (m.text) {
            .icon_theme => "Search icon theme…",
            .ui_font, .code_font, .terminal_font => "Search fonts…",
            .terminal_shell => "Search shells…",
            else => "Search theme…",
        };
        @import("../ui/search.zig").input(a, .ui, l.size, .{ .x = r.x + 10 * u, .y = r.y, .w = r.w - 20 * u, .h = head_h }, &p.menu_in, true, hint, l.fg);
        l.flat(r.x + 1, r.y + head_h - 1, r.w - 2);
    }
    const view = cut(r, pad, head_h + pad, pad, pad);
    if (items.len == 0) {
        _ = l.text(.ui, l.size, cut(view, 6 * u, 0, 6 * u, 0), .left, l.dim, "No matches");
        return;
    }
    const total = row_h * count;
    if (p.menu_follow) {
        const top = row_h * @as(f32, @floatFromInt(p.menu_row));
        if (top < p.menu_scroll) p.menu_scroll = top;
        if (top + row_h > p.menu_scroll + view.h) p.menu_scroll = top + row_h - view.h;
        p.menu_follow = false;
    }
    p.menu_scroll = std.math.clamp(p.menu_scroll, 0, @max(total - view.h, 0));
    l.g.clip = view;
    const now = switch (m) {
        .text => |t| panel.textValue(a, t),
        .setting => |i| settings.infos[i].labels[@intCast(settings.get(&a.set, settings.infos[i].field))],
    };
    const first: usize = @intFromFloat(p.menu_scroll / row_h);
    for (items[first..@min(items.len, first + 16)], first..) |s, i| {
        const q: Rect = .{ .x = view.x, .y = view.y + row_h * @as(f32, @floatFromInt(i)) - p.menu_scroll, .w = view.w, .h = row_h };
        if (i == p.menu_row) l.g.shape(q, 4 * u, a.th.pop.mix(l.fg, 0.17)) else if (l.has(.{ .menu = i })) l.g.shape(q, 4 * u, a.th.pop.mix(l.fg, 0.09));
        l.hit(q, .{ .menu = i });
        var right = q.right() - 7 * u;
        if (std.mem.eql(u8, s, now)) {
            l.g.sym(a, .check, .{ .x = right - 14 * u, .y = q.y, .w = 14 * u, .h = q.h }, 13 * u, l.accent);
            right -= 18 * u;
        }
        if (icons) for (a.g.themes.items, 0..) |t, n| if (std.mem.eql(u8, t.name, s)) {
            // What it looks like.
            for ([_][]const u8{ "a.py", "a.rs", "a.zig" }) |name| if (a.g.iconFrom(a, n, name, null, @intFromFloat(16 * u))) |c| {
                right -= 20 * u;
                l.g.picture(c, right, q.y + (q.h - 16 * u) / 2);
            };
        };
        _ = l.text(.ui, l.size, .{ .x = q.x + 6 * u, .y = q.y, .w = right - q.x - 8 * u, .h = q.h }, .left, l.fg, s);
    }
    l.g.clip = gui.everywhere;
    if (total > view.h + 1) scrollbar(l, .{ .x = r.right() - 7 * u, .y = view.y, .w = 5 * u, .h = view.h }, p.menu_scroll, view.h, total, .choices);
}
