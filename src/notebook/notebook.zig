//! Jupyter notebooks. Every cell's source is a document of its own, so all the
//! editing commands work inside it; the notebook's JSON is written back into
//! the file's document shortly after a change, where saving and undo find it.
//! Cells run in a Python process that speaks the protocol of `kernel.py`.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ui = @import("../ui/ui.zig");
const doc_mod = @import("../text/doc.zig");
const lsp = @import("../lsp/lsp.zig");
const term = @import("../screen/term.zig");
const syntax = @import("../syntax/syntax.zig");
const pages = @import("../preview/page.zig");
const pictures = @import("../preview/pictures.zig");
const canvas = @import("../screen/canvas.zig");
const gui = @import("../screen/gui.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Box = ui.Box;
const Color = canvas.Color;
const key = term.key;

const langOf = @import("format.zig").langOf;
const newCell = @import("format.zig").newCell;
pub const of = @import("format.zig").of;
const sync = @import("format.zig").sync;
pub const syncAll = @import("format.zig").syncAll;
const interrupt = @import("kernel.zig").interrupt;
pub const patience = @import("kernel.zig").patience;
const run = @import("kernel.zig").run;
const startKernel = @import("kernel.zig").startKernel;
pub const tick = @import("kernel.zig").tick;
pub const View = @import("view.zig").View;
pub const describe = @import("view.zig").describe;
pub const draw = @import("view.zig").draw;
pub const flush = @import("view.zig").flush;
pub const putShot = @import("view.zig").putShot;
pub const show = @import("view.zig").show;
pub const slide = @import("view.zig").slide;
pub const unsent = @import("view.zig").unsent;

pub const Act = union(enum) { cell: usize, run: usize, run_all, restart, interrupt, clear, add_code, add_text, nothing };

pub const Kind = enum { code, markdown, raw };
/// One row of output, or a picture that spans several.
pub const Item = union(enum) { line: struct { text: []const u8, ink: enum { plain, failure, quiet } }, row: pages.Row, picture: usize };

pub const Cell = struct {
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

    pub fn destroy(c: *Cell, gpa: Allocator) void {
        c.forgetItems();
        c.pictures.deinit(gpa);
        c.outputs.deinit(gpa);
        c.arena.deinit();
        c.kept.deinit();
        c.doc.destroy();
        gpa.destroy(c);
    }
    pub fn forgetItems(c: *Cell) void {
        c.pictures.clearRetainingCapacity();
        c.items = null;
        c.out_wide = 0;
    }
    pub fn text(c: *const Cell, al: Allocator) ![]u8 {
        return c.doc.buf.read(0, try al.alloc(u8, c.doc.buf.len()));
    }
    pub fn lines(c: *const Cell) usize {
        return c.doc.buf.lineCount();
    }
};

/// Where cells are that do not show.
pub const gone = 1 << 30;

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
    pub fn stopKernel(n: *Notebook) void {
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
