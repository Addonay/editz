//! Open files: showing, saving and closing them.
const std = @import("std");
const Io = std.Io;
const doc_mod = @import("../text/doc.zig");
const panes = @import("panes.zig");
const Doc = doc_mod.Doc;
const picker = @import("picker.zig");
const home = @import("home.zig");
const intel = @import("../lsp/intel.zig");

const App = @import("ui.zig").App;
const PromptKind = @import("ui.zig").PromptKind;
const explain = @import("ui.zig").App.explain;

pub fn canAutosave(d: *const Doc) bool {
    return d.dirty() and d.path != null and d.job == null and !d.conflict and !d.binary and !d.damaged() and d.auto_version != d.version and d.buf.len() <= 32 << 20;
}

pub fn autosave(a: *App, d: *Doc) !void {
    _ = try d.checkDisk();
    if (d.conflict) return a.say(true, "{s} was changed by another program", .{d.name()});
    d.auto_version = d.version;
    d.quiet = true;
    d.save() catch |e| {
        d.quiet = false;
        return a.say(true, "Cannot save {s}: {s}", .{ d.name(), explain(e) });
    };
    try a.finishSaves();
}

pub fn openPath(a: *App, path: []const u8) !void {
    for (a.docs.items) |d| if (d.path) |p| if (std.mem.eql(u8, p, path)) return a.showDoc(d);
    const d = Doc.open(a.gpa, a.io, path) catch |e| {
        return a.say(true, "Cannot open {s}: {s}", .{ std.fs.path.basename(path), explain(e) });
    };
    errdefer d.destroy();
    std.log.info("Opened {s}: {s}, {d} bytes", .{ path, d.lang.name, d.buf.len() });
    try a.docs.append(a.gpa, d);
    d.view = d.home();
    try a.showDoc(d);
}
/// Show a tab that is not a file. There is only one of each kind.
pub fn showTool(a: *App, view: doc_mod.View, title: []const u8) !void {
    for (a.docs.items) |d| if (d.view == view) {
        d.title = title;
        a.bring(d);
        return a.showDoc(d);
    };
    const d = try Doc.create(a.gpa, a.io);
    errdefer d.destroy();
    d.title = title;
    d.view = view;
    try a.docs.append(a.gpa, d);
    try a.showDoc(d);
}
/// Open a file to look at it. Its tab goes to the next one that is
/// opened like this, unless it is used.
pub fn glanceAt(a: *App, path: []const u8) !void {
    a.glancing = a.set.preview_tabs;
    defer a.glancing = false;
    try a.openPath(path);
}

/// Work with another view. Returns the one before.
pub fn look(a: *App, p: *panes.Pane) *panes.Pane {
    const was = a.p;
    a.p = p;
    return was;
}
/// Go to another view.
pub fn enter(a: *App, p: *panes.Pane) !void {
    if (a.p == p) return;
    _ = a.look(p);
    a.turn += 1;
    p.turn = a.turn;
    a.intel.closeComp(a.gpa);
    a.intel.closeSig(a.gpa);
    if (a.p.find_open) try a.research(false);
    if (p.tabs.items.len > 0) try a.show(p.front);
}
/// Bring a file to the front, in this view if possible.
pub fn bring(a: *App, d: *Doc) void {
    const at = if (a.p.indexOf(d) != null) a.p else for (a.views.items) |v| {
        if (v.indexOf(d) != null) break v;
    } else return;
    _ = a.look(at);
    at.front = at.indexOf(d).?;
}
/// Give a file a tab here, unless it has one, and go to it.
pub fn showDoc(a: *App, d: *Doc) !void {
    const p = a.p;
    if (p.indexOf(d)) |i| {
        if (p.glance == d and !a.glancing) p.glance = null;
        return a.show(i);
    }
    if (a.glancing) {
        const old = p.glance;
        p.glance = d;
        if (old) |x| if (p.indexOf(x)) |i| if (!x.dirty() and x.job == null) {
            p.tabs.items[i] = d;
            a.dropped(p, x);
            return a.show(i);
        };
    }
    try p.tabs.append(a.gpa, d);
    try a.show(p.tabs.items.len - 1);
}

/// Read the file of a tab that is only a name so far.
pub fn wake(a: *App, d: *Doc) !void {
    if (!d.asleep) return;
    d.load() catch |e| {
        d.asleep = false;
        d.unread = true;
        d.binary = true;
        return a.say(true, "Cannot open {s}: {s}", .{ d.name(), explain(e) });
    };
    d.view = d.home();
    a.git.forget(d);
    a.jump(d, d.wake_line, 0, 0);
}

pub fn show(a: *App, i: usize) !void {
    a.home.shown = false;
    if (a.filled == .terminal) a.filled = .none;
    a.p.front = i;
    a.focus = .code;
    const d = a.file().?;
    try a.wake(d);
    if (d.path) |p| {
        try picker.visited(a, p);
        try a.tree.reveal(p);
        _ = try a.refreshTree();
        for (a.tree.rows, 0..) |r, k| if (std.mem.eql(u8, r.path, p)) {
            a.row = k;
        };
    }
    a.saw_row = false;
    if (a.p.find_open) try a.research(false);
}

/// Take away a tab. The file stays open while another view shows it.
pub fn closeTab(a: *App, p: *panes.Pane, d: *Doc) void {
    const i = p.indexOf(d) orelse return;
    _ = p.tabs.orderedRemove(i);
    const front = p.front == i;
    if (p.front > i or p.front == p.tabs.items.len) p.front -|= 1;
    if (front) {
        // Back to where one was before.
        var last: u64 = 0;
        for (p.tabs.items, 0..) |x, n| if (x.turn > last) {
            last = x.turn;
            p.front = n;
        };
    }
    a.dropped(p, d);
    if (p.tabs.items.len > 0) return;
    p.find_open = false;
    if (panes.many(a)) panes.remove(a, p);
    if (a.p.tabs.items.len == 0 and a.focus != .tree) a.focus = .code;
}
/// A view has let go of a file.
pub fn dropped(a: *App, p: *panes.Pane, d: *Doc) void {
    if (p.glance == d) p.glance = null;
    if (p.picture == d) a.force = true;
    d.unseat(p.slot);
    for (a.views.items) |v| if (v.indexOf(d) != null) return;
    a.destroyDoc(d);
}
/// Close it everywhere.
pub fn closeDoc(a: *App, d: *Doc) void {
    var i = a.views.items.len;
    while (i > 0) {
        i -= 1;
        const p = a.views.items[i];
        const last = for (a.views.items) |v| {
            if (v != p and v.indexOf(d) != null) break false;
        } else true;
        if (p.indexOf(d) == null) continue;
        a.closeTab(p, d);
        if (last) return;
    }
}
pub fn destroyDoc(a: *App, d: *Doc) void {
    const i = std.mem.findScalar(*Doc, a.docs.items, d) orelse return;
    a.changes.blame_at = null;
    _ = a.docs.orderedRemove(i);
    a.forgetDoc(d);
    if (d.note) |n| for (n.cells.items) |c| a.forgetDoc(c.doc);
    a.git.forget(d);
    if (d.path) |p| home.left(a, p, if (d.asleep) d.wake_line else d.buf.lineOf(d.main().head));
    if (d.path) |p| if (a.gpa.dupe(u8, p)) |own| {
        a.closed.append(a.gpa, own) catch a.gpa.free(own);
    } else |_| {};
    d.destroy();
}

/// Save what has a name. Goes on after a question is answered.
pub fn saveAll(a: *App) !void {
    a.all = true;
    var failed = false;
    var nameless: usize = 0;
    for (a.docs.items) |d| if (d.dirty() and d.job == null) {
        if (d.path == null) {
            nameless += 1;
            continue;
        }
        if (try a.save(d, false)) continue;
        if (a.focus == .prompt) return;
        failed = true;
    };
    a.all = false;
    if (!failed and nameless > 0) a.say(false, "{s} without a name {s} not saved", .{ if (nameless == 1) "A file" else a.print("{d} files", .{nameless}), if (nameless == 1) "is" else "are" });
}

pub fn save(a: *App, d: *Doc, sure: bool) !bool {
    if (d.path == null) {
        a.askAbout(d, .save_as);
        try a.prompt_in.set(a.gpa, "");
        return false;
    }
    if (d.unread) {
        a.say(true, "This file could not be read, so it is not saved", .{});
        return false;
    }
    if (d.damaged()) {
        a.say(true, "The file was cut short while open; saving would lose the rest. Use Save as.", .{});
        return false;
    }
    if (!sure) {
        _ = try d.checkDisk();
        if (d.conflict) {
            a.askAbout(d, .overwrite);
            return false;
        }
    }
    const own = a.store.ownOf(d.lang.name);
    const trim = own.trim orelse a.set.trim;
    const newline = own.final_newline orelse a.set.final_newline;
    if (trim or newline) try d.tidy(trim, newline);
    d.save() catch |e| {
        a.say(true, "Cannot save: {s}", .{explain(e)});
        return false;
    };
    try a.finishSaves();
    return true;
}

pub fn finishSaves(a: *App) !void {
    var left = false;
    var i = a.docs.items.len;
    while (i > 0) {
        i -= 1;
        const d = a.docs.items[i];
        if (d.pollSave()) |r| {
            defer d.quiet = false;
            if (r) |_| {
                if (!d.quiet) a.say(false, "Saved {s}", .{d.name()});
                std.log.info("Saved {s}: {d} bytes", .{ d.path orelse d.name(), d.buf.len() });
                intel.saved(a, d);
                a.git.stale = true;
            } else |e| {
                a.say(true, "Could not save {s}: {s}", .{ d.name(), explain(e) });
                a.then = .nothing;
                // Never run what is not on the screen.
                a.run.due = false;
            }
            _ = try a.refreshTree();
        }
        if (d.job != null) left = true;
    }
    if (left) return;
    switch (a.then) {
        .nothing => {},
        .close => if (a.then_doc) |d| if (std.mem.findScalar(*Doc, a.docs.items, d) != null and !d.dirty()) a.closeDoc(d),
        .quit => {
            a.then = .nothing;
            for (a.docs.items) |d| if (d.dirty()) return;
            return a.leave();
        },
    }
    a.then = .nothing;
}

pub fn ask(a: *App, kind: PromptKind) void {
    a.prompt = kind;
    a.focus = .prompt;
    a.prompt_doc = if (a.file()) |d| d.uid else 0;
}
/// Ask about one document, and show which one it is.
pub fn askAbout(a: *App, d: *Doc, kind: PromptKind) void {
    a.bring(d);
    a.ask(kind);
    a.prompt_doc = d.uid;
}
/// The document of the prompt, if it is still open.
pub fn asked(a: *App) ?*Doc {
    for (a.docs.items) |d| if (d.uid == a.prompt_doc) return d;
    return null;
}

pub fn jump(a: *App, d: *Doc, line: usize, col: usize, size: usize) void {
    if (line >= d.buf.lineCount() and d.buf.indexing()) {
        a.goto_line = .{ .doc = d, .line = line, .col = col, .from = d.main().head, .version = d.version };
        if (line == std.math.maxInt(usize)) a.say(false, "Counting lines, then going to the end", .{}) else a.say(false, "Counting lines, then going to {d}", .{line + 1});
        return;
    }
    const l = @min(line, d.buf.lineCount() - 1);
    const p = @min(d.buf.lineStart(l) + col, d.lineEnd(l));
    d.select(.{ .anchor = p, .head = @min(p + size, d.buf.len()) });
    d.reveal = .center;
}

/// Open the file and go there; `line` counts from 1.
pub fn openAt(a: *App, path: []const u8, line: usize) !void {
    try a.openPath(path);
    if (line > 0) if (a.doc()) |d| a.jump(d, line - 1, 0, 0);
}

pub fn saveAs(a: *App) !void {
    const d = a.asked() orelse return a.escape();
    const typed_path = std.mem.trim(u8, a.prompt_in.buf.items, " ");
    if (typed_path.len == 0) return;
    const p = if (std.mem.startsWith(u8, typed_path, "~/"))
        try std.fs.path.join(a.gpa, &.{ a.env.get("HOME") orelse "/", typed_path[2..] })
    else
        try std.fs.path.resolve(a.gpa, &.{ a.root, typed_path });
    defer a.gpa.free(p);
    const same = if (d.path) |old| std.mem.eql(u8, old, p) else false;
    for (a.docs.items) |x| if (x != d) if (x.path) |q| if (std.mem.eql(u8, p, q)) return a.say(true, "That file is open in another tab", .{});
    const taken = if (Io.Dir.cwd().statFile(a.io, p, .{})) |st| blk: {
        if (st.kind == .directory) return a.say(true, "That is a folder", .{});
        break :blk true;
    } else |_| false;
    a.focus = .code;
    if (same) {
        // Choosing the same name says nothing about changes by others.
        if (!try a.save(d, false)) a.then = .nothing;
        return;
    }
    if (!taken) return a.saveTo(d, p);
    const own = try a.gpa.dupe(u8, p);
    a.gpa.free(a.prompt_path);
    a.prompt_path = own;
    a.askAbout(d, .replace);
}

/// Give the document this path and save it there.
pub fn saveTo(a: *App, d: *Doc, path: []const u8) !void {
    if (d.job != null) return a.say(true, "Still saving; try again", .{});
    intel.forget(a, d);
    a.git.forget(d);
    try d.setPath(path);
    d.saved_id = std.math.maxInt(u64); // not on disk under this name yet
    d.conflict = false;
    if (d.view != .changes) d.view = d.home();
    if (!try a.save(d, true)) a.then = .nothing;
}
