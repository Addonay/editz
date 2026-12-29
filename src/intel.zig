//! What language servers know about the code, and how it is shown: errors,
//! types between the text, documentation, completions and jumps.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const notebook = @import("notebook.zig");
const watching = @import("watch.zig");
const doc_mod = @import("doc.zig");
const ui = @import("ui.zig");
const folding = @import("rows.zig");
const gui = @import("gui.zig");
const window = @import("window.zig");
const syntax = @import("syntax.zig");
const term = @import("term.zig");
const files = @import("files.zig");
const canvas = @import("canvas.zig");
const picker = @import("picker.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Color = canvas.Color;
const Rect = canvas.Rect;
const key = term.key;

/// Both sides hold the whole text, so there is a limit.
const size_limit = 4 << 20;

pub const Act = union(enum) { servers, server: usize, log: usize, restart: usize, stop: usize, restart_all, stop_all, settings, item: usize, fix: usize, problems, card, nothing };

/// A spot in some file, for lists of them.
pub const Place = struct { path: []const u8, line: usize, col: usize, len: usize, text: []const u8, level: u8 = 0, utf16: bool = false, cell: usize = 0 };

const Item = struct { index: usize, score: i32 };
const Completion = struct {
    parsed: std.json.Parsed(Value),
    list: []const Value,
    doc: usize,
    /// The word being completed starts here.
    from: usize,
    /// Where the cursor was when the server was asked.
    asked: usize,
    server: *lsp.Server,
    items: std.ArrayList(Item) = .empty,
    row: usize = 0,
    top: usize = 0,
    /// The server left some out and wants to be asked again.
    partial: bool,
    /// More about one entry of `list`, fetched when it is chosen.
    more: ?std.json.Parsed(Value) = null,
    more_of: usize = std.math.maxInt(usize),
    more_asked: usize = std.math.maxInt(usize),
    /// How far the documentation is scrolled.
    scroll: f32 = 0,
    side: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    fn entry(c: *const Completion, i: usize) Value {
        return if (c.more != null and c.more_of == i) get(c.more.?.value, "result") orelse c.list[i] else c.list[i];
    }
};
/// The parameters of the call around the cursor.
const Signature = struct { doc: usize, pos: usize, text: []u8, lo: usize, hi: usize, about: []u8 };
/// Things a server offers to do about a problem.
const Fix = struct { server: *lsp.Server, parsed: *Kept, value: Value, title: []const u8 };
const Kept = struct { json: std.json.Parsed(Value), used: usize };
const Fixes = struct { doc: usize, pos: usize, list: std.ArrayList(Fix) = .empty, kept: std.ArrayList(*Kept) = .empty, row: usize = 0, waiting: usize = 0 };
const Same = struct {
    doc: usize = 0,
    version: u64 = 0,
    list: std.ArrayList([2]usize) = .empty,
    /// The cursor that was asked about.
    asked: struct { doc: usize = 0, version: u64 = 0, pos: usize = 0 } = .{},

    fn around(s: *const Same, d: *const Doc, pos: usize) bool {
        if (s.doc != d.uid or s.version != d.version) return false;
        for (s.list.items) |x| if (pos >= x[0] and pos <= x[1]) return true;
        return false;
    }
};
/// The versions that texts had when a server was asked to change them.
const Seen = struct { doc: usize, version: u64 };
const Card = struct { doc: usize, lo: usize, hi: usize, text: []u8, scroll: f32 = 0, by_key: bool, line: u32 = 0, view: u32 = 0 };

pub const State = struct {
    client: lsp.Client,
    watch: watching.Watch = .{},
    card: ?Card = null,
    /// Where the documentation card was drawn, in pixels.
    card_box: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// When the mouse last moved, until something was asked about it.
    rested: i64 = 0,
    comp: ?Completion = null,
    sig: ?Signature = null,
    sig_on: bool = false,
    fixes: ?Fixes = null,
    seen: std.ArrayList(Seen) = .empty,
    /// The text in front of a completion, for edits that arrive after it.
    late: struct { doc: usize = 0, len: usize = 0, hash: u64 = 0 } = .{},
    menu: bool = false,
    menu_at: ?usize = null,
    places: std.ArrayList(Place) = .empty,
    place_arena: std.heap.ArenaAllocator,
    title: []const u8 = "",
    trail: std.ArrayList(struct { path: []u8, pos: usize, cell: usize }) = .empty,
    /// Save this file once it has been formatted.
    save_doc: usize = 0,
    save_until: i64 = 0,
    /// Where else the name under the cursor is, in one version of a text.
    same: Same = .{},

    pub fn deinit(s: *State, gpa: Allocator) void {
        s.watch.clear(gpa);
        s.closeCard(gpa);
        s.closeComp(gpa);
        s.closeSig(gpa);
        s.closeFixes(gpa);
        s.seen.deinit(gpa);
        s.same.list.deinit(gpa);
        s.places.deinit(gpa);
        s.place_arena.deinit();
        for (s.trail.items) |t| gpa.free(t.path);
        s.trail.deinit(gpa);
        s.client.deinit();
    }
    pub fn closeCard(s: *State, gpa: Allocator) void {
        if (s.card) |c| gpa.free(c.text);
        s.card = null;
    }
    pub fn closeComp(s: *State, gpa: Allocator) void {
        if (s.comp) |*c| {
            c.parsed.deinit();
            if (c.more) |m| m.deinit();
            c.items.deinit(gpa);
        }
        s.comp = null;
    }
    /// Parameters are wanted; an answer that comes after closing is not.
    pub fn closeSig(s: *State, gpa: Allocator) void {
        if (s.sig) |c| {
            gpa.free(c.text);
            gpa.free(c.about);
        }
        s.sig = null;
        s.sig_on = false;
    }
    pub fn closeFixes(s: *State, gpa: Allocator) void {
        if (s.fixes) |*f| {
            for (f.kept.items) |k| {
                k.json.deinit();
                gpa.destroy(k);
            }
            f.kept.deinit(gpa);
            f.list.deinit(gpa);
        }
        s.fixes = null;
    }
};

// ---- positions -------------------------------------------------------------

/// Servers count columns in UTF-8 bytes or, by default, in UTF-16 units.
fn offset(d: *const Doc, line: usize, char: usize, utf16: bool) usize {
    if (line >= d.buf.lineCount()) return d.buf.len();
    const start = d.buf.lineStart(line);
    const end = d.lineEnd(line);
    if (!utf16) return @min(start + char, end);
    var units: Units = .{ .d = d, .at = start, .end = end };
    while (units.n < char and units.step()) {}
    return units.at;
}
/// Counts UTF-16 units along a line of any length.
const Units = struct {
    d: *const Doc,
    at: usize,
    end: usize,
    n: usize = 0,
    tmp: [4096]u8 = undefined,
    s: []const u8 = "",
    i: usize = 0,

    fn step(u: *Units) bool {
        if (u.at >= u.end) return false;
        // Characters are never split between two parts.
        if (u.s.len - u.i < 4 and u.at + (u.s.len - u.i) < u.end) {
            u.s = u.d.buf.read(u.at, u.tmp[0..@min(u.end - u.at, u.tmp.len)]);
            u.i = 0;
        }
        if (u.i >= u.s.len) return false;
        const c = term.decodeChar(u.s[u.i..]);
        u.i += c.len;
        u.at += c.len;
        u.n += if (c.cp >= 0x10000) 2 else 1;
        return true;
    }
};
const Position = struct { line: usize, character: usize };
fn position(d: *const Doc, pos: usize, utf16: bool) Position {
    const line = d.buf.lineOf(pos);
    const start = d.buf.lineStart(line);
    if (!utf16) return .{ .line = line, .character = pos - start };
    var units: Units = .{ .d = d, .at = start, .end = pos };
    while (units.step()) {}
    return .{ .line = line, .character = units.n };
}

fn get(v: ?Value, name: []const u8) ?Value {
    const x = v orelse return null;
    return if (x == .object) x.object.get(name) else null;
}
fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}
fn int(v: ?Value) ?i64 {
    const x = v orelse return null;
    return if (x == .integer) x.integer else null;
}
fn num(v: ?Value) usize {
    return @intCast(std.math.clamp(int(v) orelse 0, 0, std.math.maxInt(u32)));
}
fn arr(v: ?Value) []const Value {
    const x = v orelse return &.{};
    return if (x == .array) x.array.items else &.{};
}
fn rangeOf(d: *const Doc, r: ?Value, utf16: bool) [2]usize {
    const s = get(r, "start");
    const e = get(r, "end");
    const lo = offset(d, num(get(s, "line")), num(get(s, "character")), utf16);
    return .{ lo, @max(offset(d, num(get(e, "line")), num(get(e, "character")), utf16), lo) };
}

/// Every text a server can know about: files, and the cells of notebooks.
const Texts = struct {
    a: *App,
    i: usize = 0,
    j: usize = 0,

    fn next(t: *Texts) ?*Doc {
        while (t.i < t.a.docs.items.len) {
            const d = t.a.docs.items[t.i];
            if (d.note) |n| {
                if (t.j < n.cells.items.len) {
                    t.j += 1;
                    return n.cells.items[t.j - 1].doc;
                }
                t.i += 1;
                t.j = 0;
                continue;
            }
            t.i += 1;
            return d;
        }
        return null;
    }
};
fn docOf(a: *App, uid: usize) ?*Doc {
    var it: Texts = .{ .a = a };
    while (it.next()) |d| if (d.uid == uid) return d;
    return null;
}
/// The address servers know a text by.
fn uriOf(al: Allocator, d: *const Doc) ![]const u8 {
    const f = d.owner orelse return lsp.uri(al, d.path orelse return error.NoPath);
    const u = try lsp.uri(al, f.path orelse return error.NoPath);
    defer al.free(u);
    return std.fmt.allocPrint(al, "vscode-notebook-cell{s}#c{d}", .{ u["file".len..], d.uid });
}
fn cellOfUri(a: *App, u: []const u8) ?*Doc {
    if (!std.mem.startsWith(u8, u, "vscode-notebook-cell:")) return null;
    const i = std.mem.findLast(u8, u, "#c") orelse return null;
    return docOf(a, std.fmt.parseInt(usize, u[i + 2 ..], 10) catch return null);
}
fn docOfUri(a: *App, u: []const u8) ?*Doc {
    if (cellOfUri(a, u)) |d| return d;
    const path = (lsp.pathOf(a.gpa, u) catch null) orelse return null;
    defer a.gpa.free(path);
    for (a.docs.items) |d| if (d.note == null and d.path != null and std.mem.eql(u8, d.path.?, path)) return d;
    return null;
}

fn serverAt(d: *const Doc, i: usize) ?*lsp.Server {
    const s: *lsp.Server = @ptrCast(@alignCast(d.servers[i] orelse return null));
    return if (s.state == .running) s else null;
}
/// The server that can do this for a text, with what it knows as it was last sent.
fn quietServer(d: *const Doc, kind: lsp.Kind) ?*lsp.Server {
    for (0..2) |i| if (serverAt(d, i)) |s| if (s.caps.contains(kind)) return s;
    return null;
}
/// The same, after telling it the current text.
fn serverFor(a: *App, d: *Doc, kind: lsp.Kind) ?*lsp.Server {
    const s = quietServer(d, kind) orelse return null;
    push(a, d) catch return null;
    return if (d.sent == d.version) s else null;
}

// ---- keeping servers up to date --------------------------------------------

fn wanted(d: *const Doc) bool {
    if (d.owner) |f| return f.path != null and std.mem.eql(u8, d.lang.name, "Python") and d.buf.len() <= size_limit;
    return d.path != null and d.note == null and !d.asleep and !d.binary and d.image == null and d.buf.len() <= size_limit and !d.buf.indexing();
}

fn whole(a: *App, d: *Doc) ![]u8 {
    const s = try a.gpa.alloc(u8, d.buf.len());
    return d.buf.read(0, s);
}

/// What differs between two texts, on whole characters.
fn differ(old: []const u8, new: []const u8) struct { lo: usize, old: usize, new: usize } {
    const most = @min(old.len, new.len);
    var lo: usize = 0;
    while (lo + 64 <= most and std.mem.eql(u8, old[lo..][0..64], new[lo..][0..64])) lo += 64;
    while (lo < most and old[lo] == new[lo]) lo += 1;
    while (lo > 0 and lo < most and (old[lo] & 0xc0 == 0x80 or new[lo] & 0xc0 == 0x80)) lo -= 1;
    if (lo == most and lo > 0 and lo < new.len and new[lo] & 0xc0 == 0x80) lo -= 1;
    var tail: usize = 0;
    const room = most - lo;
    while (tail + 64 <= room and std.mem.eql(u8, old[old.len - tail - 64 ..][0..64], new[new.len - tail - 64 ..][0..64])) tail += 64;
    while (tail < room and old[old.len - 1 - tail] == new[new.len - 1 - tail]) tail += 1;
    while (tail > 0 and old[old.len - tail] & 0xc0 == 0x80) tail -= 1;
    return .{ .lo = lo, .old = old.len - tail, .new = new.len - tail };
}
/// A position in plain text.
fn positionIn(s: []const u8, pos: usize, utf16: bool) Position {
    const start = if (std.mem.findScalarLast(u8, s[0..pos], '\n')) |i| i + 1 else 0;
    const line = @import("text.zig").countNewlines(s[0..start]);
    if (!utf16) return .{ .line = line, .character = pos - start };
    var n: usize = 0;
    var i = start;
    while (i < pos) {
        const c = term.decodeChar(s[i..]);
        i += c.len;
        n += if (c.cp >= 0x10000) 2 else 1;
    }
    return .{ .line = line, .character = n };
}

const Span = struct { start: Position, end: Position };
const Change = struct { range: ?Span = null, text: []const u8 };

/// Tell a text's servers what has changed in it.
fn push(a: *App, d: *Doc) !void {
    if (d.sent == d.version or (d.servers[0] == null and d.servers[1] == null)) return;
    const new = try whole(a, d);
    errdefer a.gpa.free(new);
    if (!std.unicode.utf8ValidateSlice(new)) return error.NotText;
    const old = d.sent_text;
    const x = differ(old, new);
    const u = try uriOf(a.gpa, d);
    defer a.gpa.free(u);
    const file = if (d.owner) |f| try lsp.uri(a.gpa, f.path.?) else "";
    defer a.gpa.free(file);
    const version = d.version + 1;
    for (0..2) |i| if (serverAt(d, i)) |s| {
        // One that reads nothing for so long is not going to.
        if (s.waiting_bytes.load(.monotonic) > 4 * lsp.backlog_limit) {
            detach(a, s);
            s.stop();
            s.state = .failed;
            s.addLog("editz: stopped, because it no longer read what it was sent");
            continue;
        }
        const c: Change = if (s.partial) .{ .range = .{ .start = positionIn(old, x.lo, s.utf16), .end = positionIn(old, x.old, s.utf16) }, .text = new[x.lo..x.new] } else .{ .text = new };
        if (d.owner != null) try s.notify("notebookDocument/didChange", .{
            .notebookDocument = .{ .uri = file, .version = version },
            .change = .{ .cells = .{ .textContent = &.{.{ .document = .{ .uri = u, .version = version }, .changes = &.{c} }} } },
        }) else try s.notify("textDocument/didChange", .{ .textDocument = .{ .uri = u, .version = version }, .contentChanges = &.{c} });
    };
    a.gpa.free(old);
    d.sent_text = new;
    d.sent = d.version;
}

/// Let a new server know this text. The others must be up to date first.
fn open(a: *App, d: *Doc, i: usize, s: *lsp.Server) !void {
    if (serverAt(d, 1 - i) != null) try push(a, d) else {
        const t = try whole(a, d);
        errdefer a.gpa.free(t);
        if (!std.unicode.utf8ValidateSlice(t)) return error.NotText;
        a.gpa.free(d.sent_text);
        d.sent_text = t;
        d.sent = d.version;
    }
    d.servers[i] = s;
    d.hints_version = std.math.maxInt(u64);
}

/// A notebook as servers see it: its Python cells in order. When cells come,
/// go or move it is opened anew, which leaves no room for misunderstandings.
fn syncNotebook(a: *App, f: *Doc) !void {
    const n = f.note.?;
    if (n.broken != null or f.path == null) return;
    var h: std.hash.Wyhash = .init(0);
    h.update(f.path.?);
    for (n.cells.items) |c| if (wanted(c.doc)) h.update(std.mem.asBytes(&c.doc.uid));
    const now = h.final() | 1;
    const pair = if (n.python) a.intel.client.serve("Python", f.path.?) else @as([2]?*lsp.Server, .{ null, null });
    for (pair, 0..) |one, i| {
        const s = one orelse continue;
        if (s.state != .running or !s.notebooks) continue;
        if (n.servers[i] == @as(?*anyopaque, @ptrCast(s)) and n.known[i] == now) continue;
        if (s.behind()) continue;
        const u = try lsp.uri(a.gpa, f.path.?);
        defer a.gpa.free(u);
        if (n.servers[i] == @as(?*anyopaque, @ptrCast(s))) try closeNotebook(a, n, s, u, i);
        const Cell = struct { kind: u8 = 2, document: []const u8 };
        const Text = struct { uri: []const u8, languageId: []const u8 = "python", version: u64, text: []const u8 };
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        const al = arena.allocator();
        var cells: std.ArrayList(Cell) = .empty;
        var texts: std.ArrayList(Text) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        for (n.cells.items) |c| if (wanted(c.doc)) {
            open(a, c.doc, i, s) catch continue;
            const cu = try uriOf(al, c.doc);
            try cells.append(al, .{ .document = cu });
            try texts.append(al, .{ .uri = cu, .version = c.doc.version + 1, .text = c.doc.sent_text });
            try names.append(al, cu);
        };
        try s.notify("notebookDocument/didOpen", .{ .notebookDocument = .{ .uri = u, .notebookType = "jupyter-notebook", .version = 1, .cells = cells.items }, .cellTextDocuments = texts.items });
        n.servers[i] = s;
        n.known[i] = now;
        a.gpa.free(n.opened[i]);
        n.opened[i] = "";
        n.opened[i] = try std.mem.join(a.gpa, "\n", names.items);
    }
}
fn closeNotebook(a: *App, n: anytype, s: *lsp.Server, u: []const u8, i: usize) !void {
    const Name = struct { uri: []const u8 };
    var list: std.ArrayList(Name) = .empty;
    defer list.deinit(a.gpa);
    var it = std.mem.tokenizeScalar(u8, n.opened[i], '\n');
    while (it.next()) |x| try list.append(a.gpa, .{ .uri = x });
    n.known[i] = 0;
    n.servers[i] = null;
    try s.notify("notebookDocument/didClose", .{ .notebookDocument = .{ .uri = u }, .cellTextDocuments = list.items });
}

pub fn forget(a: *App, d: *Doc) void {
    const st = &a.intel;
    if (st.card) |c| if (c.doc == d.uid) st.closeCard(a.gpa);
    if (st.comp) |c| if (c.doc == d.uid) st.closeComp(a.gpa);
    if (st.sig) |c| if (c.doc == d.uid) st.closeSig(a.gpa);
    if (st.fixes) |c| if (c.doc == d.uid) st.closeFixes(a.gpa);
    const servers = d.servers;
    d.servers = .{ null, null };
    d.diags.clearRetainingCapacity();
    d.hints.clearRetainingCapacity();
    // The notebook speaks for its cells.
    if (d.owner != null) return;
    const u = lsp.uri(a.gpa, d.path orelse return) catch return;
    defer a.gpa.free(u);
    if (d.note) |n| for (0..2) |i| {
        const s: *lsp.Server = @ptrCast(@alignCast(n.servers[i] orelse continue));
        if (s.state == .running) closeNotebook(a, n, s, u, i) catch {};
        n.servers[i] = null;
        n.known[i] = 0;
    };
    for (servers) |x| {
        const s: *lsp.Server = @ptrCast(@alignCast(x orelse continue));
        if (s.state == .running) s.notify("textDocument/didClose", .{ .textDocument = .{ .uri = u } }) catch {};
    }
}

pub fn saved(a: *App, d: *Doc) void {
    const u = lsp.uri(a.gpa, d.path orelse return) catch return;
    defer a.gpa.free(u);
    if (d.note) |n| {
        for (n.servers) |x| {
            const s: *lsp.Server = @ptrCast(@alignCast(x orelse continue));
            if (s.state == .running) s.notify("notebookDocument/didSave", .{ .notebookDocument = .{ .uri = u } }) catch {};
        }
        return;
    }
    push(a, d) catch return;
    for (0..2) |i| if (serverAt(d, i)) |s| s.notify("textDocument/didSave", .{ .textDocument = .{ .uri = u } }) catch {};
}

fn detach(a: *App, s: ?*lsp.Server) void {
    const st = &a.intel;
    if (s == null or (st.comp != null and st.comp.?.server == s.?)) st.closeComp(a.gpa);
    st.closeFixes(a.gpa);
    st.closeSig(a.gpa);
    var it: Texts = .{ .a = a };
    while (it.next()) |d| for (0..2) |i| if (d.servers[i] != null and (s == null or d.servers[i].? == @as(*anyopaque, @ptrCast(s.?)))) {
        d.servers[i] = null;
        d.hints.clearRetainingCapacity();
        d.hints_version = std.math.maxInt(u64);
        dropDiags(d, @intCast(i));
    };
    for (a.docs.items) |d| if (d.note) |n| for (0..2) |i| if (n.servers[i] != null and (s == null or n.servers[i].? == @as(*anyopaque, @ptrCast(s.?)))) {
        n.servers[i] = null;
        n.known[i] = 0;
    };
}

/// Stop all servers, because the project changes or they are not wanted.
pub fn close(a: *App) void {
    detach(a, null);
    a.intel.closeComp(a.gpa);
    a.intel.closeCard(a.gpa);
    a.intel.menu = false;
    a.intel.client.clear();
    a.intel.watch.clear(a.gpa);
}

/// The texts that are on the screen: one, or the cells of a notebook.
/// What is on the screen, in every view. While it goes on, the view it is at
/// is the current one, so go back after it.
const Shown = struct {
    a: *App,
    i: usize = 0,
    view: usize = 0,

    fn next(t: *Shown) ?*Doc {
        while (t.view < t.a.views.items.len) {
            _ = t.a.look(t.a.views.items[t.view]);
            if (t.here()) |d| return d;
            t.view += 1;
            t.i = 0;
        }
        return null;
    }
    fn here(t: *Shown) ?*Doc {
        const f = t.a.file() orelse return null;
        defer t.i += 1;
        if (f.view == .notebook) if (f.note) |n| if (n.broken == null) {
            while (t.i < n.cells.items.len) : (t.i += 1) {
                const c = n.cells.items[t.i];
                if (c.kind == .code and notebook.boxOf(t.a, c.doc) != null) return c.doc;
            }
            return null;
        };
        return if (t.i == 0) t.a.doc() else null;
    }
};

/// How long the editor may sleep before `tick` has something to do.
pub fn patience(a: *App) i32 {
    if (!a.set.lsp) return 1000;
    const d = a.doc() orelse return 1000;
    _ = d;
    if (a.set.inlay_hints) {
        const view = a.p;
        defer _ = a.look(view);
        var it: Shown = .{ .a = a };
        while (it.next()) |x| if (x.hints_version != x.version and quietServer(x, .hints) != null) return 60;
    }
    if (a.intel.rested != 0 or a.intel.save_doc != 0 or wantSame(a) != null) return 60;
    return 1000;
}

/// The text and place to ask about, when the cursor is at a new name.
fn wantSame(a: *App) ?*Doc {
    const s = &a.intel.same;
    if (!a.set.occurrences or a.focus != .code or a.intel.comp != null) return null;
    const d = a.doc() orelse return null;
    if (d.view != .text or d.sels.items.len != 1 or !d.main().empty()) return null;
    const pos = d.main().head;
    if (s.asked.doc == d.uid and s.asked.version == d.version and s.asked.pos == pos) return null;
    return if (quietServer(d, .marks) != null and d.sent == d.version) d else null;
}
/// The other places of the name at the cursor.
pub fn sameOf(a: *App, d: *const Doc) []const [2]usize {
    const s = &a.intel.same;
    if (!a.set.occurrences or !d.main().empty() or !s.around(d, d.main().head)) return &.{};
    return s.list.items;
}

/// Exchange news with the servers. True when the screen may differ.
pub fn tick(a: *App) !bool {
    const st = &a.intel;
    const now = a.t.now();
    if (!a.set.lsp) {
        st.client.listen();
        if (st.client.servers.items.len > 0) close(a);
        return false;
    }
    var changed = try receive(a);
    news(a) catch {};
    for (a.docs.items) |d| {
        if (d.note != null) {
            syncNotebook(a, d) catch {};
            continue;
        }
        if (!wanted(d)) {
            // It has grown too large, say.
            if (d.servers[0] != null or d.servers[1] != null) forget(a, d);
            continue;
        }
        for (st.client.serve(d.lang.name, d.path.?), 0..) |one, i| {
            const s = one orelse continue;
            if (s.state != .running or d.servers[i] == @as(?*anyopaque, @ptrCast(s)) or s.behind()) continue;
            open(a, d, i, s) catch continue;
            const u = try lsp.uri(a.gpa, d.path.?);
            defer a.gpa.free(u);
            try s.notify("textDocument/didOpen", .{ .textDocument = .{ .uri = u, .languageId = lsp.languageId(d.lang.name, d.path.?), .version = d.version + 1, .text = d.sent_text } });
        }
    }
    {
        var it: Texts = .{ .a = a };
        while (it.next()) |d| if (d.sent != d.version and (d.servers[0] != null or d.servers[1] != null) and (d.buf.len() < 256 * 1024 or now - d.touched > 150)) push(a, d) catch {};
    }
    const view = a.p;
    errdefer _ = a.look(view);
    var shown: Shown = .{ .a = a };
    while (shown.next()) |d| {
        // Types for what is on screen and around it, once typing pauses.
        const first = d.top -| 200;
        const last = d.top + 400;
        const scrolled = d.hints_top > d.top + 100 or d.top > d.hints_top + 100;
        if (a.set.inlay_hints and d.sent == d.version and (d.hints_version != d.version or scrolled) and now - d.touched > 120) if (quietServer(d, .hints)) |s| if (!s.waiting(.hints)) {
            const u = try uriOf(a.gpa, d);
            defer a.gpa.free(u);
            d.hints_top = d.top;
            d.hints_version = d.version;
            try s.request(.hints, "textDocument/inlayHint", .{ .doc = d.uid, .version = d.version }, .{ .textDocument = .{ .uri = u }, .range = .{ .start = Position{ .line = first, .character = 0 }, .end = Position{ .line = @min(last, d.buf.lineCount()), .character = 0 } } });
        };
        if (!a.set.inlay_hints and d.hints.items.len > 0) {
            d.hints.clearRetainingCapacity();
            d.hints_version = std.math.maxInt(u64);
            changed = true;
        }
    }
    _ = a.look(view);
    if (now - a.last_input > 70) if (wantSame(a)) |d| {
        const pos = d.main().head;
        st.same.asked = .{ .doc = d.uid, .version = d.version, .pos = pos };
        const w = d.wordAt(pos);
        const c = d.buf.byte(w.lo()) orelse ' ';
        // Moving inside a name changes nothing.
        if (!st.same.around(d, pos) and !w.empty() and (std.ascii.isAlphanumeric(c) or c == '_' or c == '@' or c >= 0x80)) {
            const s = quietServer(d, .marks).?;
            const u = try uriOf(a.gpa, d);
            defer a.gpa.free(u);
            try s.request(.marks, "textDocument/documentHighlight", .{ .doc = d.uid, .version = d.version, .pos = pos }, .{ .textDocument = .{ .uri = u }, .position = position(d, pos, s.utf16) });
        }
    };
    if (st.sig) |c| {
        // Parameters go away as soon as the cursor is out of the call.
        const d = a.doc();
        if (d == null or d.?.uid != c.doc or a.focus != .code or !inCall(d.?, d.?.main().head)) {
            st.closeSig(a.gpa);
            changed = true;
        }
    }
    // The mouse has come to rest on something.
    if (st.rested != 0 and now - st.rested >= a.set.hover_delay) {
        st.rested = 0;
        if (a.set.hover and (a.focus == .code or a.focus == .tree or a.focus == .git) and a.drag == .none and !st.menu and st.comp == null) try pointed(a);
    }
    if (st.save_doc != 0 and now > st.save_until) {
        // The formatter takes too long; saving matters more.
        const d = docOf(a, st.save_doc);
        st.save_doc = 0;
        if (d) |x| _ = try a.save(x, false);
        changed = true;
    }
    return changed;
}
fn receive(a: *App) !bool {
    const c = &a.intel.client;
    var changed = false;
    c.listen();
    for (c.servers.items) |s| {
        var m = s.in.take();
        while (m) |x| {
            m = x.next;
            defer {
                a.gpa.free(x.bytes);
                a.gpa.destroy(x);
            }
            changed = true;
            switch (x.kind) {
                .log => s.addLog(x.bytes),
                .message => if (std.json.parseFromSlice(Value, a.gpa, x.bytes, .{ .allocate = .alloc_always, .duplicate_field_behavior = .use_last })) |v| {
                    var keep = false;
                    defer if (!keep) v.deinit();
                    keep = message(a, s, v) catch |e| blk: {
                        s.addLog(a.print("editz: {s}", .{@errorName(e)}));
                        break :blk false;
                    };
                } else |_| s.addLog("editz: a message was not valid JSON"),
                .exit => {
                    if (s.state == .stopped) continue;
                    detach(a, s);
                    s.stop();
                    s.state = .failed;
                    s.crashes += 1;
                    if (s.crashes < 3) {
                        c.launch(s) catch {
                            s.state = .failed;
                        };
                    } else a.say(true, "{s} keeps stopping; its log says why", .{s.name()});
                },
            }
        }
    }
    return changed;
}

/// Watch the folders that a server asks for; the project itself always is.
fn watchFor(a: *App, s: *lsp.Server, p: ?Value) !void {
    for (arr(get(p, "registrations"))) |g| {
        if (!std.mem.eql(u8, str(get(g, "method")) orelse "", "workspace/didChangeWatchedFiles")) continue;
        s.watches = true;
        const now = a.t.now();
        try a.intel.watch.add(a.gpa, a.io, a.root, false, now);
        for (arr(get(get(g, "registerOptions"), "watchers"))) |w| {
            const path = try lsp.pathOf(a.gpa, str(get(get(w, "globPattern"), "baseUri")) orelse continue) orelse continue;
            defer a.gpa.free(path);
            if (!std.mem.eql(u8, path, a.root)) try a.intel.watch.add(a.gpa, a.io, path, true, now);
        }
    }
}

/// Pass on what other programs did to the files.
fn news(a: *App) !void {
    const st = &a.intel;
    if (st.watch.folders.items.len == 0) return;
    const now = a.t.now();
    if (now - st.watch.last < 900) return;
    for (a.tree.rows) |r| if (r.dir and r.open) try st.watch.add(a.gpa, a.io, r.path, false, now);
    const al = a.frame.allocator();
    const list = try st.watch.poll(a.gpa, al, a.io, now);
    if (list.len == 0) return;
    const News = struct { uri: []const u8, type: u8 };
    const items = try al.alloc(News, list.len);
    for (list, items) |c, *i| i.* = .{ .uri = try lsp.uri(al, c.path), .type = @backingInt(c.kind) };
    for (st.client.servers.items) |s| if (s.watches and s.state == .running) {
        try s.notify("workspace/didChangeWatchedFiles", .{ .changes = items });
        // Types that were unknown may be known now.
        var it: Texts = .{ .a = a };
        while (it.next()) |d| d.hints_version = std.math.maxInt(u64);
    };
}

/// Returns true when it has taken over the message.
fn message(a: *App, s: *lsp.Server, v: std.json.Parsed(Value)) !bool {
    const m = v.value;
    const id = get(m, "id");
    if (str(get(m, "method"))) |method| {
        const p = get(m, "params");
        if (id) |i| {
            if (std.mem.eql(u8, method, "workspace/configuration")) {
                const n = arr(get(p, "items")).len;
                const nulls = try a.frame.allocator().alloc(?u8, @min(n, 100));
                @memset(nulls, null);
                return no(s.reply(i, nulls));
            }
            if (std.mem.eql(u8, method, "workspace/applyEdit")) {
                const why: ?[]const u8 = if (applyWorkspace(a, get(p, "edit"), s.utf16)) |_| null else |e| refusal(e);
                a.intel.seen.clearRetainingCapacity();
                if (why) |w| a.say(true, "Not changed: {s}", .{w});
                return no(s.reply(i, .{ .applied = why == null, .failureReason = why }));
            }
            if (std.mem.eql(u8, method, "client/registerCapability")) watchFor(a, s, p) catch {};
            if (std.mem.eql(u8, method, "workspace/inlayHint/refresh")) {
                var it: Texts = .{ .a = a };
                while (it.next()) |d| d.hints_version = std.math.maxInt(u64);
            }
            return no(s.reply(i, @as(?u8, null)));
        }
        if (std.mem.eql(u8, method, "textDocument/publishDiagnostics")) try diagnostics(a, s, p) //
        else if (std.mem.eql(u8, method, "window/logMessage")) s.addLog(str(get(p, "message")) orelse "") //
        else if (std.mem.eql(u8, method, "window/showMessage")) {
            const t = str(get(p, "message")) orelse "";
            s.addLog(t);
            if ((int(get(p, "type")) orelse 3) <= 2) a.say(true, "{s}: {s}", .{ s.name(), t[0..@min(t.len, 120)] });
        } else if (std.mem.eql(u8, method, "$/progress")) {
            const x = get(p, "value");
            const kind = str(get(x, "kind")) orelse return false;
            a.gpa.free(s.progress);
            s.progress = "";
            if (!std.mem.eql(u8, kind, "end")) s.progress = try a.gpa.dupe(u8, str(get(x, "message")) orelse str(get(x, "title")) orelse "Working");
        }
        return false;
    }
    const q = s.answered(int(id) orelse return false) orelse return false;
    if (get(m, "error")) |e| {
        s.addLog(str(get(e, "message")) orelse "error");
        if (q.kind == .rename or q.kind == .format or q.kind == .action) a.say(true, "{s}", .{str(get(e, "message")) orelse "The language server refused"});
        if (q.kind == .initialize) s.state = .failed;
        if (q.kind == .format) try formatted(a, q, null, s.utf16);
        return false;
    }
    const r = get(m, "result");
    switch (q.kind) {
        .initialize => {
            const caps = get(r, "capabilities");
            s.utf16 = !std.mem.eql(u8, str(get(caps, "positionEncoding")) orelse "utf-16", "utf-8");
            const table = [_]struct { []const u8, lsp.Kind }{ .{ "hoverProvider", .hover }, .{ "inlayHintProvider", .hints }, .{ "completionProvider", .completion }, .{ "definitionProvider", .definition }, .{ "referencesProvider", .references }, .{ "documentFormattingProvider", .format }, .{ "renameProvider", .rename }, .{ "signatureHelpProvider", .signature }, .{ "codeActionProvider", .actions }, .{ "documentSymbolProvider", .symbols }, .{ "workspaceSymbolProvider", .all_symbols }, .{ "documentHighlightProvider", .marks } };
            s.caps = .empty;
            for (table) |t| if (get(caps, t[0])) |x| if (x != .null and !(x == .bool and !x.bool)) s.caps.insert(t[1]);
            for ([_][]const u8{ "completionProvider", "codeActionProvider" }, [_]lsp.Kind{ .resolve, .action }) |name, kind| if (get(get(caps, name), "resolveProvider")) |x| if (x == .bool and x.bool) s.caps.insert(kind);
            // Either a number or an object.
            const how = get(caps, "textDocumentSync");
            s.partial = (int(how) orelse int(get(how, "change")) orelse 1) == 2;
            const book = get(caps, "notebookDocumentSync");
            s.notebooks = book != null and book.? == .object;
            a.gpa.free(s.version);
            s.version = try a.gpa.dupe(u8, str(get(get(r, "serverInfo"), "version")) orelse "");
            var tr: std.ArrayList(u8) = .empty;
            errdefer tr.deinit(a.gpa);
            for (arr(get(get(caps, "completionProvider"), "triggerCharacters"))) |x| if (str(x)) |t| if (t.len == 1) try tr.append(a.gpa, t[0]);
            a.gpa.free(s.triggers);
            s.triggers = try tr.toOwnedSlice(a.gpa);
            var calls: std.ArrayList(u8) = .empty;
            errdefer calls.deinit(a.gpa);
            for ([_][]const u8{ "triggerCharacters", "retriggerCharacters" }) |name| for (arr(get(get(caps, "signatureHelpProvider"), name))) |x| if (str(x)) |t| if (t.len == 1) try calls.append(a.gpa, t[0]);
            a.gpa.free(s.calls);
            s.calls = try calls.toOwnedSlice(a.gpa);
            s.state = .running;
            try s.notify("initialized", lsp.Empty{});
        },
        .hover => {
            const d = docOf(a, q.doc) orelse return false;
            if (d.version != q.version) return false;
            var t: std.ArrayList(u8) = .empty;
            defer t.deinit(a.gpa);
            try contents(a.gpa, get(r, "contents"), &t);
            const span = if (get(r, "range")) |x| rangeOf(d, x, s.utf16) else blk: {
                const w = d.wordAt(q.pos);
                break :blk .{ w.lo(), w.hi() };
            };
            const by_key = a.intel.card != null and a.intel.card.?.by_key;
            const from = a.look(if (by_key) a.p else a.hover_in orelse a.p);
            defer _ = a.look(from);
            if (!by_key) {
                // The mouse may have left meanwhile.
                if (pointedDoc(a) != d) return false;
                const aim: Aim = .at(a, d);
                defer aim.back();
                const at = a.textAt(d);
                if (at < span[0] or at > span[1]) return false;
            }
            try showCard(a, d, span, t.items, by_key);
        },
        .hints => {
            const d = docOf(a, q.doc) orelse return false;
            if (d.version != q.version) return false;
            d.hints.clearRetainingCapacity();
            _ = d.hint_arena.reset(.retain_capacity);
            const al = d.hint_arena.allocator();
            for (arr(r)) |h| {
                const p = get(h, "position");
                var t: std.ArrayList(u8) = .empty;
                const left = get(h, "paddingLeft");
                const right = get(h, "paddingRight");
                if (left != null and left.? == .bool and left.?.bool) try t.append(al, ' ');
                switch (get(h, "label") orelse continue) {
                    .string => |x| try t.appendSlice(al, x),
                    .array => |x| for (x.items) |part| try t.appendSlice(al, str(get(part, "value")) orelse ""),
                    else => continue,
                }
                if (right != null and right.? == .bool and right.?.bool) try t.append(al, ' ');
                var text = t.items;
                // Very long types would push the code out of sight.
                if (term.width(text) > 40) {
                    var n: usize = 0;
                    while (term.width(text[0..n]) < 38) n += term.decodeChar(text[n..]).len;
                    text = try std.mem.concat(al, u8, &.{ text[0..n], "…" });
                }
                for (text) |*c| if (c.* < ' ') {
                    c.* = ' ';
                };
                if (text.len == 0) continue;
                try d.hints.append(d.gpa, .{ .pos = offset(d, num(get(p, "line")), num(get(p, "character")), s.utf16), .text = text, .width = @intCast(term.width(text)) });
            }
            std.mem.sort(doc_mod.Hint, d.hints.items, {}, struct {
                fn less(_: void, x: doc_mod.Hint, y: doc_mod.Hint) bool {
                    return x.pos < y.pos;
                }
            }.less);
        },
        .completion => return completions(a, s, q, r, v),
        .resolve => {
            const c = &(a.intel.comp orelse return false);
            if (c.server != s or c.doc != q.doc or q.pos >= c.list.len or r == null or r.? != .object) return false;
            if (c.more) |old| old.deinit();
            c.more = v;
            c.more_of = q.pos;
            return true;
        },
        .late => {
            const d = docOf(a, q.doc) orelse return false;
            const l = a.intel.late;
            if (l.doc != d.uid or d.buf.len() < l.len or hashTo(a, d, l.len) != l.hash) return false;
            const edits = try convert(a, d, arr(get(r, "additionalTextEdits")), s.utf16);
            for (edits) |e| if (e.hi > l.len) return false;
            if (edits.len > 0) try d.change(edits);
        },
        .signature => try signature(a, q, r, s.utf16),
        .actions => return fixesArrived(a, s, q, r, v),
        .action => try perform(a, s, r orelse return false),
        .definition => {
            const d = docOf(a, q.doc) orelse return false;
            const one = switch (r orelse return false) {
                .array => |x| if (x.items.len > 0) x.items[0] else null,
                .object => r,
                else => null,
            } orelse {
                a.say(false, "No definition found", .{});
                return false;
            };
            // Also comes as a link with other names.
            const u = str(get(one, "uri")) orelse str(get(one, "targetUri")) orelse return false;
            const span = get(one, "range") orelse get(one, "targetSelectionRange") orelse return false;
            try remember(a, d);
            const to = try goTo(a, u) orelse return false;
            to.select(.at(rangeOf(to, span, s.utf16)[0]));
            to.reveal = .center;
        },
        .symbols => if (a.doc()) |d| if (d.uid == q.doc) try picker.answered(a, r, false, s.utf16),
        .marks => {
            const d = docOf(a, q.doc) orelse return false;
            const st = &a.intel.same;
            if (d.version != q.version or st.asked.pos != q.pos or st.asked.doc != q.doc) return false;
            st.list.clearRetainingCapacity();
            st.doc = d.uid;
            st.version = d.version;
            for (arr(r)) |x| if (st.list.items.len < 5000) try st.list.append(a.gpa, rangeOf(d, get(x, "range"), s.utf16));
        },
        .all_symbols => try picker.answered(a, r, true, s.utf16),
        .references => {
            clearPlaces(a, "References");
            for (arr(r)) |x| {
                const span = get(x, "range");
                const u = str(get(x, "uri")) orelse continue;
                const cell = cellOfUri(a, u);
                const al = a.intel.place_arena.allocator();
                const path = if (cell) |c| try al.dupe(u8, c.owner.?.path.?) else try lsp.pathOf(al, u) orelse continue;
                const from = get(span, "start");
                const to = get(span, "end");
                const col = num(get(from, "character"));
                try a.intel.places.append(a.gpa, .{ .path = path, .line = num(get(from, "line")), .col = col, .len = num(get(to, "character")) -| col, .text = "", .utf16 = s.utf16, .cell = if (cell) |c| c.uid else 0 });
            }
            if (a.intel.places.items.len == 0) {
                a.say(false, "No references found", .{});
                return false;
            }
            try readLines(a);
            try a.openPicker(.places);
        },
        .format => try formatted(a, q, r, s.utf16),
        .rename => {
            defer a.intel.seen.clearRetainingCapacity();
            const n = applyWorkspace(a, r, s.utf16) catch |e| {
                a.say(true, "Not renamed: {s}", .{refusal(e)});
                return false;
            };
            a.say(false, "Changed {d} place{s}", .{ n, if (n == 1) "" else "s" });
        },
        .other => {},
    }
    return false;
}
fn no(r: anyerror!void) !bool {
    try r;
    return false;
}

/// Hover text comes in three shapes.
fn contents(gpa: Allocator, v: ?Value, out: *std.ArrayList(u8)) !void {
    switch (v orelse return) {
        .string => |x| try out.appendSlice(gpa, x),
        .array => |x| for (x.items, 0..) |y, i| {
            if (i > 0) try out.appendSlice(gpa, "\n\n");
            try contents(gpa, y, out);
        },
        .object => |o| {
            const t = str(o.get("value")) orelse return;
            if (str(o.get("language"))) |l| try out.print(gpa, "```{s}\n{s}\n```", .{ l, t }) else try out.appendSlice(gpa, t);
        },
        else => {},
    }
}

// ---- errors ----------------------------------------------------------------

fn diagnostics(a: *App, s: *lsp.Server, p: ?Value) !void {
    const d = docOfUri(a, str(get(p, "uri")) orelse return) orelse return;
    const by: u1 = for (0..2) |i| {
        if (d.servers[i] == @as(?*anyopaque, @ptrCast(s))) break @intCast(i);
    } else return;
    // Meant for an older text; a newer list is on its way.
    if (int(get(p, "version"))) |v| if (v != d.version + 1) return;
    dropDiags(d, by);
    const al = d.diag_arena[by].allocator();
    for (arr(get(p, "diagnostics"))) |x| {
        const r = rangeOf(d, get(x, "range"), s.utf16);
        const text = try al.dupe(u8, str(get(x, "message")) orelse continue);
        var source = str(get(x, "source")) orelse s.name();
        if (str(get(x, "code"))) |c| source = try std.fmt.allocPrint(al, "{s} {s}", .{ source, c }) else source = try al.dupe(u8, source);
        try d.diags.append(d.gpa, .{ .lo = r[0], .hi = r[1], .level = @intCast(std.math.clamp(int(get(x, "severity")) orelse 1, 1, 4)), .text = text, .source = source, .by = by, .raw = try dupe(al, x) });
    }
    std.mem.sort(doc_mod.Diag, d.diags.items, {}, struct {
        fn less(_: void, x: doc_mod.Diag, y: doc_mod.Diag) bool {
            return x.lo < y.lo;
        }
    }.less);
}

pub fn levelColor(a: *const App, level: u8) Color {
    return switch (level) {
        1 => a.th.failure,
        2 => a.th.warn,
        3 => a.th.accent,
        else => a.th.dim,
    };
}
/// The worst problem in a file; 0 is none.
pub fn worst(a: *const App, path: []const u8) u8 {
    for (a.docs.items) |d| if (d.path != null and std.mem.eql(u8, d.path.?, path)) {
        const n = countOf(d);
        return if (n[0] > 0) 1 else if (n[1] > 0) 2 else 0;
    };
    return 0;
}

/// Errors and warnings in a file, all cells of a notebook together.
pub fn countOf(d: *const Doc) [2]usize {
    var n: [2]usize = .{ 0, 0 };
    if (d.note) |b| {
        for (b.cells.items) |c| for (countOf(c.doc), &n) |x, *y| {
            y.* += x;
        };
        return n;
    }
    for (d.diags.items) |x| if (x.level <= 2) {
        n[x.level - 1] += 1;
    };
    return n;
}
fn dropDiags(d: *Doc, by: u1) void {
    var n: usize = 0;
    for (d.diags.items) |x| if (x.by != by) {
        d.diags.items[n] = x;
        n += 1;
    };
    d.diags.items.len = n;
    _ = d.diag_arena[by].reset(.retain_capacity);
}
fn dupe(al: Allocator, v: Value) !Value {
    return switch (v) {
        .string => |x| .{ .string = try al.dupe(u8, x) },
        .number_string => |x| .{ .number_string = try al.dupe(u8, x) },
        .array => |x| blk: {
            var out: std.json.Array = .init(al);
            for (x.items) |y| try out.append(try dupe(al, y));
            break :blk .{ .array = out };
        },
        .object => |x| blk: {
            var out: std.json.ObjectMap = .empty;
            var it = x.iterator();
            while (it.next()) |e| try out.put(al, try al.dupe(u8, e.key_ptr.*), try dupe(al, e.value_ptr.*));
            break :blk .{ .object = out };
        },
        else => v,
    };
}

fn clearPlaces(a: *App, title: []const u8) void {
    a.intel.places.clearRetainingCapacity();
    _ = a.intel.place_arena.reset(.retain_capacity);
    a.intel.title = title;
}

fn readLines(a: *App) !void {
    const al = a.intel.place_arena.allocator();
    var path: []const u8 = "";
    var cell: usize = 0;
    var text: []const u8 = "";
    for (a.intel.places.items) |*p| {
        if (!std.mem.eql(u8, p.path, path) or p.cell != cell) {
            path = p.path;
            cell = p.cell;
            text = "";
            const open_doc = if (cell != 0) docOf(a, cell) else for (a.docs.items) |d| {
                if (d.path != null and !d.asleep and std.mem.eql(u8, d.path.?, path)) break d;
            } else null;
            if (open_doc) |d| text = d.buf.read(0, try al.alloc(u8, @min(d.buf.len(), size_limit)));
            if (text.len == 0 and cell == 0) text = Io.Dir.cwd().readFileAlloc(a.io, path, al, .limited(size_limit)) catch "";
        }
        var it = std.mem.splitScalar(u8, text, '\n');
        for (0..p.line) |_| _ = it.next();
        p.text = std.mem.trim(u8, it.next() orelse "", " \t\r");
    }
}

pub fn problems(a: *App) !void {
    clearPlaces(a, "Problems");
    const al = a.intel.place_arena.allocator();
    // Those of the file on screen come first.
    const front = a.file();
    for ([_]bool{ true, false }) |here| for (1..5) |level| {
        var it: Texts = .{ .a = a };
        while (it.next()) |d| {
            const file = d.owner orelse d;
            if ((file == front) != here) continue;
            for (d.diags.items) |x| if (x.level == level) {
                const lo = @min(x.lo, d.buf.len());
                const line = d.buf.lineOf(lo);
                const first = std.mem.findScalar(u8, x.text, '\n') orelse x.text.len;
                try a.intel.places.append(a.gpa, .{ .path = try al.dupe(u8, file.path orelse continue), .line = line, .col = lo - d.buf.lineStart(line), .len = 0, .text = try al.dupe(u8, x.text[0..first]), .level = x.level, .cell = if (d.owner != null) d.uid else 0 });
            };
        }
    };
    if (a.intel.places.items.len == 0) return a.say(false, "No problems in open files", .{});
    try a.openPicker(.places);
}

pub fn prevProblem(a: *App) void {
    const d = a.doc() orelse return;
    const here = d.main().head;
    var best: ?doc_mod.Diag = null;
    for (d.diags.items) |x| if (x.lo < here) {
        best = x;
    };
    if (best == null) {
        // In a notebook, the last one of an earlier cell.
        if (a.file()) |f| if (f.note) |n| {
            const count = n.cells.items.len;
            for (1..count + 1) |k| {
                const i = (n.sel + count - k % count) % count;
                const c = n.cells.items[i].doc;
                if (c.diags.items.len == 0) continue;
                const x = c.diags.items[c.diags.items.len - 1];
                n.sel = i;
                n.editing = true;
                n.seek = true;
                c.select(.at(x.lo));
                showCard(a, c, .{ x.lo, x.hi }, "", true) catch {};
                return;
            }
        };
        if (d.diags.items.len == 0) return a.say(false, "No problems in this file", .{});
        best = d.diags.items[d.diags.items.len - 1];
    }
    d.select(.at(best.?.lo));
    d.reveal = .center;
    showCard(a, d, .{ best.?.lo, best.?.hi }, "", true) catch {};
}
pub fn nextProblem(a: *App) void {
    var d = a.doc() orelse return;
    // In a notebook, go on to the next cell that has one.
    if (a.file()) |f| if (f.note) |n| {
        const here = d.main().head;
        const more = for (d.diags.items) |x| {
            if (d != f and x.lo > here) break true;
        } else false;
        const count = n.cells.items.len;
        if (!more) d = for (1..count + 1) |k| {
            const c = n.cells.items[(n.sel + k) % count];
            if (c.doc.diags.items.len == 0) continue;
            n.sel = (n.sel + k) % count;
            n.editing = true;
            n.seek = true;
            c.doc.select(.at(0));
            const x = c.doc.diags.items[0];
            c.doc.select(.at(x.lo));
            showCard(a, c.doc, .{ x.lo, x.hi }, "", true) catch {};
            return;
        } else return a.say(false, "No problems in this notebook", .{});
    };
    if (d.diags.items.len == 0) return a.say(false, "No problems in this file", .{});
    const here = d.main().head;
    const x = for (d.diags.items) |x| {
        if (x.lo > here) break x;
    } else d.diags.items[0];
    d.select(.at(x.lo));
    d.reveal = .center;
    showCard(a, d, .{ x.lo, x.hi }, "", true) catch {};
}

// ---- jumping ---------------------------------------------------------------

/// Show a file, or a cell of a notebook, and return its text.
fn goToPlace(a: *App, path: []const u8, cell: usize) !?*Doc {
    try a.openPath(path);
    const f = a.file() orelse return null;
    if (f.path == null or !std.mem.eql(u8, f.path.?, path)) return null;
    const n = f.note orelse return f;
    if (cell == 0 or f.view != .notebook) return f;
    for (n.cells.items, 0..) |c, i| if (c.doc.uid == cell) {
        n.sel = i;
        n.editing = true;
        n.seek = true;
        return c.doc;
    };
    return null;
}
fn goTo(a: *App, u: []const u8) !?*Doc {
    if (cellOfUri(a, u)) |c| {
        const path = try a.gpa.dupe(u8, c.owner.?.path orelse return null);
        defer a.gpa.free(path);
        return goToPlace(a, path, c.uid);
    }
    const path = try lsp.pathOf(a.gpa, u) orelse return null;
    defer a.gpa.free(path);
    return goToPlace(a, path, 0);
}

/// Remember this spot for "Go back".
pub fn remember(a: *App, d: *Doc) !void {
    const p = (d.owner orelse d).path orelse return;
    const t = &a.intel.trail;
    if (t.items.len >= 100) a.gpa.free(t.orderedRemove(0).path);
    const own = try a.gpa.dupe(u8, p);
    errdefer a.gpa.free(own);
    try t.append(a.gpa, .{ .path = own, .pos = d.main().head, .cell = if (d.owner != null) d.uid else 0 });
}
pub fn back(a: *App) !void {
    const x = a.intel.trail.pop() orelse return a.say(false, "Nowhere to go back to", .{});
    defer a.gpa.free(x.path);
    const d = try goToPlace(a, x.path, x.cell) orelse return;
    d.select(.at(x.pos));
    d.reveal = .center;
}

pub fn visit(a: *App, p: Place) !void {
    if (a.doc()) |d| try remember(a, d);
    const d = try goToPlace(a, p.path, p.cell) orelse return;
    d.select(.{ .anchor = offset(d, p.line, p.col, p.utf16), .head = offset(d, p.line, p.col + p.len, p.utf16) });
    d.reveal = .center;
}

/// Ask about the place at `pos`.
pub fn ask(a: *App, kind: lsp.Kind, pos: usize) !void {
    return askIn(a, a.doc() orelse return, kind, pos);
}
fn askIn(a: *App, d: *Doc, kind: lsp.Kind, pos: usize) !void {
    const quiet = kind == .hover or kind == .signature or kind == .completion;
    const s = serverFor(a, d, kind) orelse {
        if (quiet) return;
        const any = serverAt(d, 0) orelse serverAt(d, 1) orelse return a.say(false, "No language server is running for this file", .{});
        return a.say(false, "{s} cannot do that", .{any.name()});
    };
    const u = try uriOf(a.gpa, d);
    defer a.gpa.free(u);
    const doc: struct { uri: []const u8 } = .{ .uri = u };
    const at = position(d, pos, s.utf16);
    const about: lsp.About = .{ .doc = d.uid, .version = d.version, .pos = pos };
    switch (kind) {
        .hover => try s.request(kind, "textDocument/hover", about, .{ .textDocument = doc, .position = at }),
        .signature => {
            try s.request(kind, "textDocument/signatureHelp", about, .{ .textDocument = doc, .position = at });
            a.intel.sig_on = true;
        },
        .definition => try s.request(kind, "textDocument/definition", about, .{ .textDocument = doc, .position = at }),
        .references => try s.request(kind, "textDocument/references", about, .{ .textDocument = doc, .position = at, .context = .{ .includeDeclaration = true } }),
        .completion => try s.request(kind, "textDocument/completion", about, .{ .textDocument = doc, .position = at }),
        .format => try s.request(kind, "textDocument/formatting", about, .{ .textDocument = doc, .options = .{ .tabSize = d.indent, .insertSpaces = !d.tabs } }),
        else => {},
    }
}

/// Ask for the names in the file, or for those in the project that fit.
/// False when there is nobody to ask.
pub fn symbols(a: *App, fitting: ?[]const u8) !bool {
    if (fitting) |q| {
        const s = blk: {
            if (a.doc()) |d| if (serverFor(a, d, .all_symbols)) |s| break :blk s;
            for (a.intel.client.servers.items) |s| if (s.state == .running and s.caps.contains(.all_symbols)) break :blk s;
            a.say(false, "No running language server can list the names in a project", .{});
            return false;
        };
        try s.request(.all_symbols, "workspace/symbol", .{}, .{ .query = q });
        return true;
    }
    const d = a.doc() orelse return false;
    const s = serverFor(a, d, .symbols) orelse return false;
    const u = try uriOf(a.gpa, d);
    defer a.gpa.free(u);
    try s.request(.symbols, "textDocument/documentSymbol", .{ .doc = d.uid, .version = d.version }, .{ .textDocument = .{ .uri = u } });
    return true;
}

pub fn rename(a: *App, name: []const u8) !void {
    const d = a.doc() orelse return;
    const s = serverFor(a, d, .rename) orelse return;
    const u = try uriOf(a.gpa, d);
    defer a.gpa.free(u);
    try noteVersions(a);
    try s.request(.rename, "textDocument/rename", .{ .doc = d.uid, .version = d.version }, .{ .textDocument = .{ .uri = u }, .position = position(d, d.main().head, s.utf16), .newName = name });
}
pub fn canRename(a: *App) bool {
    return serverFor(a, a.doc() orelse return false, .rename) != null;
}

// ---- changes from servers --------------------------------------------------

/// Note every text's version before asking a server to change some.
fn noteVersions(a: *App) !void {
    a.intel.seen.clearRetainingCapacity();
    var it: Texts = .{ .a = a };
    while (it.next()) |d| try a.intel.seen.append(a.gpa, .{ .doc = d.uid, .version = d.version });
}
fn refusal(e: anyerror) []const u8 {
    return switch (e) {
        error.Stale => "the text has changed since; try again",
        error.ReadOnly => "a file it would change is read-only here",
        error.OverlappingEdits => "the language server's changes overlap",
        error.Unsupported => "it wants to create, move or delete files, which is not supported",
        else => @errorName(e),
    };
}

/// A server's edits in the order of the text, checked but not applied.
fn convert(a: *App, d: *Doc, list: []const Value, utf16: bool) ![]const doc_mod.Edit {
    const al = a.frame.allocator();
    var edits: std.ArrayList(doc_mod.Edit) = .empty;
    for (list) |x| {
        const r = rangeOf(d, get(x, "range"), utf16);
        const t = str(get(x, "newText")) orelse continue;
        // Formatters like to send the whole file; keep the cursor where it is
        // by touching only the part that differs.
        var lo = r[0];
        var hi = r[1];
        var new = t;
        if (hi - lo > 200) {
            const q = differ(d.buf.read(lo, try al.alloc(u8, hi - lo)), new);
            hi = lo + q.old;
            lo += q.lo;
            new = new[q.lo..q.new];
        }
        if (lo == hi and new.len == 0) continue;
        try edits.append(al, .{ .lo = lo, .hi = hi, .text = new });
    }
    std.mem.sort(doc_mod.Edit, edits.items, {}, struct {
        fn less(_: void, x: doc_mod.Edit, y: doc_mod.Edit) bool {
            return x.lo < y.lo;
        }
    }.less);
    // Overlapping edits are against the rules, and would garble the text.
    for (edits.items[@min(1, edits.items.len)..], 0..) |e, i| if (e.lo < edits.items[i].hi) return error.OverlappingEdits;
    return edits.items;
}

fn applyEdits(a: *App, d: *Doc, list: []const Value, utf16: bool) !usize {
    if (d.binary or d.image != null) return 0;
    const edits = try convert(a, d, list, utf16);
    if (edits.len > 0) try d.change(edits);
    return edits.len;
}

fn applyWorkspace(a: *App, edit: ?Value, utf16: bool) !usize {
    const was = a.file();
    const view = a.p;
    const al = a.frame.allocator();
    const Job = struct { uri: []const u8, version: ?i64, edits: std.ArrayList(Value) = .empty, doc: *Doc = undefined, ready: []const doc_mod.Edit = &.{} };
    var jobs: std.ArrayList(Job) = .empty;
    const Add = struct {
        fn add(l: *std.ArrayList(Job), gpa: Allocator, u: []const u8, version: ?i64, edits: []const Value) !void {
            // All edits of a file are for the same text, however they are split.
            const j = for (l.items) |*j| {
                if (std.mem.eql(u8, j.uri, u)) break j;
            } else blk: {
                try l.append(gpa, .{ .uri = u, .version = version });
                break :blk &l.items[l.items.len - 1];
            };
            try j.edits.appendSlice(gpa, edits);
        }
    };
    const list = arr(get(edit, "documentChanges"));
    for (list) |x| {
        const u = str(get(get(x, "textDocument"), "uri")) orelse return error.Unsupported;
        try Add.add(&jobs, al, u, int(get(get(x, "textDocument"), "version")), arr(get(x, "edits")));
    }
    if (list.len == 0) if (get(edit, "changes")) |c| if (c == .object) {
        var it = c.object.iterator();
        while (it.next()) |e| try Add.add(&jobs, al, e.key_ptr.*, null, arr(e.value_ptr.*));
    };
    // First see that every part still fits; then change all or nothing.
    defer if (was) |d| if (view.indexOf(d)) |i| {
        view.front = i;
    };
    for (jobs.items) |*j| {
        j.doc = docOfUri(a, j.uri) orelse blk: {
            // Files that are not open are opened, so that nothing changes unseen.
            const path = try lsp.pathOf(a.gpa, j.uri) orelse return error.Unsupported;
            defer a.gpa.free(path);
            if (j.version != null and j.version.? > 1) return error.Stale;
            try a.openPath(path);
            break :blk docOfUri(a, j.uri) orelse return error.CannotOpen;
        };
        const d = j.doc;
        if (d.asleep) try a.wake(d);
        if (d.binary or d.image != null or d.buf.indexing()) return error.ReadOnly;
        if (j.version) |v| if (v != d.version + 1) return error.Stale;
        if (j.version == null) for (a.intel.seen.items) |x| if (x.doc == d.uid and x.version != d.version) return error.Stale;
        j.ready = try convert(a, d, j.edits.items, utf16);
    }
    var n: usize = 0;
    for (jobs.items) |j| if (j.ready.len > 0) {
        try j.doc.change(j.ready);
        n += j.ready.len;
    };
    return n;
}

/// Format before saving. False when there is nobody to do it.
pub fn formatFirst(a: *App, d: *Doc) !bool {
    if (!a.set.format_on_save or a.intel.save_doc != 0 or a.doc() != d or d.path == null) return false;
    if (serverFor(a, d, .format) == null) return false;
    a.intel.save_doc = d.uid;
    a.intel.save_until = a.t.now() + 2000;
    try ask(a, .format, 0);
    return true;
}
fn formatted(a: *App, q: lsp.Pending, r: ?Value, utf16: bool) !void {
    const saving = a.intel.save_doc == q.doc;
    if (saving) a.intel.save_doc = 0;
    const d = docOf(a, q.doc) orelse return;
    if (d.version == q.version) {
        const n = applyEdits(a, d, arr(r), utf16) catch 0;
        if (!saving) a.say(false, "{s}", .{if (n > 0) "Formatted" else "Already formatted"});
    }
    if (saving) {
        _ = try a.save(d, false);
    }
}

// ---- completion ------------------------------------------------------------

fn wordStart(d: *const Doc, pos: usize) usize {
    var p = pos;
    while (p > 0) {
        const c = d.buf.byte(p - 1) orelse break;
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c < 0x80) break;
        p -= 1;
    }
    return p;
}

/// Ask for the list by hand.
pub fn suggest(a: *App) !void {
    const d = a.doc() orelse return;
    if (quietServer(d, .completion) == null) return a.say(false, "No language server knows this text", .{});
    a.intel.closeComp(a.gpa);
    try ask(a, .completion, d.main().head);
}

/// After typing `s`: open, narrow or close the list.
pub fn typed(a: *App, s: []const u8) !void {
    a.intel.closeCard(a.gpa);
    const d = a.doc() orelse return;
    if (!a.set.lsp or d.sels.items.len > 1) return a.intel.closeComp(a.gpa);
    const c = s[s.len - 1];
    if (quietServer(d, .signature)) |srv| if (a.intel.sig != null or (a.set.parameters and std.mem.findScalar(u8, srv.calls, c) != null)) try ask(a, .signature, d.main().head);
    if (!a.set.completion) return a.intel.closeComp(a.gpa);
    const word = std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
    if (a.intel.comp) |*x| {
        if (word and wordStart(d, d.main().head) == x.from) {
            if (x.partial) try ask(a, .completion, d.main().head);
            return narrow(a);
        }
        a.intel.closeComp(a.gpa);
    }
    const srv = quietServer(d, .completion) orelse return;
    const trigger = std.mem.findScalar(u8, srv.triggers, c) != null;
    // Numbers are not names.
    const first = d.buf.byte(wordStart(d, d.main().head)) orelse 0;
    if (!trigger and (!word or std.ascii.isDigit(first))) return;
    // Nothing useful inside comments and strings, except after a trigger.
    if (!trigger and inText(a, d)) return;
    try ask(a, .completion, d.main().head);
}

fn inText(a: *App, d: *Doc) bool {
    const pos = d.main().head;
    const line = d.buf.lineOf(pos);
    const start = d.buf.lineStart(line);
    if (pos == start or pos - start > doc_mod.lex_limit) return false;
    const kinds = a.frame.allocator().alloc(syntax.Kind, doc_mod.lex_limit) catch return false;
    var tmp: [doc_mod.lex_limit]u8 = undefined;
    const s = d.buf.read(start, tmp[0 .. pos - start]);
    _ = syntax.line(d.lang, d.stateAt(line), s, kinds);
    return kinds[s.len - 1] == .comment or kinds[s.len - 1] == .string;
}

/// The text got shorter, or the cursor moved.
pub fn moved(a: *App) void {
    const d = a.doc() orelse {
        a.intel.closeComp(a.gpa);
        return a.intel.closeSig(a.gpa);
    };
    const head = d.main().head;
    if (a.intel.fixes) |f| if (f.doc != d.uid or f.pos != head) a.intel.closeFixes(a.gpa);
    if (a.intel.sig) |c| {
        if (c.doc != d.uid or d.buf.lineOf(head) != d.buf.lineOf(@min(c.pos, d.buf.len()))) a.intel.closeSig(a.gpa) //
        else if (c.pos != head and (d.version != d.sent or head != c.pos)) ask(a, .signature, head) catch {};
        if (a.intel.sig) |*x| x.pos = head;
    }
    const c = &(a.intel.comp orelse return);
    if (d.uid != c.doc or head < c.from or wordStart(d, head) != c.from or (head == c.from and c.asked != c.from)) return a.intel.closeComp(a.gpa);
    narrow(a) catch a.intel.closeComp(a.gpa);
}

fn completions(a: *App, s: *lsp.Server, q: lsp.Pending, r: ?Value, v: std.json.Parsed(Value)) !bool {
    const d = docOf(a, q.doc) orelse return false;
    if (a.doc() != d or a.focus != .code) return false;
    const head = d.main().head;
    const from = wordStart(d, head);
    // Typing went on elsewhere since the question.
    if (from != wordStart(d, @min(q.pos, d.buf.len())) or head < q.pos) return false;
    const list = if (r != null and r.? == .array) r.?.array.items else arr(get(r, "items"));
    a.intel.closeComp(a.gpa);
    if (list.len == 0) return false;
    const partial = get(r, "isIncomplete");
    a.intel.comp = .{ .parsed = v, .list = list, .doc = d.uid, .from = from, .asked = q.pos, .server = s, .partial = partial != null and partial.? == .bool and partial.?.bool };
    // From here on the list owns the message, even if it closes at once.
    narrow(a) catch a.intel.closeComp(a.gpa);
    return true;
}

fn hashTo(a: *App, d: *const Doc, len: usize) u64 {
    const s = a.gpa.alloc(u8, len) catch return 0;
    defer a.gpa.free(s);
    return std.hash.Wyhash.hash(1, d.buf.read(0, s));
}

/// Fetch what the list left out about the chosen entry.
fn learn(a: *App) !void {
    const c = &(a.intel.comp orelse return);
    if (c.row >= c.items.items.len) return;
    const i = c.items.items[c.row].index;
    if (c.more_of == i or c.more_asked == i or !c.server.caps.contains(.resolve) or get(c.list[i], "documentation") != null) return;
    c.more_asked = i;
    try c.server.request(.resolve, "completionItem/resolve", .{ .doc = c.doc, .pos = i }, c.list[i]);
}

fn filterText(v: Value) []const u8 {
    return str(get(v, "filterText")) orelse str(get(v, "label")) orelse "";
}

fn narrow(a: *App) !void {
    const c = &(a.intel.comp orelse return);
    const d = a.doc() orelse return;
    var tmp: [200]u8 = undefined;
    const word = d.buf.read(c.from, tmp[0..@min(d.main().head -| c.from, tmp.len)]);
    c.items.clearRetainingCapacity();
    for (c.list, 0..) |v, i| {
        const t = filterText(v);
        var score = files.fuzzy(word, t) orelse continue;
        if (std.mem.startsWith(u8, t, word)) score += 100 else if (std.ascii.startsWithIgnoreCase(t, word)) score += 60;
        if (word.len == 0) score = 0;
        try c.items.append(a.gpa, .{ .index = i, .score = score });
    }
    // Nothing left to say when the only offer is what has been typed.
    const same = c.items.items.len == 1 and std.mem.eql(u8, filterText(c.list[c.items.items[0].index]), word);
    if (c.items.items.len == 0 or same) return a.intel.closeComp(a.gpa);
    std.mem.sort(Item, c.items.items, c.list, struct {
        fn less(l: []const Value, x: Item, y: Item) bool {
            if (x.score != y.score) return x.score > y.score;
            const p = str(get(l[x.index], "sortText")) orelse filterText(l[x.index]);
            const q = str(get(l[y.index], "sortText")) orelse filterText(l[y.index]);
            return switch (std.mem.order(u8, p, q)) {
                .lt => true,
                .gt => false,
                .eq => x.index < y.index,
            };
        }
    }.less);
    c.row = 0;
    c.top = 0;
    c.scroll = 0;
    try learn(a);
}

/// A place in a snippet where something is to be filled in.
const Stop = struct { n: u32, lo: usize, hi: usize };

/// Turn `foo(${1:a}, $2)` into text and the places to fill in, in their order.
fn plain(gpa: Allocator, s: []const u8, out: *std.ArrayList(u8), stops: *std.ArrayList(Stop)) !void {
    var i: usize = 0;
    // Places that are still open, for `}`; a plain brace is not one.
    var open_stops: [8]usize = undefined;
    var depth: usize = 0;
    while (i < s.len) {
        if (s[i] == '\\' and i + 1 < s.len) {
            try out.append(gpa, s[i + 1]);
            i += 2;
            continue;
        }
        if (s[i] == '}' and depth > 0) {
            depth -= 1;
            stops.items[open_stops[depth]].hi = out.items.len;
            i += 1;
            continue;
        }
        if (s[i] != '$' or i + 1 >= s.len) {
            try out.append(gpa, s[i]);
            i += 1;
            continue;
        }
        const brace = s[i + 1] == '{';
        var j = i + 1 + @as(usize, @intFromBool(brace));
        const from = j;
        while (j < s.len and std.ascii.isDigit(s[j])) j += 1;
        if (j == from) {
            try out.append(gpa, '$');
            i += 1;
            continue;
        }
        const n = std.fmt.parseInt(u32, s[from..j], 10) catch 0;
        try stops.append(gpa, .{ .n = n, .lo = out.items.len, .hi = out.items.len });
        if (brace and j < s.len and s[j] == ':') {
            if (depth < open_stops.len) {
                open_stops[depth] = stops.items.len - 1;
                depth += 1;
            }
            j += 1;
        } else if (brace) {
            // Choices: take the first.
            if (j < s.len and s[j] == '|') {
                j += 1;
                while (j < s.len and s[j] != ',' and s[j] != '|') : (j += 1) try out.append(gpa, s[j]);
                stops.items[stops.items.len - 1].hi = out.items.len;
            }
            while (j < s.len and s[j] != '}') j += 1;
            j = @min(j + 1, s.len);
        }
        i = j;
    }
    // The same number twice means the same text; the first will do. Number
    // zero is where it all ends.
    var k: usize = 0;
    for (stops.items, 0..) |x, at| {
        const again = for (stops.items[0..at]) |y| {
            if (y.n == x.n) break true;
        } else false;
        if (again) continue;
        stops.items[k] = x;
        k += 1;
    }
    stops.items.len = k;
    std.mem.sort(Stop, stops.items, {}, struct {
        fn less(_: void, x: Stop, y: Stop) bool {
            return x.n -% 1 < y.n -% 1;
        }
    }.less);
}

/// A function is written with its brackets, and with the cursor in between
/// if it takes anything. The names of its parameters are left out, except in Zig.
fn asCall(gpa: Allocator, d: *Doc, v: Value, lo: usize, hi: usize, out: *std.ArrayList(u8), stops: *std.ArrayList(Stop)) !void {
    switch (int(get(v, "kind")) orelse 0) {
        2, 3 => {}, // methods and functions
        else => return,
    }
    const calling = [_][]const u8{ "Zig", "Rust", "C", "C++", "Go", "TypeScript", "JavaScript", "Python", "Java", "Lua", "Svelte" };
    for (calling) |x| {
        if (std.mem.eql(u8, d.lang.name, x)) break;
    } else return;
    const paren = std.mem.findScalar(u8, out.items, '(');
    const name = std.mem.trimEnd(u8, out.items[0 .. paren orelse out.items.len], " ");
    if (name.len == 0) return;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c < 0x80 and std.mem.findScalar(u8, "_@!.:$", c) == null) return;
    var takes = true;
    if (paren) |o| {
        // More than a call, such as a body.
        if (std.mem.trimEnd(u8, out.items, " ;")[std.mem.trimEnd(u8, out.items, " ;").len - 1] != ')') return;
        const end = std.mem.findScalarLast(u8, out.items, ')').?;
        takes = std.mem.trim(u8, out.items[o + 1 .. end], " ").len > 0;
        for (stops.items) |x| takes = takes or (x.lo > o and x.hi <= end);
    } else for ([_]?[]const u8{ str(get(get(v, "labelDetails"), "detail")), str(get(v, "label")), str(get(v, "detail")) }) |x| {
        const t = x orelse continue;
        const o = std.mem.findScalar(u8, t, '(') orelse continue;
        takes = !std.mem.startsWith(u8, t[o..], "()");
        break;
    }
    // In Zig the parameters stay, as places to fill in one after another.
    if (paren != null and std.mem.eql(u8, d.lang.name, "Zig") and d.buf.byte(hi) != '(') return;
    const size = name.len;
    out.shrinkRetainingCapacity(size);
    stops.clearRetainingCapacity();
    // Names in imports and decorators are not calls, and one can be there.
    const next = d.buf.byte(hi) orelse 0;
    if (next == '(') return;
    const start = d.buf.lineStart(d.buf.lineOf(lo));
    var tmp: [512]u8 = undefined;
    const line = std.mem.trimStart(u8, d.buf.read(start, tmp[0..@min(lo - start, tmp.len)]), " \t");
    for ([_][]const u8{ "import ", "from ", "use ", "pub use ", "#include" }) |x| if (std.mem.startsWith(u8, line, x)) return;
    if (std.mem.eql(u8, d.lang.name, "Python") and std.mem.startsWith(u8, line, "@")) return;
    try out.appendSlice(gpa, "()");
    if (takes) try stops.append(gpa, .{ .n = 1, .lo = size + 1, .hi = size + 1 });
}

fn accept(a: *App, i: usize) !void {
    const c = &(a.intel.comp orelse return);
    defer a.intel.closeComp(a.gpa);
    const d = a.doc() orelse return;
    if (i >= c.items.items.len or d.uid != c.doc) return;
    const index = c.items.items[i].index;
    const v = c.list[index];
    const edit = get(v, "textEdit");
    const raw = str(get(edit, "newText")) orelse str(get(v, "insertText")) orelse str(get(v, "label")) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a.gpa);
    var stops: std.ArrayList(Stop) = .empty;
    defer stops.deinit(a.gpa);
    if ((int(get(v, "insertTextFormat")) orelse 1) == 2) try plain(a.gpa, raw, &out, &stops) else try out.appendSlice(a.gpa, raw);
    const utf16 = c.server.utf16;
    const head = d.main().head;
    // Replace what has been typed, and as much around it as the server says.
    // Its range is for the text as it was when asked; since then only the
    // word at the cursor has changed.
    var lo = c.from;
    var hi = head;
    if (get(edit, "range") orelse get(edit, "replace")) |r| {
        const line = d.buf.lineOf(c.from);
        const s = get(r, "start");
        const e = get(r, "end");
        if (num(get(s, "line")) == line) lo = @min(offset(d, line, num(get(s, "character")), utf16), c.from);
        const asked = position(d, @min(c.asked, d.buf.len()), utf16);
        if (num(get(e, "line")) == line and num(get(e, "character")) > asked.character and c.asked <= head) hi = offset(d, line, position(d, head, utf16).character + num(get(e, "character")) - asked.character, utf16);
    }
    // In the middle of a word, what follows may be part of the new one.
    if (hi == head) {
        var tmp: [200]u8 = undefined;
        const after = d.buf.read(head, &tmp);
        var n: usize = 0;
        while (n < after.len and (std.ascii.isAlphanumeric(after[n]) or after[n] == '_' or after[n] >= 0x80)) n += 1;
        if (n > 0 and std.mem.endsWith(u8, out.items, after[0..n])) hi += n;
    }
    if (a.set.call_brackets) try asCall(a.gpa, d, v, lo, hi, &out, &stops);
    const more = c.entry(index);
    const extra = convert(a, d, arr(get(more, "additionalTextEdits") orelse get(v, "additionalTextEdits")), utf16) catch &.{};
    var before: isize = 0;
    for (extra) |x| if (x.hi <= lo) {
        before += @as(isize, @intCast(x.text.len)) - @as(isize, @intCast(x.hi - x.lo));
    };
    try d.complete(.{ .lo = lo, .hi = hi, .text = out.items }, extra);
    const base: usize = @intCast(@as(isize, @intCast(lo)) + before);
    if (stops.items.len > 0) {
        d.stops.clearRetainingCapacity();
        d.stop = 0;
        for (stops.items) |x| try d.stops.append(d.gpa, .{ .anchor = base + x.lo, .head = base + x.hi });
        // Whatever comes last, Tab ends up behind the new text.
        if (stops.items[stops.items.len - 1].n != 0) try d.stops.append(d.gpa, .at(base + out.items.len));
        d.select(d.stops.items[0]);
        if (d.stops.items.len == 1) d.stops.clearRetainingCapacity();
    }
    // Imports may only be known to a second question.
    if (extra.len == 0 and c.more_of != index and c.server.caps.contains(.resolve)) {
        a.intel.late = .{ .doc = d.uid, .len = base, .hash = hashTo(a, d, base) };
        try c.server.request(.late, "completionItem/resolve", .{ .doc = d.uid }, v);
    }
    if (a.set.parameters and out.items.len > 0 and std.mem.findScalar(u8, out.items, '(') != null) try ask(a, .signature, d.main().head);
}

/// Keys that belong to the list while it is open. True when used.
pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    const st = &a.intel;
    if (st.menu) return menuKey(a, code, mods);
    if (st.fixes) |*f| {
        const n = f.list.items.len;
        if (code == key.escape) {
            st.closeFixes(a.gpa);
            return true;
        }
        if (n > 0 and mods.none()) switch (code) {
            key.up => {
                f.row = (f.row + n - 1) % n;
                return true;
            },
            key.down => {
                f.row = (f.row + 1) % n;
                return true;
            },
            key.enter, key.tab => {
                try useFix(a, f.row);
                return true;
            },
            else => {},
        };
        st.closeFixes(a.gpa);
    }
    if (code == key.escape and st.comp == null and (st.card != null or st.sig != null)) {
        st.closeCard(a.gpa);
        st.closeSig(a.gpa);
        return true;
    }
    if (st.comp) |*c| {
        const n = c.items.items.len;
        // The documentation beside the list.
        if (mods.ctrl and !mods.alt and !mods.shift and (code == key.up or code == key.down)) {
            c.scroll = @max(c.scroll + (if (code == key.up) -a.t.ch else a.t.ch) * 3, 0);
            return true;
        }
        if (mods.none()) {
            const was = c.row;
            switch (code) {
                key.escape => st.closeComp(a.gpa),
                key.up => c.row = (c.row + n - 1) % n,
                key.down => c.row = (c.row + 1) % n,
                key.page_up => c.row -|= 8,
                key.page_down => c.row = @min(c.row + 8, n - 1),
                key.enter, key.tab => {
                    try accept(a, c.row);
                    return true;
                },
                else => return false,
            }
            if (st.comp) |*x| if (x.row != was) {
                x.scroll = 0;
                try learn(a);
            };
            return true;
        }
    }
    // Then Tab goes on to the next thing to fill in.
    if (code == key.tab and !mods.ctrl and !mods.alt) if (a.doc()) |d| if (d.stops.items.len > 0) return d.nextStop(mods.shift);
    return false;
}

// ---- calls and fixes -------------------------------------------------------

/// Is there a bracket before `pos` that is still open?
fn inCall(d: *const Doc, pos: usize) bool {
    var tmp: [8 * 1024]u8 = undefined;
    const from = pos -| tmp.len;
    const before = d.buf.read(from, tmp[0 .. pos - from]);
    var i = before.len;
    var depth: usize = 0;
    while (i > 0) {
        i -= 1;
        switch (before[i]) {
            ')', ']', '}' => depth += 1,
            '(' => if (depth == 0) return true else {
                depth -= 1;
            },
            '[', '{' => depth -|= 1,
            ';' => if (depth == 0) return false,
            else => {},
        }
    }
    return false;
}

fn signature(a: *App, q: lsp.Pending, r: ?Value, utf16: bool) !void {
    const asked = a.intel.sig_on;
    a.intel.closeSig(a.gpa);
    const d = docOf(a, q.doc) orelse return;
    if (!asked or a.doc() != d or d.version != q.version or a.focus != .code or !inCall(d, d.main().head)) return;
    const list = arr(get(r, "signatures"));
    if (list.len == 0) return;
    const s = list[@min(num(get(r, "activeSignature")), list.len - 1)];
    const text = str(get(s, "label")) orelse return;
    const active = get(s, "activeParameter") orelse get(r, "activeParameter");
    const params = arr(get(s, "parameters"));
    var lo: usize = 0;
    var hi: usize = 0;
    var about: std.ArrayList(u8) = .empty;
    errdefer about.deinit(a.gpa);
    if (active == null or active.? == .integer) if (num(active) < params.len) {
        const p = params[num(active)];
        switch (get(p, "label") orelse Value{ .null = {} }) {
            .string => |x| if (std.mem.find(u8, text, x)) |i| {
                lo = i;
                hi = i + x.len;
            },
            .array => |x| if (x.items.len == 2) {
                lo = column(text, num(x.items[0]), utf16);
                hi = @max(column(text, num(x.items[1]), utf16), lo);
            },
            else => {},
        }
        try contents(a.gpa, get(p, "documentation"), &about);
    };
    a.intel.sig = .{ .doc = d.uid, .pos = d.main().head, .text = try a.gpa.dupe(u8, text), .lo = lo, .hi = hi, .about = try about.toOwnedSlice(a.gpa) };
}
/// Labels are counted in UTF-16 units, whatever was agreed for texts.
fn column(s: []const u8, n: usize, _: bool) usize {
    var i: usize = 0;
    var k: usize = 0;
    while (i < s.len and k < n) {
        const c = term.decodeChar(s[i..]);
        i += c.len;
        k += if (c.cp >= 0x10000) 2 else 1;
    }
    return i;
}

/// What the servers can do about the code at the cursor.
pub fn offers(a: *App) !void {
    const d = a.doc() orelse return;
    a.intel.closeFixes(a.gpa);
    a.intel.closeCard(a.gpa);
    const sel = d.main();
    var n: usize = 0;
    if (serverAt(d, 0) == null and serverAt(d, 1) == null) return a.say(false, "No language server offers changes here", .{});
    try push(a, d);
    for (0..2) |i| if (serverAt(d, i)) |s| if (s.caps.contains(.actions)) {
        const al = a.frame.allocator();
        var about: std.ArrayList(Value) = .empty;
        for (d.diags.items) |x| if (x.by == i and x.lo <= sel.hi() and x.hi >= sel.lo()) try about.append(al, x.raw);
        const u = try uriOf(a.gpa, d);
        defer a.gpa.free(u);
        try s.request(.actions, "textDocument/codeAction", .{ .doc = d.uid, .version = d.version, .pos = sel.head }, .{ .textDocument = .{ .uri = u }, .range = Span{ .start = position(d, sel.lo(), s.utf16), .end = position(d, sel.hi(), s.utf16) }, .context = .{ .diagnostics = about.items, .triggerKind = 1 } });
        n += 1;
    };
    if (n == 0) return a.say(false, "No language server offers changes here", .{});
    try noteVersions(a);
    a.intel.fixes = .{ .doc = d.uid, .pos = sel.head, .waiting = n };
}
fn fixesArrived(a: *App, s: *lsp.Server, q: lsp.Pending, r: ?Value, v: std.json.Parsed(Value)) !bool {
    const f = &(a.intel.fixes orelse return false);
    if (f.doc != q.doc or f.pos != q.pos) return false;
    f.waiting -|= 1;
    const list = arr(r);
    if (list.len == 0) {
        if (f.waiting == 0 and f.list.items.len == 0) {
            a.intel.closeFixes(a.gpa);
            a.say(false, "Nothing to change here", .{});
        }
        return false;
    }
    const kept = try a.gpa.create(Kept);
    kept.* = .{ .json = v, .used = 0 };
    f.kept.append(a.gpa, kept) catch |e| {
        a.gpa.destroy(kept);
        return e;
    };
    for (list) |x| {
        if (get(x, "disabled") != null) continue;
        try f.list.append(a.gpa, .{ .server = s, .parsed = kept, .value = x, .title = str(get(x, "title")) orelse continue });
    }
    // The likely ones first: fixes, then the rest.
    std.mem.sort(Fix, f.list.items, {}, struct {
        fn rank(x: Fix) u8 {
            const p = get(x.value, "isPreferred");
            if (p != null and p.? == .bool and p.?.bool) return 0;
            return if (std.mem.startsWith(u8, str(get(x.value, "kind")) orelse "", "quickfix")) 1 else 2;
        }
        fn less(_: void, x: Fix, y: Fix) bool {
            return rank(x) < rank(y);
        }
    }.less);
    return true;
}
fn useFix(a: *App, i: usize) !void {
    const f = &(a.intel.fixes orelse return);
    if (i >= f.list.items.len) return;
    const x = f.list.items[i];
    defer a.intel.closeFixes(a.gpa);
    if (get(x.value, "edit") == null and get(x.value, "command") == null and x.server.caps.contains(.action)) return x.server.request(.action, "codeAction/resolve", .{ .doc = f.doc }, x.value);
    try perform(a, x.server, x.value);
}
fn perform(a: *App, s: *lsp.Server, v: Value) !void {
    if (get(v, "edit")) |e| if (e != .null) {
        const n = applyWorkspace(a, e, s.utf16) catch |x| return a.say(true, "Not changed: {s}", .{refusal(x)});
        a.say(false, "Changed {d} place{s}", .{ n, if (n == 1) "" else "s" });
    };
    // Either a command itself, or an action that also has one.
    const c = get(v, "command") orelse return;
    const name = str(c) orelse str(get(c, "command")) orelse return;
    const args = get(if (c == .string) v else c, "arguments");
    // Its edits come as a request of their own.
    try noteVersions(a);
    try s.request(.other, "workspace/executeCommand", .{}, .{ .command = name, .arguments = args });
}

// ---- documentation ---------------------------------------------------------

fn pointed(a: *App) !void {
    const from = a.look(a.hover_in orelse a.p);
    defer _ = a.look(from);
    const d = pointedDoc(a) orelse return;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const pos = a.textAt(d);
    const w = d.wordAt(pos);
    // Only on the text itself, not beside it.
    const over = pos < d.buf.len() and (d.buf.byte(@min(pos, d.buf.len() - 1)) orelse '\n') != '\n';
    if (!over) return;
    if (a.intel.card) |c| if (c.doc == d.uid and pos >= c.lo and pos <= c.hi) return;
    for (d.diags.items) |x| if (pos >= x.lo and pos <= x.hi) {
        try showCard(a, d, .{ @min(x.lo, w.lo()), @max(x.hi, w.hi()) }, "", false);
        break;
    };
    const c = d.buf.byte(w.lo()) orelse return;
    if (std.ascii.isAlphanumeric(c) or c == '_' or c == '@' or c >= 0x80) try askIn(a, d, .hover, w.lo());
}

pub fn atCursor(a: *App) !void {
    const d = a.doc() orelse return;
    const w = d.wordAt(d.main().head);
    try showCard(a, d, .{ w.lo(), w.hi() }, "", true);
    try ask(a, .hover, d.main().head);
}

fn showCard(a: *App, d: *Doc, span: [2]usize, text: []const u8, by_key: bool) !void {
    a.intel.closeCard(a.gpa);
    const problem = for (d.diags.items) |x| {
        if (x.lo <= span[1] and x.hi >= span[0]) break true;
    } else false;
    if (std.mem.trim(u8, text, " \n").len == 0 and !problem) {
        if (by_key) a.intel.card = .{ .doc = d.uid, .lo = span[0], .hi = span[1], .text = try a.gpa.dupe(u8, ""), .by_key = true, .view = a.p.slot };
        return;
    }
    a.intel.card = .{ .doc = d.uid, .lo = span[0], .hi = span[1], .text = try a.gpa.dupe(u8, text), .by_key = by_key, .view = a.p.slot };
}

/// The text under the mouse, which can be a cell that is not being edited.
fn pointedDoc(a: *App) ?*Doc {
    return switch (a.hover orelse return null) {
        .code => a.doc(),
        .note => |x| if (x == .cell) notebook.pointedAt(a, x.cell) else null,
        else => null,
    };
}
/// Makes places on the screen mean places in `d` for a while.
const Aim = struct {
    a: *App,
    d: *Doc,
    code: ui.Box,
    gutter: i32,
    top: usize,
    skip: usize,

    fn at(a: *App, d: *Doc) Aim {
        const x: Aim = .{ .a = a, .d = d, .code = a.p.code, .gutter = a.p.gutter, .top = d.top, .skip = d.skip };
        if (a.doc() != d) if (notebook.boxOf(a, d)) |b| {
            a.p.code = b;
            a.p.gutter = 2;
            d.top = 0;
            d.skip = 0;
        };
        return x;
    }
    fn back(x: Aim) void {
        x.a.p.code = x.code;
        x.a.p.gutter = x.gutter;
        x.d.top = x.top;
        x.d.skip = x.skip;
    }
};
/// The text a card is about, if it is on the screen.
fn cardDoc(a: *App) ?*Doc {
    const d = docOf(a, (a.intel.card orelse return null).doc) orelse return null;
    return if (a.doc() == d or notebook.boxOf(a, d) != null) d else null;
}

/// The mouse moved: maybe ask what it is on, maybe drop the card.
pub fn mouseMoved(a: *App) bool {
    const st = &a.intel;
    st.rested = a.t.now();
    const c = st.card orelse return false;
    if (c.by_key) return false;
    // Room to travel from the word to the card.
    const near = st.card_box.inset(-1.5 * a.t.ch);
    if (st.card_box.w > 0 and near.contains(a.mouse.x, a.mouse.y)) return false;
    if (pointedDoc(a)) |d| {
        const aim: Aim = .at(a, d);
        defer aim.back();
        const pos = a.textAt(d);
        if (d.uid == c.doc and pos >= c.lo and pos <= c.hi) return false;
    }
    st.closeCard(a.gpa);
    return true;
}

pub fn wheel(a: *App, up: bool) bool {
    if (a.intel.comp) |*c| {
        if (c.side.w > 0 and c.side.contains(a.mouse.x, a.mouse.y)) {
            c.scroll = @max(c.scroll + (if (up) -a.t.ch else a.t.ch) * 2, 0);
            return true;
        }
        if (up) c.row -|= 3 else c.row = @min(c.row + 3, c.items.items.len -| 1);
        learn(a) catch {};
        return true;
    }
    if (a.intel.card) |*c| if (a.intel.card_box.contains(a.mouse.x, a.mouse.y)) {
        c.scroll = @max(c.scroll + (if (up) -a.t.ch else a.t.ch) * 2, 0);
        return true;
    };
    return false;
}

pub fn click(a: *App, act: Act) !void {
    const c = &a.intel.client;
    const list = c.servers.items;
    switch (act) {
        .servers => {
            a.intel.menu = !a.intel.menu;
            a.intel.menu_at = null;
        },
        .server => |i| a.intel.menu_at = i,
        .log => |i| {
            a.intel.menu = false;
            if (i < list.len) try openLog(a, list[i]);
        },
        // These stay open, to show what comes of it.
        .restart => |i| if (i < list.len) restart(a, list[i]),
        .stop => |i| if (i < list.len) {
            detach(a, list[i]);
            list[i].stop();
        },
        .restart_all => restartAll(a),
        .stop_all => for (list) |s| {
            detach(a, s);
            s.stop();
        },
        .settings => {
            a.intel.menu = false;
            try a.command(.settings);
        },
        .item => |i| try accept(a, i),
        .fix => |i| try useFix(a, i),
        .problems => try problems(a),
        .card, .nothing => {},
    }
}

fn restart(a: *App, s: *lsp.Server) void {
    detach(a, s);
    s.stop();
    s.crashes = 0;
    a.intel.client.launch(s) catch |e| {
        s.state = .failed;
        a.say(true, "Cannot start {s}: {s}", .{ s.name(), @errorName(e) });
    };
}
pub fn restartAll(a: *App) void {
    // One may have been installed meanwhile.
    a.intel.client.missing = .empty;
    for (a.intel.client.servers.items) |s| restart(a, s);
}
pub fn openLog(a: *App, s: *lsp.Server) !void {
    try a.showText(s.name(), if (s.log.items.len > 0) s.log.items else "Nothing yet.\n");
}
pub fn anyLog(a: *App) !void {
    if (a.doc()) |d| for (0..2) |i| if (serverAt(d, i)) |s| return openLog(a, s);
    const l = a.intel.client.servers.items;
    if (l.len == 0) return a.say(false, "No language server is running", .{});
    try openLog(a, l[0]);
}

// ---- drawing ---------------------------------------------------------------

/// Text with a little Markdown, laid out in pixels.
pub const Flow = struct {
    /// How far to the right anything goes.
    far: f32 = 0,
    a: *App,
    r: Rect,
    y: f32,
    size: f32,
    dry: bool,
    fg: Color,
    dim: Color,

    fn text(f: *Flow, face: gui.FaceName, x: f32, w: f32, h: f32, color: Color, s: []const u8) void {
        if (!f.dry) _ = f.a.g.text(f.a, face, f.size, .{ .x = x, .y = f.y, .w = w + f.size, .h = h }, .left, color, s);
    }

    fn code(f: *Flow, lang: *const syntax.Lang, src: []const u8) void {
        const a = f.a;
        const h = @round(f.size * 1.5);
        const cw = a.g.width(.code, f.size, "0");
        const cols: usize = @intFromFloat(@max(@floor(f.r.w / cw), 8));
        var state: syntax.State = .{};
        const kinds = a.frame.allocator().alloc(syntax.Kind, doc_mod.lex_limit) catch return;
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, src, "\n "), '\n');
        while (it.next()) |l0| {
            const l = l0[0..@min(l0.len, doc_mod.lex_limit)];
            state = syntax.line(lang, state, l, kinds);
            var col: usize = 0;
            var i: usize = 0;
            while (i < l.len) {
                // One colour at a time.
                var j = i;
                var n: usize = 0;
                while (j < l.len and (j == i or kinds[j] == kinds[i]) and col + n < cols) {
                    j += term.decodeChar(l[j..]).len;
                    n += 1;
                }
                if (n == 0) {
                    f.y += h;
                    col = 2;
                    continue;
                }
                const style = a.codeStyle(kinds[i]);
                f.far = @max(f.far, f.r.x + cw * @as(f32, @floatFromInt(col + n)));
                f.text(if (style.italic) .italic else .code, f.r.x + cw * @as(f32, @floatFromInt(col)), cw * @as(f32, @floatFromInt(n)), h, style.fg, l[i..j]);
                col += n;
                i = j;
            }
            f.y += h;
        }
    }

    fn prose(f: *Flow, s: []const u8, indent: f32, face0: gui.FaceName) void {
        const a = f.a;
        const h = @round(f.size * 1.55);
        var x = f.r.x + indent;
        var face = face0;
        var i: usize = 0;
        var mono = false;
        var link = false;
        while (i < s.len) {
            if (s[i] == '`') {
                mono = !mono;
                i += 1;
                continue;
            }
            if (!mono) {
                if (std.mem.startsWith(u8, s[i..], "**")) {
                    face = if (face == .bold) .ui else .bold;
                    i += 2;
                    continue;
                }
                if (s[i] == '\\' and i + 1 < s.len and std.ascii.isPrint(s[i + 1]) and !std.ascii.isAlphanumeric(s[i + 1])) i += 1 //
                else if (s[i] == '[' and std.mem.find(u8, s[i..], "](") != null) {
                    link = true;
                    i += 1;
                    continue;
                } else if (link and std.mem.startsWith(u8, s[i..], "](")) {
                    link = false;
                    i = (std.mem.findScalarPos(u8, s, i, ')') orelse s.len - 1) + 1;
                    continue;
                }
            }
            // A word, with the space after it.
            var j = i + term.decodeChar(s[i..]).len;
            while (j < s.len and s[j - 1] != ' ' and s[j] != '`' and !(!mono and (std.mem.startsWith(u8, s[j..], "**") or s[j] == '[' or (link and s[j] == ']') or s[j] == '\\'))) j += term.decodeChar(s[j..]).len;
            var word = s[i..j];
            const fc: gui.FaceName = if (mono) .code else face;
            var w = a.g.width(fc, f.size, word);
            const bare = a.g.width(fc, f.size, std.mem.trimEnd(u8, word, " "));
            if (x + bare > f.r.right() and x > f.r.x + indent) {
                f.y += h;
                x = f.r.x + indent;
            }
            if (bare > f.r.w - indent) {
                // Longer than a whole line.
                const n = @max(a.g.faces.getPtrConst(fc).fit(f.size, word, f.r.w - indent), term.decodeChar(word).len);
                word = word[0..n];
                j = i + n;
                w = a.g.width(fc, f.size, word);
            }
            f.text(fc, x, w, h, if (link) a.th.accent else if (mono) a.th.kinds[@backingInt(syntax.Kind.string)] else f.fg, word);
            if (link and !f.dry) a.g.shape(.{ .x = x, .y = f.y + h * 0.84, .w = w, .h = 1 }, 0, a.th.accent.mix(a.th.pop, 0.4));
            f.far = @max(f.far, x + bare);
            x += w;
            i = j;
        }
        f.y += h;
    }

    const most_columns = 12;
    /// The cells of a row such as `| a | b |`.
    fn cells(l: []const u8, out: *[most_columns][]const u8) usize {
        const t = std.mem.trim(u8, l, " \r");
        var n: usize = 0;
        var i: usize = 1;
        var from: usize = 1;
        while (i <= t.len and n < out.len) : (i += 1) {
            if (i < t.len and (t[i] != '|' or t[i - 1] == '\\')) continue;
            if (i < t.len or std.mem.trim(u8, t[@min(from, t.len)..], " ").len > 0) {
                out[n] = std.mem.trim(u8, t[@min(from, t.len)..i], " ");
                n += 1;
            }
            from = i + 1;
        }
        return n;
    }
    /// `s` begins with the line below the names of the columns.
    fn ruled(s: []const u8) bool {
        const l = std.mem.trim(u8, s[0 .. std.mem.findScalar(u8, s, '\n') orelse s.len], " \r");
        return l.len > 2 and l[0] == '|' and std.mem.findScalar(u8, l, '-') != null and std.mem.findNone(u8, l, "|-: ") == null;
    }
    /// A table with lines around its cells.
    fn table(f: *Flow, src: []const u8) void {
        const a = f.a;
        const al = a.frame.allocator();
        const u = window.unit(a);
        const px = @round(6 * u);
        const py = @round(f.size * 0.13);
        const Row = struct { c: [most_columns][]const u8, n: usize };
        var list: std.ArrayList(Row) = .empty;
        var it = std.mem.splitScalar(u8, src, '\n');
        var i: usize = 0;
        while (it.next()) |l| : (i += 1) {
            if (i == 1) continue;
            var r: Row = .{ .c = undefined, .n = 0 };
            r.n = cells(l, &r.c);
            if (r.n > 0) list.append(al, r) catch return;
        }
        if (list.items.len == 0) return;
        const n = list.items[0].n;
        var wide: [most_columns]f32 = @splat(2 * px);
        var sum: f32 = 1;
        for (0..n) |k| {
            for (list.items, 0..) |r, j| if (k < r.n) {
                var probe: Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = 1e6, .h = 0 }, .y = 0, .size = f.size, .dry = true, .fg = f.fg, .dim = f.dim };
                probe.prose(r.c[k], 0, if (j == 0) .bold else .ui);
                wide[k] = @max(wide[k], @ceil(probe.far) + 2 * px + 2);
            };
            sum += wide[k];
        }
        // Too wide: the wide columns give, and their text goes on below.
        if (sum > f.r.w) {
            const fair = f.r.w / @as(f32, @floatFromInt(n));
            var fixed: f32 = 0;
            var loose: f32 = 0;
            for (wide[0..n]) |w| if (w <= fair) {
                fixed += w;
            } else {
                loose += w;
            };
            for (wide[0..n]) |*w| if (w.* > fair) {
                w.* = @floor(w.* * @max(f.r.w - 1 - fixed, fair) / loose);
            };
            sum = 1;
            for (wide[0..n]) |w| sum += w;
        }
        f.far = @max(f.far, f.r.x + sum);
        const keep = f.r;
        const far = f.far;
        const dry = f.dry;
        defer {
            f.r = keep;
            f.far = far;
            f.dry = dry;
        }
        var tall = al.alloc(f32, list.items.len) catch return;
        var total: f32 = 1;
        const top = f.y;
        f.dry = true;
        for (list.items, 0..) |r, j| {
            tall[j] = 0;
            var x = keep.x;
            for (0..@min(n, r.n)) |k| {
                f.y = 0;
                f.r = .{ .x = x + px, .y = 0, .w = wide[k] - 2 * px, .h = 0 };
                f.prose(r.c[k], 0, if (j == 0) .bold else .ui);
                tall[j] = @max(tall[j], f.y);
                x += wide[k];
            }
            tall[j] += 2 * py;
            total += tall[j];
        }
        if (!dry) {
            a.g.box(.{ .x = keep.x, .y = top, .w = sum, .h = total }, 6 * u, a.th.border, a.th.pop);
            var x = keep.x;
            for (wide[0..n -| 1]) |w| {
                x += w;
                a.g.shape(.{ .x = x, .y = top, .w = 1, .h = total }, 0, a.th.border);
            }
            f.dry = false;
            var y = top;
            for (list.items, 0..) |r, j| {
                if (j > 0) a.g.shape(.{ .x = keep.x, .y = y, .w = sum, .h = 1 }, 0, a.th.border);
                x = keep.x;
                for (0..@min(n, r.n)) |k| {
                    f.y = y + py;
                    f.r = .{ .x = x + px, .y = 0, .w = wide[k] - 2 * px, .h = 0 };
                    f.prose(r.c[k], 0, if (j == 0) .bold else .ui);
                    x += wide[k];
                }
                y += tall[j];
            }
        }
        f.y = top + total;
    }

    pub fn markdown(f: *Flow, s: []const u8, lang0: *const syntax.Lang) void {
        var it = std.mem.splitScalar(u8, s, '\n');
        var gap = false;
        var first = true;
        var para: std.ArrayList(u8) = .empty;
        const al = f.a.frame.allocator();
        while (true) {
            const l0 = it.next();
            const l = std.mem.trimEnd(u8, l0 orelse "", " \r");
            const t = std.mem.trimStart(u8, l, " ");
            const fence = std.mem.startsWith(u8, t, "```");
            const head = std.mem.startsWith(u8, t, "#") and std.mem.findScalar(u8, t[0..@min(t.len, 7)], ' ') != null;
            const item = std.mem.startsWith(u8, t, "- ") or std.mem.startsWith(u8, t, "* ");
            const rule = t.len >= 3 and std.mem.findNone(u8, t, "-") == null;
            const grid = t.len > 1 and t[0] == '|' and ruled(it.rest());
            if (para.items.len > 0 and (t.len == 0 or fence or head or item or rule or grid)) {
                if (gap and !first) f.y += f.size * 0.5;
                f.prose(para.items, 0, .ui);
                para = .empty;
                gap = true;
                first = false;
            }
            if (l0 == null) return;
            if (t.len == 0) {
                gap = true;
                continue;
            }
            if (!fence and !head and !item and !rule and !grid) {
                if (para.items.len > 0) para.append(al, ' ') catch return;
                para.appendSlice(al, t) catch return;
                continue;
            }
            if (gap and !first) f.y += f.size * 0.5;
            first = false;
            gap = false;
            if (grid) {
                const from = @intFromPtr(l0.?.ptr) - @intFromPtr(s.ptr);
                var end = from + l0.?.len;
                while (it.peek()) |q| {
                    if (!std.mem.startsWith(u8, std.mem.trimStart(u8, q, " "), "|")) break;
                    end = @intFromPtr(q.ptr) - @intFromPtr(s.ptr) + q.len;
                    _ = it.next();
                }
                f.table(s[from..end]);
                gap = true;
            } else if (fence) {
                const start = it.index orelse return;
                var end = start;
                while (it.next()) |q| {
                    if (std.mem.startsWith(u8, std.mem.trimStart(u8, q, " "), "```")) break;
                    end = it.index orelse s.len;
                }
                f.code(langOf(t[3..]) orelse lang0, s[start..end]);
                gap = true;
            } else if (head) {
                f.prose(std.mem.trimStart(u8, t, "# "), 0, .bold);
            } else if (item) {
                if (!f.dry) _ = f.a.g.text(f.a, .ui, f.size, .{ .x = f.r.x + f.size * 0.3, .y = f.y, .w = f.size, .h = @round(f.size * 1.55) }, .left, f.dim, "•");
                f.prose(t[2..], f.size * 1.2, .ui);
            } else {
                if (!f.dry) f.a.g.shape(.{ .x = f.r.x, .y = f.y + f.size * 0.3, .w = f.r.w, .h = 1 }, 0, f.a.th.border);
                f.y += f.size * 0.7;
            }
        }
    }
};

fn langOf(name: []const u8) ?*const syntax.Lang {
    for (&syntax.langs) |*l| {
        if (name.len > 0 and (std.ascii.eqlIgnoreCase(l.name, name) or std.mem.eql(u8, lsp.languageId(l.name, ""), name))) return l;
        for (l.files) |e| if (e.len > 1 and e[0] == '.' and std.mem.eql(u8, e[1..], name)) return l;
    }
    return null;
}

pub fn draw(a: *App) void {
    const st = &a.intel;
    st.card_box = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    if (a.focus != .code) {
        st.closeComp(a.gpa);
        // Pointing at code also works from the sidebar.
        if (a.focus != .tree and a.focus != .git) st.closeCard(a.gpa);
        st.closeSig(a.gpa);
        st.closeFixes(a.gpa);
        if (a.focus != .tree) st.menu = false;
    }
    const fixes = st.fixes != null and st.fixes.?.list.items.len > 0;
    // Fonts are only looked up once there is something to draw.
    const pixels = (st.comp != null or st.card != null or st.sig != null or fixes or st.menu) and a.g.ready(a);
    if (st.sig != null) if (pixels) drawSig(a) else plainSig(a);
    if (fixes) (if (pixels) drawFixes(a) else plainFixes(a)) //
    else if (st.comp != null) (if (pixels) drawList(a) else plainList(a)) //
    else if (st.card) |c| {
        // Over the view that has the word.
        const from = a.look(for (a.views.items) |v| {
            if (v.slot == c.view) break v;
        } else a.p);
        defer _ = a.look(from);
        if (pixels) drawCard(a) else plainCard(a);
    }
    if (st.menu) if (pixels) drawMenu(a) else plainMenu(a);
}

/// The cell where a position is on screen.
fn cellOf(a: *App, d: *Doc, pos: usize) ?[2]i32 {
    var w: folding.Walk = .init(d, d.top);
    const at = @min(pos, d.buf.len());
    while (w.next()) |p| {
        if (p.y >= d.skip + @as(usize, @intCast(@max(a.p.code.h, 0)))) break;
        if (p.y < d.skip or !p.has(at)) continue;
        const col = folding.colOn(d, p, at);
        if (col < d.left) return null;
        return .{ a.p.code.x + a.p.gutter + @as(i32, @intCast(col - d.left)), a.p.code.y + @as(i32, @intCast(p.y - d.skip)) };
    }
    return null;
}

/// Room for a box of this size next to a spot in the text.
fn beside(a: *App, at: [2]i32, w: f32, h: f32, above: bool) Rect {
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const x = a.p.text.x + @as(f32, @floatFromInt(at[0])) * a.p.text.cw;
    const y = a.p.text.y + @as(f32, @floatFromInt(at[1])) * a.p.text.ch;
    const up = y - h - 4;
    const down = y + a.p.text.ch + 4;
    const over = if (above) up >= 0 or down + h > H else down + h > H and up >= 0;
    return .{ .x = @round(std.math.clamp(x - a.p.text.cw, 4, @max(W - w - 4, 4))), .y = @round(std.math.clamp(if (over) up else down, 2, @max(H - h - 2, 2))), .w = w, .h = h };
}

fn drawCard(a: *App) void {
    const st = &a.intel;
    const c = &st.card.?;
    const d = cardDoc(a) orelse return;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const at = cellOf(a, d, c.lo) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const pad = 14 * u;
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    // As wide as the text needs, within reason.
    const most = @min(660 * u, W - 8 - 2 * pad);
    var flow: Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = most, .h = 0 }, .y = 0, .size = window.textSize(a), .dry = true, .fg = f.pop.mix(f.fg, 0.88), .dim = f.dim };
    cardBody(&flow, d, c);
    const w = @min(@ceil(flow.far) + 1, most);
    flow.r.w = w;
    flow.y = 0;
    cardBody(&flow, d, c);
    const full = flow.y;
    if (full < 1) return;
    const h = @round(@min(full + 2 * pad * 0.8, H * 0.45));
    // Right at the word, above it if there is room, as in Zed.
    var before: usize = 0;
    for (d.hints.items) |x| if (x.pos == c.lo) {
        before += x.width;
    };
    const word_x = a.p.text.x + @as(f32, @floatFromInt(at[0] + @as(i32, @intCast(before)))) * a.p.text.cw;
    const word_y = a.p.text.y + @as(f32, @floatFromInt(at[1])) * a.p.text.ch;
    const view = a.px(a.p.box);
    const under = word_y - h < view.y;
    const box: Rect = .{ .x = @round(std.math.clamp(word_x, 4, @max(W - w - 2 * pad - 8, 4))), .y = @round(if (under) @min(word_y + a.p.text.ch, @max(H - h - 2, 2)) else word_y - h), .w = w + 2 * pad, .h = h };
    st.card_box = box;
    a.g.surface(a, box, 8 * u);
    a.g.hit(box, .{ .intel = .card });
    c.scroll = @min(c.scroll, @max(full + 1.6 * pad - h, 0));
    a.g.clip = box.inset(2);
    flow.dry = false;
    flow.r.x = box.x + pad;
    flow.y = @round(box.y + pad * 0.8 - c.scroll);
    cardBody(&flow, d, c);
    a.g.clip = gui.everywhere;
    if (full + 1.6 * pad > h + 2) {
        const k = h / (full + 1.6 * pad);
        a.g.shape(.{ .x = box.right() - 6 * u, .y = box.y + 4 * u + (h - 8 * u) * (c.scroll / (full + 1.6 * pad)), .w = 3 * u, .h = (h - 8 * u) * k }, 1.5 * u, f.pop.mix(f.fg, 0.25));
    }
}
fn cardBody(f: *Flow, d: *Doc, c: *const Card) void {
    const a = f.a;
    var any = false;
    for (d.diags.items) |x| {
        if (x.lo > c.hi or x.hi < c.lo) continue;
        any = true;
        const u = window.unit(a);
        if (!f.dry) a.g.sym(a, if (x.level == 1) .failure else if (x.level == 2) .warning else .info, .{ .x = f.r.x, .y = f.y, .w = 17 * u, .h = f.size * 1.55 }, 16 * u, levelColor(a, x.level));
        const sw = a.g.width(.ui, f.size * 0.86, x.source);
        if (!f.dry) _ = a.g.text(a, .ui, f.size * 0.86, .{ .x = f.r.right() - sw - 1, .y = f.y, .w = sw + 2, .h = f.size * 1.55 }, .left, f.dim, x.source);
        const r = f.r;
        const far = f.far;
        f.far = 0;
        f.r = .{ .x = r.x + 24 * u, .y = r.y, .w = r.w - 34 * u - sw, .h = r.h };
        var it = std.mem.splitScalar(u8, x.text, '\n');
        while (it.next()) |l| if (l.len > 0) f.prose(l, 0, .ui);
        f.r = r;
        f.far = @max(far, f.far + 10 * u + sw + 1);
        f.y += f.size * 0.3;
    }
    if (std.mem.trim(u8, c.text, " \n").len == 0) return;
    if (any) {
        if (!f.dry) a.g.shape(.{ .x = f.r.x, .y = f.y + f.size * 0.2, .w = f.r.w, .h = 1 }, 0, a.th.border);
        f.y += f.size * 0.8;
    }
    f.markdown(c.text, d.lang);
}

const Look = struct { gui.Sym, syntax.Kind, []const u8 };
/// An icon and a colour for each kind of completion, and a letter for
/// terminals without pictures.
fn lookOf(kind: i64) Look {
    return switch (kind) {
        2, 3 => .{ .function, .func, "ƒ" },
        4 => .{ .function, .type, "ƒ" },
        5, 10 => .{ .tag, .property, "p" },
        6 => .{ .variable, .variable, "x" },
        7, 22 => .{ .box, .type, "T" },
        8 => .{ .blocks, .type, "I" },
        9 => .{ .package, .string, "m" },
        17 => .{ .file, .string, "m" },
        19 => .{ .folder, .string, "m" },
        13 => .{ .list, .type, "E" },
        20 => .{ .list, .constant, "e" },
        12, 21 => .{ .pi, .constant, "c" },
        14 => .{ .key, .keyword, "k" },
        15 => .{ .snippet, .string, "s" },
        else => .{ .text, .text, "·" },
    };
}

fn oneLine(a: *App, s: []const u8) []const u8 {
    const out = a.frame.allocator().dupe(u8, s[0..@min(s.len, 160)]) catch return "";
    for (out) |*c| if (c.* < ' ') {
        c.* = ' ';
    };
    return out;
}

/// A label with the letters that were typed standing out.
fn marked(a: *App, r: Rect, size: f32, color: Color, label: []const u8, word: []const u8) f32 {
    var x = r.x;
    var i: usize = 0;
    var q: usize = 0;
    // Prefer the letters in a row, as the ranking does.
    const whole_at = if (word.len > 0) std.ascii.findIgnoreCase(label, word) else null;
    while (i < label.len and x < r.right()) {
        var on = false;
        var j = i;
        while (j < label.len) {
            const n = term.decodeChar(label[j..]).len;
            const hit = if (whole_at) |w| j >= w and j < w + word.len else q < word.len and std.ascii.toLower(label[j]) == std.ascii.toLower(word[q]);
            if (j == i) on = hit else if (hit != on) break;
            if (hit) q += 1;
            j += n;
        }
        x += a.g.text(a, .code, size, .{ .x = x, .y = r.y, .w = r.right() - x, .h = r.h }, .left, if (on) a.th.accent else color, label[i..j]);
        i = j;
    }
    return x - r.x;
}

fn drawList(a: *App) void {
    const c = &a.intel.comp.?;
    const d = a.doc() orelse return;
    const at = cellOf(a, d, c.from) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const small = size * 0.86;
    const quiet = f.pop.mix(f.fg, 0.6);
    const rh = @round(28 * u);
    const n = @min(c.items.items.len, 11);
    if (c.row < c.top) c.top = c.row;
    if (c.row >= c.top + n) c.top = c.row + 1 - n;
    c.top = @min(c.top, c.items.items.len - n);
    var w: f32 = 260 * u;
    for (c.items.items[c.top..][0..n]) |i| {
        const v = c.list[i.index];
        w = @max(w, a.g.width(.code, size, str(get(v, "label")) orelse "") + @min(a.g.width(.code, small, sideNote(a, v)), 220 * u) + 72 * u);
    }
    w = @round(@min(w, 540 * u));
    const box = beside(a, at, w, rh * @as(f32, @floatFromInt(n)) + 10 * u, a.intel.sig != null and false);
    a.g.surface(a, box, 7 * u);
    a.g.hit(box, .{ .intel = .nothing });
    var tmp: [200]u8 = undefined;
    const word = d.buf.read(c.from, tmp[0..@min(d.main().head -| c.from, tmp.len)]);
    for (c.items.items[c.top..][0..n], c.top..) |it, i| {
        const v = c.list[it.index];
        const q: Rect = .{ .x = box.x + 5 * u, .y = box.y + 5 * u + rh * @as(f32, @floatFromInt(i - c.top)), .w = w - 10 * u, .h = rh };
        const on = i == c.row;
        if (on) a.g.shape(q, 5 * u, f.pop.mix(f.accent, 0.24)) else if (a.hovered(.{ .intel = .{ .item = i } })) a.g.shape(q, 5 * u, f.pop.mix(f.fg, 0.07));
        a.g.hit(q, .{ .intel = .{ .item = i } });
        const look = lookOf(int(get(v, "kind")) orelse 0);
        a.g.sym(a, look[0], .{ .x = q.x + 6 * u, .y = q.y, .w = 18 * u, .h = rh }, 16 * u, f.kinds[@backingInt(look[1])]);
        const x = q.x + 31 * u;
        const label = str(get(v, "label")) orelse "";
        const more = str(get(get(v, "labelDetails"), "detail")) orelse "";
        const tags = arr(get(v, "tags"));
        const old = tags.len > 0 and num(tags[0]) == 1;
        var used = marked(a, .{ .x = x, .y = q.y, .w = q.right() - x - 6 * u, .h = rh }, size, if (old) quiet else if (on) f.fg else f.pop.mix(f.fg, 0.88), label, word);
        if (old) a.g.shape(.{ .x = x, .y = @round(q.y + rh / 2), .w = used, .h = 1 }, 0, quiet);
        if (more.len > 0) used += a.g.text(a, .code, size, .{ .x = x + used, .y = q.y, .w = q.right() - x - used - 6 * u, .h = rh }, .left, quiet, oneLine(a, more));
        const note = sideNote(a, v);
        if (note.len > 0) _ = a.g.text(a, .code, small, .{ .x = x + used + 18 * u, .y = q.y, .w = q.right() - x - used - 26 * u, .h = rh }, .right, quiet, note);
    }
    if (c.items.items.len > n) {
        const total: f32 = @floatFromInt(c.items.items.len);
        const track = box.h - 12 * u;
        a.g.shape(.{ .x = box.right() - 5 * u, .y = box.y + 6 * u + track * @as(f32, @floatFromInt(c.top)) / total, .w = 3 * u, .h = @max(track * @as(f32, @floatFromInt(n)) / total, 12 * u) }, 1.5 * u, f.pop.mix(f.fg, 0.28));
    }
    // What the chosen one is about, beside the list.
    c.side.w = 0;
    const v = c.entry(c.items.items[c.row].index);
    var doc: std.ArrayList(u8) = .empty;
    contents(a.frame.allocator(), get(v, "documentation"), &doc) catch return;
    const detail = str(get(v, "detail")) orelse "";
    if (std.mem.trim(u8, doc.items, " \n").len == 0 and a.g.width(.code, small, detail) < 190 * u) return;
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const pw = @min(440 * u, @max(W - box.right() - 14 * u, box.x - 14 * u));
    if (pw < 220 * u) return;
    const x = if (box.right() + 6 * u + pw < W) box.right() + 6 * u else box.x - 6 * u - pw;
    var flow: Flow = .{ .a = a, .r = .{ .x = x + 14 * u, .y = 0, .w = pw - 28 * u, .h = 0 }, .y = 0, .size = size * 0.94, .dry = true, .fg = f.pop.mix(f.fg, 0.88), .dim = quiet };
    listBody(&flow, d, detail, doc.items);
    const full = flow.y + 22 * u;
    const h = @round(@min(full, @min(@max(box.h, 320 * u), H - box.y - 4)));
    const side: Rect = .{ .x = x, .y = box.y, .w = pw, .h = h };
    c.side = side;
    c.scroll = std.math.clamp(c.scroll, 0, @max(full - h, 0));
    a.g.surface(a, side, 7 * u);
    a.g.hit(side, .{ .intel = .nothing });
    a.g.clip = side.inset(2);
    flow.dry = false;
    flow.y = @round(side.y + 10 * u - c.scroll);
    listBody(&flow, d, detail, doc.items);
    a.g.clip = gui.everywhere;
    if (full > h + 1) a.g.shape(.{ .x = side.right() - 5 * u, .y = side.y + 4 * u + (h - 8 * u) * c.scroll / full, .w = 3 * u, .h = (h - 8 * u) * h / full }, 1.5 * u, f.pop.mix(f.fg, 0.28));
}
/// Where an entry comes from, or else its type.
fn sideNote(a: *App, v: Value) []const u8 {
    return oneLine(a, str(get(get(v, "labelDetails"), "description")) orelse str(get(v, "detail")) orelse "");
}

/// The call around the cursor, with the parameter that is next in colour.
fn drawSig(a: *App) void {
    const c = &a.intel.sig.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const most = @min(640 * u, W - 40 * u);
    const cw = a.g.width(.code, size, "0");
    const rh = @round(size * 1.55);
    const cols: usize = @intFromFloat(@max(@floor(most / cw), 10));
    // Broken after commas when it is long.
    const Line = struct { lo: usize, hi: usize };
    var lines: std.ArrayList(Line) = .empty;
    const al = a.frame.allocator();
    var from: usize = 0;
    while (from < c.text.len and lines.items.len < 8) {
        var end = from;
        var good: usize = 0;
        while (end < c.text.len and c.text[end] != '\n' and term.width(c.text[from..end]) < cols) {
            end += term.decodeChar(c.text[end..]).len;
            if (c.text[end - 1] == ' ' or c.text[end - 1] == ',') good = end;
        }
        if (end < c.text.len and c.text[end] != '\n' and good > from) end = good;
        lines.append(al, .{ .lo = from, .hi = end }) catch return;
        from = if (end < c.text.len and c.text[end] == '\n') end + 1 else end;
    }
    var w: f32 = 0;
    for (lines.items) |l| w = @max(w, a.g.width(.code, size, c.text[l.lo..l.hi]));
    const about = std.mem.trim(u8, c.about, " \n");
    if (about.len > 0) w = @max(w, @min(most, 380 * u));
    var flow: Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = w + 2, .h = 0 }, .y = 0, .size = size * 0.92, .dry = true, .fg = f.pop.mix(f.fg, 0.85), .dim = f.dim };
    if (about.len > 0) flow.markdown(about, d.lang);
    const h = @round(rh * @as(f32, @floatFromInt(lines.items.len)) + @min(flow.y, 120 * u) + (if (about.len > 0) 24 * u else 14 * u));
    const box = beside(a, at, @round(w + 28 * u), h, true);
    a.g.surface(a, box, 7 * u);
    a.g.hit(box, .{ .intel = .nothing });
    for (lines.items, 0..) |l, i| {
        var x = box.x + 14 * u;
        const y = box.y + 7 * u + rh * @as(f32, @floatFromInt(i));
        const lo = std.math.clamp(c.lo, l.lo, l.hi);
        const hi = std.math.clamp(c.hi, lo, l.hi);
        if (hi > lo) {
            const bx = x + a.g.width(.code, size, c.text[l.lo..lo]);
            a.g.shape(.{ .x = bx - 2 * u, .y = y + 2 * u, .w = a.g.width(.code, size, c.text[lo..hi]) + 4 * u, .h = rh - 4 * u }, 3 * u, f.pop.mix(f.accent, 0.24));
        }
        for ([_][]const u8{ c.text[l.lo..lo], c.text[lo..hi], c.text[hi..l.hi] }, 0..) |s, k| if (s.len > 0) {
            x += a.g.text(a, .code, size, .{ .x = x, .y = y, .w = box.right() - x, .h = rh }, .left, if (k == 1) f.fg else f.pop.mix(f.fg, 0.7), s);
        };
    }
    if (about.len > 0) {
        const y = box.y + 11 * u + rh * @as(f32, @floatFromInt(lines.items.len));
        a.g.shape(.{ .x = box.x + 1, .y = @round(y), .w = box.w - 2, .h = 1 }, 0, f.border);
        a.g.clip = box.inset(3);
        flow.dry = false;
        flow.r.x = box.x + 14 * u;
        flow.y = @round(y + 5 * u);
        flow.markdown(about, d.lang);
        a.g.clip = gui.everywhere;
    }
}

fn drawFixes(a: *App) void {
    const c = &a.intel.fixes.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const rh = @round(30 * u);
    const n = @min(c.list.items.len, 12);
    const top = @min(c.row -| (n - 1), c.list.items.len - n);
    var w: f32 = 220 * u;
    for (c.list.items) |x| w = @max(w, a.g.width(.ui, size, x.title) + 50 * u);
    w = @round(@min(w, 560 * u));
    const box = beside(a, at, w, rh * @as(f32, @floatFromInt(n)) + 10 * u, false);
    a.g.surface(a, box, 7 * u);
    a.g.hit(box, .{ .intel = .nothing });
    for (c.list.items[top..][0..n], top..) |x, i| {
        const q: Rect = .{ .x = box.x + 5 * u, .y = box.y + 5 * u + rh * @as(f32, @floatFromInt(i - top)), .w = w - 10 * u, .h = rh };
        const act: ui.Act = .{ .intel = .{ .fix = i } };
        if (i == c.row) a.g.shape(q, 5 * u, f.pop.mix(f.accent, 0.24)) else if (a.hovered(act)) a.g.shape(q, 5 * u, f.pop.mix(f.fg, 0.07));
        a.g.hit(q, act);
        const quick = std.mem.startsWith(u8, str(get(x.value, "kind")) orelse "quickfix", "quickfix");
        a.g.sym(a, if (quick) .bulb else .pencil, .{ .x = q.x + 7 * u, .y = q.y, .w = 18 * u, .h = rh }, 16 * u, if (quick) f.warn else f.dim);
        _ = a.g.text(a, .ui, size, .{ .x = q.x + 34 * u, .y = q.y, .w = q.w - 42 * u, .h = rh }, .left, if (i == c.row) f.fg else f.pop.mix(f.fg, 0.88), x.title);
    }
}
fn listBody(f: *Flow, d: *Doc, detail: []const u8, doc: []const u8) void {
    if (detail.len > 0) {
        f.code(d.lang, detail);
        f.y += f.size * 0.5;
    }
    f.markdown(doc, d.lang);
}

/// Size of the button in the status bar, in cells.
pub const button_width = 3;

fn stateColor(a: *App, s: *const lsp.Server) Color {
    return switch (s.state) {
        .running => if (s.progress.len > 0) a.th.warn else a.th.good,
        .starting => a.th.warn,
        .stopped => a.th.faint,
        .failed => a.th.failure,
    };
}
fn stateName(s: *const lsp.Server) []const u8 {
    return switch (s.state) {
        .running => if (s.progress.len > 0) "Working" else "Running",
        .starting => "Starting",
        .stopped => "Stopped",
        .failed => "Not running",
    };
}
/// The servers of the file on screen.
pub fn serving(a: *App, s: *const lsp.Server) bool {
    const d = a.file() orelse return false;
    return s.config.covers(if (d.note != null) "Python" else d.lang.name, d.path orelse return false);
}
/// The colour of the status bar's button, for the file on screen only.
pub fn buttonColor(a: *App) Color {
    var any = false;
    var busy = false;
    for (a.intel.client.servers.items) |s| if (serving(a, s)) switch (s.state) {
        .failed => return a.th.failure,
        .starting => busy = true,
        .running => {
            any = true;
            if (s.progress.len > 0) busy = true;
        },
        .stopped => {},
    };
    return if (busy) a.th.warn else if (any) a.th.good else a.th.faint;
}

/// Servers that would know an open file but are not installed. Those with a
/// stand-in that is are left out.
fn absent(a: *App) []const *const lsp.Config {
    var out: std.ArrayList(*const lsp.Config) = .empty;
    const c = &a.intel.client;
    for (&lsp.configs, 0..) |*k, i| if (c.missing.isSet(i)) {
        var it: Texts = .{ .a = a };
        const used = while (it.next()) |d| {
            const file = d.owner orelse d;
            if (!wanted(d) or !k.covers(d.lang.name, file.path.?)) continue;
            const other = for (c.servers.items) |s| {
                if (s.config.helper == k.helper and s.config.covers(d.lang.name, file.path.?)) break true;
            } else false;
            if (!other) break true;
        } else false;
        if (used) out.append(a.frame.allocator(), k) catch break;
    };
    return out.items;
}

fn plural(a: *App, n: usize, what: []const u8) []const u8 {
    return a.print("{d} {s}{s}", .{ n, what, if (n == 1) "" else "s" });
}
/// Languages, version, memory and what it looks after.
fn details(a: *App, s: *const lsp.Server) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const al = a.frame.allocator();
    out.appendSlice(al, std.mem.join(al, ", ", s.config.langs) catch "") catch return "";
    if (s.version.len > 0) {
        const v = if (std.mem.findScalar(u8, s.version, ' ')) |i| s.version[0..i] else s.version;
        out.print(al, "  ·  {s}", .{v}) catch {};
    }
    if (s.state == .running) out.print(al, "  ·  {d:.0} MB", .{@as(f64, @floatFromInt(s.memory())) / 1e6}) catch {};
    return out.items;
}
fn known(a: *App, s: *const lsp.Server) struct { files: usize, bad: [2]usize } {
    var n: usize = 0;
    var bad: [2]usize = .{ 0, 0 };
    var last: ?*Doc = null;
    var it: Texts = .{ .a = a };
    while (it.next()) |d| for (0..2) |i| if (d.servers[i] == @as(?*const anyopaque, @ptrCast(s))) {
        const file = d.owner orelse d;
        if (file != last) n += 1;
        last = file;
        for (d.diags.items) |x| if (x.by == i and x.level <= 2) {
            bad[x.level - 1] += 1;
        };
    };
    return .{ .files = n, .bad = bad };
}

/// Keys while the panel is open. It takes them all.
fn menuKey(a: *App, code: u21, mods: term.Mods) !bool {
    const st = &a.intel;
    const n = st.client.servers.items.len;
    const at = st.menu_at orelse 0;
    if (!mods.none()) return false;
    switch (code) {
        key.escape => st.menu = false,
        key.up => st.menu_at = if (st.menu_at == null) 0 else at -| 1,
        key.down => st.menu_at = if (st.menu_at == null) 0 else @min(at + 1, n -| 1),
        key.enter, 'l' => if (n > 0) try click(a, .{ .log = at }),
        'r' => if (n > 0) try click(a, .{ .restart = at }),
        's', key.delete => if (n > 0) try click(a, .{ .stop = at }),
        else => {},
    }
    return true;
}
/// Letters mean the same as those keys. True when used.
pub fn menuTyped(a: *App, s: []const u8) !bool {
    if (!a.intel.menu) return false;
    return menuKey(a, std.ascii.toLower(s[0]), .{});
}

fn drawMenu(a: *App) void {
    const st = &a.intel;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const small = size * 0.86;
    const quiet = f.pop.mix(f.fg, 0.62);
    const list = st.client.servers.items;
    const lack = absent(a);
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows - 1)) * a.t.ch;
    const card = @round(66 * u);
    const gap = 6 * u;
    const row = @round(28 * u);
    var h = 44 * u + 46 * u;
    h += if (list.len == 0) (if (lack.len > 0) 0 else 54 * u) else (card + gap) * @as(f32, @floatFromInt(list.len));
    if (lack.len > 0) h += 26 * u + row * @as(f32, @floatFromInt(lack.len));
    h = @round(@min(h, H - 8 * u));
    const w = @round(@min(440 * u, W - 2 * a.t.cw));
    const box: Rect = .{ .x = @round(@min(a.t.cw, W - w)), .y = @round(H - h - 6 * u), .w = w, .h = h };
    a.g.surface(a, box, 9 * u);
    a.g.hit(box, .{ .intel = .nothing });
    const in: Rect = .{ .x = box.x + 10 * u, .y = box.y, .w = box.w - 20 * u, .h = box.h };
    const tw = a.g.text(a, .bold, size, .{ .x = in.x + 4 * u, .y = box.y + 8 * u, .w = in.w, .h = 28 * u }, .left, f.fg, "Language servers");
    _ = a.g.text(a, .ui, small, .{ .x = in.x + tw + 20 * u, .y = box.y + 8 * u, .w = in.w - tw - 24 * u, .h = 28 * u }, .right, quiet, std.fs.path.basename(a.root));
    var y = box.y + 42 * u;
    const foot = box.bottom() - 40 * u;
    a.g.clip = .{ .x = box.x, .y = y, .w = box.w, .h = foot - y };
    if (list.len == 0 and lack.len == 0) {
        _ = a.g.text(a, .ui, size, .{ .x = in.x + 4 * u, .y = y + 4 * u, .w = in.w - 8 * u, .h = 36 * u }, .left, quiet, if (a.set.lsp) "None is needed for the open files" else "Turned off in the settings");
        y += 54 * u;
    }
    for (list, 0..) |s, i| {
        const q: Rect = .{ .x = in.x, .y = @round(y), .w = in.w, .h = card };
        y += card + gap;
        const here = st.menu_at == i;
        a.g.box(q, 7 * u, if (here) f.pop.mix(f.accent, 0.6) else f.pop.mix(f.fg, 0.1), f.pop.mix(f.fg, 0.035));
        a.g.hit(q, .{ .intel = .{ .server = i } });
        a.g.shape(.{ .x = q.x + 13 * u, .y = q.y + 20 * u, .w = 8 * u, .h = 8 * u }, 4 * u, stateColor(a, s));
        const buttons = 3 * 32 * u;
        const x = q.x + 32 * u;
        const room = q.w - 32 * u - buttons - 14 * u;
        const nw = a.g.text(a, .bold, size, .{ .x = x, .y = q.y + 11 * u, .w = room, .h = 24 * u }, .left, f.fg, s.name());
        const what = if (s.state == .running and s.progress.len > 0) s.progress else stateName(s);
        _ = a.g.text(a, .ui, small, .{ .x = x + nw + 9 * u, .y = q.y + 12 * u, .w = room - nw - 9 * u, .h = 24 * u }, .left, if (s.state == .failed) f.failure else quiet, what);
        const k = known(a, s);
        var lx = x;
        lx += a.g.text(a, .ui, small, .{ .x = lx, .y = q.y + 34 * u, .w = q.right() - lx - 12 * u, .h = 22 * u }, .left, quiet, a.print("{s}{s}", .{ details(a, s), if (k.files > 0) a.print("  ·  {s}", .{plural(a, k.files, "file")}) else "" }));
        for (k.bad, [_]gui.Sym{ .failure, .warning }, [_]Color{ f.failure, f.warn }) |n, icon, color| if (n > 0 and lx < q.right() - 60 * u) {
            lx += 12 * u;
            a.g.sym(a, icon, .{ .x = lx, .y = q.y + 34 * u, .w = 14 * u, .h = 22 * u }, 14 * u, color);
            lx += 18 * u + a.g.text(a, .ui, small, .{ .x = lx + 18 * u, .y = q.y + 34 * u, .w = 60 * u, .h = 22 * u }, .left, quiet, a.print("{d}", .{n}));
        };
        const off = s.state == .stopped or s.state == .failed;
        var bx = q.right() - buttons - 6 * u;
        for ([_]Act{ .{ .log = i }, .{ .restart = i }, .{ .stop = i } }, [_]gui.Sym{ .scroll, if (off) .play else .restart, .power }) |act, icon| {
            const r: Rect = .{ .x = bx, .y = q.y + 8 * u, .w = 29 * u, .h = 27 * u };
            bx += 32 * u;
            if (act == .stop and off) continue;
            const over = a.hovered(.{ .intel = act });
            if (over) a.g.shape(r, 5 * u, f.pop.mix(f.fg, 0.13));
            a.g.sym(a, icon, r, 16 * u, if (over and act == .stop) f.failure else if (over) f.fg else quiet);
            a.g.hit(r, .{ .intel = act });
        }
    }
    if (lack.len > 0) {
        _ = a.g.text(a, .ui, small, .{ .x = in.x + 4 * u, .y = y, .w = in.w, .h = 24 * u }, .left, quiet, "Not found in PATH or among Zed's servers");
        y += 26 * u;
        for (lack) |k| {
            a.g.shape(.{ .x = in.x + 13 * u, .y = @round(y + row / 2 - 4 * u), .w = 8 * u, .h = 8 * u }, 4 * u, f.warn);
            const nw = a.g.text(a, .ui, size, .{ .x = in.x + 32 * u, .y = y, .w = in.w * 0.6, .h = row }, .left, f.pop.mix(f.fg, 0.8), k.name);
            _ = a.g.text(a, .ui, small, .{ .x = in.x + 44 * u + nw, .y = y, .w = in.w - nw - 50 * u, .h = row }, .right, quiet, std.mem.join(a.frame.allocator(), ", ", k.langs) catch "");
            y += row;
        }
    }
    a.g.clip = gui.everywhere;
    a.g.shape(.{ .x = box.x + 1, .y = @round(foot), .w = box.w - 2, .h = 1 }, 0, f.border);
    // What the buttons are for, or what can be done to all.
    const line: Rect = .{ .x = in.x + 4 * u, .y = foot, .w = in.w - 8 * u, .h = 40 * u };
    const tip: ?[]const u8 = if (a.hover) |x| if (x == .intel) switch (x.intel) {
        .log => |i| a.print("Show the log of {s}   l", .{list[@min(i, list.len -| 1)].name()}),
        .restart => |i| a.print("Restart {s}   r", .{list[@min(i, list.len -| 1)].name()}),
        .stop => |i| a.print("Stop {s}   s", .{list[@min(i, list.len -| 1)].name()}),
        else => null,
    } else null else null;
    if (tip) |t| {
        _ = a.g.text(a, .ui, small, line, .left, quiet, t);
        return;
    }
    var x = line.x - 8 * u;
    for ([_]Act{ .restart_all, .stop_all, .settings }, [_][]const u8{ "Restart all", "Stop all", "Settings" }, [_]gui.Sym{ .restart, .power, .gear }) |act, s, icon| {
        if (list.len == 0 and act != .settings) continue;
        const bw = a.g.width(.ui, small, s) + 40 * u;
        const r: Rect = .{ .x = if (act == .settings) line.right() - bw + 8 * u else x, .y = foot + 6 * u, .w = bw, .h = 28 * u };
        x += bw + 4 * u;
        const over = a.hovered(.{ .intel = act });
        if (over) a.g.shape(r, 5 * u, f.pop.mix(f.fg, 0.1));
        a.g.sym(a, icon, .{ .x = r.x + 9 * u, .y = r.y, .w = 16 * u, .h = r.h }, 14 * u, if (over) f.fg else quiet);
        _ = a.g.text(a, .ui, small, .{ .x = r.x + 30 * u, .y = r.y, .w = bw - 32 * u, .h = r.h }, .left, if (over) f.fg else quiet, s);
        a.g.hit(r, .{ .intel = act });
    }
}

// ---- the same without graphics ---------------------------------------------

fn plainBox(a: *App, at: [2]i32, w: i32, h: i32, above: bool) ui.Box {
    const cols: i32 = @intCast(a.t.cols);
    const rows: i32 = @intCast(a.t.rows);
    const over = if (above) at[1] - h >= 0 else at[1] + 1 + h > rows and at[1] - h >= 0;
    const b: ui.Box = .{ .x = std.math.clamp(at[0] - 1, 0, @max(cols - w, 0)), .y = std.math.clamp(if (over) at[1] - h else at[1] + 1, 0, @max(rows - h, 0)), .w = @min(w, cols), .h = @min(h, rows) };
    a.popup(b);
    return b;
}

fn plainCard(a: *App) void {
    const c = &a.intel.card.?;
    const d = cardDoc(a) orelse return;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const at = cellOf(a, d, c.lo) orelse return;
    const al = a.frame.allocator();
    const Line = struct { []const u8, Color };
    var out: std.ArrayList(Line) = .empty;
    const room: usize = @min(a.t.cols -| 6, 76);
    for (d.diags.items) |x| if (x.lo <= c.hi and x.hi >= c.lo) wrap(al, &out, x.text, levelColor(a, x.level), room);
    var it = std.mem.splitScalar(u8, plainTables(al, std.mem.trim(u8, c.text, "\n ")), '\n');
    while (it.next()) |l| if (!std.mem.startsWith(u8, l, "```")) wrap(al, &out, l, a.th.fg, room);
    if (out.items.len == 0) return;
    const skip: usize = @min(@as(usize, @intFromFloat(c.scroll / a.t.ch)), out.items.len - 1);
    const n = @min(out.items.len - skip, @max(a.t.rows / 2, 3));
    var w: i32 = 0;
    for (out.items) |l| w = @max(w, term.width(l[0]));
    const b = plainBox(a, at, w + 4, @intCast(n), true);
    a.intel.card_box = a.px(b);
    a.hit(b, .{ .intel = .card });
    for (out.items[skip..][0..n], 0..) |l, i| _ = a.put(b.x + 2, b.y + @as(i32, @intCast(i)), b.w - 3, l[1], l[0]);
}
/// Tables with their columns in line.
fn plainTables(al: Allocator, s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l0| {
        if (!std.mem.startsWith(u8, l0, "|") or !Flow.ruled(it.rest())) {
            out.print(al, "{s}\n", .{l0}) catch return s;
            continue;
        }
        var list: std.ArrayList([]const u8) = .empty;
        list.append(al, l0) catch return s;
        _ = it.next();
        while (it.peek()) |l| {
            if (!std.mem.startsWith(u8, l, "|")) break;
            list.append(al, l) catch return s;
            _ = it.next();
        }
        var wide: [Flow.most_columns]usize = @splat(0);
        var c: [Flow.most_columns][]const u8 = undefined;
        for (list.items) |l| for (c[0..Flow.cells(l, &c)], 0..) |x, k| {
            wide[k] = @max(wide[k], @as(usize, @intCast(term.width(x))));
        };
        for (list.items) |l| {
            const n = Flow.cells(l, &c);
            for (c[0..n], 0..) |x, k| {
                out.appendSlice(al, x) catch return s;
                if (k + 1 == n) break;
                out.appendNTimes(al, ' ', wide[k] - @as(usize, @intCast(term.width(x)))) catch return s;
                out.appendSlice(al, " │ ") catch return s;
            }
            out.append(al, '\n') catch return s;
        }
    }
    return std.mem.trimEnd(u8, out.items, "\n");
}
fn wrap(al: Allocator, out: anytype, s: []const u8, color: Color, room: usize) void {
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l0| {
        var l = l0;
        while (term.width(l) > room) {
            var n: usize = 0;
            var space: usize = 0;
            while (n < l.len and term.width(l[0..n]) < room) {
                if (l[n] == ' ') space = n;
                n += term.decodeChar(l[n..]).len;
            }
            if (space > 0) n = space;
            out.append(al, .{ l[0..n], color }) catch return;
            l = std.mem.trimStart(u8, l[n..], " ");
        }
        out.append(al, .{ l, color }) catch return;
    }
}

fn plainList(a: *App) void {
    const c = &a.intel.comp.?;
    const d = a.doc() orelse return;
    const at = cellOf(a, d, c.from) orelse return;
    const n = @min(c.items.items.len, 10);
    if (c.row < c.top) c.top = c.row;
    if (c.row >= c.top + n) c.top = c.row + 1 - n;
    c.top = @min(c.top, c.items.items.len - n);
    var w: i32 = 24;
    for (c.items.items[c.top..][0..n]) |i| w = @max(w, term.width(str(get(c.list[i.index], "label")) orelse "") + 26);
    w = @min(w, 70);
    const b = plainBox(a, at, w, @intCast(n), false);
    for (c.items.items[c.top..][0..n], c.top..) |it, i| {
        const v = c.list[it.index];
        const q: ui.Box = .{ .x = b.x, .y = b.y + @as(i32, @intCast(i - c.top)), .w = b.w, .h = 1 };
        const on = i == c.row;
        if (on) a.shape(.pop, a.px(q), @splat(0), a.th.pop.mix(a.th.accent, 0.3));
        a.hit(q, .{ .intel = .{ .item = i } });
        const look = lookOf(int(get(v, "kind")) orelse 0);
        _ = a.put(q.x + 1, q.y, 1, a.th.kinds[@backingInt(look[1])], look[2]);
        const m = a.put(q.x + 3, q.y, q.w - 4, if (on) a.th.fg else a.th.dim, str(get(v, "label")) orelse "");
        const t = oneLine(a, str(get(v, "detail")) orelse "");
        const tw = @min(term.width(t), q.w - m - 7);
        if (tw > 3) _ = a.put(q.x + q.w - 1 - tw, q.y, tw, a.th.faint, t);
    }
}

fn plainSig(a: *App) void {
    const c = &a.intel.sig.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const b = plainBox(a, at, @min(term.width(c.text) + 4, @as(i32, @intCast(a.t.cols)) - 2), 1, true);
    var x = b.x + 2;
    const end = b.x + b.w - 1;
    for ([_][]const u8{ c.text[0..c.lo], c.text[c.lo..c.hi], c.text[c.hi..] }, 0..) |s, i| if (x < end) {
        x += a.put(x, b.y, end - x, if (i == 1) a.th.accent else a.th.dim, oneLine(a, s));
    };
}
fn plainFixes(a: *App) void {
    const c = &a.intel.fixes.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const n = @min(c.list.items.len, 12);
    const top = @min(c.row -| (n - 1), c.list.items.len - n);
    var w: i32 = 20;
    for (c.list.items) |x| w = @max(w, term.width(x.title) + 4);
    const b = plainBox(a, at, @min(w, 80), @intCast(n), false);
    for (c.list.items[top..][0..n], top..) |x, i| {
        const q: ui.Box = .{ .x = b.x, .y = b.y + @as(i32, @intCast(i - top)), .w = b.w, .h = 1 };
        if (i == c.row) a.shape(.pop, a.px(q), @splat(0), a.th.pop.mix(a.th.accent, 0.3));
        a.hit(q, .{ .intel = .{ .fix = i } });
        _ = a.put(q.x + 2, q.y, q.w - 3, if (i == c.row) a.th.fg else a.th.dim, x.title);
    }
}

fn plainMenu(a: *App) void {
    const st_at = a.intel.menu_at;
    const list = a.intel.client.servers.items;
    const h: i32 = @intCast(@max(list.len, 1) * 2 + 3);
    const rows: i32 = @intCast(a.t.rows);
    const b: ui.Box = .{ .x = 1, .y = @max(rows - 1 - h, 0), .w = @min(46, @as(i32, @intCast(a.t.cols)) - 2), .h = h };
    a.popup(b);
    _ = a.put(b.x + 2, b.y, b.w - 4, a.th.dim, std.fs.path.basename(a.root));
    var y = b.y + 1;
    if (list.len == 0) _ = a.put(b.x + 2, y, b.w - 4, a.th.faint, "No servers for these files");
    for (list, 0..) |s, i| {
        const m = a.put(b.x + 2, y, 24, a.th.fg, a.print("● {s}", .{s.name()}));
        if (a.cell(b.x + 2, y)) |c| c.style.fg = stateColor(a, s);
        _ = a.put(b.x + 4 + m, y, b.w - m - 5, a.th.dim, a.print("{s}  {s}", .{ stateName(s), details(a, s) }));
        var x = b.x + 4;
        for ([_][]const u8{ if (st_at == i) "l Log" else "Log", if (st_at == i) "r Restart" else "Restart", if (st_at == i) "s Stop" else "Stop" }, [_]Act{ .{ .log = i }, .{ .restart = i }, .{ .stop = i } }) |t, act| {
            const w = a.put(x, y + 1, 10, if (a.hovered(.{ .intel = act })) a.th.fg else a.th.accent, t);
            a.hit(.{ .x = x, .y = y + 1, .w = w, .h = 1 }, .{ .intel = act });
            x += w + 2;
        }
        y += 2;
    }
    if (list.len == 0) y += 2;
    var x = b.x + 2;
    for ([_][]const u8{ "Restart all", "Stop all" }, [_]Act{ .restart_all, .stop_all }) |t, act| {
        const w = a.put(x, y, 14, if (a.hovered(.{ .intel = act })) a.th.fg else a.th.accent, t);
        a.hit(.{ .x = x, .y = y, .w = w, .h = 1 }, .{ .intel = act });
        x += w + 3;
    }
}

test "snippets become text with places to fill in" {
    const t = std.testing;
    const cases = [_]struct { []const u8, []const u8, []const Stop }{
        .{ "foo(${1:a}, $2)$0", "foo(a, )", &.{ .{ .n = 1, .lo = 4, .hi = 5 }, .{ .n = 2, .lo = 7, .hi = 7 }, .{ .n = 0, .lo = 8, .hi = 8 } } },
        .{ "x\\$y", "x$y", &.{} },
        .{ "for ${1|a,b|} {\n\t$0\n}", "for a {\n\t\n}", &.{ .{ .n = 1, .lo = 4, .hi = 5 }, .{ .n = 0, .lo = 9, .hi = 9 } } },
        .{ "a${2:b${3:c}}$2", "abc", &.{ .{ .n = 2, .lo = 1, .hi = 3 }, .{ .n = 3, .lo = 2, .hi = 3 } } },
        .{ "$", "$", &.{} },
        .{ "${1", "", &.{.{ .n = 1, .lo = 0, .hi = 0 }} },
    };
    for (cases) |c| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(t.allocator);
        var stops: std.ArrayList(Stop) = .empty;
        defer stops.deinit(t.allocator);
        try plain(t.allocator, c[0], &out, &stops);
        try t.expectEqualStrings(c[1], out.items);
        try t.expectEqualSlices(Stop, c[2], stops.items);
    }
}

test "one change turns the old text into the new" {
    const t = std.testing;
    var prng: std.Random.DefaultPrng = .init(5);
    const r = prng.random();
    const alphabet = [_][]const u8{ "a", "b", "\n", "ü", "é", "ê", "😀", "😁" };
    for (0..3000) |_| {
        var old: std.ArrayList(u8) = .empty;
        defer old.deinit(t.allocator);
        var new: std.ArrayList(u8) = .empty;
        defer new.deinit(t.allocator);
        for (0..r.uintLessThan(usize, 140)) |_| {
            const c = alphabet[r.uintLessThan(usize, alphabet.len)];
            const what = r.uintLessThan(u8, 40);
            if (what != 0) try old.appendSlice(t.allocator, c);
            if (what != 1) try new.appendSlice(t.allocator, c);
        }
        const x = differ(old.items, new.items);
        try t.expect(x.lo <= x.old and x.lo <= x.new);
        const got = try std.mem.concat(t.allocator, u8, &.{ old.items[0..x.lo], new.items[x.lo..x.new], old.items[x.old..] });
        defer t.allocator.free(got);
        try t.expectEqualStrings(new.items, got);
        // Whole characters on both sides.
        try t.expect(std.unicode.utf8ValidateSlice(old.items[x.lo..x.old]));
        try t.expect(std.unicode.utf8ValidateSlice(new.items[x.lo..x.new]));
    }
}

test "columns in UTF-16 and back" {
    const t = std.testing;
    const d = try Doc.create(t.allocator, t.io);
    defer d.destroy();
    try d.insert(.none, &.{"ab\nü😀x\n"});
    try t.expectEqual(3 + 2 + 4, offset(d, 1, 3, true));
    try t.expectEqual(Position{ .line = 1, .character = 3 }, position(d, 9, true));
    try t.expectEqual(Position{ .line = 1, .character = 6 }, position(d, 9, false));
    try t.expectEqual(d.buf.len(), offset(d, 99, 0, true));
    try t.expectEqual(2, offset(d, 0, 99, false));
}

test "where a call ends" {
    const text = "f(a, g[1], .{ .x = 2 }); h(1)";
    const d = try doc_mod.testDoc(text, "a.zig");
    defer d.destroy();
    for ([_]struct { usize, bool }{ .{ 1, false }, .{ 2, true }, .{ 7, true }, .{ 14, true }, .{ 22, true }, .{ 23, false }, .{ 27, true }, .{ 29, false } }) |c|
        try std.testing.expectEqual(c[1], inCall(d, c[0]));
}

test "functions are completed with their brackets" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, []const u8, []const u8, usize }{
        // file, text with the cursor at |, the item, what is inserted, places to fill in
        .{ "a.zig", "|", "{\"kind\":3,\"t\":\"cut(${1:comptime T: type}, ${2:x: []const T})\"}", "cut(comptime T: type, x: []const T)", 2 },
        .{ "a.zig", "|", "{\"kind\":3,\"t\":\"none()\"}", "none()", 0 },
        .{ "a.zig", "|(1)", "{\"kind\":3,\"t\":\"cut($1)\"}", "cut", 0 },
        .{ "a.zig", "|", "{\"kind\":14,\"t\":\"while\"}", "while", 0 },
        .{ "a.py", "x = |", "{\"kind\":3,\"t\":\"f\"}", "f()", 1 },
        .{ "a.py", "from a import |", "{\"kind\":3,\"t\":\"f\"}", "f", 0 },
        .{ "a.py", "@|", "{\"kind\":3,\"t\":\"f\"}", "f", 0 },
        .{ "a.py", "x.|", "{\"kind\":2,\"t\":\"m\",\"detail\":\"def m() -> int\"}", "m()", 0 },
        .{ "a.rs", "|", "{\"kind\":15,\"t\":\"fn ${1:name}() {}\"}", "fn name() {}", 1 },
        .{ "a.css", "|", "{\"kind\":3,\"t\":\"var\"}", "var", 0 },
    };
    for (cases) |c| {
        const at = std.mem.findScalar(u8, c[1], '|').?;
        const text = try std.mem.concat(gpa, u8, &.{ c[1][0..at], c[1][at + 1 ..] });
        defer gpa.free(text);
        const d = try doc_mod.testDoc(text, c[0]);
        defer d.destroy();
        const v = try std.json.parseFromSlice(Value, gpa, c[2], .{});
        defer v.deinit();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        var stops: std.ArrayList(Stop) = .empty;
        defer stops.deinit(gpa);
        try plain(gpa, str(get(v.value, "t")).?, &out, &stops);
        try asCall(gpa, d, v.value, at, at, &out, &stops);
        try std.testing.expectEqualStrings(c[3], out.items);
        try std.testing.expectEqual(c[4], stops.items.len);
    }
}
