//! Scrollbars and the wheel.
const std = @import("std");
const terminal = @import("../project/terminal.zig");
const view = @import("../preview/view.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const doc_mod = @import("../text/doc.zig");
const folding = @import("../text/rows.zig");
const Doc = doc_mod.Doc;
const runner = @import("../project/run.zig");
const window = @import("../settings/window.zig");
const pages = @import("../preview/page.zig");
const pdf = @import("../preview/pdf.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const table = @import("../preview/table.zig");
const notebook = @import("../notebook/notebook.zig");
const Rect = canvas.Rect;

const Act = @import("ui.zig").Act;
const App = @import("ui.zig").App;
const Bar = @import("ui.zig").Bar;
const BarId = @import("ui.zig").BarId;
const Box = @import("ui.zig").Box;

/// Draw a scrollbar in `track` and let it be dragged. It stands for
/// `value` of `max`, and `share` of everything can be seen.
pub fn addBar(a: *App, id: BarId, track: Rect, across: bool, value: usize, max: usize, share: f32) void {
    a.addBarAt(id, track, across, @floatFromInt(value), max, share);
}
/// The same for what can stop between two of them.
pub fn addBarAt(a: *App, id0: BarId, track: Rect, across: bool, value: f32, max: usize, share: f32) void {
    const always = id0.of == .tree or id0.of == .tree_x or id0.of == .git;
    var id = id0;
    if (a.drawing) |v| id.pane = v.slot;
    if (max == 0 or (!a.set.scrollbar and !always)) return;
    const k = a.u();
    const top: f32 = @floatFromInt(max);
    const at = @min(value / top, 1);
    const long = if (across) track.w else track.h;
    const size = std.math.clamp(long * share, @min(a.p.text.ch, long), long);
    const thick = if (a.t.graphics) @max(2.5 * k, 3) else if (across) track.h else track.w;
    const thumb: Rect = if (across)
        .{ .x = track.x + (track.w - size) * at, .y = track.y + (track.h - thick) / 2, .w = size, .h = thick }
    else
        .{ .x = if (a.t.graphics) track.x + track.w * 0.3 else track.x, .y = track.y + (track.h - size) * at, .w = thick, .h = size };
    const on = a.hovered(.{ .bar = id }) or (a.drag == .bar and std.meta.eql(a.held, id));
    a.shape(if (always) .tree else .thumb, thumb, if (a.t.graphics) @splat(thick / 2) else @splat(0), a.th.bg.mix(a.th.fg, if (on) 0.55 else 0.3));
    a.noteBar(.{ .id = id, .track = track, .thumb = thumb, .max = top, .across = across });
    a.hitRect(track, .{ .bar = id });
}
/// For bars that are drawn elsewhere.
pub fn noteBar(a: *App, b: Bar) void {
    a.bars.append(a.gpa, b) catch {};
}
/// Where a bar below `line` goes.
pub fn below(a: *const App, line: Box) Rect {
    const r = a.px(line);
    if (!a.t.graphics) return r;
    const k = a.u();
    return .{ .x = r.x, .y = r.y - 2.5 * k, .w = r.w, .h = 8 * k };
}

/// Where a bar at the right of a view goes, down to the end of the view.
pub fn column(a: *const App, b: Box) Rect {
    const r = a.px(b);
    return .{ .x = r.right() - a.p.text.cw, .y = r.y, .w = a.p.text.cw, .h = a.p.floor - r.y };
}
/// Where a bar at the bottom of a view goes, whose last row is `line`.
pub fn lane(a: *const App, line: Box) Rect {
    const r = a.px(line);
    if (!a.t.graphics) return r;
    const h = 8 * a.u();
    return .{ .x = r.x, .y = a.p.floor - h, .w = r.w, .h = h };
}

pub fn barOf(a: *const App, id: BarId) ?Bar {
    for (a.bars.items) |b| if (std.meta.eql(b.id, id)) return b;
    return null;
}
pub fn holdBar(a: *App, id: BarId) void {
    const b = a.barOf(id) orelse return;
    a.drag = .bar;
    a.held = id;
    // Beside the thumb, its middle comes to the mouse.
    a.grip = if (b.across)
        (if (a.mouse.x >= b.thumb.x and a.mouse.x < b.thumb.right()) a.mouse.x - b.thumb.x else b.thumb.w / 2)
    else
        (if (a.mouse.y >= b.thumb.y and a.mouse.y < b.thumb.bottom()) a.mouse.y - b.thumb.y else b.thumb.h / 2);
    a.pullBar();
}
pub fn pullBar(a: *App) void {
    const b = a.barOf(a.held) orelse return;
    const was = a.look(for (a.views.items) |v| {
        if (v.slot == b.id.pane) break v;
    } else a.p);
    defer _ = a.look(was);
    const f = if (b.across) (a.mouse.x - a.grip - b.track.x) / @max(b.track.w - b.thumb.w, 1) else (a.mouse.y - a.grip - b.track.y) / @max(b.track.h - b.thumb.h, 1);
    const whole = @as(f64, b.max) * std.math.clamp(@as(f64, f), 0, 1);
    const v = @round(whole);
    const n: usize = @intFromFloat(v);
    switch (b.id.of) {
        .tree, .git => _ = a.scrollList(@floatCast(v)),
        .tree_x => _ = a.crossList(@floatCast(whole)),
        .run => {
            a.run.top = n;
            a.run.skip = 0;
            a.run.follow = false;
        },
        .terminal => terminal.scrollTo(a, b.id.pane, n),
        .settings => {
            a.panel.scroll = @floatCast(v);
            a.panel.follow = false;
        },
        .choices => {
            a.panel.menu_scroll = @floatCast(v);
            a.panel.menu_follow = false;
        },
        .keymap => a.keymap.y = @floatCast(v),
        .hunt => a.hunt.y = @floatCast(v),
        else => {
            const d = a.file() orelse return;
            switch (b.id.of) {
                .code => {
                    const to = folding.rowAt(d, n);
                    d.top = to.head;
                    d.skip = to.y;
                },
                .table => {
                    d.top = @intFromFloat(@floor(whole));
                    a.p.slip = @floatCast((whole - @floor(whole)) * a.p.text.ch);
                    settle(a, d);
                },
                .page_x => view.slideTo(a, b.id.i, @floatCast(v)),
                .code_x => _ = crossTo(a, d, whole * a.p.text.cw),
                .table_x => _ = table.crossTo(a, d, whole * a.p.text.cw),
                .changes, .page => d.view_top = n,
                .changes_x => d.view_left = n,
                .note, .cell_x, .out_x => if (d.note) |q| {
                    if (b.id.of == .note) {
                        q.top = n;
                        if (notebook.edited(d)) |c| c.reveal = .no;
                    } else if (b.id.i < q.cells.items.len) {
                        const c = q.cells.items[b.id.i];
                        if (b.id.of == .cell_x) c.doc.left = n else c.out_left = n;
                    }
                },
                else => {},
            }
        },
    }
}

pub fn maxTop(a: *const App, d: *const Doc) usize {
    const keep: usize = @intCast(@max(@divFloor(a.p.code.h, 2), 1));
    return folding.count(d) -| keep;
}
pub fn scrollTo(a: *App, d: *Doc, f: f32) void {
    const max: f64 = @floatFromInt(a.maxTop(d));
    d.top = folding.lineAt(d, @intFromFloat(@round(max * std.math.clamp(@as(f64, f), 0, 1))));
    d.skip = 0;
}

/// Something that scrolls and is still on its way there.
pub const Glide = struct {
    of: Of = .view,
    pane: u32 = 0,
    /// Pixels that are left to go.
    left: f32 = 0,
    /// Milliseconds in which most of it is done.
    time: f32 = 0,
    at: i64 = 0,
    /// Parts of a pixel, for what counts in whole ones.
    rest: f32 = 0,

    const Of = enum { view, view_x, settings, settings_nav, choices, pick, keymap, hunt, side, side_x };
};

/// Scroll by so many pixels, not at once but fast at first and then slower.
fn push(a: *App, of: Glide.Of, px: f32, time: f32) void {
    const g = &a.glide;
    const same = g.left != 0 and g.of == of and g.pane == a.p.slot and (g.left > 0) == (px > 0);
    g.* = .{ .of = of, .pane = a.p.slot, .left = px + if (same) g.left else 0, .time = time, .at = if (same) g.at else a.t.clock(), .rest = g.rest };
}
/// Go on with that. True when something moved.
pub fn step(a: *App) bool {
    const g = &a.glide;
    if (g.left == 0) return false;
    const now = a.t.clock();
    const ms = @min(@as(f32, @floatFromInt(now - g.at)) / std.time.ns_per_ms, 50);
    if (ms < 1) return false;
    g.at = now;
    var by = g.left * (1 - @exp(-ms / g.time));
    if (@abs(g.left - by) < 0.5) by = g.left;
    g.left -= by;
    const was = a.look(for (a.views.items) |v| {
        if (v.slot == g.pane) break v;
    } else a.p);
    defer _ = a.look(was);
    if (!move(a, g.of, by)) g.left = 0;
    return true;
}
/// Scroll by pixels now. False at the end of it.
fn move(a: *App, of: Glide.Of, px: f32) bool {
    switch (of) {
        .settings => a.panel.scroll += px,
        .settings_nav => a.panel.nav_scroll += px,
        .choices => a.panel.menu_scroll += px,
        .keymap => a.keymap.y += px,
        .hunt => a.hunt.y += px,
        .side => return a.slideList(px),
        .side_x => return a.crossList(a.row_left + px),
        .pick => a.pick.y = @max(a.pick.y + px, 0),
        .view => {
            const d = a.file() orelse return false;
            if (d.view == .text or d.view == .table) return slide(a, d, px);
            if (d.view != .preview) return false;
            const to = @as(f32, @floatFromInt(d.view_top)) + a.glide.rest + px;
            if (to <= 0) {
                a.glide.rest = 0;
                d.view_top = 0;
                return false;
            }
            d.view_top = @intFromFloat(@floor(to));
            a.glide.rest = to - @floor(to);
        },
        .view_x => {
            const d = a.file() orelse return false;
            if (d.view == .table) return table.crossTo(a, d, table.crossed(a, d) + px);
            if (d.view != .text) return false;
            const now = @as(f64, @floatFromInt(d.left)) * a.p.text.cw + if (level(a, d)) a.p.slip_x else 0;
            return crossTo(a, d, now + px);
        },
    }
    return true;
}
/// Put this many pixels of the text left of the view. False at its ends.
fn crossTo(a: *App, d: *Doc, px: f64) bool {
    const cw: f64 = a.p.text.cw;
    const to = std.math.clamp(px, 0, @as(f64, @floatFromInt(d.maxLeft(a.p.wide))) * cw);
    d.left = @intFromFloat(@floor(to / cw));
    a.p.slip_x = @floatCast(to - @as(f64, @floatFromInt(d.left)) * cw);
    a.p.slipped_x = .{ .doc = d.uid, .left = d.left };
    return to == px;
}
/// Whether `slip_x` is about the column that is first now.
pub fn level(a: *const App, d: *const Doc) bool {
    return std.meta.eql(a.p.slipped_x, .{ .doc = d.uid, .left = if (d.view == .table) d.table.left else d.left });
}
fn slide(a: *App, d: *Doc, px: f32) bool {
    if (!still(a, d)) a.p.slip = 0;
    defer settle(a, d);
    const keep: usize = @intCast(@max(@divFloor(a.p.code.h, 2), 1));
    const ch = a.p.text.ch;
    a.p.slip += px;
    while (a.p.slip < 0) {
        if (!row(d, true, keep)) {
            a.p.slip = 0;
            return false;
        }
        a.p.slip += ch;
    }
    while (a.p.slip > 0) {
        const from = .{ d.top, d.skip };
        if (!row(d, false, keep)) {
            a.p.slip = 0;
            return false;
        }
        if (a.p.slip < ch) {
            d.top, d.skip = from;
            break;
        }
        a.p.slip -= ch;
    }
    return true;
}
/// One row up or down, if there is one.
fn row(d: *Doc, up: bool, keep: usize) bool {
    const from = .{ d.top, d.skip };
    if (d.view == .table) table.scroll(d, up, keep) else folding.scroll(d, 1, up, keep);
    return d.top != from[0] or d.skip != from[1];
}
/// Remember which row `slip` is about.
pub fn settle(a: *App, d: *const Doc) void {
    a.p.slipped = .{ .doc = d.uid, .top = d.top, .skip = d.skip };
}
pub fn still(a: *const App, d: *const Doc) bool {
    return std.meta.eql(a.p.slipped, .{ .doc = d.uid, .top = d.top, .skip = d.skip });
}

/// The part of the settings under the mouse.
fn settingsAt(a: *const App) Glide.Of {
    if (a.panel.menu != null) return .choices;
    return if (a.panel.nav_box.contains(a.mouse.x, a.mouse.y)) .settings_nav else .settings;
}
/// Whether that is something in the sidebar.
fn onSide(a: *const App, act: ?Act) bool {
    const x = act orelse return false;
    return switch (x) {
        .row, .side_head => true,
        .bar => |b| b.of == .tree or b.of == .tree_x or b.of == .git,
        .git => |g| a.side == .git and g != .view_row and g != .hunk and g != .branch,
        .block => a.side == .git,
        else => false,
    };
}
/// What fingers on a touchpad move by pixels.
fn smooth(a: *App, m: term.Mouse, act: ?Act) ?Glide.Of {
    if (!m.mods.none() or !a.g.ready(a)) return null;
    if (a.focus == .settings) return settingsAt(a);
    if (a.focus == .pick) return .pick;
    if (a.changes.card == null and onSide(a, act)) {
        if (m.kind != .wheel_left and m.kind != .wheel_right) return .side;
        return if (a.side == .files) .side_x else null;
    }
    const d = a.file() orelse return null;
    if (act) |x| if (x == .keys or x == .bar and x.bar.of == .keymap) return .keymap;
    if (act) |x| if (x == .hunt or x == .bar and x.bar.of == .hunt) return .hunt;
    if (act) |x| switch (x) {
        .code, .crease, .unfold, .page, .table => {},
        .bar => |b| if (b.of != .code and b.of != .page and b.of != .table) return null,
        else => return null,
    } else if (d.view != .preview or a.mouse.y < a.t.ch) return null;
    return if (d.view == .text or d.view == .preview or d.view == .table) .view else null;
}
/// Fingers on a touchpad.
fn fingers(a: *App, m: term.Mouse, act: ?Act) bool {
    if (m.kind == .wheel_left or m.kind == .wheel_right) {
        const on = act != null and switch (act.?) {
            .code, .crease, .unfold, .table => true,
            .bar => |b| b.of == .code_x or b.of == .table_x,
            else => false,
        };
        if (on and m.mods.none() and a.g.ready(a)) if (a.file()) |d| if (d.view == .text or d.view == .table) {
            a.glide.left = 0;
            const time = 280;
            if (m.flung) push(a, .view_x, m.px * time, time) else _ = move(a, .view_x, m.px);
            return true;
        };
        if (m.flung) return false;
    }
    if (smooth(a, m, act)) |of| {
        if (m.flung) {
            const time = 280;
            a.glide.left = 0;
            push(a, of, m.px * time, time);
            return true;
        }
        a.glide.left = 0;
        _ = move(a, of, m.px);
        return true;
    }
    if (m.flung) return false;
    // The rest goes by steps, like a wheel.
    a.glide.rest += m.px;
    const one = 40 * a.t.scale;
    var changed = false;
    var by = m;
    by.px = 0;
    while (@abs(a.glide.rest) >= one) {
        a.glide.rest -= std.math.copysign(one, a.glide.rest);
        if (a.wheel(by, act)) changed = true;
    }
    return changed;
}

pub fn wheel(a: *App, m: term.Mouse, act: ?Act) bool {
    if (m.px != 0) return fingers(a, m, act);
    const up = m.kind == .wheel_up or m.kind == .wheel_left;
    if (a.focus == .settings) {
        if (m.kind == .wheel_left or m.kind == .wheel_right) return false;
        const by = 72 * window.unit(a);
        push(a, settingsAt(a), if (up) -by else by, 50);
        return true;
    }
    if (m.kind != .wheel_left and m.kind != .wheel_right and (changes.wheelCard(a, up) or intel.wheel(a, up))) return true;
    if (m.mods.ctrl) {
        a.zoom(if (up) 1 else -1);
        return true;
    }
    // Sideways, where something can be wider than its place.
    const flat = m.kind == .wheel_left or m.kind == .wheel_right;
    if (flat and a.focus == .pick) return false;
    if ((flat or m.mods.shift) and a.focus != .pick and a.side == .files and onSide(a, act)) {
        const by = 6 * a.t.cw;
        push(a, .side_x, if (up) -by else by, 60);
        return true;
    }
    if (flat) if (act) |x| switch (x) {
        .row, .side_head, .git, .block, .tab, .item => if (x != .git or x.git != .view_row) return false,
        else => {},
    };
    if (act) |x| if (x == .terminal or x == .bar and x.bar.of == .terminal) {
        if (!flat) terminal.wheel(a, if (x == .bar) x.bar.pane else x.terminal.on, up, m.mods);
        return !flat;
    };
    if (act) |x| if (x == .run or x == .bar and x.bar.of == .run) {
        if (!flat) runner.scroll(a, up, @intCast(a.set.wheel));
        return !flat;
    };
    if (a.focus == .pick) {
        if (a.g.ready(a)) {
            const by = 60 * window.unit(a);
            push(a, .pick, if (up) -by else by, 50);
        } else if (up) a.item -|= 3 else a.item = @min(a.item + 3, a.items.items.len -| 1);
        return true;
    }
    if (onSide(a, act)) {
        const by = 3 * a.t.ch;
        push(a, .side, if (up) -by else by, 60);
        return true;
    }
    const d = a.file() orelse return false;
    const across = flat or m.mods.shift;
    if (d.view == .keymap or d.view == .search) {
        if (flat) return false;
        const by = 80 * window.unit(a);
        push(a, if (d.view == .keymap) .keymap else .hunt, if (up) -by else by, 60);
        return true;
    }
    if (d.view == .changes and across) {
        if (up) d.view_left -|= 6 else d.view_left += 6;
        return true;
    }
    if (d.view == .changes) {
        if (up) d.view_top -|= 3 else d.view_top += 3;
        return true;
    }
    if (d.view == .preview) {
        if (across and d.is_pdf) {
            pdf.sideways(a, d, up);
            return true;
        }
        if (across and view.sideways(a, up)) return true;
        if (flat) return false;
        if (m.mods.none()) {
            const by = 5 * window.textSize(a);
            push(a, .view, if (up) -by else by, 60);
        } else pages.wheel(a, d, up, m.mods);
        return true;
    }
    if (d.view == .notebook and across) return notebook.slide(a, d, up);
    if (d.view == .notebook) if (d.note) |n| {
        if (up) n.top -|= 3 else n.top += 3;
        if (notebook.edited(d)) |c| c.reveal = .no;
        return true;
    };
    if (d.view == .table and across) {
        const by = 12 * a.p.text.cw;
        push(a, .view_x, if (up) -by else by, 60);
        return true;
    }
    if (across) {
        const by = 6 * a.p.text.cw;
        push(a, .view_x, if (up) -by else by, 60);
        return true;
    }
    const n: usize = @intCast(if (m.mods.alt) a.set.wheel * 10 else a.set.wheel);
    const by = @as(f32, @floatFromInt(n)) * a.p.text.ch;
    push(a, .view, if (up) -by else by, 60);
    return true;
}
