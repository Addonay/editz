//! The window as a whole: where the parts go, tabs, the bar at the bottom and
//! questions.
const std = @import("std");
const view = @import("../preview/view.zig");
const term = @import("../screen/term.zig");
const files = @import("../project/files.zig");
const panes = @import("panes.zig");
const home = @import("home.zig");
const search = @import("search.zig");
const picker = @import("picker.zig");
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

const Cmd = @import("commands.zig").Cmd;
const commands = @import("commands.zig").commands;
const App = @import("ui.zig").App;
const Box = @import("ui.zig").Box;
const picture_image = @import("ui.zig").picture_image;

pub fn draw(a: *App) !void {
    if (a.file()) |d| if (d.turn != a.turn) {
        a.turn += 1;
        d.turn = a.turn;
    };
    if (a.p.glance) |d| if (d.dirty() or d.job != null) {
        a.p.glance = null;
    };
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
            try a.flushGrid();
            v.map = null;
            try a.drawMap();
        }
        try notebook.flush(a);
        return a.t.endFrame(null);
    }
    const side: i32 = if (a.set.side_open and cols >= 50) @min(a.set.side_width, cols - 30) else 0;
    const bottom: i32 = @intFromBool(a.set.status);
    const top: i32 = @intFromBool(a.set.tabs);
    const main: Box = .{ .x = if (a.set.side_right) 0 else side, .y = 0, .w = cols - side, .h = rows - bottom };
    if (side > 0) a.drawSide(.{ .x = if (a.set.side_right) cols - side else 0, .y = 0, .w = side, .h = rows - bottom });
    const lower = runner.height(a, main.h);
    panes.arrange(a.top, .{ .x = main.x, .y = main.y, .w = main.w, .h = main.h - lower });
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
        try a.drawView(top);
        a.cursor = null;
    };
    const field_at = a.cursor;
    a.changes.blame_at = null;
    try a.drawView(top);
    if (a.cursor == null) a.cursor = field_at;
    panes.drawEdges(a, a.top);
    if (lower > 0) runner.draw(a, .{ .x = main.x, .y = main.y + main.h - lower, .w = main.w, .h = lower });
    try a.drawRest(main, cols, rows);
}

/// The tabs and the file of view `p`.
pub fn drawView(a: *App, top: i32) !void {
    a.drawing = a.p;
    defer a.drawing = null;
    const all = a.p.box;
    if (a.set.tabs) a.drawTabs(.{ .x = all.x, .y = all.y, .w = all.w, .h = 1 });
    a.p.map = null;
    var body: Box = .{ .x = all.x, .y = all.y + top, .w = all.w, .h = all.h - top };
    a.p.code = body;
    a.p.text = .{ .cw = a.t.cw, .ch = a.t.ch };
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
            } else {
                a.p.floor = a.px(body).bottom();
                a.openGrid(body);
                switch (d.view) {
                    .text => a.drawCode(d, a.p.code),
                    .changes => changes.drawView(a, d, a.p.code),
                    .table => table.draw(a, d, a.p.code),
                    .notebook => notebook.draw(a, d, a.p.code),
                    .preview => {},
                }
                a.closeGrid();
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
    if (a.focus == .pick) picker.draw(a, cols, rows);
    if (a.focus == .prompt) a.drawPrompt(cols, rows);
    if (a.focus == .settings) {
        if (a.g.ready(a)) window.draw(a) else panel.draw(a, cols, rows);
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
    const s = if (a.t.files) a.print("{d} × {d}", .{ size[0], size[1] }) else a.print("PNG image, {d} × {d}. This terminal cannot show it.", .{ size[0], size[1] });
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
        t.* = .{ .x = x, .w = @min(term.width(d.name()), 30) + 5 + extra };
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
        if (a.showIcons()) {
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
    const w: i32 = if (git_on) 16 else 12;
    var x = if (right) b.x + b.w - w else b.x;
    a.symButton(.under, x, b.y, .tree, a.set.side_open and a.side == .files, .{ .side = .files }, "F");
    x += 4;
    if (git_on) {
        a.symButton(.under, x, b.y, .compare, a.set.side_open and a.side == .git, .{ .side = .git }, "G");
        x += 4;
    }
    a.symButton(.under, x, b.y, if (right) .panel_left else .panel_right, false, .{ .cmd = .side_flip }, "⇄");
    x += 4;
    a.symButton(.under, x, b.y, .gear, false, .{ .cmd = .settings }, "≡");
    return w;
}

/// The language servers' button and the problems in this file. Returns
/// the columns used.
pub fn drawServers(a: *App, x0: i32, y: i32) i32 {
    const f = a.th;
    if (!a.set.lsp or a.intel.client.servers.items.len == 0 and a.intel.client.missing.count() == 0) return 0;
    const at: Box = .{ .x = x0, .y = y, .w = 4, .h = 1 };
    const over = a.hovered(.{ .intel = .servers }) or a.intel.menu;
    if (over) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), f.bg.mix(f.fg, 0.12));
    a.hit(at, .{ .intel = .servers });
    a.sym(.under, x0 + 1, y, .bolt, intel.buttonColor(a), "LS");
    const d = a.file() orelse return 5;
    if (d.servers[0] == null and d.servers[1] == null and !notebook.served(d)) return 5;
    const n = intel.countOf(d);
    const from = x0 + 5;
    var x = from;
    const ink = if (a.hovered(.{ .intel = .problems })) f.fg else f.dim;
    if (n[0] + n[1] == 0) {
        a.sym(.under, x, y, .check, ink, "✓");
        x += 3;
    } else for (n, 0..) |count, i| if (count > 0) {
        a.sym(.under, x, y, if (i == 0) .failure else .warning, intel.levelColor(a, @intCast(i + 1)), if (i == 0) "●" else "▲");
        x += 3;
        x += a.put(x, y, 6, ink, a.print("{d}", .{count})) + 1;
    };
    a.hit(.{ .x = from, .y = y, .w = x - from, .h = 1 }, .{ .intel = .problems });
    return x - x0;
}

pub fn drawStatus(a: *App, b: Box) void {
    const f = a.th;
    a.shape(.under, .{ .x = 0, .y = a.px(b).y, .w = a.toEdge(b).w, .h = 1 }, @splat(0), f.border);
    var right = b.x + b.w - 2;
    var left = b.x;
    const used = a.drawPanels(b);
    if (a.set.side_right) right -= used else left += used;
    a.symButton(.under, left, b.y, .search, false, .{ .cmd = .grep }, "/");
    left += 4;
    left += a.drawServers(left, b.y) + 1;
    right -= @import("../zeta/view.zig").status(a, right - 2, b.y);
    left += changes.drawBranch(a, left, b.y);
    left += runner.drawChip(a, left, b.y);
    const d = a.file() orelse {
        if (a.msg_len > 0) _ = a.put(left, b.y, b.w - left - 2, if (a.msg_bad) f.warn else f.fg, a.msg[0..a.msg_len]);
        return;
    };
    const size = d.buf.len();
    const parts = [_][]const u8{
        if (d.image != null) "PNG" else if (d.is_pdf) "PDF" else if (d.view == .preview) "Preview" else if (d.binary) "Binary" else if (d.view == .notebook) "Notebook" else if (d.view == .table) "Table" else d.lang.name,
        if (d.image != null or d.binary or d.view == .notebook or d.view == .table or d.view == .preview) "" else if (d.tabs) "Tabs" else a.print("{d} spaces", .{d.indent}),
        if (d.crlf and d.image == null and !d.binary) "CRLF" else "",
        if (size >= 1 << 30) a.print("{d:.1} GB", .{@as(f64, @floatFromInt(size)) / (1 << 30)}) else if (size >= 1 << 20) a.print("{d:.1} MB", .{@as(f64, @floatFromInt(size)) / (1 << 20)}) else a.print("{d:.1} KB", .{@as(f64, @floatFromInt(size)) / 1024}),
        if (d.image != null or d.view == .notebook or d.binary) "" else if (d.buf.indexing()) a.print("counting lines {d:.0}%", .{d.buf.indexed() * 100}) else a.print("{d} lines", .{d.buf.lineCount()}),
        if (d.sels.items.len > 1) a.print("{d} cursors", .{d.sels.items.len}) else if (!d.main().empty()) a.print("{d} selected", .{d.main().hi() - d.main().lo()}) else "",
        if (d.is_pdf and d.view == .preview) pdf.describe(a, d) else if (d.image != null or d.view == .preview) "" else if (d.view == .table) table.where(a, d) else if (d.view == .notebook) notebook.describe(a, d) else a.print("{d}:{d}", .{ d.buf.lineOf(d.main().head) + 1, d.colOf(d.main().head) + 1 }),
    };
    for (parts, 0..) |s, i| {
        if (s.len == 0) continue;
        const n = term.width(s);
        if (right - n < left + 22) break;
        const go: ?Cmd = if (d.image != null or d.is_pdf) null else if (i == 1) .settings else if (i == 6 and d.view != .notebook) .goto else null;
        const at: Box = .{ .x = right - n - 1, .y = b.y, .w = n + 2, .h = 1 };
        if (go) |c| a.hit(at, .{ .cmd = c });
        _ = a.put(right - n, b.y, n, if (go != null and a.hovered(.{ .cmd = go.? })) f.fg else f.dim, s);
        right -= n + 3;
    }
    const room = right - left;
    if (a.msg_len > 0) {
        _ = a.put(left, b.y, room, if (a.msg_bad) f.warn else f.fg, a.msg[0..a.msg_len]);
    } else if (d.job) |j| {
        _ = a.put(left, b.y, room, f.fg, a.print("Saving {s} {d}%", .{ d.name(), 100 * j.written.load(.monotonic) / @max(j.total, 1) }));
    } else {
        const p = if (d.path) |p| files.relative(a.root, p) orelse p else d.name();
        _ = a.put(left, b.y, room, f.dim, if (d.damaged()) "This file was cut short on disk; missing parts show as dots" else p);
    }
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
