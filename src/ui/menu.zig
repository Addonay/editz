//! Menus that open under the mouse, and what they can do to files.
const std = @import("std");
const terminal = @import("../project/terminal.zig");
const Io = std.Io;
const ui = @import("ui.zig");
const canvas = @import("../screen/canvas.zig");
const term = @import("../screen/term.zig");
const files = @import("../project/files.zig");
const window = @import("../settings/window.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const moving = @import("../project/moving.zig");
const page = @import("../preview/page.zig");
const App = ui.App;
const Rect = canvas.Rect;
const key = term.key;

pub const Act = union(enum) { item: usize, subtle: bool, nothing };

const Do = union(enum) { cmd: ui.Cmd, line, open, preview, new_file, new_folder, rename, trash, history, copy_path, copy_relative, close, close_others, close_right, reveal };
const Item = struct { do: Do, title: []const u8 = "" };

const for_predictions = [_]Item{
    .{ .do = .{ .cmd = .zeta_account } },
    .{ .do = .{ .cmd = .zeta_login } },
    .{ .do = .{ .cmd = .zeta_refresh } },
    .{ .do = .line },
    .{ .do = .{ .cmd = .zeta_buffer } },
    .{ .do = .{ .cmd = .zeta_language } },
    .{ .do = .{ .cmd = .zeta_all } },
    .{ .do = .{ .cmd = .zeta_mode } },
    .{ .do = .line },
    .{ .do = .{ .cmd = .zeta_show } },
    .{ .do = .{ .cmd = .zeta_clear } },
    .{ .do = .{ .cmd = .zeta_privacy } },
    .{ .do = .{ .cmd = .zeta_provider } },
};

pub fn predictions(a: *App) void {
    const m = &a.menu;
    m.items = &for_predictions;
    m.at = if (a.zeta.signed) 9 else 1;
    m.x = @as(f32, @floatFromInt(a.zeta.button orelse @as(i32, @intCast(a.t.cols)))) * a.t.cw;
    m.y = @as(f32, @floatFromInt(a.t.rows - 1)) * a.t.ch;
    a.hover = null;
    a.focus = .code;
}

const for_file = [_]Item{
    .{ .do = .open, .title = "Open" },
    .{ .do = .preview, .title = "Preview" },
    .{ .do = .line },
    .{ .do = .new_file, .title = "New file…" },
    .{ .do = .new_folder, .title = "New folder…" },
    .{ .do = .line },
    .{ .do = .copy_path, .title = "Copy path" },
    .{ .do = .copy_relative, .title = "Copy relative path" },
    .{ .do = .history, .title = "Git history" },
    .{ .do = .line },
    .{ .do = .rename, .title = "Rename…" },
    .{ .do = .trash, .title = "Move to trash…" },
};
const for_root = [_]Item{
    .{ .do = .new_file, .title = "New file…" },
    .{ .do = .new_folder, .title = "New folder…" },
    .{ .do = .line },
    .{ .do = .copy_path, .title = "Copy path" },
    .{ .do = .{ .cmd = .fold_all }, .title = "Close all folders" },
    .{ .do = .{ .cmd = .side_flip }, .title = "Move to the other side" },
};
const for_tab = [_]Item{
    .{ .do = .close, .title = "Close" },
    .{ .do = .close_others, .title = "Close others" },
    .{ .do = .close_right, .title = "Close to the right" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .split_right }, .title = "Split right" },
    .{ .do = .{ .cmd = .split_down }, .title = "Split down" },
    .{ .do = .line },
    .{ .do = .copy_path, .title = "Copy path" },
    .{ .do = .copy_relative, .title = "Copy relative path" },
    .{ .do = .history, .title = "Git history" },
    .{ .do = .reveal, .title = "Show in sidebar" },
    .{ .do = .{ .cmd = .preview }, .title = "Show or hide the preview" },
    .{ .do = .{ .cmd = .preview_side }, .title = "Preview beside the text" },
};
const for_text = [_]Item{
    .{ .do = .{ .cmd = .definition }, .title = "Go to definition" },
    .{ .do = .{ .cmd = .references }, .title = "Find all references" },
    .{ .do = .{ .cmd = .rename_symbol }, .title = "Rename symbol" },
    .{ .do = .{ .cmd = .format }, .title = "Format file" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .cut }, .title = "Cut" },
    .{ .do = .{ .cmd = .copy }, .title = "Copy" },
    .{ .do = .{ .cmd = .paste }, .title = "Paste" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .changes }, .title = "Show changes" },
    .{ .do = .{ .cmd = .file_history }, .title = "Git history of this file" },
    .{ .do = .{ .cmd = .undo_change }, .title = "Restore committed text here" },
};
const for_page = [_]Item{
    .{ .do = .{ .cmd = .copy }, .title = "Copy" },
    .{ .do = .{ .cmd = .select_all }, .title = "Select all" },
    .{ .do = .{ .cmd = .find }, .title = "Find" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .preview }, .title = "Hide the preview" },
};
const for_cell = [_]Item{
    .{ .do = .{ .cmd = .note_run }, .title = "Run cell" },
    .{ .do = .{ .cmd = .note_run_all }, .title = "Run all cells" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .note_add_code }, .title = "Add code cell below" },
    .{ .do = .{ .cmd = .note_add_text }, .title = "Add text cell below" },
    .{ .do = .{ .cmd = .note_kind }, .title = "Change between code and text" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .note_up }, .title = "Move up" },
    .{ .do = .{ .cmd = .note_down }, .title = "Move down" },
    .{ .do = .{ .cmd = .note_delete }, .title = "Delete cell" },
};
const for_table = [_]Item{
    .{ .do = .{ .cmd = .cut }, .title = "Cut" },
    .{ .do = .{ .cmd = .copy }, .title = "Copy" },
    .{ .do = .{ .cmd = .paste }, .title = "Paste" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .as_text }, .title = "Show as text" },
    .{ .do = .{ .cmd = .changes }, .title = "Show changes" },
};

const for_terminal = [_]Item{
    .{ .do = .{ .cmd = .terminal_new }, .title = "New terminal" },
    .{ .do = .{ .cmd = .terminal_right }, .title = "Split right" },
    .{ .do = .{ .cmd = .terminal_down }, .title = "Split down" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .copy }, .title = "Copy" },
    .{ .do = .{ .cmd = .paste }, .title = "Paste" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .terminal_close }, .title = "Close" },
    .{ .do = .{ .cmd = .terminal_settings }, .title = "Settings" },
};
const for_split = [_]Item{
    .{ .do = .{ .cmd = .terminal_right }, .title = "Split right" },
    .{ .do = .{ .cmd = .terminal_left }, .title = "Split left" },
    .{ .do = .{ .cmd = .terminal_up }, .title = "Split up" },
    .{ .do = .{ .cmd = .terminal_down }, .title = "Split down" },
};
const for_dock = [_]Item{
    .{ .do = .{ .cmd = .dock_left }, .title = "Dock left" },
    .{ .do = .{ .cmd = .dock_bottom }, .title = "Dock at the bottom" },
    .{ .do = .{ .cmd = .dock_right }, .title = "Dock right" },
    .{ .do = .line },
    .{ .do = .{ .cmd = .terminal_settings }, .title = "Settings" },
};
pub fn splits(a: *App) void {
    a.menu.items = &for_split;
    a.menu.at = null;
    a.menu.x = a.mouse.x;
    a.menu.y = a.mouse.y;
    a.hover = null;
}

pub const State = struct {
    items: []const Item = &.{},
    at: ?usize = null,
    x: f32 = 0,
    y: f32 = 0,
    /// The file or folder it is about.
    path: []u8 = "",
    dir: bool = false,

    pub fn isOpen(s: *const State) bool {
        return s.items.len > 0;
    }
};

/// Open the menu for what is under the mouse. False when there is none.
pub fn open(a: *App, act: ui.Act, mods: term.Mods) !bool {
    const m = &a.menu;
    var path: []const u8 = "";
    m.dir = false;
    m.items = switch (act) {
        .row => |i| blk: {
            if (i >= a.tree.rows.len) return false;
            const r = a.tree.rows[i];
            a.row = i;
            a.focus = .tree;
            path = r.path;
            m.dir = r.dir;
            break :blk if (i == 0) &for_root else &for_file;
        },
        .side_head => blk: {
            path = a.root;
            m.dir = true;
            break :blk &for_root;
        },
        .tab, .tab_close => |i| blk: {
            try a.show(i);
            path = a.p.tabs.items[i].path orelse "";
            break :blk &for_tab;
        },
        .code => blk: {
            const d = a.doc() orelse return false;
            if (d.image != null or d.view != .text) return false;
            a.focus = .code;
            const p = a.textAt(d);
            if (p < d.main().lo() or p > d.main().hi() or d.main().empty()) {
                d.select(.at(p));
                d.reveal = .no;
            }
            break :blk &for_text;
        },
        .note => |x| blk: {
            if (x != .cell) return false;
            try @import("../notebook/notebook.zig").click(a, x, 1);
            break :blk &for_cell;
        },
        .page => blk: {
            if (@import("../preview/view.zig").front(a) == null) return false;
            a.focus = .code;
            break :blk &for_page;
        },
        .table => |x| blk: {
            try @import("../preview/table.zig").click(a, x, 1);
            break :blk &for_table;
        },
        .terminal => |x| blk: {
            if (x.do != .screen and x.do != .tab or terminal.takes(a, x.on, mods) and x.do == .screen) return false;
            terminal.aim(a, x);
            break :blk &for_terminal;
        },
        .cmd => |c| if (c == .terminal) &for_dock else return false,
        else => return false,
    };
    try aim(a, path);
    m.at = null;
    m.x = a.mouse.x;
    m.y = a.mouse.y;
    a.hover = null;
    return true;
}

fn aim(a: *App, path: []const u8) !void {
    const own = try a.gpa.dupe(u8, path);
    a.gpa.free(a.menu.path);
    a.menu.path = own;
}

pub fn close(a: *App) void {
    a.menu.items = &.{};
}

/// Aim at the selected row of the tree, for keys and commands.
pub fn atRow(a: *App) !void {
    const r = if (a.row < a.tree.rows.len) a.tree.rows[a.row] else null;
    a.menu.dir = r == null or r.?.dir;
    try aim(a, if (r) |x| x.path else a.root);
}

pub fn press(a: *App, code: u21) !void {
    const m = &a.menu;
    const n = m.items.len;
    if (m.items.ptr == &for_predictions and (code == key.left or code == key.right)) {
        m.at = 7;
        a.set.prediction_mode = if (code == key.left) .eager else .subtle;
        return;
    }
    switch (code) {
        key.up, key.down => {
            var i = m.at orelse if (code == key.up) 0 else n - 1;
            for (0..n) |_| {
                i = if (code == key.up) (i + n - 1) % n else (i + 1) % n;
                if (m.items[i].do != .line) break;
            }
            m.at = i;
        },
        key.enter => if (m.at) |i| try run(a, i) else close(a),
        else => close(a),
    }
}

pub fn click(a: *App, x: Act) !void {
    switch (x) {
        .nothing => {},
        .item => |i| try run(a, i),
        .subtle => |subtle| {
            a.menu.at = 7;
            a.set.prediction_mode = if (subtle) .subtle else .eager;
        },
    }
}

fn run(a: *App, i: usize) !void {
    if (i >= a.menu.items.len) return;
    const do = if (a.menu.items.ptr == &for_predictions and i == 1 and a.zeta.signed)
        Do{ .cmd = .zeta_logout }
    else
        a.menu.items[i].do;
    if (a.menu.items.ptr != &for_predictions) close(a);
    const path = a.menu.path;
    switch (do) {
        .line => {},
        .cmd => |c| try a.command(c),
        .open => if (a.menu.dir) try a.activate(a.row) else try a.openPath(try a.frame.allocator().dupe(u8, path)),
        .preview => {
            try a.openPath(try a.frame.allocator().dupe(u8, path));
            if (a.file()) |d| if (d.view != .preview) page.toggle(a);
        },
        .new_file => try begin(a, .new_file),
        .new_folder => try begin(a, .new_folder),
        .rename => try begin(a, .move),
        .trash => try begin(a, .trash),
        .history => try changes.history(a, path),
        .copy_path => {
            if (path.len == 0) return a.say(true, "This tab is not a file yet", .{});
            try a.setClip(path);
            a.say(false, "Copied the path", .{});
        },
        .copy_relative => {
            if (path.len == 0) return a.say(true, "This tab is not a file yet", .{});
            try a.setClip(files.relative(a.root, path) orelse path);
            a.say(false, "Copied the relative path", .{});
        },
        .close => try a.command(.close),
        .close_others, .close_right => {
            const keep = a.file() orelse return;
            const from = a.p.indexOf(keep) orelse return;
            var left: usize = 0;
            var k = a.p.tabs.items.len;
            while (k > (if (do == .close_right) from + 1 else 0)) {
                k -= 1;
                const d = a.p.tabs.items[k];
                if (d == keep) continue;
                if (d.dirty() or d.job != null) left += 1 else a.closeTab(a.p, d);
            }
            try a.show(a.p.indexOf(keep).?);
            if (left > 0) a.say(false, "{d} tabs with unsaved changes stay open", .{left});
        },
        .reveal => {
            a.set.side_open = true;
            a.side = .files;
            a.focus = .tree;
        },
    }
}

/// Ask for a name, or whether to go on.
pub fn begin(a: *App, kind: @FieldType(App, "prompt")) !void {
    const path = a.menu.path;
    if (path.len == 0) return;
    if (kind != .new_file and kind != .new_folder and std.mem.eql(u8, path, a.root)) return;
    if (kind == .new_file or kind == .new_folder) if (!a.menu.dir) {
        try aim(a, try a.frame.allocator().dupe(u8, std.fs.path.dirname(path) orelse a.root));
        a.menu.dir = true;
    };
    const named = if (kind == .move) std.fs.path.basename(path) else "";
    if (kind != .trash and a.t.cols >= 50) {
        // Typed right there, in the sidebar.
        a.set.side_open = true;
        a.side = .files;
        if (kind == .move) try a.tree.reveal(path) else {
            try a.tree.reveal(a.menu.path);
            try a.tree.setOpen(a.menu.path, true);
        }
        _ = try a.refreshTree();
        try a.name_in.set(a.gpa, named);
        a.naming = .{ .kind = kind, .dir = kind == .new_folder or (kind == .move and a.menu.dir) };
        a.focus = .name;
        return;
    }
    a.ask(kind);
    try a.prompt_in.set(a.gpa, named);
    a.prompt_in.all = kind == .move;
}

fn no(a: *App, comptime fmt: []const u8, args: anytype) bool {
    a.say(true, fmt, args);
    return false;
}

/// Do what a typed name asks for. False when that is not possible.
pub fn finish(a: *App, want: @FieldType(App, "prompt"), typed: []const u8) !bool {
    const raw = std.mem.trim(u8, typed, " ");
    const name = std.mem.trim(u8, raw, "/");
    if (a.focus == .prompt) a.focus = .tree;
    if (name.len == 0) {
        a.focus = .tree;
        return true;
    }
    // A slash at the end makes it a folder.
    const kind = if (want == .new_file and std.mem.endsWith(u8, raw, "/")) .new_folder else want;
    const al = a.frame.allocator();
    const folder = if (kind == .move) std.fs.path.dirname(a.menu.path) orelse a.root else a.menu.path;
    const to = try std.fs.path.resolve(al, &.{ folder, name });
    const cwd = Io.Dir.cwd();
    switch (kind) {
        .new_folder => {
            if (exists(a, to)) return no(a, "{s} is there already", .{name});
            cwd.createDirPath(a.io, to) catch |e| return no(a, "Cannot make the folder: {s}", .{@errorName(e)});
            try a.tree.setOpen(to, true);
        },
        .new_file => {
            if (std.fs.path.dirname(to)) |p| cwd.createDirPath(a.io, p) catch |e| return no(a, "Cannot make the folder: {s}", .{@errorName(e)});
            const f = cwd.createFile(a.io, to, .{ .exclusive = true }) catch |e| return if (e == error.PathAlreadyExists) no(a, "{s} is there already", .{name}) else no(a, "Cannot make the file: {s}", .{@errorName(e)});
            f.close(a.io);
            try a.openPath(to);
        },
        .move => {
            const from = try al.dupe(u8, a.menu.path);
            if (std.mem.eql(u8, from, to)) {
                a.focus = .tree;
                return true;
            }
            if (!try moving.move(a, from, to)) return false;
        },
        else => return true,
    }
    if (a.focus == .name) a.focus = .tree;
    try moving.choose(a, to);
    return true;
}

fn exists(a: *App, path: []const u8) bool {
    return moving.exists(a.io, path);
}

pub fn trashNow(a: *App) !void {
    a.focus = .tree;
    const path = try a.frame.allocator().dupe(u8, a.menu.path);
    if (path.len == 0 or std.mem.eql(u8, path, a.root)) return;
    try a.trash(path);
    if (exists(a, path)) return;
    var i = a.docs.items.len;
    while (i > 0) {
        i -= 1;
        const d = a.docs.items[i];
        const p = d.path orelse continue;
        if (d.dirty() or d.job != null) continue;
        if (std.mem.eql(u8, p, path) or files.relative(path, p) != null) a.closeDoc(d);
    }
    a.focus = .tree;
    _ = try a.refreshTree();
}

fn enabled(a: *App, do: Do) bool {
    return switch (do) {
        .cmd => |c| switch (c) {
            .definition, .references, .rename_symbol, .format => if (a.doc()) |d| (d.servers[0] != null or d.servers[1] != null) else false,
            .changes, .undo_change, .file_history => a.git.state == .ready,
            else => true,
        },
        .history => !a.menu.dir and a.menu.path.len > 0 and a.git.state == .ready,
        .preview => !a.menu.dir and page.previewOf(a.menu.path) != null,
        else => true,
    };
}

/// Ctrl+C and Ctrl+V are for the programs in a terminal.
fn hint(a: *App, c: ui.Cmd) []const u8 {
    if (a.menu.items.ptr == &for_terminal) switch (c) {
        .copy => return "Ctrl+Shift+C",
        .paste => return "Ctrl+Shift+V",
        else => {},
    };
    return a.keyName(c);
}

pub fn draw(a: *App) void {
    const m = &a.menu;
    if (!m.isOpen()) return;
    const f = a.th;
    const predictions_open = m.items.ptr == &for_predictions;
    var dynamic = for_predictions;
    const items: []const Item = if (m.items.ptr == &for_predictions) blk: {
        if (a.zeta.signed) dynamic[1].do = .{ .cmd = .zeta_logout };
        for (&dynamic) |*item| if (item.do == .cmd) {
            item.title = @import("../zeta/view.zig").label(a, item.do.cmd);
        };
        break :blk &dynamic;
    } else m.items;
    var name: i32 = 0;
    var keys: i32 = 0;
    for (items) |it| {
        name = @max(name, term.width(it.title));
        if (it.do == .cmd) keys = @max(keys, term.width(hint(a, it.do.cmd)));
    }
    if (a.g.ready(a)) {
        const u = window.unit(a);
        const size = window.textSize(a);
        const rh = @round(if (predictions_open) @min(34 * u, @as(f32, @floatFromInt(a.t.rows)) * a.t.ch / 14) else 27 * u);
        const gap = @round(9 * u);
        var w: f32 = 0;
        var h: f32 = 10 * u;
        for (items) |it| {
            h += if (it.do == .line) gap else rh;
            const kw = if (it.do == .cmd) a.g.width(.ui, size * 0.9, hint(a, it.do.cmd)) + 24 * u else 0;
            w = @max(w, a.g.width(.ui, size, it.title) + kw);
        }
        w = @round(@max(w + 40 * u, 190 * u));
        const sw = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
        const sh = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
        if (predictions_open) w = @min(sw - 8, @max(330 * u, 21 * size));
        const box: Rect = .{ .x = @round(@max(@min(m.x, sw - w - 4), 0)), .y = @round(if (m.y + h > sh - 4) @max(m.y - h, 0) else m.y), .w = w, .h = @round(h) };
        a.g.surface(a, box, 7 * u);
        a.g.hit(box, .{ .menu = .nothing });
        var y = box.y + 5 * u;
        for (items, 0..) |it, i| {
            if (it.do == .line) {
                a.g.shape(.{ .x = box.x + 1, .y = @round(y + gap / 2), .w = box.w - 2, .h = 1 }, 0, f.border);
                y += gap;
                continue;
            }
            const r: Rect = .{ .x = box.x + 5 * u, .y = y, .w = box.w - 10 * u, .h = rh };
            if (predictions_open) {
                @import("../zeta/view.zig").menuRow(a, r, i, it.do.cmd, it.title, u, size);
                y += rh;
                continue;
            }
            const on = enabled(a, it.do);
            if (a.hovered(.{ .menu = .{ .item = i } })) m.at = i;
            if (m.at == i and on) a.g.shape(r, 4 * u, f.pop.mix(f.fg, 0.12));
            const ink = if (!on) f.faint else if (it.do == .trash and m.at == i) f.failure else f.fg;
            _ = a.g.text(a, .ui, size, .{ .x = r.x + 10 * u, .y = r.y, .w = r.w - 20 * u, .h = r.h }, .left, ink, it.title);
            if (it.do == .cmd) _ = a.g.text(a, .ui, size * 0.9, .{ .x = r.x + 10 * u, .y = r.y, .w = r.w - 20 * u, .h = r.h }, .right, f.faint, hint(a, it.do.cmd));
            a.g.hit(r, .{ .menu = if (on) .{ .item = i } else .nothing });
            y += rh;
        }
        return;
    }
    const w = @min(name + keys + 7, @as(i32, @intCast(a.t.cols)));
    const h: i32 = @intCast(items.len + 2);
    const cx: i32 = @intFromFloat(m.x / a.t.cw);
    const cy: i32 = @intFromFloat(m.y / a.t.ch);
    const b: ui.Box = .{ .x = @max(@min(cx, @as(i32, @intCast(a.t.cols)) - w), 0), .y = @max(@min(cy, @as(i32, @intCast(a.t.rows)) - h - @intFromBool(predictions_open)), 0), .w = w, .h = h };
    a.popup(b);
    a.hit(b, .{ .menu = .nothing });
    for (items, 0..) |it, i| {
        const r: ui.Box = .{ .x = b.x + 1, .y = b.y + 1 + @as(i32, @intCast(i)), .w = w - 2, .h = 1 };
        if (it.do == .line) continue;
        if (predictions_open and it.do.cmd == .zeta_mode) {
            for ([_][]const u8{ "Eager", "Subtle" }, 0..) |title, j| {
                const selected = (a.set.prediction_mode == .subtle) == (j == 1);
                const tab: ui.Box = .{ .x = r.x + @as(i32, @intCast(j)) * @divTrunc(r.w, 2), .y = r.y, .w = @divTrunc(r.w, 2), .h = 1 };
                if (selected) a.shape(.pop, a.px(tab), @splat(0), f.pop.mix(f.accent, 0.25));
                _ = a.put(tab.x + 1, tab.y, tab.w - 2, if (selected) f.accent else f.dim, if (selected) a.print("[ {s} ]", .{title}) else title);
                a.hit(tab, .{ .menu = .{ .subtle = j == 1 } });
            }
            continue;
        }
        const on = enabled(a, it.do);
        if (a.hovered(.{ .menu = .{ .item = i } })) m.at = i;
        if (m.at == i and on) a.shape(.pop, a.px(r), @splat(3 * a.u()), f.pop.mix(f.fg, 0.12));
        _ = a.put(r.x + 1, r.y, name, if (on) f.fg else f.faint, it.title);
        if (it.do == .cmd) {
            const s = hint(a, it.do.cmd);
            _ = a.put(r.x + r.w - 1 - term.width(s), r.y, keys, f.faint, s);
        }
        a.hit(r, .{ .menu = if (on) .{ .item = i } else .nothing });
    }
}
