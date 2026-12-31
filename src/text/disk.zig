//! Saving, and noticing what other programs do to the file.
const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");

const Doc = @import("doc.zig").Doc;
const Edit = @import("doc.zig").Edit;
const Stamp = @import("doc.zig").Stamp;
const add = @import("doc.zig").Doc.add;
const expectText = @import("doc.zig").expectText;
const open = @import("doc.zig").Doc.open;
const small = @import("doc.zig").small;
const testing = @import("doc.zig").testing;

/// Take in newly counted lines. True when something changed.
pub fn tick(d: *Doc) bool {
    if (!d.buf.advance()) return false;
    d.buf.recount(d.buf.root);
    for (d.undos.items) |s| d.buf.recount(s.root);
    for (d.redos.items) |s| d.buf.recount(s.root);
    return true;
}

pub fn stampOf(st: Io.File.Stat) Stamp {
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
    // A name that says what the file is counts for more than a choice before.
    if (syntax.detect(d.name(), "") != &syntax.Lang.unknown) d.lang_chosen = false;
    d.guess("");
    d.states.clearRetainingCapacity();
    d.version += 1;
}

/// Writes a snapshot of the text next to the target and renames it into place,
/// so a crash or a full disk never costs the old file.
pub const SaveJob = struct {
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

    pub fn free(j: *SaveJob) void {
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

    pub fn write(j: *SaveJob) !void {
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
pub const Mapping = struct {
    base: std.atomic.Value(usize) = .init(0),
    len: usize = 0,
    lost: std.atomic.Value(bool) = .init(false),

    var all: [32]Mapping = @splat(.{});

    pub fn add(m: []align(std.heap.page_size_min) const u8) ?*Mapping {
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

    pub fn remove(x: *Mapping) void {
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
        linux.exit_group(135);
    }
};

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

/// Wait for the thread that writes the file.
fn finishSave(d: *Doc) !void {
    while (true) {
        if (d.pollSave()) |r| return r;
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
}
