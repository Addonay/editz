//! One open file: its text, cursors, undo history and how it is saved.
const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const text = @import("text.zig");
const syntax = @import("syntax.zig");
const term = @import("term.zig");
const rows = @import("rows.zig");
const Buffer = text.Buffer;

/// Bigger files are memory mapped, counted and saved in the background.
pub const small = 32 << 20;
/// Longer lines are laid out as one column per byte, so any part of a
/// gigabyte-long line can be reached without reading what comes before it.
pub const huge_line = 64 * 1024;
/// Bytes of a line that are considered for highlighting.
pub const lex_limit = 4096;
/// Most lines a line-by-line command will touch at once.
const line_limit = 200_000;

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
    indent: usize = 4,
    tabs: bool = false,
    crlf: bool = false,
    auto_indent: bool = true,
    close_brackets: bool = false,
    close_quotes: bool = false,
    tables: bool = true,
    notebooks: bool = true,
};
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
pub const Diag = struct { lo: usize, hi: usize, level: u8, text: []const u8, source: []const u8, by: u1 = 0, raw: std.json.Value = .null };
var next_uid: usize = 1;

const State = struct { root: text.Root, sels: []Sel, primary: usize, id: u64, first: usize };
const Group = enum { none, typing, backspace, delete };
pub const View = enum { text, changes, table, notebook, preview };
const Stamp = struct { mtime: i96, size: u64, inode: u64 };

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
    tabs: bool = false,
    indent: usize = 4,
    crlf: bool = false,
    binary: bool = false,
    is_pdf: bool = false,
    pdf: ?*@import("pdf.zig").File = null,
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
    /// When it was last in front; larger is later.
    turn: u64 = 0,
    /// How it is shown; anything but `text` has its own drawing and keys.
    view: View = .text,
    /// The cells, when this is a notebook.
    note: ?*@import("notebook.zig").Notebook = null,
    table: @import("table.zig").State = .{},
    /// The version of a notebook cell that was last seen changing.
    touched_note: u64 = 0,
    view_top: usize = 0,
    view_left: usize = 0,
    /// The widest line of the view of changes so far.
    view_wide: usize = 0,
    /// The widest line, as far as known, and the text that is for.
    wide: usize = 0,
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
        d.lang = syntax.detect(d.name(), "");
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
                d.lang = syntax.detect(d.name(), "");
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
        if (d.binary) return if (@import("pictures.zig").kindOf(d.name())) |k| (if (k != .png and d.buf.len() < 48 << 20) .preview else .text) else .text;
        if (prefs.tables and @import("table.zig").wanted(d.name())) return .table;
        if (prefs.notebooks and d.buf.len() < 64 << 20 and @import("notebook.zig").wanted(d.name())) return .notebook;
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
    fn followSeats(d: *Doc, edits: []const Edit) void {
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

    fn freeText(d: *Doc) void {
        d.buf.deinit();
        if (d.map) |m| m.remove() else d.gpa.free(d.data);
        d.map = null;
        d.data = "";
    }

    /// Guess language, indentation, line endings and kind from the start.
    fn inspect(d: *Doc) void {
        const head = d.data[0..@min(d.data.len, 64 * 1024)];
        d.lang = syntax.detect(d.name(), head);
        d.binary = std.mem.findScalar(u8, head[0..@min(head.len, 8192)], 0) != null;
        d.is_pdf = @import("pdf.zig").wanted(d.name(), head);
        if (d.is_pdf) d.binary = true;
        if (std.mem.startsWith(u8, head, "\x89PNG\r\n\x1a\n") and head.len > 24)
            d.image = .{ std.mem.readInt(u32, head[16..20], .big), std.mem.readInt(u32, head[20..24], .big) };
        if (std.mem.findScalar(u8, head, '\n')) |i| d.crlf = i > 0 and head[i - 1] == '\r';
        d.findIndent();
    }

    /// Work out the indentation again, after the settings changed.
    pub fn findIndent(d: *Doc) void {
        d.indent = prefs.indent;
        d.tabs = prefs.tabs;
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
        if (tabbed > 0 or spaced > 0) d.tabs = tabbed > spaced else if (std.mem.eql(u8, d.lang.name, "Go")) d.tabs = true;
        if (d.tabs) d.indent = prefs.indent;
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
        d.wide = @max(d.wide, col);
    }
    /// How far the text can move to the left when `width` columns show.
    pub fn maxLeft(d: *Doc, width: usize) usize {
        if (d.wrap > 0) return 0;
        if (d.wide_of != d.version and d.buf.len() <= 4 << 20) {
            // In larger files only the lines that were on screen count.
            d.wide_of = d.version;
            const at = longest(&d.buf);
            d.wide = d.colOf(at);
        }
        return if (d.wide < width) 0 else d.wide + 10 - width;
    }
    /// The end of the line with the most bytes.
    fn longest(b: *const text.Buffer) usize {
        var best: usize = 0;
        var end: usize = 0;
        var start: usize = 0;
        var p: usize = 0;
        while (p < b.len()) {
            const c = b.chunk(p);
            if (c.len == 0) break;
            var i: usize = 0;
            while (std.mem.findScalarPos(u8, c, i, '\n')) |n| {
                if (p + n - start > best) {
                    best = p + n - start;
                    end = p + n;
                }
                i = n + 1;
                start = p + i;
            }
            p += c.len;
        }
        return if (p - start > best) p else end;
    }
    pub fn advance(d: *const Doc, cp: u21, col: usize) usize {
        if (cp == '\t') return d.indent - col % d.indent;
        return @intCast(term.charWidth(cp));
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
            col += d.advance(c.cp, col);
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
            const w = d.advance(c.cp, col);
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
        var i = term.decodeChar(s).len;
        if (s[0] < 0x20) return pos + 1;
        var joins = false;
        var flag = isFlag(term.decodeChar(s).cp);
        while (i < s.len) {
            const c = term.decodeChar(s[i..]);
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
        const c = term.decodeChar(s[i - k .. i]);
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

    fn changedFrom(d: *Doc, pos: usize) void {
        d.changedIn(pos, d.buf.len());
    }
    /// The text is new from `pos` up to `end`.
    fn changedIn(d: *Doc, pos: usize, end: usize) void {
        const l = d.buf.lineOf(@min(pos, d.buf.len()));
        const same = d.buf.lineCount() -| (d.buf.lineOf(@min(end, d.buf.len())) + 1);
        d.starts.touch(d.version, l, same);
        for (d.seats.items) |*x| x.starts.touch(d.version, l, same);
        d.version += 1;
        if (l < d.state_base) d.states.clearRetainingCapacity() else d.states.items.len = @min(d.states.items.len, l - d.state_base + 1);
    }

    // ---- undo --------------------------------------------------------------

    fn snapshot(d: *Doc, first: usize) !State {
        return .{ .sels = try d.gpa.dupe(Sel, d.sels.items), .root = Buffer.retain(d.buf.root), .primary = d.primary, .id = d.id, .first = first };
    }
    fn drop(d: *Doc, s: State) void {
        d.buf.release(s.root);
        d.gpa.free(s.sels);
    }
    fn clearHistory(d: *Doc, list: *std.ArrayList(State)) void {
        for (list.items) |s| d.drop(s);
        list.clearRetainingCapacity();
    }

    fn begin(d: *Doc, group: Group, first: usize) !void {
        if (group == .none or group != d.group or d.undos.items.len == 0) {
            const s = try d.snapshot(first);
            errdefer d.drop(s);
            try d.undos.append(d.gpa, s);
            if (d.undos.items.len > 10_000) d.drop(d.undos.orderedRemove(0));
            // Replacing a million words makes a new tree of pieces each time.
            while (d.buf.live > text.most_nodes and d.undos.items.len > 1) d.drop(d.undos.orderedRemove(0));
        }
        const last = &d.undos.items[d.undos.items.len - 1];
        last.first = @min(last.first, first);
        d.clearHistory(&d.redos);
        d.group = group;
        d.last_id += 1;
        d.id = d.last_id;
    }

    fn swapState(d: *Doc, from: *std.ArrayList(State), to: *std.ArrayList(State)) !bool {
        if (from.items.len == 0) return false;
        const s = from.items[from.items.len - 1];
        const cur = try d.snapshot(s.first);
        errdefer d.drop(cur);
        try to.append(d.gpa, cur);
        from.items.len -= 1;
        const old = try d.tail(s.first);
        defer if (old) |o| d.gpa.free(o);
        d.buf.release(d.buf.root);
        d.buf.root = s.root;
        d.refold(s.first, old);
        d.sels.clearRetainingCapacity();
        try d.sels.appendSlice(d.gpa, s.sels);
        d.gpa.free(s.sels);
        d.primary = s.primary;
        d.id = s.id;
        d.group = .none;
        // These cannot be followed back in time.
        d.stops.clearRetainingCapacity();
        d.hints.clearRetainingCapacity();
        for (d.diags.items) |*x| {
            x.lo = @min(x.lo, d.buf.len());
            x.hi = @min(x.hi, d.buf.len());
        }
        d.changedFrom(s.first);
        d.reveal = .yes;
        return true;
    }
    /// The text from `first` on, if folds need to be moved.
    fn tail(d: *const Doc, first: usize) !?[]u8 {
        const n = d.buf.len() -| first;
        if (d.folds.items.len == 0 and d.seats.items.len == 0 or n > 8 << 20) return null;
        const out = try d.gpa.alloc(u8, n);
        _ = d.buf.read(first, out);
        return out;
    }
    /// Move the folds as if the change from `old` had been typed.
    fn refold(d: *Doc, first: usize, old: ?[]const u8) void {
        if (d.folds.items.len == 0 and d.seats.items.len == 0) return;
        const was = old orelse return d.unfoldAll();
        const len = d.buf.len() -| first;
        var tmp: [4096]u8 = undefined;
        var same: usize = 0;
        const most = @min(was.len, len);
        outer: while (same < most) {
            const n = @min(tmp.len, most - same);
            const s = d.buf.read(first + len - same - n, tmp[0..n]);
            for (0..n) |i| if (s[n - 1 - i] != was[was.len - 1 - same - i]) {
                same += i;
                break :outer;
            };
            same += n;
        }
        const now = d.gpa.alloc(u8, len - same) catch return d.unfoldAll();
        defer d.gpa.free(now);
        const e = [_]Edit{.{ .lo = first, .hi = first + was.len - same, .text = now }};
        rows.follow(&d.folds, &e);
        d.followSeats(&e);
    }
    fn unfoldAll(d: *Doc) void {
        d.folds.clearRetainingCapacity();
        for (d.seats.items) |*x| x.folds.clearRetainingCapacity();
    }
    pub fn undo(d: *Doc) !bool {
        return d.swapState(&d.undos, &d.redos);
    }
    pub fn redo(d: *Doc) !bool {
        return d.swapState(&d.redos, &d.undos);
    }

    // ---- editing -----------------------------------------------------------

    /// Apply sorted, separate edits as one undo step. With `carets`, edit `i`
    /// belongs to selection `i` and leaves its cursor behind; otherwise the
    /// selections move along with the text around them.
    fn apply(d: *Doc, group: Group, edits: []const Edit, carets: bool) !void {
        if (edits.len == 0) return;
        try d.begin(group, edits[0].lo);
        var i = edits.len;
        while (i > 0) {
            i -= 1;
            d.buf.delete(edits[i].lo, edits[i].hi);
            d.buf.insert(edits[i].lo, edits[i].text);
        }
        if (carets) {
            var shift: isize = 0;
            for (edits, d.sels.items) |e, *s| {
                s.* = .at(moved(e.lo, shift) + (e.caret orelse e.text.len));
                shift += diff(e);
            }
        } else for (d.sels.items) |*s| {
            s.* = .{ .anchor = follow(edits, s.anchor), .head = follow(edits, s.head) };
        }
        for (d.stops.items, 0..) |*s, at| {
            // Typing at the current place makes it longer.
            const lo = if (at == d.stop and edits[0].lo >= s.lo()) s.lo() else follow(edits, s.lo());
            // Worked out first: writing one end would change what the other reads.
            const hi = @max(follow(edits, s.hi()), lo);
            s.* = .{ .anchor = lo, .head = hi };
        }
        // What the server said stays with its text until it says more.
        for (d.hints.items) |*h| h.pos = follow(edits, h.pos);
        rows.follow(&d.folds, edits);
        d.followSeats(edits);
        for (d.diags.items) |*x| {
            x.lo = follow(edits, x.lo);
            x.hi = @max(follow(edits, x.hi), x.lo);
        }
        d.changedIn(edits[0].lo, follow(edits, edits[edits.len - 1].hi));
        d.normalize();
        d.reveal = .yes;
    }

    /// Apply sorted, separate edits as one undo step; the cursor stays with
    /// its text.
    pub fn change(d: *Doc, edits: []const Edit) !void {
        const reveal = d.reveal;
        try d.apply(.none, edits, false);
        d.reveal = reveal;
    }
    /// Put the only cursor's new text in place of `e`.
    /// `extra` edits elsewhere, such as an import, belong to the same step.
    pub fn complete(d: *Doc, e: Edit, extra: []const Edit) !void {
        const all = try d.gpa.alloc(Edit, extra.len + 1);
        defer d.gpa.free(all);
        var n: usize = 0;
        for (extra) |x| if (x.hi <= e.lo and (n == 0 or x.lo >= all[n - 1].hi)) {
            all[n] = x;
            n += 1;
        };
        var shift: isize = 0;
        for (all[0..n]) |x| shift += diff(x);
        all[n] = e;
        n += 1;
        for (extra) |x| if (x.hi > e.lo and x.lo >= all[n - 1].hi) {
            all[n] = x;
            n += 1;
        };
        d.select(.at(e.hi));
        try d.apply(.none, all[0..n], false);
        d.select(.at(moved(e.lo, shift) + (e.caret orelse e.text.len)));
    }

    /// Go to the next place to fill in, or the one before.
    pub fn nextStop(d: *Doc, back: bool) bool {
        const n = d.stops.items.len;
        if (n == 0) return false;
        const here = d.stops.items[d.stop];
        const head = d.main().head;
        if (d.sels.items.len != 1 or head < here.lo() or head > here.hi()) {
            d.stops.clearRetainingCapacity();
            return false;
        }
        if (back) d.stop -|= 1 else d.stop += 1;
        if (d.stop >= n) {
            d.stops.clearRetainingCapacity();
            return false;
        }
        d.select(d.stops.items[d.stop]);
        if (d.stop + 1 == n) d.stops.clearRetainingCapacity();
        return true;
    }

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

    fn diff(e: Edit) isize {
        return @as(isize, @intCast(e.text.len)) - @as(isize, @intCast(e.hi - e.lo));
    }
    fn moved(p: usize, by: isize) usize {
        return @intCast(@as(isize, @intCast(p)) + by);
    }
    fn follow(edits: []const Edit, p: usize) usize {
        var shift: isize = 0;
        for (edits) |e| {
            if (p < e.lo) break;
            if (p < e.hi) return moved(e.lo, shift) + @min(p - e.lo, e.text.len);
            shift += diff(e);
        }
        return moved(p, shift);
    }

    /// Sort selections and merge the ones that touch.
    pub fn normalize(d: *Doc) void {
        const s = d.sels.items;
        if (s.len < 2) {
            d.primary = 0;
            return;
        }
        const head = s[@min(d.primary, s.len - 1)].head;
        std.mem.sort(Sel, s, {}, struct {
            fn less(_: void, a: Sel, b: Sel) bool {
                return a.lo() < b.lo();
            }
        }.less);
        var n: usize = 0;
        for (s[1..]) |x| {
            const last = &s[n];
            if (x.lo() < last.hi() or (x.lo() == last.hi() and (x.empty() or last.empty()))) {
                const lo = last.lo();
                const hi = @max(last.hi(), x.hi());
                const back = last.head < last.anchor or x.head < x.anchor;
                last.* = if (back) .{ .anchor = hi, .head = lo } else .{ .anchor = lo, .head = hi };
            } else {
                n += 1;
                s[n] = x;
            }
        }
        d.sels.items.len = n + 1;
        d.primary = 0;
        for (d.sels.items, 0..) |x, i| if (x.lo() <= head and head <= x.hi()) {
            d.primary = i;
        };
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

    /// Replace every selection; `parts` has one text for all, or one each.
    pub fn insert(d: *Doc, group: Group, parts: []const []const u8) !void {
        const edits = try d.gpa.alloc(Edit, d.sels.items.len);
        defer d.gpa.free(edits);
        for (edits, d.sels.items, 0..) |*e, s, i| e.* = .{ .lo = s.lo(), .hi = s.hi(), .text = if (parts.len == edits.len) parts[i] else parts[0] };
        try d.apply(group, edits, true);
    }

    fn closer(d: *const Doc, c: u8) ?u8 {
        if (prefs.close_brackets) switch (c) {
            '(' => return ')',
            '[' => return ']',
            '{' => return '}',
            else => {},
        };
        if (!prefs.close_quotes or (c != '"' and c != '\'' and c != '`')) return null;
        if (c == '\'' and std.mem.eql(u8, d.lang.name, "Rust")) return null; // lifetimes
        const known = std.mem.findScalar(u8, d.lang.quotes, c) != null or for (d.lang.multi) |m| {
            if (m.len == 1 and m[0] == c) break true;
        } else false;
        return if (known) c else null;
    }

    /// Brackets and quotes in pairs. False when `c` is just a character here.
    fn paired(d: *Doc, c: u8) !bool {
        const sels = d.sels.items;
        const quote = c == '"' or c == '\'' or c == '`';
        const ends = (prefs.close_brackets and (c == ')' or c == ']' or c == '}')) or (quote and d.closer(c) != null);
        if (ends) {
            // Typing what is already there steps over it.
            const over = for (sels) |s| {
                if (!s.empty() or d.buf.byte(s.head) != c) break false;
            } else true;
            if (over) {
                for (sels) |*s| s.* = .at(s.head + 1);
                d.normalize();
                d.reveal = .yes;
                return true;
            }
        }
        const close = d.closer(c) orelse return false;
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const wrap = for (sels) |s| {
            if (s.empty()) break false;
        } else true;
        if (wrap) {
            const edits = try a.alloc(Edit, sels.len * 2);
            for (sels, 0..) |s, i| {
                edits[2 * i] = .{ .lo = s.lo(), .hi = s.lo(), .text = &.{c} };
                edits[2 * i + 1] = .{ .lo = s.hi(), .hi = s.hi(), .text = &.{close} };
            }
            try d.apply(.none, edits, false);
            // The end moved past the closing one; keep the same text selected.
            for (d.sels.items) |*s| if (s.head > s.anchor) {
                s.head -= 1;
            } else {
                s.anchor -= 1;
            };
            return true;
        }
        for (sels) |s| {
            if (!s.empty()) return false;
            const after = d.buf.byte(s.head) orelse ' ';
            if (std.mem.findScalar(u8, " \t\r\n)]},;:.", after) == null) return false;
            const before = if (s.head > 0) d.buf.byte(s.head - 1).? else ' ';
            if (quote and (std.ascii.isAlphanumeric(before) or before == '_' or before == c or before == '\\' or before >= 0x80)) return false;
        }
        const edits = try a.alloc(Edit, sels.len);
        for (edits, sels) |*e, s| e.* = .{ .lo = s.head, .hi = s.head, .text = &.{ c, close }, .caret = 1 };
        try d.apply(.typing, edits, true);
        return true;
    }

    pub fn typed(d: *Doc, s: []const u8) !void {
        if (s.len == 1 and try d.paired(s[0])) return;
        if (s.len == 1 and std.mem.findScalar(u8, "})]", s[0]) != null) {
            // On an otherwise blank line a closing bracket steps back out.
            const edits = try d.gpa.alloc(Edit, d.sels.items.len);
            defer d.gpa.free(edits);
            for (edits, d.sels.items, 0..) |*e, x, i| {
                e.* = .{ .lo = x.lo(), .hi = x.hi(), .text = s };
                const start = d.buf.lineStart(d.buf.lineOf(e.lo));
                if (e.lo > start and e.lo - start < 512 and d.leading(start, e.lo) == e.lo) e.lo -= d.unitBefore(start, e.lo);
                if (i > 0) e.lo = @max(e.lo, edits[i - 1].hi);
            }
            return d.apply(.typing, edits, true);
        }
        if (s[0] == ' ' and d.group == .typing) d.group = .none; // undo word by word
        try d.insert(.typing, &.{s});
    }

    /// End of the blanks that begin a line.
    fn leading(d: *const Doc, start: usize, limit: usize) usize {
        var p = start;
        while (p < limit) : (p += 1) {
            const c = d.buf.byte(p) orelse break;
            if (c != ' ' and c != '\t') break;
        }
        return p;
    }

    /// Bytes of one indentation step that end at `pos`.
    fn unitBefore(d: *const Doc, start: usize, pos: usize) usize {
        if (pos == start) return 0;
        if (d.buf.byte(pos - 1) == '\t') return 1;
        const n = (pos - start - 1) % d.indent + 1;
        for (0..n) |i| if (d.buf.byte(pos - 1 - i) != ' ') return i;
        return n;
    }

    fn unit(d: *const Doc) []const u8 {
        const blanks: [8]u8 = @splat(' ');
        return if (d.tabs) "\t" else (&struct {
            const s = blanks;
        }.s)[0..@min(d.indent, 8)];
    }

    pub fn newline(d: *Doc) !void {
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const edits = try a.alloc(Edit, d.sels.items.len);
        const eol: []const u8 = if (d.crlf) "\r\n" else "\n";
        if (!prefs.auto_indent) return d.insert(.none, &.{eol});
        for (edits, d.sels.items) |*e, s| {
            const start = d.buf.lineStart(d.buf.lineOf(s.lo()));
            const lead = try a.alloc(u8, d.leading(start, @min(s.lo(), start + 1024)) - start);
            _ = d.buf.read(start, lead);
            var p = s.lo();
            while (p > start and p + 256 > s.lo() and d.buf.byte(p - 1) == ' ') p -= 1;
            const opener = if (p > start) d.buf.byte(p - 1).? else 0;
            const deeper = opener != 0 and std.mem.findScalar(u8, d.lang.indent_after, opener) != null;
            const first = try std.mem.concat(a, u8, &.{ eol, lead, if (deeper) d.unit() else "" });
            e.* = .{ .lo = s.lo(), .hi = s.hi(), .text = first };
            const after = d.buf.byte(s.hi()) orelse 0;
            if (deeper and (after == '}' or after == ')' or after == ']')) {
                e.text = try std.mem.concat(a, u8, &.{ first, eol, lead });
                e.caret = first.len;
            }
        }
        try d.apply(.none, edits, true);
    }

    /// Delete selections, or what `motion` would pass over.
    pub fn erase(d: *Doc, motion: Motion) !void {
        const edits = try d.gpa.alloc(Edit, d.sels.items.len);
        defer d.gpa.free(edits);
        var any = false;
        var end: usize = 0;
        for (edits, d.sels.items) |*e, s| {
            var lo = s.lo();
            var hi = s.hi();
            if (s.empty()) {
                const start = d.buf.lineStart(d.buf.lineOf(lo));
                if (motion == .left and lo - start < 512 and d.leading(start, lo) == lo and lo > start) {
                    lo -= d.unitBefore(start, lo);
                } else {
                    const to = d.target(s, motion, 0).head;
                    // An empty pair goes as a whole.
                    if (motion == .left and to + 1 == lo) if (d.closer(d.buf.byte(to).?)) |c| if (d.buf.byte(hi) == c) {
                        hi += 1;
                    };
                    lo = @min(lo, to);
                    hi = @max(hi, to);
                }
            }
            lo = @max(lo, end);
            hi = @max(hi, lo);
            end = hi;
            any = any or hi > lo;
            e.* = .{ .lo = lo, .hi = hi };
        }
        if (!any) return;
        try d.apply(switch (motion) {
            .left => .backspace,
            .right => .delete,
            else => .none,
        }, edits, true);
    }

    const Span = struct { first: usize, last: usize };

    /// Runs of lines touched by the selections.
    fn spans(d: *const Doc, a: Allocator) ![]Span {
        var out: std.ArrayList(Span) = .empty;
        var total: usize = 0;
        for (d.sels.items) |s| {
            const first = d.buf.lineOf(s.lo());
            var last = d.buf.lineOf(s.hi());
            if (last > first and d.buf.lineStart(last) == s.hi()) last -= 1;
            if (!d.buf.settled(last)) return error.StillCounting;
            total += last - first + 1;
            if (total > line_limit) return error.TooManyLines;
            if (out.items.len > 0 and first <= out.items[out.items.len - 1].last + 1) {
                const p = &out.items[out.items.len - 1];
                p.last = @max(p.last, last);
            } else try out.append(a, .{ .first = first, .last = last });
        }
        return out.items;
    }

    pub fn tab(d: *Doc, back: bool) !void {
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var edits: std.ArrayList(Edit) = .empty;
        const multi = for (d.sels.items) |s| {
            if (d.buf.lineOf(s.lo()) != d.buf.lineOf(s.hi())) break true;
        } else false;
        if (!back and !multi) {
            for (d.sels.items) |s| {
                const u = d.unit();
                try edits.append(a, .{ .lo = s.lo(), .hi = s.hi(), .text = if (d.tabs) u else u[0..@max(u.len - @min(d.colOf(s.lo()) % d.indent, u.len - 1), 1)] });
            }
            return d.apply(.none, edits.items, true);
        }
        for (try d.spans(a)) |sp| for (sp.first..sp.last + 1) |l| {
            const start = d.buf.lineStart(l);
            const end = d.lineEnd(l);
            if (!back) {
                if (end > start) try edits.append(a, .{ .lo = start, .hi = start, .text = d.unit() });
                continue;
            }
            var p = start;
            while (p < end and p - start < d.indent) : (p += 1) {
                const c = d.buf.byte(p).?;
                if (c == '\t') {
                    p += 1;
                    break;
                }
                if (c != ' ') break;
            }
            if (p > start) try edits.append(a, .{ .lo = start, .hi = p });
        };
        try d.apply(.none, edits.items, false);
    }

    pub fn toggleComment(d: *Doc) !void {
        // In a file with several languages, the one that is here.
        const lang = syntax.around(d.lang, d.stateAt(d.buf.lineOf(d.main().lo())));
        const block = lang.line.len == 0;
        const mark = if (!block) lang.line[0] else if (lang.open.len > 0) lang.open else return error.NoComments;
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const list = try d.spans(a);
        var column: usize = std.math.maxInt(usize);
        var all = true;
        var tmp: [1024]u8 = undefined;
        for (list) |sp| for (sp.first..sp.last + 1) |l| {
            const s = d.lineHead(l, &tmp);
            const n = std.mem.findNone(u8, s, " \t") orelse continue;
            column = @min(column, n);
            if (!std.mem.startsWith(u8, s[n..], mark)) all = false;
        };
        if (column == std.math.maxInt(usize)) return;
        var edits: std.ArrayList(Edit) = .empty;
        const opening = try std.mem.concat(a, u8, &.{ mark, " " });
        const closing = try std.mem.concat(a, u8, &.{ " ", lang.close });
        for (list) |sp| for (sp.first..sp.last + 1) |l| {
            const s = d.lineHead(l, &tmp);
            const n = std.mem.findNone(u8, s, " \t") orelse continue;
            const start = d.buf.lineStart(l);
            const end = d.lineEnd(l);
            if (!all) {
                try edits.append(a, .{ .lo = start + column, .hi = start + column, .text = opening });
                if (block) try edits.append(a, .{ .lo = end, .hi = end, .text = closing });
                continue;
            }
            const space = @intFromBool(n + mark.len < s.len and s[n + mark.len] == ' ');
            try edits.append(a, .{ .lo = start + n, .hi = start + n + mark.len + space });
            if (block and s.len < tmp.len and std.mem.endsWith(u8, s, lang.close)) {
                const cut = if (std.mem.endsWith(u8, s, closing) and s.len >= n + mark.len + space + closing.len) closing.len else lang.close.len;
                if (s.len >= n + mark.len + space + cut) try edits.append(a, .{ .lo = end - cut, .hi = end });
            }
        };
        try d.apply(.none, edits.items, false);
    }

    pub fn moveLines(d: *Doc, down: bool) !void {
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const list = try d.spans(a);
        const sp: Span = .{ .first = list[0].first, .last = list[list.len - 1].last };
        if (list.len > 1) return error.OneBlockAtATime;
        if (if (down) sp.last + 1 >= d.buf.lineCount() else sp.first == 0) return;
        // Carry the neighbouring line over to the other side.
        const other = if (down) sp.last + 1 else sp.first - 1;
        const lo = d.buf.lineStart(other);
        const hi = d.lineEnd(other);
        if (hi - lo > 1 << 20) return error.LineTooLong;
        const line = try a.alloc(u8, hi - lo);
        _ = d.buf.read(lo, line);
        const eol: []const u8 = if (d.crlf) "\r\n" else "\n";
        const start = d.buf.lineStart(sp.first);
        const end = d.lineEnd(sp.last);
        const keep = try d.gpa.dupe(Sel, d.sels.items);
        defer d.gpa.free(keep);
        const shift: isize = if (down) @intCast(line.len + eol.len) else -@as(isize, @intCast(start - lo));
        const edits: [2]Edit = if (down) .{
            .{ .lo = start, .hi = start, .text = try std.mem.concat(a, u8, &.{ line, eol }) },
            .{ .lo = end, .hi = hi },
        } else .{
            .{ .lo = lo, .hi = start },
            .{ .lo = end, .hi = end, .text = try std.mem.concat(a, u8, &.{ eol, line }) },
        };
        try d.apply(.none, &edits, false);
        for (d.sels.items, keep[0..d.sels.items.len]) |*s, k| s.* = .{
            .anchor = @min(moved(k.anchor, shift), d.buf.len()),
            .head = @min(moved(k.head, shift), d.buf.len()),
        };
    }

    /// Copy the lines of each selection, and go on in the copy above or below.
    pub fn duplicate(d: *Doc, up: bool) !void {
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var edits: std.ArrayList(Edit) = .empty;
        const eol: []const u8 = if (d.crlf) "\r\n" else "\n";
        for (try d.spans(a)) |sp| {
            const lo = d.buf.lineStart(sp.first);
            const hi = d.lineEnd(sp.last);
            if (hi - lo > 64 << 20) return error.TooManyLines;
            const s = try a.alloc(u8, hi - lo);
            _ = d.buf.read(lo, s);
            // Above, so the cursor ends up in the lower copy.
            try edits.append(a, .{ .lo = lo, .hi = lo, .text = try std.mem.concat(a, u8, &.{ s, eol }) });
        }
        const old = try a.dupe(Sel, d.sels.items);
        const first = d.primary;
        try d.apply(.none, edits.items, false);
        if (!up) return;
        // The copies are the same, so only the selections differ.
        for (d.sels.items, old) |*x, o| {
            // Copies of lines further up move it; its own one does not.
            var by: usize = 0;
            var own: usize = 0;
            for (edits.items) |e| if (e.lo <= o.lo()) {
                by += own;
                own = e.text.len;
            };
            x.* = .{ .anchor = o.anchor + by, .head = o.head + by };
        }
        d.primary = first;
    }

    /// Start a new line below or above the one with the cursor.
    pub fn openLine(d: *Doc, above: bool) !void {
        for (d.sels.items) |*x| {
            const n = d.buf.lineOf(x.head);
            const start = d.buf.lineStart(n);
            const end = d.lineEnd(n);
            x.* = .at(if (above) d.leading(start, end) else end);
        }
        d.normalize();
        if (!above) return d.newline();
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const edits = try a.alloc(Edit, d.sels.items.len);
        for (edits, d.sels.items) |*e, x| {
            const start = d.buf.lineStart(d.buf.lineOf(x.head));
            const lead = try a.alloc(u8, x.head - start);
            _ = d.buf.read(start, lead);
            // The text moves down behind a copy of its own indentation.
            e.* = .{ .lo = x.head, .hi = x.head, .text = try std.mem.concat(a, u8, &.{ if (d.crlf) "\r\n" else "\n", lead }), .caret = 0 };
        }
        try d.apply(.none, edits, true);
    }

    /// Go to the bracket that belongs to the one at the cursor, or to the next.
    pub fn toBracket(d: *Doc) void {
        const head = d.main().head;
        if (d.brackets()) |pair| {
            const at = if (isBracket(d.buf.byte(head))) head else head - 1;
            return d.select(.at(if (pair[0] == at) pair[1] else pair[0]));
        }
        var tmp: [4096]u8 = undefined;
        for (d.buf.read(head, &tmp), head..) |c, i| if (isBracket(c)) return d.select(.at(i));
    }

    /// Select what is around the selection: the word, what is in brackets,
    /// the brackets too, the line, everything.
    pub fn grow(d: *Doc) !void {
        const now = d.main();
        const lo = now.lo();
        const hi = now.hi();
        var best: Sel = .{ .anchor = 0, .head = d.buf.len() };
        const try_ = struct {
            fn f(b: *Sel, l: usize, h: usize, x: usize, y: usize) void {
                if (x <= l and y >= h and y - x > h - l and y - x < b.hi() - b.lo()) b.* = .{ .anchor = x, .head = y };
            }
        }.f;
        const word = d.wordAt(lo);
        if (d.buf.byte(word.lo())) |c| if (std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80) try_(&best, lo, hi, word.lo(), word.hi());
        const first = d.buf.lineOf(lo);
        const last = d.buf.lineOf(hi);
        const start = d.buf.lineStart(first);
        const end = d.lineEnd(last);
        try_(&best, lo, hi, d.leading(start, end), end);
        try_(&best, lo, hi, start, d.buf.after(last) orelse end);
        if (d.around(lo, hi)) |p| {
            try_(&best, lo, hi, p[0] + 1, p[1]);
            try_(&best, lo, hi, p[0], p[1] + 1);
        }
        if (best.hi() - best.lo() == hi - lo) return;
        if (d.grown.items.len == 0 or d.grown_to.lo() != lo or d.grown_to.hi() != hi or d.grown_of != d.version) d.grown.clearRetainingCapacity();
        try d.grown.append(d.gpa, now);
        d.grown_to = best;
        d.grown_of = d.version;
        d.select(best);
    }
    /// Take back one step of `grow`.
    pub fn shrink(d: *Doc) void {
        const now = d.main();
        if (d.grown_of != d.version or d.grown_to.lo() != now.lo() or d.grown_to.hi() != now.hi()) return;
        d.grown_to = d.grown.pop() orelse return;
        d.select(d.grown_to);
    }
    /// The nearest brackets around [lo, hi).
    fn around(d: *const Doc, lo: usize, hi: usize) ?[2]usize {
        var tmp: [32 * 1024]u8 = undefined;
        const from = lo -| tmp.len;
        const before = d.buf.read(from, tmp[0 .. lo - from]);
        var i = before.len;
        var depth: usize = 0;
        const left = while (i > 0) {
            i -= 1;
            switch (before[i]) {
                ')', ']', '}' => depth += 1,
                '(', '[', '{' => if (depth == 0) break from + i else {
                    depth -= 1;
                },
                else => {},
            }
        } else return null;
        depth = 0;
        for (d.buf.read(hi, &tmp), hi..) |c, p| switch (c) {
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => if (depth == 0) return .{ left, p } else {
                depth -= 1;
            },
            else => {},
        };
        return null;
    }

    pub fn deleteLines(d: *Doc) !void {
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var edits: std.ArrayList(Edit) = .empty;
        for (try d.spans(a)) |sp| {
            var lo = d.buf.lineStart(sp.first);
            const next_line = d.buf.after(sp.last);
            const hi = next_line orelse d.buf.len();
            if (next_line == null and sp.first > 0) lo = d.lineEnd(sp.first - 1);
            try edits.append(a, .{ .lo = @max(lo, if (edits.items.len > 0) edits.items[edits.items.len - 1].hi else 0), .hi = hi });
        }
        try d.apply(.none, edits.items, false);
    }

    /// Replace all `matches` (sorted offsets of `size` bytes) in one step.
    pub fn replaceAll(d: *Doc, matches: []const usize, size: usize, with: []const u8) !void {
        return d.replaceEach(matches, &.{}, size, &.{with});
    }
    pub fn replaceEach(d: *Doc, matches: []const usize, sizes: []const u32, size: usize, with: []const []const u8) !void {
        if (matches.len == 0) return;
        const shifts = try d.gpa.alloc(isize, matches.len + 1);
        defer d.gpa.free(shifts);
        const m: Swaps = .{ .at = matches, .sizes = sizes, .size = size, .with = with, .shifts = shifts };
        shifts[0] = 0;
        for (0..matches.len) |i| shifts[i + 1] = shifts[i] + @as(isize, @intCast(m.new(i))) - @as(isize, @intCast(m.old(i)));
        try d.begin(.none, matches[0]);
        try d.buf.replaceEach(matches, sizes, size, with);
        m.sels(d.sels.items);
        for (d.sels.items) |*s| s.anchor = s.head;
        m.sels(d.stops.items);
        m.folds(&d.folds);
        for (d.hints.items) |*h| h.pos = m.follow(h.pos);
        for (d.diags.items) |*x| {
            x.lo = m.follow(x.lo);
            x.hi = @max(m.follow(x.hi), x.lo);
        }
        for (d.seats.items) |*x| {
            m.sels(x.sels.items);
            m.folds(&x.folds);
            x.at = m.follow(x.at);
        }
        d.changedFrom(matches[0]);
        d.normalize();
    }
    /// Many replacements at once, and where they leave everything else.
    const Swaps = struct {
        at: []const usize,
        sizes: []const u32,
        size: usize,
        with: []const []const u8,
        /// How far the text moved after so many of them.
        shifts: []isize,

        fn old(m: Swaps, i: usize) usize {
            return if (m.sizes.len > 0) m.sizes[i] else m.size;
        }
        fn new(m: Swaps, i: usize) usize {
            return m.with[if (m.with.len == 1) 0 else i].len;
        }
        fn follow(m: Swaps, p: usize) usize {
            const n = std.sort.upperBound(usize, m.at, p, struct {
                fn order(x: usize, y: usize) std.math.Order {
                    return std.math.order(x, y);
                }
            }.order);
            if (n == 0) return p;
            const lo = m.at[n - 1];
            if (p < lo + m.old(n - 1)) return moved(lo, m.shifts[n - 1]) + @min(p - lo, m.new(n - 1));
            return moved(p, m.shifts[n]);
        }
        fn sels(m: Swaps, list: []Sel) void {
            for (list) |*s| {
                const to: Sel = .{ .anchor = m.follow(s.anchor), .head = m.follow(s.head) };
                s.* = to;
            }
        }
        fn folds(m: Swaps, list: *std.ArrayList(rows.Fold)) void {
            var n: usize = 0;
            for (list.items) |f| {
                const to: rows.Fold = .{ .lo = m.follow(f.lo), .hi = m.follow(f.hi) };
                if (to.hi <= to.lo) continue;
                list.items[n] = to;
                n += 1;
            }
            list.items.len = n;
        }
    };

    // ---- moving around -----------------------------------------------------

    fn class(c: u8) u2 {
        return switch (c) {
            ' ', '\t' => 0,
            '\r', '\n' => 1,
            'a'...'z', 'A'...'Z', '0'...'9', '_', 0x80...0xff => 2,
            else => 3,
        };
    }

    fn wordRight(d: *const Doc, from: usize) usize {
        var p = from;
        var c = class(d.buf.byte(p) orelse return p);
        if (c == 1) return d.next(p);
        while (c == 0) {
            p += 1;
            c = class(d.buf.byte(p) orelse return p);
        }
        while (p < from + 100_000 and class(d.buf.byte(p) orelse return p) == c and c != 1) p += 1;
        return p;
    }
    fn wordLeft(d: *const Doc, from: usize) usize {
        if (from == 0) return 0;
        var p = from;
        if (class(d.buf.byte(p - 1).?) == 1) return d.prev(p);
        while (p > 0 and class(d.buf.byte(p - 1).?) == 0) p -= 1;
        if (p == 0) return 0;
        const c = class(d.buf.byte(p - 1).?);
        while (p > 0 and p + 100_000 > from and c != 1 and class(d.buf.byte(p - 1).?) == c) p -= 1;
        return p;
    }

    pub fn wordAt(d: *const Doc, pos: usize) Sel {
        var lo = pos;
        var hi = pos;
        const c = class(d.buf.byte(pos) orelse if (pos > 0) d.buf.byte(pos - 1).? else return .at(pos));
        const k = if (c != 2 and pos > 0 and class(d.buf.byte(pos - 1).?) == 2) 2 else c;
        if (k == 1) return .at(pos);
        while (hi < pos + 100_000 and class(d.buf.byte(hi) orelse '\n') == k) hi += 1;
        while (lo > 0 and lo + 100_000 > pos and class(d.buf.byte(lo - 1).?) == k) lo -= 1;
        return .{ .anchor = lo, .head = hi };
    }

    /// Where a selection's head goes; `page` is in lines.
    fn target(d: *const Doc, s: Sel, m: Motion, page: usize) Sel {
        const p = s.head;
        const line = d.buf.lineOf(p);
        if (!d.buf.settled(line)) switch (m) {
            // Which line this is will be known soon.
            .end => return .at(d.search(p, p + (1 << 20), "\n", false) orelse p),
            .home, .up, .down, .page_up, .page_down => return s,
            else => {},
        };
        switch (m) {
            .left => return .at(rows.skip(d, d.prev(p), false)),
            .right => return .at(rows.skip(d, d.next(p), true)),
            .word_left => return .at(rows.skip(d, d.wordLeft(p), false)),
            .word_right => return .at(rows.skip(d, d.wordRight(p), true)),
            .home => {
                const start = d.buf.lineStart(line);
                const first = d.leading(start, @min(d.lineEnd(line), start + 4096));
                return .at(if (p == first) start else first);
            },
            .end => return .at(d.lineEnd(line)),
            .start => return .at(0),
            .finish => return .at(if (d.buf.indexing()) d.buf.lineStart(d.buf.lineCount() - 1) else d.buf.len()),
            .up, .down, .page_up, .page_down => {
                const n = if (m == .up or m == .down) 1 else page;
                if (!rows.plain(d)) {
                    const up = m == .up or m == .page_up;
                    const at = rows.find(d, p);
                    const goal = s.goal orelse rows.colOn(d, at, p);
                    const from: rows.Row = .{ .head = at.head, .y = at.y };
                    const to = rows.step(d, from, n, up);
                    const q = if (std.meta.eql(from, to)) (if (up) 0 else d.buf.len()) else rows.posOn(d, to, @intCast(goal));
                    return .{ .anchor = q, .head = q, .goal = goal };
                }
                const goal = s.goal orelse d.colOf(p);
                const last = d.buf.lineCount() - 1;
                if (m == .up or m == .page_up) {
                    if (line == 0) return .{ .anchor = 0, .head = 0, .goal = goal };
                    const q = d.posAt(line -| n, goal);
                    return .{ .anchor = q, .head = q, .goal = goal };
                }
                const q = if (line >= last) d.lineEnd(last) else d.posAt(@min(line + n, last), goal);
                return .{ .anchor = q, .head = q, .goal = goal };
            },
        }
    }

    pub fn move(d: *Doc, m: Motion, extend: bool, page: usize) void {
        for (d.sels.items) |*s| {
            if (!extend and !s.empty() and (m == .left or m == .right)) {
                s.* = .at(if (m == .left) s.lo() else s.hi());
                continue;
            }
            const t = d.target(s.*, m, page);
            s.* = .{ .anchor = if (extend) s.anchor else t.head, .head = t.head, .goal = t.goal };
        }
        d.normalize();
        d.group = .none;
        d.reveal = .yes;
    }

    pub fn addAbove(d: *Doc, below: bool) !void {
        const s = d.sels.items[if (below) d.sels.items.len - 1 else 0];
        const t = d.target(s, if (below) .down else .up, 0);
        if (!std.meta.eql(rows.rowOf(d, t.head), rows.rowOf(d, s.head))) try d.add(t);
        d.reveal = .yes;
    }

    /// Select the word under the cursor, then further occurrences one by one.
    pub fn addNext(d: *Doc, all: bool) !bool {
        if (d.main().empty()) {
            const w = d.wordAt(d.main().head);
            if (w.empty()) return false;
            d.sels.items[d.primary] = w;
            d.group = .none;
            if (!all) return true;
        }
        var tmp: [1024]u8 = undefined;
        const s = d.main();
        if (s.hi() - s.lo() > tmp.len) return false;
        const needle = d.buf.read(s.lo(), tmp[0 .. s.hi() - s.lo()]);
        if (all) {
            d.select(s);
            var p: usize = 0;
            while (d.search(p, d.buf.len(), needle, false)) |at| {
                p = at + needle.len;
                if (at != s.lo()) try d.sels.append(d.gpa, .{ .anchor = at, .head = p });
                if (d.sels.items.len > 10_000) break;
            }
            d.normalize();
            d.reveal = .no;
            return true;
        }
        // On from the newest one, once around, past those that are selected.
        var p = s.hi();
        var around_once = false;
        while (true) {
            const at = d.search(p, if (around_once) s.lo() else d.buf.len(), needle, false) orelse {
                if (around_once) return false;
                around_once = true;
                p = 0;
                continue;
            };
            p = at + needle.len;
            const taken = for (d.sels.items) |x| {
                if (x.lo() < p and at < x.hi()) break true;
            } else false;
            if (taken) continue;
            try d.add(.{ .anchor = at, .head = p });
            d.reveal = .yes;
            return true;
        }
    }

    /// Look for a match that starts in [from, to), at most 256 MB ahead.
    pub fn search(d: *const Doc, from: usize, to: usize, needle: []const u8, nocase: bool) ?usize {
        var tmp: [64 * 1024]u8 = undefined;
        var p = from;
        const stop = @min(to, from +| (256 << 20));
        while (p < stop) {
            const s = d.buf.read(p, &tmp);
            if (text.find(s, needle, nocase)) |i| return if (p + i < stop) p + i else null;
            if (s.len < tmp.len) return null;
            p += s.len - needle.len + 1;
        }
        return null;
    }

    /// The bracket at or just before the cursor and its partner.
    /// Those in strings and comments only count for each other.
    pub fn brackets(d: *Doc) ?[2]usize {
        const p = d.main().head;
        const at = if (isBracket(d.buf.byte(p))) p else if (p > 0 and isBracket(d.buf.byte(p - 1))) p - 1 else return null;
        const home_line = d.buf.lineOf(at);
        var tmp: [lex_limit]u8 = undefined;
        var kinds: [lex_limit]syntax.Kind = undefined;
        {
            const s = d.lineHead(home_line, &tmp);
            const i = at - d.buf.lineStart(home_line);
            if (i >= s.len or s.len == tmp.len) return d.bracketsIn(null);
            _ = syntax.line(d.lang, d.stateAt(home_line), s, &kinds);
            if (silent(kinds[i])) return d.bracketsIn(home_line);
        }
        const c = d.buf.byte(at).?;
        const k = std.mem.findScalar(u8, "([{)]}", c).?;
        const forward = k < 3;
        const mate = "([{)]}"[(k + 3) % 6];
        var depth: usize = 0;
        var seen: usize = 0;
        var l = home_line;
        while (seen < 64 * 1024) {
            const start = d.buf.lineStart(l);
            const s = d.lineHead(l, &tmp);
            seen += s.len + 1;
            if (std.mem.findAny(u8, s, &.{ c, mate }) != null) {
                _ = syntax.line(d.lang, d.stateAt(l), s, &kinds);
                for (0..s.len) |n| {
                    const i = if (forward) n else s.len - 1 - n;
                    if (if (forward) start + i < at else start + i > at) continue;
                    if (s[i] != c and s[i] != mate or silent(kinds[i])) continue;
                    if (s[i] == c) {
                        depth += 1;
                        continue;
                    }
                    depth -= 1;
                    if (depth == 0) return if (forward) .{ at, start + i } else .{ start + i, at };
                }
            }
            if (forward) l += 1 else if (l == 0) return null else l -= 1;
            if (l >= d.buf.lineCount()) return null;
        }
        return null;
    }
    fn silent(k: syntax.Kind) bool {
        return k == .string or k == .comment or k == .escape;
    }
    /// The same by looking at bytes only, in the whole text or in one line.
    fn bracketsIn(d: *const Doc, only: ?usize) ?[2]usize {
        const min = if (only) |l| d.buf.lineStart(l) else 0;
        const max = if (only) |l| d.lineEnd(l) else d.buf.len();
        const p = d.main().head;
        const at = if (isBracket(d.buf.byte(p))) p else if (p > 0 and isBracket(d.buf.byte(p - 1))) p - 1 else return null;
        const c = d.buf.byte(at).?;
        const k = std.mem.findScalar(u8, "([{)]}", c).?;
        const forward = k < 3;
        const mate = "([{)]}"[(k + 3) % 6];
        var tmp: [32 * 1024]u8 = undefined;
        var depth: usize = 0;
        if (forward) {
            for (d.buf.read(at, tmp[0..@min(tmp.len, max - at)]), at..) |x, i| {
                if (x == c) depth += 1;
                if (x == mate) {
                    depth -= 1;
                    if (depth == 0) return .{ at, i };
                }
            }
            return null;
        }
        const from = @max((at + 1) -| tmp.len, min);
        const s = d.buf.read(from, tmp[0 .. at + 1 - from]);
        var i = s.len;
        while (i > 0) {
            i -= 1;
            if (s[i] == c) depth += 1;
            if (s[i] == mate) {
                depth -= 1;
                if (depth == 0) return .{ from + i, at };
            }
        }
        return null;
    }
    fn isBracket(c: ?u8) bool {
        return std.mem.findScalar(u8, "([{)]}", c orelse return false) != null;
    }

    /// Selected text, one entry per selection; whole lines when empty.
    pub fn copy(d: *const Doc, gpa: Allocator) !struct { text: []u8, lines: bool } {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        const lines = for (d.sels.items) |s| {
            if (!s.empty()) break false;
        } else true;
        var prev_line: ?usize = null;
        for (d.sels.items, 0..) |s, i| {
            var lo = s.lo();
            var hi = s.hi();
            if (lines) {
                const l = d.buf.lineOf(lo);
                if (prev_line == l) continue;
                prev_line = l;
                lo = d.buf.lineStart(l);
                hi = d.lineEnd(l);
            } else if (i > 0) try out.append(gpa, '\n');
            if (out.items.len + (hi - lo) > 256 << 20) return error.TooMuchToCopy;
            _ = d.buf.read(lo, try out.addManyAsSlice(gpa, hi - lo));
            if (lines) try out.append(gpa, '\n');
        }
        return .{ .text = try out.toOwnedSlice(gpa), .lines = lines };
    }

    // ---- background work and saving ----------------------------------------

    /// Take in newly counted lines. True when something changed.
    pub fn tick(d: *Doc) bool {
        if (!d.buf.advance()) return false;
        d.buf.recount(d.buf.root);
        for (d.undos.items) |s| d.buf.recount(s.root);
        for (d.redos.items) |s| d.buf.recount(s.root);
        return true;
    }

    fn stampOf(st: Io.File.Stat) Stamp {
        return .{ .mtime = st.mtime.nanoseconds, .size = st.size, .inode = @intCast(st.inode) };
    }

    /// Compare with the disk. Clean files follow it; returns true if reloaded.
    pub fn checkDisk(d: *Doc) !bool {
        if (d.job != null or d.asleep) return false;
        const path = d.path orelse return false;
        const st = Io.Dir.cwd().statFile(d.io, path, .{}) catch return false;
        const now = stampOf(st);
        if (d.stamp) |s| if (std.meta.eql(s, now)) return false;
        if (d.stamp == null and d.dirty()) {
            d.conflict = true;
            return false;
        }
        if (d.dirty()) {
            d.conflict = true;
            return false;
        }
        const fresh = open(d.gpa, d.io, path) catch return false;
        defer fresh.destroy();
        const line = d.buf.lineOf(d.main().head);
        const col = d.colOf(d.main().head);
        if (d.map == null and fresh.map == null) {
            // As an ordinary edit, so a formatter run can be undone.
            try d.begin(.none, 0);
            d.buf.delete(0, d.buf.len());
            d.buf.insert(0, fresh.data);
        } else {
            d.clearHistory(&d.undos);
            d.clearHistory(&d.redos);
            d.freeText();
            d.buf = fresh.buf;
            d.data = fresh.data;
            d.map = fresh.map;
            fresh.buf = try .init(d.gpa, "", 0);
            fresh.data = "";
            fresh.map = null;
        }
        d.states.clearRetainingCapacity();
        d.hints.clearRetainingCapacity();
        d.diags.clearRetainingCapacity();
        d.version += 1;
        d.saved_id = d.id;
        d.stamp = now;
        d.conflict = false;
        // It can be another kind of file now.
        d.crlf = fresh.crlf;
        if (d.binary != fresh.binary or !std.meta.eql(d.image, fresh.image)) {
            d.binary = fresh.binary;
            d.is_pdf = fresh.is_pdf;
            d.image = fresh.image;
            d.view = d.home();
        }
        const l = @min(line, d.buf.lineCount() - 1);
        const keep = d.top;
        d.unfoldAll();
        d.select(.at(d.posAt(l, col)));
        d.top = @min(keep, d.buf.lineCount() - 1);
        d.reveal = .no;
        return true;
    }

    /// Tidy up before saving: blanks at line ends, and a last line break.
    pub fn tidy(d: *Doc, trim: bool, end: bool) !void {
        if (d.buf.len() > small or d.binary) return;
        var edits: std.ArrayList(Edit) = .empty;
        defer edits.deinit(d.gpa);
        if (trim) for (0..d.buf.lineCount()) |l| {
            const start = d.buf.lineStart(l);
            const stop = d.lineEnd(l);
            var p = stop;
            while (p > start) : (p -= 1) {
                const c = d.buf.byte(p - 1).?;
                if (c != ' ' and c != '\t') break;
            }
            if (p < stop) try edits.append(d.gpa, .{ .lo = p, .hi = stop });
        };
        const keep = d.reveal;
        if (edits.items.len > 0) try d.apply(.none, edits.items, false);
        const n = d.buf.len();
        if (end and n > 0 and d.buf.byte(n - 1) != '\n') {
            const eol: []const u8 = if (d.crlf) "\r\n" else "\n";
            try d.apply(.none, &.{.{ .lo = n, .hi = n, .text = eol }}, false);
            // Cursors at the end stay on their line.
            for (d.sels.items) |*s| s.* = .{ .anchor = @min(s.anchor, n), .head = @min(s.head, n), .goal = s.goal };
        }
        d.reveal = keep;
    }

    /// Start saving. Small files are done on return; collect with `pollSave`.
    pub fn save(d: *Doc) !void {
        if (d.job != null) return error.StillSaving;
        const path = d.path orelse return error.NoPath;
        const j = try d.gpa.create(SaveJob);
        errdefer d.gpa.destroy(j);
        const parts = try d.buf.pieces(d.gpa);
        errdefer d.gpa.free(parts);
        j.* = .{ .gpa = d.gpa, .io = d.io, .path = try d.gpa.dupe(u8, path), .parts = parts, .mapped = d.map != null, .total = d.buf.len(), .id = d.id };
        d.job = j;
        d.group = .none;
        // Even a small file can wait long for the disk.
        j.thread = std.Thread.spawn(.{}, SaveJob.run, .{j}) catch null;
        if (j.thread == null) j.run();
    }

    /// Null while there is nothing to report; otherwise how the save went.
    pub fn pollSave(d: *Doc) ?(anyerror!void) {
        const j = d.job orelse return null;
        if (!j.done.load(.acquire)) return null;
        if (j.thread) |t| t.join();
        d.job = null;
        defer j.free();
        if (j.err) |e| return e;
        d.saved_id = j.id;
        d.conflict = false;
        if (Io.Dir.cwd().statFile(d.io, j.path, .{})) |st| d.stamp = stampOf(st) else |_| {}
    }

    pub fn setPath(d: *Doc, path: []const u8) !void {
        const p = try d.gpa.dupe(u8, path);
        if (d.path) |old| d.gpa.free(old);
        d.path = p;
        d.stamp = null;
        d.lang = syntax.detect(d.name(), "");
        d.states.clearRetainingCapacity();
        d.version += 1;
    }
};

/// Writes a snapshot of the text next to the target and renames it into place,
/// so a crash or a full disk never costs the old file.
const SaveJob = struct {
    gpa: Allocator,
    io: Io,
    path: []u8,
    parts: []const []const u8,
    mapped: bool,
    total: usize,
    id: u64,
    written: std.atomic.Value(usize) = .init(0),
    done: std.atomic.Value(bool) = .init(false),
    err: ?anyerror = null,
    thread: ?std.Thread = null,

    fn free(j: *SaveJob) void {
        j.gpa.free(j.path);
        j.gpa.free(j.parts);
        j.gpa.destroy(j);
    }

    fn run(j: *SaveJob) void {
        j.write() catch |e| {
            j.err = e;
        };
        j.done.store(true, .release);
    }

    fn write(j: *SaveJob) !void {
        const cwd = Io.Dir.cwd();
        // Follow links, so the link stays and its target changes.
        var real_buf: [Io.Dir.max_path_bytes]u8 = undefined;
        const real = if (cwd.realPathFile(j.io, j.path, &real_buf)) |n| real_buf[0..n] else |_| j.path;
        if (std.fs.path.dirname(real)) |dir| try cwd.createDirPath(j.io, dir);
        const old: ?Io.File.Stat = cwd.statFile(j.io, real, .{}) catch |e| switch (e) {
            error.FileNotFound => null,
            else => return e,
        };
        // A rename would break hard links. Never write into our own mapping.
        if (old != null and old.?.nlink > 1 and !j.mapped) return j.writeInPlace(real);
        const tmp = try std.fmt.allocPrint(j.gpa, "{s}.editz-{d}", .{ real, linux.getpid() });
        defer j.gpa.free(tmp);
        const f = cwd.createFile(j.io, tmp, .{ .exclusive = true, .permissions = if (old) |o| o.permissions else .default_file }) catch |e| {
            if (e == error.AccessDenied and old != null and !j.mapped) return j.writeInPlace(real);
            return e;
        };
        errdefer cwd.deleteFile(j.io, tmp) catch {};
        {
            defer f.close(j.io);
            if (old) |o| {
                if (!keepOwner(f, real)) if (!j.mapped) {
                    cwd.deleteFile(j.io, tmp) catch {};
                    return j.writeInPlace(real);
                };
                try f.setPermissions(j.io, o.permissions);
            }
            try j.stream(f);
            try f.sync(j.io);
        }
        try cwd.rename(tmp, cwd, real, j.io);
    }

    fn writeInPlace(j: *SaveJob, path: []const u8) !void {
        const f = try Io.Dir.cwd().openFile(j.io, path, .{ .mode = .write_only });
        defer f.close(j.io);
        try j.stream(f);
        try f.setLength(j.io, j.total);
        try f.sync(j.io);
    }

    fn stream(j: *SaveJob, f: Io.File) !void {
        const buffer = try j.gpa.alloc(u8, 256 * 1024);
        defer j.gpa.free(buffer);
        var w = f.writer(j.io, buffer);
        for (j.parts) |p| {
            var rest = p;
            while (rest.len > 0) {
                const n = @min(rest.len, 8 << 20);
                w.interface.writeAll(rest[0..n]) catch return w.err orelse error.WriteFailed;
                // Do not pile up what has been copied from a mapped file.
                if (j.mapped and n >= 1 << 20) {
                    const from = std.mem.alignForward(usize, @intFromPtr(rest.ptr), std.heap.page_size_min);
                    const end = std.mem.alignBackward(usize, @intFromPtr(rest.ptr) + n, std.heap.page_size_min);
                    if (end > from) _ = linux.madvise(@ptrFromInt(from), end - from, linux.MADV.DONTNEED);
                }
                rest = rest[n..];
                _ = j.written.fetchAdd(n, .monotonic);
            }
        }
        w.interface.flush() catch return w.err orelse error.WriteFailed;
    }

    /// Give the new file the old one's owner (matters under sudo).
    fn keepOwner(f: Io.File, path: []const u8) bool {
        var z: [Io.Dir.max_path_bytes:0]u8 = undefined;
        if (path.len >= z.len) return false;
        @memcpy(z[0..path.len], path);
        z[path.len] = 0;
        var a: linux.Statx = undefined;
        var b: linux.Statx = undefined;
        if (linux.errno(linux.statx(linux.AT.FDCWD, z[0..path.len :0], 0, linux.STATX.BASIC_STATS, &a)) != .SUCCESS) return false;
        if (linux.errno(linux.statx(f.handle, "", linux.AT.EMPTY_PATH, linux.STATX.BASIC_STATS, &b)) != .SUCCESS) return false;
        if (a.uid == b.uid and a.gid == b.gid) return true;
        return linux.errno(linux.fchown(f.handle, a.uid, a.gid)) == .SUCCESS;
    }
};

/// Reading a mapped file that someone truncates raises SIGBUS. The handler
/// puts zero pages there instead and marks the text as damaged.
const Mapping = struct {
    base: std.atomic.Value(usize) = .init(0),
    len: usize = 0,
    lost: std.atomic.Value(bool) = .init(false),

    var all: [32]Mapping = @splat(.{});

    fn add(m: []align(std.heap.page_size_min) const u8) ?*Mapping {
        const act: posix.Sigaction = .{ .handler = .{ .sigaction = onBus }, .mask = posix.sigemptyset(), .flags = linux.SA.SIGINFO };
        posix.sigaction(.BUS, &act, null);
        for (&all) |*x| if (x.base.load(.monotonic) == 0) {
            x.len = m.len;
            x.lost.store(false, .monotonic);
            x.base.store(@intFromPtr(m.ptr), .release);
            return x;
        };
        return null;
    }

    fn remove(x: *Mapping) void {
        const p: [*]align(std.heap.page_size_min) const u8 = @ptrFromInt(x.base.load(.monotonic));
        x.base.store(0, .release);
        posix.munmap(p[0..x.len]);
    }

    fn onBus(_: posix.SIG, info: *const posix.siginfo_t, _: ?*anyopaque) callconv(.c) void {
        const at = @intFromPtr(info.fields.sigfault.addr);
        const page = std.heap.page_size_min;
        for (&all) |*x| {
            const base = x.base.load(.acquire);
            if (base == 0 or at < base or at >= base + x.len) continue;
            const from = std.mem.alignBackward(usize, at, page);
            const end = std.mem.alignForward(usize, base + x.len, page);
            const r = linux.mmap(@ptrFromInt(from), end - from, .{ .READ = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true, .FIXED = true }, -1, 0);
            if (linux.errno(r) != .SUCCESS) break;
            x.lost.store(true, .release);
            return;
        }
        term.restore();
        linux.exit_group(135);
    }
};

// ---- tests -----------------------------------------------------------------

const testing = std.testing;

pub fn testDoc(s: []const u8, name: []const u8) !*Doc {
    const d = try Doc.create(testing.allocator, testing.io);
    d.buf.insert(0, s);
    d.lang = syntax.detect(name, "");
    return d;
}
fn expectText(d: *Doc, want: []const u8) !void {
    const got = try testing.allocator.alloc(u8, d.buf.len());
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, d.buf.read(0, got));
}

test "typing, undo groups and dirty state" {
    const d = try testDoc("", "a.zig");
    defer d.destroy();
    for ("if (x) {") |c| try d.typed(&.{c});
    try d.newline();
    try expectText(d, "if (x) {\n    ");
    try d.typed("}");
    try expectText(d, "if (x) {\n}");
    while (try d.undo()) {}
    try expectText(d, "");
    try testing.expect(!d.dirty());
    while (try d.redo()) {}
    try expectText(d, "if (x) {\n}");
    try testing.expect(d.dirty());
}

test "several cursors" {
    const d = try testDoc("foo bar foo\nfoo", "a.txt");
    defer d.destroy();
    try testing.expect(try d.addNext(false));
    try testing.expect(try d.addNext(false));
    try testing.expect(try d.addNext(false));
    try testing.expect(!try d.addNext(false));
    try d.typed("x");
    try expectText(d, "x bar x\nx");
    try d.typed("yz");
    try expectText(d, "xyz bar xyz\nxyz");
    try d.erase(.word_left);
    try expectText(d, " bar \n");
    _ = try d.undo();
    _ = try d.undo();
    try expectText(d, "foo bar foo\nfoo");
    try testing.expectEqual(3, d.sels.items.len);
}

test "line commands" {
    const d = try testDoc("one\n  two\nthree", "a.zig");
    defer d.destroy();
    d.select(.{ .anchor = 1, .head = 7 });
    try d.toggleComment();
    try expectText(d, "// one\n//   two\nthree");
    try d.toggleComment();
    try expectText(d, "one\n  two\nthree");
    try d.moveLines(true);
    try expectText(d, "three\none\n  two");
    try testing.expectEqual(7, d.main().anchor);
    try d.moveLines(false);
    try expectText(d, "one\n  two\nthree");
    try d.tab(false);
    try expectText(d, "    one\n      two\nthree");
    try d.tab(true);
    try expectText(d, "one\n  two\nthree");
    d.select(.at(0));
    try d.duplicate(false);
    try expectText(d, "one\none\n  two\nthree");
    d.move(.finish, false, 0);
    try d.deleteLines();
    try expectText(d, "one\none\n  two");
    const css = try testDoc("a {}", "a.css");
    defer css.destroy();
    try css.toggleComment();
    try expectText(css, "/* a {} */");
    try css.toggleComment();
    try expectText(css, "a {}");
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

test "save keeps links and permissions, and outside changes are noticed" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "real", .data = "hello\n" });
    try tmp.dir.symLink(io, "real", "link", .{});
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const path = try std.fs.path.join(testing.allocator, &.{ dir, "link" });
    defer testing.allocator.free(path);
    {
        const f = try tmp.dir.openFile(io, "real", .{ .mode = .read_write });
        defer f.close(io);
        try f.setPermissions(io, .fromMode(0o751));
    }
    const d = try Doc.open(testing.allocator, io, path);
    defer d.destroy();
    try d.typed("oh ");
    try d.save();
    try finishSave(d);
    try testing.expect(!d.dirty());
    const got = try tmp.dir.readFileAlloc(io, "real", testing.allocator, .unlimited);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("oh hello\n", got);
    const st = try tmp.dir.statFile(io, "real", .{});
    try testing.expectEqual(0o751, st.permissions.toMode() & 0o777);
    try testing.expectEqual(.sym_link, (try tmp.dir.statFile(io, "link", .{ .follow_symlinks = false })).kind);

    try tmp.dir.writeFile(io, .{ .sub_path = "real", .data = "changed outside" });
    try testing.expect(try d.checkDisk());
    try expectText(d, "changed outside");
    try testing.expect(!d.dirty());
    _ = try d.undo();
    try expectText(d, "oh hello\n");
    try tmp.dir.writeFile(io, .{ .sub_path = "real", .data = "again, longer than before" });
    try testing.expect(!try d.checkDisk());
    try testing.expect(d.conflict);
}

test "a mapped file survives truncation" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const data = try testing.allocator.alloc(u8, small + 5000);
    defer testing.allocator.free(data);
    @memset(data, 'a');
    try tmp.dir.writeFile(io, .{ .sub_path = "log", .data = data });
    var buf: [4096]u8 = undefined;
    const dir = buf[0..try tmp.dir.realPath(io, &buf)];
    const path = try std.fs.path.join(testing.allocator, &.{ dir, "log" });
    defer testing.allocator.free(path);
    const d = try Doc.open(testing.allocator, io, path);
    defer d.destroy();
    while (d.buf.indexing()) if (!d.tick()) try std.Thread.yield();
    try testing.expect(d.map != null and !d.damaged());
    try tmp.dir.writeFile(io, .{ .sub_path = "log", .data = "short" });
    try testing.expectEqual(0, d.buf.byte(small));
    try testing.expect(d.damaged());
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

test "pairs of brackets and quotes" {
    prefs.close_brackets = true;
    prefs.close_quotes = true;
    defer prefs = .{};
    const d = try testDoc("", "a.zig");
    defer d.destroy();
    for ("f(\"a\")") |c| try d.typed(&.{c});
    try expectText(d, "f(\"a\")");
    try testing.expectEqual(6, d.main().head);
    d.select(.at(1));
    try d.typed("[");
    try expectText(d, "f[(\"a\")"); // text follows, so no pair
    d.select(.at(8));
    try d.typed("{");
    try expectText(d, "f[(\"a\"){}");
    try d.erase(.left);
    try expectText(d, "f[(\"a\")");
    d.select(.{ .anchor = 0, .head = 1 });
    try d.typed("(");
    try expectText(d, "(f)[(\"a\")");
    try testing.expectEqual(Sel{ .anchor = 1, .head = 2 }, Sel{ .anchor = d.main().anchor, .head = d.main().head });
}

test "tidy" {
    const d = try testDoc("a  \n\t\nb \tc \t", "a.txt");
    defer d.destroy();
    d.select(.at(d.buf.len()));
    try d.tidy(true, true);
    try expectText(d, "a\n\nb \tc\n");
    try testing.expectEqual(d.buf.len() - 1, d.main().head);
    const id = d.id;
    try d.tidy(true, true);
    try testing.expectEqual(id, d.id);
}

/// Wait for the thread that writes the file.
fn finishSave(d: *Doc) !void {
    while (true) {
        if (d.pollSave()) |r| return r;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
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

test "copies, new lines and growing selections" {
    const d = try testDoc("a\n  foo(bar, [x])\nb\n", "a.txt");
    defer d.destroy();
    d.select(.at(4));
    try d.duplicate(false);
    try testing.expectEqual(2, d.buf.lineOf(d.main().head));
    try d.duplicate(true);
    try testing.expectEqual(2, d.buf.lineOf(d.main().head));
    try testing.expectEqual(6, d.buf.lineCount());
    _ = try d.undo();
    _ = try d.undo();
    // New lines keep the indentation.
    d.select(.at(8));
    try d.openLine(false);
    try d.typed("n");
    var tmp: [64]u8 = undefined;
    try testing.expectEqualStrings("a\n  foo(bar, [x])\n  n\nb\n", d.buf.read(0, &tmp));
    d.select(.at(8));
    try d.openLine(true);
    try d.typed("m");
    try testing.expectEqualStrings("a\n  m\n  foo(bar, [x])\n  n\nb\n", d.buf.read(0, &tmp));
    const at = std.mem.find(u8, d.buf.read(0, &tmp), "bar").?;
    d.select(.at(at + 1));
    for ([_][]const u8{ "bar", "bar, [x]", "(bar, [x])", "foo(bar, [x])" }) |want| {
        try d.grow();
        try testing.expectEqualStrings(want, d.buf.read(d.main().lo(), tmp[0 .. d.main().hi() - d.main().lo()]));
    }
    for (0..4) |_| d.shrink();
    try testing.expect(d.main().empty() and d.main().head == at + 1);
    d.select(.at(at - 1));
    d.toBracket();
    try testing.expectEqual(')', d.buf.byte(d.main().head).?);
    d.toBracket();
    try testing.expectEqual(at - 1, d.main().head);
}

test "Tab leaves the brackets of a completed call without touching what follows" {
    const d = try testDoc("fo\n\nx\n", "a.txt");
    defer d.destroy();
    d.select(.at(2));
    try d.complete(.{ .lo = 0, .hi = 2, .text = "foo()" }, &.{});
    d.stops.clearRetainingCapacity();
    d.stop = 0;
    try d.stops.append(d.gpa, .at(4));
    try d.stops.append(d.gpa, .at(5));
    d.select(.at(4));
    try d.typed("7");
    try testing.expect(d.nextStop(false));
    try testing.expect(d.main().empty());
    try d.typed(";");
    var tmp: [32]u8 = undefined;
    try testing.expectEqualStrings("foo(7);\n\nx\n", d.buf.read(0, &tmp));
}
