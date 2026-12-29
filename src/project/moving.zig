//! Moving files and folders, by a new name or by dragging them in the
//! sidebar, with the open tabs and the imports that lead to them.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const files = @import("files.zig");
const imports = @import("imports.zig");
const intel = @import("../lsp/intel.zig");
const disk = @import("../text/disk.zig");
const doc_mod = @import("../text/doc.zig");
const Doc = doc_mod.Doc;
const Stamp = doc_mod.Stamp;
const App = @import("../ui/ui.zig").App;

/// Bigger files are not source code.
const most = 4 << 20;

pub const State = struct {
    job: ?*Job = null,
    /// Every move, so that they can be taken back.
    done: std.ArrayList(imports.Move) = .empty,
    /// The closed folder under what is being dragged, and since when.
    over: usize = 0,
    since: i64 = 0,

    pub fn deinit(s: *State, gpa: Allocator) void {
        s.forget(gpa);
        s.done.deinit(gpa);
    }
    /// The moves of another project are not taken back here.
    pub fn forget(s: *State, gpa: Allocator) void {
        for (s.done.items) |m| free(gpa, m);
        s.done.clearRetainingCapacity();
    }
};
fn free(gpa: Allocator, m: imports.Move) void {
    gpa.free(m.from);
    gpa.free(m.to);
}

const Change = struct { path: []const u8, text: []const u8, stamp: Stamp, skip: bool = false };

/// Reads the project after a move, and then writes what has to change.
const Job = struct {
    gpa: Allocator,
    io: Io,
    arena: std.heap.ArenaAllocator,
    fixer: imports.Fixer,
    changes: std.ArrayList(Change) = .empty,
    writing: bool = false,
    written: usize = 0,
    failed: usize = 0,
    ready: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,

    fn start(a: *App, from: []const u8, to: []const u8) !*Job {
        const j = try a.gpa.create(Job);
        errdefer a.gpa.destroy(j);
        j.* = .{ .gpa = a.gpa, .io = a.io, .arena = .init(a.gpa), .fixer = undefined };
        errdefer j.arena.deinit();
        const al = j.arena.allocator();
        j.fixer = .{ .al = al, .io = a.io, .root = try al.dupe(u8, a.root), .move = .{ .from = try al.dupe(u8, from), .to = try al.dupe(u8, to) } };
        j.go();
        return j;
    }
    fn go(j: *Job) void {
        j.ready.store(false, .release);
        j.thread = std.Thread.spawn(.{}, run, .{j}) catch null;
        if (j.thread == null) j.run();
    }
    fn destroy(j: *Job) void {
        if (j.thread) |t| t.join();
        j.arena.deinit();
        j.gpa.destroy(j);
    }
    fn run(j: *Job) void {
        defer j.ready.store(true, .release);
        if (j.writing) return j.write();
        j.read() catch {
            j.failed += 1;
        };
    }

    fn read(j: *Job) !void {
        const w = try files.Walker.start(j.gpa, j.io, j.fixer.root);
        defer w.destroy();
        const al = j.arena.allocator();
        var i: usize = 0;
        while (true) {
            const last = w.done.load(.acquire);
            const list = w.found.slice();
            for (list[i..]) |rel| {
                if (imports.kindOf(rel) == null) continue;
                const path = try std.fs.path.join(al, &.{ j.fixer.root, rel });
                j.look(path) catch |e| if (e == error.OutOfMemory) return e;
            }
            i = list.len;
            if (last) return;
            try j.io.sleep(.fromMilliseconds(2), .awake);
        }
    }
    fn look(j: *Job, path: []const u8) !void {
        const cwd = Io.Dir.cwd();
        // What a link leads to is found by itself, if it is of this project.
        const st = try cwd.statFile(j.io, path, .{ .follow_symlinks = false });
        if (st.kind != .file or st.size > most) return;
        const s = try cwd.readFileAlloc(j.io, path, j.gpa, .limited(most + 1));
        defer j.gpa.free(s);
        if (std.mem.findScalar(u8, s[0..@min(s.len, 1024)], 0) != null) return;
        const list = try j.editsOf(path, s);
        if (list.len == 0) return;
        const al = j.arena.allocator();
        try j.changes.append(al, .{ .path = path, .text = try imports.applied(al, s, list), .stamp = disk.stampOf(st) });
    }
    /// For a file by where it is now.
    fn editsOf(j: *Job, path: []const u8, s: []const u8) ![]const doc_mod.Edit {
        const m = j.fixer.move;
        const old = try imports.mapped(j.fixer.al, .{ .from = m.to, .to = m.from }, path);
        return if (j.fixer.concerns(old, s)) j.fixer.edits(old, s) else &.{};
    }

    fn write(j: *Job) void {
        for (j.changes.items) |c| {
            if (c.skip) continue;
            j.put(c) catch {
                j.failed += 1;
                continue;
            };
            j.written += 1;
        }
    }
    fn put(j: *Job, c: Change) !void {
        const st = try Io.Dir.cwd().statFile(j.io, c.path, .{});
        if (!std.meta.eql(disk.stampOf(st), c.stamp)) return error.Changed;
        var s: disk.SaveJob = .{ .gpa = j.gpa, .io = j.io, .path = @constCast(c.path), .parts = &.{c.text}, .mapped = false, .total = c.text.len, .id = 0 };
        try s.write();
    }
};

fn no(a: *App, comptime fmt: []const u8, args: anytype) bool {
    a.say(true, fmt, args);
    return false;
}

pub fn exists(io: Io, path: []const u8) bool {
    _ = Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch |e| return e != error.FileNotFound;
    return true;
}

/// Move a file or folder. False when that is not possible, which it then says.
pub fn move(a: *App, from_path: []const u8, to_path: []const u8) !bool {
    if (!try carryOut(a, from_path, to_path)) return false;
    const own: imports.Move = .{ .from = try a.gpa.dupe(u8, from_path), .to = try a.gpa.dupe(u8, to_path) };
    errdefer free(a.gpa, own);
    try a.moving.done.append(a.gpa, own);
    return true;
}

fn carryOut(a: *App, from_path: []const u8, to_path: []const u8) !bool {
    const al = a.frame.allocator();
    const from = try al.dupe(u8, from_path);
    const to = try al.dupe(u8, to_path);
    const cwd = Io.Dir.cwd();
    const name = std.fs.path.basename(to);
    if (files.relative(from, to) != null) return no(a, "A folder cannot go into itself", .{});
    if (exists(a.io, to)) return no(a, "{s} is there already", .{name});
    if (a.moving.job != null) return no(a, "Still updating imports; try again", .{});
    for (a.docs.items) |d| if (d.job != null) return no(a, "Still saving; try again", .{});
    if (std.fs.path.dirname(to)) |p| cwd.createDirPath(a.io, p) catch |e| return no(a, "Cannot make the folder: {s}", .{App.explain(e)});
    cwd.renamePreserve(from, cwd, to, a.io) catch |e| switch (e) {
        error.PathAlreadyExists => return no(a, "{s} is there already", .{name}),
        // Not every file system can promise that nothing is replaced.
        error.OperationUnsupported => cwd.rename(from, cwd, to, a.io) catch |x| return no(a, "Not moved: {s}", .{App.explain(x)}),
        else => return no(a, "Not moved: {s}", .{App.explain(e)}),
    };
    const m: imports.Move = .{ .from = from, .to = to };
    // Open tabs go along.
    for (a.docs.items) |d| {
        const p = d.path orelse continue;
        const new = try imports.mapped(al, m, p);
        if (std.mem.eql(u8, new, p)) continue;
        intel.forget(a, d);
        a.git.forget(d);
        const stamp = d.stamp;
        try d.setPath(new);
        d.stamp = stamp;
        if (d.view != .changes) d.view = d.home();
    }
    // Folders stay open.
    var open: std.ArrayList([]const u8) = .empty;
    var it = a.tree.expanded.keyIterator();
    while (it.next()) |k| if (std.mem.eql(u8, k.*, from) or files.relative(from, k.*) != null) try open.append(al, try al.dupe(u8, k.*));
    for (open.items) |p| {
        try a.tree.setOpen(p, false);
        try a.tree.setOpen(try imports.mapped(al, m, p), true);
    }
    a.git.stale = true;
    if (a.set.update_imports) a.moving.job = try .start(a, from, to);
    const rel = files.relative(a.root, to) orelse to;
    a.say(false, "Moved {s} to {s}", .{ std.fs.path.basename(from), rel });
    return true;
}

pub fn undo(a: *App) !void {
    const m = a.moving.done.getLastOrNull() orelse return a.say(false, "No file was moved or renamed", .{});
    if (!exists(a.io, m.from) and !exists(a.io, m.to)) {
        // Something else has moved or deleted it since.
        free(a.gpa, a.moving.done.pop().?);
        return a.say(true, "{s} is not there any more", .{std.fs.path.basename(m.to)});
    }
    if (!try carryOut(a, m.to, m.from)) return;
    try choose(a, m.from);
    free(a.gpa, a.moving.done.pop().?);
}

/// Show it in the sidebar.
pub fn choose(a: *App, path: []const u8) !void {
    try a.tree.reveal(path);
    _ = try a.refreshTree();
    for (a.tree.rows, 0..) |r, i| if (std.mem.eql(u8, r.path, path)) {
        a.row = i;
        a.saw_row = false;
    };
}

pub fn tick(a: *App) !bool {
    const hovering = try hover(a);
    const j = a.moving.job orelse return hovering;
    if (!j.ready.load(.acquire)) return hovering;
    if (j.thread) |t| t.join();
    j.thread = null;
    if (!j.writing) {
        try inOpen(a, j);
        j.writing = true;
        j.go();
        return true;
    }
    a.moving.job = null;
    defer j.destroy();
    a.last_disk = 0;
    a.git.stale = true;
    const name = std.fs.path.basename(j.fixer.move.from);
    const rel = files.relative(a.root, j.fixer.move.to) orelse j.fixer.move.to;
    if (j.failed > 0) a.say(true, "Moved {s}, but its imports could not be updated in {d} file{s}", .{ name, j.failed, if (j.failed == 1) "" else "s" }) //
    else if (j.written > 0) a.say(false, "Moved {s} to {s}; updated imports in {d} file{s}", .{ name, rel, j.written, if (j.written == 1) "" else "s" });
    return true;
}

/// Texts that are open change there; only what was saved is saved again.
fn inOpen(a: *App, j: *Job) !void {
    for (j.changes.items) |*c| {
        const inside = files.relative(j.fixer.move.to, c.path) != null or std.mem.eql(u8, j.fixer.move.to, c.path);
        if (!inside and std.mem.eql(u8, a.root, j.fixer.root)) if (files.relative(a.root, c.path)) |rel| if (a.isIgnored(rel)) {
            c.skip = true;
        };
    }
    for (a.docs.items) |d| {
        const path = d.path orelse continue;
        if (d.asleep or d.binary or d.image != null or d.unread or files.relative(j.fixer.root, path) == null) continue;
        const c = for (j.changes.items) |*c| {
            if (std.mem.eql(u8, c.path, path)) break c;
        } else null;
        if (c) |x| {
            if (x.skip) continue;
            x.skip = true;
        }
        if (d.buf.len() > most or d.buf.indexing() or imports.kindOf(path) == null) continue;
        const s = try a.gpa.alloc(u8, d.buf.len());
        defer a.gpa.free(s);
        const list = try j.editsOf(path, d.buf.read(0, s));
        if (list.len == 0) continue;
        const clean = !d.dirty();
        try d.change(list);
        j.written += 1;
        if (clean and d.job == null) try a.autosave(d);
    }
}

/// Before the program or the project goes away.
pub fn settle(a: *App) void {
    while (a.moving.job != null) {
        _ = tick(a) catch return;
        a.io.sleep(.fromMilliseconds(2), .awake) catch return;
    }
    for (a.docs.items) |d| while (d.job != null) {
        if (d.pollSave()) |r| r catch return;
        a.io.sleep(.fromMilliseconds(2), .awake) catch return;
    };
}

// ---- dragging --------------------------------------------------------------

/// The folder that what is being dragged would go into.
pub fn target(a: *App) ?[]const u8 {
    const c = a.carry orelse return null;
    if (!c.on or c.from != .row or !a.set.side_open or a.side != .files) return null;
    const dir = switch (a.hitAt() orelse return null) {
        .row => |i| if (i >= a.tree.rows.len) return null else if (a.tree.rows[i].dir) a.tree.rows[i].path else std.fs.path.dirname(a.tree.rows[i].path) orelse return null,
        .side_head => a.root,
        else => return null,
    };
    if (std.mem.eql(u8, dir, a.carried) or files.relative(a.carried, dir) != null) return null;
    if (std.mem.eql(u8, dir, std.fs.path.dirname(a.carried) orelse return null)) return null;
    return dir;
}

/// Light up that folder and what is in it.
pub fn draw(a: *App) void {
    const dir = target(a) orelse return;
    for (a.hits.items) |h| {
        if (h.act != .row or h.act.row >= a.tree.rows.len) continue;
        const p = a.tree.rows[h.act.row].path;
        if (!std.mem.eql(u8, p, dir) and files.relative(dir, p) == null) continue;
        // Also over what is left of the window beside the last column.
        var r = h.r;
        const left = a.t.wide - r.right();
        if (left > 0 and left < a.t.cw) r.w += left;
        a.shape(.tree, r, @splat(0), if (a.t.graphics) a.th.accent.alpha(0.22) else a.th.card.mix(a.th.accent, 0.3));
    }
}

pub fn drop(a: *App) !bool {
    const dir = target(a) orelse return false;
    const al = a.frame.allocator();
    const to = try std.fs.path.join(al, &.{ dir, std.fs.path.basename(a.carried) });
    a.focus = .tree;
    if (try move(a, a.carried, to)) try choose(a, to);
    return true;
}

/// A closed folder opens when it is waited for, and the list scrolls at its
/// ends.
fn hover(a: *App) !bool {
    const c = a.carry orelse return false;
    if (a.drag != .carry or !c.on or c.from != .row) return false;
    const st = &a.moving;
    const now = a.t.now();
    const i = if (a.hitAt()) |x| (if (x == .row) x.row else 0) else 0;
    if (i != st.over or i == 0) {
        st.over = i;
        st.since = now;
        return false;
    }
    if (i >= a.tree.rows.len) return false;
    const ch = a.t.ch;
    const y = a.mouse.y;
    const low = for (a.hits.items) |h| {
        if (h.act == .side_head) break h.r.bottom();
    } else return false;
    if (now - st.since > 150 and (i == a.row_top and i > 0 or y > low - ch)) {
        st.over = 0;
        if (y > low - ch) a.row_top += 1 else a.row_top -= 1;
        return true;
    }
    const r = a.tree.rows[i];
    if (!r.dir or r.open or now - st.since < 600 or std.mem.eql(u8, r.path, a.carried)) return false;
    st.since = now;
    try a.tree.setOpen(r.path, true);
    _ = try a.tree.refresh();
    return true;
}

pub fn patience(a: *App) i32 {
    return if (a.moving.job != null) 20 else if (a.drag == .carry) 50 else 1000;
}
