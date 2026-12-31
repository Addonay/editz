//! One open file: its text, cursors and layout. Editing, moving, undo and
//! saving are in files of their own, listed at the end of `Doc`.
const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const text = @import("text.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const rows = @import("rows.zig");
const Buffer = text.Buffer;

const Mapping = @import("disk.zig").Mapping;
const SaveJob = @import("disk.zig").SaveJob;

/// Bigger files are memory mapped, counted and saved in the background.
pub const small = 32 << 20;
/// Longer lines are laid out as one column per byte, so any part of a
/// gigabyte-long line can be reached without reading what comes before it.
pub const huge_line = 64 * 1024;
/// Bytes of a line that are considered for highlighting.
pub const lex_limit = 4096;
/// Most lines a line-by-line command will touch at once.
pub const line_limit = 200_000;

pub const Sel = struct {
    anchor: usize,
    head: usize,
    /// Column that vertical movement aims for.
    goal: ?usize = null,

    pub fn at(p: usize) Sel {
        return .{ .anchor = p, .head = p };
    }
    pub fn lo(s: Sel) usize {
        return @min(s.anchor, s.head);
    }
    pub fn hi(s: Sel) usize {
        return @max(s.anchor, s.head);
    }
    pub fn empty(s: Sel) bool {
        return s.anchor == s.head;
    }
};

/// Choices from the settings that shape editing.
pub const Prefs = struct {
    detect_indent: bool = true,
    /// Languages that differ from the rest.
    own: []const Own = &.{},
    indent: usize = 4,
    tabs: bool = false,
    crlf: bool = false,
    auto_indent: bool = true,
    close_brackets: bool = false,
    close_quotes: bool = false,
    close_tags: bool = false,
    tables: bool = true,
    notebooks: bool = true,
};
const Own = struct { language: []const u8, indent: ?usize = null, tabs: ?bool = null };
pub var prefs: Prefs = .{};

pub const Edit = struct {
    lo: usize,
    hi: usize,
    text: []const u8 = "",
    /// Where in `text` the cursor lands; the end by default.
    caret: ?usize = null,
};

/// Text a language server adds between the characters, such as types.
pub const Hint = struct { pos: usize, text: []const u8, width: u16 };
/// A problem it found; level 1 is an error, 2 a warning.
/// `by` says which of the document's servers reported it, `raw` is its message.
pub const Diag = struct { lo: usize, hi: usize, level: u8, text: []const u8, source: []const u8, by: u1 = 0, unused: bool = false, raw: std.json.Value = .null };
var next_uid: usize = 1;

pub const State = struct { root: text.Root, sels: []Sel, primary: usize, id: u64, first: usize };
pub const Group = enum { none, typing, backspace, delete };
/// The last two are not files, but tools with a tab.
pub const View = enum { text, changes, table, notebook, preview, search, keymap };
pub const Stamp = struct { mtime: i96, size: u64, inode: u64 };

pub const Motion = enum { left, right, up, down, word_left, word_right, home, end, page_up, page_down, start, finish };

/// How a file is seen in one of several places that show it.
const Seat = struct {
    slot: u32,
    sels: std.ArrayList(Sel) = .empty,
    folds: std.ArrayList(rows.Fold) = .empty,
    starts: rows.Starts = .{},
    /// Where the first line starts, so that edits elsewhere do not move it.
    at: usize = 0,
    primary: usize,
    skip: usize,
    left: usize,
    wrap: usize,
    wrapped: ?bool,
    view: View,
    view_top: usize,
    view_left: usize,
    reveal: @FieldType(Doc, "reveal"),
    seek: bool,
};

pub const Doc = struct {
    gpa: Allocator,
    /// The view that `sels`, `top` and so on are of now, and the others.
    seat_of: u32 = 0,
    seats: std.ArrayList(Seat) = .empty,
    io: Io,
    /// Absolute; null until first saved.
    path: ?[]u8 = null,
    data: []const u8 = "",
    map: ?*Mapping = null,
    buf: Buffer,
    sels: std.ArrayList(Sel) = .empty,
    primary: usize = 0,
    /// First visible line and column.
    top: usize = 0,
    left: usize = 0,
    /// Rows of the first line that are above the view.
    skip: usize = 0,
    /// Hidden blocks, in order; one can be inside another.
    folds: std.ArrayList(rows.Fold) = .empty,
    /// Changes whose committed text is shown, by its lines there, and the rows
    /// that this takes; see `lay` in git/changes.zig.
    opened: std.ArrayList([2]usize) = .empty,
    ghosts: std.ArrayList(rows.Ghost) = .empty,
    /// Lines go on below when they are wider than this; 0 for never.
    wrap: usize = 0,
    /// The reader's own choice about that.
    wrapped: ?bool = null,
    /// The first row of each line while lines are wrapped, and what for.
    starts: rows.Starts = .{},
    reveal: enum { no, yes, center } = .no,

    undos: std.ArrayList(State) = .empty,
    redos: std.ArrayList(State) = .empty,
    group: Group = .none,
    /// Identifies the current contents, so undoing back to the saved text is clean.
    id: u64 = 0,
    saved_id: u64 = 0,
    last_id: u64 = 0,
    /// Changes with every edit, undo and reload.
    version: u64 = 0,

    lang: *const syntax.Lang = &syntax.Lang.plain,
    /// Whether somebody chose it, against what the name says.
    lang_chosen: bool = false,
    tabs: bool = false,
    indent: usize = 4,
    crlf: bool = false,
    binary: bool = false,
    is_pdf: bool = false,
    pdf: ?*@import("../preview/pdf.zig").File = null,
    /// Pixel size, when the file is a picture to show rather than text.
    image: ?[2]u32 = null,
    stamp: ?Stamp = null,
    /// Someone else wrote the file while we have unsaved edits.
    conflict: bool = false,
    job: ?*SaveJob = null,

    /// When the text last changed and at which version, for saving by itself.
    touched: i64 = 0,
    seen_version: u64 = 0,
    /// The version last saved by itself, or that failed to.
    auto_version: u64 = 0,
    /// Do not announce the save that is running.
    quiet: bool = false,

    /// Highlight state at the start of lines `state_base...`.
    states: std.ArrayList(syntax.State) = .empty,

    /// Tells documents apart after one is closed.
    uid: usize = 0,
    predict: ?bool = null,
    /// When it was last in front; larger is later.
    turn: u64 = 0,
    /// How it is shown; anything but `text` has its own drawing and keys.
    view: View = .text,
    /// The cells, when this is a notebook.
    note: ?*@import("../notebook/notebook.zig").Notebook = null,
    table: @import("../preview/table.zig").State = .{},
    /// The version of a notebook cell that was last seen changing.
    touched_note: u64 = 0,
    view_top: usize = 0,
    view_left: usize = 0,
    /// The widest line of the view of changes so far.
    view_wide: usize = 0,
    /// The widest line of the text, and the version that is for.
    wide: usize = 0,
    /// The widest one that was on screen, with hints. It only grows, and in
    /// steps, so that the scrollbar stays still while the text goes by.
    seen_wide: usize = 0,
    wide_of: u64 = std.math.maxInt(u64),
    /// Scroll to the cursor when next drawn.
    view_seek: bool = false,
    /// Shown instead of "untitled".
    title: ?[]const u8 = null,
    /// The language servers that know this text: the main one and a helper.
    servers: [2]?*anyopaque = .{ null, null },
    /// The version and the text they were sent last.
    sent: u64 = 0,
    sent_text: []u8 = "",
    /// Its address for them, when it is not simply a file.
    uri: []u8 = "",
    /// The notebook that this cell belongs to.
    owner: ?*Doc = null,
    /// Places to fill in after a completion; Tab walks through them.
    stops: std.ArrayList(Sel) = .empty,
    /// The selections that `grow` came from, and where it went.
    grown: std.ArrayList(Sel) = .empty,
    grown_to: Sel = .at(0),
    grown_of: u64 = 0,
    stop: usize = 0,
    /// Known by name only: the file is read when its tab is first shown.
    asleep: bool = false,
    wake_line: usize = 0,
    /// Reading it failed, so it must not be saved.
    unread: bool = false,
    hints: std.ArrayList(Hint) = .empty,
    hint_arena: std.heap.ArenaAllocator,
    hints_version: u64 = std.math.maxInt(u64),
    hints_top: usize = 0,
    diags: std.ArrayList(Diag) = .empty,
    diag_arena: [2]std.heap.ArenaAllocator,
    state_base: usize = 0,

    pub fn create(gpa: Allocator, io: Io) !*Doc {
        const d = try gpa.create(Doc);
        errdefer gpa.destroy(d);
        d.* = .{ .gpa = gpa, .io = io, .buf = try .init(gpa, "", 0), .crlf = prefs.crlf, .indent = prefs.indent, .tabs = prefs.tabs, .uid = next_uid, .hint_arena = .init(gpa), .diag_arena = .{ .init(gpa), .init(gpa) } };
        next_uid += 1;
        try d.sels.append(gpa, .at(0));
        return d;
    }

    /// Open an existing file, or prepare a new one at that path.
    pub fn open(gpa: Allocator, io: Io, path: []const u8) !*Doc {
        const d = try create(gpa, io);
        errdefer d.destroy();
        d.path = try gpa.dupe(u8, path);
        try d.load();
        return d;
    }

    /// A tab for a file that is read later.
    pub fn dozing(gpa: Allocator, io: Io, path: []const u8, line: usize) !*Doc {
        const d = try create(gpa, io);
        errdefer d.destroy();
        d.path = try gpa.dupe(u8, path);
        d.guess("");
        d.asleep = true;
        d.wake_line = line;
        return d;
    }

    /// Read the file at `path`; a document that is new until now.
    pub fn load(d: *Doc) !void {
        const gpa = d.gpa;
        const io = d.io;
        const path = d.path.?;
        const f = Io.Dir.openFileAbsolute(io, path, .{}) catch |e| switch (e) {
            error.FileNotFound => {
                d.guess("");
                d.asleep = false;
                return;
            },
            else => return e,
        };
        defer f.close(io);
        const st = try f.stat(io);
        switch (st.kind) {
            .file => {},
            .directory => return error.IsDirectory,
            else => return error.NotARegularFile,
        }
        d.stamp = stampOf(st);
        if (st.size > small) {
            const m = try posix.mmap(null, @intCast(st.size), .{ .READ = true }, .{ .TYPE = .PRIVATE }, f.handle, 0);
            d.map = Mapping.add(m) orelse {
                posix.munmap(m);
                return error.TooManyLargeFiles;
            };
            d.data = m;
        } else d.data = try readAll(gpa, io, f, st.size);
        const big = try Buffer.open(gpa, d.data, small, if (d.map != null) f.handle else -1);
        d.buf.deinit();
        d.buf = big;
        d.asleep = false;
        d.version += 1;
        d.inspect();
    }

    /// `/proc` files report no size, so read until the end.
    fn readAll(gpa: Allocator, io: Io, f: Io.File, size: u64) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.ensureTotalCapacityPrecise(gpa, @intCast(size + 1));
        while (out.items.len < 4 * small) {
            try out.ensureUnusedCapacity(gpa, 1);
            const n = try f.readPositionalAll(io, out.unusedCapacitySlice(), out.items.len);
            if (n == 0) break;
            out.items.len += n;
        }
        return out.toOwnedSlice(gpa);
    }

    /// The view that suits the file.
    pub fn home(d: *const Doc) View {
        if (d.image != null) return .text;
        if (d.is_pdf) return .preview;
        if (d.binary) return if (@import("../preview/pictures.zig").kindOf(d.name())) |k| (if (k != .png and d.buf.len() < 48 << 20) .preview else .text) else .text;
        if (prefs.tables and @import("../preview/table.zig").wanted(d.name())) return .table;
        if (prefs.notebooks and d.buf.len() < 64 << 20 and @import("../notebook/notebook.zig").wanted(d.name())) return .notebook;
        return .text;
    }

    /// Take the place and cursors of view `slot`. A new one starts out like
    /// the one before it.
    pub fn sit(d: *Doc, slot: u32) void {
        if (d.seat_of == slot) return;
        if (d.seat_of == 0) {
            d.seat_of = slot;
            return;
        }
        d.trySit(slot) catch {}; // both go on sharing one place
    }
    fn trySit(d: *Doc, slot: u32) !void {
        const gpa = d.gpa;
        var s: Seat = .{ .slot = d.seat_of, .primary = d.primary, .at = d.buf.lineStart(@min(d.top, d.buf.lineCount() - 1)), .skip = d.skip, .left = d.left, .wrap = d.wrap, .wrapped = d.wrapped, .view = d.view, .view_top = d.view_top, .view_left = d.view_left, .reveal = d.reveal, .seek = d.view_seek };
        const i = for (d.seats.items, 0..) |x, k| {
            if (x.slot == slot) break k;
        } else {
            errdefer s.sels.deinit(gpa);
            errdefer s.folds.deinit(gpa);
            try s.sels.appendSlice(gpa, d.sels.items);
            try s.folds.appendSlice(gpa, d.folds.items);
            // Both begin with the same thing to scroll to.
            try d.seats.append(gpa, s);
            std.mem.swap(rows.Starts, &d.starts, &d.seats.items[d.seats.items.len - 1].starts);
            d.seat_of = slot;
            return;
        };
        const x = &d.seats.items[i];
        std.mem.swap(Seat, &s, x);
        std.mem.swap(std.ArrayList(Sel), &x.sels, &d.sels);
        std.mem.swap(std.ArrayList(rows.Fold), &x.folds, &d.folds);
        // `s` now holds what was kept for this view.
        std.mem.swap(std.ArrayList(Sel), &s.sels, &d.sels);
        std.mem.swap(std.ArrayList(rows.Fold), &s.folds, &d.folds);
        std.mem.swap(rows.Starts, &x.starts, &d.starts);
        std.mem.swap(rows.Starts, &s.starts, &d.starts);
        s.sels.deinit(gpa);
        s.folds.deinit(gpa);
        for (d.sels.items) |*q| q.* = .{ .anchor = @min(q.anchor, d.buf.len()), .head = @min(q.head, d.buf.len()) };
        d.primary = @min(s.primary, d.sels.items.len - 1);
        d.normalize();
        d.top = d.buf.lineOf(@min(s.at, d.buf.len()));
        d.skip = s.skip;
        d.left = s.left;
        d.wrap = s.wrap;
        d.wrapped = s.wrapped;
        d.view = s.view;
        d.view_top = s.view_top;
        d.view_left = s.view_left;
        d.reveal = s.reveal;
        d.view_seek = s.seek;
        d.seat_of = slot;
    }
    /// That view is gone.
    pub fn unseat(d: *Doc, slot: u32) void {
        if (d.seat_of == slot) {
            if (d.seats.items.len == 0) {
                d.seat_of = 0;
                return;
            }
            d.sit(d.seats.items[0].slot);
        }
        for (d.seats.items, 0..) |*x, i| if (x.slot == slot) {
            x.sels.deinit(d.gpa);
            x.folds.deinit(d.gpa);
            _ = d.seats.swapRemove(i);
            return;
        };
    }
    pub fn followSeats(d: *Doc, edits: []const Edit) void {
        for (d.seats.items) |*x| {
            for (x.sels.items) |*s| s.* = .{ .anchor = follow(edits, s.anchor), .head = follow(edits, s.head) };
            rows.follow(&x.folds, edits);
            // Text put in at the very start of the first line goes below it.
            if (edits[0].lo != x.at) x.at = follow(edits, x.at);
        }
    }

    pub fn destroy(d: *Doc) void {
        const gpa = d.gpa;
        for (d.seats.items) |*x| {
            x.sels.deinit(gpa);
            x.folds.deinit(gpa);
            x.starts.list.deinit(gpa);
        }
        d.seats.deinit(gpa);
        if (d.note) |n| n.destroy();
        if (d.pdf) |f| f.destroy();
        d.table.deinit(gpa);
        if (d.job) |j| {
            if (j.thread) |t| t.join();
            j.free();
        }
        d.clearHistory(&d.undos);
        d.clearHistory(&d.redos);
        d.undos.deinit(gpa);
        d.redos.deinit(gpa);
        d.sels.deinit(gpa);
        d.folds.deinit(gpa);
        d.opened.deinit(gpa);
        d.ghosts.deinit(gpa);
        d.starts.list.deinit(gpa);
        d.states.deinit(gpa);
        d.hints.deinit(gpa);
        d.diags.deinit(gpa);
        d.hint_arena.deinit();
        for (&d.diag_arena) |*x| x.deinit();
        d.stops.deinit(gpa);
        d.grown.deinit(gpa);
        gpa.free(d.sent_text);
        gpa.free(d.uri);
        d.freeText();
        if (d.path) |p| gpa.free(p);
        gpa.destroy(d);
    }

    /// Let go of the parts of a large file that were read in passing. They are
    /// read again when needed.
    pub fn relax(d: *const Doc) void {
        const m = d.map orelse return;
        _ = linux.madvise(@ptrFromInt(m.base.load(.monotonic)), m.len, linux.MADV.DONTNEED);
    }

    pub fn freeText(d: *Doc) void {
        d.buf.deinit();
        if (d.map) |m| m.remove() else d.gpa.free(d.data);
        d.map = null;
        d.data = "";
    }

    /// Guess language, indentation, line endings and kind from the start.
    fn inspect(d: *Doc) void {
        // A text that is no file only has what was put in.
        const from = if (d.data.len > 0) d.data else d.buf.chunk(0);
        const head = from[0..@min(from.len, 64 * 1024)];
        d.guess(head);
        d.binary = std.mem.findScalar(u8, head[0..@min(head.len, 8192)], 0) != null;
        d.is_pdf = @import("../preview/pdf.zig").wanted(d.name(), head);
        if (d.is_pdf) d.binary = true;
        if (std.mem.startsWith(u8, head, "\x89PNG\r\n\x1a\n") and head.len > 24)
            d.image = .{ std.mem.readInt(u32, head[16..20], .big), std.mem.readInt(u32, head[20..24], .big) };
        if (std.mem.findScalar(u8, head, '\n')) |i| d.crlf = i > 0 and head[i - 1] == '\r';
        d.findIndent();
    }

    /// The language by the name and the first line, unless one was chosen.
    pub fn guess(d: *Doc, head: []const u8) void {
        if (d.lang_chosen) return;
        d.lang = syntax.detect(d.name(), head);
        // A new file is a text until it has a name.
        if (d.path == null and d.title == null and d.lang == &syntax.Lang.unknown) d.lang = &syntax.Lang.plain;
    }
    /// Take the file for something else.
    pub fn setLang(d: *Doc, lang: *const syntax.Lang) void {
        d.lang = lang;
        d.lang_chosen = true;
        d.states.clearRetainingCapacity();
        d.version += 1;
        d.findIndent();
    }

    /// Work out the indentation again, after the settings changed.
    pub fn findIndent(d: *Doc) void {
        const own: Own = for (prefs.own) |o| {
            if (std.mem.eql(u8, o.language, d.lang.name)) break o;
        } else .{ .language = "" };
        const indent = own.indent orelse prefs.indent;
        d.indent = indent;
        d.tabs = own.tabs orelse prefs.tabs;
        if (!prefs.detect_indent) return;
        const head = d.data[0..@min(d.data.len, 64 * 1024)];
        var it = std.mem.splitScalar(u8, head, '\n');
        var tabbed: usize = 0;
        var steps: [9]usize = @splat(0);
        var before: usize = 0;
        while (it.next()) |l| {
            if (l.len == 0) continue;
            if (l[0] == '\t') tabbed += 1;
            const n = std.mem.findNone(u8, l, " ") orelse continue;
            if (n > before and n - before < steps.len) steps[n - before] += 1;
            before = n;
        }
        var spaced: usize = 0;
        for (steps[2..], 2..) |n, w| if (n > spaced) {
            spaced = n;
            d.indent = w;
        };
        if (tabbed > 0 or spaced > 0) d.tabs = tabbed > spaced else if (own.tabs == null and std.mem.eql(u8, d.lang.name, "Go")) d.tabs = true;
        if (d.tabs) d.indent = indent;
    }

    pub fn name(d: *const Doc) []const u8 {
        return if (d.path) |p| std.fs.path.basename(p) else d.title orelse "untitled";
    }
    pub fn dirty(d: *const Doc) bool {
        return d.id != d.saved_id;
    }
    /// The file shrank under a mapping: parts of the text are gone.
    pub fn damaged(d: *const Doc) bool {
        return if (d.map) |m| m.lost.load(.acquire) else false;
    }

    // ---- layout ------------------------------------------------------------

    /// End of a line's text, before its line break.
    pub fn lineEnd(d: *const Doc, line: usize) usize {
        const known: usize = if (d.buf.root) |r| @intCast(r.lines) else 0;
        if (line >= known) return d.buf.len();
        const e = d.buf.lineStart(line + 1) - 1;
        return if (e > 0 and d.buf.byte(e - 1) == '\r') @max(e - 1, d.buf.lineStart(line)) else e;
    }

    /// A line reaches this column.
    pub fn saw(d: *Doc, col: usize) void {
        if (col > @max(d.wide, d.seen_wide)) d.seen_wide = std.mem.alignForward(usize, col, 32);
    }
    /// How far the text can move to the left when `width` columns show.
    pub fn maxLeft(d: *Doc, width: usize) usize {
        if (d.wrap > 0) return 0;
        if (d.wide_of != d.version and d.buf.len() <= 4 << 20) {
            // In larger files only the lines that were on screen count.
            d.wide_of = d.version;
            d.wide = d.widest();
        }
        const wide = @max(d.wide, d.seen_wide);
        return if (wide < width) 0 else wide + 10 - width;
    }
    /// The columns of the longest line.
    fn widest(d: *const Doc) usize {
        const b = &d.buf;
        var best: usize = 0;
        var p: usize = 0;
        // Bytes since the start of the line, and tabs among them.
        var n: usize = 0;
        var tabs: usize = 0;
        while (p < b.len()) {
            const c = b.chunk(p);
            if (c.len == 0) break;
            var i: usize = 0;
            while (true) {
                const e = std.mem.findScalarPos(u8, c, i, '\n') orelse c.len;
                n += e - i;
                tabs += std.mem.countScalar(u8, c[i..e], '\t');
                if (e == c.len) break;
                // Few lines are so long that they need a closer look.
                if (n + tabs * (d.indent -| 1) > best) best = @max(best, d.colOf(p + e));
                n = 0;
                tabs = 0;
                i = e + 1;
            }
            p += c.len;
        }
        return if (n + tabs * (d.indent -| 1) > best) @max(best, d.colOf(p)) else best;
    }
    pub fn advance(d: *const Doc, cp: u21, col: usize) usize {
        if (cp == '\t') return d.indent - col % d.indent;
        return @intCast(term.charWidth(cp));
    }

    pub fn advanceOf(d: *const Doc, c: term.Char, col: usize) usize {
        return if (c.wide) 2 else d.advance(c.cp, col);
    }

    pub fn colOf(d: *const Doc, pos: usize) usize {
        const line = d.buf.lineOf(pos);
        const start = d.buf.lineStart(line);
        if (d.lineEnd(line) - start > huge_line) return pos - start;
        var tmp: [huge_line]u8 = undefined;
        const s = d.buf.read(start, tmp[0..@min(pos - start, tmp.len)]);
        var col: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const c = term.decodeChar(s[i..]);
            col += d.advanceOf(c, col);
            i += c.len;
        }
        return col;
    }

    pub fn posAt(d: *const Doc, line: usize, want: usize) usize {
        const start = d.buf.lineStart(line);
        const end = d.lineEnd(line);
        if (end - start > huge_line) return @min(start + want, end);
        var tmp: [huge_line]u8 = undefined;
        const s = d.buf.read(start, tmp[0 .. end - start]);
        var col: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const c = term.decodeChar(s[i..]);
            const w = d.advanceOf(c, col);
            // Clicking the right half of a character means after it.
            // After a wide one `col` can be past `want`; marks that take no room
            // stay with the character before them.
            if (w > 0 and col + w > want and (w < 2 or want -| col < (w + 1) / 2)) break;
            col += w;
            i += c.len;
        }
        return start + i;
    }

    pub fn next(d: *const Doc, pos: usize) usize {
        var tmp: [64]u8 = undefined;
        const s = d.buf.read(pos, &tmp);
        if (s.len == 0) return pos;
        if (std.mem.startsWith(u8, s, "\r\n")) return pos + 2;
        var i = term.decodeOne(s).len;
        if (s[0] < 0x20) return pos + 1;
        var joins = false;
        var flag = isFlag(term.decodeOne(s).cp);
        while (i < s.len) {
            const c = term.decodeOne(s[i..]);
            if (term.charWidth(c.cp) != 0 and !joins and !(flag and isFlag(c.cp))) break;
            flag = false;
            joins = c.cp == joiner;
            i += c.len;
        }
        return pos + i;
    }

    /// Glues emoji together into one.
    const joiner = 0x200d;
    /// Two of these make the flag of a country.
    fn isFlag(cp: u21) bool {
        return cp >= 0x1f1e6 and cp <= 0x1f1ff;
    }
    fn charBefore(s: []const u8, i: usize) struct { cp: u21, len: usize } {
        var k: usize = 1;
        while (k < 4 and k < i and s[i - k] & 0xc0 == 0x80) k += 1;
        const c = term.decodeOne(s[i - k .. i]);
        return if (c.len == k) .{ .cp = c.cp, .len = k } else .{ .cp = s[i - 1], .len = 1 }; // not UTF-8: one byte at a time
    }
    pub fn prev(d: *const Doc, pos: usize) usize {
        var tmp: [128]u8 = undefined;
        const from = pos -| tmp.len;
        const s = d.buf.read(from, tmp[0 .. pos - from]);
        if (s.len == 0) return 0;
        if (std.mem.endsWith(u8, s, "\r\n")) return pos - 2;
        var i = s.len;
        while (i > 0) {
            const c = charBefore(s, i);
            i -= c.len;
            if (c.len > 1 and term.charWidth(c.cp) == 0) continue;
            if (i > 0 and c.len > 1 and charBefore(s, i).cp == joiner) continue;
            if (isFlag(c.cp)) {
                // They pair up from the first one on.
                var n: usize = 0;
                var j = i;
                while (j > 0) : (n += 1) {
                    const x = charBefore(s, j);
                    if (!isFlag(x.cp)) break;
                    j -= x.len;
                }
                if (n % 2 == 1) i -= 4;
            }
            break;
        }
        return from + i;
    }

    // ---- highlighting ------------------------------------------------------

    /// State at the start of `line`. Exact near the top of a file; far into a
    /// big one it is worked out from a little before the line.
    pub fn stateAt(d: *Doc, line: usize) syntax.State {
        const reach = 50_000;
        const have = d.state_base + d.states.items.len;
        if (d.states.items.len == 0 or line < d.state_base or line > have + reach) {
            d.state_base = if (line > reach) line - 1000 else 0;
            d.states.clearRetainingCapacity();
            d.states.append(d.gpa, .{}) catch return .{};
        }
        var tmp: [lex_limit]u8 = undefined;
        var kinds: [lex_limit]syntax.Kind = undefined;
        while (d.state_base + d.states.items.len <= line) {
            const l = d.state_base + d.states.items.len - 1;
            const s = d.lineHead(l, &tmp);
            const st = d.states.items[d.states.items.len - 1];
            d.states.append(d.gpa, if (s.len == tmp.len) st else syntax.line(d.lang, st, s, &kinds)) catch return .{};
        }
        return d.states.items[line - d.state_base];
    }

    /// The first bytes of a line.
    pub fn lineHead(d: *const Doc, line: usize, out: []u8) []u8 {
        const start = d.buf.lineStart(line);
        return d.buf.read(start, out[0..@min(out.len, d.lineEnd(line) - start)]);
    }

    pub fn changedFrom(d: *Doc, pos: usize) void {
        d.changedIn(pos, d.buf.len());
    }
    /// The text is new from `pos` up to `end`.
    pub fn changedIn(d: *Doc, pos: usize, end: usize) void {
        const l = d.buf.lineOf(@min(pos, d.buf.len()));
        const same = d.buf.lineCount() -| (d.buf.lineOf(@min(end, d.buf.len())) + 1);
        d.starts.touch(d.version, l, same);
        for (d.seats.items) |*x| x.starts.touch(d.version, l, same);
        d.version += 1;
        if (l < d.state_base) d.states.clearRetainingCapacity() else d.states.items.len = @min(d.states.items.len, l - d.state_base + 1);
    }

    // ---- editing -----------------------------------------------------------

    /// Columns taken by hints on this line up to `pos`, for a cursor there.
    pub fn hintsBefore(d: *const Doc, pos: usize) usize {
        if (d.hints.items.len == 0) return 0;
        const start = d.buf.lineStart(d.buf.lineOf(pos));
        var n: usize = 0;
        for (d.hintsFrom(start)) |h| {
            if (h.pos >= pos) break;
            n += h.width;
        }
        return n;
    }
    pub fn hintsFrom(d: *const Doc, start: usize) []const Hint {
        const at = std.sort.lowerBound(Hint, d.hints.items, start, struct {
            fn cmp(p: usize, h: Hint) std.math.Order {
                return std.math.order(p, h.pos);
            }
        }.cmp);
        return d.hints.items[at..];
    }

    pub fn main(d: *const Doc) Sel {
        return d.sels.items[d.primary];
    }

    pub fn select(d: *Doc, s: Sel) void {
        d.sels.clearRetainingCapacity();
        // Callers may remember positions from before an edit.
        const end = d.buf.len();
        d.sels.appendAssumeCapacity(.{ .anchor = @min(s.anchor, end), .head = @min(s.head, end), .goal = s.goal });
        d.primary = 0;
        d.group = .none;
        d.reveal = .yes;
    }

    pub fn add(d: *Doc, s: Sel) !void {
        try d.sels.append(d.gpa, s);
        d.primary = d.sels.items.len - 1;
        d.normalize();
        d.group = .none;
    }

    // ---- what is in files of its own ---------------------------------------
    pub const snapshot = @import("history.zig").snapshot;
    pub const drop = @import("history.zig").drop;
    pub const clearHistory = @import("history.zig").clearHistory;
    pub const begin = @import("history.zig").begin;
    pub const swapState = @import("history.zig").swapState;
    pub const tail = @import("history.zig").tail;
    pub const refold = @import("history.zig").refold;
    pub const unfoldAll = @import("history.zig").unfoldAll;
    pub const undo = @import("history.zig").undo;
    pub const redo = @import("history.zig").redo;

    pub const apply = @import("editing.zig").apply;
    pub const change = @import("editing.zig").change;
    pub const complete = @import("editing.zig").complete;
    pub const nextStop = @import("editing.zig").nextStop;
    pub const moved = @import("editing.zig").moved;
    pub const follow = @import("editing.zig").follow;
    pub const normalize = @import("editing.zig").normalize;
    pub const insert = @import("editing.zig").insert;
    pub const closer = @import("editing.zig").closer;
    pub const paired = @import("editing.zig").paired;
    pub const typed = @import("editing.zig").typed;
    pub const leading = @import("editing.zig").leading;
    pub const unitBefore = @import("editing.zig").unitBefore;
    pub const unit = @import("editing.zig").unit;
    pub const newline = @import("editing.zig").newline;
    pub const erase = @import("editing.zig").erase;
    pub const Span = @import("editing.zig").Span;
    pub const spans = @import("editing.zig").spans;
    pub const tab = @import("editing.zig").tab;
    pub const toggleComment = @import("editing.zig").toggleComment;
    pub const moveLines = @import("editing.zig").moveLines;
    pub const duplicate = @import("editing.zig").duplicate;
    pub const openLine = @import("editing.zig").openLine;
    pub const deleteLines = @import("editing.zig").deleteLines;
    pub const replaceAll = @import("editing.zig").replaceAll;
    pub const replaceEach = @import("editing.zig").replaceEach;

    pub const toBracket = @import("motion.zig").toBracket;
    pub const grow = @import("motion.zig").grow;
    pub const shrink = @import("motion.zig").shrink;
    pub const around = @import("motion.zig").around;
    pub const class = @import("motion.zig").class;
    pub const wordRight = @import("motion.zig").wordRight;
    pub const wordLeft = @import("motion.zig").wordLeft;
    pub const wordAt = @import("motion.zig").wordAt;
    pub const target = @import("motion.zig").target;
    pub const move = @import("motion.zig").move;
    pub const addAbove = @import("motion.zig").addAbove;
    pub const selectBlock = @import("motion.zig").selectBlock;
    pub const addNext = @import("motion.zig").addNext;
    pub const search = @import("motion.zig").search;
    pub const brackets = @import("motion.zig").brackets;
    pub const bracketsIn = @import("motion.zig").bracketsIn;
    pub const copy = @import("motion.zig").copy;

    pub const tick = @import("disk.zig").tick;
    pub const stampOf = @import("disk.zig").stampOf;
    pub const checkDisk = @import("disk.zig").checkDisk;
    pub const tidy = @import("disk.zig").tidy;
    pub const save = @import("disk.zig").save;
    pub const pollSave = @import("disk.zig").pollSave;
    pub const setPath = @import("disk.zig").setPath;
};

// ---- tests -----------------------------------------------------------------

pub const testing = std.testing;

pub fn testDoc(s: []const u8, name: []const u8) !*Doc {
    const d = try Doc.create(testing.allocator, testing.io);
    d.buf.insert(0, s);
    d.lang = syntax.detect(name, "");
    return d;
}
pub fn expectText(d: *Doc, want: []const u8) !void {
    const got = try testing.allocator.alloc(u8, d.buf.len());
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, d.buf.read(0, got));
}

test "columns, wide characters, tabs and CRLF" {
    const d = try testDoc("\ta漢é\u{301}b\r\nxy\r\n", "a.txt");
    defer d.destroy();
    d.crlf = true;
    d.move(.end, false, 0);
    try testing.expectEqual(4 + 1 + 2 + 1 + 1, d.colOf(d.main().head));
    d.move(.left, false, 0);
    d.move(.left, false, 0);
    try testing.expectEqual(7, d.colOf(d.main().head)); // é and its accent are one step
    d.move(.down, false, 0);
    try testing.expectEqual(2, d.colOf(d.main().head));
    d.move(.right, false, 0);
    try testing.expectEqual(2, d.buf.lineOf(d.main().head));
    d.move(.left, false, 0);
    try d.newline();
    try expectText(d, "\ta漢é\u{301}b\r\nxy\r\n\r\n");
    try testing.expectEqual(5, d.posAt(0, 6) + 0);
}

test "positions from before an edit are clamped" {
    const d = try testDoc("short", "a.txt");
    defer d.destroy();
    d.select(.{ .anchor = 2, .head = 900 });
    try testing.expectEqual(5, d.main().head);
    try testing.expect(!d.wordAt(d.main().head).empty());
}

test "clicking on wide characters and tabs" {
    const d = try testDoc("\u{6f22}\u{5b57}\tx", "a.txt");
    defer d.destroy();
    try testing.expectEqual(0, d.posAt(0, 0));
    try testing.expectEqual(3, d.posAt(0, 1));
    try testing.expectEqual(3, d.posAt(0, 2));
    try testing.expectEqual(6, d.posAt(0, 3));
    for (0..20) |col| try testing.expect(d.posAt(0, col) <= 8);
}

test "how far text moves sideways" {
    const d = try testDoc("ab\n0123456789\nc", "a.txt");
    defer d.destroy();
    try testing.expectEqual(0, d.maxLeft(11));
    try testing.expectEqual(15, d.maxLeft(5));
    d.select(.at(0));
    try d.typed("0123456789012");
    try testing.expectEqual(20, d.maxLeft(5));
    // The last line counts without a newline after it.
    d.select(.at(d.buf.len()));
    try d.typed("01234567890123456789");
    try testing.expectEqual(26, d.maxLeft(5));
}
