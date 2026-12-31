//! Reading and writing the JSON of notebooks, leaving cells that did not
//! change as they were.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ui = @import("../ui/ui.zig");
const doc_mod = @import("../text/doc.zig");
const syntax = @import("../syntax/syntax.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const Cell = @import("notebook.zig").Cell;
const Kind = @import("notebook.zig").Kind;
const Notebook = @import("notebook.zig").Notebook;

/// Pictures that the terminal can forget, once somebody can tell it.
var next_uid: usize = 1;

fn space(s: []const u8, from: usize) usize {
    return std.mem.findNonePos(u8, s, from, " \t\r\n") orelse s.len;
}
/// The end of the JSON value that starts at `from`.
fn skip(s: []const u8, from: usize) usize {
    var i = from;
    var depth: usize = 0;
    while (i < s.len) {
        switch (s[i]) {
            '"' => {
                i += 1;
                while (i < s.len and s[i] != '"') i += if (s[i] == '\\') 2 else 1;
            },
            '{', '[' => depth += 1,
            '}', ']' => {
                if (depth == 0) return i;
                depth -= 1;
            },
            ',', ' ', '\n', '\r', '\t', ':' => if (depth == 0) return i,
            else => {},
        }
        i += 1;
        if (depth == 0 and i <= s.len and (s[i - 1] == '"' or s[i - 1] == '}' or s[i - 1] == ']')) return i;
    }
    return @min(i, s.len);
}

/// Where the items of the top-level list `name` are. The JSON is valid.
fn itemsOf(gpa: Allocator, s: []const u8, name: []const u8, out: *std.ArrayList([2]usize)) !?[2]usize {
    var i = space(s, 0);
    if (i >= s.len or s[i] != '{') return null;
    i = space(s, i + 1);
    while (i < s.len and s[i] == '"') {
        const end = skip(s, i);
        const k = s[i + 1 .. end - 1];
        i = space(s, space(s, end) + 1);
        if (std.mem.eql(u8, k, name) and i < s.len and s[i] == '[') {
            const open = i + 1;
            i = space(s, open);
            while (i < s.len and s[i] != ']') {
                const e = skip(s, i);
                try out.append(gpa, .{ i, e });
                i = space(s, e);
                if (i < s.len and s[i] == ',') i = space(s, i + 1);
            }
            return .{ open, i };
        }
        i = space(s, skip(s, i));
        if (i < s.len and s[i] == ',') i = space(s, i + 1);
    }
    return null;
}

pub fn get(v: ?Value, name: []const u8) ?Value {
    const x = v orelse return null;
    return if (x == .object) x.object.get(name) else null;
}
pub fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}
pub fn number(v: ?Value) ?i64 {
    return switch (v orelse return null) {
        .integer => |x| x,
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}
/// Text that may be split into a list of lines.
pub fn joined(al: Allocator, v: ?Value) ![]const u8 {
    return switch (v orelse return "") {
        .string => |s| s,
        .array => |x| blk: {
            var out: std.ArrayList(u8) = .empty;
            for (x.items) |l| if (l == .string) try out.appendSlice(al, l.string);
            break :blk out.items;
        },
        else => "",
    };
}

pub fn newCell(n: *Notebook, kind: Kind, source: []const u8) !*Cell {
    const c = try n.gpa.create(Cell);
    errdefer n.gpa.destroy(c);
    const d = try Doc.create(n.gpa, n.io);
    errdefer d.destroy();
    d.crlf = false;
    d.indent = 4;
    d.tabs = false;
    if (source.len > 0) d.buf.insert(0, source);
    d.version += 1;
    c.* = .{ .uid = next_uid, .kind = kind, .doc = d, .seen = d.version, .arena = .init(n.gpa), .kept = .init(n.gpa) };
    d.lang = langOf(n, kind);
    d.owner = n.file;
    next_uid += 1;
    return c;
}
pub fn langOf(n: *const Notebook, kind: Kind) *const syntax.Lang {
    return switch (kind) {
        .code => n.lang,
        .markdown => syntax.detect("x.md", ""),
        .raw => &syntax.Lang.plain,
    };
}

/// Read the file's text again. Results of cells that are still there are kept.
fn load(n: *Notebook, a: ?*App, d: *Doc) !void {
    n.version = d.version;
    n.changed = false;
    var old = n.cells;
    n.cells = .empty;
    defer {
        for (old.items) |c| {
            if (a) |x| x.forgetDoc(c.doc);
            c.destroy(n.gpa);
        }
        old.deinit(n.gpa);
    }
    _ = n.arena.reset(.free_all);
    const al = n.arena.allocator();
    n.broken = null;
    const text = d.buf.read(0, try al.alloc(u8, d.buf.len()));
    if (std.mem.trim(u8, text, " \r\n\t").len == 0) {
        // A new notebook.
        n.head = "{\n \"cells\": [";
        n.tail = "],\n \"metadata\": {\n  \"kernelspec\": {\n   \"display_name\": \"Python 3\",\n   \"language\": \"python\",\n   \"name\": \"python3\"\n  },\n  \"language_info\": {\n   \"name\": \"python\"\n  }\n },\n \"nbformat\": 4,\n \"nbformat_minor\": 5\n}\n";
        n.ids = true;
        try n.cells.append(n.gpa, try newCell(n, .code, ""));
        n.editing = true;
        return;
    }
    const v = std.json.parseFromSliceLeaky(Value, al, text, .{ .parse_numbers = false, .duplicate_field_behavior = .use_last }) catch {
        n.broken = "This is not valid JSON";
        return;
    };
    var spans: std.ArrayList([2]usize) = .empty;
    const list = get(v, "cells");
    const range = try itemsOf(al, text, "cells", &spans);
    if (list == null or list.? != .array or range == null or spans.items.len != list.?.array.items.len) {
        n.broken = "This notebook has no cells in the current format";
        return;
    }
    const meta = get(v, "metadata");
    const lang = str(get(get(meta, "language_info"), "name")) orelse str(get(get(meta, "kernelspec"), "language")) orelse "python";
    n.python = std.ascii.eqlIgnoreCase(lang, "python") or std.ascii.eqlIgnoreCase(lang, "ipython");
    n.lang = syntax.detect("x.py", "");
    for (&syntax.langs) |*l| if (std.ascii.eqlIgnoreCase(l.name, lang)) {
        n.lang = l;
    };
    n.ids = (number(get(v, "nbformat")) orelse 4) >= 4 and (number(get(v, "nbformat_minor")) orelse 0) >= 5;
    n.head = std.mem.trimEnd(u8, text[0..range.?[0]], " \r\n\t");
    n.tail = std.mem.trimStart(u8, text[range.?[1]..], " \r\n\t");
    for (list.?.array.items, spans.items, 0..) |x, sp, i| {
        const kind: Kind = if (std.mem.eql(u8, str(get(x, "cell_type")) orelse "", "code")) .code else if (std.mem.eql(u8, str(get(x, "cell_type")) orelse "", "markdown")) .markdown else .raw;
        const c = try newCell(n, kind, try joined(al, get(x, "source")));
        errdefer c.destroy(n.gpa);
        c.raw = text[sp[0]..sp[1]];
        c.value = x;
        c.count = number(get(x, "execution_count"));
        if (get(x, "outputs")) |o| if (o == .array) try c.outputs.appendSlice(n.gpa, o.array.items);
        // Results that are on their way find their cell by this.
        if (i < old.items.len and old.items[i].kind == kind) {
            c.uid = old.items[i].uid;
            c.state = old.items[i].state;
            // So do those that came while the text was being changed.
            const was = old.items[i];
            if (was.fresh and std.mem.eql(u8, try was.text(al), try c.text(al))) {
                c.outputs.clearRetainingCapacity();
                std.mem.swap(std.ArrayList(Value), &c.outputs, &was.outputs);
                std.mem.swap(std.heap.ArenaAllocator, &c.arena, &was.arena);
                was.forgetItems();
                c.count = was.count;
                c.seconds = was.seconds;
                c.ok = was.ok;
                c.fresh = true;
                c.raw = "";
                n.changed = true;
            } else if (was.fresh) if (a) |app| app.say(true, "A cell was changed while it ran, so its results were left out", .{});
        }
        try n.cells.append(n.gpa, c);
    }
    if (n.cells.items.len == 0) try n.cells.append(n.gpa, try newCell(n, .code, ""));
    n.sel = @min(n.sel, n.cells.items.len - 1);
    if (n.cells.items.len != old.items.len) n.editing = false;
}

/// The notebook of a document, up to date.
pub fn of(a: *App, d: *Doc) !*Notebook {
    if (d.note) |n| {
        if (n.version != d.version and !d.buf.indexing()) try load(n, a, d);
        return n;
    }
    const n = try a.gpa.create(Notebook);
    n.* = .{ .gpa = a.gpa, .io = a.io, .arena = .init(a.gpa), .file = d, .lang = syntax.detect("x.py", "") };
    d.note = n;
    try load(n, a, d);
    n.top = 0;
    return n;
}

fn put(w: *Io.Writer, v: Value, depth: usize) Io.Writer.Error!void {
    switch (v) {
        .object => |o| {
            if (o.count() == 0) return w.writeAll("{}");
            try w.writeAll("{\n");
            var it = o.iterator();
            var first = true;
            while (it.next()) |e| {
                if (!first) try w.writeAll(",\n");
                first = false;
                try w.splatByteAll(' ', depth + 1);
                try std.json.Stringify.value(e.key_ptr.*, .{}, w);
                try w.writeAll(": ");
                try put(w, e.value_ptr.*, depth + 1);
            }
            try w.writeByte('\n');
            try w.splatByteAll(' ', depth);
            try w.writeByte('}');
        },
        .array => |x| {
            if (x.items.len == 0) return w.writeAll("[]");
            try w.writeAll("[\n");
            for (x.items, 0..) |y, i| {
                if (i > 0) try w.writeAll(",\n");
                try w.splatByteAll(' ', depth + 1);
                try put(w, y, depth + 1);
            }
            try w.writeByte('\n');
            try w.splatByteAll(' ', depth);
            try w.writeByte(']');
        },
        .number_string => |s| try w.writeAll(s),
        else => try std.json.Stringify.value(v, .{}, w),
    }
}

/// Text as the list of lines that Jupyter writes.
pub fn lineList(al: Allocator, s: []const u8) !Value {
    var out: std.json.Array = .init(al);
    var i: usize = 0;
    while (i < s.len) {
        const e = if (std.mem.findScalarPos(u8, s, i, '\n')) |x| x + 1 else s.len;
        try out.append(.{ .string = s[i..e] });
        i = e;
    }
    return .{ .array = out };
}

fn writeCell(n: *Notebook, c: *Cell, al: Allocator, w: *Io.Writer) !void {
    if (c.raw.len > 0 and c.seen == c.doc.version) return w.writeAll(c.raw);
    var o: std.json.ObjectMap = .empty;
    if (c.value) |v| if (v == .object) {
        var it = v.object.iterator();
        while (it.next()) |e| try o.put(al, e.key_ptr.*, e.value_ptr.*);
    };
    const new = o.count() == 0;
    try o.put(al, "cell_type", .{ .string = @tagName(c.kind) });
    if (c.kind == .code) {
        try o.put(al, "execution_count", if (c.count) |x| .{ .integer = x } else .null);
    } else {
        _ = o.orderedRemove("execution_count");
        _ = o.orderedRemove("outputs");
    }
    if (new and n.ids) try o.put(al, "id", .{ .string = try std.fmt.allocPrint(al, "{x:0>8}", .{std.hash.Wyhash.hash(c.uid, d_salt(n)) >> 32}) });
    if (o.get("metadata") == null) try o.put(al, "metadata", .{ .object = .empty });
    if (c.kind == .code) {
        var list: std.json.Array = .init(al);
        try list.appendSlice(c.outputs.items);
        try o.put(al, "outputs", .{ .array = list });
    }
    try o.put(al, "source", try lineList(al, try c.text(al)));
    try put(w, .{ .object = o }, 2);
}
/// Makes cell names differ between notebooks and sessions.
fn d_salt(n: *Notebook) []const u8 {
    const now = Io.Clock.real.now(n.io).nanoseconds;
    return n.arena.allocator().dupe(u8, std.mem.asBytes(&now)) catch "";
}

pub fn pending(d: *const Doc) bool {
    const n = d.note orelse return false;
    if (n.broken != null) return false;
    if (n.changed) return true;
    for (n.cells.items) |c| if (c.seen != c.doc.version) return true;
    return false;
}

/// Put changes in cells into the file's text.
pub fn sync(d: *Doc) !void {
    if (!pending(d)) return;
    const n = d.note.?;
    // The text was changed without the cells: `load` comes first.
    if (n.version != d.version) return;
    var arena: std.heap.ArenaAllocator = .init(n.gpa);
    defer arena.deinit();
    const al = arena.allocator();
    var out: Io.Writer.Allocating = .init(al);
    const w = &out.writer;
    try w.writeAll(n.head);
    const starts = try al.alloc([2]usize, n.cells.items.len);
    for (n.cells.items, starts, 0..) |c, *s, i| {
        try w.writeAll(if (i == 0) "\n  " else ",\n  ");
        s[0] = out.written().len;
        try writeCell(n, c, al, w);
        s[1] = out.written().len;
    }
    try w.writeAll("\n ");
    try w.writeAll(n.tail);
    const new = out.written();
    const old = d.buf.read(0, try al.alloc(u8, d.buf.len()));
    var lo: usize = 0;
    while (lo < old.len and lo < new.len and old[lo] == new[lo]) lo += 1;
    var tail: usize = 0;
    while (tail < old.len - lo and tail < new.len - lo and old[old.len - 1 - tail] == new[new.len - 1 - tail]) tail += 1;
    if (lo < new.len or lo < old.len) try d.change(&.{.{ .lo = lo, .hi = old.len - tail, .text = new[lo .. new.len - tail] }});
    for (n.cells.items, starts) |c, s| {
        if (c.raw.len == 0 or c.seen != c.doc.version) {
            c.raw = "";
            c.value = null;
            _ = c.kept.reset(.retain_capacity);
            c.raw = try c.kept.allocator().dupe(u8, new[s[0]..s[1]]);
            c.value = std.json.parseFromSliceLeaky(Value, c.kept.allocator(), c.raw, .{ .parse_numbers = false }) catch null;
        }
        c.fresh = false;
        c.seen = c.doc.version;
    }
    n.changed = false;
    n.version = d.version;
}

/// Before anything looks at the files' texts.
pub fn syncAll(a: *App) void {
    for (a.docs.items) |d| {
        reread(a, d);
        sync(d) catch |e| a.say(true, "Notebook not updated: {s}", .{@errorName(e)});
    }
}
/// Results are waiting, but the text was changed without the cells.
pub fn reread(a: *App, d: *Doc) void {
    const n = d.note orelse return;
    if (n.version != d.version and pending(d) and !d.buf.indexing()) load(n, a, d) catch {};
}

test "cells keep their exact text until they change" {
    const t = std.testing;
    const src =
        \\{
        \\ "cells": [
        \\  {
        \\   "cell_type": "markdown",
        \\   "metadata": {},
        \\   "source": [
        \\    "# Title [x], {y}\n",
        \\    "text"
        \\   ]
        \\  },
        \\  {
        \\   "cell_type": "code",
        \\   "execution_count": 3,
        \\   "metadata": {"odd":   [1.50, "]"]},
        \\   "outputs": [],
        \\   "source": "a = 1"
        \\  }
        \\ ],
        \\ "metadata": {},
        \\ "nbformat": 4,
        \\ "nbformat_minor": 5
        \\}
        \\
    ;
    const d = try Doc.create(t.allocator, t.io);
    defer d.destroy();
    try d.insert(.none, &.{src});
    const n = try t.allocator.create(Notebook);
    n.* = .{ .gpa = t.allocator, .io = t.io, .arena = .init(t.allocator), .lang = syntax.detect("x.py", "") };
    d.note = n;
    try load(n, null, d);
    try t.expectEqual(null, n.broken);
    try t.expectEqual(2, n.cells.items.len);
    try t.expectEqual(3, n.cells.items[1].count.?);
    try t.expect(!pending(d));
    const x = n.cells.items[0];
    x.doc.select(.at(x.doc.buf.len()));
    try x.doc.insert(.none, &.{"!\nmore"});
    try t.expect(pending(d));
    try sync(d);
    try t.expect(!pending(d));
    const buf = try t.allocator.alloc(u8, d.buf.len());
    defer t.allocator.free(buf);
    const want = try std.mem.replaceOwned(u8, t.allocator, src, "\"text\"", "\"text!\\n\",\n    \"more\"");
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, d.buf.read(0, buf));
    // The other cell, when changed, keeps its odd number.
    const y = n.cells.items[1];
    try y.doc.insert(.none, &.{"b = 2\n"});
    try sync(d);
    const buf2 = try t.allocator.alloc(u8, d.buf.len());
    defer t.allocator.free(buf2);
    try t.expect(std.mem.find(u8, d.buf.read(0, buf2), "1.50") != null);
    // And it can all be taken back.
    while (d.undos.items.len > 1) _ = try d.undo();
    try load(n, null, d);
    try t.expectEqual(2, n.cells.items.len);
    const buf3 = try t.allocator.alloc(u8, d.buf.len());
    defer t.allocator.free(buf3);
    try t.expectEqualStrings(src, d.buf.read(0, buf3));
}

test "a new notebook, and one that is broken" {
    const t = std.testing;
    for ([_][]const u8{ "", "{\"cells\": 3}", "{\"cells\": []}", "nonsense" }, [_]bool{ false, true, false, true }) |s, bad| {
        const d = try Doc.create(t.allocator, t.io);
        defer d.destroy();
        if (s.len > 0) try d.insert(.none, &.{s});
        const n = try t.allocator.create(Notebook);
        n.* = .{ .gpa = t.allocator, .io = t.io, .arena = .init(t.allocator), .lang = syntax.detect("x.py", "") };
        d.note = n;
        try load(n, null, d);
        try t.expectEqual(bad, n.broken != null);
        if (bad) continue;
        try n.cells.items[0].doc.insert(.none, &.{"print(1)"});
        try sync(d);
        const buf = try t.allocator.alloc(u8, d.buf.len());
        defer t.allocator.free(buf);
        const v = try std.json.parseFromSlice(Value, t.allocator, d.buf.read(0, buf), .{});
        defer v.deinit();
        try t.expectEqualStrings("print(1)", get(get(v.value, "cells").?.array.items[0], "source").?.array.items[0].string);
    }
}
