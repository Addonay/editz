//! What a call expects, and fixes for problems.
const std = @import("std");
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const term = @import("../screen/term.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const applyWorkspace = @import("edits.zig").applyWorkspace;
const noteVersions = @import("edits.zig").noteVersions;
const refusal = @import("edits.zig").refusal;
const Fix = @import("intel.zig").Fix;
const Kept = @import("intel.zig").Kept;
const contents = @import("intel.zig").contents;
const arr = @import("positions.zig").arr;
const docOf = @import("positions.zig").docOf;
const get = @import("positions.zig").get;
const num = @import("positions.zig").num;
const position = @import("positions.zig").position;
const serverAt = @import("positions.zig").serverAt;
const str = @import("positions.zig").str;
const uriOf = @import("positions.zig").uriOf;
const Span = @import("sync.zig").Span;
const push = @import("sync.zig").push;

/// Is there a bracket before `pos` that is still open?
pub fn inCall(d: *const Doc, pos: usize) bool {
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

pub fn signature(a: *App, q: lsp.Pending, r: ?Value, utf16: bool) !void {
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
pub fn fixesArrived(a: *App, s: *lsp.Server, q: lsp.Pending, r: ?Value, v: std.json.Parsed(Value)) !bool {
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
pub fn useFix(a: *App, i: usize) !void {
    const f = &(a.intel.fixes orelse return);
    if (i >= f.list.items.len) return;
    const x = f.list.items[i];
    defer a.intel.closeFixes(a.gpa);
    if (get(x.value, "edit") == null and get(x.value, "command") == null and x.server.caps.contains(.action)) return x.server.request(.action, "codeAction/resolve", .{ .doc = f.doc }, x.value);
    try perform(a, x.server, x.value);
}
pub fn perform(a: *App, s: *lsp.Server, v: Value) !void {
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

test "where a call ends" {
    const text = "f(a, g[1], .{ .x = 2 }); h(1)";
    const d = try doc_mod.testDoc(text, "a.zig");
    defer d.destroy();
    for ([_]struct { usize, bool }{ .{ 1, false }, .{ 2, true }, .{ 7, true }, .{ 14, true }, .{ 22, true }, .{ 23, false }, .{ 27, true }, .{ 29, false } }) |c|
        try std.testing.expectEqual(c[1], inCall(d, c[0]));
}
