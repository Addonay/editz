//! Changes to files that servers ask for.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const ask = @import("jumps.zig").ask;
const Texts = @import("positions.zig").Texts;
const arr = @import("positions.zig").arr;
const docOf = @import("positions.zig").docOf;
const docOfUri = @import("positions.zig").docOfUri;
const get = @import("positions.zig").get;
const int = @import("positions.zig").int;
const rangeOf = @import("positions.zig").rangeOf;
const serverFor = @import("positions.zig").serverFor;
const str = @import("positions.zig").str;
const differ = @import("sync.zig").differ;

/// Note every text's version before asking a server to change some.
pub fn noteVersions(a: *App) !void {
    a.intel.seen.clearRetainingCapacity();
    var it: Texts = .{ .a = a };
    while (it.next()) |d| try a.intel.seen.append(a.gpa, .{ .doc = d.uid, .version = d.version });
}
pub fn refusal(e: anyerror) []const u8 {
    return switch (e) {
        error.Stale => "the text has changed since; try again",
        error.ReadOnly => "a file it would change is read-only here",
        error.OverlappingEdits => "the language server's changes overlap",
        error.Unsupported => "it wants to create, move or delete files, which is not supported",
        else => @errorName(e),
    };
}

/// A server's edits in the order of the text, checked but not applied.
pub fn convert(a: *App, d: *Doc, list: []const Value, utf16: bool) ![]const doc_mod.Edit {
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

pub fn applyWorkspace(a: *App, edit: ?Value, utf16: bool) !usize {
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
pub fn formatted(a: *App, q: lsp.Pending, r: ?Value, utf16: bool) !void {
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
