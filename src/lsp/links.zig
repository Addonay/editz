//! With Ctrl held, what is under the mouse becomes a link if it leads
//! somewhere: a definition, a file that exists, or a web address.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const jumps = @import("jumps.zig");
const positions = @import("positions.zig");
const notebook = @import("../notebook/notebook.zig");
const page = @import("../preview/page.zig");
const doc_mod = @import("../text/doc.zig");
const Aim = @import("hover.zig").Aim;
const App = @import("../ui/ui.zig").App;
const panes = @import("../ui/panes.zig");
const Doc = doc_mod.Doc;

const get = positions.get;
const num = positions.num;
const str = positions.str;

pub const Target = union(enum) {
    nowhere,
    /// A language server was asked.
    asked,
    web: []const u8,
    file: struct { path: []const u8, line: usize, col: usize },
    place: struct { uri: []const u8, line: usize, col: usize, utf16: bool },
};
/// What the mouse was on last, with Ctrl held.
pub const Link = struct {
    doc: u64 = 0,
    version: u64 = 0,
    lo: usize = 0,
    hi: usize = 0,
    to: Target = .nowhere,

    fn clear(l: *Link, gpa: Allocator) void {
        switch (l.to) {
            .web => |s| gpa.free(s),
            .file => |x| gpa.free(x.path),
            .place => |x| gpa.free(x.uri),
            .nowhere, .asked => {},
        }
        l.* = .{};
    }
    pub fn deinit(l: *Link, gpa: Allocator) void {
        l.clear(gpa);
    }
    pub fn leads(l: *const Link) bool {
        return l.to != .nowhere and l.to != .asked;
    }
    fn covers(l: *const Link, d: *const Doc, pos: usize) bool {
        return l.doc == d.uid and l.version == d.version and pos >= l.lo and pos < l.hi;
    }
};

/// The text to draw as a link.
pub fn shown(a: *const App, d: *const Doc) ?[2]usize {
    const l = &a.intel.link;
    if (!a.ctrl or !l.leads() or l.doc != d.uid or l.version != d.version) return null;
    return .{ l.lo, l.hi };
}

const Spot = struct { d: *Doc, pos: usize };
/// The character under the mouse.
fn under(a: *App) ?Spot {
    const d = switch (a.hitAt() orelse return null) {
        .code => a.doc() orelse return null,
        .note => |x| if (x == .cell) notebook.pointedAt(a, x.cell) orelse return null else return null,
        else => return null,
    };
    if (d.image != null or (d.owner == null and d.view != .text)) return null;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const pos = a.charAt(d) orelse return null;
    const c = d.buf.byte(pos) orelse return null;
    return if (std.ascii.isWhitespace(c)) null else .{ .d = d, .pos = pos };
}

/// Keep up with the mouse, the key and the text. True when it looks different.
pub fn update(a: *App) !bool {
    const l = &a.intel.link;
    const had = l.leads();
    if (!a.ctrl or a.drag != .none or !a.moused) {
        l.clear(a.gpa);
        return had;
    }
    // What is said about a name would lie over the links beside it.
    const card = if (a.intel.card) |c| !c.by_key else false;
    if (card) a.intel.closeCard(a.gpa);
    const from = a.look(panes.under(a) orelse a.p);
    defer _ = a.look(from);
    const at = under(a) orelse {
        l.clear(a.gpa);
        return had or card;
    };
    if (l.covers(at.d, at.pos)) return card;
    try find(a, at.d, at.pos);
    return had or card or l.leads();
}

/// Go where the link under the mouse leads.
pub fn follow(a: *App) !bool {
    a.ctrl = true;
    _ = try update(a);
    const l = &a.intel.link;
    if (!l.leads()) return false;
    const d = positions.docOf(a, l.doc) orelse return false;
    // Going there closes files and changes the link.
    const al = a.frame.allocator();
    const lo = l.lo;
    switch (l.to) {
        .nowhere, .asked => unreachable,
        .web => |s| try page.openWeb(a, s),
        .file => |x| {
            const path = try al.dupe(u8, x.path);
            const line, const col = .{ x.line, x.col };
            d.select(.at(lo));
            try jumps.remember(a, d);
            try a.openAt(path, line);
            if (line > 0 and col > 1 and a.goto_line == null) if (a.doc()) |to| if (to.view == .text) to.select(.at(to.posAt(to.buf.lineOf(to.main().head), col - 1)));
            a.focus = .code;
        },
        .place => |x| {
            const uri = try al.dupe(u8, x.uri);
            const line, const col, const utf16 = .{ x.line, x.col, x.utf16 };
            d.select(.at(lo));
            try jumps.remember(a, d);
            const to = try jumps.goTo(a, uri) orelse return true;
            to.select(.at(positions.offset(to, line, col, utf16)));
            to.reveal = .center;
            a.focus = .code;
        },
    }
    return true;
}

fn find(a: *App, d: *Doc, pos: usize) !void {
    const l = &a.intel.link;
    l.clear(a.gpa);
    const w = d.wordAt(pos);
    l.* = .{ .doc = d.uid, .version = d.version, .lo = @min(w.lo(), pos), .hi = @max(w.hi(), pos + 1) };
    if (try written(a, d, pos)) return;
    const c = d.buf.byte(l.lo) orelse return;
    if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '@' and c != '$' and c != '#' and c < 0x80) return;
    if (positions.serverFor(a, d, .definition) == null) return;
    jumps.askIn(a, d, .link, pos) catch return;
    l.to = .asked;
}

fn ends(c: u8) bool {
    return switch (c) {
        0...' ', '"', '\'', '`', '<', '>', '(', ')', '[', ']', '{', '}', '|', ',', ';', '=' => true,
        else => false,
    };
}
/// An address or a file name that is written there.
fn written(a: *App, d: *Doc, pos: usize) !bool {
    const l = &a.intel.link;
    const from = pos -| 1000;
    var buf: [2000]u8 = undefined;
    const s = d.buf.read(from, &buf);
    const at = pos - from;
    if (at >= s.len) return false;
    if (webIn(s, at)) |r| {
        l.lo = from + r[0];
        l.hi = from + r[1];
        l.to = .{ .web = try a.gpa.dupe(u8, s[r[0]..r[1]]) };
        return true;
    }
    if (ends(s[at])) return false;
    var lo = at;
    var hi = at;
    while (lo > 0 and !ends(s[lo - 1])) lo -= 1;
    while (hi < s.len and !ends(s[hi])) hi += 1;
    while (hi > lo and (s[hi - 1] == '.' or s[hi - 1] == ':')) hi -= 1;
    if (at >= hi) return false;
    var name = s[lo..hi];
    if (std.mem.findAny(u8, name, "./") == null) return false;
    // `name:12:5`, and `page.md#part`.
    var place = [2]usize{ 0, 0 };
    if (try fileFor(a, d, name)) |p| return found(a, p, from + lo, from + hi, place);
    for (0..2) |_| {
        const i = std.mem.findScalarLast(u8, name, ':') orelse break;
        const n = std.fmt.parseInt(usize, name[i + 1 ..], 10) catch break;
        place[1] = place[0];
        place[0] = n;
        name = name[0..i];
    }
    if (std.mem.findAny(u8, name, "#?")) |i| if (i > 0) {
        name = name[0..i];
    };
    if (name.len == hi - lo) return false;
    return found(a, try fileFor(a, d, name) orelse return false, from + lo, from + hi, place);
}
fn found(a: *App, path: []const u8, lo: usize, hi: usize, place: [2]usize) bool {
    const l = &a.intel.link;
    l.lo = lo;
    l.hi = hi;
    l.to = .{ .file = .{ .path = path, .line = place[0], .col = place[1] } };
    return true;
}
/// The full name of the file that is meant, if it exists.
fn fileFor(a: *App, d: *Doc, name: []const u8) !?[]const u8 {
    if (name.len < 3 or name.len > 1000) return null;
    const own = (d.owner orelse d).path;
    const beside = if (own) |p| std.fs.path.dirname(p) orelse "/" else a.root;
    const home = std.mem.startsWith(u8, name, "~/");
    const bases = [_][]const u8{ if (home) a.env.get("HOME") orelse return null else beside, a.root };
    const rest = if (home) name[2..] else name;
    for (bases, 0..) |b, i| {
        // On a web site `/x` is in the project.
        const inner = if (i == 1) std.mem.trimStart(u8, rest, "/") else rest;
        const full = try std.fs.path.resolve(a.gpa, &.{ b, inner });
        const st = Io.Dir.cwd().statFile(a.io, full, .{}) catch {
            a.gpa.free(full);
            continue;
        };
        if (st.kind == .file and !(own != null and std.mem.eql(u8, own.?, full))) return full;
        a.gpa.free(full);
    }
    return null;
}

/// The web address around `at`.
fn webIn(s: []const u8, at: usize) ?[2]usize {
    var i = at + 1;
    while (i > 0) {
        i -= 1;
        if (std.ascii.isWhitespace(s[i])) return null;
        const t = s[i..];
        const skip: usize = if (std.mem.startsWith(u8, t, "https://")) 8 else if (std.mem.startsWith(u8, t, "http://")) 7 else continue;
        var n: usize = skip;
        var open: usize = 0;
        while (n < t.len) : (n += 1) switch (t[n]) {
            0...' ', '"', '\'', '`', '<', '>', '|', '\\', '^', '{', '}', '[', ']' => break,
            '(' => open += 1,
            // Belongs to the address only if it was opened in it.
            ')' => if (open == 0) break else {
                open -= 1;
            },
            else => {},
        };
        while (n > skip and std.mem.findScalar(u8, ".,;:!?", t[n - 1]) != null) n -= 1;
        return if (n > skip and at < i + n) .{ i, i + n } else null;
    }
    return null;
}

/// A server said where the name is defined. The answer itself is not kept.
pub fn answered(a: *App, q: anytype, r: ?Value, utf16: bool) !bool {
    const l = &a.intel.link;
    const d = positions.docOf(a, q.doc) orelse return false;
    if (l.to != .asked or d.version != q.version or !l.covers(d, q.pos)) return false;
    l.to = .nowhere;
    const one = switch (r orelse return false) {
        .array => |x| if (x.items.len > 0) x.items[0] else return false,
        .object => r,
        else => return false,
    };
    const uri = str(get(one, "uri")) orelse str(get(one, "targetUri")) orelse return false;
    const span = get(one, "range") orelse get(one, "targetSelectionRange") orelse return false;
    const own = try positions.uriOf(a.gpa, d);
    defer a.gpa.free(own);
    if (std.mem.eql(u8, own, uri)) {
        // Already there.
        const x = positions.rangeOf(d, span, utf16);
        if (q.pos >= x[0] and q.pos <= x[1]) return false;
    }
    if (get(one, "originSelectionRange")) |o| {
        const x = positions.rangeOf(d, o, utf16);
        if (q.pos >= x[0] and q.pos < x[1] and d.buf.lineOf(x[0]) == d.buf.lineOf(x[1])) {
            l.lo = x[0];
            l.hi = x[1];
        }
    }
    const start = get(span, "start");
    l.to = .{ .place = .{ .uri = try a.gpa.dupe(u8, uri), .line = num(get(start, "line")), .col = num(get(start, "character")), .utf16 = utf16 } };
    return false;
}

test "web addresses in text" {
    const t = std.testing;
    const s = "see (https://a.b/c_(d)?x=1), or http://q.";
    const r = webIn(s, 10).?;
    try t.expectEqualStrings("https://a.b/c_(d)?x=1", s[r[0]..r[1]]);
    try t.expectEqual(null, webIn(s, 1));
    try t.expectEqual(null, webIn(s, 26));
    const e = webIn(s, s.len - 3).?;
    try t.expectEqualStrings("http://q", s[e[0]..e[1]]);
}
