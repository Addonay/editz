//! What Editz writes about itself, for when something goes wrong. Everything
//! that is said with `std.log`, here or in a library, ends up in one file.
//! What is in the files of the user is never written to it.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;

pub const name = "editz.log";
/// The file is put aside when it gets this big, and the one before is lost.
const limit = 1 << 20;

var file: std.atomic.Value(i32) = .init(-1);
var size: std.atomic.Value(usize) = .init(0);
/// Lines that are less important than this are left out.
var least: std.log.Level = .info;
var lock: std.atomic.Mutex = .unlocked;
/// Say it on the terminal as well.
pub var echo: bool = false;
var path_buf: [Io.Dir.max_path_bytes]u8 = undefined;
var path_len: usize = 0;

/// Where it is, once it was opened.
pub fn path() ?[]const u8 {
    return if (path_len == 0) null else path_buf[0..path_len];
}

/// Start to write in `dir`. Editz works without a log if that is impossible.
pub fn open(io: Io, dir: []const u8, wanted: ?[]const u8) void {
    if (wanted) |w| {
        if (std.ascii.eqlIgnoreCase(w, "off")) return;
        for ([_][]const u8{ "error", "warn", "info", "debug" }, [_]std.log.Level{ .err, .warn, .info, .debug }) |s, l| if (std.ascii.eqlIgnoreCase(w, s)) {
            least = l;
        };
    }
    // Others have no business in here.
    Io.Dir.cwd().createDirPath(io, dir) catch return;
    const p = std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ dir, name }, 0) catch return;
    path_len = p.len;
    start();
    if (file.load(.acquire) < 0) path_len = 0;
}
fn start() void {
    const p = path_buf[0..path_len :0];
    const fd = linux.open(p, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o600);
    if (linux.errno(fd) != .SUCCESS) return;
    const end = linux.lseek(@intCast(fd), 0, linux.SEEK.END);
    size.store(if (linux.errno(end) == .SUCCESS) end else 0, .monotonic);
    const old = file.swap(@intCast(fd), .acq_rel);
    if (old >= 0) _ = linux.close(old);
}
fn putAside() void {
    var buf: [Io.Dir.max_path_bytes + 8]u8 = undefined;
    const p = path_buf[0..path_len :0];
    const to = std.fmt.bufPrintSentinel(&buf, "{s}.old", .{p}, 0) catch return;
    _ = linux.rename(p, to);
    start();
}

/// For `std.Options`.
pub fn write(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    if ((file.load(.acquire) < 0 and !echo) or @backingInt(level) > @backingInt(least)) return;
    var buf: [4096]u8 = undefined;
    const head = stamp(&buf);
    const word = switch (level) {
        .err => "ERROR",
        .warn => "WARN ",
        .info => "INFO ",
        .debug => "DEBUG",
    };
    const area = if (scope == .default) "editz" else @tagName(scope);
    var w: Io.Writer = .fixed(buf[head.len .. buf.len - 1]);
    // The number tells windows apart that write at the same time.
    w.print(" " ++ word ++ " {d} [" ++ area ++ "] ", .{linux.getpid()}) catch return;
    const from = head.len + w.end;
    // A message that is too long loses its end.
    w.print(fmt, args) catch {};
    const said = hide(buf[from .. head.len + w.end]);
    for (said) |*c| if (c.* == '\n' or c.* == '\r') {
        c.* = ' ';
    };
    const text = std.mem.trimEnd(u8, buf[0 .. from + said.len], " ");
    buf[text.len] = '\n';
    put(buf[0 .. text.len + 1]);
}
fn put(line: []const u8) void {
    while (!lock.tryLock()) std.atomic.spinLoopHint();
    defer lock.unlock();
    if (echo) _ = linux.write(2, line.ptr, line.len);
    if (file.load(.acquire) < 0) return;
    if (size.load(.monotonic) > limit) putAside();
    // In one piece, so that lines of several windows do not mix.
    _ = linux.write(file.load(.acquire), line.ptr, line.len);
    _ = size.fetchAdd(line.len, .monotonic);
}

/// Passwords and tokens in addresses, `https://me:secret@host`, become `*`.
fn hide(s: []u8) []u8 {
    var at: usize = 0;
    while (std.mem.findPos(u8, s, at, "://")) |i| {
        at = i + 3;
        const end = std.mem.findAnyPos(u8, s, at, " /'\"\n\t") orelse s.len;
        const sign = std.mem.findScalarLast(u8, s[at..end], '@') orelse continue;
        @memset(s[at..][0..sign], '*');
    }
    return s;
}

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, dst: c_int, offset: c_long, zone: ?[*:0]const u8 };
extern fn localtime_r(*const c_long, *Tm) ?*Tm;

/// `2026-12-31T03:12:04+03:00`
fn stamp(buf: []u8) []const u8 {
    var now: linux.timespec = undefined;
    _ = linux.clock_gettime(.REALTIME, &now);
    var t: Tm = undefined;
    const secs: c_long = @intCast(now.sec);
    if (localtime_r(&secs, &t) == null) return buf[0..0];
    const off: u32 = @intCast(@divTrunc(@abs(t.offset), 60));
    const n = struct {
        fn n(x: c_int) u32 {
            return @intCast(x);
        }
    }.n;
    return std.fmt.bufPrint(buf, "{d}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}{c}{d:0>2}:{d:0>2}", .{ n(t.year + 1900), n(t.mon + 1), n(t.mday), n(t.hour), n(t.min), n(t.sec), @as(u8, if (t.offset < 0) '-' else '+'), off / 60, off % 60 }) catch buf[0..0];
}

/// The last words before Editz ends by a mistake of its own.
pub fn panic(text: []const u8, from: ?usize) noreturn {
    @branchHint(.cold);
    // The lock may be held by what went wrong.
    lock = .unlocked;
    write(.err, .crash, "{s}, at 0x{x}", .{ text, from orelse @returnAddress() });
    std.debug.defaultPanic(text, from orelse @returnAddress());
}

test hide {
    const t = std.testing;
    for ([_][2][]const u8{
        .{ "from https://me:abc@host/x and", "from https://******@host/x and" },
        .{ "ssh://git@host", "ssh://***@host" },
        .{ "see https://host/a@b", "see https://host/a@b" },
        .{ "a@b", "a@b" },
    }) |c| {
        var buf: [80]u8 = undefined;
        @memcpy(buf[0..c[0].len], c[0]);
        try t.expectEqualStrings(c[1], hide(buf[0..c[0].len]));
    }
}
test stamp {
    var buf: [80]u8 = undefined;
    const s = stamp(&buf);
    try std.testing.expectEqual(25, s.len);
    try std.testing.expectEqualStrings("20", s[0..2]);
    try std.testing.expectEqual('T', s[10]);
}
