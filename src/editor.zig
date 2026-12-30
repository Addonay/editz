//! Workspace state, commands and native events. All paths stored in tabs are
//! absolute. UI hit regions only hold indices, never borrowed document text.
const std = @import("std");
const z = @import("zer0");
const os = z.os;
const doc = @import("document.zig");
const Document = doc.Document;
const project = @import("project.zig");
const layout = @import("layout.zig");
const Box = layout.Box;
const fs = std.fs.path;
const cwd = std.Io.Dir.cwd();
const eql = std.mem.eql;

pub const Mode = enum { edit, commands, files, find, goto, save_as, confirm, settings };
pub const Cmd = enum { find, replace, goto, commands, new, open, save, save_as, close, next, prev, undo, redo, sidebar, flip, settings, bigger, smaller, normal, refresh, quit, numbers, guides, blink };
pub const Entry = struct { cmd: Cmd, title: []const u8, keys: []const u8 };
pub const commands = [_]Entry{
    .{ .cmd = .find, .title = "buffer search: find", .keys = "Ctrl-F" },
    .{ .cmd = .replace, .title = "buffer search: find and replace", .keys = "Ctrl-H" },
    .{ .cmd = .goto, .title = "buffer: go to line", .keys = "Ctrl-G" },
    .{ .cmd = .commands, .title = "command palette: all commands", .keys = "Ctrl-P" },
    .{ .cmd = .undo, .title = "editor: undo", .keys = "Ctrl-Z" },
    .{ .cmd = .redo, .title = "editor: redo", .keys = "Ctrl-Y" },
    .{ .cmd = .new, .title = "file: new", .keys = "Ctrl-N" },
    .{ .cmd = .open, .title = "file: open", .keys = "Ctrl-E" },
    .{ .cmd = .save, .title = "file: save", .keys = "Ctrl-S" },
    .{ .cmd = .save_as, .title = "file: save as", .keys = "Alt-Shift-S" },
    .{ .cmd = .close, .title = "pane: close tab", .keys = "Ctrl-W" },
    .{ .cmd = .next, .title = "pane: next tab", .keys = "Ctrl-Tab" },
    .{ .cmd = .prev, .title = "pane: previous tab", .keys = "Ctrl-Shift-Tab" },
    .{ .cmd = .refresh, .title = "project: refresh files", .keys = "F5" },
    .{ .cmd = .quit, .title = "window: quit", .keys = "Ctrl-Q" },
};
pub const settings = [_]Entry{
    .{ .cmd = .settings, .title = "editz: settings", .keys = "Ctrl-," },
    .{ .cmd = .sidebar, .title = "workspace: toggle sidebar", .keys = "Ctrl-B" },
    .{ .cmd = .flip, .title = "workspace: move sidebar", .keys = "Alt-B" },
    .{ .cmd = .bigger, .title = "editor: increase font size", .keys = "Ctrl-+" },
    .{ .cmd = .smaller, .title = "editor: decrease font size", .keys = "Ctrl--" },
    .{ .cmd = .normal, .title = "editor: reset font size", .keys = "Ctrl-0" },
    .{ .cmd = .numbers, .title = "editor: toggle line numbers", .keys = "" },
    .{ .cmd = .guides, .title = "editor: toggle indent guides", .keys = "" },
    .{ .cmd = .blink, .title = "editor: toggle cursor blink", .keys = "" },
};
pub const SearchAction = enum { previous, next, one, all, close };
pub const FieldHit = struct { origin: f32, pitch: f32, replacement: bool = false };
pub const Hit = union(enum) { search: SearchAction, tab: usize, close: usize, tree: usize, cmd: Cmd, item: usize, answer: os.Key, resize, scroll, across, body, field: FieldHit };
const Region = struct { box: Box, hit: Hit };
pub const Choice = struct { text: []const u8, keys: []const u8 = "", cmd: ?Cmd = null };
const Target = struct { path: []const u8, line: usize = 1, col: usize = 1 };

fn target(io: std.Io, arg: []const u8) Target {
    if (cwd.access(io, arg, .{})) |_| return .{ .path = arg } else |_| {}
    var out: Target = .{ .path = arg };
    for (0..2) |_| {
        const at = std.mem.findScalarLast(u8, out.path, ':') orelse break;
        const n = std.fmt.parseInt(usize, out.path[at + 1 ..], 10) catch break;
        out.col = out.line;
        out.line = n;
        out.path = out.path[0..at];
    }
    return out;
}

pub fn resolve(alloc: std.mem.Allocator, io: std.Io, root: []const u8, path: []const u8) ![]const u8 {
    const full = try fs.resolve(alloc, &.{ root, path });
    return cwd.realPathFileAlloc(io, full, alloc) catch |err| switch (err) {
        error.FileNotFound => full,
        else => return err,
    };
}

pub const App = struct {
    a: std.mem.Allocator,
    io: std.Io,
    tree: project.Tree,
    tabs: std.ArrayList(Document) = .empty,
    current: usize = 0,
    tab_left: f32 = 0,
    side: bool = true,
    right: bool = true,
    side_width: f32 = 256,
    numbers: bool = true,
    guides: bool = true,
    blink: bool = true,
    caret_on: bool = true,
    blink_at: u64 = 0,
    size: f32 = 24,
    frame: std.heap.ArenaAllocator,
    picker: std.heap.ArenaAllocator,
    mode: Mode = .edit,
    query: z.ui.TextField,
    replacement: z.ui.TextField,
    replace_open: bool = false,
    editing_replacement: bool = false,
    paths: []const []const u8 = &.{},
    matches: std.ArrayList(Choice) = .empty,
    selected: usize = 0,
    first: usize = 0,
    hits: std.ArrayList(Region) = .empty,
    bounds: layout.Layout = std.mem.zeroes(layout.Layout),
    cw: f32 = 12,
    lh: f32 = 31,
    x0: f32 = 88,
    rows: usize = 20,
    cols: usize = 80,
    reveal: bool = true,
    mx: f32 = -1,
    my: f32 = -1,
    drag: enum { none, select, resize, scroll, across } = .none,
    mods: os.Modifiers = .{},
    scroll_y: f32 = 0,
    scroll_x: f32 = 0,
    status: [192]u8 = undefined,
    message: []const u8 = "",
    closing: enum { none, tab, all } = .none,
    quit: bool = false,
    sequence: u64 = 0,
    paste: ?struct { request: u32, sequence: u64 } = null,

    pub const paint = @import("view.zig").paint;
    pub const event = @import("input.zig").event;

    pub fn init(args: std.process.Init, argv: []const []const u8) !App {
        const tmp = args.arena.allocator();
        const a = args.gpa;
        const here = try cwd.realPathFileAlloc(args.io, ".", tmp);
        var root: ?[]const u8 = null;
        var files: std.ArrayList(Target) = .empty;
        for (argv) |arg| {
            var x = target(args.io, arg);
            x.path = try resolve(tmp, args.io, here, x.path);
            if (cwd.statFile(args.io, x.path, .{})) |st| {
                if (st.kind == .directory) {
                    root = x.path;
                    continue;
                }
            } else |_| {}
            try files.append(tmp, x);
        }
        if (root == null and files.items.len > 0) {
            const path = files.items[0].path;
            if (here.len != 1 and (!std.mem.startsWith(u8, path, here) or path.len <= here.len or path[here.len] != '/'))
                root = fs.dirname(path);
        }
        var app: App = .{
            .a = a,
            .io = args.io,
            .tree = try .init(a, args.io, root orelse here),
            .frame = .init(a),
            .picker = .init(a),
            .query = .init(a),
            .replacement = .init(a),
        };
        errdefer app.deinit();
        for (files.items) |x| {
            try app.open(x.path);
            const d = app.active().?;
            d.move(d.at(x.line -| 1, x.col -| 1), false);
        }
        app.current = 0;
        return app;
    }

    pub fn deinit(app: *App) void {
        for (app.tabs.items) |*d| d.deinit();
        app.tabs.deinit(app.a);
        app.tree.deinit();
        app.frame.deinit();
        app.picker.deinit();
        app.query.deinit();
        app.replacement.deinit();
        app.hits.deinit(app.a);
        app.matches.deinit(app.a);
    }

    pub fn active(app: *App) ?*Document {
        return if (app.tabs.items.len > 0) &app.tabs.items[app.current] else null;
    }

    pub fn open(app: *App, path: []const u8) !void {
        for (app.tabs.items, 0..) |d, i| if (d.path != null and eql(u8, path, d.path.?)) {
            app.current = i;
            app.reveal = true;
            return;
        };
        try app.tabs.ensureUnusedCapacity(app.a, 1);
        app.tabs.appendAssumeCapacity(try Document.open(app.a, app.io, path));
        app.current = app.tabs.items.len - 1;
        app.reveal = true;
        // The tree rebuild invalidates paths borrowed from its rows.
        try app.tree.reveal(app.active().?.path.?);
    }

    pub fn now(app: *const App) u64 {
        return @intCast(std.Io.Clock.awake.now(app.io).nanoseconds);
    }
    pub fn timeout(app: *const App) ?u64 {
        return if (app.blink and app.mode == .edit and app.tabs.items.len > 0) app.blink_at -| app.now() else null;
    }
    pub fn tick(app: *App) bool {
        if ((app.timeout() orelse return false) > 0) return false;
        app.caret_on = !app.caret_on;
        app.blink_at = app.now() + 530 * std.time.ns_per_ms;
        return true;
    }
    pub fn interacted(app: *App) void {
        app.sequence +%= 1;
        app.caret_on = true;
        app.blink_at = app.now() + 530 * std.time.ns_per_ms;
        app.message = "";
    }
    pub fn report(app: *App, err: anyerror) bool {
        app.message = switch (err) {
            error.ChangedOnDisk => "File changed on disk. Use Save As to keep your edits.",
            error.PathAlreadyExists => "That file already exists. Choose a new name.",
            error.NotUtf8Text => "Only UTF-8 text files can be opened.",
            error.FileTooBig, error.StreamTooLong => "This file exceeds the 16 MiB limit.",
            else => std.fmt.bufPrint(&app.status, "Could not complete action ({s})", .{@errorName(err)}) catch "Action failed",
        };
        return true;
    }
    pub fn hit(app: *App, box: Box, h: Hit) !void {
        try app.hits.append(app.a, .{ .box = box, .hit = h });
    }
    pub fn under(app: *const App) ?Hit {
        var n = app.hits.items.len;
        while (n != 0) {
            n -= 1;
            const r = app.hits.items[n];
            if (r.box.contains(app.mx, app.my)) return r.hit;
        }
        return null;
    }
    pub fn field(app: *App) ?*z.ui.TextField {
        return switch (app.mode) {
            .edit => if (app.active()) |d| &d.field else null,
            .confirm => null,
            .find => if (app.editing_replacement) &app.replacement else &app.query,
            else => &app.query,
        };
    }
    pub fn changed(app: *App) !void {
        if (app.mode == .edit) {
            if (app.active()) |d| try d.index();
            app.reveal = true;
        } else try app.filter();
    }
    pub fn prompt(app: *App, mode: Mode) !void {
        app.drag = .none;
        app.mode = mode;
        app.selected = 0;
        app.first = 0;
        app.replace_open = false;
        app.editing_replacement = false;
        app.replacement.clearHistory();
        try app.replacement.setText("");
        app.query.clearHistory();
        try app.query.setText("");
        app.paths = &.{};
        app.matches.clearRetainingCapacity();
        _ = app.picker.reset(.retain_capacity);
        if (mode == .files) app.paths = try app.tree.inventory(app.picker.allocator());
        if (mode == .find) if (app.active()) |d| {
            const s = d.field.selectedText();
            if (s.len < 256 and std.mem.findScalar(u8, s, '\n') == null) try app.query.setText(s);
            app.query.selectAll();
        };
        try app.filter();
    }
    pub fn filter(app: *App) !void {
        app.selected = 0;
        app.first = 0;
        app.matches.clearRetainingCapacity();
        const q = app.query.text();
        if (app.mode == .commands or app.mode == .settings) {
            const list: []const Entry = if (app.mode == .commands) &(commands ++ settings) else settings[1..];
            for (list) |e| if (project.matches(e.title, q)) {
                try app.matches.append(app.a, .{ .text = e.title, .keys = e.keys, .cmd = e.cmd });
            };
        } else if (app.mode == .files) {
            for (app.paths) |path| if (project.matches(path, q)) {
                try app.matches.append(app.a, .{ .text = path });
            };
        }
    }

    pub fn search(app: *App, action: SearchAction) !void {
        const d = app.active() orelse return;
        const q = app.query.text();
        switch (action) {
            .next, .previous => if (!d.find(q, action == .previous)) {
                app.message = "No matches";
            },
            .one, .all => {
                const n = try d.replace(q, app.replacement.text(), action == .all);
                app.message = if (n == 0) "No matches" else std.fmt.bufPrint(&app.status, "Replaced {d}", .{n}) catch "";
            },
            .close => app.mode = .edit,
        }
        app.reveal = true;
    }

    pub fn submit(app: *App, backwards: bool) !void {
        const q = app.query.text();
        const tmp = app.frame.allocator();
        switch (app.mode) {
            .commands, .settings, .files => {
                if (app.matches.items.len == 0) {
                    if (app.mode != .files or q.len == 0) return;
                    try app.open(try resolve(tmp, app.io, app.tree.root, q));
                } else {
                    const item = app.matches.items[app.selected];
                    if (item.cmd) |cmd| {
                        app.mode = .edit;
                        return app.command(cmd);
                    }
                    try app.open(try resolve(tmp, app.io, app.tree.root, item.text));
                }
            },
            .find => return app.search(if (backwards) .previous else .next),
            .goto => {
                const d = app.active() orelse return;
                const row = try std.fmt.parseInt(usize, q, 10);
                d.move(d.at(row -| 1, 0), false);
                app.reveal = true;
            },
            .save_as => {
                if (q.len == 0) return;
                try app.save(try resolve(tmp, app.io, app.tree.root, q));
                return;
            },
            else => return,
        }
        app.mode = .edit;
    }

    pub fn save(app: *App, dest: ?[]const u8) !void {
        const d = app.active() orelse return;
        const path = dest orelse d.path orelse return app.prompt(.save_as);
        const created = dest != null or !d.existed;
        for (app.tabs.items) |*other| if (other != d and std.mem.eql(u8, other.path orelse "", path)) return error.PathAlreadyExists;
        try d.save(app.io, path);
        app.mode = .edit;
        app.message = "Saved";
        if (created) app.tree.reveal(d.path.?) catch {
            app.message = "Saved. Press F5 to refresh the sidebar.";
        };
        if (app.closing != .none) try app.finishClose();
    }

    fn remove(app: *App) void {
        var old = app.tabs.orderedRemove(app.current);
        old.deinit();
        app.current = @min(app.current, app.tabs.items.len -| 1);
        app.reveal = true;
    }
    pub fn finishClose(app: *App) !void {
        app.mode = .edit;
        app.remove();
        if (app.closing == .all) return app.requestClose(true);
        app.closing = .none;
    }
    pub fn requestClose(app: *App, all: bool) !void {
        app.interacted();
        app.closing = if (all) .all else .tab;
        if (all) {
            for (app.tabs.items, 0..) |d, i| if (d.dirty) {
                app.current = i;
                return app.prompt(.confirm);
            };
            app.quit = true;
        } else if (app.active()) |d| {
            if (d.dirty) return app.prompt(.confirm);
            app.remove();
        }
        app.closing = .none;
    }

    pub fn command(app: *App, cmd: Cmd) !void {
        const d = app.active();
        switch (cmd) {
            .new => {
                try app.tabs.ensureUnusedCapacity(app.a, 1);
                app.tabs.appendAssumeCapacity(try Document.init(app.a, ""));
                app.current = app.tabs.items.len - 1;
            },
            .open => return app.prompt(.files),
            .commands => return app.prompt(.commands),
            .settings => return app.prompt(.settings),
            .goto => if (d != null) return app.prompt(.goto),
            .find, .replace => if (d != null) {
                try app.prompt(.find);
                app.replace_open = cmd == .replace;
            },
            .save => return app.save(null),
            .save_as => if (d != null) return app.prompt(.save_as),
            .quit => return app.requestClose(true),
            .close => return app.requestClose(false),
            .next, .prev => if (d != null) {
                const n = app.tabs.items.len;
                app.current = (app.current + if (cmd == .next) @as(usize, 1) else n - 1) % n;
            },
            .undo, .redo => if (d) |file| {
                _ = if (cmd == .undo) try file.field.undo() else try file.field.redo();
                try file.index();
            },
            .sidebar => app.side = !app.side,
            .flip => app.right = !app.right,
            .numbers => app.numbers = !app.numbers,
            .guides => app.guides = !app.guides,
            .blink => app.blink = !app.blink,
            .refresh => try app.tree.refresh(),
            .bigger => app.size = @min(56, app.size + 1),
            .smaller => app.size = @max(9, app.size - 1),
            .normal => app.size = 24,
        }
        app.reveal = true;
    }
};

test "file line and column suffix" {
    const x = target(std.testing.io, "missing.zig:17:8");
    try std.testing.expectEqualStrings("missing.zig", x.path);
    try std.testing.expectEqual(17, x.line);
    try std.testing.expectEqual(8, x.col);
}
