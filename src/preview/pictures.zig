//! Pictures of every kind as something the terminal can show. PNG files go to
//! it as they are; ImageMagick turns the rest into PNG in the background.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const canvas = @import("../screen/canvas.zig");
const gfx = @import("../screen/gfx.zig");
const term = @import("../screen/term.zig");

pub const Kind = enum { png, svg, jpeg, gif, webp, bmp, ico, avif, jxl, tiff, pdf, web };

/// The kind of picture a file name stands for.
pub fn kindOf(name: []const u8) ?Kind {
    const table = [_]struct { []const u8, Kind }{
        .{ ".png", .png }, .{ ".svg", .svg }, .{ ".jpg", .jpeg },  .{ ".jpeg", .jpeg }, .{ ".gif", .gif },  .{ ".webp", .webp },
        .{ ".bmp", .bmp }, .{ ".ico", .ico }, .{ ".avif", .avif }, .{ ".jxl", .jxl },   .{ ".tif", .tiff }, .{ ".tiff", .tiff },
    };
    for (table) |t| if (std.ascii.endsWithIgnoreCase(name, t[0])) return t[1];
    return null;
}

/// If this asks for a dark or a light background, whether it is dark.
pub fn schemeOf(media: []const u8) ?bool {
    const at = (std.mem.find(u8, media, "prefers-color-scheme") orelse return null) + "prefers-color-scheme".len;
    const v = std.mem.trimStart(u8, media[at..], " :");
    return if (std.mem.startsWith(u8, v, "dark")) true else if (std.mem.startsWith(u8, v, "light")) false else null;
}

/// ImageMagick draws an SVG file for no background in particular. Take the
/// conditions out: what is for this one stays, the rest goes.
fn themed(gpa: std.mem.Allocator, src: []const u8, dark: bool) !?[]u8 {
    if (std.mem.find(u8, src, "prefers-color-scheme") == null) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (std.mem.findPos(u8, src, i, "@media")) |at| {
        const open = std.mem.findScalarPos(u8, src, at, '{') orelse break;
        var depth: usize = 1;
        var end = open + 1;
        while (end < src.len) : (end += 1) {
            if (src[end] == '{') depth += 1;
            if (src[end] == '}') depth -= 1;
            if (depth == 0) break;
        } else break;
        try out.appendSlice(gpa, src[i..at]);
        if (schemeOf(src[at..open])) |for_dark| {
            if (for_dark == dark) try out.appendSlice(gpa, src[open + 1 .. end]);
        } else try out.appendSlice(gpa, src[at .. end + 1]);
        i = end + 1;
    }
    try out.appendSlice(gpa, src[i..]);
    return try out.toOwnedSlice(gpa);
}

/// The kind of picture that some bytes are.
fn sniff(b: []const u8) ?Kind {
    const table = [_]struct { usize, []const u8, Kind }{
        .{ 0, "\x89PNG", .png },          .{ 0, "\xff\xd8\xff", .jpeg }, .{ 0, "GIF8", .gif },      .{ 8, "WEBP", .webp }, .{ 0, "BM", .bmp },
        .{ 0, "\x00\x00\x01\x00", .ico }, .{ 4, "ftypavif", .avif },     .{ 4, "ftypavis", .avif },
    };
    for (table) |t| if (b.len > t[0] and std.mem.startsWith(u8, b[t[0]..], t[1])) return t[2];
    const head = b[0..@min(b.len, 4096)];
    const start = std.mem.trimStart(u8, if (std.mem.startsWith(u8, head, "\xef\xbb\xbf")) head[3..] else head, " \t\r\n");
    return if (std.mem.startsWith(u8, start, "<") and std.mem.find(u8, head, "<svg") != null) .svg else null;
}

/// How large a PNG is.
pub fn pngSize(b: []const u8) ?[2]f32 {
    if (b.len < 24 or !std.mem.startsWith(u8, b, "\x89PNG\r\n\x1a\n")) return null;
    const w = std.mem.readInt(u32, b[16..20], .big);
    const h = std.mem.readInt(u32, b[20..24], .big);
    if (w == 0 or h == 0 or w > 20_000 or h > 20_000) return null;
    return .{ @floatFromInt(w), @floatFromInt(h) };
}

pub const Shot = struct {
    id: u32,
    kind: Kind,
    source: []const u8,
    state: std.atomic.Value(State) = .init(.waiting),
    png: []const u8 = "",
    /// Used instead of `png` when nothing could make one.
    drawn: ?canvas.Canvas = null,
    /// In its own pixels.
    w: f32 = 0,
    h: f32 = 0,
    /// The size it wants to be shown at.
    wide: f32 = 0,
    tall: f32 = 0,
    sent: bool = false,
    /// Make it exactly this large, if not 0.
    fit: [2]u32 = .{ 0, 0 },
    used: u64 = 0,
    thread: ?std.Thread = null,
    /// From the web: what came, what it is, and the program that gets it.
    body: []const u8 = "",
    real: Kind = .png,
    dark: bool = false,
    child: std.atomic.Value(i32) = .init(0),

    const State = enum(u8) { waiting, working, ready, failed };

    pub fn ready(s: *const Shot) bool {
        return s.state.load(.acquire) == .ready;
    }
    pub fn failed(s: *const Shot) bool {
        return s.state.load(.acquire) == .failed;
    }
    /// Give it to the terminal, once.
    pub fn send(s: *Shot, t: *term.Term) !void {
        if (s.sent) return;
        if (s.drawn) |*c| try t.upload(s.id, c) else try t.uploadPng(s.id, s.png);
        s.sent = true;
    }
};

/// A picture as it was found.
pub const Source = struct {
    kind: Kind,
    bytes: []const u8,
    key: u64,

    pub fn of(kind: Kind, bytes: []const u8) Source {
        return .{ .kind = kind, .bytes = bytes, .key = std.hash.Wyhash.hash(@backingInt(kind), bytes) };
    }
};

pub const Store = struct {
    gpa: Allocator,
    io: Io,
    wake: i32 = -1,
    shots: std.AutoHashMapUnmanaged(u64, *Shot) = .empty,
    /// Counts pictures that became ready, so that layouts can be redone.
    done: std.atomic.Value(u32) = .init(0),
    seen: u32 = 0,
    clock: u64 = 0,
    next_id: u32 = 500_000,
    /// `clock` at the last `trim`.
    mark: u64 = 0,
    /// Drawings can have other colours for a dark background.
    dark: bool = false,
    closing: std.atomic.Value(bool) = .init(false),

    const most_running = 4;
    const most_kept = 160;
    /// Pages are large, in the terminal too.
    const most_pages = 6;

    pub fn deinit(s: *Store) void {
        // Do not wait for slow servers.
        s.closing.store(true, .seq_cst);
        var on = s.shots.valueIterator();
        while (on.next()) |x| {
            const pid = x.*.child.load(.seq_cst);
            if (pid > 0) _ = linux.kill(pid, .TERM);
        }
        var it = s.shots.valueIterator();
        while (it.next()) |x| s.free(x.*);
        s.shots.deinit(s.gpa);
    }
    fn free(s: *Store, x: *Shot) void {
        if (x.thread) |t| t.join();
        s.gpa.free(x.source);
        s.gpa.free(x.body);
        s.gpa.free(x.png);
        if (x.drawn) |*c| c.deinit();
        s.gpa.destroy(x);
    }

    /// The picture for these bytes; it may still be on its way.
    pub fn get(s: *Store, p: Source) ?*Shot {
        return s.find(s.keyOf(p), p.kind, p.bytes, .{ 0, 0 });
    }
    fn keyOf(s: *const Store, p: Source) u64 {
        return p.key +% @intFromBool(s.dark and (p.kind == .svg or p.kind == .web));
    }
    /// The same picture made for a size, so that the terminal has nothing to
    /// scale. Null until it is there.
    pub fn sized(s: *Store, p: Source, w: f32, h: f32) ?*Shot {
        const whole = s.get(p) orelse return null;
        if (!whole.ready()) return null;
        if (@abs(whole.w - w) < 1 and @abs(whole.h - h) < 1) return whole;
        const fit = [2]u32{ @intFromFloat(@max(@round(w), 1)), @intFromFloat(@max(@round(h), 1)) };
        const key = std.hash.Wyhash.hash(s.keyOf(p), std.mem.asBytes(&fit));
        const vector = whole.real == .svg;
        const x = s.find(key, if (vector) .svg else .png, if (!vector) whole.png else if (p.kind == .web) whole.body else p.bytes, fit) orelse return null;
        return if (x.ready()) x else null;
    }

    fn find(s: *Store, key: u64, kind: Kind, bytes: []const u8, fit: [2]u32) ?*Shot {
        if (bytes.len == 0 or bytes.len > 96 << 20) return null;
        const e = s.shots.getOrPut(s.gpa, key) catch return null;
        if (!e.found_existing) {
            const x = s.add(kind, bytes, fit) catch {
                _ = s.shots.removeByPtr(e.key_ptr);
                return null;
            };
            e.value_ptr.* = x;
        }
        const x = e.value_ptr.*;
        s.clock += 1;
        x.used = s.clock;
        if (x.state.load(.acquire) == .waiting) s.start(x);
        return x;
    }

    /// A page of a PDF file, `size` large. `k` stands for all of that.
    pub fn page(s: *Store, k: u64, path: []const u8, n: usize, size: [2]u32) ?*Shot {
        var tmp: [Io.Dir.max_path_bytes + 32]u8 = undefined;
        return s.find(k, .pdf, std.fmt.bufPrint(&tmp, "{d}\n{s}", .{ n, path }) catch return null, size);
    }
    /// One that was asked for before, if it is still here.
    pub fn kept(s: *Store, k: u64) ?*Shot {
        const x = s.shots.get(k) orelse return null;
        s.clock += 1;
        x.used = s.clock;
        return x;
    }

    fn add(s: *Store, kind: Kind, bytes: []const u8, fit: [2]u32) !*Shot {
        const x = try s.gpa.create(Shot);
        errdefer s.gpa.destroy(x);
        s.next_id += 1;
        x.* = .{ .id = s.next_id, .kind = kind, .source = try s.gpa.dupe(u8, bytes), .fit = fit, .real = kind, .dark = s.dark };
        if (kind == .png and fit[0] == 0) {
            std.mem.swap([]const u8, &x.png, &x.source);
            if (pngSize(x.png)) |q| {
                x.w = q[0];
                x.h = q[1];
                x.wide = x.w;
                x.tall = x.h;
                x.state.store(.ready, .release);
            } else x.state.store(.failed, .release);
        }
        return x;
    }

    fn start(s: *Store, x: *Shot) void {
        var running: usize = 0;
        var it = s.shots.valueIterator();
        while (it.next()) |o| running += @intFromBool(o.*.state.load(.acquire) == .working);
        if (running >= most_running) return; // asked for again on the next draw
        x.state.store(.working, .release);
        x.thread = std.Thread.spawn(.{}, work, .{ s, x }) catch {
            x.state.store(.failed, .release);
            return;
        };
    }

    fn work(s: *Store, x: *Shot) void {
        const ok = if (s.convert(x)) |_| true else |_| x.fit[0] == 0 and s.fallback(x);
        x.state.store(if (ok) .ready else .failed, .release);
        _ = s.done.fetchAdd(1, .release);
        _ = linux.write(s.wake, std.mem.asBytes(&@as(u64, 1)), 8);
    }

    fn drawPage(s: *Store, x: *Shot) !void {
        const cut = std.mem.findScalar(u8, x.source, '\n').?;
        const n = x.source[0..cut];
        var w: [16]u8 = undefined;
        var h: [16]u8 = undefined;
        const r = try std.process.run(s.gpa, s.io, .{
            .argv = &.{ "pdftoppm", "-png", "-singlefile", "-f", n, "-l", n, "-scale-to-x", try std.fmt.bufPrint(&w, "{d}", .{x.fit[0]}), "-scale-to-y", try std.fmt.bufPrint(&h, "{d}", .{x.fit[1]}), x.source[cut + 1 ..] },
            .stdout_limit = .limited(256 << 20),
            .stderr_limit = .limited(1 << 20),
        });
        errdefer s.gpa.free(r.stdout);
        s.gpa.free(r.stderr);
        const got = pngSize(r.stdout) orelse return error.NoPicture;
        x.png = r.stdout;
        x.w = got[0];
        x.h = got[1];
        x.wide = x.w;
        x.tall = x.h;
    }

    /// Ask the server for it. Only its first bytes say what it is.
    fn fetch(s: *Store, x: *Shot) !void {
        var child = try std.process.spawn(s.io, .{
            // The first word keeps the settings of the user's own requests out.
            .argv = &.{ "curl", "-q", "--silent", "--fail", "--location", "--max-redirs", "5", "--proto", "=http,https", "--proto-redir", "=http,https", "--connect-timeout", "8", "--max-time", "25", "--max-filesize", "20000000", "--compressed", "--globoff", "--url", x.source },
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        });
        defer child.kill(s.io);
        x.child.store(@intCast(child.id.?), .seq_cst);
        defer x.child.store(0, .seq_cst);
        if (s.closing.load(.seq_cst)) return error.Closing;
        var buf: [4096]u8 = undefined;
        var r = child.stdout.?.reader(s.io, &buf);
        x.body = try r.interface.allocRemaining(s.gpa, .limited(24 << 20));
        x.child.store(0, .seq_cst);
        const ended = try child.wait(s.io);
        if (!ended.success()) return error.NoPicture;
        x.real = sniff(x.body) orelse return error.NoPicture;
    }

    fn convert(s: *Store, x: *Shot) !void {
        if (x.kind == .pdf) return s.drawPage(x);
        if (x.kind == .web) try s.fetch(x);
        const kind = x.real;
        const own_bytes = if (x.kind == .web) x.body else x.source;
        const changed = if (kind == .svg) try themed(s.gpa, own_bytes, x.dark) else null;
        defer if (changed) |b| s.gpa.free(b);
        const bytes = changed orelse own_bytes;
        if (x.kind == .web and kind == .png) {
            const q = pngSize(bytes) orelse return error.NoPicture;
            x.png = bytes;
            x.body = "";
            x.w = q[0];
            x.h = q[1];
            x.wide = x.w;
            x.tall = x.h;
            return;
        }
        const from = try std.fmt.allocPrint(s.gpa, "{s}:-[0]", .{@tagName(kind)});
        defer s.gpa.free(from);
        const some = x.fit[0] > 0;
        const size = if (some) try std.fmt.allocPrint(s.gpa, "{d}x{d}", .{ x.fit[0], x.fit[1] }) else try s.gpa.dupe(u8, "1600x1600");
        defer s.gpa.free(size);
        const exact = try std.fmt.allocPrint(s.gpa, "{s}{s}", .{ if (some) size else "2400x2400", if (some) "!" else ">" });
        defer s.gpa.free(exact);
        const svg_args = [_][]const u8{ "magick", "-background", "none", "-size", size, "svg:-", "-resize", exact, "png:-" };
        const args = [_][]const u8{ "magick", from, "-auto-orient", "-resize", exact, "png:-" };
        var child = try std.process.spawn(s.io, .{ .argv = if (kind == .svg) &svg_args else &args, .stdin = .pipe, .stdout = .pipe, .stderr = .ignore });
        defer child.kill(s.io);
        child.stdin.?.writeStreamingAll(s.io, bytes) catch {};
        child.stdin.?.close(s.io);
        child.stdin = null;
        var buf: [4096]u8 = undefined;
        var r = child.stdout.?.reader(s.io, &buf);
        const png = try r.interface.allocRemaining(s.gpa, .limited(96 << 20));
        errdefer s.gpa.free(png);
        const got = pngSize(png) orelse return error.NoPicture;
        x.png = png;
        x.w = got[0];
        x.h = got[1];
        const own = if (kind == .svg) gfx.svgSize(bytes) else null;
        x.wide = if (own) |o| o[0] else x.w;
        x.tall = x.wide * x.h / x.w;
    }

    /// Without ImageMagick, plain SVG files can still be drawn here.
    fn fallback(s: *Store, x: *Shot) bool {
        if (x.real != .svg) return false;
        const bytes = if (x.kind == .web) x.body else x.source;
        const own = gfx.svgSize(bytes) orelse .{ 256, 256 };
        const c = gfx.svg(s.gpa, bytes, 1024, .hex(0x808080)) catch return false;
        x.drawn = c;
        x.w = 1024;
        x.h = 1024;
        x.wide = @max(own[0], own[1]);
        x.tall = x.wide;
        return true;
    }

    /// True when something became ready since the last call.
    pub fn news(s: *Store) bool {
        const n = s.done.load(.acquire);
        defer s.seen = n;
        return n != s.seen;
    }

    /// The terminal lost its pictures.
    pub fn unsent(s: *Store) void {
        var it = s.shots.valueIterator();
        while (it.next()) |x| x.*.sent = false;
    }

    /// Let go of what has not been shown for long.
    pub fn trim(s: *Store, t: *term.Term) !void {
        defer s.mark = s.clock;
        while (true) {
            var n: usize = 0;
            var old: ?u64 = null;
            var used: u64 = s.mark + 1; // what shows now stays
            var it = s.shots.iterator();
            while (it.next()) |e| {
                const x = e.value_ptr.*;
                if (x.kind != .pdf) continue;
                n += 1;
                if (x.used < used and x.state.load(.acquire) != .working) {
                    used = x.used;
                    old = e.key_ptr.*;
                }
            }
            if (n <= most_pages) break;
            const x = s.shots.fetchRemove(old orelse break).?.value;
            if (x.sent) try t.removeImage(x.id);
            s.free(x);
        }
        while (s.shots.count() > most_kept) {
            var old: ?u64 = null;
            var used: u64 = std.math.maxInt(u64);
            var it = s.shots.iterator();
            while (it.next()) |e| if (e.value_ptr.*.used < used and e.value_ptr.*.state.load(.acquire) != .working) {
                used = e.value_ptr.*.used;
                old = e.key_ptr.*;
            };
            const x = s.shots.fetchRemove(old orelse return).?.value;
            if (x.sent) try t.removeImage(x.id);
            s.free(x);
        }
    }
};

test "kinds and sizes" {
    const t = std.testing;
    const two = "<style>a{x}@media (prefers-color-scheme: dark) { a{y} }@media print{b{}}</style>";
    for ([_][]const u8{ "<style>a{x}@media print{b{}}</style>", "<style>a{x} a{y} @media print{b{}}</style>" }, 0..) |want, i| {
        const got = (try themed(t.allocator, two, i == 1)).?;
        defer t.allocator.free(got);
        try t.expectEqualStrings(want, got);
    }
    try t.expectEqual(Kind.svg, sniff("\n<?xml version='1.0'?><!-- x --><svg/>").?);
    try t.expectEqual(Kind.webp, sniff("RIFF1234WEBPVP8 ").?);
    try t.expectEqual(null, sniff("<!DOCTYPE html><html>"));
    try t.expectEqual(null, sniff(""));
    try t.expectEqual(Kind.jpeg, kindOf("a/b.JPG").?);
    try t.expectEqual(null, kindOf("svg"));
    try t.expectEqual(null, pngSize("\x89PNG"));
    var s: Store = .{ .gpa = t.allocator, .io = t.io };
    defer s.deinit();
    const x = s.get(.of(.svg, "<svg width='40' height='20' viewBox='0 0 4 2'><rect width='4' height='2'/></svg>")).?;
    while (!x.ready() and !x.failed()) try t.io.sleep(.fromMilliseconds(2), .awake);
    try t.expect(x.ready());
    try t.expectEqual(40, x.wide);
    try t.expect(s.news() and !s.news());
    try t.expect(s.get(.of(.png, "not a picture")).?.failed());
}
