//! The lists that open over everything: commands, files, projects, symbols,
//! tabs, search in all files and going to a line. They look like Zed's.
const std = @import("std");
const Io = std.Io;
const ui = @import("ui.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const files = @import("../project/files.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const syntax = @import("../syntax/syntax.zig");
const search = @import("search.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const git = @import("../git/git.zig");
const panel = @import("../settings/panel.zig");
const panes = @import("panes.zig");
const projects = @import("../project/projects.zig");
const lsp = @import("../lsp/lsp.zig");
const Regex = @import("../text/regex.zig");
const Doc = @import("../text/doc.zig").Doc;
const App = ui.App;
const Box = ui.Box;
const Cmd = ui.Cmd;
const Rect = canvas.Rect;
const Color = canvas.Color;
const key = term.key;
const Value = std.json.Value;

pub const Mode = enum { files, commands, grep, goto, projects, places, branches, outline, symbols, tabs, history, stashes };
pub const Item = struct { index: usize, score: i32 };

pub const Do = enum { nothing, ignored, preview, menu, keybinding, run, open, remove, keep, view, new_window, split_left, split_right, split_up, split_down };
/// `at` is the row it belongs to, if to one.
pub const Act = struct { do: Do, at: ?usize = null };

/// A name in a file.
const Symbol = struct { name: []const u8, text: []const u8, path: []const u8 = "", line: usize, col: usize, len: usize, depth: u16 = 0, utf16: bool = false, kind: i64 = 0 };

pub const State = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Symbol) = .empty,
    /// How far the list is moved up, in pixels.
    y: f32 = 0,
    /// Bring the chosen row into view.
    follow: bool = true,
    /// An answer is on its way.
    waiting: bool = false,
    /// What the server was last asked.
    asked: std.ArrayList(u8) = .empty,
    menu: bool = false,
    /// Files that git ignores are listed too.
    ignored: bool = false,
    preview: bool = false,
    /// The file in the preview, and its beginning.
    shown: ?struct { path: []const u8, text: []const u8 } = null,
    branches: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Files that were in front, the latest first; full paths.
    history: std.ArrayList([]u8) = .empty,
    /// Commands that were used, the latest first.
    used: std.ArrayList(Cmd) = .empty,

    pub fn init(gpa: std.mem.Allocator) State {
        return .{ .arena = .init(gpa) };
    }
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.arena.deinit();
        s.asked.deinit(gpa);
        for (s.history.items) |p| gpa.free(p);
        s.history.deinit(gpa);
        s.used.deinit(gpa);
    }
    fn reset(s: *State) void {
        s.list = .empty;
        s.branches = .empty;
        s.shown = null;
        s.waiting = false;
        s.asked.clearRetainingCapacity();
        _ = s.arena.reset(.retain_capacity);
        s.y = 0;
        s.follow = true;
        s.menu = false;
    }
};

/// The row that makes a new file.
const create = std.math.maxInt(usize);
/// Rows of files that come from the history are numbered from here.
const from_history = 1 << 40;

/// Remember that a file was looked at.
pub fn visited(a: *App, path: []const u8) !void {
    const h = &a.pick.history;
    for (h.items, 0..) |p, i| if (std.mem.eql(u8, p, path)) {
        const x = h.orderedRemove(i);
        h.insertAssumeCapacity(0, x);
        return;
    };
    const own = try a.gpa.dupe(u8, path);
    errdefer a.gpa.free(own);
    try h.insert(a.gpa, 0, own);
    if (h.items.len > 60) a.gpa.free(h.pop().?);
}

// ---- opening and what is listed --------------------------------------------

pub fn open(a: *App, mode: Mode) !void {
    const d = a.doc();
    if ((mode == .goto or mode == .outline) and d == null) return;
    if (mode == .tabs) {
        if (a.p.tabs.items.len < 2) return a.say(false, "There is no other tab here", .{});
        // Pressed again, it goes on to the next one.
        if (a.focus == .pick and a.mode == .tabs) {
            a.item = (a.item + 1) % @max(a.items.items.len, 1);
            a.pick.follow = true;
            return;
        }
    }
    const typed = if (mode == .symbols and d != null) blk: {
        const s = d.?.main();
        break :blk if (!s.empty() and s.hi() - s.lo() < 100) s else null;
    } else null;
    a.mode = mode;
    a.focus = .pick;
    a.before_goto = if (mode == .goto or mode == .outline) .{ .sel = d.?.main(), .top = d.?.top } else null;
    a.item = 0;
    a.item_top = 0;
    a.hover = null;
    a.pick.reset();
    if (mode == .grep) a.pick_in.all = a.pick_in.buf.items.len > 0 else {
        a.pick_in.buf.clearRetainingCapacity();
        a.pick_in.all = false;
    }
    if (typed) |s| {
        var tmp: [100]u8 = undefined;
        const t = d.?.buf.read(s.lo(), tmp[0 .. s.hi() - s.lo()]);
        if (std.mem.findScalar(u8, t, '\n') == null) try a.pick_in.set(a.gpa, t);
    }
    a.pick_in.cur = a.pick_in.buf.items.len;
    switch (mode) {
        .files, .grep => {
            // List again each time: files come and go.
            if (a.grep) |g| g.destroy();
            a.grep = null;
            if (a.walker) |w| w.destroy();
            a.walker = null;
            a.walker = try .start(a.gpa, a.io, a.root);
        },
        .outline => if (!try intel.symbols(a, null)) {
            try guess(a, d.?);
        } else {
            a.pick.waiting = true;
        },
        else => {},
    }
    try query(a);
    if (mode == .tabs) {
        a.item = @min(1, a.items.items.len -| 1);
    }
}

/// The picker goes away.
pub fn closed(a: *App) void {
    a.pick.menu = false;
    a.pick.waiting = false;
}

pub fn query(a: *App) !void {
    a.item = 0;
    a.item_top = 0;
    a.pick.y = 0;
    a.pick.follow = true;
    const q = a.pick_in.buf.items;
    switch (a.mode) {
        .grep => {
            if (a.grep) |g| g.destroy();
            a.grep = null;
            if (q.len >= 2) {
                var live: std.ArrayList(files.Grep.Live) = .empty;
                const al = a.frame.allocator();
                for (a.docs.items) |d| if (d.dirty() and d.path != null and !d.binary and d.buf.len() <= files.Grep.most) if (files.relative(a.root, d.path.?)) |rel| {
                    try live.append(al, .{ .path = rel, .text = d.buf.read(0, try al.alloc(u8, d.buf.len())) });
                };
                a.grep = try .start(a.gpa, a.io, a.walker.?, q, &a.finder, live.items);
            }
        },
        .projects => try a.findPlaces(),
        .goto => try a.peek(),
        .symbols => if (!std.mem.eql(u8, a.pick.asked.items, q) or q.len == 0) {
            a.pick.asked.clearRetainingCapacity();
            try a.pick.asked.appendSlice(a.gpa, q);
            a.pick.waiting = try intel.symbols(a, q);
        },
        else => {},
    }
    try filter(a);
    // The best match of what is in the order of the file.
    if (a.mode == .outline) nearest(a, q.len == 0);
    if (q.len > 0) try moved(a);
}

fn nearest(a: *App, by_place: bool) void {
    const d = a.doc() orelse return;
    const items = a.items.items;
    if (items.len == 0) return;
    const at = if (a.before_goto) |b| d.buf.lineOf(@min(b.sel.head, d.buf.len())) else 0;
    var best: usize = 0;
    for (items, 0..) |x, i| {
        if (by_place) {
            if (a.pick.list.items[x.index].line <= at) best = i;
        } else if (x.score > items[best].score) best = i;
    }
    a.item = best;
}

/// Another row was chosen.
pub fn moved(a: *App) !void {
    if (a.mode != .outline or a.item >= a.items.items.len) return;
    const d = a.doc() orelse return;
    const s = a.pick.list.items[a.items.items[a.item].index];
    const lo = place(d, s);
    d.select(.{ .anchor = lo, .head = @min(lo + s.len, d.buf.len()) });
    d.reveal = .center;
}
fn place(d: *Doc, s: Symbol) usize {
    const line = @min(s.line, d.buf.lineCount() - 1);
    const start = d.buf.lineStart(line);
    const end = d.lineEnd(line);
    if (!s.utf16) return @min(start + s.col, end);
    // Columns counted in 16-bit units.
    var units: usize = 0;
    var p = start;
    while (p < end and units < s.col) {
        const n = d.next(p);
        units += if (n - p == 4) 2 else 1;
        p = n;
    }
    return p;
}

/// The path of a row of files, inside the project.
fn fileAt(a: *App, i: usize) []const u8 {
    if (i >= from_history) {
        const p = a.pick.history.items[i - from_history];
        return files.relative(a.root, p) orelse p;
    }
    return a.walker.?.found.slice()[i];
}
fn inHistory(a: *App, rel: []const u8) bool {
    for (a.pick.history.items[0..@min(a.pick.history.items.len, 20)]) |p| if (files.relative(a.root, p)) |r| if (std.mem.eql(u8, r, rel)) return true;
    return false;
}

pub fn filter(a: *App) !void {
    a.items.clearRetainingCapacity();
    const q = a.pick_in.buf.items;
    const gpa = a.gpa;
    switch (a.mode) {
        .goto => {},
        .grep => {
            a.seen = if (a.grep) |g| g.found.slice().len else 0;
            for (0..a.seen) |i| try a.items.append(gpa, .{ .index = i, .score = 0 });
            return;
        },
        .projects => for (a.places.items, 0..) |p, i| {
            const typed_path = q.len > 0 and (q[0] == '/' or q[0] == '~');
            // Later ones are only neighbours, so they come after equals.
            const s = if (typed_path) @as(i32, 0) else files.fuzzy(q, a.short(p)) orelse continue;
            try a.items.append(gpa, .{ .index = i, .score = if (i < a.recent) s + 1000 else s });
        },
        .branches => {
            var same = false;
            for (a.git.branches.items, 0..) |p, i| {
                if (std.mem.eql(u8, p, q)) same = true;
                if (files.fuzzy(q, p)) |s| try a.items.append(gpa, .{ .index = i, .score = s });
            }
            if (q.len > 0 and !same) try a.items.append(gpa, .{ .index = create, .score = -1000 });
        },
        .history, .stashes => {
            const n = if (a.mode == .history) a.git.history.len else a.git.stashes.len;
            for (0..n) |i| if (says(a, i, q)) try a.items.append(gpa, .{ .index = i, .score = 0 });
            a.item = @min(a.item, a.items.items.len -| 1);
            return; // the newest stay first
        },
        .places => for (a.intel.places.items, 0..) |p, i| {
            const s = files.fuzzy(q, a.print("{s} {s}", .{ p.text, p.path })) orelse continue;
            try a.items.append(gpa, .{ .index = i, .score = s });
        },
        .outline => {
            for (a.pick.list.items, 0..) |x, i| if (files.fuzzy(q, x.name)) |s| try a.items.append(gpa, .{ .index = i, .score = s });
            a.item = @min(a.item, a.items.items.len -| 1);
            return; // stays in the order of the file
        },
        .symbols => for (a.pick.list.items, 0..) |x, i| if (files.fuzzy(q, x.name)) |s| {
            // Whole names first, then what begins like it.
            const more: i32 = if (std.ascii.eqlIgnoreCase(q, x.name)) 60 else if (std.ascii.startsWithIgnoreCase(x.name, q)) 25 else 0;
            try a.items.append(gpa, .{ .index = i, .score = s + more });
        },
        .tabs => {
            for (a.p.tabs.items, 0..) |d, i| if (files.fuzzy(q, d.name())) |s| {
                const age: i32 = @intCast(@min(a.turn -| d.turn, 1 << 20));
                try a.items.append(gpa, .{ .index = i, .score = if (q.len == 0) -age else s });
            };
            sort(a);
        },
        .commands => {
            for (ui.commands, 0..) |c, i| if (files.fuzzy(q, name(c.cmd))) |s| {
                const late = std.mem.findScalar(Cmd, a.pick.used.items, c.cmd);
                try a.items.append(gpa, .{ .index = i, .score = if (late) |n| (if (q.len == 0) 1000 - @as(i32, @intCast(@min(n, 900))) else s + 4) else if (q.len == 0) 0 else s });
            };
            std.mem.sort(Item, a.items.items, {}, struct {
                fn less(_: void, x: Item, y: Item) bool {
                    if (x.score != y.score) return x.score > y.score;
                    return std.mem.lessThan(u8, name(ui.commands[x.index].cmd), name(ui.commands[y.index].cmd));
                }
            }.less);
            a.item = @min(a.item, a.items.items.len -| 1);
            return;
        },
        .files => {
            const list = a.walker.?.found.slice();
            a.seen = list.len;
            if (q.len == 0) for (a.pick.history.items, 0..) |p, i| {
                if (i == 20) break;
                if (files.relative(a.root, p) == null) continue;
                try a.items.append(gpa, .{ .index = from_history + i, .score = 0 });
            };
            const old = a.items.items.len;
            // The file on screen is first, but hardly the one that is wanted.
            if (a.pick.follow and q.len == 0 and old > 1) if (a.file()) |d| if (d.path != null and a.item == 0 and std.mem.eql(u8, d.path.?, a.pick.history.items[a.items.items[0].index - from_history])) {
                a.item = 1;
            };
            var exact = false;
            for (list, 0..) |p, i| {
                if (q.len == 0 and i >= 500) break;
                if (!a.pick.ignored and a.isIgnored(p)) continue;
                if (q.len == 0 and inHistory(a, p)) continue;
                if (std.mem.eql(u8, p, q)) exact = true;
                if (files.fuzzy(q, p)) |s| try a.items.append(gpa, .{ .index = i, .score = s });
            }
            sort(a);
            const wanted = std.mem.trim(u8, q, " ");
            if (wanted.len > 0 and !exact and wanted[wanted.len - 1] != '/' and a.walker.?.done.load(.acquire)) try a.items.append(gpa, .{ .index = create, .score = std.math.minInt(i32) });
            a.item = @min(a.item, a.items.items.len -| 1);
            return;
        },
    }
    if (q.len > 0) sort(a);
    a.item = @min(a.item, a.items.items.len -| 1);
}
/// Whether a commit or a stash has every word of the query. Ids have to begin
/// with it, as nearly any letters can be found somewhere in them.
fn says(a: *App, i: usize, q: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, q, ' ');
    while (it.next()) |w| {
        if (a.mode == .stashes) {
            if (std.ascii.findIgnoreCase(a.git.stashes[i].text, w) == null) return false;
            continue;
        }
        const c = a.git.history[i];
        if (std.ascii.findIgnoreCase(c.subject, w) == null and std.ascii.findIgnoreCase(c.name, w) == null and !std.ascii.startsWithIgnoreCase(c.id, w)) return false;
    }
    return true;
}
/// Its text, and who did it when.
fn commitRow(a: *App, i: usize) struct { []const u8, []const u8 } {
    var buf: [32]u8 = undefined;
    const now: i64 = @intCast(@divFloor(Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s));
    if (a.mode == .stashes) {
        const s = a.git.stashes[i];
        return .{ s.text, a.print("{s}", .{git.ago(&buf, s.time, now)}) };
    }
    const c = a.git.history[i];
    return .{ c.subject, a.print("{s}, {s}", .{ c.name, git.ago(&buf, c.time, now) }) };
}
fn sort(a: *App) void {
    std.mem.sort(Item, a.items.items, {}, struct {
        fn less(_: void, x: Item, y: Item) bool {
            return if (x.score != y.score) x.score > y.score else x.index < y.index;
        }
    }.less);
}

// ---- symbols ---------------------------------------------------------------

fn get(v: ?Value, field_name: []const u8) ?Value {
    const x = v orelse return null;
    return if (x == .object) x.object.get(field_name) else null;
}
fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}
fn num(v: ?Value) usize {
    const x = v orelse return 0;
    return if (x == .integer and x.integer > 0) @intCast(x.integer) else 0;
}

/// The names in a file or the project, from a language server.
pub fn answered(a: *App, r: ?Value, whole_project: bool, utf16: bool) !void {
    if (a.focus != .pick or a.mode != @as(Mode, if (whole_project) .symbols else .outline)) return;
    a.pick.waiting = false;
    a.pick.list = .empty;
    if (!whole_project) _ = a.pick.arena.reset(.retain_capacity);
    if (r) |v| if (v == .array) {
        if (whole_project) try spread(a, v.array.items, utf16) else {
            const d = a.doc() orelse return;
            try gather(a, d, v.array.items, 0, utf16);
            std.mem.sort(Symbol, a.pick.list.items, {}, struct {
                fn less(_: void, x: Symbol, y: Symbol) bool {
                    return if (x.line != y.line) x.line < y.line else x.col < y.col;
                }
            }.less);
        }
    };
    if (!whole_project and a.pick.list.items.len == 0) if (a.doc()) |d| try guess(a, d);
    const kept = a.item;
    try filter(a);
    if (!whole_project) {
        nearest(a, a.pick_in.buf.items.len == 0);
        a.pick.follow = true;
        if (a.pick_in.buf.items.len > 0) try moved(a);
    } else a.item = @min(kept, a.items.items.len -| 1);
}

fn spread(a: *App, list: []const Value, utf16: bool) !void {
    const al = a.pick.arena.allocator();
    for (list) |x| {
        if (a.pick.list.items.len >= 2000) return;
        const at = get(x, "location");
        const span = get(at, "range");
        const from = get(span, "start");
        const title = str(get(x, "name")) orelse continue;
        const path = (lsp.pathOf(al, str(get(at, "uri")) orelse continue) catch null) orelse continue;
        try a.pick.list.append(al, .{
            .name = try al.dupe(u8, title),
            .text = try al.dupe(u8, str(get(x, "containerName")) orelse ""),
            .path = path,
            .line = num(get(from, "line")),
            .col = num(get(from, "character")),
            .len = 0,
            .utf16 = utf16,
            .kind = @intCast(num(get(x, "kind"))),
        });
    }
}

fn gather(a: *App, d: *Doc, list: []const Value, depth: u16, utf16: bool) !void {
    const al = a.pick.arena.allocator();
    if (depth > 30) return;
    for (list) |x| {
        if (a.pick.list.items.len >= 20_000) return;
        const title = str(get(x, "name")) orelse continue;
        // Either with children, or a flat list with places.
        const span = get(x, "selectionRange") orelse get(get(x, "location"), "range") orelse continue;
        const from = get(span, "start");
        const to = get(span, "end");
        const line = num(get(from, "line"));
        const col = num(get(from, "character"));
        const same = num(get(to, "line")) == line;
        const kind = num(get(x, "kind"));
        // Values inside functions are not part of an outline.
        const text = try lineOf(a, d, line, title);
        try a.pick.list.append(al, .{ .name = text, .text = title, .line = line, .col = col, .len = if (same) num(get(to, "character")) -| col else 0, .depth = depth, .utf16 = utf16, .kind = @intCast(kind) });
        const inside = get(x, "children") orelse continue;
        if (inside == .array and kind != 12 and kind != 6 and kind != 9) try gather(a, d, inside.array.items, depth + 1, utf16);
    }
}

/// The line of a name up to it, like `pub fn main`.
fn lineOf(a: *App, d: *Doc, line: usize, title: []const u8) ![]const u8 {
    const al = a.pick.arena.allocator();
    var buf: [300]u8 = undefined;
    if (line >= d.buf.lineCount()) return al.dupe(u8, title);
    const t = std.mem.trim(u8, d.buf.read(d.buf.lineStart(line), &buf), " \t");
    const row = t[0 .. std.mem.findAny(u8, t, "\r\n") orelse t.len];
    const at = std.mem.find(u8, row, title) orelse return al.dupe(u8, title);
    // Only words in front of it, such as `static const`.
    for (row[0..at]) |c| if (!(std.ascii.isAlphanumeric(c) or c == ' ' or c == '_' or c == '*' or c == '#' or c == '.')) return al.dupe(u8, title);
    return al.dupe(u8, row[0 .. at + title.len]);
}

/// Without a language server: headings, and lines that look like they
/// declare something.
fn guess(a: *App, d: *Doc) !void {
    const al = a.pick.arena.allocator();
    if (d.buf.len() > 4 << 20) return;
    const s = d.buf.read(0, try al.alloc(u8, d.buf.len()));
    const markdown = std.mem.eql(u8, d.lang.name, "Markdown");
    var re = Regex.compile(a.gpa, if (markdown)
        "^(#{1,6}) +(.+)$"
    else
        "^([ \\t]*)(?:(?:pub(?:\\([a-z]+\\))?|export|default|public|private|protected|internal|static|final|abstract|async|inline|extern|unsafe|declare|local) +)*(?:fn|func|function\\*?|fun|def|class|struct|enum|trait|impl|union|interface|type|module|mod|namespace|record|object) +([\\w$.]+)", false) catch return;
    defer re.deinit(a.gpa);
    var room: Regex.Room = .{};
    defer room.deinit(a.gpa);
    var line: usize = 0;
    var fence = false;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |raw| : (line += 1) {
        const row = std.mem.trimEnd(u8, raw, "\r");
        if (markdown and std.mem.startsWith(u8, row, "```")) fence = !fence;
        if (fence or row.len > 500) continue;
        var g: Regex.Groups = undefined;
        const m = try re.find(a.gpa, &room, row, 0, true, &g) orelse continue;
        const lead = row[g[1][0]..g[1][1]];
        const title = row[g[2][0]..g[2][1]];
        var deep: usize = 0;
        if (markdown) deep = lead.len - 1 else for (lead) |c| {
            deep += if (c == '\t') d.indent else 1;
        }
        try a.pick.list.append(al, .{ .name = std.mem.trim(u8, row[0..m.end], " \t"), .text = title, .line = line, .col = g[2][0], .len = title.len, .depth = @intCast(@min(if (markdown) deep else deep / @max(d.indent, 1), 20)), .kind = if (markdown) 15 else 12 });
    }
}

// ---- choosing --------------------------------------------------------------

pub fn choose(a: *App) !void {
    const q = a.pick_in.buf.items;
    if (a.mode == .goto) {
        a.focus = .code;
        a.before_goto = null;
        var it = std.mem.splitScalar(u8, q, ':');
        const line = std.fmt.parseInt(usize, std.mem.trim(u8, it.next().?, " ,"), 10) catch return;
        const col = std.fmt.parseInt(usize, it.next() orelse "1", 10) catch 1;
        const d = a.doc() orelse return;
        a.jump(d, line -| 1, 0, 0);
        if (a.goto_line == null and col > 1) d.select(.at(d.posAt(@min(line -| 1, d.buf.lineCount() - 1), col - 1)));
        d.reveal = .center;
        return;
    }
    if (a.item >= a.items.items.len) return;
    const i = a.items.items[a.item].index;
    a.focus = .code;
    closed(a);
    switch (a.mode) {
        .goto => {},
        .projects => try a.openProject(a.places.items[i]),
        .commands => {
            const c = ui.commands[i].cmd;
            if (std.mem.findScalar(Cmd, a.pick.used.items, c)) |k| _ = a.pick.used.orderedRemove(k);
            try a.pick.used.insert(a.gpa, 0, c);
            try a.command(c);
        },
        .branches => if (i != create) try changes.switchTo(a, a.git.branches.items[i], false) else try changes.switchTo(a, q, true),
        .history => if (i < a.git.history.len) try changes.openPast(a, a.git.history[i]),
        .stashes => if (i < a.git.stashes.len) try changes.useStash(a, a.git.stashes[i], .take),
        .places => try intel.visit(a, a.intel.places.items[i]),
        .outline => {
            const s = a.pick.list.items[i];
            const d = a.doc() orelse return;
            a.before_goto = null;
            d.select(.at(place(d, s)));
            d.reveal = .center;
        },
        .symbols => {
            const s = a.pick.list.items[i];
            try intel.visit(a, .{ .path = s.path, .line = s.line, .col = s.col, .len = s.len, .text = s.name, .utf16 = s.utf16 });
        },
        .tabs => if (i < a.p.tabs.items.len) try a.show(i),
        .files => {
            const p = try std.fs.path.join(a.gpa, &.{ a.root, if (i == create) std.mem.trim(u8, q, " ") else fileAt(a, i) });
            defer a.gpa.free(p);
            // One that is only being made is there to stay.
            if (i == create) try a.openPath(p) else try a.glanceAt(p);
        },
        .grep => {
            const m = a.grep.?.found.slice()[i];
            const p = try std.fs.path.join(a.gpa, &.{ a.root, m.path });
            defer a.gpa.free(p);
            try a.glanceAt(p);
            if (a.doc()) |d| {
                // The file can be another one by now.
                const want = m.text[m.mark..@min(m.mark + m.len, m.text.len)];
                const now = if (m.line < d.buf.lineCount()) d.buf.read(d.buf.lineStart(m.line) + m.col, try a.frame.allocator().alloc(u8, want.len)) else "";
                a.jump(d, m.line, m.col, if (std.mem.startsWith(u8, now, std.mem.trimEnd(u8, want, "\r\n")) or d.buf.indexing()) m.len else 0);
            }
        },
    }
}

/// Keys other than those for the text and the list. True when used.
pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    const s = &a.pick;
    if (code == key.escape and s.menu) {
        s.menu = false;
        return true;
    }
    if (a.mode == .tabs and (code == key.tab and mods.ctrl or a.lookup(code, mods) == .tab_switcher)) {
        const n = a.items.items.len;
        if (n > 0) a.item = if (mods.shift) (a.item + n - 1) % n else (a.item + 1) % n;
        s.follow = true;
        return true;
    }
    if (a.mode == .grep and mods.alt and !mods.ctrl and (code == 'c' or code == 'w' or code == 'r')) {
        try toggle(a, if (code == 'c') .case else if (code == 'w') .word else .regex);
        return true;
    }
    const x: Do = switch (a.mode) {
        .commands => if (code == key.enter and (mods.ctrl or mods.alt)) .keybinding else return false,
        .files => if (code == 'p' and mods.alt) .preview else if (code == 'a' and (mods.alt or (mods.ctrl and mods.shift))) .menu else if (code == 'i' and (mods.alt or mods.ctrl)) .ignored else if (code == '\\' and mods.ctrl) .split_right else if (s.menu and mods.none()) switch (code) {
            key.left => .split_left,
            key.right => .split_right,
            key.up => .split_up,
            key.down => .split_down,
            else => return false,
        } else return false,
        .stashes => if (code == key.enter and (mods.ctrl or mods.alt)) .keep else if (code == 'p' and mods.alt) .view else if (code == key.delete and mods.shift) .remove else return false,
        .projects => if (code == 'k' and mods.ctrl) .menu else if (code == key.enter and (mods.ctrl or mods.alt)) .new_window else if (code == key.delete and mods.shift) .remove else return false,
        else => return false,
    };
    try act(a, .{ .do = x });
    return true;
}
/// How to search in all files.
pub fn toggle(a: *App, x: search.Act) !void {
    const f = &a.finder;
    switch (x) {
        .case => f.exact = f.ignores(a.pick_in.buf.items),
        .word => f.word = !f.word,
        .regex => f.regex = !f.regex,
        else => {},
    }
    try query(a);
}

pub fn act(a: *App, x: Act) anyerror!void {
    const s = &a.pick;
    if (x.at) |i| a.item = i;
    const was_open = s.menu;
    if (x.do != .nothing) s.menu = false;
    switch (x.do) {
        .nothing => {},
        .menu => s.menu = !was_open,
        .ignored => {
            s.ignored = !s.ignored;
            try query(a);
        },
        .preview => s.preview = !s.preview,
        .run, .open => try choose(a),
        .keybinding => {
            if (a.item >= a.items.items.len) return;
            const c = ui.commands[a.items.items[a.item].index].cmd;
            closed(a);
            a.focus = .code;
            try panel.changeKey(a, c);
        },
        .split_left, .split_right, .split_up, .split_down => {
            if (a.item >= a.items.items.len) return;
            const v = try panes.split(a, a.p, switch (x.do) {
                .split_left => .left,
                .split_right => .right,
                .split_up => .up,
                else => .down,
            }) orelse return panes.tooMany(a);
            closed(a);
            try a.enter(v);
            try choose(a);
        },
        .keep, .view => {
            if (a.item >= a.items.items.len) return;
            const i = a.items.items[a.item].index;
            closed(a);
            a.focus = .code;
            if (i < a.git.stashes.len) try changes.useStash(a, a.git.stashes[i], if (x.do == .keep) .keep else .view);
        },
        .remove => {
            if (a.item >= a.items.items.len) return;
            const i = a.items.items[a.item].index;
            if (a.mode == .stashes) {
                closed(a);
                if (i < a.git.stashes.len) try changes.useStash(a, a.git.stashes[i], .drop);
                return;
            }
            if (i >= a.recent) return;
            const file = a.projectsPath() orelse return;
            defer a.gpa.free(file);
            try projects.forget(a.gpa, a.io, file, a.places.items[i]);
            const kept = a.item;
            try query(a);
            a.item = @min(kept, a.items.items.len -| 1);
        },
        .new_window => {
            if (a.item >= a.items.items.len) return;
            const p = a.places.items[a.items.items[a.item].index];
            a.newWindow(p) catch |e| return a.say(true, "Cannot open another window: {s}", .{@errorName(e)});
            closed(a);
            a.focus = .code;
        },
    }
}

// ---- names of commands -----------------------------------------------------

/// Named by what they belong to, as in Zed: `editor: undo`.
pub fn name(c: Cmd) []const u8 {
    return switch (c) {
        inline else => |x| comptime blk: {
            @setEvalBranchQuota(100_000);
            const title = for (ui.commands) |e| {
                if (e.cmd == x) break e.title;
            } else "";
            const group = switch (x) {
                .zeta_login, .zeta_logout, .zeta_account, .zeta_refresh, .zeta_privacy => "client",
                .zeta_menu, .zeta_buffer, .zeta_show, .zeta_clear, .zeta_provider, .zeta_accept, .zeta_word, .zeta_line, .zeta_mode, .zeta_all, .zeta_language, .zeta_dismiss => "zeta",
                .projects => "projects",
                .settings, .themes, .settings_file, .quit => "editz",
                .open, .new, .save, .save_as, .save_all, .sidebar, .side_flip, .bigger, .smaller, .normal_size => "workspace",
                .close, .reopen, .next_tab, .prev_tab, .split_right, .split_down, .split_left, .split_up, .view_left, .view_right, .view_up, .view_down, .view_next, .tab_switcher => "pane",
                .find, .replace, .find_next, .find_prev => "buffer search",
                .grep => "project search",
                .goto => "go to line",
                .outline => "outline",
                .symbols => "project symbols",
                .commands => "command palette",
                .focus_tree, .new_here, .folder_here, .fold_all, .undo_move => "project panel",
                .servers, .server_log, .restart_servers => "language server",
                .problems => "diagnostics",
                .run_file, .run_project, .run_again, .run_stop, .run_panel => "task",
                .git_panel, .changes, .next_change, .prev_change, .undo_change, .file_history, .stash, .stashes, .amend, .blame, .commit, .stage_all, .unstage_all, .branches, .fetch, .pull, .push => "git",
                .note_run, .note_run_next, .note_run_all, .note_interrupt, .note_restart, .note_add_code, .note_add_text, .note_kind, .note_up, .note_down, .note_delete, .note_clear => "notebook",
                else => "editor",
            };
            const rest = if (std.mem.startsWith(u8, title, "Notebook: ")) title["Notebook: ".len..] else title;
            var out: [rest.len]u8 = rest[0..rest.len].*;
            out[0] = std.ascii.toLower(out[0]);
            const text = out;
            break :blk group ++ ": " ++ &text;
        },
    };
}
/// `Ctrl-K Ctrl-0` instead of `Ctrl+K Ctrl+0`.
fn dashed(a: *App, s: []const u8) []const u8 {
    const out = a.frame.allocator().dupe(u8, s) catch return s;
    for (out, 0..) |*c, i| if (c.* == '+' and i > 0 and i + 1 < out.len and out[i - 1] != ' ' and out[i - 1] != '+') {
        c.* = '-';
    };
    return out;
}

// ---- drawing ---------------------------------------------------------------

const Look = struct {
    a: *App,
    g: *gui.Gui,
    u: f32,
    size: f32,
    small: f32,
    pop: Color,
    fg: Color,
    muted: Color,
    accent: Color,
    line: Color,
    on: Color,

    fn text(l: *const Look, size: f32, r: Rect, al: gui.Align, color: Color, s: []const u8) f32 {
        return l.g.text(l.a, .ui, size, r, al, color, s);
    }
    /// Text with the letters that were typed in another colour.
    fn marked(l: *const Look, face: gui.FaceName, size: f32, r: Rect, color: Color, s: []const u8, q: []const u8) f32 {
        const on = files.marks(l.a.frame.allocator(), q, s);
        const full = l.g.width(face, size, s);
        if (on.len == 0 or full > r.w) return l.g.text(l.a, face, size, r, .left, color, s);
        var i: usize = 0;
        while (i < s.len) {
            var e = i + 1;
            while (e < s.len and (on[e] == on[i] or s[e] & 0xc0 == 0x80)) e += 1;
            const x = l.g.width(face, size, s[0..i]);
            _ = l.g.text(l.a, face, size, .{ .x = r.x + x, .y = r.y, .w = r.w - x + 1, .h = r.h }, .left, if (on[i]) l.accent else color, s[i..e]);
            i = e;
        }
        return full;
    }
    fn over(l: *const Look, x: Act) bool {
        return l.a.hovered(.{ .pick = x });
    }
    fn button(l: *const Look, r: Rect, sym: gui.Sym, x: Act, on: bool) void {
        const hot = l.over(x);
        if (on or hot) l.g.shape(r, 4 * l.u, l.pop.mix(l.fg, if (on) 0.16 else 0.1));
        l.g.sym(l.a, sym, r, 14 * l.u, if (on) l.accent else if (hot) l.fg else l.pop.mix(l.fg, 0.8));
        l.g.hit(r, .{ .pick = x });
    }
};

fn wide(m: Mode) f32 {
    return switch (m) {
        .files, .branches => 544,
        .commands, .outline, .symbols => 608,
        .projects => 672,
        .goto => 384,
        .tabs => 448,
        .grep, .places => 860,
        .history, .stashes => 720,
    };
}
fn hint(a: *App) []const u8 {
    return switch (a.mode) {
        .files => "Search project files…",
        .commands => "Execute a command…",
        .grep => "Search all files…",
        .goto => if (a.doc()) |d| a.print("{d}:{d}", .{ d.buf.lineOf(@min(d.main().head, d.buf.len())) + 1, d.colOf(d.main().head) + 1 }) else "",
        .projects => "Search projects…",
        .places => a.print("Search {s}…", .{std.ascii.allocLowerString(a.frame.allocator(), a.intel.title) catch ""}),
        .branches => "Select branch or type a new name…",
        .history => a.print("Search commits that changed {s}…", .{std.fs.path.basename(a.changes.history_of)}),
        .stashes => "Search stashes…",
        .outline => "Search buffer symbols…",
        .symbols => "Search project symbols…",
        .tabs => "Search open tabs…",
    };
}
fn nothing(a: *App) []const u8 {
    return switch (a.mode) {
        .grep => if (a.finder.q.wrong != null and a.finder.regex) a.finder.q.wrong.? else if (a.pick_in.buf.items.len < 2) "Type at least two characters" else if (a.grep != null and !a.grep.?.done.load(.acquire)) "Searching…" else "No matches",
        .files => if (!a.walker.?.done.load(.acquire)) "Looking for files…" else "No matches",
        .outline, .symbols => if (a.pick.waiting) "Asking the language server…" else if (a.mode == .symbols and a.pick_in.buf.items.len == 0) "Type a name" else "No matches",
        .history => if (a.pick.waiting) "Asking git…" else if (a.git.history.len == 0) "This file has not been committed yet" else "No matches",
        .stashes => if (a.pick.waiting) "Asking git…" else if (a.git.stashes.len == 0) "Nothing is stashed" else "No matches",
        else => "No matches",
    };
}

/// Sections of the projects.
fn sectionAt(a: *App, i: usize) ?[]const u8 {
    if (a.mode != .projects or a.pick_in.buf.items.len > 0 and (a.pick_in.buf.items[0] == '/' or a.pick_in.buf.items[0] == '~')) return null;
    const old = a.items.items[i].index < a.recent;
    if (i > 0 and (a.items.items[i - 1].index < a.recent) == old) return null;
    return if (old) "Recent Projects" else "Nearby Folders";
}

pub fn draw(a: *App, cols: i32, rows: i32) void {
    if (!a.g.ready(a)) return plain(a, cols, rows);
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    // The colour of the editor itself, as Zed has it.
    const lit = f.bg.mix(f.fg, if (f.dark) 0.19 else 0.12).mix(f.accent, 0.04);
    const l: Look = .{ .a = a, .g = &a.g, .u = u, .size = size * 0.93, .small = size * 0.8, .pop = f.bg, .fg = f.fg.mix(if (f.dark) .hex(0xffffff) else .hex(0), 0.35), .muted = f.bg.mix(f.fg, 0.68), .accent = f.accent, .line = f.border, .on = lit };
    const g = l.g;
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const show = a.mode == .files and a.pick.preview and W > 1000 * u;
    const w = @round(@min(W - 2 * a.t.cw, wide(a.mode) * u + if (show) 420 * u else 0));
    const list_w = if (show) wide(a.mode) * u else w;
    const top = @round(@min(80 * u, H / 10));
    const head_h = @round(37 * u);
    const foot_h: f32 = switch (a.mode) {
        .commands, .files, .projects, .goto, .stashes => @round(35 * u),
        else => 0,
    };
    // Heights of all rows, to know what is in view.
    const n = a.items.items.len;
    const row_h = @round(u * @as(f32, switch (a.mode) {
        .commands => 33,
        .projects, .symbols => 46,
        else => 31,
    }));
    const sect_h = @round(26 * u);
    const pad = @round(4 * u);
    var total: f32 = 2 * pad;
    var at_y: f32 = pad;
    if (a.mode != .goto) for (0..n) |i| {
        const extra = if (sectionAt(a, i) != null) sect_h else 0;
        if (i == a.item) at_y = total - pad + extra;
        total += row_h + extra;
    };
    if (a.mode == .projects and a.pick_in.buf.items.len == 0) {
        total += sect_h + row_h;
        at_y += sect_h + row_h;
    }
    const none = n == 0;
    if (none and a.mode != .goto) total = @max(total, row_h + 2 * pad) else if (a.mode == .goto) total = 0;
    const most = @min(384 * u, H - top - head_h - foot_h - a.t.ch);
    const list_h = @round(if (show) most else @min(total, most));
    const win: Rect = .{ .x = @round((W - w) / 2), .y = top, .w = w, .h = head_h + list_h + foot_h };
    g.surfaceOf(a, win, 8 * u, f.bg);
    g.hit(win, .{ .pick = .{ .do = .nothing } });

    // What is typed.
    const head: Rect = .{ .x = win.x, .y = win.y, .w = w, .h = head_h };
    var end = head.right() - 10 * u;
    const b = 22 * u;
    if (a.mode == .files) {
        const r: Rect = .{ .x = end - b, .y = head.y + (head_h - b) / 2, .w = b, .h = b };
        l.button(r, .file_ignored, .{ .do = .ignored }, a.pick.ignored);
        end = r.x - 6 * u;
    }
    if (a.mode == .grep) {
        const f2 = &a.finder;
        end -= 3 * b;
        for ([_]struct { search.Act, []const u8, bool }{ .{ .case, "Aa", f2.exact orelse !f2.ignores(a.pick_in.buf.items) }, .{ .word, "wd", f2.word }, .{ .regex, ".*", f2.regex } }, 0..) |t, i| {
            const r: Rect = .{ .x = end + @as(f32, @floatFromInt(i)) * b, .y = head.y + (head_h - b) / 2, .w = b, .h = b };
            const hot = a.hovered(.{ .find = t[0] });
            if (t[2] or hot) g.shape(r.inset(0.5), 4 * u, l.pop.mix(l.fg, if (t[2]) 0.16 else 0.1));
            const ink = if (t[2]) l.accent else l.muted;
            const tw = g.width(.bold, l.small, t[1]);
            _ = g.text(a, .bold, l.small, .{ .x = r.x - 4, .y = r.y, .w = r.w + 8, .h = r.h }, .center, ink, t[1]);
            if (t[0] == .word) g.shape(.{ .x = @round(r.x + (r.w - tw) / 2), .y = @round(r.y + r.h * 0.8), .w = @round(tw), .h = @max(@round(1.2 * u), 1) }, 0, ink);
            g.hit(r, .{ .find = t[0] });
        }
        const more = counts(a);
        const cw = g.width(.ui, l.small, more);
        end -= 8 * u;
        if (more.len > 0) _ = l.text(l.small, .{ .x = end - cw, .y = head.y, .w = cw + 1, .h = head_h }, .right, l.muted, more);
        end -= cw + 8 * u;
    }
    search.input(a, .ui, l.size, .{ .x = head.x + 11 * u, .y = head.y, .w = end - head.x - 12 * u, .h = head_h }, &a.pick_in, true, hint(a), l.fg);
    if (list_h > 0 or foot_h > 0) g.shape(.{ .x = win.x + 1, .y = head.bottom() - 1, .w = w - 2, .h = 1 }, 0, l.line);

    // The list.
    const view: Rect = .{ .x = win.x, .y = head.bottom(), .w = list_w, .h = list_h };
    const s = &a.pick;
    if (s.follow) {
        if (at_y - pad < s.y) s.y = if (a.item == 0) 0 else at_y - pad;
        if (at_y + row_h + pad > s.y + list_h) s.y = at_y + row_h + pad - list_h;
        s.follow = false;
    }
    s.y = std.math.clamp(s.y, 0, @max(total - list_h, 0));
    g.clip = .{ .x = view.x + 1, .y = view.y, .w = view.w - 2, .h = view.h };
    var y = view.y + pad - s.y;
    if (a.mode == .projects and a.pick_in.buf.items.len == 0) {
        _ = l.text(l.small, .{ .x = view.x + 12 * u, .y = y, .w = view.w, .h = sect_h }, .left, l.muted, "This Window");
        y += sect_h;
        project(&l, .{ .x = view.x + 4 * u, .y = y, .w = view.w - 8 * u, .h = row_h }, a.root, null, false);
        y += row_h;
        g.shape(.{ .x = view.x, .y = @round(y + pad / 2), .w = view.w, .h = 1 }, 0, l.line);
    }
    for (a.items.items, 0..) |it, i| {
        if (y > view.bottom()) break;
        if (sectionAt(a, i)) |t| {
            if (i > 0) g.shape(.{ .x = view.x, .y = @round(y + pad / 2), .w = view.w, .h = 1 }, 0, l.line);
            _ = l.text(l.small, .{ .x = view.x + 12 * u, .y = y + 2 * u, .w = view.w, .h = sect_h - 2 * u }, .left, l.muted, t);
            y += sect_h;
        }
        defer y += row_h;
        if (y + row_h < view.y) continue;
        const r: Rect = .{ .x = view.x + 4 * u, .y = y, .w = view.w - 8 * u, .h = row_h };
        const on = i == a.item;
        if (on) g.shape(r, 4 * u, l.on);
        g.hit(r, .{ .item = i });
        drawRow(&l, r, it.index, i, on);
    }
    if (none and a.mode != .goto) _ = l.text(l.size, .{ .x = view.x + 11 * u, .y = view.y + pad, .w = view.w - 20 * u, .h = row_h }, .left, l.muted, nothing(a));
    g.clip = gui.everywhere;
    if (total > list_h) {
        const track: Rect = .{ .x = view.right() - 7 * u, .y = view.y + 3 * u, .w = 5 * u, .h = view.h - 6 * u };
        const th = @max(track.h * list_h / total, 24 * u);
        g.shape(.{ .x = track.x, .y = track.y + (track.h - th) * s.y / (total - list_h), .w = track.w, .h = th }, track.w / 2, l.pop.mix(l.fg, 0.24));
    }
    if (show) preview(&l, .{ .x = view.right(), .y = view.y, .w = win.right() - view.right(), .h = list_h });
    if (foot_h > 0) footer(&l, .{ .x = win.x, .y = win.bottom() - foot_h, .w = w, .h = foot_h }, win);
}

fn counts(a: *App) []const u8 {
    if (a.mode != .grep) return "";
    const n = a.items.items.len;
    if (n == 0) return "";
    const large = if (a.grep) |x| x.large.load(.monotonic) else 0;
    const skipped = if (large > 0) a.print("{d} file{s} over 16 MB not searched   ", .{ large, if (large == 1) "" else "s" }) else "";
    return if (n == 5000) a.print("{s}first 5000", .{skipped}) else a.print("{s}{d}", .{ skipped, n });
}

fn drawRow(l: *const Look, r: Rect, index: usize, i: usize, on: bool) void {
    const a = l.a;
    const u = l.u;
    const q = a.pick_in.buf.items;
    const in: Rect = .{ .x = r.x + 6 * u, .y = r.y, .w = r.w - 14 * u, .h = r.h };
    switch (a.mode) {
        .goto => {},
        .commands => {
            const c = ui.commands[index].cmd;
            const s = dashed(a, a.keyName(c));
            const kw = l.g.width(.ui, l.size, s);
            _ = l.text(l.size, in, .right, l.muted, s);
            _ = l.marked(.ui, l.size, .{ .x = in.x, .y = in.y, .w = in.w - kw - 10 * u, .h = in.h }, l.fg, name(c), q);
        },
        .files => {
            const n = 16 * u;
            const icon: Rect = .{ .x = in.x, .y = in.y, .w = n, .h = in.h };
            if (index == create) {
                l.g.sym(a, .plus, icon, 14 * u, l.muted);
                _ = l.text(l.size, .{ .x = in.x + n + 5 * u, .y = in.y, .w = in.w - n, .h = in.h }, .left, l.fg, a.print("Create File: {s}", .{std.mem.trim(u8, q, " ")}));
                return;
            }
            const p = fileAt(a, index);
            fileRow(l, in, p, q);
            if (index >= from_history or inHistory(a, p)) l.g.sym(a, .history, .{ .x = in.right() - 14 * u, .y = in.y, .w = 14 * u, .h = in.h }, 13 * u, l.muted);
        },
        .tabs => if (index < a.p.tabs.items.len) {
            const d = a.p.tabs.items[index];
            const p = if (d.path) |x| files.relative(a.root, x) orelse a.short(x) else d.name();
            fileRow(l, in, p, q);
            if (d.dirty()) l.g.shape(.{ .x = in.right() - 9 * u, .y = in.y + in.h / 2 - 3.5 * u, .w = 7 * u, .h = 7 * u }, 3.5 * u, l.accent);
        },
        .projects => project(l, r, a.places.items[index], i, on),
        .branches => {
            const list = a.git.branches.items;
            const icon: Rect = .{ .x = in.x, .y = in.y, .w = 16 * u, .h = in.h };
            const t: Rect = .{ .x = in.x + 21 * u, .y = in.y, .w = in.w - 21 * u, .h = in.h };
            if (index == create) {
                l.g.sym(a, .plus, icon, 14 * u, l.muted);
                _ = l.text(l.size, t, .left, l.fg, a.print("Create Branch: “{s}”", .{q}));
                return;
            }
            const here = std.mem.eql(u8, list[index], a.git.branch);
            l.g.sym(a, if (here) .check else .branch, icon, 14 * u, if (here) l.accent else l.muted);
            _ = l.marked(.ui, l.size, t, l.fg, list[index], q);
        },
        .history, .stashes => {
            const t = commitRow(a, index);
            const ww = @min(l.g.width(.ui, l.small, t[1]), in.w / 2);
            _ = l.text(l.small, .{ .x = in.right() - ww, .y = in.y, .w = ww + 1, .h = in.h }, .right, l.muted, t[1]);
            l.g.sym(a, .file_git, .{ .x = in.x, .y = in.y, .w = 16 * u, .h = in.h }, 14 * u, l.muted);
            _ = l.marked(.ui, l.size, .{ .x = in.x + 21 * u, .y = in.y, .w = in.w - ww - 31 * u, .h = in.h }, l.fg, t[0], q);
        },
        .outline => {
            const x = a.pick.list.items[index];
            const dx = @as(f32, @floatFromInt(x.depth)) * 16 * u;
            drawCode(l, .{ .x = in.x + dx, .y = in.y, .w = in.w - dx, .h = in.h }, x.name, if (a.doc()) |d| d.lang else &syntax.Lang.plain, q);
        },
        .symbols => {
            const x = a.pick.list.items[index];
            const half = @round(r.h / 2);
            const tw = l.marked(.code, l.size, .{ .x = in.x, .y = r.y + 3 * u, .w = in.w, .h = half - 1 * u }, kindColor(a, x.kind), x.name, q);
            if (x.text.len > 0) _ = l.text(l.small, .{ .x = in.x + tw + 8 * u, .y = r.y + 3 * u, .w = in.w - tw - 8 * u, .h = half - 1 * u }, .left, l.muted, x.text);
            _ = l.text(l.small, .{ .x = in.x, .y = r.y + half, .w = in.w, .h = half - 4 * u }, .left, l.muted, a.print("{s}:{d}", .{ files.relative(a.root, x.path) orelse a.short(x.path), x.line + 1 }));
        },
        .places => {
            const m = a.intel.places.items[index];
            const where = a.print("{s}:{d}", .{ files.relative(a.root, m.path) orelse a.short(m.path), m.line + 1 });
            const ww = @min(l.g.width(.ui, l.small, where), in.w / 2);
            _ = l.text(l.small, .{ .x = in.right() - ww, .y = in.y, .w = ww + 1, .h = in.h }, .right, l.muted, where);
            var x = in.x;
            if (m.level > 0) {
                l.g.sym(a, if (m.level == 1) .failure else if (m.level == 2) .warning else .info, .{ .x = x, .y = in.y, .w = 16 * u, .h = in.h }, 14 * u, intel.levelColor(a, m.level));
                x += 21 * u;
                _ = l.text(l.size, .{ .x = x, .y = in.y, .w = in.right() - x - ww - 10 * u, .h = in.h }, .left, l.fg, m.text);
            } else drawCode(l, .{ .x = x, .y = in.y, .w = in.right() - x - ww - 10 * u, .h = in.h }, m.text, syntax.detect(m.path, ""), "");
        },
        .grep => {
            const m = a.grep.?.found.slice()[index];
            const where = a.print("{s}:{d}", .{ m.path, m.line + 1 });
            const ww = @min(l.g.width(.ui, l.small, where), in.w / 2);
            _ = l.text(l.small, .{ .x = in.right() - ww, .y = in.y, .w = ww + 1, .h = in.h }, .right, l.muted, where);
            const t: Rect = .{ .x = in.x, .y = in.y, .w = in.w - ww - 10 * u, .h = in.h };
            const to = @min(m.mark + m.len, m.text.len);
            const x0 = l.g.width(.code, l.size, m.text[0..m.mark]);
            const x1 = @min(l.g.width(.code, l.size, m.text[0..to]), t.w);
            if (x0 < t.w) l.g.shape(.{ .x = t.x + x0 - 1, .y = t.y + 5 * u, .w = x1 - x0 + 2, .h = t.h - 10 * u }, 2 * u, a.th.match);
            drawCode(l, t, m.text, syntax.detect(m.path, ""), "");
        },
    }
}

fn fileRow(l: *const Look, in: Rect, p: []const u8, q: []const u8) void {
    const a = l.a;
    const u = l.u;
    const base = std.fs.path.basename(p);
    var x = in.x;
    if (a.showIcons()) {
        const n: usize = @intFromFloat(@round(16 * u));
        const at: Rect = .{ .x = x, .y = in.y, .w = 16 * u, .h = in.h };
        if (l.g.fileIcon(a, base, null, n)) |c| l.g.picture(c, at.x, at.y + (at.h - 16 * u) / 2) else {
            const kind = App.symbolOf(base);
            l.g.sym(a, kind[0], at, 14 * u, .hex(kind[1]));
        }
        x += 21 * u;
    }
    const room = in.right() - x - 20 * u;
    // Letters typed for the folder are marked there.
    const in_name = files.fuzzyIn(q, base);
    const n = l.marked(.ui, l.size, .{ .x = x, .y = in.y, .w = room, .h = in.h }, l.fg, base, if (in_name) q else "");
    x += n + 6 * u;
    if (std.fs.path.dirname(p)) |dir| if (in.right() - x > 40 * u) {
        _ = l.marked(.ui, l.small, .{ .x = x, .y = in.y + u, .w = in.right() - x - 20 * u, .h = in.h }, l.muted, a.print("{s}/", .{dir}), if (in_name) "" else q);
    };
}

fn kindColor(a: *App, kind: i64) Color {
    const k: syntax.Kind = switch (kind) {
        5, 10, 11, 23, 26 => .type,
        6, 9, 12 => .func,
        14, 22 => .constant,
        else => .text,
    };
    return a.th.kinds[@backingInt(k)];
}

/// A line of code in the colours of its language.
fn drawCode(l: *const Look, r: Rect, s: []const u8, lang: *const syntax.Lang, q: []const u8) void {
    var kinds: [400]syntax.Kind = undefined;
    const t = s[0..@min(s.len, kinds.len)];
    _ = syntax.line(lang, .{}, t, &kinds);
    const on = files.marks(l.a.frame.allocator(), q, t);
    var i: usize = 0;
    var x: f32 = 0;
    while (i < t.len and x < r.w) {
        var e = i + 1;
        while (e < t.len and (t[e] & 0xc0 == 0x80 or (kinds[e] == kinds[i] and (on.len == 0 or on[e] == on[i])))) e += 1;
        const style = l.a.codeStyle(kinds[i]);
        const w = l.g.width(.code, l.size, t[i..e]);
        _ = l.g.text(l.a, if (style.italic) .italic else .code, l.size, .{ .x = r.x + x, .y = r.y, .w = r.w - x, .h = r.h }, .left, if (on.len > 0 and on[i]) l.accent else l.a.th.kinds[@backingInt(kinds[i])], t[i..e]);
        x += w;
        i = e;
    }
}

/// The branch that a folder is on, from its files alone.
fn branchOf(a: *App, path: []const u8) []const u8 {
    const al = a.pick.arena.allocator();
    if (a.pick.branches.get(path)) |b| return b;
    const file = std.fs.path.join(al, &.{ path, ".git/HEAD" }) catch return "";
    const s = Io.Dir.cwd().readFileAlloc(a.io, file, al, .limited(4096)) catch "";
    const t = std.mem.trim(u8, s, " \r\n");
    const b = if (std.mem.startsWith(u8, t, "ref: refs/heads/")) t[16..] else t[0..@min(t.len, 7)];
    a.pick.branches.put(al, al.dupe(u8, path) catch return b, b) catch {};
    return b;
}

fn project(l: *const Look, r: Rect, path: []const u8, i: ?usize, on: bool) void {
    const a = l.a;
    const u = l.u;
    const q = a.pick_in.buf.items;
    const half = @round(r.h / 2);
    var end = r.right() - 8 * u;
    if (i) |at| if (on) {
        const b = 22 * u;
        const recent = a.items.items[at].index < a.recent;
        for ([_]struct { gui.Sym, Do, bool }{ .{ .close, .remove, recent }, .{ .new_window, .new_window, a.canOpenWindow() } }) |t| if (t[2]) {
            const box: Rect = .{ .x = end - b, .y = r.y + (r.h - b) / 2, .w = b, .h = b };
            l.button(box, t[0], .{ .do = t[1], .at = at }, false);
            end = box.x - 4 * u;
        };
    };
    const x = r.x + 6 * u;
    const base = std.fs.path.basename(path);
    const in_name = q.len > 0 and files.fuzzyIn(q, base);
    var n = l.marked(.ui, l.size, .{ .x = x, .y = r.y + 4 * u, .w = end - x, .h = half - 3 * u }, l.fg, if (base.len > 0) base else "/", if (in_name) q else "") + 8 * u;
    const branch = branchOf(a, path);
    if (branch.len > 0 and end - x - n > 60 * u) n += l.text(l.small, .{ .x = x + n, .y = r.y + 4 * u, .w = end - x - n, .h = half - 3 * u }, .left, l.muted, branch) + 8 * u;
    if (i == null) l.g.sym(a, .check, .{ .x = x + n, .y = r.y + 4 * u, .w = 14 * u, .h = half - 3 * u }, 14 * u, l.accent);
    _ = l.marked(.ui, l.small, .{ .x = x, .y = r.y + half, .w = end - x, .h = half - 5 * u }, l.muted, a.short(path), if (in_name) "" else q);
}

/// The beginning of the chosen file.
fn preview(l: *const Look, r: Rect) void {
    const a = l.a;
    l.g.shape(.{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, 0, l.line);
    if (a.item >= a.items.items.len) return;
    const index = a.items.items[a.item].index;
    if (index == create) return;
    const rel = fileAt(a, index);
    const al = a.pick.arena.allocator();
    if (a.pick.shown == null or !std.mem.eql(u8, a.pick.shown.?.path, rel)) {
        const buf = al.alloc(u8, 16 << 10) catch return;
        const got: []const u8 = blk: {
            const p = std.fs.path.join(a.frame.allocator(), &.{ a.root, rel }) catch break :blk "";
            const f = Io.Dir.openFileAbsolute(a.io, p, .{}) catch break :blk "";
            defer f.close(a.io);
            const st = f.stat(a.io) catch break :blk "";
            if (st.kind != .file) break :blk "";
            break :blk buf[0 .. f.readPositionalAll(a.io, buf, 0) catch 0];
        };
        a.pick.shown = .{ .path = al.dupe(u8, rel) catch return, .text = got };
    }
    const s = a.pick.shown.?.text;
    l.g.clip = .{ .x = r.x + 1, .y = r.y, .w = r.w - 2, .h = r.h };
    defer l.g.clip = gui.everywhere;
    const h = @round(l.small * 1.5);
    if (std.mem.findScalar(u8, s, 0) != null) {
        _ = l.text(l.size, r, .center, l.muted, "No preview for this file");
        return;
    }
    const lang = syntax.detect(rel, s[0 .. std.mem.findScalar(u8, s, '\n') orelse s.len]);
    var state: syntax.State = .{};
    var y = r.y + 4 * l.u;
    var it = std.mem.splitScalar(u8, s, '\n');
    var kinds: [400]syntax.Kind = undefined;
    while (it.next()) |raw| {
        if (y > r.bottom()) break;
        const t = raw[0..@min(raw.len, kinds.len)];
        state = syntax.line(lang, state, t, &kinds);
        var x = r.x + 10 * l.u;
        var i: usize = 0;
        while (i < t.len and x < r.right()) {
            var e = i + 1;
            while (e < t.len and (t[e] & 0xc0 == 0x80 or kinds[e] == kinds[i])) e += 1;
            const part = if (std.mem.findScalar(u8, t[i..e], '\t') != null) spaces(a, t[i..e]) else t[i..e];
            const w = l.g.width(.code, l.small, part);
            if (std.mem.trim(u8, part, " \r").len > 0) _ = l.g.text(a, if (a.codeStyle(kinds[i]).italic) .italic else .code, l.small, .{ .x = x, .y = y, .w = w + 2, .h = h }, .left, a.th.kinds[@backingInt(kinds[i])], part);
            x += w;
            i = e;
        }
        y += h;
    }
}
fn spaces(a: *App, s: []const u8) []const u8 {
    return std.mem.replaceOwned(u8, a.frame.allocator(), s, "\t", "    ") catch s;
}

const Choice = struct { title: []const u8, keys: []const u8, do: Do };

fn footer(l: *const Look, r: Rect, win: Rect) void {
    const a = l.a;
    const u = l.u;
    l.g.shape(.{ .x = r.x + 1, .y = r.y, .w = r.w - 2, .h = 1 }, 0, l.line);
    var x = r.right() - 6 * u;
    switch (a.mode) {
        .goto => if (a.doc()) |d| {
            const b = a.before_goto;
            const p = @min(if (b) |q| q.sel.head else d.main().head, d.buf.len());
            _ = l.text(l.size, .{ .x = r.x + 11 * u, .y = r.y, .w = r.w - 20 * u, .h = r.h }, .left, l.muted, a.print("Current Line: {d} of {d} (column {d})", .{ d.buf.lineOf(p) + 1, d.buf.lineCount(), d.colOf(p) + 1 }));
        },
        .commands => {
            x = choice(l, r, x, .{ .title = "Run", .keys = "Enter", .do = .run });
            const bound = a.item < a.items.items.len and a.keyName(ui.commands[a.items.items[a.item].index].cmd).len > 0;
            _ = choice(l, r, x, .{ .title = if (bound) "Change Keybinding…" else "Add Keybinding…", .keys = "Alt-Enter", .do = .keybinding });
        },
        .files => {
            const w = l.g.width(.ui, l.size, "Preview") + l.g.width(.ui, l.small, "Alt-P") + 22 * u;
            _ = choice(l, r, r.x + 6 * u + w, .{ .title = "Preview", .keys = "Alt-P", .do = .preview });
            _ = choice(l, r, x, .{ .title = "Actions…", .keys = "Alt-A", .do = .menu });
        },
        .stashes => if (a.items.items.len > 0) {
            x = choice(l, r, x, .{ .title = "Pop", .keys = "Enter", .do = .open });
            x = choice(l, r, x, .{ .title = "Apply and Keep", .keys = "Alt-Enter", .do = .keep });
            x = choice(l, r, x, .{ .title = "View", .keys = "Alt-P", .do = .view });
            _ = choice(l, r, x, .{ .title = "Delete…", .keys = "Shift-Delete", .do = .remove });
        },
        .projects => {
            x = choice(l, r, x, .{ .title = "Actions", .keys = "Ctrl-K", .do = .menu });
            l.g.shape(.{ .x = @round(x), .y = r.y + 10 * u, .w = 1, .h = r.h - 20 * u }, 0, l.line);
            x = choice(l, r, x - 4 * u, .{ .title = "Open", .keys = "Enter", .do = .open });
            if (a.canOpenWindow()) _ = choice(l, r, x, .{ .title = "New Window", .keys = "Alt-Enter", .do = .new_window });
        },
        else => {},
    }
    if (!a.pick.menu) return;
    const list: []const Choice = if (a.mode == .files) &.{
        .{ .title = "Split Left", .keys = "Left", .do = .split_left },
        .{ .title = "Split Right", .keys = "Right", .do = .split_right },
        .{ .title = "Split Up", .keys = "Up", .do = .split_up },
        .{ .title = "Split Down", .keys = "Down", .do = .split_down },
        .{ .title = "Open File", .keys = "Enter", .do = .open },
    } else if (a.canOpenWindow()) &.{
        .{ .title = "Open", .keys = "Enter", .do = .open },
        .{ .title = "Open in New Window", .keys = "Alt-Enter", .do = .new_window },
        .{ .title = "Remove from Recent", .keys = "Shift-Delete", .do = .remove },
    } else &.{
        .{ .title = "Open", .keys = "Enter", .do = .open },
        .{ .title = "Remove from Recent", .keys = "Shift-Delete", .do = .remove },
    };
    const h = 28 * u;
    const w = 270 * u;
    const m: Rect = .{ .x = win.right() - w - 6 * u, .y = r.y - 4 * u - h * @as(f32, @floatFromInt(list.len)) - 8 * u, .w = w, .h = h * @as(f32, @floatFromInt(list.len)) + 8 * u };
    l.g.surfaceOf(a, m, 6 * u, a.th.bg);
    l.g.hit(m, .{ .pick = .{ .do = .nothing } });
    for (list, 0..) |c, i| {
        const at: Rect = .{ .x = m.x + 4 * u, .y = m.y + 4 * u + h * @as(f32, @floatFromInt(i)), .w = m.w - 8 * u, .h = h };
        if (l.over(.{ .do = c.do })) l.g.shape(at, 4 * u, l.on);
        _ = l.text(l.size, .{ .x = at.x + 8 * u, .y = at.y, .w = at.w, .h = at.h }, .left, l.fg, c.title);
        _ = l.text(l.small, .{ .x = at.x, .y = at.y, .w = at.w - 8 * u, .h = at.h }, .right, l.muted, c.keys);
        l.g.hit(at, .{ .pick = .{ .do = c.do } });
    }
}
/// A button of the footer that ends at `right`. Returns where the next ends.
fn choice(l: *const Look, r: Rect, right: f32, c: Choice) f32 {
    const u = l.u;
    const tw = l.g.width(.ui, l.size, c.title);
    const kw = l.g.width(.ui, l.small, c.keys);
    const at: Rect = .{ .x = right - tw - kw - 20 * u, .y = r.y + 6 * u, .w = tw + kw + 20 * u, .h = r.h - 12 * u };
    const on = (c.do == .preview and l.a.pick.preview) or (c.do == .menu and l.a.pick.menu);
    if (on or l.over(.{ .do = c.do })) l.g.shape(at, 4 * u, l.pop.mix(l.fg, 0.12));
    _ = l.text(l.size, .{ .x = at.x + 6 * u, .y = at.y, .w = tw + 2, .h = at.h }, .left, l.fg, c.title);
    _ = l.text(l.small, .{ .x = at.x + tw + 14 * u, .y = at.y, .w = kw + 2, .h = at.h }, .left, l.muted, c.keys);
    l.g.hit(at, .{ .pick = .{ .do = c.do } });
    return at.x - 2 * u;
}

/// The same with letters, where there are no pictures.
fn plain(a: *App, cols: i32, rows: i32) void {
    const f = a.th;
    const k = a.u();
    const w = @min(cols - 4, @as(i32, switch (a.mode) {
        .grep, .places, .history, .stashes => 110,
        .goto => 40,
        else => 76,
    }));
    const total: i32 = @intCast(@min(a.items.items.len, 1000));
    const h = if (a.mode == .goto) 0 else @max(@min(total, @min(rows - 8, 16)), 1);
    const b: Box = .{ .x = @divFloor(cols - w, 2), .y = @min(@divFloor(rows, 7) + 1, 5), .w = w, .h = h + 3 + @as(i32, if (h > 0) 1 else 0) };
    a.popup(b);
    a.field(.pop, .{ .x = b.x + 2, .y = b.y + 1, .w = w - 4, .h = 1 }, &a.pick_in, true, hint(a));
    if (h == 0) return;
    const vis: usize = @intCast(h);
    if (a.item < a.item_top) a.item_top = a.item;
    if (a.item >= a.item_top + vis) a.item_top = a.item + 1 - vis;
    if (total == 0) {
        _ = a.put(b.x + 3, b.y + 3, w - 6, f.faint, nothing(a));
        return;
    }
    for (a.item_top..@min(a.items.items.len, a.item_top + vis), 0..) |i, line| {
        const at: Box = .{ .x = b.x + 2, .y = b.y + 3 + @as(i32, @intCast(line)), .w = w - 4, .h = 1 };
        const on = i == a.item;
        if (on) a.shape(.pop, a.px(at), @splat(3 * k), f.pop.mix(f.accent, 0.36));
        a.hit(at, .{ .item = i });
        const index = a.items.items[i].index;
        const x = at.x + 1;
        const room = at.w - 2;
        const ink = if (on) f.fg else f.dim;
        const low = if (on) f.dim else f.faint;
        const Two = struct { []const u8, []const u8 };
        // A name, and what is at the right.
        const t: Two = switch (a.mode) {
            .goto => .{ "", "" },
            .commands => .{ name(ui.commands[index].cmd), dashed(a, a.keyName(ui.commands[index].cmd)) },
            .files => if (index == create) .{ a.print("+ Create File: {s}", .{std.mem.trim(u8, a.pick_in.buf.items, " ")}), "" } else .{ a.print("{s}  {s}", .{ std.fs.path.basename(fileAt(a, index)), std.fs.path.dirname(fileAt(a, index)) orelse "" }), if (inHistory(a, fileAt(a, index))) "↺" else "" },
            .projects => .{ a.print("{s}  {s}", .{ std.fs.path.basename(a.places.items[index]), a.short(std.fs.path.dirname(a.places.items[index]) orelse "") }), if (index < a.recent) "recent" else "" },
            .branches => if (index == create) .{ a.print("Create branch “{s}”", .{a.pick_in.buf.items}), "" } else .{ a.git.branches.items[index], if (std.mem.eql(u8, a.git.branches.items[index], a.git.branch)) "current" else "" },
            .history, .stashes => commitRow(a, index),
            .outline => .{ a.print("{s}{s}", .{ "                                        "[0..@min(a.pick.list.items[index].depth * 2, 40)], a.pick.list.items[index].name }), a.print("{d}", .{a.pick.list.items[index].line + 1}) },
            .symbols => .{ a.pick.list.items[index].name, a.print("{s}:{d}", .{ files.relative(a.root, a.pick.list.items[index].path) orelse a.short(a.pick.list.items[index].path), a.pick.list.items[index].line + 1 }) },
            .tabs => if (index < a.p.tabs.items.len) .{ a.p.tabs.items[index].name(), if (a.p.tabs.items[index].dirty()) "●" else "" } else .{ "", "" },
            .places => blk: {
                const m = a.intel.places.items[index];
                break :blk .{ if (m.level > 0) a.print("{s}  {s}", .{ if (m.level == 1) "●" else if (m.level == 2) "▲" else "■", m.text }) else m.text, a.print("{s}:{d}", .{ files.relative(a.root, m.path) orelse a.short(m.path), m.line + 1 }) };
            },
            .grep => blk: {
                const m = a.grep.?.found.slice()[index];
                break :blk .{ m.text, a.print("{s}:{d}", .{ m.path, m.line + 1 }) };
            },
        };
        const tw = @min(term.width(t[1]), @divFloor(room, 2));
        _ = a.put(at.x + at.w - 1 - tw, at.y, tw, low, t[1]);
        _ = a.put(x, at.y, room - tw - 2, ink, t[0]);
        if (a.mode == .grep) {
            const m = a.grep.?.found.slice()[index];
            const from = term.width(m.text[0..m.mark]);
            var c = from;
            while (c < from + term.width(m.text[m.mark..@min(m.mark + m.len, m.text.len)]) and c < room - tw - 3) : (c += 1) if (a.cell(x + c, at.y)) |q| {
                q.style.fg = f.accent.mix(f.fg, 0.25);
                q.style.bold = true;
            };
        }
    }
    const n = a.items.items.len;
    const s = if (a.mode == .grep) counts(a) else a.print("{d}", .{n});
    if (n > vis or a.mode == .grep) _ = a.put(b.x + b.w - 3 - term.width(s), b.y + 2, b.w - 6, f.faint, s);
}
