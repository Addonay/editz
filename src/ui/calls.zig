//! What `editz file` in a terminal tells a window that is open already: every
//! window listens on a socket of its own, next to which it says what project it
//! has. Only the user can write to them.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const files = @import("../project/files.zig");
const App = @import("ui.zig").App;

pub const Target = struct { path: []const u8, line: usize = 0, col: usize = 0 };
pub const Call = struct {
    /// Work in this folder from now on.
    root: ?[]const u8 = null,
    files: []const Target = &.{},
    /// With this the desktop lets the window come to the front.
    token: []const u8 = "",
};

const largest = 64 << 10;

fn address(path: []const u8) ?linux.sockaddr.un {
    var a: linux.sockaddr.un = .{ .path = @splat(0) };
    if (path.len >= a.path.len) return null;
    @memcpy(a.path[0..path.len], path);
    return a;
}
fn socket() ?i32 {
    const fd = linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
    return if (linux.errno(fd) == .SUCCESS) @intCast(fd) else null;
}

/// The end in the window.
pub const State = struct {
    fd: i32 = -1,
    path: []const u8 = "",
    /// The project that others were told of.
    told: u64 = 0,
    focused: bool = false,
    /// What was asked for, while something has to be answered first.
    arena: ?std.heap.ArenaAllocator = null,
    call: Call = .{},
    asked: bool = false,

    pub fn begin(s: *State, a: *App) void {
        s.listen(a) catch |e| std.log.warn("Files cannot be opened here from outside: {s}", .{@errorName(e)});
    }
    fn listen(s: *State, a: *App) !void {
        const dir = try std.fs.path.join(a.gpa, &.{ a.state_dir orelse return, "windows" });
        defer a.gpa.free(dir);
        try Io.Dir.cwd().createDirPath(a.io, dir);
        const path = try std.fmt.allocPrint(a.gpa, "{s}/{d}.sock", .{ dir, linux.getpid() });
        errdefer a.gpa.free(path);
        const to = address(path) orelse return error.NameTooLong;
        const fd = socket() orelse return error.NoSocket;
        errdefer _ = linux.close(fd);
        // One that had the same number may have left it.
        Io.Dir.cwd().deleteFile(a.io, path) catch {};
        if (linux.errno(linux.bind(fd, @ptrCast(&to), @sizeOf(linux.sockaddr.un))) != .SUCCESS) return error.NoSocket;
        try a.t.listen(fd);
        s.fd = fd;
        s.path = path;
    }
    pub fn end(s: *State, a: *App) void {
        s.forget();
        if (s.fd < 0) return;
        a.t.unlisten(s.fd);
        _ = linux.close(s.fd);
        Io.Dir.cwd().deleteFile(a.io, s.path) catch {};
        if (rootFile(a.gpa, s.path)) |x| {
            defer a.gpa.free(x);
            Io.Dir.cwd().deleteFile(a.io, x) catch {};
        } else |_| {}
        a.gpa.free(s.path);
        s.fd = -1;
    }
    fn forget(s: *State) void {
        if (s.arena) |*x| x.deinit();
        s.arena = null;
        s.call = .{};
        s.asked = false;
    }

    pub fn tick(s: *State, a: *App) !bool {
        if (s.fd < 0) return false;
        const root = std.hash.Wyhash.hash(1, a.root);
        if (root != s.told) {
            s.told = root;
            const path = try rootFile(a.gpa, s.path);
            defer a.gpa.free(path);
            Io.Dir.cwd().writeFile(a.io, .{ .sub_path = path, .data = a.root }) catch {};
        }
        // The window that was used last is the one that others look for.
        if (a.changes.focused != s.focused) {
            s.focused = a.changes.focused;
            if (s.focused) Io.Dir.cwd().setTimestampsNow(a.io, s.path, .{}) catch {};
        }
        // One after the other.
        if (s.arena == null) try s.hear(a);
        return if (s.arena != null) s.follow(a) else false;
    }
    fn hear(s: *State, a: *App) !void {
        const buf = try a.gpa.alloc(u8, largest);
        defer a.gpa.free(buf);
        const n = linux.recvfrom(s.fd, buf.ptr, buf.len, 0, null, null);
        if (linux.errno(n) != .SUCCESS) return;
        s.arena = .init(a.gpa);
        errdefer s.forget();
        s.call = std.json.parseFromSliceLeaky(Call, s.arena.?.allocator(), buf[0..n], .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |e| {
            std.log.warn("Another Editz said something odd: {s}", .{@errorName(e)});
            return s.forget();
        };
        a.t.comeForward(s.call.token);
    }
    fn follow(s: *State, a: *App) !bool {
        // A question is on screen.
        if (a.focus == .prompt or a.then != .nothing) return false;
        errdefer s.forget();
        if (s.call.root) |root| if (!std.mem.eql(u8, root, a.root)) {
            // Asked about before, and the answer was to stay.
            if (s.asked) {
                s.forget();
                return true;
            }
            s.asked = true;
            try aside(a);
            try a.openProject(root);
            if (!std.mem.eql(u8, root, a.root)) return true;
        };
        if (s.call.files.len > 0) {
            try aside(a);
            try openAll(a, s.call.files);
        }
        s.forget();
        return true;
    }
};

/// Put away what is over the text.
fn aside(a: *App) !void {
    if (a.focus == .pick) a.escape();
    if (a.focus == .settings) try @import("../settings/panel.zig").close(a);
    a.filled = .none;
    a.focus = .code;
}

pub fn openAll(a: *App, list: []const Target) !void {
    for (list) |x| {
        try a.openAt(x.path, x.line);
        if (x.col > 1 and a.goto_line == null) if (a.doc()) |d| if (d.view == .text) d.select(.at(d.posAt(d.buf.lineOf(d.main().head), x.col - 1)));
    }
}

/// Next to the socket, says which project the window has.
fn rootFile(al: Allocator, path: []const u8) ![]u8 {
    return std.mem.concat(al, u8, &.{ path[0 .. path.len - ".sock".len], ".root" });
}

const Window = struct { path: []const u8, root: []const u8, used: i96 };

/// Which windows to try, in order: those with the project that a file is in,
/// then the one that was used last.
fn before(first: []const u8, x: Window, y: Window) bool {
    const in = .{ inside(x.root, first), inside(y.root, first) };
    return if (in[0] != in[1]) in[0] else x.used > y.used;
}
fn inside(root: []const u8, path: []const u8) bool {
    return root.len > 0 and path.len > 0 and files.relative(root, path) != null;
}

pub const Which = enum {
    any,
    /// Only one that has this folder open.
    same,
};

/// Give it to a window that is open. False when there is none.
pub fn send(io: Io, al: Allocator, state: []const u8, call: Call, which: Which) bool {
    return trySend(io, al, state, call, which) catch false;
}
fn trySend(io: Io, al: Allocator, state: []const u8, call: Call, which: Which) !bool {
    const cwd = Io.Dir.cwd();
    const place = try std.fs.path.join(al, &.{ state, "windows" });
    var dir = try cwd.openDir(io, place, .{ .iterate = true });
    defer dir.close(io);
    var list: std.ArrayList(Window) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (!std.mem.endsWith(u8, e.name, ".sock")) continue;
        const path = try std.fs.path.join(al, &.{ place, e.name });
        const st = cwd.statFile(io, path, .{}) catch continue;
        if (gone(path)) {
            cwd.deleteFile(io, path) catch {};
            cwd.deleteFile(io, try rootFile(al, path)) catch {};
            continue;
        }
        const root = cwd.readFileAlloc(io, try rootFile(al, path), al, .limited(Io.Dir.max_path_bytes)) catch "";
        try list.append(al, .{ .path = path, .root = root, .used = st.mtime.nanoseconds });
    }
    const first = if (call.files.len > 0) call.files[0].path else "";
    std.mem.sort(Window, list.items, first, before);
    const text = try std.json.Stringify.valueAlloc(al, call, .{});
    if (text.len > largest) return false;
    const fd = socket() orelse return false;
    defer _ = linux.close(fd);
    // One that has the folder already only has to come forward.
    if (call.root) |r| for (list.items) |w| {
        if (std.mem.eql(u8, w.root, r) and say(fd, w.path, text)) return true;
    };
    if (which == .same) return false;
    for (list.items) |w| if (say(fd, w.path, text)) return true;
    return false;
}
/// Whether nobody listens there: that window did not get to tidy up.
fn gone(path: []const u8) bool {
    const to = address(path) orelse return false;
    const fd = socket() orelse return false;
    defer _ = linux.close(fd);
    return linux.errno(linux.connect(fd, @ptrCast(&to), @sizeOf(linux.sockaddr.un))) == .CONNREFUSED;
}
fn say(fd: i32, path: []const u8, text: []const u8) bool {
    const to = address(path) orelse return false;
    return linux.errno(linux.sendto(fd, text.ptr, text.len, 0, @ptrCast(&to), @sizeOf(linux.sockaddr.un))) == .SUCCESS;
}

test "the window with the project goes first, then the last one used" {
    var list = [_]Window{
        .{ .path = "1", .root = "/a", .used = 5 },
        .{ .path = "2", .root = "/b", .used = 1 },
        .{ .path = "3", .root = "", .used = 9 },
    };
    std.mem.sort(Window, &list, @as([]const u8, "/b/x.zig"), before);
    try std.testing.expectEqualStrings("2", list[0].path);
    try std.testing.expectEqualStrings("3", list[1].path);
    std.mem.sort(Window, &list, @as([]const u8, "/bx.zig"), before);
    try std.testing.expectEqualStrings("3", list[0].path);
}
