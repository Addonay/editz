//! Projects: opening them, and finding them again as they were left.
const std = @import("std");
const terminal = @import("../project/terminal.zig");
const Io = std.Io;
const files = @import("../project/files.zig");
const doc_mod = @import("../text/doc.zig");
const panes = @import("panes.zig");
const welcome = @import("home.zig");
const Doc = doc_mod.Doc;
const runner = @import("../project/run.zig");
const projects = @import("../project/projects.zig");
const intel = @import("../lsp/intel.zig");

const moving = @import("../project/moving.zig");
const App = @import("ui.zig").App;

pub fn projectsPath(a: *App) ?[]u8 {
    return std.fs.path.join(a.gpa, &.{ a.state_dir orelse return null, "projects.json" }) catch null;
}

/// Note this project and its open files.
pub fn remember(a: *App) void {
    if (a.lone) return;
    const path = a.projectsPath() orelse return;
    defer a.gpa.free(path);
    note(a, path, !a.restored) catch {}; // only the list of recent projects suffers
}
fn note(a: *App, path: []const u8, keep_files: bool) !void {
    var list: std.ArrayList(projects.File) = .empty;
    defer list.deinit(a.gpa);
    var active: usize = 0;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const index = try arena.allocator().alloc(?usize, a.docs.items.len);
    for (a.docs.items, index) |d, *at| {
        at.* = null;
        const p = d.path orelse continue;
        if (d == a.file()) active = list.items.len;
        at.* = list.items.len;
        try list.append(a.gpa, .{ .path = p, .line = if (d.asleep) d.wake_line else d.buf.lineOf(d.main().head) });
    }
    try projects.remember(a.gpa, a.io, path, .{
        .path = a.root,
        .at = @intCast(@divFloor(Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s)),
        .active = active,
        .files = list.items,
        .recent = welcome.recent(a, arena.allocator(), 9) catch &.{},
        .views = if (panes.many(a)) panes.save(a, arena.allocator(), a.top, index) catch null else null,
    }, keep_files);
}

/// Everything that is open, in a file of its own, for the copy of Editz that
/// takes over. Returns how to start that one: these go before the folder.
pub fn pack(a: *App, al: std.mem.Allocator) ![]const []const u8 {
    const dir = a.state_dir orelse return &.{};
    const path = try std.fmt.allocPrint(al, "{s}/reload-{d}.json", .{ dir, std.os.linux.getpid() });
    try note(a, path, false);
    const how: []const []const u8 = &.{ if (a.restored) "--reload" else "--reload-files", path };
    return std.mem.concat(al, []const u8, &.{ if (a.lone) &.{"--lone"} else &.{}, how });
}
/// The other side of `pack`. Without `whole` the files were not all that the
/// project had open, so those from before are still kept for it.
pub fn unpack(a: *App, path: []const u8, whole: bool) !void {
    defer Io.Dir.cwd().deleteFile(a.io, path) catch {};
    try bringBack(a, path, true);
    a.restored = whole;
}

/// Open what was open in this project last time.
pub fn restore(a: *App) !void {
    a.restored = true;
    a.home.shown = false;
    const path = a.projectsPath() orelse return;
    defer a.gpa.free(path);
    try bringBack(a, path, false);
}
fn bringBack(a: *App, path: []const u8, always: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    for (projects.load(arena.allocator(), a.io, path)) |p| if (std.mem.eql(u8, p.path, a.root)) {
        try welcome.known(a, p.recent);
        if (!always and !a.set.reopen) return;
        const wanted = if (p.active < p.files.len) p.files[p.active].path else "";
        // Only the tab in front is read; the others when they are shown.
        const got = try arena.allocator().alloc(?*Doc, @min(p.files.len, 100));
        @memset(got, null);
        for (p.files[0..got.len], got) |f, *to| {
            _ = Io.Dir.cwd().statFile(a.io, f.path, .{}) catch continue; // gone by now
            const known = for (a.docs.items) |d| {
                if (d.path != null and std.mem.eql(u8, d.path.?, f.path)) break true;
            } else false;
            if (known) continue;
            const d = try Doc.dozing(a.gpa, a.io, f.path, f.line);
            errdefer d.destroy();
            try a.docs.append(a.gpa, d);
            to.* = d;
        }
        var used: ?*panes.Pane = null;
        if (p.views) |v| try panes.restore(a, a.p, v, got, &used, 0);
        for (got) |x| if (x) |d| {
            for (a.views.items) |v| {
                if (v.indexOf(d) != null) break;
            } else try a.p.tabs.append(a.gpa, d);
        };
        panes.sweep(a);
        if (used) |v| if (std.mem.findScalar(*panes.Pane, a.views.items, v) != null) {
            _ = a.look(v);
        };
        for (a.p.tabs.items, 0..) |d, i| if (used == null and d.path != null and std.mem.eql(u8, d.path.?, wanted)) {
            a.p.front = i;
        };
        if (a.p.tabs.items.len > 0) try a.show(@min(a.p.front, a.p.tabs.items.len - 1));
    };
}

/// Quit, or go on to the next project.
pub fn leave(a: *App) !void {
    moving.settle(a);
    const root = a.then_root orelse {
        a.quit = true;
        return;
    };
    a.then_root = null;
    a.remember();
    a.lone = false;
    a.store.showSide(&a.set);
    a.home.shown = false;
    while (a.docs.items.len > 0) a.closeDoc(a.docs.items[a.docs.items.len - 1]);
    a.zeta.clear(a.gpa);
    intel.close(a);
    a.intel.client.root = root;
    a.git.close();
    a.git.root = root;
    a.moving.forget(a.gpa);
    a.changes.message.buf.clearRetainingCapacity();
    a.changes.message.cur = 0;
    runner.forget(a);
    terminal.forget(a);
    // The background threads read the old path.
    a.hunt.forget(a.gpa);
    if (a.walker) |w| w.destroy();
    a.walker = null;
    a.tree.deinit();
    if (a.root_own) |x| a.gpa.free(x);
    a.root_own = root;
    a.root = root;
    a.tree = .init(a.gpa, a.io, root);
    a.tree.hidden = a.set.hidden;
    a.row = 0;
    a.row_top = 0;
    a.row_slip = 0;
    a.row_left = 0;
    a.focus = .code;
    a.p.find_open = false;
    _ = try a.tree.refresh();
    a.row = a.tree.rows.len;
    try a.restore();
    a.remember();
    a.say(false, "Opened {s}", .{std.fs.path.basename(root)});
}

pub fn openProject(a: *App, path: []const u8) !void {
    if (std.mem.eql(u8, path, a.root)) return;
    const own = try a.gpa.dupe(u8, path);
    if (a.then_root) |x| a.gpa.free(x);
    a.then_root = own;
    for (a.docs.items) |d| if (d.dirty()) return a.ask(.quit);
    for (a.docs.items) |d| if (d.job != null) {
        a.then = .quit;
        return;
    };
    try a.leave();
}

/// `~/x` for a path in the home folder.
pub fn short(a: *App, path: []const u8) []const u8 {
    const home = a.env.get("HOME") orelse return path;
    if (std.mem.eql(u8, home, path)) return "~";
    return if (files.relative(home, path)) |x| a.print("~/{s}", .{x}) else path;
}

pub fn addPlace(a: *App, path: []const u8) !void {
    if (std.mem.eql(u8, path, a.root)) return;
    for (a.places.items) |p| if (std.mem.eql(u8, p, path)) return;
    try a.places.append(a.place_arena.allocator(), path);
}

pub fn addFolders(a: *App, parent: []const u8, prefix: []const u8) !void {
    const alloc = a.place_arena.allocator();
    var dir = Io.Dir.openDirAbsolute(a.io, parent, .{ .iterate = true }) catch return;
    defer dir.close(a.io);
    const from = a.places.items.len;
    var it = dir.iterate();
    while (it.next(a.io) catch null) |e| {
        if (e.kind != .directory or files.skipped(e.name) or a.places.items.len > 3000) continue;
        if (e.name[0] == '.' and (prefix.len == 0 or prefix[0] != '.')) continue;
        if (!std.ascii.startsWithIgnoreCase(e.name, prefix)) continue;
        try a.addPlace(try std.fs.path.join(alloc, &.{ parent, e.name }));
    }
    if (from < a.places.items.len) std.mem.sort([]const u8, a.places.items[from..], {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.ascii.lessThanIgnoreCase(x, y);
        }
    }.less);
}

/// Recent projects, then their neighbours; or what a typed path leads to.
pub fn findPlaces(a: *App) !void {
    _ = a.place_arena.reset(.retain_capacity);
    a.places = .empty;
    a.recent = 0;
    const alloc = a.place_arena.allocator();
    const q = a.pick_in.buf.items;
    if (q.len > 0 and (q[0] == '/' or q[0] == '~')) {
        const home = a.env.get("HOME") orelse "/";
        const full = if (q[0] == '~') try std.mem.concat(alloc, u8, &.{ home, q[1..] }) else try alloc.dupe(u8, q);
        const cut = std.mem.findScalarLast(u8, full, '/') orelse return;
        const parent = if (cut == 0) "/" else full[0..cut];
        const whole = std.mem.trimEnd(u8, full, "/");
        if (whole.len > 0) if (Io.Dir.cwd().statFile(a.io, whole, .{})) |st| {
            if (st.kind == .directory) try a.addPlace(try std.fs.path.resolve(alloc, &.{whole}));
        } else |_| {};
        return a.addFolders(try std.fs.path.resolve(alloc, &.{parent}), full[cut + 1 ..]);
    }
    const path = a.projectsPath() orelse return;
    defer a.gpa.free(path);
    for (projects.load(alloc, a.io, path)) |p| {
        const st = Io.Dir.cwd().statFile(a.io, p.path, .{}) catch continue;
        if (st.kind == .directory) try a.addPlace(p.path);
    }
    a.recent = a.places.items.len;
    if (std.fs.path.dirname(a.root)) |d| try a.addFolders(d, "");
    for (0..@min(a.recent, 5)) |i| if (std.fs.path.dirname(a.places.items[i])) |d| try a.addFolders(d, "");
}
