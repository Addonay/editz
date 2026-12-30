//! File ownership, line indexing and display columns. The editor and the
//! renderer use UTF-8 byte offsets and snap movement to whole graphemes.
const std = @import("std");
const z = @import("zer0");
const unicode = @import("cozmic").unicode;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const cwd = Io.Dir.cwd();
const eql = std.mem.eql;
const max_file = 16 << 20;

pub fn advance(col: usize, byte: u8) usize {
    return if (byte == '\t') col + 4 - col % 4 else col + 1;
}

pub fn columns(s: []const u8) usize {
    var col: usize = 0;
    var it = unicode.graphemeIndices(s);
    while (it.next()) |i| col = advance(col, s[i]);
    return col;
}

pub fn byteAt(s: []const u8, column: usize) usize {
    var col: usize = 0;
    var it = unicode.graphemeIndices(s);
    while (it.next()) |i| {
        const next = advance(col, s[i]);
        if (column < next) return if (column - col > (next - col) / 2) i + 1 else i;
        col = next;
    }
    return s.len;
}

pub const Document = struct {
    field: z.ui.TextField,
    path: ?[]const u8 = null,
    saved: []const u8 = "",
    existed: bool = false,
    crlf: bool = false,
    lines: std.ArrayList(usize) = .empty,
    indexed: u64 = 0,
    dirty: bool = false,
    top: usize = 0,
    left: usize = 0,
    goal: ?usize = null,
    longest: usize = 0,

    pub fn init(alloc: Allocator, bytes: []const u8) !Document {
        if (std.mem.findScalar(u8, bytes, 0) != null or !std.unicode.utf8ValidateSlice(bytes)) return error.NotUtf8Text;
        var d: Document = .{ .field = .init(alloc) };
        errdefer d.deinit();
        d.field.multiline = true;
        const n = std.mem.countScalar(u8, bytes, '\n');
        d.crlf = n != 0 and n == std.mem.count(u8, bytes, "\r\n");
        d.saved = if (d.crlf) try std.mem.replaceOwned(u8, alloc, bytes, "\r\n", "\n") else try alloc.dupe(u8, bytes);
        try d.field.setText(d.saved);
        d.move(0, false);
        try d.index();
        return d;
    }

    pub fn open(alloc: Allocator, io: Io, path: []const u8) !Document {
        const stat = cwd.statFile(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        if (stat) |s| {
            if (s.kind != .file) return error.NotRegularFile;
            if (s.size > max_file) return error.FileTooBig;
        }
        const bytes = if (stat != null) try cwd.readFileAlloc(io, path, alloc, .limited(max_file)) else "";
        defer alloc.free(bytes);
        var d = try init(alloc, bytes);
        errdefer d.deinit();
        d.path = try alloc.dupe(u8, path);
        d.existed = stat != null;
        return d;
    }

    pub fn deinit(d: *Document) void {
        const alloc = d.field.allocator;
        if (d.path) |path| alloc.free(path);
        alloc.free(d.saved);
        d.lines.deinit(alloc);
        d.field.deinit();
    }

    pub fn name(d: *const Document) []const u8 {
        return if (d.path) |path| std.fs.path.basename(path) else "untitled";
    }

    pub fn index(d: *Document) !void {
        if (d.indexed == d.field.revision) return;
        const text = d.field.text();
        const alloc = d.field.allocator;
        d.dirty = !eql(u8, text, d.saved);
        d.field.max_undo = std.math.clamp((32 << 20) / @max(1, text.len), 2, 128);
        d.lines.clearRetainingCapacity();
        try d.lines.append(alloc, 0);
        var start: usize = 0;
        d.longest = 0;
        while (std.mem.findScalarPos(u8, text, start, '\n')) |i| {
            d.longest = @max(d.longest, width(text[start..i]));
            start = i + 1;
            try d.lines.append(alloc, start);
        }
        d.longest = @max(d.longest, width(text[start..]));
        d.indexed = d.field.revision;
        d.goal = null;
    }

    fn width(s: []const u8) usize {
        for (s) |b| if (b >= 128 or b == '\t') return columns(s);
        return s.len;
    }

    pub fn line(d: *const Document, i: usize) []const u8 {
        const offsets = d.lines.items;
        const end = if (i + 1 < offsets.len) offsets[i + 1] - 1 else d.field.text().len;
        return d.field.text()[offsets[i]..end];
    }

    pub fn row(d: *const Document) usize {
        const offsets = d.lines.items;
        var lo: usize = 0;
        var hi = offsets.len;
        while (lo + 1 < hi) {
            const mid = (lo + hi) / 2;
            if (offsets[mid] <= d.field.caret) lo = mid else hi = mid;
        }
        return lo;
    }

    pub fn column(d: *const Document) usize {
        return columns(d.field.text()[d.lines.items[d.row()]..d.field.caret]);
    }

    pub fn at(d: *const Document, r: usize, col: usize) usize {
        if (r >= d.lines.items.len) return d.field.text().len;
        return d.lines.items[r] + byteAt(d.line(r), col);
    }

    pub fn move(d: *Document, offset: usize, extend: bool) void {
        d.field.moveTo(offset, .downstream, extend);
        d.goal = null;
    }

    pub fn vertical(d: *Document, delta: isize, extend: bool) void {
        const goal = d.goal orelse d.column();
        const r = std.math.clamp(@as(isize, @intCast(d.row())) + delta, 0, @as(isize, @intCast(d.lines.items.len - 1)));
        d.move(d.at(@intCast(r), goal), extend);
        d.goal = goal;
    }

    pub fn newline(d: *Document) !void {
        const before = d.field.text()[0..d.field.selectionRange().start];
        const from = if (std.mem.findScalarLast(u8, before, '\n')) |n| n + 1 else 0;
        const part = before[from..];
        const pad = part[0 .. part.len - std.mem.trimStart(u8, part, " \t").len];
        const extra = if (std.mem.endsWith(u8, part, "{")) "    " else "";
        const text = try std.mem.concat(d.field.allocator, u8, &.{ "\n", pad, extra });
        defer d.field.allocator.free(text);
        try d.field.insert(text);
    }

    pub fn find(d: *Document, needle: []const u8, backwards: bool) bool {
        if (needle.len == 0) return false;
        const s = d.field.text();
        const sel = d.field.selectionRange();
        const start = if (backwards)
            std.mem.findLast(u8, s[0..sel.start], needle) orelse std.mem.findLast(u8, s, needle) orelse return false
        else
            std.mem.findPos(u8, s, sel.end, needle) orelse std.mem.find(u8, s, needle) orelse return false;
        d.move(start, false);
        d.move(start + needle.len, true);
        return true;
    }

    /// One replacement or the whole buffer as a single undo step.
    pub fn replace(d: *Document, needle: []const u8, replacement: []const u8, all: bool) !usize {
        if (needle.len == 0) return 0;
        const field = &d.field;
        const alloc = field.allocator;
        var output: ?[]u8 = null;
        defer if (output) |bytes| alloc.free(bytes);
        var count: usize = 1;
        if (all) {
            count = std.mem.count(u8, field.text(), needle);
            if (count == 0) return 0;
            if (std.mem.replacementSize(u8, field.text(), needle, replacement) > max_file) return error.FileTooBig;
            output = try std.mem.replaceOwned(u8, alloc, field.text(), needle, replacement);
            field.selectAll();
        } else if (!eql(u8, field.selectedText(), needle) and !d.find(needle, false)) return 0;
        const bytes = output orelse replacement;
        if (bytes.len == 0) try field.deleteSelection() else try field.insert(bytes);
        try d.index();
        if (all) d.move(0, false) else _ = d.find(needle, false);
        return count;
    }

    fn encoded(d: *const Document, s: []const u8) ![]const u8 {
        return if (d.crlf) try std.mem.replaceOwned(u8, d.field.allocator, s, "\n", "\r\n") else s;
    }

    /// Save As creates a new path exclusively. The current file is replaced
    /// only if its on-disk content still matches the version we opened.
    pub fn save(d: *Document, io: Io, path: []const u8) !void {
        const alloc = d.field.allocator;
        const overwrite = d.existed and eql(u8, d.path.?, path);
        const new_path = try alloc.dupe(u8, path);
        errdefer alloc.free(new_path);
        const snapshot = try alloc.dupe(u8, d.field.text());
        errdefer alloc.free(snapshot);
        const bytes = try d.encoded(snapshot);
        defer if (d.crlf) alloc.free(bytes);
        if (bytes.len > max_file) return error.FileTooBig;
        var opts: Io.Dir.CreateFileAtomicOptions = .{ .replace = overwrite };
        if (overwrite) {
            const st = try cwd.statFile(io, path, .{ .follow_symlinks = false });
            if (st.kind != .file or st.size > max_file) return error.ChangedOnDisk;
            opts.permissions = st.permissions;
        }
        var af = try cwd.createFileAtomic(io, path, opts);
        defer af.deinit(io);
        try af.file.writeStreamingAll(io, bytes);
        try af.file.sync(io);
        if (overwrite) {
            const disk = try cwd.readFileAlloc(io, path, alloc, .limited(max_file));
            defer alloc.free(disk);
            const last = try d.encoded(d.saved);
            defer if (d.crlf) alloc.free(last);
            if (!eql(u8, disk, last)) return error.ChangedOnDisk;
            try af.replace(io);
        } else try af.link(io);
        if (d.path) |old| alloc.free(old);
        alloc.free(d.saved);
        d.path = new_path;
        d.saved = snapshot;
        d.existed = true;
        d.dirty = false;
        d.field.breakUndoGroup();
    }
};

test "graphemes, tab stops, goal column and undo" {
    const t = std.testing;
    var d = try Document.init(t.allocator, "\té👩‍💻\nx\nabcdefgh\n");
    defer d.deinit();
    try t.expectEqual(6, columns(d.line(0)));
    d.move(d.at(0, 6), false);
    d.vertical(1, false);
    try t.expectEqual(1, d.column());
    d.vertical(1, false);
    try t.expectEqual(6, d.column());
    try d.newline();
    try d.index();
    try t.expect(d.dirty);
    try t.expect(try d.field.undo());
    try d.index();
    try t.expect(!d.dirty);
}

test "find wraps, reverse selects previous match" {
    var d = try Document.init(std.testing.allocator, "one two one");
    defer d.deinit();
    for ([_]bool{ false, false, false, true }, [_]usize{ 0, 8, 0, 8 }) |back, at| {
        try std.testing.expect(d.find("one", back));
        try std.testing.expectEqual(at, d.field.selectionRange().start);
    }
}

test "binary rejected and CRLF preserved" {
    const t = std.testing;
    try t.expectError(error.NotUtf8Text, Document.init(t.allocator, "a\x00b"));
    var d = try Document.init(t.allocator, "foo\r\nbar\r\n");
    defer d.deinit();
    const raw = try d.encoded(d.field.text());
    defer t.allocator.free(raw);
    try t.expectEqualStrings("foo\r\nbar\r\n", raw);
}

test "replace all and deletion can each be undone in one step" {
    const t = std.testing;
    var d = try Document.init(t.allocator, "one\none");
    defer d.deinit();
    try t.expectEqual(2, try d.replace("one", "two", true));
    try t.expectEqualStrings("two\ntwo", d.field.text());
    try t.expectEqual(1, try d.replace("two", "", false));
    try t.expectEqualStrings("\ntwo", d.field.text());
    try t.expect(try d.field.undo());
    try t.expect(try d.field.undo());
    try d.index();
    try t.expect(!d.dirty);
}

test "atomic saves preserve CRLF and refuse changed or occupied destinations" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "data", .data = "one\r\n" });
    const path = try tmp.dir.realPathFileAlloc(t.io, "data", t.allocator);
    defer t.allocator.free(path);
    var d = try Document.open(t.allocator, t.io, path);
    defer d.deinit();
    try d.field.insert("two\n");
    try d.index();
    try d.save(t.io, path);
    const disk = try tmp.dir.readFileAlloc(t.io, "data", t.allocator, .limited(100));
    defer t.allocator.free(disk);
    try t.expectEqualStrings("two\r\none\r\n", disk);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "data", .data = "outside" });
    try t.expectError(error.ChangedOnDisk, d.save(t.io, path));
    var blank = try Document.init(t.allocator, "");
    defer blank.deinit();
    try t.expectError(error.PathAlreadyExists, blank.save(t.io, path));
    const after = try tmp.dir.readFileAlloc(t.io, "data", t.allocator, .limited(100));
    defer t.allocator.free(after);
    try t.expectEqualStrings("outside", after);
}
