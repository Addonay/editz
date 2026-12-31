//! The window as a whole: where the parts go, tabs, the bar at the bottom and
//! questions.
const std = @import("std");
const terminal = @import("../project/terminal.zig");
const updates = @import("../update.zig");
const view = @import("../preview/view.zig");
const term = @import("../screen/term.zig");
const panes = @import("panes.zig");
const home = @import("home.zig");
const search = @import("search.zig");
const picker = @import("picker.zig");
const keymap = @import("keymap.zig");
const hunt = @import("hunt.zig");
const runner = @import("../project/run.zig");
const panel = @import("../settings/panel.zig");
const window = @import("../settings/window.zig");
const pages = @import("../preview/page.zig");
const pdf = @import("../preview/pdf.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const notebook = @import("../notebook/notebook.zig");
const table = @import("../preview/table.zig");
const menu = @import("menu.zig");

const Doc = @import("../text/doc.zig").Doc;
const commands = @import("commands.zig").commands;
const App = @import("ui.zig").App;
const Box = @import("ui.zig").Box;
const bars = @import("bars.zig");
const picture_image = @import("ui.zig").picture_image;

pub fn draw(a: *App) !void {
    if (a.file()) |d| if (d.turn != a.turn) {
        a.turn += 1;
        d.turn = a.turn;
    };
    if (a.p.glance) |d| if (d.dirty() or d.job != null) {
        a.p.glance = null;
    };
    try a.unlook();
    if (a.applied == null or !std.meta.eql(a.applied.?, a.set)) try a.apply();
    for (a.views.items) |v| if (v.file()) |d| {
        const was = a.look(v);
        defer _ = a.look(was);
        d.sit(v.slot);
        try a.wake(d);
    };
    _ = a.frame.reset(.retain_capacity);
    a.hits.clearRetainingCapacity();
    a.bars.clearRetainingCapacity();
    a.g.clear();
    a.t.clear();
    a.cursor = null;
    if (a.zeta.current) |*prediction| prediction.virtual_rows = 0;
    a.follow.shown = false;
    a.splices.len = 0;
    const cols: i32 = @intCast(a.t.cols);
    const rows: i32 = @intCast(a.t.rows);
    if (a.focus != .name) a.naming = null;
    const over_text = a.pointing and if (a.hover) |x| x == .code or x == .note else false;
    a.t.watchKeys((a.focus == .pick and a.mode == .tabs) or over_text or a.zeta.ready) catch {};
    if (cols < 24 or rows < 6) {
        _ = a.put(0, 0, cols, a.th.dim, "Window too small");
        try a.t.beginFrame();
        for (&a.layers.values) |*l| try a.flush(l);
        try a.g.flush(a);
        for (a.views.items) |v| {
            const was = a.look(v);
            defer _ = a.look(was);
            v.text = .{ .cw = a.t.cw, .ch = a.t.ch };
            v.grid.open = false;
            try a.flushGrid();
            v.map = null;
            try a.drawMap();
        }
        for (a.shell.views.items) |p| {
            const was = a.look(p);
            defer _ = a.look(was);
            p.grid.open = false;
            try a.flushGrid();
        }
        try notebook.flush(a);
        return a.t.endFrame(null);
    }
    // What is in the sidebar cannot be used while a view is over it.
    if (a.filled == .view) switch (a.focus) {
        .tree, .name, .git, .message, .terminal => a.filled = .none,
        else => {},
    };
    const alone = a.filled == .view;
    const side: i32 = if (!alone and a.set.side_open and cols >= 50) @min(a.set.side_width, cols - 30) else 0;
    const bottom: i32 = @intFromBool(a.set.status);
    const main: Box = .{ .x = if (a.set.side_right) 0 else side, .y = 0, .w = cols - side, .h = rows - bottom };
    if (side > 0) a.drawSide(.{ .x = if (a.set.side_right) cols - side else 0, .y = 0, .w = side, .h = rows - bottom });
    const beside = if (alone) null else terminal.beside(a, main);
    var rest = main;
    if (beside) |b| {
        rest.w -= b.w;
        if (b.x == main.x) rest.x += b.w;
    }
    const lower = if (alone) 0 else runner.height(a, main.h, a.shell.open and beside == null);
    panes.arrange(a.top, .{ .x = rest.x, .y = rest.y, .w = rest.w, .h = if (alone) 0 else rest.h - lower });
    if (alone) a.p.box = main;
    defer if (lower == 0) a.run.rows.clearRetainingCapacity();
    a.pics.dark = a.th.dark;
    view.together(a);
    const here = a.p;
    for (a.views.items) |v| if (v != here) {
        // Only the view in use has the keyboard.
        const kept = a.focus;
        a.focus = .tree;
        _ = a.look(v);
        defer {
            _ = a.look(here);
            a.focus = kept;
        }
        try a.drawView();
        a.cursor = null;
    };
    const field_at = a.cursor;
    a.changes.blame_at = null;
    try a.drawView();
    if (a.cursor == null) a.cursor = field_at;
    if (!alone and lower < main.h - 1) panes.drawEdges(a, a.top);
    for (a.shell.views.items) |p| p.grid.open = false;
    if (beside) |b| terminal.draw(a, b);
    if (lower > 0) {
        const at: Box = .{ .x = rest.x, .y = rest.y + rest.h - lower, .w = rest.w, .h = lower };
        if (a.shell.open and beside == null) terminal.draw(a, at) else runner.draw(a, at);
    }
    try a.drawRest(main, cols, rows);
}

/// The tabs and the file of view `p`.
pub fn drawView(a: *App) !void {
    a.drawing = a.p;
    defer a.drawing = null;
    const all = a.p.box;
    if (all.h <= 0) { // the terminal is over it
        a.p.map = null;
        a.p.grid.open = false;
        a.p.picture_now = null;
        return;
    }
    // The first row of the window is always there, for its buttons.
    const top: i32 = @intFromBool(a.set.tabs or all.y == 0);
    var strip: Box = .{ .x = all.x, .y = all.y, .w = all.w, .h = 1 };
    if (all.y == 0) strip.w -= @max(all.x + all.w - (@as(i32, @intCast(a.t.cols)) - a.t.taken()), 0);
    if (a.set.tabs) a.drawTabs(strip) else if (top > 0) if (a.p.file()) |d| {
        _ = a.put(strip.x + 2, strip.y, strip.w - 3, a.th.dim, d.name());
    };
    a.p.map = null;
    var body: Box = .{ .x = all.x, .y = all.y + top, .w = all.w, .h = all.h - top };
    a.p.code = body;
    a.p.text = .{ .cw = a.t.cw, .ch = a.t.ch };
    a.p.grid.open = false;
    a.p.picture_now = null;
    if (body.h >= 2 and body.w >= 8) {
        if (a.file()) |d| {
            if (a.p.find_open and search.possible(a) and body.h > 8) {
                const h = search.height(a);
                search.draw(a, .{ .x = body.x, .y = body.y, .w = body.w, .h = h });
                body.y += h;
                body.h -= h;
                a.p.code = body;
            }
            if (d.image) |size| {
                a.hit(body, .code);
                if (a.t.files) a.p.picture_now = d;
                a.placePicture(body, size);
            } else if (d.view == .preview) {
                pages.draw(a, d, body);
            } else if (d.view == .search) {
                hunt.draw(a, body);
            } else if (d.view == .keymap) {
                keymap.draw(a, body);
            } else {
                a.p.floor = a.px(body).bottom();
                a.openGrid(body, d);
                switch (d.view) {
                    .text => a.drawCode(d, a.p.code),
                    .changes => changes.drawView(a, d, a.p.code),
                    .table => table.draw(a, d, a.p.code),
                    .notebook => notebook.draw(a, d, a.p.code),
                    .preview, .search, .keymap => {},
                }
                a.closeGrid();
                bars.settle(a, d);
            }
        } else home.draw(a, body);
    }
}

/// Everything over and around the views, and then the frame goes out.
pub fn drawRest(a: *App, main: Box, cols: i32, rows: i32) !void {
    if (a.set.status) a.drawStatus(.{ .x = 0, .y = rows - 1, .w = cols, .h = 1 }) else if (a.msg_len > 0) {
        // Messages still have to be seen.
        const s = a.msg[0..a.msg_len];
        const mw = @min(term.width(s), main.w - 4);
        const at: Box = .{ .x = main.x + main.w - mw - 3, .y = rows - 1, .w = mw + 2, .h = 1 };
        a.shape(.under, a.px(at), @splat(3 * a.u()), a.th.pop);
        for (0..@intCast(at.w)) |i| if (a.cell(at.x + @as(i32, @intCast(i)), at.y)) |c| {
            c.* = .{};
        };
        _ = a.put(at.x + 1, at.y, mw, if (a.msg_bad) a.th.warn else a.th.fg, s);
    }
    intel.draw(a);
    changes.drawCard(a);
    if (a.focus == .pick) picker.draw(a);
    if (a.focus == .prompt) a.drawPrompt(cols, rows);
    if (a.focus == .settings) {
        if (a.g.ready(a)) window.draw(a);
    }

    menu.draw(a);
    panes.drawCarry(a);
    try a.t.beginFrame();
    for (a.dead.items) |id| try a.t.removeImage(id);
    a.dead.clearRetainingCapacity();
    for (&a.layers.values) |*l| try a.flush(l);
    const here = a.p;
    for (a.views.items) |v| {
        _ = a.look(v);
        defer _ = a.look(here);
        try a.flushGrid();
    }
    for (a.shell.views.items) |p| {
        _ = a.look(p);
        defer _ = a.look(here);
        try a.flushGrid();
    }
    try notebook.flush(a);
    try a.g.flush(a);
    try a.pics.trim(a.t);
    for (a.views.items) |v| {
        _ = a.look(v);
        defer _ = a.look(here);
        try a.drawMap();
        const now = v.picture_now;
        if (now == v.picture and (now == null or !a.force)) continue;
        if (now) |d| {
            const b = v.picture_box;
            try a.t.png(picture_image + v.slot, -30, b.x, b.y, b.w, b.h, d.path.?);
        } else try a.t.removeImage(picture_image + v.slot);
        v.picture = now;
    }
    a.force = false;
    try a.t.endFrame(a.cursor);
    try a.pointer();
    a.last_draw = a.t.now();
}

pub fn placePicture(a: *App, b: Box, size: [2]u32) void {
    const w: f32 = @floatFromInt(@max(size[0], 1));
    const h: f32 = @floatFromInt(@max(size[1], 1));
    const r = a.px(b);
    const k = @min(@min((r.w - 4 * a.t.cw) / w, (r.h - 3 * a.t.ch) / h), 1);
    const cw: i32 = @intFromFloat(@max(@round(w * k / a.t.cw), 1));
    const ch: i32 = @intFromFloat(@max(@round(h * k / a.t.ch), 1));
    const box: Box = .{ .x = b.x + @divFloor(b.w - cw, 2), .y = b.y + @divFloor(b.h - ch - 1, 2), .w = cw, .h = ch };
    if (!std.meta.eql(box, a.p.picture_box)) {
        a.p.picture_box = box;
        a.force = true;
    }
    const s = a.print("{d} × {d}", .{ size[0], size[1] });
    _ = a.put(b.x + @divFloor(b.w - term.width(s), 2), box.y + ch + 1, b.w, a.th.dim, s);
}

pub fn drawTabs(a: *App, b: Box) void {
    const k = a.u();
    // Measure first, so the active tab can be scrolled into view.
    const Tab = struct { x: i32, w: i32 };
    const tabs = a.frame.allocator().alloc(Tab, a.p.tabs.items.len) catch return;
    const extra: i32 = if (a.showIcons()) 3 else 0;
    var x: i32 = 0;
    for (a.p.tabs.items, tabs) |d, *t| {
        t.* = .{ .x = x, .w = @min(term.width(d.name()), 30) + 5 + if (d.view == .search) 3 else if (d.view == .keymap) 0 else extra };
        x += t.w;
    }
    if (tabs.len > 0) {
        const t = tabs[a.p.front];
        if (t.x + t.w - a.p.tab_left > b.w - 1) a.p.tab_left = t.x + t.w - b.w + 1;
        if (t.x < a.p.tab_left) a.p.tab_left = t.x;
        a.p.tab_left = @max(@min(a.p.tab_left, x - b.w + 1), 0);
    }
    for (a.p.tabs.items, tabs, 0..) |d, t, i| {
        const at: Box = .{ .x = b.x + 1 + t.x - a.p.tab_left, .y = b.y, .w = t.w, .h = 1 };
        if (at.x < b.x or at.x + at.w > b.x + b.w) continue; // partly out of view
        const on = i == a.p.front;
        const hover = a.hovered(.{ .tab = i }) or a.hovered(.{ .tab_close = i });
        const r = a.px(at);
        if (on or hover) a.shape(.tabs, .{ .x = r.x, .y = r.y + 1, .w = r.w - k, .h = r.h - 1 }, @splat(4 * k), if (on) a.th.active else a.th.hover);
        var tx = at.x + 1;
        if (d.view == .search) {
            a.sym(.tabs, tx, b.y, .search, if (on) a.th.fg else a.th.dim, "⌕");
            tx += 3;
        } else if (d.view == .keymap) {} else if (a.showIcons()) {
            // An old version is called `name @ commit`.
            a.icon(.tabs, tx, b.y, if (d.path == null) std.mem.sliceTo(d.name(), ' ') else d.name(), null, false);
            tx += 3;
        }
        tx += a.t.put(tx, b.y, 30, .{ .italic = d == a.p.glance, .fg = if (d.conflict or d.damaged()) a.th.warn else if (d.path != null and intel.worst(a, d.path.?) > 0) intel.levelColor(a, intel.worst(a, d.path.?)) else if (d.path != null and changes.nameColor(a, d.path.?, false) != null) changes.nameColor(a, d.path.?, false).? else if (on) a.th.fg else a.th.dim }, d.name());
        const close_hover = a.hovered(.{ .tab_close = i });
        if (d.dirty() and !close_hover) a.sym(.tabs, tx + 1, b.y, .dot, a.th.warn, "●") else if (on or hover) a.sym(.tabs, tx + 1, b.y, .close, if (close_hover) a.th.fg else a.th.faint, "×");
        a.hit(at, .{ .tab = i });
        a.hit(.{ .x = tx, .y = b.y, .w = 3, .h = 1 }, .{ .tab_close = i });
    }
}

/// The buttons for the sidebar, on the side where that is. Returns the
/// columns used.
pub fn drawPanels(a: *App, b: Box) i32 {
    const right = a.set.side_right;
    const git_on = a.set.git and a.git.state == .ready;
    const w: i32 = if (git_on) 8 else 4;
    var x = if (right) b.x + b.w - w else b.x;
    a.symButton(.under, x, b.y, .tree, a.set.side_open and a.side == .files, .{ .side = .files }, "F");
    x += 4;
    if (git_on) {
        a.symButton(.under, x, b.y, .compare, a.set.side_open and a.side == .git, .{ .side = .git }, "G");
    }
    return w;
}

/// The language servers' button and the problems in open files. Returns
/// the columns used.
pub fn drawServers(a: *App, x0: i32, y: i32) i32 {
    const f = a.th;
    if (!a.set.lsp) return 0;
    var x = x0;
    if (a.intel.client.servers.items.len > 0 or a.intel.client.missing.count() > 0) {
        const at: Box = .{ .x = x, .y = y, .w = 4, .h = 1 };
        const over = a.hovered(.{ .intel = .servers }) or a.intel.menu;
        if (over) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), f.bg.mix(f.fg, 0.12));
        a.hit(at, .{ .intel = .servers });
        a.intel.button_x = a.px(at).x;
        a.sym(.under, x + 1, y, .bolt, intel.buttonColor(a), "LS");
        x += 4;
    }
    // As in Zed: how many errors and warnings, or that there are none.
    var n: [2]usize = .{ 0, 0 };
    for (a.docs.items) |d| for (intel.countOf(d), &n) |k, *all| {
        all.* += k;
    };
    const from = x;
    const over = a.hovered(.{ .intel = .problems });
    const ink = if (over) f.fg else f.dim;
    x += 1;
    if (n[0] + n[1] == 0) {
        a.sym(.under, x, y, .check, ink, "✓");
        x += 3;
    } else for (n, 0..) |count, i| if (count > 0) {
        a.sym(.under, x, y, if (i == 0) .failure else .warning, intel.levelColor(a, @intCast(i + 1)), if (i == 0) "●" else "▲");
        x += 3;
        x += a.put(x, y, 6, ink, a.print("{d}", .{count})) + 1;
    };
    const at: Box = .{ .x = from, .y = y, .w = x - from, .h = 1 };
    if (over) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), f.bg.mix(f.fg, 0.12));
    a.hit(at, .{ .intel = .problems });
    return x - x0;
}

pub fn drawStatus(a: *App, b: Box) void {
    const f = a.th;
    a.shape(.under, .{ .x = 0, .y = a.px(b).y, .w = a.toEdge(b).w, .h = 1 }, @splat(0), f.border);
    var right = b.x + b.w - 2;
    var left = b.x;
    const used = a.drawPanels(b);
    if (a.set.side_right) right -= used else left += used;
    if (a.set.terminal_button) {
        a.symButton(.under, right - 2, b.y, .terminal, a.shell.open and a.filled != .view, .{ .cmd = .terminal }, ">_");
        right -= 4;
    }
    right -= @import("../zeta/view.zig").status(a, right - 2, b.y);
    left += changes.drawBranch(a, left, b.y);
    left += runner.drawChip(a, left, b.y);
    // Last, as what the problem is follows their number.
    left += a.drawServers(left, b.y) + 1;
    const d = a.file() orelse {
        right -= updates.draw(a, right, left, b.y);
        if (a.msg_len > 0) _ = a.put(left, b.y, right - left, if (a.msg_bad) f.warn else f.fg, a.msg[0..a.msg_len]);
        return;
    };
    const tool = d.view == .search or d.view == .keymap;
    const parts = [_][]const u8{
        if (tool) "" else if (d.image != null) "PNG" else if (d.is_pdf) "PDF" else if (d.view == .preview) "Preview" else if (d.binary) "Binary" else if (d.view == .notebook) "Notebook" else if (d.view == .table) "Table" else d.lang.title(),
        if (tool) "" else if (d.is_pdf and d.view == .preview) pdf.describe(a, d) else if (d.image != null or d.view == .preview) "" else if (d.view == .table) table.where(a, d) else if (d.view == .notebook) notebook.describe(a, d) else position(a, d),
    };
    for (parts, 0..) |s, i| {
        if (s.len == 0) continue;
        const n = term.width(s);
        if (right - n < left + 12) break;
        const go = d.view == .text and d.image == null and (i == 1 or !d.binary);
        const cmd: @import("commands.zig").Cmd = if (i == 0) .language else .goto;
        const at: Box = .{ .x = right - n - 1, .y = b.y, .w = n + 2, .h = 1 };
        const over = go and a.hovered(.{ .cmd = cmd });
        if (go) a.hit(at, .{ .cmd = cmd });
        if (over) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), f.bg.mix(f.fg, 0.12));
        _ = a.put(right - n, b.y, n, if (over) f.fg else f.dim, s);
        right -= n + 3;
    }
    right -= updates.draw(a, right, left, b.y);
    // Only what is going on; there is a tab with the name of the file.
    const room = right - left;
    if (a.msg_len > 0) {
        _ = a.put(left, b.y, room, if (a.msg_bad) f.warn else f.fg, a.msg[0..a.msg_len]);
    } else if (d.job) |j| {
        _ = a.put(left, b.y, room, f.fg, a.print("Saving {s} {d}%", .{ d.name(), 100 * j.written.load(.monotonic) / @max(j.total, 1) }));
    } else if (d.damaged()) {
        _ = a.put(left, b.y, room, f.warn, "This file was cut short on disk; missing parts show as dots");
    } else if (d.buf.indexing()) {
        _ = a.put(left, b.y, room, f.dim, a.print("Counting lines {d:.0}%", .{d.buf.indexed() * 100}));
    } else if (a.set.lsp) {
        // As in Zed: the first line of the problem that the cursor is on.
        const t = a.doc() orelse return;
        const x = intel.current(t) orelse return;
        const said = std.mem.trim(u8, std.mem.sliceTo(x.text, '\n'), " \r");
        const w = @min(term.width(said), room - 2);
        if (w < 8) return;
        const at: Box = .{ .x = left - 1, .y = b.y, .w = w + 2, .h = 1 };
        if (a.hovered(.{ .intel = .message })) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), f.bg.mix(f.fg, 0.12));
        a.hit(at, .{ .intel = .message });
        _ = a.put(left, b.y, w, f.fg, said);
    }
}
/// Where the cursor is, and how much is selected.
fn position(a: *App, d: *const Doc) []const u8 {
    const at = d.main().head;
    const here = a.print("{d}:{d}", .{ d.buf.lineOf(at) + 1, d.colOf(at) + 1 });
    if (d.sels.items.len > 1) return a.print("{s} ({d} selections)", .{ here, d.sels.items.len });
    if (d.main().empty()) return here;
    const lines = d.buf.lineOf(d.main().hi()) - d.buf.lineOf(d.main().lo()) + 1;
    const size = d.main().hi() - d.main().lo();
    if (size > 1 << 20) return a.print("{s} ({d} lines)", .{ here, lines });
    const s = d.buf.read(d.main().lo(), a.frame.allocator().alloc(u8, size) catch return here);
    const n = std.unicode.utf8CountCodepoints(s) catch size;
    const many = if (n == 1) "" else "s";
    return if (lines > 1) a.print("{s} ({d} lines, {d} character{s})", .{ here, lines, n, many }) else a.print("{s} ({d} character{s})", .{ here, n, many });
}

pub fn drawPrompt(a: *App, cols: i32, rows: i32) void {
    const f = a.th;
    const title_of = if (a.asked()) |d| d.name() else "";
    const Choice = struct { u8, []const u8, []const u8 };
    var n: usize = 0;
    for (a.docs.items) |x| n += @intFromBool(x.dirty());
    const next = if (a.then_root) |x| std.fs.path.basename(x) else "";
    const title, const choices: []const Choice = switch (a.prompt) {
        .close => .{ a.print("Save changes to {s}?", .{title_of}), &.{ .{ 's', "S", "Save" }, .{ 'd', "D", "Discard" }, .{ 27, "Esc", "Cancel" } } },
        .quit => .{ if (next.len > 0) a.print("Save changes before opening {s}?", .{next}) else if (n == 1) "One file has unsaved changes" else a.print("{d} files have unsaved changes", .{n}), &.{ .{ 's', "S", "Save all" }, .{ 'd', "D", "Discard" }, .{ 27, "Esc", "Cancel" } } },
        .overwrite => .{ a.print("{s} is different on disk", .{title_of}), &.{ .{ 'o', "O", "Overwrite" }, .{ 'r', "R", "Use the disk version" }, .{ 27, "Esc", "Cancel" } } },
        .replace => .{ a.print("{s} is there already", .{std.fs.path.basename(a.prompt_path)}), &.{ .{ 'o', "O", "Replace it" }, .{ 27, "Esc", "Cancel" } } },
        .save_as => .{ "Save as", &.{ .{ '\r', "Enter", "Save" }, .{ 27, "Esc", "Cancel" } } },
        .discard => .{ a.print("{s} {s}?", .{ if (a.changes.victim_new) "Move to trash:" else "Throw away all changes in", std.fs.path.basename(a.changes.victim) }), if (a.changes.victim_new) &.{ .{ 'd', "D", "Move to trash" }, .{ 27, "Esc", "Cancel" } } else &.{ .{ 'd', "D", "Throw away" }, .{ 27, "Esc", "Cancel" } } },
        .new_file, .new_folder => .{ a.print("New {s} in {s}", .{ if (a.prompt == .new_file) "file" else "folder", std.fs.path.basename(a.menu.path) }), &.{ .{ '\r', "Enter", "Create" }, .{ 27, "Esc", "Cancel" } } },
        .move => .{ a.print("Rename {s}", .{std.fs.path.basename(a.menu.path)}), &.{ .{ '\r', "Enter", "Rename" }, .{ 27, "Esc", "Cancel" } } },
        .trash => .{ a.print("Move {s} to the trash?", .{std.fs.path.basename(a.menu.path)}), &.{ .{ 'd', "D", "Move to trash" }, .{ 27, "Esc", "Cancel" } } },
        .drop_stash => .{ "Delete this stash? It cannot be brought back", &.{ .{ 'd', "D", "Delete" }, .{ 27, "Esc", "Cancel" } } },
        .rename => .{ "Rename everywhere", &.{ .{ '\r', "Enter", "Rename" }, .{ 27, "Esc", "Cancel" } } },
    };
    const w = @min(cols - 4, 60);
    const with_field = a.hasField();
    const b: Box = .{ .x = @divFloor(cols - w, 2), .y = @divFloor(rows, 4), .w = w, .h = if (with_field) 7 else 5 };
    a.popup(b);
    _ = a.t.put(b.x + 3, b.y + 1, w - 6, .{ .fg = f.fg, .bold = true }, title);
    if (with_field) a.field(.pop, .{ .x = b.x + 2, .y = b.y + 3, .w = w - 4, .h = 1 }, &a.prompt_in, true, if (a.prompt == .save_as) "Path in this project, or a full path" else if (a.prompt == .new_file) "Name, or folder/name" else "New name");
    var x = b.x + 3;
    const y = b.y + b.h - 2;
    for (choices) |c| {
        const cw = term.width(c[1]) + 1 + term.width(c[2]);
        const at: Box = .{ .x = x - 1, .y = y, .w = cw + 2, .h = 1 };
        if (a.hovered(.{ .choice = c[0] })) a.shape(.pop, a.px(at), @splat(3 * a.u()), f.pop.mix(f.fg, 0.14));
        const m = a.t.put(x, y, 10, .{ .fg = f.accent, .bold = true }, c[1]);
        _ = a.put(x + m + 1, y, 30, f.dim, c[2]);
        a.hit(at, .{ .choice = c[0] });
        x += cw + 3;
    }
}
