//! Keeping servers up to date with what is open and typed.
const std = @import("std");
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const term = @import("../screen/term.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const size_limit = @import("intel.zig").size_limit;
const Position = @import("positions.zig").Position;
const Texts = @import("positions.zig").Texts;
const serverAt = @import("positions.zig").serverAt;
const uriOf = @import("positions.zig").uriOf;
const dropDiags = @import("problems.zig").dropDiags;

pub fn wanted(d: *const Doc) bool {
    if (d.owner) |f| return f.path != null and std.mem.eql(u8, d.lang.name, "Python") and d.buf.len() <= size_limit;
    return d.path != null and d.note == null and !d.asleep and !d.binary and d.image == null and d.buf.len() <= size_limit and !d.buf.indexing();
}

fn whole(a: *App, d: *Doc) ![]u8 {
    const s = try a.gpa.alloc(u8, d.buf.len());
    return d.buf.read(0, s);
}

/// What differs between two texts, on whole characters.
pub fn differ(old: []const u8, new: []const u8) struct { lo: usize, old: usize, new: usize } {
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
    const line = @import("../text/text.zig").countNewlines(s[0..start]);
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

pub const Span = struct { start: Position, end: Position };
const Change = struct { range: ?Span = null, text: []const u8 };

/// Tell a text's servers what has changed in it.
pub fn push(a: *App, d: *Doc) !void {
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
pub fn open(a: *App, d: *Doc, i: usize, s: *lsp.Server) !void {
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
pub fn syncNotebook(a: *App, f: *Doc) !void {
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

pub fn detach(a: *App, s: ?*lsp.Server) void {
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
