//! Scrollbars and the wheel.
const std = @import("std");
const view = @import("../preview/view.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const doc_mod = @import("../text/doc.zig");
const folding = @import("../text/rows.zig");
const Doc = doc_mod.Doc;
const runner = @import("../project/run.zig");
const panel = @import("../settings/panel.zig");
const window = @import("../settings/window.zig");
const pages = @import("../preview/page.zig");
const pdf = @import("../preview/pdf.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const notebook = @import("../notebook/notebook.zig");
const Rect = canvas.Rect;

const Act = @import("ui.zig").Act;
const App = @import("ui.zig").App;
const Bar = @import("ui.zig").Bar;
const BarId = @import("ui.zig").BarId;
const Box = @import("ui.zig").Box;

/// Draw a scrollbar in `track` and let it be dragged. It stands for
/// `value` of `max`, and `share` of everything can be seen.
pub fn addBar(a: *App, id0: BarId, track: Rect, across: bool, value: usize, max: usize, share: f32) void {
    const always = id0.of == .tree or id0.of == .git;
    var id = id0;
    if (a.drawing) |v| id.pane = v.slot;
    if (max == 0 or (!a.set.scrollbar and !always)) return;
    const k = a.u();
    const top: f32 = @floatFromInt(max);
    const at = @min(@as(f32, @floatFromInt(value)) / top, 1);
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
    const v = @round(@as(f64, b.max) * std.math.clamp(@as(f64, f), 0, 1));
    const n: usize = @intFromFloat(v);
    switch (b.id.of) {
        .tree => a.row_top = n,
        .git => a.changes.top = n,
        .run => {
            a.run.top = n;
            a.run.skip = 0;
            a.run.follow = false;
        },
        .settings => {
            a.panel.scroll = @floatCast(v);
            a.panel.follow = false;
        },
        .choices => {
            a.panel.menu_scroll = @floatCast(v);
            a.panel.menu_follow = false;
        },
        else => {
            const d = a.file() orelse return;
            switch (b.id.of) {
                .code => {
                    const to = folding.rowAt(d, n);
                    d.top = to.head;
                    d.skip = to.y;
                },
                .table => d.top = n,
                .page_x => view.slideTo(a, b.id.i, @floatCast(v)),
                .code_x => d.left = n,
                .table_x => d.table.left = n,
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

pub fn wheel(a: *App, m: term.Mouse, act: ?Act) bool {
    const up = m.kind == .wheel_up or m.kind == .wheel_left;
    if (a.focus == .settings) {
        if (m.kind == .wheel_left or m.kind == .wheel_right) return false;
        panel.wheel(a, up);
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
    if (flat) if (act) |x| switch (x) {
        .row, .side_head, .git, .block, .tab, .item => if (x != .git or x.git != .view_row) return false,
        else => {},
    };
    if (a.side == .git) if (act) |x| if (x == .git and x.git != .view_row and x.git != .branch or x == .block) {
        changes.wheel(a, up);
        return true;
    };
    if (act) |x| if (x == .run or x == .bar and x.bar.of == .run) {
        if (!flat) runner.scroll(a, up, @intCast(a.set.wheel));
        return !flat;
    };
    if (a.focus == .pick) {
        if (a.g.ready(a)) {
            const by = 60 * window.unit(a);
            a.pick.y = @max(a.pick.y + if (up) -by else by, 0);
        } else if (up) a.item -|= 3 else a.item = @min(a.item + 3, a.items.items.len -| 1);
        return true;
    }
    if (act) |x| if (x == .row or x == .side_head) {
        if (up) a.row_top -|= 3 else a.row_top += 3;
        return true;
    };
    const d = a.file() orelse return false;
    const across = flat or m.mods.shift;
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
        pages.wheel(a, d, up, m.mods);
        return true;
    }
    if (d.view == .notebook and across) return notebook.slide(a, d, up);
    if (d.view == .notebook) if (d.note) |n| {
        if (up) n.top -|= 3 else n.top += 3;
        if (notebook.edited(d)) |c| c.reveal = .no;
        return true;
    };
    if (d.view == .table and across) {
        if (up) d.table.left -|= 1 else d.table.left += 1;
        return true;
    }
    if (across) {
        if (up) d.left -|= 6 else d.left += 6;
        return true;
    }
    const n: usize = @intCast(if (m.mods.alt) a.set.wheel * 10 else a.set.wheel);
    folding.scroll(d, n, up, @intCast(@max(@divFloor(a.p.code.h, 2), 1)));
    return true;
}
