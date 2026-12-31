//! Places in the text as servers count them, and which document they mean.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const term = @import("../screen/term.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const push = @import("sync.zig").push;

/// Servers count columns in UTF-8 bytes or, by default, in UTF-16 units.
pub fn offset(d: *const Doc, line: usize, char: usize, utf16: bool) usize {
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
pub const Position = struct { line: usize, character: usize };
pub fn position(d: *const Doc, pos: usize, utf16: bool) Position {
    const line = d.buf.lineOf(pos);
    const start = d.buf.lineStart(line);
    if (!utf16) return .{ .line = line, .character = pos - start };
    var units: Units = .{ .d = d, .at = start, .end = pos };
    while (units.step()) {}
    return .{ .line = line, .character = units.n };
}

pub fn get(v: ?Value, name: []const u8) ?Value {
    const x = v orelse return null;
    return if (x == .object) x.object.get(name) else null;
}
pub fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}
pub fn int(v: ?Value) ?i64 {
    const x = v orelse return null;
    return if (x == .integer) x.integer else null;
}
pub fn num(v: ?Value) usize {
    return @intCast(std.math.clamp(int(v) orelse 0, 0, std.math.maxInt(u32)));
}
pub fn arr(v: ?Value) []const Value {
    const x = v orelse return &.{};
    return if (x == .array) x.array.items else &.{};
}
pub fn rangeOf(d: *const Doc, r: ?Value, utf16: bool) [2]usize {
    const s = get(r, "start");
    const e = get(r, "end");
    const lo = offset(d, num(get(s, "line")), num(get(s, "character")), utf16);
    return .{ lo, @max(offset(d, num(get(e, "line")), num(get(e, "character")), utf16), lo) };
}

/// Every text a server can know about: files, and the cells of notebooks.
pub const Texts = struct {
    a: *App,
    i: usize = 0,
    j: usize = 0,

    pub fn next(t: *Texts) ?*Doc {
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
pub fn docOf(a: *App, uid: usize) ?*Doc {
    var it: Texts = .{ .a = a };
    while (it.next()) |d| if (d.uid == uid) return d;
    return null;
}
/// The address servers know a text by.
pub fn uriOf(al: Allocator, d: *const Doc) ![]const u8 {
    const f = d.owner orelse return lsp.uri(al, d.path orelse return error.NoPath);
    const u = try lsp.uri(al, f.path orelse return error.NoPath);
    defer al.free(u);
    return std.fmt.allocPrint(al, "vscode-notebook-cell{s}#c{d}", .{ u["file".len..], d.uid });
}
pub fn cellOfUri(a: *App, u: []const u8) ?*Doc {
    if (!std.mem.startsWith(u8, u, "vscode-notebook-cell:")) return null;
    const i = std.mem.findLast(u8, u, "#c") orelse return null;
    return docOf(a, std.fmt.parseInt(usize, u[i + 2 ..], 10) catch return null);
}
pub fn docOfUri(a: *App, u: []const u8) ?*Doc {
    if (cellOfUri(a, u)) |d| return d;
    const path = (lsp.pathOf(a.gpa, u) catch null) orelse return null;
    defer a.gpa.free(path);
    for (a.docs.items) |d| if (d.note == null and d.path != null and std.mem.eql(u8, d.path.?, path)) return d;
    return null;
}

pub fn serverAt(d: *const Doc, i: usize) ?*lsp.Server {
    const s: *lsp.Server = @ptrCast(@alignCast(d.servers[i] orelse return null));
    return if (s.state == .running) s else null;
}
/// The server that can do this for a text, with what it knows as it was last sent.
pub fn quietServer(d: *const Doc, kind: lsp.Kind) ?*lsp.Server {
    for (0..2) |i| if (serverAt(d, i)) |s| if (s.caps.contains(kind)) return s;
    return null;
}
/// The same, after telling it the current text.
pub fn serverFor(a: *App, d: *Doc, kind: lsp.Kind) ?*lsp.Server {
    const s = quietServer(d, kind) orelse return null;
    push(a, d) catch return null;
    return if (d.sent == d.version) s else null;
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
