//! What the mouse points at, clicks and drags.
const std = @import("std");
const bidi = @import("../text/bidi.zig");
const terminal = @import("../project/terminal.zig");
const updates = @import("../update.zig");
const links = @import("../lsp/links.zig");
const view = @import("../preview/view.zig");
const term = @import("../screen/term.zig");
const doc_mod = @import("../text/doc.zig");
const panes = @import("panes.zig");
const folding = @import("../text/rows.zig");
const Doc = doc_mod.Doc;
const Sel = doc_mod.Sel;
const search = @import("search.zig");
const picker = @import("picker.zig");
const keymap = @import("keymap.zig");
const hunt = @import("hunt.zig");
const runner = @import("../project/run.zig");
const panel = @import("../settings/panel.zig");
const pages = @import("../preview/page.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const notebook = @import("../notebook/notebook.zig");
const table = @import("../preview/table.zig");
const menu = @import("menu.zig");

const Act = @import("ui.zig").Act;
const home = @import("home.zig");
const App = @import("ui.zig").App;

pub fn cellAt(a: *const App) [2]i32 {
    return .{ @intFromFloat(@floor(a.mouse.x / a.t.cw)), @intFromFloat(@floor(a.mouse.y / a.t.ch)) };
}

pub fn hitAt(a: *const App) ?Act {
    return a.actAt(a.mouse.x, a.mouse.y);
}
/// What is there in the editor.
pub fn actAt(a: *const App, x: f32, y: f32) ?Act {
    if (a.g.hitAt(x, y)) |act| return act;
    var i = a.hits.items.len;
    while (i > 0) {
        i -= 1;
        if (a.hits.items[i].r.contains(x, y)) return a.hits.items[i].act;
    }
    return null;
}

/// Make the mouse pointer fit what is under it.
pub fn pointer(a: *App) !void {
    if (!a.moused) return;
    const was = a.look(if (a.drag == .none) panes.under(a) orelse a.p else a.p);
    defer _ = a.look(was);
    try a.t.setPointer(switch (a.drag) {
        .edge => "ew-resize",
        .side => "grabbing",
        .carry => if (a.carry != null and a.carry.?.on) "grabbing" else "default",
        .divider => a.divideShape(a.divider),
        .run_edge => "ns-resize",
        .terminal_edge => "ew-resize",
        .run_text, .terminal => "text",
        .select, .words, .lines, .page => "text",
        .block => "crosshair",
        .none => if (a.hitAt()) |act| switch (act) {
            .code => blk: {
                const d = a.doc() orelse break :blk "default";
                if (d.image != null) break :blk "default";
                const from = a.p.text.x + @as(f32, @floatFromInt(a.p.code.x + a.p.gutter)) * a.p.text.cw;
                break :blk if (d.view == .text and a.mouse.x < from) "default" else if (links.shown(a, d) != null) "pointer" else "text";
            },
            .find_field, .replace_field, .name_field => "text",
            .side_edge => "ew-resize",
            .cmd, .crease, .unfold, .side, .tab_close, .choice, .replace_one, .replace_all, .close_find, .find, .update => "pointer",
            .pick => |x| if (x.do == .nothing) "default" else "pointer",
            .git => |x| switch (x) {
                .message => "text",
                .commit, .branch, .sync, .check, .hunk, .see_commit, .copy_commit, .unshallow => "pointer",
                else => "default",
            },
            .terminal => |x| switch (x.do) {
                .screen => "text",
                .edge => "ew-resize",
                .head => "default",
                else => "pointer",
            },
            .panel => |x| panel.pointer(x),
            .keys => |x| keymap.pointer(x),
            .hunt => |x| hunt.pointer(a, x),
            .note => |x| if (a.ctrl and a.intel.link.leads()) "pointer" else notebook.pointer(a, x),
            .page => |x| switch (x) {
                .code, .nothing => if (view.front(a) != null) "text" else "default",
                else => "pointer",
            },
            .intel => |x| if (x == .card or x == .nothing) "default" else "pointer",
            .divider => |e| a.divideShape(e),
            .run => |x| switch (x.do) {
                .edge => "ns-resize",
                .text => "text",
                .nothing => "default",
                else => "pointer",
            },
            .table, .home, .tab, .row, .side_head, .block, .map, .bar, .item, .menu => "default",
        } else "default",
        else => "default",
    });
}

pub fn divideShape(a: *App, e: panes.Edge) []const u8 {
    return if (panes.lies(a, e)) "ew-resize" else "ns-resize";
}

pub fn textAt(a: *const App, d: *Doc) usize {
    return placeAt(a, d, 0.4).pos;
}
/// The character under the mouse, if it is on the text.
pub fn charAt(a: *const App, d: *Doc) ?usize {
    if (a.mouse.x < a.p.text.x + @as(f32, @floatFromInt(a.p.code.x + a.p.gutter)) * a.p.text.cw) return null;
    return placeAt(a, d, 0).pos;
}
/// The position there, and the column even where the row has no text.
fn placeAt(a: *const App, d: *Doc, round: f32) struct { pos: usize, x: isize } {
    var y = @as(i32, @intFromFloat(@floor((a.mouse.y - a.p.text.y) / a.p.text.ch))) - a.p.code.y;
    if (a.zeta.current) |c| {
        const top = c.virtual_top - a.p.code.y;
        if (c.at.id == d.uid and c.at.slot == a.p.slot and c.virtual_rows > 0 and y > top) {
            if (y <= top + c.virtual_rows) return .{ .pos = d.main().head, .x = @intCast(d.colOf(d.main().head)) };
            y -= c.virtual_rows;
        }
    }
    const row = d.skip + @as(usize, @intCast(std.math.clamp(y, 0, @max(a.p.code.h - 1, 0))));
    // Round to the nearest gap between characters.
    const nudge: f32 = if (a.t.pixel_mouse) round else 0;
    const m = a.p.text;
    const slide = if (a.mouse.x >= m.x + @as(f32, @floatFromInt(m.from)) * m.cw) m.slide else 0;
    var cell = (a.mouse.x - m.x + slide) / m.cw + nudge;
    // Letters from right to left are not where their cells are.
    if (cell >= nudge) {
        const cells = a.p.grid.line(y + a.p.code.y);
        if (nudge > 0) {
            if (bidi.clicked(cells, cell - nudge)) |i| cell = @floatFromInt(i);
        } else cell = @floatFromInt(bidi.seen(cells, @intFromFloat(cell)));
    }
    const x = @floor(a.splices.plain(cell, y + a.p.code.y)) - @as(f32, @floatFromInt(a.p.code.x + a.p.gutter));
    const at = folding.step(d, .{ .head = d.top, .y = 0 }, row, false);
    const col = @as(isize, @intCast(d.left)) + @as(isize, @intFromFloat(@max(x, 0)));
    return .{ .pos = folding.posOn(d, at, col), .x = col };
}
/// Beside the text of the file that is being edited.
pub fn inGutter(a: *const App, act: ?Act) bool {
    const x = act orelse return false;
    return (x == .code or x == .crease) and a.mouse.x < a.p.text.x + @as(f32, @floatFromInt(a.p.code.x + a.p.gutter)) * a.p.text.cw;
}

pub fn mouseEvent(a: *App, m: term.Mouse) !bool {
    const scale: f32 = if (a.t.pixel_mouse) 1 else 0;
    const before = a.mouse;
    a.mouse = if (scale == 1) .{ .x = m.x, .y = m.y } else .{ .x = (m.x + 0.5) * a.t.cw, .y = (m.y + 0.5) * a.t.ch };
    // Some terminals tell where the mouse is again when a picture changes.
    const still = !a.moused or std.meta.eql(before, a.mouse);
    const c = a.cellAt();
    const act = a.hitAt();
    a.moused = true;
    a.ctrl = m.mods.ctrl;
    const first = !a.pointing;
    if (!still) a.pointing = true;
    switch (m.kind) {
        .move => {
            if (a.drag != .none) {
                try a.dragging();
                return true;
            }
            const over = panes.under(a);
            const from = a.look(over orelse a.p);
            defer _ = a.look(from);
            const other = over != a.hover_in;
            a.hover_in = over;
            const beside = a.inGutter(act);
            const same = std.meta.eql(act, a.hover) and beside == a.over_gutter;
            a.hover = act;
            // As in Zed, the row under the mouse is the chosen one.
            if (a.focus == .pick and !still) if (act) |x| if (x == .item) {
                a.item = x.item;
                if (a.mode == .themes or a.mode == .icon_themes) try picker.moved(a);
            };
            a.over_gutter = beside;
            try a.pointer();
            const gone = changes.mouseMoved(a);
            return intel.mouseMoved(a) or gone or !same or other or (first and a.pointing);
        },
        .release => {
            const was = a.drag;
            a.drag = .none;
            if (was == .page) try view.release(a);
            if (was == .terminal) terminal.release(a, m.mods);
            if (was == .side and a.click.x == c[0] and a.click.y == c[1]) if (act) |x| if (x == .row and x.row == 0) try a.activate(0);
            if (was == .carry) if (a.carry) |x| {
                if (x.on) {
                    a.carry.?.copy = m.mods.ctrl;
                    try panes.drop(a);
                } else {
                    a.carry = null;
                    if (x.dir) {
                        if (a.row < a.tree.rows.len) try a.activate(a.row);
                        a.focus = .tree;
                    } else if (x.from == .row) try a.clickFile(x.n);
                }
            };
            try a.pointer();
            return was != .none;
        },
        .wheel_up, .wheel_down, .wheel_left, .wheel_right => {
            const from = a.look(panes.under(a) orelse a.p);
            defer _ = a.look(from);
            return a.wheel(m, act);
        },
        .press => {},
    }
    const now = a.t.now();
    const again = now - a.click.at < 400 and a.click.x == c[0] and a.click.y == c[1];
    a.click = .{ .at = now, .x = c[0], .y = c[1], .n = if (again) a.click.n % 3 + 1 else 1 };
    if (a.menu.isOpen()) {
        if (act != null and act.? == .menu) return if (menu.click(a, act.?.menu)) true else |e| e;
        menu.close(a);
        if (m.button != .right) return true;
    }
    if (act == null or act.? != .intel) {
        // A click elsewhere puts these away, and still does its work.
        const was = a.intel.menu;
        if (act == null or act.? != .git) changes.closeCard(a);
        a.intel.menu = false;
        a.intel.closeComp(a.gpa);
        a.intel.closeCard(a.gpa);
        if (was) return true;
    } else return if (intel.click(a, act.?.intel)) true else |e| e;
    if (a.focus == .settings) {
        if (act) |x| if (x == .bar and (x.bar.of == .settings or x.bar.of == .choices)) {
            a.holdBar(x.bar);
            return true;
        };
        if (act) |x| if (x == .panel) return if (panel.click(a, x.panel)) true else |e| e;
        if (act == null or act.? != .block) try panel.close(a);
        return true;
    }
    // A press anywhere in a view goes there.
    if (a.focus != .pick and a.focus != .prompt) if (panes.under(a)) |v| if (v != a.p and (act == null or act.? != .divider)) {
        const kept = a.focus;
        try a.enter(v);
        if (act == null) a.focus = .code else if (kept == .tree) a.focus = kept;
    };
    const on = act orelse {
        if (a.focus == .pick) a.focus = .code;
        return true;
    };
    if (a.focus == .prompt and on != .choice and on != .block) return false;
    if (a.focus == .pick and on != .item and on != .block and on != .pick) {
        a.focus = .code;
        return true;
    }
    if (a.focus == .terminal and on != .terminal and on != .bar and on != .run and on != .cmd and on != .divider) {
        a.focus = .code;
        if (a.filled == .terminal) a.filled = .none;
    }
    if (a.focus == .name and on != .name_field) a.unname();
    if (on != .run and on != .block) a.run.marked = .{ 0, 0 };
    if (m.button == .right and a.focus != .prompt and try menu.open(a, on, m.mods)) return true;
    switch (on) {
        .block, .panel, .intel, .menu => {},
        .git => |x| try changes.click(a, x, m.button == .right),
        .table => |x| try table.click(a, x, a.click.n),
        .note => |x| try notebook.click(a, x, a.click.n),
        .page => |x| try view.press(a, x, m),
        .keys => |x| {
            a.focus = .code;
            if (m.button == .left) try keymap.click(a, x);
        },
        .hunt => |x| {
            a.focus = .code;
            if (m.button == .left) try hunt.click(a, x);
        },
        .choice => |ch| if (ch == 27) a.escape() else if (ch == '\r') try a.entered() else try a.answer(ch),
        .tab => |i| if (m.button == .middle) {
            try a.show(i);
            try a.command(.close);
        } else {
            try a.show(i);
            if (a.click.n == 2) a.p.glance = null;
            a.lift(.{ .tab = .{ .pane = a.p, .doc = a.file().? } }, a.click.n);
        },
        .divider => |e| {
            a.divider = e;
            a.drag = .divider;
            if (a.click.n == 2) panes.even(a, e);
        },
        .tab_close => |i| {
            try a.show(i);
            try a.command(.close);
        },
        .row => |i| {
            a.focus = .tree;
            if (i == 0) {
                // The project opens or closes when the button is let go;
                // dragging it takes the sidebar to the other side.
                a.row = 0;
                a.saw_row = true;
                a.drag = .side;
                return true;
            }
            // It opens when the button is let go, or goes along.
            a.row = i;
            a.saw_row = true;
            const own = try a.gpa.dupe(u8, a.tree.rows[i].path);
            a.gpa.free(a.carried);
            a.carried = own;
            a.lift(.row, a.click.n);
            a.carry.?.dir = a.tree.rows[i].dir;
        },
        .side_head => {
            // The empty part stands for the project's own folder.
            if (a.side == .files) {
                a.focus = .tree;
                a.row = a.tree.rows.len;
            }
            a.drag = .side;
        },
        .name_field => {},
        .side => |x| {
            const on_top = a.set.side_open and a.side == x and a.filled != .view;
            if (a.filled == .view) a.filled = .none;
            a.set.side_open = !on_top;
            if (on_top) {
                if (a.focus != .settings) a.focus = .code;
            } else if (x == .files) {
                a.side = .files;
                a.focus = .tree;
            } else try changes.click(a, .git, false);
        },
        .side_edge => a.drag = .edge,
        .item => |i| {
            a.item = i;
            try picker.choose(a);
        },
        .find_field => a.focus = .find,
        .replace_field => a.focus = .replace,
        .cmd => |k| try a.command(k),
        .update => |x| try updates.click(a, x),
        .home => |i| {
            a.focus = .code;
            try home.choose(a, i);
        },
        .crease => |line| if (a.doc()) |d| {
            a.focus = .code;
            try folding.toggle(d, @min(line, d.buf.lineCount() - 1));
        },
        .unfold => |pos| if (a.doc()) |d| {
            a.focus = .code;
            _ = folding.unhide(d, pos, pos);
        },
        .find => |x| try search.act(a, x),
        .pick => |x| try picker.act(a, x),
        .run => |x| try runner.click(a, x, a.click.n),
        .terminal => |x| try terminal.click(a, x, m, a.click.n),
        .replace_one => try a.replaceOne(),
        .replace_all => try a.replaceAll(),
        .close_find => {
            a.p.find_open = false;
            a.focus = .code;
        },
        .map => {
            a.drag = .map;
            try a.dragging();
        },
        .bar => |id| a.holdBar(id),
        .code => {
            const d = a.doc() orelse return true;
            a.focus = .code;
            if (d.image != null or d.view != .text) return true;
            const place = placeAt(a, d, 0.4);
            const p = place.pos;
            if (m.button == .right) return true;
            if (m.button == .middle or (m.mods.alt and !m.mods.ctrl)) {
                // A click only adds a cursor; dragging selects a block.
                a.block_from = .{ .pos = p, .x = place.x };
                a.drag = .block;
            }
            if (m.button == .middle) return true;
            if (m.mods.ctrl) {
                if (try links.follow(a)) return true;
                d.select(.at(p));
                d.reveal = .no;
                return if (intel.ask(a, .definition, p)) true else |e| e;
            }
            if (m.mods.alt) {
                try d.add(.at(p));
                return true;
            }
            if (m.mods.shift) {
                a.drag_from = .at(d.main().anchor);
                d.select(.{ .anchor = d.main().anchor, .head = p });
                a.drag = .select;
                return true;
            }
            const in_gutter = a.mouse.x < a.p.text.x + @as(f32, @floatFromInt(a.p.code.x + a.p.gutter)) * a.p.text.cw;
            a.drag = if (in_gutter or a.click.n == 3) .lines else if (a.click.n == 2) .words else .select;
            a.drag_from = if (a.drag == .words) d.wordAt(p) else .at(p);
            a.dragTo(d);
        },
    }
    return true;
}

pub fn lift(a: *App, what: @FieldType(panes.Carry, "from"), n: u32) void {
    a.carry = .{ .from = what, .x = a.mouse.x, .y = a.mouse.y, .n = n };
    a.drag = .carry;
}
pub fn clickFile(a: *App, n: u32) !void {
    const top = a.row_top;
    if (n > 1) try a.openPath(a.carried) else try a.glanceAt(a.carried);
    a.row_top = top;
    a.saw_row = true;
    // One click only shows a file; two go into it.
    if (n == 1) a.focus = .tree;
}

pub fn dragTo(a: *App, d: *Doc) void {
    if (a.drag == .block) {
        const c = a.cellAt();
        if (c[0] == a.click.x and c[1] == a.click.y) return;
        const to = placeAt(a, d, 0.4);
        return d.selectBlock(a.block_from.pos, a.block_from.x, to.pos, to.x) catch {};
    }
    const p = a.textAt(d);
    const f = a.drag_from;
    var s: Sel = switch (a.drag) {
        .words => .{ .anchor = @min(f.lo(), d.wordAt(p).lo()), .head = @max(f.hi(), d.wordAt(p).hi()) },
        .lines => blk: {
            const l0 = d.buf.lineOf(@min(f.lo(), p));
            const l1 = d.buf.lineOf(@max(f.hi(), p));
            break :blk .{ .anchor = d.buf.lineStart(l0), .head = if (d.buf.settled(l1)) d.buf.after(l1) orelse d.buf.len() else @max(f.hi(), p) };
        },
        else => .{ .anchor = f.anchor, .head = p },
    };
    if (a.drag != .select and p < f.lo()) std.mem.swap(usize, &s.anchor, &s.head);
    d.select(s);
    d.reveal = .no;
}

pub fn dragging(a: *App) !void {
    const w: f32 = @floatFromInt(a.t.cols);
    const x = a.mouse.x / a.t.cw;
    switch (a.drag) {
        .none => {},
        .slider => try panel.slide(a),
        .divider => panes.pullEdge(a),
        .run_edge => runner.dragEdge(a),
        .run_text => runner.dragText(a),
        .terminal_edge => terminal.dragEdge(a),
        .terminal => try terminal.drag(a),
        .page => view.drag(a),
        .carry => if (a.carry) |*c| {
            const far = if (a.t.pixel_mouse) 5 * a.u() else 1;
            if (@abs(a.mouse.x - c.x) > far or @abs(a.mouse.y - c.y) > far) c.on = true;
        },
        .bar => a.pullBar(),
        .side => a.set.side_right = x > w / 2,
        .edge => {
            const n: i32 = @intFromFloat(@round(if (a.set.side_right) w - x else x));
            a.set.side_width = std.math.clamp(n, 14, @max(@as(i32, @intCast(a.t.cols)) - 30, 14));
        },
        else => {
            const d = a.doc() orelse return;
            switch (a.drag) {
                .map => {
                    const r = a.p.map orelse return;
                    const lines = folding.count(d);
                    const shown = r.h / a.p.map_pitch;
                    const half = @as(f32, @floatFromInt(a.p.code.h)) / 2;
                    if (@as(f32, @floatFromInt(lines)) <= shown) {
                        d.top = folding.lineAt(d, @intFromFloat(std.math.clamp((a.mouse.y - r.y) / a.p.map_pitch - half, 0, @as(f32, @floatFromInt(lines - 1)))));
                        d.skip = 0;
                    } else a.scrollTo(d, (a.mouse.y - r.y - half * a.p.map_pitch) / @max(r.h - 2 * half * a.p.map_pitch, 1));
                },
                else => a.dragTo(d),
            }
        },
    }
}
