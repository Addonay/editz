//! Jupyter notebooks. Every cell's source is a document of its own, so all the
//! editing commands work inside it; the notebook's JSON is written back into
//! the file's document shortly after a change, where saving and undo find it.
//! Cells run in a Python process that speaks the protocol of `kernel.py`.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ui = @import("ui.zig");
const doc_mod = @import("doc.zig");
const lsp = @import("lsp.zig");
const term = @import("term.zig");
const syntax = @import("syntax.zig");
const pages = @import("page.zig");
const pictures = @import("pictures.zig");
const canvas = @import("canvas.zig");
const gui = @import("gui.zig");
const intel = @import("intel.zig");
const changes = @import("changes.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Box = ui.Box;
const Color = canvas.Color;
const key = term.key;

pub const Act = union(enum) { cell: usize, run: usize, run_all, restart, interrupt, clear, add_code, add_text, nothing };

const Kind = enum { code, markdown, raw };
/// One row of output, or a picture that spans several.
const Item = union(enum) { line: struct { text: []const u8, ink: enum { plain, failure, quiet } }, row: pages.Row, picture: usize };

const Cell = struct {
    uid: usize,
    kind: Kind,
    /// Exactly as in the file; empty once something in it has changed.
    raw: []const u8 = "",
    value: ?Value = null,
    doc: *Doc,
    /// The version of `doc` that is in the file.
    seen: u64,
    count: ?i64 = null,
    outputs: std.ArrayList(Value) = .empty,
    arena: std.heap.ArenaAllocator,
    /// Holds `raw` and `value` once they are not what was read.
    kept: std.heap.ArenaAllocator,
    /// Its outputs are not in the file yet.
    fresh: bool = false,
    state: enum { idle, queued, running } = .idle,
    seconds: f64 = 0,
    ok: bool = true,
    /// The row it was last drawn at.
    y: i32 = 0,
    /// The row where its outputs begin, and how far they are moved sideways.
    out_y: i32 = 0,
    out_left: usize = 0,
    out_wide: usize = 0,
    /// What `outputs` look like; rebuilt when null.
    items: ?[]const Item = null,
    /// The columns that `items` are wrapped to; 0 when nothing is.
    cols: i32 = 0,
    pictures: std.ArrayList(pictures.Source) = .empty,

    fn destroy(c: *Cell, gpa: Allocator) void {
        c.forgetItems();
        c.pictures.deinit(gpa);
        c.outputs.deinit(gpa);
        c.arena.deinit();
        c.kept.deinit();
        c.doc.destroy();
        gpa.destroy(c);
    }
    fn forgetItems(c: *Cell) void {
        c.pictures.clearRetainingCapacity();
        c.items = null;
        c.out_wide = 0;
    }
    fn text(c: *const Cell, al: Allocator) ![]u8 {
        return c.doc.buf.read(0, try al.alloc(u8, c.doc.buf.len()));
    }
    fn lines(c: *const Cell) usize {
        return c.doc.buf.lineCount();
    }
};

/// Pictures that the terminal can forget, once somebody can tell it.
var next_uid: usize = 1;
/// Where cells are that do not show.
const gone = 1 << 30;

pub const Notebook = struct {
    gpa: Allocator,
    io: Io,
    /// Holds what was read from the file.
    arena: std.heap.ArenaAllocator,
    /// The JSON before and after the list of cells.
    head: []const u8 = "",
    tail: []const u8 = "",
    cells: std.ArrayList(*Cell) = .empty,
    /// The version of the file's text that `cells` belong to.
    version: u64 = 0,
    /// New cells need a name in newer files.
    ids: bool = false,
    lang: *const syntax.Lang,
    python: bool = true,
    sel: usize = 0,
    editing: bool = false,
    top: usize = 0,
    seek: bool = true,
    code_x: i32 = 0,
    /// Cells were added, moved or removed.
    changed: bool = false,
    /// When something last changed.
    touched: i64 = 0,
    /// Cannot be shown as a notebook, for this reason.
    broken: ?[]const u8 = null,

    /// The document this is the content of.
    file: ?*Doc = null,
    /// The language servers that have it open, which cells they know, and by
    /// which addresses.
    servers: [2]?*anyopaque = .{ null, null },
    known: [2]u64 = .{ 0, 0 },
    opened: [2][]u8 = .{ "", "" },

    kernel: ?*lsp.Server = null,
    config: lsp.Config = .{ .name = "python", .langs = &.{}, .exe = "python3", .args = &.{ "-u", "-c", @embedFile("kernel.py") } },
    exe: []u8 = "",
    kernel_name: []u8 = "",
    /// Python was started once already, by itself or not.
    begun: bool = false,

    pub fn destroy(n: *Notebook) void {
        n.stopKernel();
        for (n.cells.items) |c| c.destroy(n.gpa);
        n.cells.deinit(n.gpa);
        n.arena.deinit();
        n.gpa.free(n.exe);
        n.gpa.free(n.kernel_name);
        for (n.opened) |x| n.gpa.free(x);
        n.gpa.destroy(n);
    }
    fn stopKernel(n: *Notebook) void {
        const k = n.kernel orelse return;
        k.stop();
        k.log.deinit(n.gpa);
        k.pending.deinit(n.gpa);
        n.gpa.destroy(k);
        n.kernel = null;
        for (n.cells.items) |c| c.state = .idle;
    }
    pub fn current(n: *Notebook) ?*Cell {
        return if (n.sel < n.cells.items.len) n.cells.items[n.sel] else null;
    }
};

pub fn wanted(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".ipynb");
}

/// The mouse pointer over a part of a notebook.
pub fn pointer(a: *App, act: Act) []const u8 {
    _ = a;
    return switch (act) {
        .cell, .nothing => "default",
        else => "pointer",
    };
}

/// Whether a language server has this notebook open.
pub fn served(d: *const Doc) bool {
    const n = d.note orelse return false;
    return n.servers[0] != null or n.servers[1] != null;
}

// ---- reading ---------------------------------------------------------------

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

fn get(v: ?Value, name: []const u8) ?Value {
    const x = v orelse return null;
    return if (x == .object) x.object.get(name) else null;
}
fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}
fn number(v: ?Value) ?i64 {
    return switch (v orelse return null) {
        .integer => |x| x,
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}
/// Text that may be split into a list of lines.
fn joined(al: Allocator, v: ?Value) ![]const u8 {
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

fn newCell(n: *Notebook, kind: Kind, source: []const u8) !*Cell {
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
fn langOf(n: *const Notebook, kind: Kind) *const syntax.Lang {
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

// ---- writing ---------------------------------------------------------------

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
fn lineList(al: Allocator, s: []const u8) !Value {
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
fn reread(a: *App, d: *Doc) void {
    const n = d.note orelse return;
    if (n.version != d.version and pending(d) and !d.buf.indexing()) load(n, a, d) catch {};
}

// ---- running ---------------------------------------------------------------

fn startKernel(a: *App, d: *Doc, n: *Notebook) !*lsp.Server {
    if (n.kernel) |k| {
        if (k.state == .running or k.state == .starting) return k;
        n.stopKernel();
    }
    // The project's own Python first.
    var exe: []const u8 = "python3";
    for ([_][]const u8{ ".venv/bin/python", "venv/bin/python" }) |p| {
        const full = a.print("{s}/{s}", .{ a.root, p });
        if (Io.Dir.cwd().statFile(a.io, full, .{})) |_| {
            exe = full;
            break;
        } else |_| {}
    } else if (a.env.get("VIRTUAL_ENV")) |v| exe = a.print("{s}/bin/python", .{v});
    a.gpa.free(n.exe);
    n.exe = "";
    n.exe = try a.gpa.dupe(u8, exe);
    n.config.exe = n.exe;
    const k = try a.gpa.create(lsp.Server);
    errdefer a.gpa.destroy(k);
    k.* = .{ .gpa = a.gpa, .io = a.io, .config = &n.config, .wake = a.intel.client.wake };
    try k.start(a.env, std.fs.path.dirname(d.path orelse "") orelse a.root);
    n.kernel = k;
    return k;
}

fn run(a: *App, d: *Doc, i: usize) !void {
    const n = try of(a, d);
    if (i >= n.cells.items.len) return;
    const c = n.cells.items[i];
    if (c.kind != .code) return;
    if (!n.python) return a.say(true, "Only Python cells can run here", .{});
    if (c.state != .idle) return;
    const al = a.frame.allocator();
    const code = try c.text(al);
    if (std.mem.trim(u8, code, " \n\t").len == 0) return;
    const k = startKernel(a, d, n) catch |e| return a.say(true, "Cannot start Python: {s}", .{@errorName(e)});
    c.outputs.clearRetainingCapacity();
    c.forgetItems();
    _ = c.arena.reset(.free_all);
    c.count = null;
    c.state = .queued;
    c.seconds = 0;
    c.ok = true;
    c.raw = "";
    c.fresh = true;
    n.changed = true;
    n.touched = a.t.now();
    try k.notify("execute", .{ .id = c.uid, .code = code });
}

/// Take in what kernels sent. True when the screen may differ.
pub fn tick(a: *App) !bool {
    var changed = false;
    const now = a.t.now();
    for (a.docs.items) |d| {
        const n = d.note orelse continue;
        if (n.kernel) |k| {
            var m = k.in.take();
            while (m) |x| {
                m = x.next;
                defer {
                    a.gpa.free(x.bytes);
                    a.gpa.destroy(x);
                }
                changed = true;
                switch (x.kind) {
                    .log => k.addLog(x.bytes),
                    .message => try message(a, n, k, x.bytes),
                    .exit => {
                        k.state = .failed;
                        for (n.cells.items) |c| c.state = .idle;
                        a.say(true, "Python stopped; run a cell to start it again", .{});
                    },
                }
            }
        }
        // While a cell runs its output is only shown, not written.
        var running = false;
        for (n.cells.items) |c| if (c.state == .running) {
            running = true;
        };
        if (pending(d)) {
            var last = n.touched;
            for (n.cells.items) |c| if (c.seen != c.doc.version and c.doc.touched_note != c.doc.version) {
                c.doc.touched_note = c.doc.version;
                n.touched = now;
                last = now;
            };
            if (!running and now - last > 150) {
                reread(a, d);
                try sync(d);
                changed = true;
            }
        }
    }
    return changed;
}
pub fn patience(a: *App) i32 {
    for (a.docs.items) |d| if (pending(d)) return 100;
    return 1000;
}

fn message(a: *App, n: *Notebook, k: *lsp.Server, bytes: []const u8) !void {
    const v = std.json.parseFromSlice(Value, a.gpa, bytes, .{}) catch return;
    defer v.deinit();
    const p = get(v.value, "params");
    const method = str(get(v.value, "method")) orelse return;
    if (std.mem.eql(u8, method, "ready")) {
        k.state = .running;
        a.gpa.free(n.kernel_name);
        n.kernel_name = "";
        n.kernel_name = try std.fmt.allocPrint(a.gpa, "Python {s}", .{str(get(p, "version")) orelse ""});
        return;
    }
    const uid = number(get(p, "id")) orelse return;
    const c = for (n.cells.items) |c| {
        if (c.uid == uid) break c;
    } else return;
    const al = c.arena.allocator();
    if (std.mem.eql(u8, method, "started")) {
        c.state = .running;
        return;
    }
    if (std.mem.eql(u8, method, "done")) {
        c.state = .idle;
        c.count = number(get(p, "count"));
        const ok = get(p, "ok");
        c.ok = ok == null or ok.? != .bool or ok.?.bool;
        c.seconds = if (get(p, "seconds")) |s| switch (s) {
            .float => |f| f,
            else => 0,
        } else 0;
        c.raw = "";
        c.fresh = true;
        n.changed = true;
        n.touched = a.t.now();
        // Like Jupyter: an error stops what is waiting.
        if (!c.ok) try dropQueue(a, n);
        return;
    }
    var o: std.json.ObjectMap = .empty;
    if (std.mem.eql(u8, method, "stream")) {
        const name = str(get(p, "name")) orelse "stdout";
        const text = str(get(p, "text")) orelse "";
        // Text goes on in the same output. Progress bars go back to the start.
        if (c.outputs.items.len > 0) {
            const last = &c.outputs.items[c.outputs.items.len - 1];
            if (std.mem.eql(u8, str(get(last.*, "output_type")) orelse "", "stream") and std.mem.eql(u8, str(get(last.*, "name")) orelse "", name)) {
                const before = try joined(al, get(last.*, "text"));
                if (before.len > 1 << 20) return;
                try last.object.put(al, "text", try lineList(al, try overwrite(al, before, text)));
                c.forgetItems();
                return;
            }
        }
        try o.put(al, "name", .{ .string = try al.dupe(u8, name) });
        try o.put(al, "output_type", .{ .string = "stream" });
        try o.put(al, "text", try lineList(al, try overwrite(al, "", text)));
    } else if (std.mem.eql(u8, method, "error")) {
        try o.put(al, "ename", .{ .string = try al.dupe(u8, str(get(p, "ename")) orelse "") });
        try o.put(al, "evalue", .{ .string = try al.dupe(u8, str(get(p, "evalue")) orelse "") });
        try o.put(al, "output_type", .{ .string = "error" });
        var tb: std.json.Array = .init(al);
        if (get(p, "traceback")) |t| if (t == .array) for (t.array.items) |l| if (l == .string) try tb.append(.{ .string = try al.dupe(u8, l.string) });
        try o.put(al, "traceback", .{ .array = tb });
    } else if (std.mem.eql(u8, method, "display") or std.mem.eql(u8, method, "result")) {
        const result = method[0] == 'r';
        var data: std.json.ObjectMap = .empty;
        if (get(p, "data")) |x| if (x == .object) {
            var it = x.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* == .string) {
                const s = try al.dupe(u8, e.value_ptr.string);
                const name = try al.dupe(u8, e.key_ptr.*);
                try data.put(al, name, if (std.mem.startsWith(u8, name, "text/")) try lineList(al, s) else .{ .string = s });
            };
        };
        try o.put(al, "data", .{ .object = data });
        if (result) try o.put(al, "execution_count", if (number(get(p, "count"))) |x| .{ .integer = x } else .null);
        try o.put(al, "metadata", .{ .object = .empty });
        try o.put(al, "output_type", .{ .string = if (result) "execute_result" else "display_data" });
    } else return;
    try c.outputs.append(n.gpa, .{ .object = o });
    c.forgetItems();
}

/// The waiting cells must not run, but the process has them already.
fn dropQueue(a: *App, n: *Notebook) !void {
    var waiting = false;
    for (n.cells.items) |c| if (c.state == .queued) {
        c.state = .idle;
        waiting = true;
    };
    if (n.kernel) |k| try k.notify("skip", .{ .id = 0 });
    if (waiting) a.say(false, "Stopped at the first error", .{});
}

/// Add terminal output to text: `\r` goes back to the start of the line.
fn overwrite(al: Allocator, before: []const u8, more: []const u8) ![]const u8 {
    if (std.mem.findScalar(u8, more, '\r') == null) return std.mem.concat(al, u8, &.{ before, more });
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(al, before);
    var i: usize = 0;
    while (i < more.len) : (i += 1) {
        if (more[i] == '\r') {
            if (i + 1 < more.len and more[i + 1] == '\n') continue;
            out.items.len = if (std.mem.findScalarLast(u8, out.items, '\n')) |x| x + 1 else 0;
        } else try out.append(al, more[i]);
    }
    return out.items;
}

fn interrupt(n: *Notebook) void {
    const k = n.kernel orelse return;
    const child = k.child orelse return;
    if (child.id) |id| _ = linux.kill(-id, .INT);
}

// ---- commands --------------------------------------------------------------

fn insert(a: *App, n: *Notebook, at: usize, kind: Kind) !void {
    try n.cells.insert(n.gpa, at, try newCell(n, kind, ""));
    n.sel = at;
    n.editing = true;
    n.changed = true;
    n.seek = true;
    n.touched = a.t.now();
    a.focus = .code;
}

pub fn command(a: *App, c: ui.Cmd) !bool {
    switch (c) {
        .note_run, .note_run_next, .note_run_all, .note_restart, .note_interrupt, .note_add_code, .note_add_text, .note_delete, .note_up, .note_down, .note_kind, .note_clear => {},
        else => return false,
    }
    const d = a.file() orelse return true;
    if (d.view != .notebook) {
        a.say(false, "This is not a notebook", .{});
        return true;
    }
    const n = try of(a, d);
    if (n.broken != null) return true;
    const now = a.t.now();
    switch (c) {
        .note_run => {
            if (n.current()) |x| if (x.kind != .code) {
                n.editing = false;
            };
            try run(a, d, n.sel);
        },
        .note_run_next => {
            try run(a, d, n.sel);
            if (n.sel + 1 == n.cells.items.len) {
                try insert(a, n, n.sel + 1, .code);
            } else {
                n.sel += 1;
                n.seek = true;
                n.editing = n.editing and n.cells.items[n.sel].kind == .code;
            }
        },
        .note_run_all => for (0..n.cells.items.len) |i| try run(a, d, i),
        .note_restart => {
            n.stopKernel();
            _ = startKernel(a, d, n) catch |e| a.say(true, "Cannot start Python: {s}", .{@errorName(e)});
            a.say(false, "Python restarted; its variables are gone", .{});
        },
        .note_interrupt => interrupt(n),
        .note_add_code => try insert(a, n, @min(n.sel + 1, n.cells.items.len), .code),
        .note_add_text => try insert(a, n, @min(n.sel + 1, n.cells.items.len), .markdown),
        .note_delete => if (n.sel < n.cells.items.len) {
            try sync(d); // so that undo brings back the newest text
            const x = n.cells.orderedRemove(n.sel);
            a.forgetDoc(x.doc);
            x.destroy(n.gpa);
            if (n.cells.items.len == 0) try n.cells.append(n.gpa, try newCell(n, .code, ""));
            n.sel = @min(n.sel, n.cells.items.len - 1);
            n.editing = false;
            n.changed = true;
            n.seek = true;
            try sync(d);
        },
        .note_up, .note_down => {
            const to = if (c == .note_up) n.sel -% 1 else n.sel + 1;
            if (to < n.cells.items.len) {
                std.mem.swap(*Cell, &n.cells.items[n.sel], &n.cells.items[to]);
                n.sel = to;
                n.changed = true;
                n.seek = true;
                n.touched = now;
            }
        },
        .note_kind => if (n.current()) |x| {
            x.kind = if (x.kind == .code) .markdown else .code;
            x.doc.lang = langOf(n, x.kind);
            x.doc.states.clearRetainingCapacity();
            x.outputs.clearRetainingCapacity();
            x.forgetItems();
            x.count = null;
            x.raw = "";
            n.changed = true;
            n.touched = now;
        },
        .note_clear => for (n.cells.items) |x| if (x.kind == .code and (x.outputs.items.len > 0 or x.count != null)) {
            x.outputs.clearRetainingCapacity();
            x.forgetItems();
            x.count = null;
            x.raw = "";
            n.changed = true;
            n.touched = now;
        },
        else => {},
    }
    return true;
}

pub fn click(a: *App, x: Act, times: u32) !void {
    const d = a.file() orelse return;
    const n = try of(a, d);
    a.focus = .code;
    switch (x) {
        .cell => |i| {
            if (i >= n.cells.items.len) return;
            const c = n.cells.items[i];
            n.sel = i;
            const shown = c.kind != .markdown or c.doc.buf.len() == 0;
            if (shown) {
                // The first click already says where.
                a.p.code = .{ .x = n.code_x, .y = c.y, .w = 1, .h = @intCast(c.lines()) };
                a.p.gutter = 2;
                c.doc.top = 0;
                c.doc.select(.at(a.textAt(c.doc)));
                c.doc.reveal = .no;
            }
            n.editing = c.kind == .code or times >= 2 or c.lines() == 1 and c.doc.buf.len() == 0;
        },
        .run => |i| {
            if (i >= n.cells.items.len) return;
            n.sel = i;
            if (n.cells.items[i].state == .running) interrupt(n) else try run(a, d, i);
        },
        .run_all => _ = try command(a, .note_run_all),
        .restart => _ = try command(a, .note_restart),
        .interrupt => interrupt(n),
        .clear => _ = try command(a, .note_clear),
        .add_code => _ = try command(a, .note_add_code),
        .add_text => _ = try command(a, .note_add_text),
        .nothing => {},
    }
}

/// The code under the mouse in a cell that is not being edited.
pub fn pointedAt(a: *App, i: usize) ?*Doc {
    const d = a.file() orelse return null;
    const n = d.note orelse return null;
    if (d.view != .notebook or n.broken != null or i >= n.cells.items.len) return null;
    const c = n.cells.items[i];
    const row: i32 = @intFromFloat(@floor((a.mouse.y - a.p.text.y) / a.p.text.ch));
    return if (c.kind == .code and row >= c.y and row < c.out_y) c.doc else null;
}
/// Where the code of a cell is on the screen.
pub fn boxOf(a: *App, d: *Doc) ?Box {
    const n = (a.file() orelse return null).note orelse return null;
    for (n.cells.items) |c| if (c.doc == d and c.y != gone) return .{ .x = n.code_x, .y = c.y, .w = 1, .h = @intCast(c.lines()) };
    return null;
}

/// The document that typing goes to.
pub fn edited(d: *Doc) ?*Doc {
    const n = d.note orelse return null;
    if (!n.editing or n.broken != null) return null;
    return (n.current() orelse return null).doc;
}

/// True when the key was used.
pub fn press(a: *App, d: *Doc, code: u21, mods: term.Mods) !bool {
    const n = try of(a, d);
    if (n.broken != null) return false;
    const c = n.current() orelse return false;
    if (code == key.enter and (mods.shift or mods.ctrl or mods.alt)) return command(a, if (mods.shift) .note_run_next else .note_run);
    if (n.editing) {
        if (code == key.escape and c.doc.sels.items.len == 1 and c.doc.main().empty()) {
            n.editing = false;
            return true;
        }
        if (!mods.none()) return false;
        // Arrows walk from cell to cell.
        const line = c.doc.buf.lineOf(c.doc.main().head);
        if (code == key.up and line == 0 and n.sel > 0) {
            n.sel -= 1;
            const e = n.cells.items[n.sel];
            e.doc.select(.at(e.doc.buf.len()));
            n.editing = e.kind == .code;
            n.seek = true;
            return true;
        }
        if (code == key.down and line + 1 == c.lines() and n.sel + 1 < n.cells.items.len) {
            n.sel += 1;
            const e = n.cells.items[n.sel];
            e.doc.select(.at(0));
            n.editing = e.kind == .code;
            n.seek = true;
            return true;
        }
        return false;
    }
    if (mods.alt and (code == key.up or code == key.down)) return command(a, if (code == key.up) .note_up else .note_down);
    if (!mods.none()) return false;
    n.seek = true;
    switch (code) {
        key.up => n.sel -|= 1,
        key.down => n.sel = @min(n.sel + 1, n.cells.items.len - 1),
        key.home => n.sel = 0,
        key.end => n.sel = n.cells.items.len - 1,
        key.page_up, key.page_down => {
            const page: usize = @intCast(@max(a.p.code.h - 3, 1));
            if (code == key.page_up) n.top -|= page else n.top += page;
            n.seek = false;
        },
        key.enter => n.editing = true,
        key.delete => return command(a, .note_delete),
        key.escape => {},
        else => return false,
    }
    return true;
}

/// Letters, while no cell is being edited, work as in Jupyter.
pub fn typed(a: *App, d: *Doc, s: []const u8) !void {
    const n = try of(a, d);
    if (n.broken != null) return;
    n.seek = true;
    switch (s[0]) {
        'k' => n.sel -|= 1,
        'j' => n.sel = @min(n.sel + 1, n.cells.items.len - 1),
        'a' => try insert(a, n, n.sel, .code),
        'b' => try insert(a, n, n.sel + 1, .code),
        'm' => if (n.current()) |c| if (c.kind == .code) {
            _ = try command(a, .note_kind);
        },
        'y' => if (n.current()) |c| if (c.kind != .code) {
            _ = try command(a, .note_kind);
        },
        else => a.say(false, "Enter edits this cell; a and b add one above or below", .{}),
    }
}

// ---- outputs ---------------------------------------------------------------

/// Without colour codes and other terminal commands.
fn clean(al: Allocator, s: []const u8) ![]const u8 {
    if (std.mem.findScalar(u8, s, 0x1b) == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1b) {
            i += 1;
            if (i < s.len and s[i] == '[') {
                i += 1;
                while (i < s.len and (s[i] < 0x40 or s[i] > 0x7e)) i += 1;
            }
            i += 1;
            continue;
        }
        try out.append(al, s[i]);
        i += 1;
    }
    return out.items;
}

fn itemsFor(a: *App, c: *Cell, cols: i32) []const Item {
    if (c.items != null and c.cols != 0 and c.cols != cols) c.forgetItems();
    if (c.items) |x| return x;
    c.cols = 0;
    c.items = buildItems(a, c, cols) catch &.{};
    return c.items.?;
}

/// Data that may be in base64 and split into lines.
fn unpack(al: Allocator, v: Value) !?[]const u8 {
    const b64 = try joined(al, v);
    const bare = try al.alloc(u8, b64.len);
    var n: usize = 0;
    for (b64) |ch| if (!std.ascii.isWhitespace(ch)) {
        bare[n] = ch;
        n += 1;
    };
    const dec = std.base64.standard.Decoder;
    const out = try al.alloc(u8, dec.calcSizeForSlice(bare[0..n]) catch return null);
    dec.decode(out, bare[0..n]) catch return null;
    return out;
}

/// A picture in what a cell gave back.
fn pictureOf(a: *App, al: Allocator, data: ?Value) !?pictures.Source {
    if (!a.t.files) return null;
    if (get(data, "image/png")) |x| if (try unpack(al, x)) |png| if (pictures.pngSize(png) != null) return .of(.png, png);
    if (get(data, "image/svg+xml")) |x| return .of(.svg, try joined(al, x));
    const more = [_]struct { []const u8, pictures.Kind }{ .{ "image/jpeg", .jpeg }, .{ "image/gif", .gif }, .{ "image/webp", .webp } };
    for (more) |m| if (get(data, m[0])) |x| if (try unpack(al, x)) |bytes| return .of(m[1], bytes);
    return null;
}

fn buildItems(a: *App, c: *Cell, cols: i32) ![]const Item {
    const al = c.arena.allocator();
    var out: std.ArrayList(Item) = .empty;
    for (c.outputs.items) |o| {
        const kind = str(get(o, "output_type")) orelse "";
        var text: []const u8 = "";
        var ink: @FieldType(@FieldType(Item, "line"), "ink") = .plain;
        if (std.mem.eql(u8, kind, "stream")) {
            text = try joined(al, get(o, "text"));
            if (std.mem.eql(u8, str(get(o, "name")) orelse "", "stderr")) ink = .quiet;
        } else if (std.mem.eql(u8, kind, "error")) {
            ink = .failure;
            var all: std.ArrayList(u8) = .empty;
            if (get(o, "traceback")) |t| if (t == .array) for (t.array.items) |l| if (l == .string) try all.print(al, "{s}\n", .{l.string});
            if (all.items.len == 0) try all.print(al, "{s}: {s}", .{ str(get(o, "ename")) orelse "", str(get(o, "evalue")) orelse "" });
            text = all.items;
        } else {
            const data = get(o, "data");
            if (try pictureOf(a, al, data)) |p| {
                try c.pictures.append(a.gpa, p);
                try out.append(al, .{ .picture = c.pictures.items.len - 1 });
                continue;
            }
            const blocks: []const pages.Block = if (get(data, "text/html")) |x| try pages.html(al, try joined(al, x)) else if (get(data, "text/markdown")) |x| try pages.markdown(al, try joined(al, x)) else &.{};
            if (blocks.len > 0) {
                c.cols = cols;
                // Pictures inside HTML go between its other parts.
                var from: usize = 0;
                for (blocks, 0..) |b, i| {
                    const inside = b.kind == .image and a.t.files and std.mem.startsWith(u8, b.text, "data:image/");
                    if (!inside and i + 1 < blocks.len) continue;
                    for (try pages.lay(al, blocks[from .. i + @intFromBool(!inside)], cols)) |row| try out.append(al, .{ .row = row });
                    from = i + 1;
                    if (inside) if (pages.embedded(al, b.text)) |e| {
                        try c.pictures.append(a.gpa, e);
                        try out.append(al, .{ .picture = c.pictures.items.len - 1 });
                    };
                }
                continue;
            }
            text = try joined(al, get(data, "text/plain") orelse get(data, "text/latex"));
        }
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, try clean(al, text), "\n"), '\n');
        var n: usize = 0;
        const most = 400;
        while (it.next()) |l| : (n += 1) {
            if (n < most) try out.append(al, .{ .line = .{ .text = l, .ink = ink } });
        }
        if (n > most) try out.append(al, .{ .line = .{ .text = try std.fmt.allocPrint(al, "… and {d} more lines", .{n - most}), .ink = .quiet } });
    }
    return out.items;
}

/// How large a picture is shown; nothing while it is being made.
fn pictureSize(a: *App, p: pictures.Source, room: f32) [2]f32 {
    const s = a.pics.get(p) orelse return .{ 0, 0 };
    if (!s.ready()) return .{ 0, 0 };
    const k = @min(@min(room / s.wide, 1), 24 * a.t.ch / s.tall);
    return .{ @max(@round(s.wide * k), 1), @max(@round(s.tall * k), 1) };
}
fn itemRows(a: *App, c: *const Cell, x: Item, room: f32) usize {
    return switch (x) {
        .line, .row => 1,
        .picture => |i| @intFromFloat(@max(@ceil((pictureSize(a, c.pictures.items[i], room)[1] + 4) / a.p.text.ch), 1)),
    };
}

// ---- drawing ---------------------------------------------------------------

pub const Placed = struct { id: u32, x: f32, y: f32, cols: u32, rows: u32, sy: u32, sh: u32, sw: u32, sx: u32 = 0, copy: u32 = 1 };
pub const View = struct { shown: std.ArrayList(Placed) = .empty, next: std.ArrayList(Placed) = .empty };

pub fn draw(a: *App, d: *Doc, b: Box) void {
    const f = a.th;
    const k = a.u();
    const al = a.frame.allocator();
    const n = of(a, d) catch return;
    a.hit(b, .{ .note = .nothing });
    if (n.broken) |why| {
        _ = a.put(b.x + 3, b.y + 1, b.w - 4, f.warn, why);
        _ = a.put(b.x + 3, b.y + 2, b.w - 4, f.dim, "“Show as text” in the command list opens the file itself");
        return;
    }
    if (n.python and !n.begun and n.kernel == null) {
        // Ready by the time the first cell is run.
        n.begun = true;
        _ = startKernel(a, d, n) catch |e| a.say(true, "Cannot start Python: {s}", .{@errorName(e)});
    }
    // Buttons.
    var x = b.x + 2;
    var busy = false;
    for (n.cells.items) |c| if (c.state != .idle) {
        busy = true;
    };
    const Button = struct { act: Act, sym: gui.Sym, plain: []const u8, title: []const u8 };
    const buttons = [_]Button{
        if (busy) .{ .act = .interrupt, .sym = .stop, .plain = "■", .title = "Stop" } else .{ .act = .run_all, .sym = .play_all, .plain = "▶", .title = "Run all" },
        .{ .act = .restart, .sym = .restart, .plain = "↻", .title = "Restart" },
        .{ .act = .clear, .sym = .broom, .plain = "∅", .title = "Clear outputs" },
        .{ .act = .add_code, .sym = .plus, .plain = "+", .title = "Code" },
        .{ .act = .add_text, .sym = .plus, .plain = "+", .title = "Text" },
    };
    for (buttons) |q| {
        const wide = term.width(q.title) + 5;
        const at: Box = .{ .x = x, .y = b.y, .w = wide, .h = 1 };
        if (x + wide > b.x + b.w) break;
        const over = a.hovered(.{ .note = q.act });
        a.shape(.under, a.px(at).inset(1), @splat(3 * k), f.bg.mix(f.fg, if (over) 0.18 else 0.07));
        const ink = if (q.act == .interrupt) f.failure else if (q.act == .run_all) f.good else if (over) f.fg else f.dim;
        a.sym(.under, x + 1, b.y, q.sym, ink, q.plain);
        _ = a.put(x + 4, b.y, wide, if (over) f.fg else f.dim, q.title);
        a.hit(at, .{ .note = q.act });
        x += wide + 1;
    }
    const state, const light = if (n.kernel) |q| switch (q.state) {
        .starting => .{ "starting Python", f.warn },
        .running => if (busy) .{ a.print("{s}, running", .{n.kernel_name}), f.warn } else .{ n.kernel_name, f.good },
        else => .{ "Python stopped", f.failure },
    } else if (n.python) .{ "Python not started", f.faint } else .{ "read and edit only", f.faint };
    const sw = term.width(state);
    if (x + sw + 5 < b.x + b.w) {
        a.sym(.under, b.x + b.w - sw - 5, b.y, .dot, light, "●");
        _ = a.put(b.x + b.w - sw - 2, b.y, sw, f.dim, state);
    }

    const body: Box = .{ .x = b.x, .y = b.y + 2, .w = b.w, .h = b.h - 2 };
    if (body.h < 1 or body.w < 20) return;
    const left: i32 = 9;
    const w = body.w - left - 3;
    const room = @as(f32, @floatFromInt(w - 2)) * a.p.text.cw;
    const h: usize = @intCast(body.h);

    // Heights first, then where to look.
    const Place = struct { top: usize, source: usize, out: usize, md: []const pages.Row };
    const places = al.alloc(Place, n.cells.items.len) catch return;
    var at: usize = 0;
    for (n.cells.items, places, 0..) |c, *p, i| {
        const rendered = c.kind == .markdown and !(n.editing and i == n.sel) and c.doc.buf.len() > 0;
        const md: []const pages.Row = if (rendered) pages.lay(al, pages.markdown(al, c.text(al) catch "") catch &.{}, w - 2) catch &.{} else &.{};
        var out: usize = 0;
        for (itemsFor(a, c, w - 3)) |it| out += itemRows(a, c, it, room);
        out += @intFromBool(out > 0);
        p.* = .{ .top = at, .source = if (rendered) md.len else c.lines(), .out = out, .md = md };
        at += p.source + out + 1;
    }
    const total = at;
    if (n.sel < places.len) {
        const p = places[n.sel];
        const c = n.cells.items[n.sel];
        if (n.editing and c.doc.reveal != .no) {
            const line = p.top + c.doc.buf.lineOf(@min(c.doc.main().head, c.doc.buf.len()));
            if (line < n.top + 1) n.top = line -| 1;
            if (line + 2 > n.top + h) n.top = line + 2 - h;
        } else if (n.seek) {
            const end = p.top + p.source + @min(p.out, 6);
            if (end > n.top + h) n.top = end - h;
            if (p.top < n.top) n.top = p.top;
        }
        n.seek = false;
    }
    n.top = @min(n.top, total -| @divFloor(h, 2));

    for (n.cells.items) |c| c.y = gone;
    for (n.cells.items, places, 0..) |c, p, i| {
        const bottom = p.top + p.source + p.out;
        if (bottom < n.top) continue;
        if (p.top >= n.top + h) break;
        const on = i == n.sel;
        const editing = on and n.editing;
        const y0 = body.y + @as(i32, @intCast(p.top)) - @as(i32, @intCast(n.top));
        c.y = y0;
        c.out_y = y0 + @as(i32, @intCast(p.source));
        const out_room: usize = @intCast(@max(w - 3, 1));
        for (p.md) |l| c.out_wide = @max(c.out_wide, @as(usize, @intCast(pages.rowWidth(l))));
        c.out_left = @min(c.out_left, c.out_wide -| out_room);
        n.code_x = body.x + left;
        const source_room: usize = @intCast(@max(w - 3, 1));
        const src = clipRows(body, .{ .x = body.x + left, .y = y0, .w = w, .h = @intCast(p.source) });
        if (src) |r| {
            const px = a.px(r);
            if (c.kind == .code or editing) a.shape(.card, .{ .x = px.x, .y = px.y - 3 * k, .w = px.w, .h = px.h + 6 * k }, @splat(4 * k), f.bg.mix(f.fg, if (editing) 0.075 else 0.05));
            a.hit(.{ .x = body.x + 1, .y = r.y, .w = body.w - 2, .h = r.h }, .{ .note = .{ .cell = i } });
        }
        if (on) {
            const all = clipRows(body, .{ .x = body.x + 1, .y = y0, .w = 1, .h = @intCast(p.source + p.out) });
            if (all) |r| {
                const px = a.px(r);
                a.shape(.guides, .{ .x = px.x + a.p.text.cw * 0.2, .y = px.y - 2 * k, .w = @max(1.5 * k, 2), .h = px.h + 4 * k }, @splat(k), if (a.focus == .code) f.accent else f.faint);
            }
        }
        // Number, state and the button to run.
        if (c.kind == .code and y0 >= body.y and y0 < body.y + body.h) {
            const box: Box = .{ .x = body.x + 5, .y = y0, .w = 4, .h = 1 };
            const over = a.hovered(.{ .note = .{ .run = i } });
            if (c.count) |q| {
                const s = a.print("{d}", .{q});
                _ = a.put(body.x + 5 - @min(term.width(s), 3), y0, 3, if (on) f.fg else f.number, s);
            }
            if (over) a.shape(.under, a.px(box).inset(1), @splat(3 * k), f.bg.mix(f.fg, 0.14));
            switch (c.state) {
                .running => a.sym(.under, box.x + 1, y0, .stop, f.warn, "■"),
                .queued => a.sym(.under, box.x + 1, y0, .clock, f.dim, "…"),
                .idle => a.sym(.under, box.x + 1, y0, .play_fill, if (!c.ok) f.failure else if (over or on) f.good else f.good.mix(f.bg, 0.45), "▶"),
            }
            a.hit(box, .{ .note = .{ .run = i } });
        }
        if (src) |r| {
            const hidden: usize = @intCast(r.y - y0);
            if (editing or p.md.len == 0 and c.doc.buf.len() > 0) {
                const keep = a.set;
                const code = a.p.code;
                const gutter = a.p.gutter;
                const reveal = c.doc.reveal;
                a.set.numbers = .off;
                a.set.minimap = false;
                a.set.scrollbar = false;
                a.set.margin = 0;
                a.set.current_line = false;
                a.set.ruler = 0;
                a.passive = !editing;
                if (!editing) c.doc.reveal = .no;
                c.doc.top = hidden;
                a.p.code = r;
                a.drawCode(c.doc, r);
                a.set = keep;
                a.passive = false;
                // Only the cell being edited is where the mouse and keys go.
                if (!editing) {
                    a.p.code = code;
                    a.p.gutter = gutter;
                    c.doc.reveal = reveal;
                }
            } else if (p.md.len > 0) {
                for (p.md[@min(hidden, p.md.len)..][0..@min(@as(usize, @intCast(r.h)), p.md.len -| hidden)], 0..) |l, j| pages.drawRow(a, l, .{ .x = r.x + 2, .y = r.y + @as(i32, @intCast(j)), .w = r.w - 2, .h = 1 }, c.out_left);
            } else {
                _ = a.put(r.x + 2, r.y, r.w - 2, f.faint, if (c.kind == .code) "" else "Empty text cell");
            }
        }
        // Bars for what is wider than the cell.
        if (p.md.len == 0 and c.out_y > body.y and c.out_y < body.y + body.h) {
            const past = c.doc.maxLeft(source_room);
            a.addBar(.{ .of = .cell_x, .i = i }, a.below(.{ .x = body.x + left + 2, .y = c.out_y, .w = w - 4, .h = 1 }), true, c.doc.left, past, @as(f32, @floatFromInt(source_room)) / @as(f32, @floatFromInt(source_room + past)));
        }
        // How long it took, on the right of the last line.
        if (c.kind == .code and c.seconds >= 0.05 and c.state == .idle) {
            const y = y0 + @as(i32, @intCast(p.source)) - 1;
            const s = if (c.seconds < 60) a.print("{d:.1} s", .{c.seconds}) else a.print("{d:.1} min", .{c.seconds / 60});
            if (y >= body.y and y < body.y + body.h and !editing) _ = a.put(body.x + left + w - term.width(s) - 1, y, 10, f.faint, s);
        }
        // Outputs.
        var y = y0 + @as(i32, @intCast(p.source)) + 1;
        for (itemsFor(a, c, w - 3)) |it| {
            const rows: i32 = @intCast(itemRows(a, c, it, room));
            defer y += rows;
            if (y >= body.y + body.h or y + rows <= body.y) continue;
            switch (it) {
                .line => |l| {
                    const ink = switch (l.ink) {
                        .plain => f.fg.mix(f.bg, 0.18),
                        .failure => f.failure.mix(f.fg, 0.15),
                        .quiet => f.dim,
                    };
                    c.out_wide = @max(c.out_wide, @as(usize, @intCast(term.width(l.text))));
                    _ = a.put(body.x + left + 2, y, w - 3, ink, pages.skipCols(l.text, c.out_left));
                },
                .row => |l| {
                    c.out_wide = @max(c.out_wide, @as(usize, @intCast(pages.rowWidth(l))));
                    pages.drawRow(a, l, .{ .x = body.x + left + 2, .y = y, .w = w - 3, .h = 1 }, c.out_left);
                },
                .picture => |pi| place(a, c.pictures.items[pi], a.px(.{ .x = body.x + left + 2, .y = y, .w = 1, .h = 1 }), a.px(body), room),
            }
        }
        const end = if (p.md.len > 0) c.out_y else y;
        if (end > body.y and end < body.y + body.h) a.addBar(.{ .of = .out_x, .i = i }, a.below(.{ .x = body.x + left + 2, .y = end, .w = w - 4, .h = 1 }), true, c.out_left, c.out_wide -| out_room, @as(f32, @floatFromInt(out_room)) / @as(f32, @floatFromInt(@max(c.out_wide, 1))));
    }
    if (total > h) a.addBar(.{ .of = .note }, a.column(body), false, n.top, total - h, @as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(total)));
}

fn clipRows(body: Box, r: Box) ?Box {
    const y0 = @max(r.y, body.y);
    const y1 = @min(r.y + r.h, body.y + body.h);
    return if (y1 <= y0) null else .{ .x = r.x, .y = y0, .w = r.w, .h = y1 - y0 };
}

/// Move the cell under the mouse sideways, or its outputs.
pub fn slide(a: *App, d: *Doc, left: bool) bool {
    const n = d.note orelse return false;
    const row: i32 = @intFromFloat(@floor((a.mouse.y - a.p.text.y) / a.p.text.ch));
    var under: ?*Cell = null;
    for (n.cells.items) |c| if (c.y <= row and c.y != gone) {
        under = c;
    };
    const c = under orelse return false;
    const x = if (row >= c.out_y or (c.kind == .markdown and edited(d) != c.doc)) &c.out_left else &c.doc.left;
    if (left) x.* -|= 6 else x.* += 6;
    return true;
}

/// Show a picture with its corner at `at`, cut to what is inside `body`.
fn place(a: *App, p: pictures.Source, at: canvas.Rect, body: canvas.Rect, room: f32) void {
    const size = pictureSize(a, p, room);
    if (size[0] == 0) {
        const s = a.pics.get(p);
        const m = a.p.text;
        _ = a.put(@intFromFloat(@round((at.x - m.x) / m.cw)), @intFromFloat(@round((at.y - m.y) / m.ch)), 60, a.th.faint, if (s == null or s.?.failed()) "This picture cannot be shown; that needs ImageMagick" else "Loading the picture…");
        return;
    }
    _ = show(a, p, .{ .x = at.x, .y = at.y, .w = size[0], .h = size[1] }, body);
}

/// Show a picture in `r`, cut to what is inside `body`.
pub fn show(a: *App, p: pictures.Source, r: canvas.Rect, body: canvas.Rect) bool {
    if (a.pics.sized(p, r.w, r.h)) |s| return putShot(a, s, true, r, body);
    // Until then, or without ImageMagick, the terminal scales it to cells.
    const s = a.pics.get(p) orelse return false;
    return s.ready() and putShot(a, s, false, r, body);
}
/// One that is ready: pixel for pixel when it has the size of `r`.
pub fn putShot(a: *App, s: *pictures.Shot, exact: bool, r: canvas.Rect, body: canvas.Rect) bool {
    const x0 = @round(@max(r.x, body.x));
    const x1 = @round(@min(r.right(), body.right()));
    const y0 = @round(@max(r.y, body.y));
    const y1 = @round(@min(r.bottom(), body.bottom()));
    if (y1 - y0 < 1 or x1 - x0 < 1) return false;
    var x: Placed = .{ .id = s.id, .x = x0, .y = y0, .cols = 0, .rows = 0, .sy = 0, .sh = 0, .sw = 0 };
    s.send(a.t) catch return false;
    if (exact) {
        x.sx = @intFromFloat(@min(x0 - @round(r.x), s.w - 1));
        x.sw = @intFromFloat(@max(@min(x1 - x0, s.w - @as(f32, @floatFromInt(x.sx))), 1));
        x.sy = @intFromFloat(@min(y0 - @round(r.y), s.h - 1));
        x.sh = @intFromFloat(@max(@min(y1 - y0, s.h - @as(f32, @floatFromInt(x.sy))), 1));
    } else {
        const rows = @floor((y1 - y0) / a.t.ch + 0.01);
        if (rows < 1) return false;
        const across = s.w / r.w;
        const down = s.h / r.h;
        const sy = (y0 - r.y) * down;
        const sx = (x0 - r.x) * across;
        x.y = @floor(y0 / a.t.ch) * a.t.ch;
        if (x.y < y0 - 0.5) x.y += a.t.ch;
        x.x = @round(x0 / a.t.cw) * a.t.cw;
        const cols = @max(@round((x1 - x0) / a.t.cw), 1);
        x.cols = @intFromFloat(cols);
        x.rows = @intFromFloat(rows);
        x.sx = @intFromFloat(@min(sx, s.w - 1));
        x.sw = @intFromFloat(@max(@min((x1 - x0) * across, s.w - sx), 1));
        x.sy = @intFromFloat(@min(sy, s.h - 1));
        x.sh = @intFromFloat(@max(@min(rows * a.t.ch * down, s.h - sy), 1));
    }
    // One place for each picture on a page, so number the copies.
    for (a.note_view.next.items) |o| if (o.id == x.id) {
        x.copy = @max(x.copy, o.copy + 1);
    };
    a.note_view.next.append(a.gpa, x) catch return false;
    return true;
}

/// The terminal has lost every picture.
pub fn unsent(a: *App) void {
    a.note_view.shown.clearRetainingCapacity();
}

pub fn flush(a: *App) !void {
    const v = &a.note_view;
    for (v.shown.items) |old| {
        const still = for (v.next.items) |x| {
            if (x.id == old.id and x.copy == old.copy) break true;
        } else false;
        if (!still) try a.t.unplace(old.id, old.copy);
    }
    for (v.next.items) |x| {
        const same = for (v.shown.items) |old| {
            if (std.meta.eql(old, x)) break true;
        } else false;
        if (!same or a.force) try a.t.placePart(x.id, x.copy, -20, x.x, x.y, x.cols, x.rows, x.sx, x.sy, x.sw, x.sh);
    }
    std.mem.swap(std.ArrayList(Placed), &v.shown, &v.next);
    v.next.clearRetainingCapacity();
}

/// For the status bar.
pub fn describe(a: *App, d: *Doc) []const u8 {
    const n = d.note orelse return "";
    return a.print("cell {d} of {d}", .{ @min(n.sel + 1, n.cells.items.len), n.cells.items.len });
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

test "progress bars overwrite themselves" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    try t.expectEqualStrings("a\n20%", try overwrite(al, "a\n10%", "\r20%"));
    try t.expectEqualStrings("x\ny", try overwrite(al, "x", "\r\ny"));
    try t.expectEqualStrings("red", try clean(al, "\x1b[31mred\x1b[0m"));
}
