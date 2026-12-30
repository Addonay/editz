//! The settings window, drawn in pixels: pages and sections on the left, as
//! in Zed, and their controls on the right. `panel.zig` holds what it does.
const std = @import("std");
const ui = @import("../ui/ui.zig");
const gui = @import("../screen/gui.zig");
const panel = @import("panel.zig");
const settings = @import("settings.zig");
const theme = @import("../screen/theme.zig");
const syntax = @import("../syntax/syntax.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Rect = canvas.Rect;
const Color = canvas.Color;
const Page = settings.Page;

/// Text size in pixels.
pub fn textSize(a: *const App) f32 {
    if (a.set.ui_size > 0) return @floatFromInt(std.math.clamp(a.set.ui_size, 9, 48));
    return @max(@round(a.t.ch * 0.62), 11);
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
};

fn cut(r: Rect, left: f32, top: f32, right: f32, bottom: f32) Rect {
    return .{ .x = r.x + left, .y = r.y + top, .w = @max(r.w - left - right, 0), .h = @max(r.h - top - bottom, 0) };
}

pub fn draw(a: *App) void {
    const f = a.th;
    const u = unit(a);
    const l: Look = .{ .a = a, .g = &a.g, .u = u, .size = textSize(a), .small = textSize(a) * 0.86, .pop = f.pop, .fg = f.fg, .dim = f.pop.mix(f.fg, 0.72), .faint = f.pop.mix(f.fg, 0.5), .accent = f.accent, .line = f.pop.mix(f.fg, 0.11) };
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const w = @round(@min(W - 2 * a.t.cw, 1060 * u));
    const h = @round(@min(H - a.t.ch, 740 * u));
    const win: Rect = .{ .x = @round((W - w) / 2), .y = @round((H - h) / 2), .w = w, .h = h };
    l.g.surface(a, win, 10 * u);
    l.hit(win, .nothing);
    const nav_w: f32 = if (w > 640 * u) 226 * u else 0;
    if (nav_w > 0) nav(&l, .{ .x = win.x, .y = win.y, .w = nav_w, .h = h });
    body(&l, cut(win, nav_w, 0, 0, 0), nav_w == 0);
    if (a.panel.menu != null) menu(&l, win);
    if (a.panel.recording) |i| recorder(&l, win, i);
}

// ---- left side -------------------------------------------------------------

fn field(l: *const Look, r: Rect, in: *const ui.Input, focused: bool, hint: []const u8, sym: bool) void {
    const u = l.u;
    l.g.box(r, 5 * u, if (focused) l.pop.mix(l.accent, 0.55) else l.tone(0.17), l.pop.mix(l.a.th.bg, 0.75));
    var t = cut(r, 9 * u, 0, 8 * u, 0);
    if (sym) {
        l.g.sym(l.a, .search, .{ .x = t.x, .y = t.y, .w = 15 * u, .h = t.h }, 15 * u, l.faint);
        t = cut(t, 22 * u, 0, 0, 0);
    }
    const s = in.buf.items;
    if (s.len == 0) _ = l.text(.ui, l.size, t, .left, l.faint, hint);
    // Keep the end in view while typing.
    var from: usize = 0;
    while (from < in.cur and l.g.width(.ui, l.size, s[from..in.cur]) > t.w - 4 * u) from += @import("../screen/term.zig").decodeChar(s[from..]).len;
    const shown = s[from..];
    const n = l.g.faces.getPtrConst(.ui).fit(l.size, shown, t.w);
    if (in.all and s.len > 0 and focused) l.g.shape(.{ .x = t.x, .y = t.y + 6 * u, .w = l.g.width(.ui, l.size, shown[0..n]), .h = t.h - 12 * u }, 2 * u, l.pop.mix(l.accent, 0.4));
    _ = l.text(.ui, l.size, t, .left, l.fg, shown[0..n]);
    if (focused) l.g.shape(.{ .x = @round(t.x + l.g.width(.ui, l.size, s[from..in.cur])), .y = t.y + 6 * u, .w = @max(@round(1.5 * u), 1), .h = t.h - 12 * u }, 0, l.accent);
}

fn pageSym(p: Page) gui.Sym {
    return switch (p) {
        .general => .gear,
        .appearance => .palette,
        .keymap => .keyboard,
        .editor => .code,
        .git => .branch,
        .languages => .bolt,
        .files => .search,
        .window => .window,
        .panels => .layers,
    };
}

fn nav(l: *const Look, r: Rect) void {
    const p = &l.a.panel;
    const u = l.u;
    l.g.corners(cut(r, 1, 1, 0, 1), .{ 9 * u, 0, 0, 9 * u }, l.pop.mix(l.a.th.bg, 0.5));
    l.g.shape(.{ .x = r.right() - 1, .y = r.y + 1, .w = 1, .h = r.h - 2 }, 0, l.line);
    const in = cut(r, 10 * u, 12 * u, 10 * u, 10 * u);
    const find: Rect = .{ .x = in.x, .y = in.y, .w = in.w, .h = 32 * u };
    field(l, find, &p.query, !p.editing and p.recording == null and p.menu == null, "Search settings", true);
    l.hit(find, .search);
    var y = find.bottom() + 12 * u;
    const searching = p.query.buf.items.len > 0 and p.page != .keymap;
    const here: ?u8 = if (p.row < p.section.items.len) p.section.items[p.row] else null;
    for (std.enums.values(Page)) |x| {
        const on = x == p.page and !searching;
        const row: Rect = .{ .x = in.x, .y = y, .w = in.w, .h = 30 * u };
        if (row.bottom() > in.bottom()) break;
        if (on) l.g.shape(row, 5 * u, l.tone(0.1)) else if (l.has(.{ .page = x })) l.g.shape(row, 5 * u, l.tone(0.05));
        l.g.sym(l.a, pageSym(x), .{ .x = row.x + 7 * u, .y = row.y, .w = 17 * u, .h = row.h }, 17 * u, if (on) l.accent else l.faint);
        _ = l.text(if (on) .bold else .ui, l.size, cut(row, 32 * u, 0, 22 * u, 0), .left, if (on) l.fg else l.dim, settings.pageTitle(x));
        l.g.sym(l.a, if (on) .down else .right, .{ .x = row.right() - 20 * u, .y = row.y, .w = 14 * u, .h = row.h }, 13 * u, l.faint);
        l.hit(row, .{ .page = x });
        y = row.bottom() + 2 * u;
        if (!on) continue;
        // The sections of the open page.
        const top = y;
        for (settings.sections, 0..) |s, i| {
            if (s.page != x) continue;
            const sub: Rect = .{ .x = in.x + 26 * u, .y = y, .w = in.w - 26 * u, .h = 26 * u };
            if (sub.bottom() > in.bottom()) break;
            const now = here != null and here.? == i;
            if (l.has(.{ .section = i })) l.g.shape(sub, 5 * u, l.tone(0.05));
            _ = l.text(.ui, l.small, cut(sub, 10 * u, 0, 4 * u, 0), .left, if (now) l.accent else l.dim, s.title);
            l.hit(sub, .{ .section = i });
            y = sub.bottom();
        }
        l.g.shape(.{ .x = in.x + 15 * u, .y = top + 2 * u, .w = 1, .h = y - top - 4 * u }, 0, l.line);
        y += 5 * u;
    }
}

// ---- right side ------------------------------------------------------------

fn button(l: *const Look, right: f32, y: f32, h: f32, s: []const u8, act: panel.Act, strong: bool) Rect {
    const u = l.u;
    const w = @round(l.g.width(.ui, l.small, s) + 22 * u);
    const r: Rect = .{ .x = right - w, .y = y, .w = w, .h = h };
    const over = l.has(act);
    if (strong) l.g.shape(r, 5 * u, l.accent.mix(l.fg, if (over) 0.2 else 0)) else l.g.box(r, 5 * u, l.tone(0.2), l.tone(if (over) 0.12 else 0.04));
    _ = l.text(.ui, l.small, r, .center, if (strong) onAccent(l) else l.fg, s);
    l.hit(r, act);
    return r;
}
fn onAccent(l: *const Look) Color {
    return if (l.accent.luminance() > 0.5) .hex(0x101216) else .hex(0xffffff);
}

fn heightOf(l: *const Look, e: panel.Entry, i: usize) f32 {
    const p = &l.a.panel;
    return l.u * @as(f32, switch (e) {
        .setting, .text => 62,
        .theme => 126,
        .key => 34,
        .color => if (p.editing and i == p.row) 190 else 38,
    });
}

fn body(l: *const Look, r: Rect, narrow: bool) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    const side = 30 * u;
    // Heading.
    const head = cut(.{ .x = r.x, .y = r.y, .w = r.w, .h = 56 * u }, side, 0, 14 * u, 0);
    const shut: Rect = .{ .x = head.right() - 28 * u, .y = head.y + 14 * u, .w = 28 * u, .h = 28 * u };
    if (l.has(.close)) l.g.shape(shut, 5 * u, l.tone(0.12));
    l.g.sym(a, .close, shut, 16 * u, l.dim);
    l.hit(shut, .close);
    const file = button(l, shut.x - 8 * u, shut.y, shut.h, "Edit in settings.json", .file, false);
    const searching = p.query.buf.items.len > 0 and p.page != .keymap;
    const title = if (searching) a.print("{d} result{s} for “{s}”", .{ p.entries.items.len, if (p.entries.items.len == 1) "" else "s", p.query.buf.items }) else settings.pageTitle(p.page);
    if (narrow) {
        field(l, .{ .x = head.x, .y = shut.y, .w = @max(file.x - head.x - 10 * u, 60 * u), .h = shut.h }, &p.query, !p.editing and p.recording == null and p.menu == null, title, true);
    } else _ = l.text(.bold, l.size * 1.2, cut(head, 0, 0, head.right() - file.x + 12 * u, 0), .left, l.fg, title);
    l.g.shape(.{ .x = r.x, .y = head.bottom() - 1, .w = r.w - 1, .h = 1 }, 0, l.line);

    // Hints, or what just happened.
    const foot: Rect = cut(r, side, r.h - 34 * u, side, 0);
    l.g.shape(.{ .x = r.x, .y = foot.y, .w = r.w - 1, .h = 1 }, 0, l.line);
    if (a.msg_len > 0) {
        _ = l.text(.ui, l.small, foot, .left, if (a.msg_bad) a.th.warn else l.fg, a.msg[0..a.msg_len]);
    } else hints(l, foot);

    var view = cut(r, side, 56 * u, side, 34 * u);
    const items = p.entries.items;
    if (p.page == .keymap and !searching) view = keyHead(l, view);
    if (items.len == 0) {
        _ = l.text(.ui, l.size, .{ .x = view.x, .y = view.y + 60 * u, .w = view.w, .h = 24 * u }, .center, l.dim, "Nothing found");
        _ = l.text(.ui, l.small, .{ .x = view.x, .y = view.y + 86 * u, .w = view.w, .h = 20 * u }, .center, l.faint, "Try a shorter or different word");
        return;
    }

    // Place everything first, so that the selected row can be scrolled to.
    const at = a.frame.allocator().alloc(Rect, items.len) catch return;
    const table = p.page == .keymap and !searching;
    var y: f32 = 0;
    var column: usize = 0;
    var last: ?u8 = null;
    var heading_y: f32 = 0;
    const gap = 12 * u;
    const cols: f32 = panel.card_columns;
    for (items, at, 0..) |e, *q, i| {
        const h = heightOf(l, e, i);
        const sec = p.section.items[i];
        if (column > 0 and (e != .theme or last != sec)) {
            y += 126 * u + gap;
            column = 0;
        }
        if (last != sec and !table) {
            y += if (last == null) 14 * u else 26 * u;
            if (i <= p.row) heading_y = y;
            y += 34 * u;
        }
        last = sec;
        if (e == .theme) {
            const cw = (view.w - gap * (cols - 1)) / cols;
            q.* = .{ .x = view.x + (cw + gap) * @as(f32, @floatFromInt(column)), .y = y, .w = cw, .h = h };
            column += 1;
            if (column == panel.card_columns) {
                column = 0;
                y += h + gap;
            }
            continue;
        }
        q.* = .{ .x = view.x, .y = y, .w = view.w, .h = h };
        y += h;
    }
    if (column > 0) y += 126 * u + gap;
    const total = y + 20 * u;
    if (p.to_heading) p.scroll = heading_y - 10 * u else if (p.follow) {
        const q = at[p.row];
        // The heading comes along with the first row of a section.
        const first = p.row == 0 or p.section.items[p.row] != p.section.items[p.row - 1];
        const top = if (first and !table) heading_y - 10 * u else q.y - 6 * u;
        if (top < p.scroll) p.scroll = top;
        if (q.bottom() + 8 * u > p.scroll + view.h) p.scroll = q.bottom() + 8 * u - view.h;
    }
    p.to_heading = false;
    p.follow = false;
    p.scroll = @round(std.math.clamp(p.scroll, 0, @max(total - view.h, 0)));

    l.g.clip = .{ .x = r.x, .y = view.y, .w = r.w - 1, .h = view.h };
    defer l.g.clip = gui.everywhere;
    last = null;
    for (items, at, 0..) |e, q0, i| {
        const sec = p.section.items[i];
        var q = q0;
        q.y += view.y - p.scroll;
        const new = last != sec;
        last = sec;
        if (q.y > view.bottom() + 40 * u) break;
        if (new and !table and q.y > view.y - 40 * u) {
            const s = settings.sections[sec];
            const hr: Rect = .{ .x = view.x, .y = q.y - 34 * u, .w = view.w, .h = 24 * u };
            const n = l.text(.bold, l.size * 1.04, hr, .left, l.fg, s.title);
            if (searching) _ = l.text(.ui, l.small, cut(hr, n + 10 * u, 0, 0, 0), .left, l.faint, settings.pageTitle(s.page));
        }
        if (q.bottom() < view.y) continue;
        const on = i == p.row;
        switch (e) {
            .theme => |t| card(l, q, i, a.themes.items[t], on),
            .key => |k| keyRow(l, q, i, k, on),
            .color => |c| colorRow(l, q, i, c, on),
            .setting, .text => {
                const pill = cut(q, -12 * u, 3 * u, -12 * u, 3 * u);
                if (on) l.g.shape(pill, 6 * u, l.tone(0.05)) else if (l.has(.{ .row = i })) l.g.shape(pill, 6 * u, l.tone(0.025));
                if (!new) l.g.shape(.{ .x = q.x, .y = q.y, .w = q.w, .h = 1 }, 0, l.line);
                l.hit(pill, .{ .row = i });
                const used = if (e == .text) dropdown(l, q, i, e.text) else control(l, q, i, settings.infos[e.setting]);
                const words = if (e == .text) settings.textTitle(e.text) else [2][]const u8{ settings.infos[e.setting].title, settings.infos[e.setting].about };
                const room = cut(q, 0, 0, used + 20 * u, 0);
                const n = l.text(.ui, l.size, .{ .x = room.x, .y = room.y + 11 * u, .w = room.w - 26 * u, .h = 21 * u }, .left, l.fg, words[0]);
                undo(l, .{ .x = room.x + n + 6 * u, .y = room.y + 11 * u, .w = 20 * u, .h = 21 * u }, i);
                _ = l.text(.ui, l.small, .{ .x = room.x, .y = room.y + 32 * u, .w = room.w, .h = 18 * u }, .left, l.faint, words[1]);
            },
        }
    }
    l.g.clip = gui.everywhere;
    if (total > view.h) scrollbar(l, .{ .x = r.right() - 9 * u, .y = view.y + 4 * u, .w = 4 * u, .h = view.h - 8 * u }, p.scroll, view.h, total, .settings);
}

fn scrollbar(l: *const Look, r: Rect, at: f32, seen: f32, total: f32, of: @FieldType(ui.BarId, "of")) void {
    const h = @max(r.h * seen / total, 24 * l.u);
    const thumb: Rect = .{ .x = r.x, .y = r.y + (r.h - h) * at / @max(total - seen, 1), .w = r.w, .h = h };
    const id: ui.BarId = .{ .of = of };
    const on = l.a.hovered(.{ .bar = id }) or (l.a.drag == .bar and l.a.held.of == of);
    l.g.shape(thumb, r.w / 2, l.tone(if (on) 0.45 else 0.24));
    const wide: Rect = .{ .x = r.x - 4 * l.u, .y = r.y, .w = r.w + 8 * l.u, .h = r.h };
    l.a.noteBar(.{ .id = id, .track = r, .thumb = thumb, .max = total - seen, .across = false });
    l.g.hit(wide, .{ .bar = id });
}

fn hints(l: *const Look, r: Rect) void {
    const p = &l.a.panel;
    const u = l.u;
    const now = panel.current(l.a);
    const all: []const [2][]const u8 = if (p.typing)
        &.{ .{ "0–9", "type a value" }, .{ "↑↓", "change" }, .{ "Enter", "done" }, .{ "Tab", "next number" }, .{ "Esc", "cancel" } }
    else if (p.editing)
        &.{ .{ "↑↓", "slider" }, .{ "←→", "adjust" }, .{ "0–f", "type a value" }, .{ "Enter", "done" } }
    else if (now != null and now.? == .key)
        &.{ .{ "↑↓", "move" }, .{ "Enter", "change key" }, .{ "Del", "reset" }, .{ "Tab", "next page" }, .{ "Esc", "close" } }
    else
        &.{ .{ "↑↓", "move" }, .{ "←→", "change" }, .{ "Enter", "choose" }, .{ "Del", "reset" }, .{ "Tab", "next page" }, .{ "Esc", "close" } };
    var x = r.x;
    for (all) |h| {
        const kw = l.g.width(.ui, l.small, h[0]) + 10 * u;
        const tw = l.g.width(.ui, l.small, h[1]);
        if (x + kw + tw + 6 * u > r.right()) break;
        l.g.shape(.{ .x = x, .y = r.y + 8 * u, .w = kw, .h = r.h - 16 * u }, 3 * u, l.tone(0.1));
        _ = l.text(.ui, l.small, .{ .x = x, .y = r.y, .w = kw + 1, .h = r.h }, .center, l.dim, h[0]);
        x += kw + 6 * u;
        _ = l.text(.ui, l.small, .{ .x = x, .y = r.y, .w = tw + 2, .h = r.h }, .left, l.faint, h[1]);
        x += tw + 18 * u;
    }
}

/// An arrow back to the default, on what differs from it.
fn undo(l: *const Look, r: Rect, i: usize) void {
    if (!panel.isChanged(l.a, l.a.panel.entries.items[i])) return;
    const over = l.has(.{ .reset = i });
    if (over) l.g.shape(r, 4 * l.u, l.tone(0.14));
    l.g.sym(l.a, .reset, r, 14 * l.u, if (over) l.fg else l.accent);
    l.hit(r, .{ .reset = i });
}

/// The control of a setting at the right end of its row; returns its width.
fn control(l: *const Look, q: Rect, i: usize, s: settings.Info) f32 {
    const u = l.u;
    const v = settings.get(&l.a.set, s.field);
    const mid = q.y + q.h / 2;
    if (settings.isToggle(s)) {
        const act: panel.Act = .{ .option = .{ .row = i, .n = 0 } };
        const h = @round(20 * u);
        const r: Rect = .{ .x = q.right() - 36 * u, .y = @round(mid - h / 2), .w = 36 * u, .h = h };
        const over = l.has(act);
        l.g.shape(r, h / 2, if (v != 0) l.accent.mix(l.fg, if (over) 0.15 else 0) else l.tone(if (over) 0.32 else 0.24));
        const d = h - @round(6 * u);
        const in = (h - d) / 2;
        l.g.shape(.{ .x = if (v != 0) r.right() - d - in else r.x + in, .y = r.y + in, .w = d, .h = d }, d / 2, if (v != 0) onAccent(l) else l.tone(0.85));
        l.hit(cut(r, -6 * u, -6 * u, -6 * u, -6 * u), act);
        return r.w;
    }
    const h = @round(30 * u);
    if (s.labels.len > 0) {
        var w: f32 = 6 * u;
        for (s.labels) |t| w += @round(l.g.width(.ui, l.small, t) + 20 * u);
        const r: Rect = .{ .x = @round(q.right() - w), .y = @round(mid - h / 2), .w = w, .h = h };
        l.g.box(r, 6 * u, l.tone(0.15), l.pop.mix(l.a.th.bg, 0.75));
        var x = r.x + 3 * u;
        for (s.labels, 0..) |t, n| {
            const c: Rect = .{ .x = x, .y = r.y + 3 * u, .w = @round(l.g.width(.ui, l.small, t) + 20 * u), .h = h - 6 * u };
            const act: panel.Act = .{ .option = .{ .row = i, .n = n } };
            const on = v == n;
            if (on) l.g.shape(c, 4 * u, l.pop.mix(l.accent, 0.34)) else if (l.has(act)) l.g.shape(c, 4 * u, l.tone(0.09));
            _ = l.text(.ui, l.small, c, .center, if (on) l.fg else l.dim, t);
            l.hit(c, act);
            x += c.w;
        }
        return w;
    }
    const p = &l.a.panel;
    const typing = p.typing and p.row == i;
    const value = if (typing) p.number.buf.items else l.a.print("{s}{s}", .{ s.show(l.a.frame.allocator(), v), if (v == 0 and s.zero.len > 0) "" else s.unit });
    const inner = @round(@max(l.g.width(.ui, l.small, value) + 20 * u, 64 * u));
    const b = @round(30 * u);
    const r: Rect = .{ .x = q.right() - inner - 2 * b, .y = @round(mid - h / 2), .w = inner + 2 * b, .h = h };
    l.g.box(r, 6 * u, if (typing) l.pop.mix(l.accent, 0.6) else l.tone(0.15), l.pop.mix(l.a.th.bg, 0.75));
    for ([_]bool{ false, true }) |more| {
        const c: Rect = .{ .x = if (more) r.right() - b else r.x, .y = r.y, .w = b, .h = h };
        const act: panel.Act = .{ .step = .{ .row = i, .up = more } };
        const stuck = if (more) v >= s.max else v <= s.min;
        if (l.has(act) and !stuck) l.g.shape(c.inset(3 * u), 4 * u, l.tone(0.12));
        l.g.sym(l.a, if (more) .plus else .minus, c, 14 * u, if (stuck) l.tone(0.25) else l.dim);
        l.g.shape(.{ .x = if (more) c.x else c.right() - 1, .y = c.y + 1, .w = 1, .h = h - 2 }, 0, l.tone(0.1));
        l.hit(c, act);
    }
    const mid_box = cut(r, b, 0, b, 0);
    const act: panel.Act = .{ .number = i };
    if (!typing and l.has(act)) l.g.shape(cut(mid_box, 1, 3 * u, 1, 3 * u), 3 * u, l.tone(0.08));
    const vw = l.g.width(.ui, l.small, value);
    const vx = @round(mid_box.x + (mid_box.w - vw) / 2);
    if (typing and p.number.all) l.g.shape(.{ .x = vx - 2 * u, .y = r.y + 6 * u, .w = vw + 4 * u, .h = h - 12 * u }, 2 * u, l.pop.mix(l.accent, 0.4));
    _ = l.text(.ui, l.small, mid_box, .center, l.fg, value);
    if (typing) l.g.shape(.{ .x = @round(vx + l.g.width(.ui, l.small, value[0..p.number.cur])), .y = r.y + 6 * u, .w = @max(@round(1.5 * u), 1), .h = h - 12 * u }, 0, l.accent);
    l.hit(mid_box, act);
    return r.w;
}

fn dropdown(l: *const Look, q: Rect, i: usize, t: settings.Text) f32 {
    const u = l.u;
    const h = @round(30 * u);
    const w = @min(270 * u, q.w * 0.5);
    const r: Rect = .{ .x = q.right() - w, .y = @round(q.y + (q.h - h) / 2), .w = w, .h = h };
    l.g.box(r, 6 * u, if (l.a.panel.menu == t) l.pop.mix(l.accent, 0.6) else l.tone(0.15), if (l.has(.{ .row = i })) l.tone(0.08) else l.pop.mix(l.a.th.bg, 0.75));
    _ = l.text(.ui, l.small, cut(r, 11 * u, 0, 28 * u, 0), .left, l.fg, panel.textValue(l.a, t));
    l.g.sym(l.a, .down, .{ .x = r.right() - 25 * u, .y = r.y, .w = 16 * u, .h = h }, 14 * u, l.dim);
    return w;
}

// ---- themes and colours ----------------------------------------------------

/// A theme as a small editor window with a few words of code.
fn card(l: *const Look, q: Rect, i: usize, t: theme.Spec, on: bool) void {
    const a = l.a;
    const u = l.u;
    const chosen = std.mem.eql(u8, t.name, a.store.theme);
    const th = theme.Theme.init(a.base(), t, true, a.store.colorsOf(t.name), false, a.set.side_card);
    const over = l.has(.{ .row = i });
    const r: Rect = cut(q, 0, 0, 0, 26 * u);
    if (on or chosen) l.g.shape(r, 7 * u, if (on) l.accent else l.pop.mix(l.accent, 0.5)) else l.g.shape(r, 7 * u, l.tone(if (over) 0.35 else 0.18));
    const in = r.inset(@max(@round(if (on) 2 * u else 1), 1));
    l.g.shape(in, 6 * u, th.bg);
    // A sidebar, then four lines made of bars.
    const bar_w = in.w * 0.22;
    l.g.corners(.{ .x = in.x, .y = in.y, .w = bar_w, .h = in.h }, .{ 6 * u, 0, 0, 6 * u }, th.card);
    for ([_]f32{ 0.55, 0.7, 0.45, 0.62 }, 0..) |n, k| {
        const y = in.y + (14 + 17 * @as(f32, @floatFromInt(k))) * u;
        l.g.shape(.{ .x = in.x + 8 * u, .y = y, .w = (bar_w - 16 * u) * n / 0.7, .h = 4 * u }, 2 * u, th.card.mix(th.fg, if (k == 1) 0.7 else 0.35));
    }
    const Bit = struct { theme.Role, f32 };
    const lines = [_][]const Bit{
        &.{ .{ .keyword, 0.14 }, .{ .function, 0.2 }, .{ .variable, 0.1 }, .{ .type, 0.16 } },
        &.{ .{ .keyword, 0.12 }, .{ .variable, 0.16 }, .{ .string, 0.3 } },
        &.{ .{ .keyword, 0.1 }, .{ .function, 0.18 }, .{ .number, 0.1 }, .{ .constant, 0.13 } },
        &.{.{ .comment, 0.5 }},
    };
    const x0 = in.x + bar_w + 12 * u;
    const room = in.right() - x0 - 8 * u;
    for (lines, 0..) |bits, k| {
        const y = in.y + (14 + 17 * @as(f32, @floatFromInt(k))) * u;
        var x = x0 + (if (k == 1 or k == 2) 12 * u else 0);
        for (bits) |b| {
            const w = room * b[1];
            l.g.shape(.{ .x = x, .y = y, .w = w, .h = 5 * u }, 2.5 * u, th.roles.get(b[0]));
            x += w + 6 * u;
        }
    }
    if (chosen) {
        const d = 20 * u;
        const c: Rect = .{ .x = in.right() - d - 7 * u, .y = in.bottom() - d - 7 * u, .w = d, .h = d };
        l.g.shape(c, d / 2, l.accent);
        l.g.sym(a, .check, c, 14 * u, onAccent(l));
    }
    const name: Rect = .{ .x = r.x + 2 * u, .y = r.bottom() + 3 * u, .w = r.w - 4 * u, .h = 22 * u };
    const zed = std.mem.eql(u8, t.from, "From Zed");
    const tag: f32 = if (zed) l.g.width(.ui, l.small, "Zed") + 8 * u else 0;
    _ = l.text(if (chosen) .bold else .ui, l.small, cut(name, 0, 0, tag, 0), .left, if (on or chosen) l.fg else l.dim, t.name);
    if (zed) _ = l.text(.ui, l.small, name, .right, l.faint, "Zed");
    l.hit(q, .{ .row = i });
}

fn colorRow(l: *const Look, q: Rect, i: usize, role: theme.Role, on: bool) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    const c = a.th.roles.get(role);
    const open = on and p.editing;
    const pill = cut(q, -12 * u, 1, -12 * u, 1);
    if (on) l.g.shape(pill, 6 * u, l.tone(0.05)) else if (l.has(.{ .row = i })) l.g.shape(pill, 6 * u, l.tone(0.025));
    const row: Rect = .{ .x = q.x, .y = q.y, .w = q.w, .h = 38 * u };
    l.hit(cut(pill, 0, 0, 0, pill.h - row.h), .{ .row = i });
    l.g.box(.{ .x = row.x, .y = row.y + 9 * u, .w = 32 * u, .h = 20 * u }, 4 * u, l.tone(0.35), c);
    const n = l.text(.ui, l.size, cut(row, 46 * u, 0, 130 * u, 0), .left, if (on) l.fg else l.dim, theme.roleTitle(role));
    undo(l, .{ .x = row.x + 52 * u + n, .y = row.y + 9 * u, .w = 20 * u, .h = 20 * u }, i);
    var tmp: [7]u8 = undefined;
    if (!open) {
        _ = l.text(.code, l.small, row, .right, l.faint, a.print("{s}", .{panel.hexOf(c, &tmp)}));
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
    field(l, hex, &p.hex, true, "#rrggbb", false);
    l.hit(hex, .hex);
    const ground = role == .background or role == .panel or role == .current_line or role == .selection or role == .match;
    const ratio = theme.contrast(c, if (ground) a.th.fg else a.th.bg);
    _ = l.text(.ui, l.small, .{ .x = area.x, .y = hex.bottom() + 6 * u, .w = big.w, .h = 18 * u }, .left, if (ratio < 3) a.th.warn else l.faint, a.print("{d:.1}:1 {s}", .{ ratio, if (ratio < 3) "hard to read" else "contrast" }));
    const names = [_][]const u8{ "Hue", "Saturation", "Lightness" };
    const lane = cut(area, big.w + 34 * u, 0, 4 * u, 0);
    for (names, 0..) |s, k| {
        const y = area.y + 42 * u * @as(f32, @floatFromInt(k));
        const now = p.bar == k;
        const top: Rect = .{ .x = lane.x, .y = y, .w = lane.w, .h = 18 * u };
        _ = l.text(.ui, l.small, top, .left, if (now) l.accent else l.dim, s);
        _ = l.text(.ui, l.small, top, .right, l.faint, if (k == 0) a.print("{d:.0}°", .{p.hsl[0] * 360}) else a.print("{d:.0}%", .{p.hsl[k] * 100}));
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

// ---- keys ------------------------------------------------------------------

const key_columns = [_]f32{ 0.44, 0.36, 0.2 };

/// Filters and column names; returns what is left for the rows.
fn keyHead(l: *const Look, v: Rect) Rect {
    const u = l.u;
    const p = &l.a.panel;
    var x = v.x;
    for ([_]panel.Filter{ .all, .changed, .unset }, [_][]const u8{ "All", "Changed by you", "Without a key" }) |k, s| {
        const w = @round(l.g.width(.ui, l.small, s) + 22 * u);
        const r: Rect = .{ .x = x, .y = v.y + 12 * u, .w = w, .h = 26 * u };
        const on = p.filter == k;
        l.g.box(r, 13 * u, if (on) l.pop.mix(l.accent, 0.6) else l.tone(0.16), if (on) l.pop.mix(l.accent, 0.22) else if (l.has(.{ .filter = k })) l.tone(0.08) else l.pop);
        _ = l.text(.ui, l.small, r, .center, if (on) l.fg else l.dim, s);
        l.hit(r, .{ .filter = k });
        x += w + 8 * u;
    }
    _ = l.text(.ui, l.small, .{ .x = x, .y = v.y + 12 * u, .w = v.right() - x, .h = 26 * u }, .right, l.faint, l.a.print("{d} commands", .{p.entries.items.len}));
    const row: Rect = .{ .x = v.x, .y = v.y + 48 * u, .w = v.w, .h = 28 * u };
    var cx = row.x + 10 * u;
    for ([_][]const u8{ "Action", "Keystrokes", "Source" }, key_columns) |s, k| {
        const w = (row.w - 20 * u) * k;
        _ = l.text(.bold, l.small, .{ .x = cx, .y = row.y, .w = w, .h = row.h }, .left, l.dim, s);
        cx += w;
    }
    l.g.shape(.{ .x = row.x, .y = row.bottom() - 1, .w = row.w, .h = 1 }, 0, l.tone(0.18));
    return cut(v, 0, 76 * u, 0, 0);
}

fn chips(l: *const Look, r: Rect, b: settings.Bind) f32 {
    const u = l.u;
    const s = settings.bindName(l.a.frame.allocator(), b);
    var x = r.x;
    var rest = s;
    while (rest.len > 0) {
        // The key itself can be a plus.
        const end = std.mem.findScalarPos(u8, rest, 1, '+') orelse rest.len;
        const w = @round(@max(l.g.width(.ui, l.small, rest[0..end]) + 12 * u, 22 * u));
        if (x + w > r.right()) break;
        const c: Rect = .{ .x = x, .y = r.y, .w = w, .h = r.h };
        l.g.shape(c, 4 * u, l.tone(0.26));
        l.g.shape(.{ .x = c.x + 1, .y = c.y + 1, .w = c.w - 2, .h = c.h - 1 - @max(@round(2 * u), 1) }, 3 * u, l.tone(0.11));
        _ = l.text(.ui, l.small, .{ .x = c.x, .y = c.y - 0.5 * u, .w = c.w + 1, .h = c.h }, .center, l.fg, rest[0..end]);
        x += w + 3 * u;
        rest = if (end < rest.len) rest[end + 1 ..] else "";
    }
    return x - r.x;
}

fn keyRow(l: *const Look, q: Rect, i: usize, k: usize, on: bool) void {
    const a = l.a;
    const u = l.u;
    const cmd = ui.commands[k];
    if (on) l.g.shape(q, 4 * u, l.pop.mix(l.accent, 0.2)) else if (l.has(.{ .row = i })) l.g.shape(q, 4 * u, l.tone(0.07)) else if (i % 2 == 1) l.g.shape(q, 4 * u, l.tone(0.028));
    l.hit(q, .{ .row = i });
    const in = cut(q, 10 * u, 0, 10 * u, 0);
    _ = l.text(.ui, l.size, .{ .x = in.x, .y = in.y, .w = in.w * key_columns[0] - 10 * u, .h = in.h }, .left, if (on) l.fg else l.fg.mix(l.pop, 0.15), cmd.title);
    const from = in.x + in.w * key_columns[0];
    const room = in.w * key_columns[1] - 10 * u;
    const keys = a.keysOf(cmd.cmd);
    var x: f32 = 0;
    for (keys) |b| {
        if (x > room - 60 * u) break;
        x += chips(l, .{ .x = from + x, .y = q.y + 6 * u, .w = room - x, .h = q.h - 12 * u }, b) + 9 * u;
    }
    if (keys.len == 0) _ = l.text(.ui, l.small, .{ .x = from, .y = q.y, .w = room, .h = q.h }, .left, l.faint, "No key");
    const own = panel.isChanged(a, a.panel.entries.items[i]);
    const sx = in.x + in.w * (key_columns[0] + key_columns[1]);
    const n = l.text(.ui, l.small, .{ .x = sx, .y = q.y, .w = in.right() - sx, .h = q.h }, .left, if (own) l.accent else l.faint, if (own) "You" else "Default");
    undo(l, .{ .x = sx + n + 6 * u, .y = q.y + 7 * u, .w = 20 * u, .h = 20 * u }, i);
    if (on or l.has(.{ .row = i })) l.g.sym(a, .pencil, .{ .x = in.right() - 16 * u, .y = q.y, .w = 16 * u, .h = q.h }, 15 * u, l.dim);
}

/// Asks for a new key.
fn recorder(l: *const Look, win: Rect, i: usize) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    l.g.shape(win, 10 * u, a.th.bg.alpha(0.6));
    l.hit(win, .cancel_key);
    const w = @min(430 * u, win.w - 40 * u);
    const r: Rect = .{ .x = @round(win.x + (win.w - w) / 2), .y = @round(win.y + win.h * 0.24), .w = w, .h = 232 * u };
    l.g.surface(a, r, 9 * u);
    l.hit(r, .nothing);
    const in = cut(r, 20 * u, 16 * u, 20 * u, 16 * u);
    _ = l.text(.bold, l.size * 1.08, .{ .x = in.x, .y = in.y, .w = in.w, .h = 24 * u }, .left, l.fg, ui.commands[i].title);
    _ = l.text(.ui, l.small, .{ .x = in.x, .y = in.y + 25 * u, .w = in.w, .h = 20 * u }, .left, l.faint, "Press the keys you want to use");
    const box: Rect = .{ .x = in.x, .y = in.y + 56 * u, .w = in.w, .h = 56 * u };
    l.g.box(box, 7 * u, l.pop.mix(l.accent, 0.65), l.pop.mix(a.th.bg, 0.8));
    var note: []const u8 = "";
    var bad = false;
    if (p.draft) |b| {
        const s = settings.bindName(a.frame.allocator(), b);
        // Measure by drawing nothing: chips are as wide as their text.
        var total: f32 = -3 * u;
        var it = std.mem.splitScalar(u8, s, '+');
        while (it.next()) |x| total += @max(l.g.width(.ui, l.small, x) + 12 * u, 22 * u) + 3 * u;
        _ = chips(l, .{ .x = @round(box.x + (box.w - total) / 2), .y = box.y + 15 * u, .w = box.w, .h = 26 * u }, b);
        if (panel.takenFrom(a, i, b)) |c| {
            note = a.print("Takes it from “{s}”", .{ui.titleOf(c)});
            bad = true;
        }
    } else _ = l.text(.ui, l.size, box, .center, l.faint, "Waiting for a key…");
    if (note.len == 0 and a.msg_len > 0) {
        note = a.msg[0..a.msg_len];
        bad = a.msg_bad;
    }
    if (note.len > 0) {
        const line: Rect = .{ .x = in.x, .y = box.bottom() + 8 * u, .w = in.w, .h = 20 * u };
        l.g.sym(a, if (bad) .warning else .info, .{ .x = line.x, .y = line.y, .w = 16 * u, .h = line.h }, 15 * u, if (bad) a.th.warn else l.dim);
        _ = l.text(.ui, l.small, cut(line, 22 * u, 0, 0, 0), .left, if (bad) a.th.warn else l.dim, note);
    }
    const y = in.bottom() - 30 * u;
    const save = button(l, in.right(), y, 30 * u, "Save", .save_key, p.draft != null);
    const cancel = button(l, save.x - 8 * u, y, 30 * u, "Cancel", .cancel_key, false);
    if (a.keysOf(ui.commands[i].cmd).len > 0) {
        const s = "Remove key";
        _ = button(l, @min(in.x + l.g.width(.ui, l.small, s) + 22 * u, cancel.x - 8 * u), y, 30 * u, s, .clear_key, false);
    }
}

// ---- menus -----------------------------------------------------------------

fn menu(l: *const Look, win: Rect) void {
    const a = l.a;
    const p = &a.panel;
    const u = l.u;
    const t = p.menu.?;
    l.hit(win, .menu_close);
    // Under its control, or above when there is no room.
    var anchor = win.y + 120 * u;
    for (a.g.hits.items) |h| if (h.act == .panel and h.act.panel == .row and h.act.panel.row == p.row) {
        anchor = h.r.bottom();
    };
    const w = @min(340 * u, win.w - 40 * u);
    const row_h = 32 * u;
    const count: f32 = @floatFromInt(@max(p.menu_items.items.len, 1));
    const h = 48 * u + @min(count, 9) * row_h + 6 * u;
    const y = if (anchor + h < win.bottom() - 8 * u) anchor - 8 * u else @max(win.bottom() - h - 10 * u, win.y + 8 * u);
    const r: Rect = .{ .x = @round(win.right() - w - 30 * u), .y = @round(y), .w = w, .h = h };
    l.g.surface(a, r, 8 * u);
    l.hit(r, .nothing);
    field(l, .{ .x = r.x + 8 * u, .y = r.y + 8 * u, .w = r.w - 16 * u, .h = 32 * u }, &p.menu_in, true, if (t == .icon_theme) "Find an icon theme" else "Find a font", true);
    const view = cut(r, 6 * u, 48 * u, 6 * u, 6 * u);
    const items = p.menu_items.items;
    if (items.len == 0) {
        _ = l.text(.ui, l.small, view, .center, l.faint, "Nothing found");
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
    const now = panel.textValue(a, t);
    const first: usize = @intFromFloat(p.menu_scroll / row_h);
    for (items[first..@min(items.len, first + 11)], first..) |s, i| {
        const q: Rect = .{ .x = view.x, .y = view.y + row_h * @as(f32, @floatFromInt(i)) - p.menu_scroll, .w = view.w, .h = row_h };
        if (i == p.menu_row) l.g.shape(q, 5 * u, l.pop.mix(l.accent, 0.28)) else if (l.has(.{ .menu = i })) l.g.shape(q, 5 * u, l.tone(0.08));
        l.hit(q, .{ .menu = i });
        var right = q.right() - 8 * u;
        if (std.mem.eql(u8, s, now)) {
            l.g.sym(a, .check, .{ .x = right - 16 * u, .y = q.y, .w = 16 * u, .h = q.h }, 15 * u, l.accent);
            right -= 22 * u;
        }
        if (t == .icon_theme) for (a.g.themes.items, 0..) |x, n| if (std.mem.eql(u8, x.name, s)) {
            // What it looks like.
            for ([_][]const u8{ "a.py", "a.rs", "a.zig" }) |name| if (a.g.iconFrom(a, n, name, null, @intFromFloat(17 * u))) |c| {
                right -= 23 * u;
                l.g.picture(c, right, q.y + (q.h - 17 * u) / 2);
            };
        };
        _ = l.text(.ui, l.small, .{ .x = q.x + 9 * u, .y = q.y, .w = right - q.x - 14 * u, .h = q.h }, .left, if (i == p.menu_row) l.fg else l.dim, s);
    }
    l.g.clip = gui.everywhere;
    if (total > view.h) scrollbar(l, .{ .x = r.right() - 5 * u, .y = view.y, .w = 3 * u, .h = view.h }, p.menu_scroll, view.h, total, .choices);
}
