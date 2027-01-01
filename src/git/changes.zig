//! Git on screen: the panel in the sidebar, marks beside changed lines, who
//! wrote the current line, and a view that shows a file's changes.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const git = @import("git.zig");
const ui = @import("../ui/ui.zig");
const doc_mod = @import("../text/doc.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const files = @import("../project/files.zig");
const canvas = @import("../screen/canvas.zig");
const window = @import("../settings/window.zig");
const intel = @import("../lsp/intel.zig");
const gui = @import("../screen/gui.zig");
const Rect = canvas.Rect;
const App = ui.App;
const Doc = doc_mod.Doc;
const Box = ui.Box;
const Color = canvas.Color;
const key = term.key;

pub const Act = union(enum) { files, git, row: usize, check: usize, commit, message, branch, sync, view_row: usize, hunk: usize, amend, card, see_commit, copy_commit, unshallow };

pub const State = struct {
    row: usize = 0,
    top: usize = 0,
    /// How many pixels of that row are out of view.
    slip: f32 = 0,
    /// How many rows there are, and how many of them fit.
    seen: [2]usize = .{ 0, 0 },
    saw: bool = true,
    message: ui.Input = .{},
    focused: bool = true,
    /// Where the branch is in the status bar.
    button: ?Rect = null,
    /// The file that "Throw away changes" asks about.
    victim: []u8 = "",
    victim_new: bool = false,
    /// Where the last change of the current line is described, and which.
    blame_at: ?Rect = null,
    blame: git.Author = .{},
    /// When the mouse came to rest there.
    rested: i64 = 0,
    card: ?Card = null,
    /// The next commit takes the place of the last one.
    amend: ?Amend = null,
    /// An old version of a file is on its way.
    past: ?Past = null,
    /// Tells the answers for one file's history from those for another.
    asked: usize = 0,
    /// What the list of commits is about.
    history_of: []u8 = "",
    /// The stash that is asked about.
    stash: []u8 = "",

    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.card) |*c| c.arena.deinit();
        s.message.buf.deinit(gpa);
        if (s.amend) |x| x.free(gpa);
        if (s.past) |*x| x.arena.deinit();
        gpa.free(s.history_of);
        gpa.free(s.stash);
        gpa.free(s.victim);
    }
};

const Amend = struct {
    /// The commit that is changed.
    commit: u64,
    /// The rest of its message, after the first line, once that is known.
    rest: []u8 = "",
    known: bool = false,
    /// What was typed before.
    kept: []u8 = "",

    fn free(x: Amend, gpa: Allocator) void {
        gpa.free(x.rest);
        gpa.free(x.kept);
    }
};
const Past = struct { arena: std.heap.ArenaAllocator, id: []const u8, path: []const u8, before: ?[]const u8 = null, asked: usize };

/// A commit, shown while the mouse is on it.
const Card = struct {
    arena: std.heap.ArenaAllocator,
    who: git.Author,
    /// Of the line it belongs to.
    at: Rect,
    x: f32,
    /// Empty until git has answered.
    text: []const u8 = "",
    when: []const u8 = "",
    known: bool = false,
    shallow: bool = false,
    copied: bool = false,
    scroll: f32 = 0,
    box: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
};

const Row = union(enum) { head: Section, file: usize };
const Section = enum { conflict, tracked, untracked };

fn sectionOf(e: git.Entry) Section {
    return switch (e.mark) {
        .conflict => .conflict,
        .untracked => .untracked,
        else => .tracked,
    };
}

fn rowsOf(a: *App) []const Row {
    var out: std.ArrayList(Row) = .empty;
    const al = a.frame.allocator();
    var last: ?Section = null;
    for (a.git.entries, 0..) |e, i| {
        const s = sectionOf(e);
        if (last != s) out.append(al, .{ .head = s }) catch break;
        last = s;
        out.append(al, .{ .file = i }) catch break;
    }
    return out.items;
}

pub fn color(a: *const App, m: git.Mark) ?Color {
    return switch (m) {
        .none => null,
        .ignored => a.th.faint,
        .untracked, .added => a.th.good,
        .modified => a.th.warn,
        .renamed => a.th.accent,
        .deleted, .conflict => a.th.failure,
    };
}
pub fn letter(m: git.Mark) []const u8 {
    return switch (m) {
        .none, .ignored => "",
        .untracked => "U",
        .added => "A",
        .modified => "M",
        .renamed => "R",
        .deleted => "D",
        .conflict => "!",
    };
}

// ---- keeping up ------------------------------------------------------------

pub fn patience(a: *App) i32 {
    const r = &a.git;
    if (!a.set.git) return 1000;
    if (a.changes.rested != 0) return 60;
    if (r.stale and r.state != .none) return 100;
    if (a.file()) |d| if (r.files.get(d.uid)) |f| if (f.known and f.version != d.version) return 60;
    return 1000;
}

pub fn tick(a: *App) !bool {
    const r = &a.git;
    const now = a.t.now();
    if (!a.set.git) {
        if (r.state != .unknown) {
            r.close();
            a.side = .files;
            return true;
        }
        return false;
    }
    var changed = false;
    while (r.take()) |j| {
        defer r.release(j);
        if (try r.accept(j)) changed = true;
        // It pointed into the old answer.
        if (j.kind == .blame) a.changes.blame_at = null;
        if (j.kind == .action) try finished(a, j);
        if (j.kind == .message) try told(a, j);
        if (j.kind == .last_message) try amending(a, j);
        if (j.kind == .before or j.kind == .after) try arrived(a, j);
        if (a.focus == .pick and (j.kind == .history and a.mode == .history or j.kind == .stashes and a.mode == .stashes)) {
            a.pick.waiting = r.busy(j.kind);
            try @import("../ui/picker.zig").filter(a);
        }
        if (j.kind == .patch and j.ok) try a.showText(try a.theme_arena.allocator().dupe(u8, j.name), j.out);
        if (j.kind == .branches and a.focus == .pick and a.mode == .branches) try @import("../ui/picker.zig").filter(a);
    }
    if (a.changes.rested != 0 and now - a.changes.rested >= a.set.hover_delay) {
        a.changes.rested = 0;
        try ask(a);
    }
    switch (r.state) {
        .unknown => {
            r.state = .asking;
            r.asked_at = now;
            try r.start(.{ .kind = .top }, &.{ "rev-parse", "--show-toplevel" });
        },
        .asking => {},
        .none => if (r.stale and now - r.asked_at > 3000) {
            r.stale = false;
            r.state = .unknown;
        },
        .ready => {
            if (r.stale) {
                if (!r.busy(.status) and !r.busy(.action) and now - r.asked_at > 150) {
                    r.stale = false;
                    r.asked_at = now;
                    try r.start(.{ .kind = .status }, &.{ "status", "--porcelain=v2", "--branch", "-z", "--ignored=matching", "--untracked-files=normal" });
                }
            } else if (a.changes.focused and now - r.asked_at > 4000) r.stale = true;
            if (a.home.shown) try r.tell(a.home.turn);
            if (a.file()) |d| if (try r.fileOf(d, a.set.inline_blame)) |f| if (f.known and f.version != d.version and now - d.touched > 80) {
                try r.compare(f, d);
                changed = true;
            };
        },
    }
    return changed;
}

fn act(a: *App, name: []const u8, far: bool, args: []const []const u8) !void {
    if (a.git.state != .ready) return a.say(false, "This project is not a git repository", .{});
    try a.git.start(.{ .kind = .action, .name = name, .far = far }, args);
    if (far) a.say(false, "{s}…", .{name});
}

fn finished(a: *App, j: *git.Job) !void {
    if (j.ok) {
        if (std.mem.eql(u8, j.name, "Commit") or std.mem.eql(u8, j.name, "Amend")) {
            stopAmend(a);
            try a.changes.message.set(a.gpa, "");
            a.say(false, "{s}", .{if (j.name[0] == 'A') "Amended the last commit" else "Committed"});
        } else if (!std.mem.eql(u8, j.name, "Stage")) a.say(false, "{s} done", .{j.name});
        a.last_disk = 0; // files may be different now
        return;
    }
    const text = std.mem.trim(u8, if (j.err.len > 0) j.err else j.out, " \n");
    const first = text[0 .. std.mem.findScalar(u8, text, '\n') orelse text.len];
    a.say(true, "{s} failed: {s}", .{ j.name, first[0..@min(first.len, 150)] });
    // Hooks and refused pushes have more to say than fits a line.
    if (std.mem.countScalar(u8, text, '\n') > 1) try a.showText("git output", text);
}

/// As in Zed: only what happened to the file, whether it is staged or not.
pub fn treeColor(a: *const App, m: git.Mark) ?Color {
    const c = a.th.tree;
    return switch (m) {
        .none => null,
        .ignored => c.ignored,
        .untracked, .added, .renamed => c.created,
        .modified => c.modified,
        .deleted, .conflict => c.deleted,
    };
}

/// Colour for a file's name, if git has something to say about it.
pub fn nameColor(a: *App, path: []const u8, dir: bool) ?Color {
    if (!a.set.git or !a.set.git_status) return null;
    return treeColor(a, a.git.markOf(path, dir));
}

// ---- commands --------------------------------------------------------------

pub fn command(a: *App, c: ui.Cmd) !bool {
    switch (c) {
        .git_panel => {
            if (a.side == .git and a.set.side_open and a.focus == .git) {
                a.side = .files;
                a.focus = .code;
            } else {
                a.side = .git;
                a.set.side_open = true;
                a.focus = .git;
                a.git.stale = true;
            }
        },
        .branches => {
            if (a.git.state != .ready) {
                a.say(false, "This project is not a git repository", .{});
                return true;
            }
            try a.git.start(.{ .kind = .branches }, &.{ "branch", "--all", "--sort=-committerdate", "--format=%(refname:short)" });
            try a.openPicker(.branches);
        },
        .fetch => try act(a, "Fetch", true, &.{"fetch"}),
        .pull => try act(a, "Pull", true, &.{ "pull", "--ff-only" }),
        .push => if (a.git.upstream) try act(a, "Push", true, &.{"push"}) else try act(a, "Push", true, &.{ "push", "--set-upstream", "origin", "HEAD" }),
        .commit => {
            a.side = .git;
            a.set.side_open = true;
            a.focus = .message;
        },
        .stage_all => try act(a, "Stage", false, &.{ "add", "--all", ":/" }),
        .unstage_all => try act(a, "Stage", false, &.{ "reset", "--quiet" }),
        .blame => a.set.inline_blame = !a.set.inline_blame,
        .changes => if (a.file()) |d| {
            if (d.view == .changes) leave(a, d) else try show(a, d);
        },
        .amend => try startAmend(a),
        .file_history => {
            const row = if (a.focus == .tree and a.row < a.tree.rows.len and !a.tree.rows[a.row].dir) a.tree.rows[a.row].path else null;
            const p = row orelse if (a.file()) |d| d.path else null;
            if (p) |x| try history(a, x) else a.say(false, "This tab is not a file yet", .{});
        },
        .stash => try stashAll(a),
        .stashes => {
            if (a.git.state != .ready) {
                a.say(false, "This project is not a git repository", .{});
                return true;
            }
            a.git.stashes = &.{};
            try a.openPicker(.stashes);
            a.pick.waiting = true;
            try a.git.start(.{ .kind = .stashes }, &.{ "stash", "list", "-z", "--format=%gd%x00%ct%x00%gs" });
        },
        .next_change, .prev_change => if (a.file()) |d| step(a, d, c == .next_change),
        .toggle_change => if (a.file()) |d| {
            const f = try known(a, d) orelse {
                a.say(false, "Git does not follow this file", .{});
                return true;
            };
            if (d.view == .text) if (hunkAt(f, d.buf.lineOf(d.main().head))) |h| {
                try toggle(a, d, h.a0);
            } else a.say(false, "No change on this line", .{});
        },
        .toggle_changes => if (a.file()) |d| if (d.view == .text) if (try known(a, d)) |f| {
            const all = f.hunks.items.len > d.opened.items.len;
            d.opened.clearRetainingCapacity();
            if (all) for (f.hunks.items) |h| try d.opened.append(d.gpa, .{ h.a0, h.a1 });
        },
        .undo_change => if (a.file()) |d| try undo(a, d),
        else => return false,
    }
    return true;
}

fn known(a: *App, d: *Doc) !?*git.File {
    const f = try a.git.fileOf(d, false) orelse return null;
    if (!f.known) return null;
    try a.git.compare(f, d);
    return f;
}

pub fn show(a: *App, d: *Doc) !void {
    const f = try a.git.fileOf(d, false) orelse return a.say(false, "Git does not follow this file", .{});
    if (f.known and f.base == null) return a.say(false, "This file has not been committed yet", .{});
    d.view = .changes;
    d.view_top = 0;
    d.view_seek = true;
    d.view_left = 0;
    d.view_wide = 0;
}
fn leave(a: *App, d: *Doc) void {
    // Stay where the reader was.
    if (known(a, d) catch null) |f| {
        const rows = viewRows(a, f, split(a));
        for (rows[@min(d.view_top, rows.len)..]) |r| if (r.b) |l| {
            d.select(.at(d.buf.lineStart(@min(l, d.buf.lineCount() - 1))));
            d.top = @min(l, d.buf.lineCount() - 1);
            break;
        };
    }
    d.view = d.home();
}

fn step(a: *App, d: *Doc, forward: bool) void {
    const f = (known(a, d) catch null) orelse return;
    const list = f.hunks.items;
    if (list.len == 0) return a.say(false, "No changes in this file", .{});
    if (d.view == .changes) {
        const rows = viewRows(a, f, split(a));
        var i = @min(d.view_top + 1, rows.len);
        if (forward) {
            while (i < rows.len and !(rows[i].kind != .same and rows[i].kind != .gap and rows[i - 1].kind == .same)) i += 1;
            if (i < rows.len) d.view_top = i -| 2 else d.view_top = 0;
        } else {
            i -|= 2;
            while (i > 0 and !(rows[i].kind != .same and rows[i].kind != .gap and rows[i - 1].kind == .same)) i -= 1;
            d.view_top = i -| 3;
        }
        return;
    }
    const line = d.buf.lineOf(d.main().head);
    var to: ?usize = null;
    for (list) |h| if (forward) {
        if (h.b0 > line) {
            to = h.b0;
            break;
        }
    } else if (h.b0 < line) {
        to = h.b0;
    };
    const l = to orelse if (forward) list[0].b0 else list[list.len - 1].b0;
    d.select(.at(d.buf.lineStart(@min(l, d.buf.lineCount() - 1))));
    d.reveal = .center;
}

fn lineAt(s: []const u8, line: usize) usize {
    var at: usize = 0;
    for (0..line) |_| at = (std.mem.findScalarPos(u8, s, at, '\n') orelse return s.len) + 1;
    return at;
}

/// Bring back the committed text of the change under the cursor.
fn undo(a: *App, d: *Doc) !void {
    const f = try known(a, d) orelse return a.say(false, "Git does not follow this file", .{});
    const base = f.base orelse return a.say(false, "This file has not been committed yet", .{});
    const line = d.buf.lineOf(d.main().head);
    if (hunkAt(f, line)) |h| {
        const n = d.buf.lineCount();
        const lo = if (h.b0 >= n) d.buf.len() else d.buf.lineStart(h.b0);
        const hi = if (h.b1 >= n) d.buf.len() else d.buf.lineStart(h.b1);
        try d.change(&.{.{ .lo = lo, .hi = hi, .text = base[lineAt(base, h.a0)..lineAt(base, h.a1)] }});
        return a.say(false, "Change undone; Undo brings it back", .{});
    }
    a.say(false, "No change on this line", .{});
}

/// The change that a line is part of.
fn hunkAt(f: *const git.File, line: usize) ?git.Hunk {
    for (f.hunks.items) |h| {
        // Removed lines belong to the line below them, and to the one above.
        if (if (h.b0 == h.b1) line == h.b0 or line + 1 == h.b0 else line >= h.b0 and line < h.b1) return h;
    }
    return null;
}

fn full(a: *App, e: git.Entry) []const u8 {
    return a.print("{s}/{s}", .{ a.git.top, std.mem.trimEnd(u8, e.path, "/") });
}

fn stage(a: *App, i: usize) !void {
    if (i >= a.git.entries.len) return;
    const e = a.git.entries[i];
    const path = full(a, e);
    if (e.staged != .yes) return act(a, "Stage", false, &.{ "add", "--all", "--", path });
    if (a.git.commit == 0) return act(a, "Stage", false, &.{ "rm", "--cached", "--quiet", "--", path });
    try act(a, "Stage", false, &.{ "restore", "--staged", "--", path });
}

fn stageSection(a: *App, s: Section) !void {
    var all = true;
    var paths: std.ArrayList([]const u8) = .empty;
    const al = a.frame.allocator();
    for (a.git.entries) |e| if (sectionOf(e) == s) {
        if (e.staged != .yes) all = false;
        if (paths.items.len < 5000) try paths.append(al, full(a, e));
    };
    const args: []const []const u8 = if (all) &.{ "restore", "--staged", "--" } else &.{ "add", "--all", "--" };
    try act(a, "Stage", false, try std.mem.concat(al, []const u8, &.{ args, paths.items }));
}

fn stagedCount(a: *const App) usize {
    var n: usize = 0;
    for (a.git.entries) |e| n += @intFromBool(e.staged != .no);
    return n;
}
fn trackedCount(a: *const App) usize {
    var n: usize = 0;
    for (a.git.entries) |e| n += @intFromBool(e.mark != .untracked and e.mark != .conflict);
    return n;
}

/// A changed file that is not saved, if there is one.
fn unsaved(a: *App) ?*Doc {
    for (a.docs.items) |d| if (d.dirty() and d.path != null and a.git.markOf(d.path.?, false) != .ignored and files.relative(a.git.top, d.path.?) != null) return d;
    return null;
}

// ---- a file's past ---------------------------------------------------------

pub fn history(a: *App, path: []const u8) !void {
    if (a.git.state != .ready) return a.say(false, "This project is not a git repository", .{});
    if (files.relative(a.git.top, path) == null) return a.say(false, "Git does not follow this file", .{});
    const own = try a.gpa.dupe(u8, path);
    a.gpa.free(a.changes.history_of);
    a.changes.history_of = own;
    a.git.history = &.{};
    try a.openPicker(.history);
    a.pick.waiting = true;
    try a.git.start(.{ .kind = .history }, &.{ "log", "--follow", "-z", "--name-status", "--max-count=2000", "--format=%x01%H%x00%an%x00%at%x00%s", "--", own });
}

/// Show what a commit did to the file.
pub fn openPast(a: *App, c: git.Change) !void {
    const st = &a.changes;
    if (st.past) |*x| x.arena.deinit();
    st.past = null;
    if (c.path.len == 0) return a.say(false, "Git does not say what this commit did to the file", .{});
    st.asked += 1;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    errdefer arena.deinit();
    const al = arena.allocator();
    const id = try al.dupe(u8, c.id);
    const path = try al.dupe(u8, c.path);
    try a.git.start(.{ .kind = .before, .doc = st.asked }, &.{ "cat-file", "blob", a.print("{s}^:{s}", .{ c.id, c.old_path }) });
    try a.git.start(.{ .kind = .after, .doc = st.asked }, &.{ "cat-file", "blob", a.print("{s}:{s}", .{ c.id, c.path }) });
    st.past = .{ .arena = arena, .id = id, .path = path, .asked = st.asked };
}
/// One of the two versions is here; the older one comes first.
fn arrived(a: *App, j: *git.Job) !void {
    const p = &(a.changes.past orelse return);
    if (j.doc != p.asked) return;
    if (j.kind == .before) {
        // There is none when the commit made the file.
        p.before = if (j.ok) try p.arena.allocator().dupe(u8, j.out) else "";
        return;
    }
    defer {
        p.arena.deinit();
        a.changes.past = null;
    }
    const old = p.before orelse "";
    const new = if (j.ok) j.out else "";
    if (!j.ok and old.len == 0) return a.say(true, "Git cannot show that version", .{});
    for ([_][]const u8{ old, new }) |s| {
        if (s.len > 4 << 20) return a.say(false, "That version is too big to compare", .{});
        if (std.mem.findScalar(u8, s[0..@min(s.len, 8000)], 0) != null) return a.say(false, "That version is not text", .{});
    }
    const title = try std.fmt.allocPrint(a.theme_arena.allocator(), "{s} @ {s}", .{ std.fs.path.basename(p.path), p.id[0..@min(p.id.len, 7)] });
    try a.showText(title, new);
    const d = a.file() orelse return;
    d.lang = syntax.detect(p.path, d.buf.chunk(0));
    d.states.clearRetainingCapacity();
    d.findIndent();
    d.select(.at(0));
    try a.git.against(d, old);
    try show(a, d);
}

// ---- putting changes aside -------------------------------------------------

/// Say what is in it, as git only names the last commit.
fn stashName(a: *App) []const u8 {
    const list = a.git.entries;
    var out: std.ArrayList(u8) = .empty;
    const al = a.frame.allocator();
    for (list[0..@min(list.len, 3)], 0..) |e, i| {
        if (i > 0) out.appendSlice(al, ", ") catch break;
        out.appendSlice(al, std.fs.path.basename(std.mem.trimEnd(u8, e.path, "/"))) catch break;
    }
    if (list.len > 3) out.print(al, " and {d} more", .{list.len - 3}) catch {};
    return out.items;
}
fn stashAll(a: *App) !void {
    if (a.git.state != .ready) return a.say(false, "This project is not a git repository", .{});
    if (a.git.commit == 0) return a.say(false, "Git can only put changes aside after a first commit", .{});
    if (a.git.acting() != null) return a.say(false, "Git is still busy", .{});
    if (unsaved(a)) |d| return a.say(true, "{s} is not saved, so its changes would be left out", .{d.name()});
    if (a.git.entries.len == 0) return a.say(false, "Nothing has changed", .{});
    try act(a, "Stash", false, &.{ "stash", "push", "--include-untracked", "--message", stashName(a) });
}
pub const Use = enum { take, keep, view, drop };
pub fn useStash(a: *App, s: git.Stash, how: Use) !void {
    switch (how) {
        .take, .keep => {
            if (unsaved(a)) |d| return a.say(true, "Save {s} first", .{d.name()});
            try act(a, "Unstash", false, &.{ "stash", if (how == .take) "pop" else "apply", s.ref });
        },
        .view => try a.git.start(.{ .kind = .patch, .name = s.ref }, &.{ "stash", "show", "--include-untracked", "--stat", "--patch", "--no-ext-diff", s.ref }),
        .drop => {
            const own = try a.gpa.dupe(u8, s.ref);
            a.gpa.free(a.changes.stash);
            a.changes.stash = own;
            a.ask(.drop_stash);
        },
    }
}
pub fn dropNow(a: *App) !void {
    a.focus = .code;
    try act(a, "Delete stash", false, &.{ "stash", "drop", a.changes.stash });
}

// ---- changing the last commit ----------------------------------------------

fn startAmend(a: *App) !void {
    const st = &a.changes;
    if (st.amend != null) return cancelAmend(a);
    if (a.git.state != .ready) return a.say(false, "This project is not a git repository", .{});
    if (a.git.commit == 0) return a.say(false, "There is no commit yet", .{});
    a.side = .git;
    a.set.side_open = true;
    a.focus = .message;
    st.amend = .{ .commit = a.git.commit, .kept = try a.gpa.dupe(u8, st.message.buf.items) };
    try a.git.start(.{ .kind = .last_message }, &.{ "log", "-1", "--format=%B" });
}
/// The old message is here, to be changed.
fn amending(a: *App, j: *git.Job) !void {
    const st = &a.changes;
    const x = &(st.amend orelse return);
    if (x.known) return;
    if (!j.ok or j.commit != x.commit) return stopAmend(a);
    const text = std.mem.trim(u8, j.out, "\n");
    const cut = std.mem.findScalar(u8, text, '\n') orelse text.len;
    x.rest = try a.gpa.dupe(u8, text[cut..]);
    x.known = true;
    // What is already typed is the new message.
    if (std.mem.trim(u8, st.message.buf.items, " ").len == 0) {
        try st.message.set(a.gpa, text[0..cut]);
        st.message.all = false;
    }
    if (a.git.upstream and a.git.ahead == 0) a.say(true, "This commit is already pushed; after amending, only a forced push replaces it there", .{});
}
fn stopAmend(a: *App) void {
    if (a.changes.amend) |x| x.free(a.gpa);
    a.changes.amend = null;
}
fn cancelAmend(a: *App) !void {
    try a.changes.message.set(a.gpa, a.changes.amend.?.kept);
    a.changes.message.all = false;
    stopAmend(a);
}

fn commit(a: *App) !void {
    const text = std.mem.trim(u8, a.changes.message.buf.items, " ");
    if (text.len == 0) {
        a.focus = .message;
        return a.say(false, "Write a message first", .{});
    }
    if (a.git.acting() != null) return a.say(false, "Git is still busy", .{});
    if (unsaved(a)) |d| return a.say(true, "{s} is not saved, so its changes would be left out", .{d.name()});
    if (a.changes.amend) |x| {
        if (!x.known) return;
        if (x.commit != a.git.commit) {
            stopAmend(a);
            return a.say(true, "There is a newer commit now, so nothing was amended", .{});
        }
        // Only what is staged goes in, so that the message can change alone.
        return act(a, "Amend", false, &.{ "commit", "--amend", "-m", a.print("{s}{s}", .{ text, x.rest }) });
    }
    if (stagedCount(a) > 0) return act(a, "Commit", false, &.{ "commit", "-m", text });
    if (trackedCount(a) == 0) return a.say(false, "Nothing to commit", .{});
    try act(a, "Commit", false, &.{ "commit", "--all", "-m", text });
}

pub fn open(a: *App, i: usize) !void {
    if (i >= a.git.entries.len) return;
    const e = a.git.entries[i];
    if (std.mem.endsWith(u8, e.path, "/")) {
        a.side = .files;
        try a.tree.setOpen(full(a, e), true);
        try a.tree.reveal(full(a, e));
        _ = try a.tree.refresh();
        return;
    }
    try a.openPath(full(a, e));
    if (a.file()) |d| if (e.mark != .untracked and e.mark != .added and e.mark != .conflict) try show(a, d);
}

/// Ask before throwing away what cannot be brought back.
fn discard(a: *App, i: usize) !void {
    if (i >= a.git.entries.len) return;
    const e = a.git.entries[i];
    const own = try a.gpa.dupe(u8, full(a, e));
    a.gpa.free(a.changes.victim);
    a.changes.victim = own;
    a.changes.victim_new = e.mark == .untracked or e.mark == .added;
    a.ask(.discard);
}
pub fn discardNow(a: *App) !void {
    a.focus = .git;
    const p = a.changes.victim;
    if (a.changes.victim_new) return a.trash(p);
    try act(a, "Restore", false, &.{ "restore", "--source=HEAD", "--staged", "--worktree", "--", p });
}

pub fn switchTo(a: *App, name: []const u8, new: bool) !void {
    if (new) return act(a, "New branch", false, &.{ "switch", "--create", name });
    // `origin/x` becomes a local `x` that follows it.
    const slash = std.mem.findScalar(u8, name, '/');
    if (slash) |i| if (std.mem.eql(u8, name[0..i], "origin")) return act(a, "Switch", false, &.{ "switch", name[i + 1 ..] });
    try act(a, "Switch", false, &.{ "switch", name });
}

pub fn click(a: *App, x: Act, right: bool) !void {
    switch (x) {
        .files => {
            a.side = .files;
            if (a.focus == .git or a.focus == .message) a.focus = .code;
        },
        .git => {
            a.side = .git;
            a.git.stale = true;
            a.focus = .git;
        },
        .row => |i| {
            const rows = rowsOf(a);
            if (i >= rows.len) return;
            a.changes.row = i;
            a.focus = .git;
            switch (rows[i]) {
                .head => |s| try stageSection(a, s),
                .file => |f| if (right) try discard(a, f) else {
                    try open(a, f);
                    // One click only shows it; two go into it.
                    if (a.click.n == 1 and a.side == .git) a.focus = .git;
                },
            }
        },
        .check => |i| {
            const rows = rowsOf(a);
            if (i >= rows.len) return;
            switch (rows[i]) {
                .head => |s| try stageSection(a, s),
                .file => |f| try stage(a, f),
            }
        },
        .hunk => |at| if (a.doc()) |d| {
            a.focus = .code;
            try toggle(a, d, at);
        },
        .commit => try commit(a),
        .amend => try startAmend(a),
        .card => {},
        .see_commit => if (a.changes.card) |*c| {
            const id = c.who.id;
            try a.git.start(.{ .kind = .patch, .name = id[0..@min(id.len, 7)] }, &.{ "show", "--stat", "--patch", "--no-ext-diff", id, "--" });
            closeCard(a);
        },
        .copy_commit => if (a.changes.card) |*c| {
            try a.setClip(c.who.id);
            c.copied = true;
        },
        .unshallow => {
            try act(a, "Fetch", true, &.{ "fetch", "--unshallow" });
            closeCard(a);
        },
        .message => a.focus = .message,
        .branch => _ = try command(a, .branches),
        .sync => _ = try command(a, syncOf(a)),
        .view_row => |i| if (a.file()) |d| {
            const f = a.git.files.get(d.uid) orelse return;
            const rows = viewRows(a, f, split(a));
            if (i >= rows.len) return;
            const line = rows[i].b orelse for (rows[i..]) |r| {
                if (r.b) |l| break l;
            } else return;
            d.view = .text;
            d.select(.at(d.buf.lineStart(@min(line, d.buf.lineCount() - 1))));
            d.reveal = .center;
        },
    }
}

pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    const st = &a.changes;
    if (a.focus == .message) {
        switch (code) {
            key.enter => try commit(a),
            key.tab, key.up => a.focus = .git,
            key.escape => if (st.amend != null) try cancelAmend(a) else {
                a.focus = .code;
            },
            else => {
                const edits = code == key.left or code == key.right or code == key.home or code == key.end or code == key.backspace or (code == 'a' and mods.ctrl);
                if (!edits) return false;
                _ = st.message.press(code, mods);
            },
        }
        return true;
    }
    if (!mods.none()) return false;
    const n = a.git.entries.len + sections(a);
    st.saw = false;
    switch (code) {
        key.up => st.row -|= 1,
        key.down => st.row = @min(st.row + 1, n -| 1),
        key.home => st.row = 0,
        key.end => st.row = n -| 1,
        key.page_up => st.row -|= 15,
        key.page_down => st.row = @min(st.row + 15, n -| 1),
        key.enter => {
            const rows = rowsOf(a);
            if (st.row < rows.len and rows[st.row] == .file) try open(a, rows[st.row].file);
        },
        key.delete, key.backspace => {
            const rows = rowsOf(a);
            if (st.row < rows.len and rows[st.row] == .file) try discard(a, rows[st.row].file);
        },
        key.tab => a.focus = .message,
        key.escape => a.focus = .code,
        else => return false,
    }
    return true;
}
fn sections(a: *const App) usize {
    var n: usize = 0;
    var last: ?Section = null;
    for (a.git.entries) |e| if (last != sectionOf(e)) {
        n += 1;
        last = sectionOf(e);
    };
    return n;
}

pub fn typed(a: *App, s: []const u8) !void {
    if (a.focus == .message) return a.changes.message.insert(a.gpa, s);
    switch (s[0]) {
        ' ' => try click(a, .{ .check = a.changes.row }, false),
        'c' => a.focus = .message,
        else => {},
    }
}

// ---- the panel -------------------------------------------------------------

fn syncOf(a: *const App) ui.Cmd {
    if (a.git.behind > 0) return .pull;
    if (a.git.ahead > 0 or (!a.git.upstream and a.git.commit != 0)) return .push;
    return .fetch;
}

fn checkbox(a: *App, x: i32, y: i32, on: @FieldType(git.Entry, "staged"), over: bool) void {
    if (!a.t.graphics) {
        _ = a.put(x, y, 3, if (on == .no) a.th.faint else a.th.accent, switch (on) {
            .no => "[ ]",
            .partly => "[-]",
            .yes => "[x]",
        });
        return;
    }
    const r = a.px(.{ .x = x, .y = y, .w = 2, .h = 1 });
    const k = a.u();
    const s = @round(@min(a.t.ch * 0.56, a.t.cw * 1.7));
    const b: canvas.Rect = .{ .x = @round(r.x + (r.w - s) / 2), .y = @round(r.y + (r.h - s) / 2), .w = s, .h = s };
    const line = a.th.card.mix(a.th.fg, if (over) 0.6 else 0.35);
    a.shape(.tree, b, @splat(2 * k), if (on == .no) line else a.th.accent);
    if (on == .no) a.shape(.tree, b.inset(@max(k * 0.75, 1)), @splat(1.4 * k), a.th.card);
    const mark = if (std.meta.eql(a.th.accent.luminance() > 0.5, true)) Color.hex(0x101418) else Color.hex(0xffffff);
    if (on == .partly) a.shape(.tree, .{ .x = b.x + s * 0.22, .y = b.y + s * 0.42, .w = s * 0.56, .h = @max(s * 0.16, 1) }, @splat(0), mark);
    if (on == .yes) {
        // A tick from small squares; there is no line shape in this layer.
        const n = 14;
        for (0..n) |i| {
            const t = @as(f32, @floatFromInt(i)) / (n - 1);
            const p: [2]f32 = if (t < 0.36) .{ 0.24 + t / 0.36 * 0.2, 0.52 + t / 0.36 * 0.2 } else .{ 0.44 + (t - 0.36) / 0.64 * 0.34, 0.72 - (t - 0.36) / 0.64 * 0.42 };
            const w = @max(s * 0.15, 1.2);
            a.shape(.tree, .{ .x = b.x + s * p[0] - w / 2, .y = b.y + s * p[1] - w / 2, .w = w, .h = w }, @splat(w / 2), mark);
        }
    }
}

/// `list` is the part of the sidebar below its header.
pub fn draw(a: *App, list: Box) void {
    const f = a.th;
    const k = a.u();
    const st = &a.changes;
    const r = &a.git;
    const x = list.x + 1;
    const w = list.w - 2;
    a.hit(list, .block);
    st.seen = .{ 0, 0 };
    if (r.state != .ready) {
        _ = a.put(x, list.y, w, f.faint, if (r.state == .none) "Not a git repository" else "Asking git…");
        return;
    }
    // From the bottom: button, message, branch.
    const bottom = list.y + list.h - 1;
    const foot: i32 = 6;
    const h: usize = @intCast(@max(list.h - foot, 1));
    const rows = rowsOf(a);
    st.row = @min(st.row, rows.len -| 1);
    if (!st.saw) {
        if (st.row <= st.top) {
            st.top = st.row;
            st.slip = 0;
        }
        if (st.row >= st.top + h) {
            st.top = st.row + 1 - h;
            st.slip = 0;
        }
        st.saw = true;
    }
    if (st.top >= rows.len -| h) st.slip = 0;
    st.top = @min(st.top, rows.len -| h);
    st.seen = .{ rows.len, h };
    if (rows.len == 0) _ = a.put(x, list.y, w, f.faint, "Nothing has changed");
    a.openList(.{ .x = list.x, .y = list.y, .w = list.w, .h = @intCast(h) }, st.slip, 0);
    for (st.top..@min(rows.len, st.top + h + 1), 0..) |i, n| {
        const line: Box = .{ .x = list.x, .y = list.y + @as(i32, @intCast(n)), .w = list.w, .h = 1 };
        const p = a.toEdge(line);
        const pill = p;
        const over = a.hovered(.{ .git = .{ .row = i } }) or a.hovered(.{ .git = .{ .check = i } });
        if (over) a.shape(.tree, pill, a.corners(line), f.hover);
        if (a.focus == .git and i == st.row) a.ring(line, if (over) f.hover else f.card);
        a.hit(line, .{ .git = .{ .row = i } });
        const box: i32 = if (a.t.graphics) 3 else 4;
        a.hit(.{ .x = line.x, .y = line.y, .w = box + 1, .h = 1 }, .{ .git = .{ .check = i } });
        const end = line.x + line.w - 1;
        switch (rows[i]) {
            .head => |s| {
                var on: @FieldType(git.Entry, "staged") = .yes;
                var any = false;
                var count: usize = 0;
                for (r.entries) |e| if (sectionOf(e) == s) {
                    count += 1;
                    if (e.staged != .yes) on = .no;
                    if (e.staged != .no) any = true;
                };
                if (on == .no and any) on = .partly;
                checkbox(a, x, line.y, on, over);
                const m = a.t.put(x + box, line.y, w, .{ .fg = f.dim, .bold = true }, switch (s) {
                    .conflict => "Conflicts",
                    .tracked => "Changes",
                    .untracked => "Untracked",
                });
                _ = a.put(x + box + m + 1, line.y, 6, f.faint, a.print("{d}", .{count}));
            },
            .file => |j| {
                const e = r.entries[j];
                checkbox(a, x, line.y, e.staged, over);
                var c = x + box;
                const name = std.fs.path.basename(std.mem.trimEnd(u8, e.path, "/"));
                if (a.showIcons()) {
                    a.icon(.tree, c, line.y, name, if (std.mem.endsWith(u8, e.path, "/")) false else null, false);
                    c += 3;
                }
                const ink = color(a, e.mark) orelse f.dim;
                const m = a.t.put(c, line.y, end - 2 - c, .{ .fg = ink, .strike = e.mark == .deleted }, name);
                if (std.fs.path.dirname(std.mem.trimEnd(u8, e.path, "/"))) |dir| if (end - 3 - (c + m) > 4) {
                    _ = a.put(c + m + 1, line.y, end - 3 - (c + m), f.faint, dir);
                };
                _ = a.put(end - 1, line.y, 1, ink, letter(e.mark));
            },
        }
    }
    a.closeList();
    if (list.h < foot + 1) return;
    // Branch and what to do with the other side.
    const by = bottom - 4;
    const sync = syncOf(a);
    const acting = r.acting();
    const label = acting orelse switch (sync) {
        .pull => a.print("Pull ↓{d}", .{r.behind}),
        .push => if (r.upstream) a.print("Push ↑{d}", .{r.ahead}) else "Publish",
        else => "Fetch",
    };
    const sw = term.width(label) + 2;
    const sb: Box = .{ .x = x + w - sw, .y = by, .w = sw, .h = 1 };
    a.shape(.tree, a.px(sb), @splat(3 * k), f.card.mix(f.fg, if (a.hovered(.{ .git = .sync })) 0.2 else 0.1));
    _ = a.put(sb.x + 1, by, sw, if (acting != null) f.dim else f.fg, label);
    a.hit(sb, .{ .git = .sync });
    const bb: Box = .{ .x = x, .y = by, .w = w - sw - 1, .h = 1 };
    if (a.hovered(.{ .git = .branch })) a.shape(.tree, a.px(bb), @splat(3 * k), f.hover);
    const sign: i32 = if (a.t.graphics) 3 else 0;
    if (sign > 0) a.sym(.tree, bb.x, by, .branch, f.dim, "");
    _ = a.put(bb.x + @max(sign, 1), by, bb.w - @max(sign, 1), f.fg, a.print("{s} ▾", .{if (r.branch.len > 0) r.branch else "no branch"}));
    a.hit(bb, .{ .git = .branch });
    // Message.
    const mb: Box = .{ .x = x, .y = bottom - 2, .w = w, .h = 1 };
    a.field(.tree, mb, &st.message, a.focus == .message, if (st.amend != null) "New message" else "Commit message");
    a.hit(mb, .{ .git = .message });
    // Commit.
    const aw: i32 = if (r.commit != 0 and w >= 20) 7 else 0;
    if (aw > 0) {
        const ab: Box = .{ .x = x + w - aw, .y = bottom, .w = aw, .h = 1 };
        a.shape(.tree, a.px(ab), @splat(3 * k), f.card.mix(if (st.amend != null) f.accent else f.fg, if (st.amend != null) 0.35 else if (a.hovered(.{ .git = .amend })) 0.2 else 0.1));
        _ = a.put(ab.x + 1, bottom, aw, if (st.amend != null) f.fg else f.dim, "Amend");
        a.hit(ab, .{ .git = .amend });
    }
    const cb: Box = .{ .x = x, .y = bottom, .w = w - aw - @intFromBool(aw > 0), .h = 1 };
    const staged = stagedCount(a);
    const tracked = trackedCount(a);
    const can = (staged > 0 or tracked > 0 or st.amend != null) and std.mem.trim(u8, st.message.buf.items, " ").len > 0;
    const over = a.hovered(.{ .git = .commit });
    const fill = if (can) f.accent.mix(f.fg, if (over) 0.15 else 0) else f.card.mix(f.fg, if (over) 0.14 else 0.08);
    a.shape(.tree, a.px(cb), @splat(3 * k), fill);
    const text = if (st.amend != null) (if (staged > 0) a.print("Amend, add {d} staged", .{staged}) else "Amend the message") else if (staged > 0) a.print("Commit {d} staged", .{staged}) else if (tracked > 0) a.print("Commit all {d} changed", .{tracked}) else "Nothing to commit";
    const ink = if (!can) f.dim else if (fill.luminance() > 0.45) Color.hex(0x0d1117) else Color.hex(0xffffff);
    _ = a.t.put(cb.x + @max(@divFloor(cb.w - term.width(text), 2), 0), cb.y, cb.w, .{ .fg = ink, .bold = can }, text);
    a.hit(cb, .{ .git = .commit });
}

/// The branch, in the status bar. Returns the columns used.
pub fn drawBranch(a: *App, x: i32, y: i32) i32 {
    const r = &a.git;
    a.changes.button = null;
    if (!a.set.git or r.state != .ready or r.branch.len == 0) return 0;
    const shown = a.focus == .pick and a.mode == .branches;
    const over = shown or a.hovered(.{ .git = .branch });
    const ink = if (over) a.th.fg else a.th.dim;
    const from = x + 1 + @as(i32, if (a.t.graphics) 3 else 0);
    const name_w = @min(term.width(r.branch), 34);
    const far = if (r.ahead + r.behind == 0) "" else a.print(" {s}{s}", .{ if (r.ahead > 0) a.print("↑{d}", .{r.ahead}) else "", if (r.behind > 0) a.print("↓{d}", .{r.behind}) else "" });
    const at: Box = .{ .x = x, .y = y, .w = from - x + name_w + term.width(far) + 1, .h = 1 };
    if (over) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), a.th.bg.mix(a.th.fg, 0.12));
    if (a.t.graphics) a.sym(.under, x + 1, y, .branch, ink, "");
    _ = a.put(from, y, name_w, ink, r.branch);
    _ = a.put(from + name_w, y, 12, a.th.faint, far);
    a.hit(at, .{ .git = .branch });
    a.changes.button = a.px(at);
    return at.w;
}

// ---- beside the text -------------------------------------------------------

fn touches(h: git.Hunk, o: [2]usize) bool {
    // At least one line that stayed the same is between two changes.
    return h.a0 <= o[1] and h.a1 >= o[0];
}
/// Show the committed text of a change in place, or put it away.
fn toggle(a: *App, d: *Doc, at: usize) !void {
    const f = try known(a, d) orelse return;
    const h = for (f.hunks.items) |h| {
        if (h.a0 == at) break h;
    } else return;
    var n: usize = 0;
    for (d.opened.items) |o| if (!touches(h, o)) {
        d.opened.items[n] = o;
        n += 1;
    };
    const was = n < d.opened.items.len;
    d.opened.items.len = n;
    if (!was) try d.opened.append(d.gpa, .{ h.a0, h.a1 });
}

/// How many rows a committed line takes.
fn heightOf(d: *const Doc, s: []const u8) usize {
    if (d.wrap == 0) return 1;
    var col: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = term.decodeChar(s[i..]);
        col += d.advanceOf(c, col);
        i += c.len;
    }
    return @max(std.math.divCeil(usize, col, d.wrap) catch 1, 1);
}

/// Make room for the committed text of the changes that are open.
pub fn lay(a: *App, d: *Doc) void {
    d.ghosts.clearRetainingCapacity();
    if (d.opened.items.len == 0 or !a.set.git) return;
    const f = (known(a, d) catch null) orelse return;
    const base = f.base orelse return;
    const al = a.frame.allocator();
    var open_now: std.ArrayList([2]usize) = .empty;
    for (f.hunks.items, 0..) |h, i| {
        for (d.opened.items) |o| {
            if (touches(h, o)) break;
        } else continue;
        open_now.append(al, .{ h.a0, h.a1 }) catch return;
        var it = std.mem.splitScalar(u8, base[lineAt(base, h.a0)..], '\n');
        var n: usize = 0;
        for (h.a0..h.a1) |_| n += heightOf(d, std.mem.trimEnd(u8, it.next() orelse break, "\r"));
        d.ghosts.append(d.gpa, .{ .line = @min(h.b0, d.buf.lineCount() - 1), .rows = n, .hunk = i }) catch return;
    }
    // As edits leave them, so that a change stays open while it grows.
    d.opened.clearRetainingCapacity();
    d.opened.appendSlice(d.gpa, open_now.items) catch {};
}

/// The open change that a line of the text belongs to.
pub fn openAt(a: *App, d: *const Doc, line: usize) ?git.Hunk {
    if (d.ghosts.items.len == 0) return null;
    const f = a.git.files.get(d.uid) orelse return null;
    for (d.ghosts.items) |g| if (g.hunk < f.hunks.items.len) {
        const h = f.hunks.items[g.hunk];
        if (line >= h.b0 and line < h.b1) return h;
    };
    return null;
}

fn tint(a: *const App, ink: Color, much: f32) Color {
    return if (a.th.glass) ink.alpha(much) else a.th.bg.mix(ink, much);
}
const row_tint = 0.15;
const word_tint = 0.28;

/// The bar beside an open change, or one under the mouse, is wide.
fn wideBar(a: *App, x: i32, y: i32, h: i32) canvas.Rect {
    var r = a.px(.{ .x = x, .y = y, .w = 1, .h = h });
    r.w = @round(r.w * 0.75);
    return r;
}

/// The committed text above the line of `p`, in a box as wide as the view.
/// `x0` is where text begins and `w` how much of it there is room for.
pub fn drawOld(a: *App, d: *Doc, p: @import("../text/rows.zig").Piece, b: Box, x0: i32, w: i32) void {
    const f = a.git.files.get(d.uid) orelse return;
    const base = f.base orelse return;
    const g = for (d.ghosts.items) |g| {
        if (g.line == p.line) break g;
    } else return;
    if (g.hunk >= f.hunks.items.len) return;
    const h = f.hunks.items[g.hunk];
    const on_bar: ui.Act = .{ .git = .{ .hunk = h.a0 } };
    const ink = if (h.b0 == h.b1) a.th.tree.deleted else a.th.tree.modified;
    var state = d.stateAt(p.line);
    var y = b.y + @as(i32, @intCast(p.y - p.over)) - @as(i32, @intCast(d.skip));
    const from = @max(y, b.y);
    const to = @min(y + @as(i32, @intCast(p.over)), b.y + b.h);
    if (to <= from) return;
    if (a.t.graphics) a.shape(.guides, wideBar(a, b.x, from, to - from), @splat(0), ink) else for (@intCast(from)..@intCast(to)) |r| {
        _ = a.put(b.x, @intCast(r), 1, ink, "▎");
    }
    var row = a.px(.{ .x = b.x, .y = from, .w = 1, .h = to - from });
    row.w = a.px(.{ .x = b.x, .y = from, .w = x0 - b.x + w, .h = 1 }).w;
    a.shape(.under, row, @splat(0), tint(a, a.th.tree.deleted, row_tint));
    if (!a.passive) a.hit(.{ .x = b.x, .y = from, .w = 1, .h = to - from }, on_bar);

    const kinds = a.frame.allocator().alloc(syntax.Kind, doc_mod.lex_limit) catch return;
    var it = std.mem.splitScalar(u8, base[lineAt(base, h.a0)..], '\n');
    for (h.a0..h.a1) |l| {
        if (y >= b.y + b.h) break;
        const s = std.mem.trimEnd(u8, it.next() orelse break, "\r");
        const n = heightOf(d, s);
        for (0..n) |i| {
            if (y >= b.y and y < b.y + b.h) {
                const left = if (d.wrap > 0) i * d.wrap else d.left;
                _ = drawSource(a, .{ .x = x0, .y = y, .w = if (d.wrap > 0) @min(w, @as(i32, @intCast(d.wrap))) else w + @intFromBool(a.p.text.slide > 0), .h = 1 }, d.lang, state, s, d.indent, left, 0, 0);
                if (n == 1) if (counterpart(d, h, l, a.frame.allocator())) |new| for (words(a.frame.allocator(), s, new)[0]) |x| {
                    const lo = @max(@as(i32, @intCast(columns(d, s[0..x[0]]))) - @as(i32, @intCast(left)), 0);
                    const hi = @min(@as(i32, @intCast(columns(d, s[0..x[1]]))) - @as(i32, @intCast(left)), w);
                    if (hi > lo) a.shape(.under, a.px(.{ .x = x0 + lo, .y = y, .w = hi - lo, .h = 1 }), @splat(0), tint(a, a.th.tree.deleted, word_tint));
                };
            }
            y += 1;
        }
        if (s.len < doc_mod.lex_limit) state = syntax.line(d.lang, state, s, kinds);
    }
}
fn columns(d: *const Doc, s: []const u8) usize {
    var col: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = term.decodeChar(s[i..]);
        col += d.advanceOf(c, col);
        i += c.len;
    }
    return col;
}
/// The new text of a committed line, if as many came as went.
fn counterpart(d: *const Doc, h: git.Hunk, l: usize, al: Allocator) ?[]const u8 {
    if (h.a1 - h.a0 != h.b1 - h.b0) return null;
    const line = h.b0 + l - h.a0;
    if (line >= d.buf.lineCount()) return null;
    return d.lineHead(line, al.alloc(u8, doc_mod.lex_limit) catch return null);
}

/// The new lines of open changes, in their colour.
pub fn drawNew(a: *App, d: *Doc, lines: []const App.Line, x: i32, x0: i32, y0: i32, width: usize) void {
    if (d.ghosts.items.len == 0) return;
    const f = a.git.files.get(d.uid) orelse return;
    const base = f.base orelse return;
    const al = a.frame.allocator();
    for (lines) |l| {
        const h = openAt(a, d, l.p.line) orelse continue;
        const r = a.px(.{ .x = x, .y = y0 + l.y, .w = x0 - x + @as(i32, @intCast(a.p.wide)), .h = 1 });
        a.shape(.under, r, @splat(0), tint(a, a.th.tree.created, row_tint));
        if (h.a1 - h.a0 != h.b1 - h.b0 or l.from != l.start) continue;
        const old = std.mem.sliceTo(base[lineAt(base, h.a0 + l.p.line - h.b0)..], '\n');
        for (words(al, std.mem.trimEnd(u8, old, "\r"), l.text)[1]) |w| {
            if (a.span(d, l, l.start + w[0], l.start + w[1], x0, y0, width)) |s| a.shape(.under, s, @splat(0), tint(a, a.th.tree.created, word_tint));
        }
    }
}

/// The parts of a line that went and those that came. None when the two have
/// too little in common for that to say anything.
fn words(al: Allocator, old: []const u8, new: []const u8) [2][]const [2]usize {
    const none: [2][]const [2]usize = .{ &.{}, &.{} };
    if (old.len > doc_mod.lex_limit or new.len > doc_mod.lex_limit) return none;
    const x = pieces(al, old) catch return none;
    const y = pieces(al, new) catch return none;
    var list: std.ArrayList(git.Hunk) = .empty;
    git.diff(al, x.hash, y.hash, &list) catch return none;
    var gone: std.ArrayList([2]usize) = .empty;
    var came: std.ArrayList([2]usize) = .empty;
    var left = std.mem.trim(u8, old, " \t").len;
    for (list.items) |h| {
        if (h.a1 > h.a0) {
            gone.append(al, .{ x.at[h.a0], x.at[h.a1] }) catch return none;
            left -|= x.at[h.a1] - x.at[h.a0];
        }
        if (h.b1 > h.b0) came.append(al, .{ y.at[h.b0], y.at[h.b1] }) catch return none;
    }
    return if (left == 0) none else .{ gone.items, came.items };
}
/// Words, blanks and single signs: where each begins, with the end, and a hash.
fn pieces(al: Allocator, s: []const u8) !struct { at: []const usize, hash: []const u64 } {
    var at: std.ArrayList(usize) = .empty;
    var hash: std.ArrayList(u64) = .empty;
    const Sort = enum { word, blank, sign };
    const sort = struct {
        fn of(c: u8) Sort {
            return if (std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80) .word else if (c == ' ' or c == '\t') .blank else .sign;
        }
    }.of;
    var i: usize = 0;
    while (i < s.len) {
        const from = i;
        i += 1;
        if (sort(s[from]) != .sign) while (i < s.len and sort(s[i]) == sort(s[from])) {
            i += 1;
        };
        try at.append(al, from);
        try hash.append(al, std.hash.Wyhash.hash(0, s[from..i]));
    }
    try at.append(al, s.len);
    return .{ .at = at.items, .hash = hash.items };
}

test words {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const old = "key.up => if (n > 0) {";
    const new = "key.up => if (try recall(a)) return else if (n > 0) {";
    const got = words(arena.allocator(), old, new);
    try t.expectEqual(0, got[0].len);
    var size: usize = 0;
    for (got[1]) |x| size += x[1] - x[0];
    try t.expectEqual(new.len - old.len, size);
    // Nothing in common: the whole line is new, which its colour says already.
    try t.expectEqual(0, words(arena.allocator(), "abc", "xyz")[1].len);
}

/// Bars at the left edge beside new and changed lines. A click on one shows
/// what was there before.
pub fn drawMarks(a: *App, d: *Doc, lines: []const App.Line, x: i32, y0: i32) void {
    if (!a.set.git or !a.set.git_marks) return;
    const f = a.git.files.get(d.uid) orelse return;
    const k = a.u();
    var next: usize = 0;
    var bar: ?canvas.Rect = null;
    var bar_ink: Color = undefined;
    var bar_of: usize = 0;
    const hunks = f.hunks.items;
    for (lines) |l| {
        while (next < hunks.len and hunks[next].b1 <= l.p.line and !(hunks[next].b0 == hunks[next].b1 and hunks[next].b0 == l.p.line)) next += 1;
        if (next >= hunks.len) break;
        const h = hunks[next];
        if (h.b0 > l.p.line) continue;
        const y = y0 + l.y;
        const on_bar: ui.Act = .{ .git = .{ .hunk = h.a0 } };
        const wide = a.hovered(on_bar) or openAt(a, d, l.p.line) != null;
        if (h.b0 == h.b1) {
            // Removed lines leave a short stroke between two lines.
            if (!l.p.first or l.p.over > 0) continue;
            if (!a.passive) {
                var at = a.px(.{ .x = x, .y = y, .w = 1, .h = 1 });
                at.y -= @round(at.h / 2);
                a.hitRect(at, on_bar);
            }
            const r = a.px(.{ .x = x, .y = y, .w = 2, .h = 1 });
            const thick = 2 * k * @as(f32, if (wide) 2 else 1);
            if (a.t.graphics) a.shape(.guides, .{ .x = r.x + a.p.text.cw * 0.2, .y = @max(r.y - thick / 2, 0), .w = a.p.text.cw * 1.1, .h = thick }, @splat(k), a.th.tree.deleted) else _ = a.put(x, y, 1, a.th.tree.deleted, "▔");
            continue;
        }
        const ink = if (h.a0 == h.a1) a.th.tree.created else a.th.tree.modified;
        if (!a.passive) a.hit(.{ .x = x, .y = y, .w = 1, .h = 1 }, on_bar);
        if (!a.t.graphics) {
            _ = a.put(x, y, 1, ink, "▎");
            continue;
        }
        if (wide) {
            a.shape(.guides, wideBar(a, x, y, 1), @splat(0), ink);
            continue;
        }
        const r = a.px(.{ .x = x, .y = y, .w = 1, .h = 1 });
        const one: canvas.Rect = .{ .x = @round(r.x + a.p.text.cw * 0.2), .y = r.y, .w = @max(1.6 * k, 2), .h = r.h };
        if (bar) |*b| {
            if (bar_of == next and b.bottom() >= one.y - 0.5) {
                b.h = one.bottom() - b.y;
                continue;
            }
            a.shape(.guides, .{ .x = b.x, .y = b.y + 1, .w = b.w, .h = b.h - 2 }, @splat(k), bar_ink);
        }
        bar = one;
        bar_ink = ink;
        bar_of = next;
    }
    if (bar) |b| a.shape(.guides, .{ .x = b.x, .y = b.y + 1, .w = b.w, .h = b.h - 2 }, @splat(k), bar_ink);
}

/// Who last changed a line, shown after its end.
pub fn drawBlame(a: *App, d: *Doc, line: usize, x: i32, y: i32, room: i32) void {
    if (!a.set.git or !a.set.inline_blame or room < 12) return;
    const f = a.git.files.get(d.uid) orelse return;
    const b = f.blame orelse return;
    if (f.version != d.version) return;
    const ink = a.th.bg.mix(a.th.fg, 0.36);
    const from = git.origin(f.hunks.items, line) orelse {
        _ = a.put(x, y, room, ink, "Not committed yet");
        return;
    };
    if (from >= b.lines.len) return;
    const who = b.authors[b.lines[from]];
    var buf: [32]u8 = undefined;
    const now: i64 = @intCast(@divFloor(std.Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s));
    const left: i32 = if (a.t.graphics) 3 else 0;
    if (left > 0) a.sym(.under, x, y, .file_git, ink, "");
    const w = a.put(x + left, y, room - left, ink, a.print("{s}, {s}   {s}", .{ who.name, git.ago(&buf, who.time, now), who.summary }));
    if (a.drawing == null or a.p != a.drawing.? or a.focus == .tree and a.hover_in != a.p) return;
    a.changes.blame_at = a.px(.{ .x = x, .y = y, .w = left + w, .h = 1 });
    a.changes.blame = who;
}

// ---- the card of a commit --------------------------------------------------

pub fn closeCard(a: *App) void {
    const c = &(a.changes.card orelse return);
    c.arena.deinit();
    a.changes.card = null;
}

/// The mouse moved: maybe a commit is asked for, maybe its card goes away.
pub fn mouseMoved(a: *App) bool {
    const st = &a.changes;
    const on = if (st.blame_at) |r| r.contains(a.mouse.x, a.mouse.y) else false;
    st.rested = 0;
    if (st.card) |c| {
        if (on or !c.known or c.box.inset(-0.75 * a.t.ch).contains(a.mouse.x, a.mouse.y)) return false;
        closeCard(a);
        return true;
    }
    if (on and a.drag == .none) st.rested = a.t.now();
    return false;
}

fn ask(a: *App) !void {
    const st = &a.changes;
    const at = st.blame_at orelse return;
    if (!at.contains(a.mouse.x, a.mouse.y) or a.focus == .pick or a.focus == .prompt or a.focus == .settings or a.menu.isOpen()) return;
    closeCard(a);
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    errdefer arena.deinit();
    const al = arena.allocator();
    const b = st.blame;
    const who: git.Author = .{ .name = try al.dupe(u8, b.name), .mail = try al.dupe(u8, b.mail), .id = try al.dupe(u8, b.id), .summary = try al.dupe(u8, b.summary), .time = b.time, .edge = b.edge };
    // The first commit of all is an edge too; only a shallow copy lacks some.
    var shallow = false;
    if (who.edge) if (std.Io.Dir.cwd().statFile(a.io, a.print("{s}/.git/shallow", .{a.git.top}), .{})) |_| {
        shallow = true;
    } else |_| {};
    // Git knows the time zone.
    try a.git.start(.{ .kind = .message, .name = b.id }, &.{ "show", "--no-patch", "--date=format-local:%s %z", "--format=%cd%n%B", b.id, "--" });
    st.card = .{ .arena = arena, .who = who, .at = at, .x = a.mouse.x, .shallow = shallow };
}

fn told(a: *App, j: *git.Job) !void {
    const c = &(a.changes.card orelse return);
    if (!std.mem.eql(u8, c.who.id, j.name)) return;
    // The mouse may have gone on meanwhile.
    if (!c.at.contains(a.mouse.x, a.mouse.y)) return closeCard(a);
    const al = c.arena.allocator();
    c.known = true;
    c.text = c.who.summary;
    if (!j.ok) return;
    const nl = std.mem.findScalar(u8, j.out, '\n') orelse return;
    c.text = try al.dupe(u8, std.mem.trim(u8, j.out[nl..], "\n "));
    var it = std.mem.tokenizeScalar(u8, j.out[0..nl], ' ');
    const at = std.fmt.parseInt(i64, it.next() orelse return, 10) catch return;
    const zone = std.fmt.parseInt(i64, it.next() orelse "0", 10) catch 0;
    const off = @divTrunc(zone, 100) * 3600 + @rem(zone, 100) * 60;
    const now: i64 = @intCast(@divFloor(std.Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s));
    const day = 86400;
    const days = @divFloor(now + off, day) - @divFloor(at + off, day);
    const minute: u64 = @intCast(@divFloor(@mod(at + off, day), 60));
    var buf: [16]u8 = undefined;
    c.when = try std.fmt.allocPrint(al, "{s} at {d}:{d:0>2} {s}", .{
        if (days == 0) "Today" else if (days == 1) "Yesterday" else git.date(&buf, at + off),
        (minute / 60 + 11) % 12 + 1,
        minute % 60,
        if (minute < 720) "AM" else "PM",
    });
}

pub fn wheelCard(a: *App, up: bool) bool {
    const c = &(a.changes.card orelse return false);
    if (!c.box.contains(a.mouse.x, a.mouse.y)) return false;
    c.scroll = @max(c.scroll + (if (up) -a.t.ch else a.t.ch) * 2, 0);
    return true;
}

pub fn drawCard(a: *App) void {
    const st = &a.changes;
    const c = &(st.card orelse return);
    // The line went somewhere else, or is another one now.
    if (st.blame_at == null or !std.meta.eql(st.blame_at.?, c.at) or !std.mem.eql(u8, st.blame.id, c.who.id)) return closeCard(a);
    if (!c.known) return;
    if (!a.g.ready(a)) return plainCard(a, c);
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const pad = @round(10 * u);
    const w = @min(@round(480 * u), W - 8 - 2 * pad);
    const line = @round(size * 1.55);
    var flow: intel.Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = w, .h = 0 }, .y = 0, .size = size, .dry = true, .fg = f.pop.mix(f.fg, 0.88), .dim = f.dim };
    flow.markdown(c.text, &@import("../syntax/syntax.zig").Lang.plain);
    const tall = flow.y;
    const body = @min(tall, 12 * line);
    c.scroll = std.math.clamp(c.scroll, 0, tall - body);
    const gap = @round(6 * u);
    const small = size * 0.875;
    var note: intel.Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = w - 28 * u, .h = 0 }, .y = 0, .size = small, .dry = true, .fg = flow.fg, .dim = f.dim };
    const warning = "Shallow clone boundary: earlier history is missing, so these lines may come from an older commit.";
    if (c.shallow) note.markdown(warning, &@import("../syntax/syntax.zig").Lang.plain);
    const button = @round(26 * u);
    const extra: f32 = if (c.shallow) note.y + button + 4 * gap else 0;
    const h = pad + line + gap + 1 + extra + gap + body + gap + 1 + gap + line + pad;
    const up = c.at.y - h;
    const view = a.px(a.p.box);
    const box: Rect = .{ .x = @round(std.math.clamp(c.x, 4, @max(view.right() - w - 2 * pad - 8 * u, 4))), .y = @round(if (up >= 0) up else c.at.bottom()), .w = w + 2 * pad, .h = h };
    c.box = box;
    a.g.surface(a, box, 8 * u);
    a.g.hit(box, .{ .git = .card });
    const x = box.x + pad;
    var y = box.y + pad;
    a.g.sym(a, .person, .{ .x = x, .y = y, .w = 18 * u, .h = line }, 16 * u, f.dim);
    const nw = a.g.text(a, .ui, size, .{ .x = x + 26 * u, .y = y, .w = w - 26 * u, .h = line }, .left, f.fg, c.who.name);
    _ = a.g.text(a, .ui, size, .{ .x = x + 34 * u + nw, .y = y, .w = @max(w - 34 * u - nw, 0), .h = line }, .left, f.dim, c.who.mail);
    y += line + gap;
    a.g.shape(.{ .x = x, .y = y, .w = w, .h = 1 }, 0, f.border);
    y += 1;
    if (c.shallow) {
        y += gap;
        a.g.sym(a, .warning, .{ .x = x, .y = y, .w = 18 * u, .h = small * 1.55 }, 15 * u, f.warn);
        note.dry = false;
        note.r.x = x + 28 * u;
        note.y = y;
        note.markdown(warning, &@import("../syntax/syntax.zig").Lang.plain);
        y = note.y + gap;
        const label = "Fetch Missing History";
        const r: Rect = .{ .x = x + 28 * u, .y = y, .w = @ceil(a.g.width(.ui, small, label)) + 16 * u, .h = button };
        a.g.box(r, 4 * u, f.border, f.pop.mix(f.fg, if (a.hovered(.{ .git = .unshallow })) 0.18 else 0.1));
        _ = a.g.text(a, .ui, small, r, .center, f.fg, label);
        a.g.hit(r, .{ .git = .unshallow });
        y += button + gap;
        a.g.shape(.{ .x = x, .y = y, .w = w, .h = 1 }, 0, f.border);
        y += gap;
    }
    y += gap;
    a.g.clip = .{ .x = x, .y = y, .w = w + pad, .h = body };
    flow.dry = false;
    flow.r.x = x;
    flow.y = y - c.scroll;
    flow.markdown(c.text, &@import("../syntax/syntax.zig").Lang.plain);
    a.g.clip = gui.everywhere;
    if (tall > body + 1) a.g.shape(.{ .x = box.right() - 6 * u, .y = y + body * c.scroll / tall, .w = 3 * u, .h = body * body / tall }, 1.5 * u, f.pop.mix(f.fg, 0.25));
    y += body + gap;
    a.g.shape(.{ .x = x, .y = y, .w = w, .h = 1 }, 0, f.border);
    y += 1 + gap;
    _ = a.g.text(a, .ui, size, .{ .x = x, .y = y, .w = w, .h = line }, .left, f.dim, c.when);
    // The commit itself, and its name to take along.
    const id = c.who.id[0..@min(c.who.id.len, 7)];
    const copy: Rect = .{ .x = x + w - 24 * u, .y = y, .w = 24 * u, .h = line };
    if (a.hovered(.{ .git = .copy_commit })) a.g.shape(copy, 4 * u, f.pop.mix(f.fg, 0.12));
    a.g.sym(a, if (c.copied) .check else .copy, copy, 14 * u, if (c.copied) f.good else f.dim);
    a.g.hit(copy, .{ .git = .copy_commit });
    a.g.shape(.{ .x = copy.x - 5 * u, .y = y + 3 * u, .w = 1, .h = line - 6 * u }, 0, f.border);
    const iw = @ceil(a.g.width(.ui, size, id)) + 32 * u;
    const go: Rect = .{ .x = copy.x - 9 * u - iw, .y = y, .w = iw, .h = line };
    if (a.hovered(.{ .git = .see_commit })) a.g.shape(go, 4 * u, f.pop.mix(f.fg, 0.12));
    a.g.sym(a, .file_git, .{ .x = go.x + 5 * u, .y = y, .w = 16 * u, .h = line }, 15 * u, f.dim);
    _ = a.g.text(a, .ui, size, .{ .x = go.x + 26 * u, .y = y, .w = iw, .h = line }, .left, f.dim, id);
    a.g.hit(go, .{ .git = .see_commit });
}

/// The same with letters only.
fn plainCard(a: *App, c: *Card) void {
    const cols: i32 = @intCast(a.t.cols);
    const w = @min(64, cols - 2);
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, c.text, '\n');
    while (it.next()) |l| if (lines.items.len < 12) lines.append(a.frame.allocator(), l) catch return;
    const h: i32 = @intCast(lines.items.len + 4 + @as(usize, if (c.shallow) 2 else 0));
    const row: i32 = @intFromFloat(@round(c.at.y / a.t.ch));
    const x: i32 = @intFromFloat(@floor(c.x / a.t.cw));
    const b: Box = .{ .x = std.math.clamp(x, 0, @max(cols - w, 0)), .y = if (row >= h) row - h else row + 1, .w = w, .h = h };
    a.popup(b);
    c.box = a.px(b);
    a.hit(b, .{ .git = .card });
    const f = a.th;
    const n = a.put(b.x + 2, b.y, w - 4, f.fg, c.who.name);
    _ = a.put(b.x + 3 + n, b.y, w - 5 - n, f.dim, c.who.mail);
    var y = b.y + 2;
    if (c.shallow) {
        _ = a.put(b.x + 2, y, w - 4, f.warn, "Shallow clone: earlier history is missing");
        _ = a.put(b.x + 2, y + 1, w - 4, f.accent, "Fetch Missing History");
        a.hit(.{ .x = b.x + 2, .y = y + 1, .w = 21, .h = 1 }, .{ .git = .unshallow });
        y += 2;
    }
    for (lines.items) |l| {
        _ = a.put(b.x + 2, y, w - 4, f.fg, l);
        y += 1;
    }
    _ = a.put(b.x + 2, b.y + h - 1, w - 20, f.dim, c.when);
    const id = c.who.id[0..@min(c.who.id.len, 7)];
    _ = a.put(b.x + w - 15, b.y + h - 1, 7, f.accent, id);
    a.hit(.{ .x = b.x + w - 15, .y = b.y + h - 1, .w = 7, .h = 1 }, .{ .git = .see_commit });
    const s = if (c.copied) "copied" else "copy";
    _ = a.put(b.x + w - 7, b.y + h - 1, 6, f.accent, s);
    a.hit(.{ .x = b.x + w - 7, .y = b.y + h - 1, .w = 6, .h = 1 }, .{ .git = .copy_commit });
}

// ---- the view of a file's changes ------------------------------------------

const ViewRow = struct { kind: enum { same, old, new, pair, gap }, a: ?usize = null, b: ?usize = null, n: usize = 0 };

fn split(a: *const App) bool {
    return a.p.code.w >= 110;
}

/// Changed lines with a little of what is around them.
fn viewRows(a: *App, f: *const git.File, side: bool) []const ViewRow {
    const context = 3;
    var out: std.ArrayList(ViewRow) = .empty;
    const al = a.frame.allocator();
    const d = a.file() orelse return &.{};
    const total = d.buf.lineCount();
    var b: usize = 0;
    var shift: isize = 0;
    const list = f.hunks.items;
    for (list, 0..) |h, i| {
        // Never past the end, should the text have changed since.
        if (h.b1 > total or h.b0 < b) break;
        const from = @max(b, h.b0 -| context);
        if (from > b) out.append(al, .{ .kind = .gap, .n = from - b }) catch return out.items;
        for (from..h.b0) |l| out.append(al, .{ .kind = .same, .a = @intCast(@as(isize, @intCast(l)) + shift), .b = l }) catch return out.items;
        const na = h.a1 - h.a0;
        const nb = h.b1 - h.b0;
        if (side) {
            for (0..@max(na, nb)) |j| out.append(al, .{ .kind = .pair, .a = if (j < na) h.a0 + j else null, .b = if (j < nb) h.b0 + j else null }) catch return out.items;
        } else {
            for (h.a0..h.a1) |l| out.append(al, .{ .kind = .old, .a = l }) catch return out.items;
            for (h.b0..h.b1) |l| out.append(al, .{ .kind = .new, .b = l }) catch return out.items;
        }
        shift = @as(isize, @intCast(h.a1)) - @as(isize, @intCast(h.b1));
        const limit = if (i + 1 < list.len) list[i + 1].b0 else total;
        const to = @min(h.b1 + context, limit);
        for (h.b1..to) |l| out.append(al, .{ .kind = .same, .a = @intCast(@as(isize, @intCast(l)) + shift), .b = l }) catch return out.items;
        b = to;
    }
    if (b < total and list.len > 0) out.append(al, .{ .kind = .gap, .n = total - b }) catch {};
    return out.items;
}

/// One line of code in cells, coloured, from column `left` on. Returns where
/// `[lo, hi)` is in `b`.
pub fn drawSource(a: *App, b: Box, lang: *const syntax.Lang, state: syntax.State, text: []const u8, tab: usize, left: usize, lo: usize, hi: usize) [2]i32 {
    const kinds = a.frame.allocator().alloc(syntax.Kind, text.len) catch return .{ 0, 0 };
    if (text.len < doc_mod.lex_limit) _ = syntax.line(lang, state, text, kinds) else @memset(kinds, .text);
    var col: i32 = 0;
    var i: usize = 0;
    var span: [2]i32 = .{ -1, -1 };
    while (i < text.len) {
        if (i >= lo and span[0] < 0) span[0] = col;
        if (i >= hi and span[1] < 0) span[1] = col;
        const c = term.decodeChar(text[i..]);
        const w: i32 = if (c.cp == '\t') @intCast(tab - @as(usize, @intCast(col)) % tab) else c.width();
        const at = col - @as(i32, @intCast(left));
        if (at + w > b.w) break;
        const odd = c.cp < ' ' or c.cp == 0x7f or (c.cp >= 0x80 and c.cp < 0xa0);
        if (w > 0 and at >= 0 and c.cp != ' ' and c.cp != '\t') if (a.cell(b.x + at, b.y)) |q| {
            q.* = .{ .cp = if (odd) '·' else c.cp, .style = a.codeStyle(kinds[i]) };
            if (w == 2) if (a.cell(b.x + at + 1, b.y)) |z| {
                z.* = .{ .cp = 0, .style = q.style };
            };
        };
        col += w;
        i += c.len;
    }
    if (span[0] < 0) span[0] = col;
    if (span[1] < 0) span[1] = col;
    for (&span) |*x| x.* = std.math.clamp(x.* - @as(i32, @intCast(left)), 0, @max(b.w, 0));
    return span;
}

fn baseLine(base: []const u8, starts: []const usize, l: usize) []const u8 {
    if (l >= starts.len) return "";
    const end = if (l + 1 < starts.len) starts[l + 1] - 1 else base.len;
    return std.mem.trimEnd(u8, base[starts[l]..end], "\r");
}

pub fn drawView(a: *App, d: *Doc, b: Box) void {
    const f = a.th;
    a.hit(b, .code);
    const file = (known(a, d) catch null) orelse {
        _ = a.put(b.x + 3, b.y, b.w - 4, f.faint, "Asking git…");
        return;
    };
    const al = a.frame.allocator();
    const base = file.base orelse "";
    const side = split(a);
    const rows = viewRows(a, file, side);
    if (rows.len == 0) {
        _ = a.put(b.x + 3, b.y + 1, b.w - 4, f.dim, if (d.path == null) "This commit did not change the text" else "No changes since the last commit");
        return;
    }
    if (d.view_seek) {
        // Start at the change nearest to the cursor.
        d.view_seek = false;
        const line = d.buf.lineOf(@min(d.main().head, d.buf.len()));
        for (rows, 0..) |r, i| if (r.b != null and r.b.? >= line) {
            d.view_top = i -| @as(usize, @intCast(@divFloor(b.h, 3)));
            break;
        };
    }
    const digits: i32 = @intCast(@max(std.fmt.count("{d}", .{@max(std.mem.countScalar(u8, base, '\n') + 1, d.buf.lineCount())}), 3));
    const half = @divFloor(b.w - 1, 2);
    const room: usize = @intCast(@max((if (side) half else b.w - 1) - digits - 5, 1));
    const beyond = if (d.view_wide <= room) 0 else d.view_wide + 4 - room;
    d.view_left = @min(d.view_left, beyond);
    // Without images the bar at the bottom needs a row of its own.
    const h: usize = @intCast(@max(b.h - @intFromBool(beyond > 0 and a.set.scrollbar and !a.t.graphics), 1));
    d.view_top = @min(d.view_top, rows.len -| h);
    var starts: std.ArrayList(usize) = .empty;
    starts.append(al, 0) catch return;
    var p: usize = 0;
    while (std.mem.findScalarPos(u8, base, p, '\n')) |i| {
        starts.append(al, i + 1) catch return;
        p = i + 1;
    }
    var tmp: [doc_mod.lex_limit]u8 = undefined;
    for (rows[d.view_top..][0..@min(h, rows.len - d.view_top)], 0..) |r, i| {
        const y = b.y + @as(i32, @intCast(i));
        const row_box: Box = .{ .x = b.x, .y = y, .w = b.w - 1, .h = 1 };
        a.hit(row_box, .{ .git = .{ .view_row = d.view_top + i } });
        if (r.kind == .gap) {
            const px = a.px(row_box);
            a.shape(.under, .{ .x = px.x + a.u(), .y = px.y + 2, .w = px.w - a.u(), .h = px.h - 4 }, @splat(3 * a.u()), f.bg.mix(f.fg, 0.045));
            const s = a.print("{d} unchanged line{s}", .{ r.n, if (r.n == 1) "" else "s" });
            _ = a.put(b.x + digits + 4, y, b.w - 6, f.faint, s);
            continue;
        }
        const old: ?[]const u8 = if (r.a) |l| baseLine(base, starts.items, l) else null;
        const new: ?[]const u8 = if (r.b) |l| al.dupe(u8, d.lineHead(@min(l, d.buf.lineCount() - 1), &tmp)) catch "" else null;
        // The part of a changed line that is different.
        var lo: usize = 0;
        var tail: usize = 0;
        const both = r.kind == .pair and old != null and new != null;
        if (both) {
            const m = @min(old.?.len, new.?.len);
            while (lo < m and old.?[lo] == new.?[lo]) lo += 1;
            while (tail < m - lo and old.?[old.?.len - 1 - tail] == new.?[new.?.len - 1 - tail]) tail += 1;
            while (lo > 0 and lo < m and new.?[lo] & 0xc0 == 0x80) lo -= 1;
        }
        const state = if (r.b) |l| d.stateAt(l) else syntax.State{};
        if (side) {
            side_: for ([_]bool{ true, false }) |left| {
                const s = (if (left) old else new) orelse {
                    const e = a.px(.{ .x = if (left) b.x else b.x + half + 1, .y = y, .w = half - @intFromBool(!left), .h = 1 });
                    a.shape(.under, e, @splat(0), f.bg.mix(f.fg, 0.025));
                    continue :side_;
                };
                drawLine(a, d, .{ .x = if (left) b.x else b.x + half + 1, .y = y, .w = half - @intFromBool(!left), .h = 1 }, digits, (if (left) r.a else r.b).?, s, state, if (r.kind == .same) null else !left, if (both) .{ lo, s.len - tail } else null);
            }
        } else {
            const s = new orelse old.?;
            drawLine(a, d, row_box, digits, r.b orelse r.a.?, s, state, if (r.kind == .same) null else r.kind == .new, null);
        }
    }
    a.addBar(.{ .of = .changes }, a.column(b), false, d.view_top, rows.len -| h, @as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(@max(rows.len, 1))));
    const past = if (d.view_wide <= room) 0 else d.view_wide + 4 - room;
    a.addBar(.{ .of = .changes_x }, a.lane(.{ .x = b.x, .y = b.y + b.h - 1, .w = b.w - 1, .h = 1 }), true, d.view_left, past, @as(f32, @floatFromInt(room)) / @as(f32, @floatFromInt(room + past)));
}

fn drawLine(a: *App, d: *Doc, b: Box, digits: i32, number: usize, s: []const u8, state: syntax.State, new: ?bool, part: ?[2]usize) void {
    const f = a.th;
    const ink = if (new) |n| (if (n) f.good else f.failure) else f.number;
    if (new != null) a.shape(.under, a.px(b), @splat(0), f.bg.mix(ink, 0.13));
    const num = a.print("{d}", .{number + 1});
    _ = a.put(b.x + 1 + digits - @as(i32, @intCast(num.len)), b.y, digits, if (new != null) f.bg.mix(ink, 0.75) else f.number, num);
    if (new) |n| _ = a.put(b.x + digits + 2, b.y, 1, ink, if (n) "+" else "-");
    const at: Box = .{ .x = b.x + digits + 4, .y = b.y, .w = b.w - digits - 5, .h = 1 };
    const lo, const hi = part orelse .{ 0, 0 };
    var wide: usize = 0;
    for (s) |c| wide += if (c == '\t') d.indent - wide % d.indent else @intFromBool(c & 0xc0 != 0x80);
    d.view_wide = @max(d.view_wide, wide);
    const cols = drawSource(a, at, d.lang, state, s, d.indent, d.view_left, lo, hi);
    if (part != null and cols[1] > cols[0]) a.shape(.under, a.px(.{ .x = at.x + cols[0], .y = b.y, .w = cols[1] - cols[0], .h = 1 }), @splat(2 * a.u()), f.bg.mix(ink, 0.34));
}

pub fn pressView(a: *App, d: *Doc, code: u21, mods: term.Mods) bool {
    if (!mods.none()) return false;
    const page: usize = @intCast(@max(a.p.code.h - 2, 1));
    switch (code) {
        key.up => d.view_top -|= 1,
        key.down => d.view_top += 1,
        key.page_up => d.view_top -|= page,
        key.page_down => d.view_top += page,
        key.home => d.view_top = 0,
        key.end => d.view_top = std.math.maxInt(u32),
        key.enter, key.escape => leave(a, d),
        else => return false,
    }
    return true;
}
