//! What language servers know about the code, and how it is shown: errors,
//! types between the text, documentation, completions and jumps.
const std = @import("std");
const log = std.log.scoped(.lsp);
const links = @import("links.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const notebook = @import("../notebook/notebook.zig");
const watching = @import("../project/watch.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const folding = @import("../text/rows.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const files = @import("../project/files.zig");
const canvas = @import("../screen/canvas.zig");
const picker = @import("../ui/picker.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Color = canvas.Color;
const Rect = canvas.Rect;
const key = term.key;

const completions = @import("completion.zig").completions;
const hashTo = @import("completion.zig").hashTo;
pub const moved = @import("completion.zig").moved;
pub const press = @import("completion.zig").press;
pub const suggest = @import("completion.zig").suggest;
pub const typed = @import("completion.zig").typed;
const applyWorkspace = @import("edits.zig").applyWorkspace;
const convert = @import("edits.zig").convert;
pub const format = @import("format.zig");
const refusal = @import("edits.zig").refusal;
const fixesArrived = @import("fixes.zig").fixesArrived;
const inCall = @import("fixes.zig").inCall;
pub const offers = @import("fixes.zig").offers;
const perform = @import("fixes.zig").perform;
const signature = @import("fixes.zig").signature;
pub const Flow = @import("flow.zig").Flow;
const Aim = @import("hover.zig").Aim;
pub const atCursor = @import("hover.zig").atCursor;
pub const mouseMoved = @import("hover.zig").mouseMoved;
const pointed = @import("hover.zig").pointed;
const pointedDoc = @import("hover.zig").pointedDoc;
const showCard = @import("hover.zig").showCard;
pub const wheel = @import("hover.zig").wheel;
pub const ask = @import("jumps.zig").ask;
pub const back = @import("jumps.zig").back;
pub const canRename = @import("jumps.zig").canRename;
const goTo = @import("jumps.zig").goTo;
const remember = @import("jumps.zig").remember;
pub const rename = @import("jumps.zig").rename;
pub const symbols = @import("jumps.zig").symbols;
pub const visit = @import("jumps.zig").visit;
pub const draw = @import("popups.zig").draw;
const Position = @import("positions.zig").Position;
const Texts = @import("positions.zig").Texts;
const arr = @import("positions.zig").arr;
const cellOfUri = @import("positions.zig").cellOfUri;
const docOf = @import("positions.zig").docOf;
const get = @import("positions.zig").get;
const int = @import("positions.zig").int;
const num = @import("positions.zig").num;
const offset = @import("positions.zig").offset;
const position = @import("positions.zig").position;
const quietServer = @import("positions.zig").quietServer;
const rangeOf = @import("positions.zig").rangeOf;
const str = @import("positions.zig").str;
const uriOf = @import("positions.zig").uriOf;
const clearPlaces = @import("problems.zig").clearPlaces;
pub const countOf = @import("problems.zig").countOf;
const diagnostics = @import("problems.zig").diagnostics;
pub const levelColor = @import("problems.zig").levelColor;
pub const current = @import("problems.zig").current;
pub const nextProblem = @import("problems.zig").nextProblem;
pub const prevProblem = @import("problems.zig").prevProblem;
pub const problems = @import("problems.zig").problems;
const readLines = @import("problems.zig").readLines;
pub const worst = @import("problems.zig").worst;
pub const anyLog = @import("servers.zig").anyLog;
pub const buttonColor = @import("servers.zig").buttonColor;
pub const click = @import("servers.zig").click;
pub const menuTyped = @import("servers.zig").menuTyped;
pub const restartAll = @import("servers.zig").restartAll;
pub const close = @import("sync.zig").close;
const detach = @import("sync.zig").detach;
pub const forget = @import("sync.zig").forget;
const open = @import("sync.zig").open;
const push = @import("sync.zig").push;
pub const saved = @import("sync.zig").saved;
const syncNotebook = @import("sync.zig").syncNotebook;
const wanted = @import("sync.zig").wanted;

/// Both sides hold the whole text, so there is a limit.
pub const size_limit = 4 << 20;

pub const Act = union(enum) { servers, message, server: usize, log: usize, restart: usize, stop: usize, restart_all, stop_all, settings, item: usize, fix: usize, problems, copy_problem: usize, card, nothing };

/// A spot in some file, for lists of them.
pub const Place = struct { path: []const u8, line: usize, col: usize, len: usize, text: []const u8, level: u8 = 0, utf16: bool = false, cell: usize = 0 };

pub const Item = struct { index: usize, score: i32 };
const Completion = struct {
    parsed: std.json.Parsed(Value),
    list: []const Value,
    doc: usize,
    /// The word being completed starts here.
    from: usize,
    /// Where the cursor was when the server was asked.
    asked: usize,
    /// None for what the editor itself suggests.
    server: ?*lsp.Server,
    version: u64 = 0,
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

    pub fn entry(c: *const Completion, i: usize) Value {
        return if (c.more != null and c.more_of == i) get(c.more.?.value, "result") orelse c.list[i] else c.list[i];
    }
};
/// The parameters of the call around the cursor.
const Signature = struct { doc: usize, pos: usize, text: []u8, lo: usize, hi: usize, about: []u8 };
/// Things a server offers to do about a problem.
pub const Fix = struct { server: *lsp.Server, parsed: *Kept, value: Value, title: []const u8 };
pub const Kept = struct { json: std.json.Parsed(Value), used: usize };
const Fixes = struct { doc: usize, pos: usize, list: std.ArrayList(Fix) = .empty, kept: std.ArrayList(*Kept) = .empty, row: usize = 0, waiting: usize = 0 };
const Same = struct {
    doc: usize = 0,
    version: u64 = 0,
    list: std.ArrayList([2]usize) = .empty,
    /// The cursor that was asked about.
    asked: struct { doc: usize = 0, version: u64 = 0, pos: usize = 0 } = .{},

    pub fn around(s: *const Same, d: *const Doc, pos: usize) bool {
        if (s.doc != d.uid or s.version != d.version) return false;
        for (s.list.items) |x| if (pos >= x[0] and pos <= x[1]) return true;
        return false;
    }
};
/// The versions that texts had when a server was asked to change them.
const Seen = struct { doc: usize, version: u64 };
/// Three problems and the documentation.
pub const most_cards = 4;
pub const Card = struct {
    doc: usize,
    lo: usize,
    hi: usize,
    text: []u8,
    scroll: [most_cards]f32 = @splat(0),
    copied: ?usize = null,
    by_key: bool,
    line: u32 = 0,
    view: u32 = 0,

    pub fn covers(c: *const Card, x: doc_mod.Diag) bool {
        if (x.lo == x.hi or c.lo == c.hi) return x.lo <= c.hi and x.hi >= c.lo;
        return x.lo < c.hi and x.hi > c.lo;
    }
};

pub const State = struct {
    client: lsp.Client,
    watch: watching.Watch = .{},
    card: ?Card = null,
    link: links.Link = .{},
    /// Where the documentation card was drawn, in pixels.
    card_box: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    cards: [most_cards]Rect = @splat(.{ .x = 0, .y = 0, .w = 0, .h = 0 }),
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
    /// Where its button is in the status bar.
    button_x: f32 = 0,
    menu_at: ?usize = null,
    places: std.ArrayList(Place) = .empty,
    place_arena: std.heap.ArenaAllocator,
    title: []const u8 = "",
    trail: std.ArrayList(struct { path: []u8, pos: usize, cell: usize }) = .empty,
    /// A file that is being formatted.
    fmt: ?format.Run = null,
    /// Where else the name under the cursor is, in one version of a text.
    same: Same = .{},

    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.fmt) |r| if (r.job) |j| j.end();
        s.watch.clear(gpa);
        s.link.deinit(gpa);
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

// ---- keeping servers up to date --------------------------------------------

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
    if (!a.set.lsp) return if (a.intel.fmt != null or a.intel.rested != 0) 60 else 1000;
    const d = a.doc() orelse return 1000;
    _ = d;
    if (a.set.inlay_hints) {
        const view = a.p;
        defer _ = a.look(view);
        var it: Shown = .{ .a = a };
        while (it.next()) |x| if (x.hints_version != x.version and quietServer(x, .hints) != null) return 60;
    }
    if (a.intel.rested != 0 or a.intel.fmt != null or wantSame(a) != null) return 60;
    return 1000;
}

/// The text and place to ask about, when the cursor is at a new name.
fn wantSame(a: *App) ?*Doc {
    const s = &a.intel.same;
    if (!a.set.occurrences or a.focus != .code or a.intel.comp != null) return null;
    const d = a.doc() orelse return null;
    if (d.view != .text or d.sels.items.len != 1) return null;
    const pos = d.main().head;
    // A whole name can be selected, to type another over it.
    if (!d.main().empty()) {
        const w = d.wordAt(pos);
        if (w.lo() != d.main().lo() or w.hi() != d.main().hi()) return null;
    }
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
    const formatted = try format.tick(a);
    if (!a.set.lsp) {
        st.client.listen();
        if (st.client.servers.items.len > 0) close(a);
        return try rest(a, now) or formatted;
    }
    var changed = try receive(a) or formatted;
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
    changed = try rest(a, now) or changed;
    return changed;
}
/// Show what the mouse has come to rest on.
fn rest(a: *App, now: i64) !bool {
    const st = &a.intel;
    if (st.rested == 0 or now - st.rested < a.set.hover_delay) return false;
    st.rested = 0;
    if (!a.set.hover or a.ctrl or (a.focus != .code and a.focus != .tree and a.focus != .git) or a.drag != .none or st.menu or st.comp != null) return false;
    try pointed(a);
    return st.card != null;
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
                        log.warn("a message of {s} was not understood: {s}", .{ s.name(), @errorName(e) });
                        break :blk false;
                    };
                } else |_| s.addLog("editz: a message was not valid JSON"),
                .exit => {
                    if (s.state == .stopped) continue;
                    s.crashes += 1;
                    const said = std.mem.trimEnd(u8, s.log.items, "\n");
                    log.warn("{s} ended by itself ({d} of 3){s}{s}", .{ s.name(), s.crashes, if (said.len > 0) ": " else "", said[if (std.mem.findScalarLast(u8, said, '\n')) |i| i + 1 else 0..] });
                    detach(a, s);
                    s.stop();
                    s.state = .failed;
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
        if (q.kind == .prediction_context or q.kind == .prediction_type) return @import("../zeta/related.zig").answered(a, q, null);
        s.addLog(str(get(e, "message")) orelse "error");
        if (q.kind == .rename or q.kind == .format or q.kind == .action) a.say(true, "{s}", .{str(get(e, "message")) orelse "The language server refused"});
        if (q.kind == .initialize) s.state = .failed;
        switch (q.kind) {
            .format, .format_actions, .format_edit, .format_ran => try format.answered(a, s, q, null),
            else => {},
        }
        return false;
    }
    const r = get(m, "result");
    switch (q.kind) {
        .initialize => {
            const caps = get(r, "capabilities");
            s.utf16 = !std.mem.eql(u8, str(get(caps, "positionEncoding")) orelse "utf-16", "utf-8");
            const table = [_]struct { []const u8, lsp.Kind }{ .{ "hoverProvider", .hover }, .{ "inlayHintProvider", .hints }, .{ "completionProvider", .completion }, .{ "definitionProvider", .definition }, .{ "typeDefinitionProvider", .prediction_type }, .{ "referencesProvider", .references }, .{ "documentFormattingProvider", .format }, .{ "renameProvider", .rename }, .{ "signatureHelpProvider", .signature }, .{ "codeActionProvider", .actions }, .{ "documentSymbolProvider", .symbols }, .{ "workspaceSymbolProvider", .all_symbols }, .{ "documentHighlightProvider", .marks } };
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
            log.info("{s} is ready, version {s}", .{ s.name(), if (s.version.len > 0) s.version else "unknown" });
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
            if (a.ctrl and !by_key) return false;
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
        .prediction_context, .prediction_type => return @import("../zeta/related.zig").answered(a, q, r),
        .link => return links.answered(a, q, r, s.utf16),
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
        .format, .format_actions, .format_edit, .format_ran => try format.answered(a, s, q, r),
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
pub fn contents(gpa: Allocator, v: ?Value, out: *std.ArrayList(u8)) !void {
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
