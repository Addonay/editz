//! Tells language servers about files that other programs add, change or
//! delete: packages that get installed, a branch that is switched to. The
//! folders are looked at about once a second.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Change = struct {
    path: []const u8,
    /// As the protocol numbers them.
    kind: enum(u8) { created = 1, changed = 2, deleted = 3 },
};

const Entry = struct { mtime: i96, inode: u64, dir: bool, seen: bool = true };

const Folder = struct {
    path: []u8,
    /// Installed packages: read again only when something was added or
    /// removed, and then all of it counts.
    packages: bool,
    mtime: i96 = -1,
    /// It has just changed; wait until that is over.
    moving: bool = false,
    /// Look again at this time: large packages take a while to unpack.
    again: [2]i64 = .{ 0, 0 },
    entries: std.StringHashMapUnmanaged(Entry) = .empty,
};

const most_folders = 200;
const most_files = 2000;

pub const Watch = struct {
    folders: std.ArrayList(Folder) = .empty,
    last: i64 = 0,

    pub fn clear(w: *Watch, gpa: Allocator) void {
        for (w.folders.items) |*f| {
            var it = f.entries.keyIterator();
            while (it.next()) |k| gpa.free(k.*);
            f.entries.deinit(gpa);
            gpa.free(f.path);
        }
        w.folders.clearAndFree(gpa);
    }

    /// Start to watch a folder. What is in it already is not news.
    pub fn add(w: *Watch, gpa: Allocator, io: Io, path: []const u8, packages: bool, now: i64) !void {
        for (w.folders.items) |f| if (std.mem.eql(u8, f.path, path)) return;
        if (w.folders.items.len >= most_folders) return;
        try w.folders.ensureUnusedCapacity(gpa, 1);
        w.folders.appendAssumeCapacity(.{ .path = try gpa.dupe(u8, path), .packages = packages });
        const f = &w.folders.items[w.folders.items.len - 1];
        f.mtime = mtimeOf(io, path);
        try read(f, gpa, io, null, undefined);
        if (!packages) return;
        // The server may have looked just before something was installed.
        const fresh = Io.Timestamp.now(io, .real).nanoseconds - 5 * std.time.ns_per_s;
        var it = f.entries.valueIterator();
        while (it.next()) |e| if (e.mtime > fresh) {
            e.mtime = 0;
            f.again = .{ now + 3000, 0 };
        };
    }

    /// What has changed since the last time, in memory of `al`.
    pub fn poll(w: *Watch, gpa: Allocator, al: Allocator, io: Io, now: i64) ![]const Change {
        if (now - w.last < 900) return &.{};
        w.last = now;
        var out: std.ArrayList(Change) = .empty;
        for (w.folders.items) |*f| {
            if (!f.packages) {
                try read(f, gpa, io, &out, al);
                continue;
            }
            const m = mtimeOf(io, f.path);
            if (m != f.mtime) {
                f.mtime = m;
                f.moving = true;
                continue;
            }
            var due = f.moving;
            if (f.moving) f.again = .{ now + 3000, now + 10_000 };
            f.moving = false;
            for (&f.again) |*t| if (t.* != 0 and now >= t.*) {
                t.* = 0;
                due = true;
            };
            if (due) try read(f, gpa, io, &out, al);
        }
        return out.items;
    }
};

fn mtimeOf(io: Io, path: []const u8) i96 {
    return if (Io.Dir.cwd().statFile(io, path, .{})) |st| st.mtime.nanoseconds else |_| 0;
}

fn counts(name: []const u8, dir: bool, packages: bool) bool {
    if (std.mem.eql(u8, name, "__pycache__") or std.mem.eql(u8, name, ".git")) return false;
    if (dir) return !packages or !std.mem.endsWith(u8, name, ".dist-info");
    for ([_][]const u8{ ".py", ".pyi", ".pth", ".toml", ".so", ".ipynb" }) |x| if (std.mem.endsWith(u8, name, x)) return true;
    return false;
}

/// Read a folder; `out` gets what differs from the last time.
fn read(f: *Folder, gpa: Allocator, io: Io, out: ?*std.ArrayList(Change), al: Allocator) !void {
    var all = f.entries.valueIterator();
    while (all.next()) |e| e.seen = false;
    if (Io.Dir.cwd().openDir(io, f.path, .{ .iterate = true })) |opened| {
        var d = opened;
        defer d.close(io);
        var it = d.iterate();
        var n: usize = 0;
        while (it.next(io) catch null) |x| {
            const maybe_dir = x.kind == .directory or x.kind == .sym_link or x.kind == .unknown;
            if (!counts(x.name, maybe_dir, f.packages)) continue;
            n += 1;
            if (n > most_files) break;
            const st = d.statFile(io, x.name, .{}) catch continue;
            const now: Entry = .{ .mtime = st.mtime.nanoseconds, .inode = @intCast(st.inode), .dir = st.kind == .directory };
            const slot = try f.entries.getOrPut(gpa, x.name);
            if (!slot.found_existing) {
                slot.key_ptr.* = gpa.dupe(u8, x.name) catch |e| {
                    f.entries.removeByPtr(slot.key_ptr);
                    return e;
                };
                slot.value_ptr.* = now;
                if (out) |o| try note(o, al, f, x.name, .created);
                continue;
            }
            const old = slot.value_ptr.*;
            slot.value_ptr.* = now;
            const o = out orelse continue;
            if (now.dir) {
                // Folders of the project change all the time by what is in them.
                if (old.inode == now.inode and (!f.packages or old.mtime == now.mtime)) continue;
                if (old.inode != now.inode) try note(o, al, f, x.name, .deleted);
                try note(o, al, f, x.name, .created);
            } else if (old.inode != now.inode or old.mtime != now.mtime) try note(o, al, f, x.name, .changed);
        }
    } else |_| {}
    while (true) {
        var it = f.entries.iterator();
        const lost = while (it.next()) |e| {
            if (!e.value_ptr.seen) break e.key_ptr.*;
        } else break;
        if (out) |o| try note(o, al, f, lost, .deleted);
        _ = f.entries.remove(lost);
        gpa.free(lost);
    }
}

fn note(out: *std.ArrayList(Change), al: Allocator, f: *const Folder, name: []const u8, kind: @FieldType(Change, "kind")) !void {
    try out.append(al, .{ .path = try std.fs.path.join(al, &.{ f.path, name }), .kind = kind });
}

test "news from folders" {
    const t = std.testing;
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const root = try tmp.dir.realPathFileAlloc(io, ".", al);
    try tmp.dir.createDirPath(io, "site/old");
    try tmp.dir.writeFile(io, .{ .sub_path = "a.py", .data = "1" });
    var w: Watch = .{};
    defer w.clear(t.allocator);
    const site = try std.fs.path.join(al, &.{ root, "site" });
    try w.add(t.allocator, io, root, false, 0);
    try w.add(t.allocator, io, site, true, 0);
    try w.add(t.allocator, io, site, true, 0);
    try t.expectEqual(2, w.folders.items.len);
    try t.expectEqual(0, (try w.poll(t.allocator, al, io, 1000)).len);

    try tmp.dir.createDirPath(io, "site/pandas");
    try tmp.dir.createDirPath(io, "site/pandas-1.dist-info");
    try tmp.dir.writeFile(io, .{ .sub_path = "b.py", .data = "2" });
    try tmp.dir.writeFile(io, .{ .sub_path = "b.log", .data = "2" });
    // Files of the project count at once, packages when it is quiet again.
    var got = try w.poll(t.allocator, al, io, 2000);
    try t.expectEqual(1, got.len);
    try t.expect(std.mem.endsWith(u8, got[0].path, "/b.py") and got[0].kind == .created);
    try t.expectEqual(0, (try w.poll(t.allocator, al, io, 2100)).len);
    got = try w.poll(t.allocator, al, io, 3000);
    try t.expect(got.len >= 1);
    try t.expect(for (got) |c| {
        if (std.mem.endsWith(u8, c.path, "/site/pandas") and c.kind == .created) break true;
    } else false);

    try tmp.dir.deleteFile(io, "a.py");
    got = try w.poll(t.allocator, al, io, 4000);
    try t.expectEqual(1, got.len);
    try t.expectEqual(.deleted, got[0].kind);
}
