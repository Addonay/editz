//! Errors and warnings.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Color = canvas.Color;

const showCard = @import("hover.zig").showCard;
const size_limit = @import("intel.zig").size_limit;
const Texts = @import("positions.zig").Texts;
const arr = @import("positions.zig").arr;
const docOf = @import("positions.zig").docOf;
const docOfUri = @import("positions.zig").docOfUri;
const get = @import("positions.zig").get;
const int = @import("positions.zig").int;
const rangeOf = @import("positions.zig").rangeOf;
const str = @import("positions.zig").str;

pub fn diagnostics(a: *App, s: *lsp.Server, p: ?Value) !void {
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
        // Servers that do not say so with a tag say it in words.
        const unused = for (arr(get(x, "tags"))) |t| {
            if (t == .integer and t.integer == 1) break true;
        } else std.ascii.startsWithIgnoreCase(text, "unused ");
        try d.diags.append(d.gpa, .{ .lo = r[0], .hi = r[1], .level = @intCast(std.math.clamp(int(get(x, "severity")) orelse 1, 1, 4)), .text = text, .source = source, .by = by, .unused = unused, .raw = try dupe(al, x) });
    }
    std.mem.sort(doc_mod.Diag, d.diags.items, {}, struct {
        fn less(_: void, x: doc_mod.Diag, y: doc_mod.Diag) bool {
            return x.lo < y.lo;
        }
    }.less);
}

pub fn levelColor(a: *const App, level: u8) Color {
    return switch (level) {
        1...4 => a.th.marks[level - 1].ink,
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
pub fn dropDiags(d: *Doc, by: u1) void {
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

pub fn clearPlaces(a: *App, title: []const u8) void {
    a.intel.places.clearRetainingCapacity();
    _ = a.intel.place_arena.reset(.retain_capacity);
    a.intel.title = title;
}

pub fn readLines(a: *App) !void {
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
/// The problem that the cursor is on: the worst, and of those the shortest.
pub fn current(d: *const Doc) ?*const doc_mod.Diag {
    const at = d.main().head;
    var best: ?*const doc_mod.Diag = null;
    for (d.diags.items) |*x| {
        if (x.lo > at or x.hi < at) continue;
        const b = best orelse {
            best = x;
            continue;
        };
        if (x.level < b.level or x.level == b.level and x.hi - x.lo < b.hi - b.lo) best = x;
    }
    return best;
}
/// Show all of that one, or the next if it is shown already.
pub fn expand(a: *App) !void {
    const d = a.doc() orelse return;
    const x = current(d) orelse return;
    if (a.intel.card) |c| if (c.doc == d.uid and c.lo == x.lo and c.hi == x.hi) return nextProblem(a);
    try showCard(a, d, .{ x.lo, x.hi }, "", true);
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
