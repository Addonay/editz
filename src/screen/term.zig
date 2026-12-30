//! Raw terminal I/O: input decoding (including the kitty keyboard protocol),
//! a diffed text grid and the kitty graphics protocol.
const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const canvas = @import("canvas.zig");
const Canvas = canvas.Canvas;
const Color = canvas.Color;

/// Keys without a character live above Unicode.
pub const key = struct {
    pub const left_alt: u21 = 57443;
    pub const right_alt: u21 = 57449;
    pub const left_ctrl: u21 = 57442;
    pub const right_ctrl: u21 = 57448;
    pub const up: u21 = 0x110001;
    pub const down: u21 = 0x110002;
    pub const right: u21 = 0x110003;
    pub const left: u21 = 0x110004;
    pub const home: u21 = 0x110005;
    pub const end: u21 = 0x110006;
    pub const page_up: u21 = 0x110007;
    pub const page_down: u21 = 0x110008;
    pub const insert: u21 = 0x110009;
    pub const delete: u21 = 0x11000a;
    pub const f1: u21 = 0x110010; // up to f12
    pub const enter: u21 = '\r';
    pub const tab: u21 = '\t';
    pub const escape: u21 = 0x1b;
    pub const backspace: u21 = 0x7f;
};

pub const Mods = packed struct(u3) {
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,

    pub fn none(m: Mods) bool {
        return @as(u3, @bitCast(m)) == 0;
    }
};

pub const Mouse = struct {
    x: f32,
    y: f32,
    kind: enum { move, press, release, wheel_up, wheel_down, wheel_left, wheel_right },
    button: enum { left, middle, right, none } = .none,
    mods: Mods = .{},
};

pub const Event = union(enum) {
    /// Typed characters; borrowed until the next `poll`.
    text: []const u8,
    paste: []const u8,
    key: struct { code: u21, mods: Mods = .{} },
    /// A key such as Ctrl alone. Only while keys are watched, as `released`.
    held: u21,
    released: u21,
    /// Pixel (or cell, see `Term.pixel_mouse`) coordinates.
    mouse: Mouse,
    focus: bool,
    /// Terminal answers to the startup probe.
    graphics: struct { id: u32, ok: bool },
    background: Color,
    foreground: Color,
    cursor_color: Color,
    cell_size: struct { w: f32, h: f32 },
    pixel_mouse: bool,
    device_attributes,
};

pub const Style = struct {
    fg: Color,
    bg: ?Color = null,
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    /// A wavy line below, where the terminal can draw one.
    curl: ?Color = null,
    strike: bool = false,
};

pub const Cell = struct {
    /// 0 marks the right half of a wide character.
    cp: u21 = ' ',
    /// Combining mark drawn on top.
    mark: u21 = 0,
    style: Style = .{ .fg = .hex(0) },

    fn eql(a: Cell, b: Cell) bool {
        if (a.cp != b.cp or a.mark != b.mark or !std.meta.eql(a.style.bg, b.style.bg)) return false;
        if (a.cp == ' ' and !a.style.underline and !b.style.underline and a.style.curl == null and b.style.curl == null) return true;
        return std.meta.eql(a.style, b.style);
    }
};

const enter_seq = "\x1b[22;2t\r\x1b[K\x1b[?1049h\x1b[?25l\x1b[?7l\x1b[?1003h\x1b[?1006h\x1b[?1004h\x1b[?2004h\x1b[>1u\x1b[6 q\x1b[2J";
const plain_seq = "\x1b]111\x1b\\\x1b]112\x1b\\";
const leave_seq = "\x1b[23;2t\x1b]22;text\x1b\\\x1b[?2026l\x1b_Ga=d,d=A,q=2\x1b\\\x1b[<u\x1b[?2004l\x1b[?1004l\x1b[?1016l\x1b[?1006l\x1b[?1003l\x1b[?7h\x1b[0 q\x1b[?25h\x1b[0m\x1b[?1049l";

var saved: ?posix.termios = null;
/// The window's colours were changed and need putting back.
var recolored: std.atomic.Value(bool) = .init(false);

/// Set by SIGTERM and SIGHUP, so unsaved work can be rescued first.
pub var asked_to_quit: std.atomic.Value(bool) = .init(false);

/// Async-signal-safe; also called on panic.
/// Keys are told apart in full, which has to be ended.
var watched: std.atomic.Value(bool) = .init(false);

pub fn restore() void {
    const t = saved orelse return;
    saved = null;
    if (watched.load(.monotonic)) _ = linux.write(1, "\x1b[<u", 4);
    _ = linux.write(1, leave_seq, leave_seq.len);
    if (recolored.load(.monotonic)) _ = linux.write(1, plain_seq, plain_seq.len);
    _ = linux.tcsetattr(0, .FLUSH, &t);
}

fn onCrash(sig: posix.SIG) callconv(.c) void {
    restore();
    linux.exit_group(128 + @as(i32, @intCast(@backingInt(sig))));
}
fn onQuit(_: posix.SIG) callconv(.c) void {
    asked_to_quit.store(true, .release);
}
fn onResize(_: posix.SIG) callconv(.c) void {}

pub const Term = struct {
    /// Also end `poll` when this can be read.
    wake: i32 = -1,
    /// What the window is called, as a hash.
    titled: u64 = 0,
    io: Io,
    gpa: Allocator,
    out: Io.Writer.Allocating,
    cols: usize = 0,
    rows: usize = 0,
    cw: f32 = 8,
    ch: f32 = 18,
    /// How wide the window is, or 0 when the terminal does not say.
    wide: f32 = 0,
    /// Cell size as reported by the terminal, preferred over the ioctl.
    reported: bool = false,
    pixel_mouse: bool = false,
    /// The terminal can read files we drop in /dev/shm (i.e. it is local).
    files: bool = false,
    graphics: bool = false,
    /// The screen was erased, and every picture with it.
    wiped: bool = false,
    truecolor: bool = true,
    /// What the mouse pointer looks like.
    shape: []const u8 = "",
    background: Color = .hex(0x101014),
    /// The terminal reports its background, so it can change it too.
    recolor: bool = false,
    /// Painted into cells without a background of their own.
    base: ?Color = null,
    foreground: ?Color = null,
    cursor_color: ?Color = null,
    front: []Cell = &.{},
    back: []Cell = &.{},
    in: std.ArrayList(u8) = .empty,
    at: usize = 0,
    /// When the last input arrived.
    came: i64 = 0,
    /// A lone Escape may be the start of a sequence; give it one more poll.
    stale: bool = false,
    seq: u32 = 0,

    pub fn init(io: Io, gpa: Allocator) !Term {
        const orig = try posix.tcgetattr(0);
        var raw = orig;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.ISIG = false;
        raw.lflag.IEXTEN = false;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        raw.cc[@backingInt(posix.V.MIN)] = 0;
        raw.cc[@backingInt(posix.V.TIME)] = 0;
        try posix.tcsetattr(0, .FLUSH, raw);
        saved = orig;
        const quit: posix.Sigaction = .{ .handler = .{ .handler = onQuit }, .mask = posix.sigemptyset(), .flags = 0 };
        for ([_]posix.SIG{ .TERM, .HUP, .INT }) |s| posix.sigaction(s, &quit, null);
        const size: posix.Sigaction = .{ .handler = .{ .handler = onResize }, .mask = posix.sigemptyset(), .flags = 0 };
        posix.sigaction(.WINCH, &size, null);
        const crash: posix.Sigaction = .{ .handler = .{ .handler = onCrash }, .mask = posix.sigemptyset(), .flags = 0 };
        // Builds without std's crash handler still get their terminal back.
        if (!std.options.enable_segfault_handler)
            for ([_]posix.SIG{ .SEGV, .ILL, .FPE, .ABRT }) |s| posix.sigaction(s, &crash, null);
        var t: Term = .{ .io = io, .gpa = gpa, .out = .init(gpa) };
        _ = try t.resize();
        return t;
    }

    pub fn deinit(t: *Term) void {
        restore();
        t.out.deinit();
        t.in.deinit(t.gpa);
        t.gpa.free(t.front);
        t.gpa.free(t.back);
    }

    /// Ask what the terminal can do. Must run before `enter`.
    pub fn probe(t: *Term) !void {
        const w = &t.out.writer;
        const none: Path = .{ .buf = undefined, .len = 0 };
        const path = t.shmFile(&.{ 0, 0, 0, 255 }) catch none;
        defer if (path.len > 0) Io.Dir.deleteFileAbsolute(t.io, path.slice()) catch {};
        try w.writeAll("\x1b_Gi=901,s=1,v=1,a=q,t=t,f=32;");
        try w.printBase64(path.slice());
        try w.writeAll("\x1b\\\x1b_Gi=902,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\");
        try w.writeAll("\x1b]10;?\x1b\\\x1b]11;?\x1b\\\x1b]12;?\x1b\\\x1b[16t\x1b[?1016$p\x1b[c");
        try t.send();
        // Every terminal answers DA1, so that ends the wait.
        const start = t.now();
        while (t.now() - start < 1500) {
            try t.poll(50);
            while (t.next()) |e| switch (e) {
                .graphics => |g| if (g.ok) {
                    t.graphics = true;
                    if (g.id == 901) t.files = true;
                },
                .background => |c| {
                    t.background = c;
                    t.recolor = true;
                },
                .foreground => |c| t.foreground = c,
                .cursor_color => |c| t.cursor_color = c,
                .cell_size => |s| t.setCell(s.w, s.h),
                .pixel_mouse => |on| t.pixel_mouse = on,
                .device_attributes => return,
                else => {},
            };
        }
    }

    pub fn setCell(t: *Term, w: f32, h: f32) void {
        t.cw = w;
        t.ch = h;
        t.reported = true;
    }

    /// Milliseconds on a steady clock.
    pub fn now(t: *const Term) i64 {
        return @intCast(@divFloor(Io.Clock.awake.now(t.io).nanoseconds, std.time.ns_per_ms));
    }

    /// Use nothing but characters. Mouse positions are then cells.
    pub fn useText(t: *Term) void {
        t.graphics = false;
        t.pixel_mouse = false;
        t.reported = true;
        t.cw = 8;
        t.ch = 16;
    }

    pub fn enter(t: *Term) !void {
        try t.out.writer.writeAll(enter_seq);
        if (t.pixel_mouse) try t.out.writer.writeAll("\x1b[?1016h");
        try t.send();
    }

    /// Name the window. Only what can be shown is sent.
    pub fn setTitle(t: *Term, s: []const u8) !void {
        const hash = std.hash.Wyhash.hash(1, s);
        if (t.titled == hash) return;
        t.titled = hash;
        const w = &t.out.writer;
        try w.writeAll("\x1b]2;");
        // A long name can be cut in the middle of a character.
        var i: usize = 0;
        while (i < s.len) {
            const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
            const good = n > 0 and i + n <= s.len and std.unicode.utf8ValidateSlice(s[i..][0..n]);
            const control = good and (s[i] < 0x20 or s[i] == 0x7f or (s[i] == 0xc2 and s[i + 1] < 0xa0));
            if (good and !control) try w.writeAll(s[i..][0..n]);
            i += if (good) n else 1;
        }
        try w.writeAll("\x1b\\");
    }

    /// Give the whole window a background and cursor colour; null restores
    /// the terminal's own. Terminals keep their transparency this way.
    pub fn setColors(t: *Term, bg: ?Color, cursor: ?Color) !void {
        t.base = if (t.recolor) null else bg;
        const w = &t.out.writer;
        if (t.recolor) {
            if (bg) |c| try w.print("\x1b]11;#{x:0>2}{x:0>2}{x:0>2}\x1b\\", .{ c.r, c.g, c.b }) else try w.writeAll("\x1b]111\x1b\\");
        }
        if (cursor) |c| try w.print("\x1b]12;#{x:0>2}{x:0>2}{x:0>2}\x1b\\", .{ c.r, c.g, c.b }) else try w.writeAll("\x1b]112\x1b\\");
        if (bg != null or cursor != null) recolored.store(true, .monotonic);
    }

    /// 1 to 6, as in DECSCUSR.
    pub fn setCursor(t: *Term, shape: u8) !void {
        try t.out.writer.print("\x1b[{d} q", .{shape});
    }

    /// Learn when keys are let go, and of keys such as Ctrl alone.
    pub fn watchKeys(t: *Term, on: bool) !void {
        if (watched.load(.monotonic) == on) return;
        watched.store(on, .monotonic);
        try t.out.writer.writeAll(if (on) "\x1b[>27u" else "\x1b[<u");
    }

    /// Change the mouse pointer to one of the names CSS has.
    pub fn setPointer(t: *Term, name: []const u8) !void {
        if (std.mem.eql(u8, name, t.shape)) return;
        t.shape = name;
        try t.out.writer.print("\x1b]22;{s}\x1b\\", .{name});
        try t.send();
    }

    /// Returns true when the size changed.
    pub fn resize(t: *Term) !bool {
        var ws: posix.winsize = undefined;
        if (linux.errno(linux.ioctl(1, linux.T.IOCGWINSZ, @intFromPtr(&ws))) != .SUCCESS or ws.col == 0) return false;
        var changed = false;
        if (t.graphics and ws.xpixel > 0 and ws.ypixel > 0) {
            // Integer division drops any padding the terminal counts in.
            const cw: f32 = @floatFromInt(ws.xpixel / ws.col);
            const ch: f32 = @floatFromInt(ws.ypixel / ws.row);
            t.wide = @floatFromInt(ws.xpixel);
            // Re-ask when the font size moves; until the answer, use the ioctl.
            if (!t.reported or @abs(cw - t.cw) > 1.5 or @abs(ch - t.ch) > 1.5) {
                changed = cw != t.cw or ch != t.ch;
                t.cw = cw;
                t.ch = ch;
                try t.out.writer.writeAll("\x1b[16t");
            }
        }
        if (ws.col == t.cols and ws.row == t.rows) return changed;
        t.cols = ws.col;
        t.rows = ws.row;
        t.gpa.free(t.front);
        t.front = &.{};
        t.gpa.free(t.back);
        t.back = &.{};
        t.front = try t.gpa.alloc(Cell, t.cols * t.rows);
        t.back = try t.gpa.alloc(Cell, t.cols * t.rows);
        @memset(t.front, .{});
        @memset(t.back, .{});
        // This also makes the terminal forget every picture.
        try t.out.writer.writeAll("\x1b[2J");
        t.wiped = true;
        return true;
    }

    // ---- text grid -------------------------------------------------------

    pub fn clear(t: *Term) void {
        @memset(t.back, .{});
    }

    pub fn cell(t: *Term, x: i32, y: i32) ?*Cell {
        if (x < 0 or y < 0 or x >= t.cols or y >= t.rows) return null;
        return &t.back[@as(usize, @intCast(y)) * t.cols + @as(usize, @intCast(x))];
    }

    /// Write up to `max` cells, ending in "…" when cut. Returns cells used.
    pub fn put(t: *Term, x: i32, y: i32, max: i32, style: Style, str: []const u8) i32 {
        return write(t, x, y, max, style, str);
    }
    /// Put text into anything that has a `cell` function.
    pub fn write(t: anytype, x: i32, y: i32, max: i32, style: Style, str: []const u8) i32 {
        const cut = width(str) > max;
        const limit = if (cut) max - 1 else max;
        var n: i32 = 0;
        var i: usize = 0;
        while (i < str.len) {
            const c = decodeChar(str[i..]);
            i += c.len;
            const w = charWidth(c.cp);
            if (w == 0) continue;
            if (n + w > limit) break;
            if (t.cell(x + n, y)) |p| p.* = .{ .cp = c.cp, .style = style };
            if (w == 2) if (t.cell(x + n + 1, y)) |p| {
                p.* = .{ .cp = 0, .style = style };
            };
            n += w;
        }
        if (cut and max > 0) {
            if (t.cell(x + n, y)) |p| p.* = .{ .cp = '…', .style = style };
            n += 1;
        }
        return n;
    }

    pub fn beginFrame(t: *Term) !void {
        try t.out.writer.writeAll("\x1b[?2026h\x1b[?25l");
    }

    pub fn endFrame(t: *Term, cursor: ?[2]i32) !void {
        const w = &t.out.writer;
        var style: ?Style = null;
        if (t.base) |c| for (t.back) |*x| if (x.style.bg == null) {
            x.style.bg = c;
        };
        for (0..t.rows) |y| {
            var at: ?usize = null;
            for (0..t.cols) |x| {
                const i = y * t.cols + x;
                const c = t.back[i];
                if (c.eql(t.front[i])) continue;
                t.front[i] = c;
                if (c.cp == 0) continue;
                if (at != x) try w.print("\x1b[{d};{d}H", .{ y + 1, x + 1 });
                if (style == null or !std.meta.eql(style.?, c.style)) {
                    const s = c.style;
                    try w.print("\x1b[0{s}{s}{s}", .{ if (s.bold) ";1" else "", if (s.italic) ";3" else "", if (s.underline) ";4" else "" });
                    if (s.strike) try w.writeAll(";9");
                    try t.color(38, s.fg);
                    if (s.curl) |q| if (t.graphics) try w.print(";4:3;58:2::{d}:{d}:{d}", .{ q.r, q.g, q.b }) else try w.writeAll(";4");
                    if (s.bg) |bg| try t.color(48, bg);
                    try w.writeByte('m');
                    style = s;
                }
                try w.printUnicodeCodepoint(c.cp);
                if (c.mark != 0) try w.printUnicodeCodepoint(c.mark);
                // Terminals disagree about odd characters; never trust the position after one.
                at = if (c.cp < 0x300 and c.mark == 0) x + 1 else null;
                // The other half of a wide character that was here is gone too.
                if (x + 1 < t.cols and t.back[i + 1].cp != 0 and t.front[i + 1].cp == 0) t.front[i + 1].cp = 1;
            }
        }
        if (cursor) |c| try w.print("\x1b[{d};{d}H\x1b[?25h", .{ c[1] + 1, c[0] + 1 });
        try w.writeAll("\x1b[?2026l");
        try t.send();
    }

    fn color(t: *Term, kind: u8, c: Color) !void {
        const w = &t.out.writer;
        if (t.truecolor) return w.print(";{d};2;{d};{d};{d}", .{ kind, c.r, c.g, c.b });
        return w.print(";{d};5;{d}", .{ kind, palette256(c) });
    }

    pub fn send(t: *Term) !void {
        defer t.out.clearRetainingCapacity();
        try Io.File.stdout().writeStreamingAll(t.io, t.out.written());
    }

    // ---- graphics --------------------------------------------------------

    const Path = struct {
        buf: [80]u8,
        len: usize,
        fn slice(p: *const Path) []const u8 {
            return p.buf[0..p.len];
        }
    };

    /// The name must contain "tty-graphics-protocol"; the terminal deletes it.
    fn shmFile(t: *Term, bytes: []const u8) !Path {
        var p: Path = .{ .buf = undefined, .len = 0 };
        t.seq += 1;
        // The name may be taken: containers can share this folder but not the
        // numbers of their processes.
        for (0..200) |_| {
            const name = try std.fmt.bufPrint(&p.buf, "/dev/shm/tty-graphics-protocol-editz-{d}-{d}", .{ linux.getpid(), t.seq });
            p.len = name.len;
            const f = Io.Dir.createFileAbsolute(t.io, name, .{ .exclusive = true, .permissions = .fromMode(0o600) }) catch |e| {
                if (e != error.PathAlreadyExists) return e;
                t.seq += 977;
                continue;
            };
            defer f.close(t.io);
            f.writeStreamingAll(t.io, bytes) catch |e| {
                Io.Dir.deleteFileAbsolute(t.io, name) catch {};
                return e;
            };
            return p;
        }
        return error.PathAlreadyExists;
    }

    /// Show `c` with its top-left at pixel (x, y), replacing image `id`.
    pub fn image(t: *Term, id: u32, z: i32, x: f32, y: f32, c: *const Canvas) !void {
        const w = &t.out.writer;
        const col = @floor(x / t.cw);
        const row = @floor(y / t.ch);
        try w.print("\x1b[{d};{d}H", .{ @as(u32, @intFromFloat(row)) + 1, @as(u32, @intFromFloat(col)) + 1 });
        const bytes = std.mem.sliceAsBytes(c.px);
        const X: u32 = @intFromFloat(x - col * t.cw);
        const Y: u32 = @intFromFloat(y - row * t.ch);
        // Without room for the file it goes over the wire.
        if (t.files) if (t.shmFile(bytes)) |path| {
            try w.print("\x1b_Ga=T,q=2,C=1,f=32,t=t,i={d},p=1,z={d},s={d},v={d},X={d},Y={d};", .{ id, z, c.w, c.h, X, Y });
            try w.printBase64(path.slice());
            try w.writeAll("\x1b\\");
            return;
        } else |_| {};
        // Remote terminal: zlib over the wire, in 4 KiB chunks.
        var packed_bytes: Io.Writer.Allocating = try .initCapacity(t.gpa, 4096);
        defer packed_bytes.deinit();
        const window = try t.gpa.alloc(u8, std.compress.flate.max_window_len * 2);
        defer t.gpa.free(window);
        var z_stream: std.compress.flate.Compress = try .init(&packed_bytes.writer, window, .zlib, .fastest);
        try z_stream.writer.writeAll(bytes);
        try z_stream.finish();
        const data = packed_bytes.written();
        var i: usize = 0;
        while (i < data.len) : (i += 3072) {
            const part = data[i..@min(i + 3072, data.len)];
            const more = @intFromBool(i + 3072 < data.len);
            if (i == 0) {
                try w.print("\x1b_Ga=T,q=2,C=1,f=32,o=z,t=d,i={d},p=1,z={d},s={d},v={d},X={d},Y={d},m={d};", .{ id, z, c.w, c.h, X, Y, more });
            } else try w.print("\x1b_Gm={d};", .{more});
            try w.printBase64(part);
            try w.writeAll("\x1b\\");
        }
    }

    /// Let the terminal decode a PNG file and fit it into a box of cells.
    pub fn png(t: *Term, id: u32, z: i32, x: i32, y: i32, cols: i32, rows: i32, path: []const u8) !void {
        const w = &t.out.writer;
        try w.print("\x1b[{d};{d}H\x1b_Ga=T,q=2,C=1,f=100,t=f,i={d},p=1,z={d},c={d},r={d};", .{ y + 1, x + 1, id, z, cols, rows });
        try w.printBase64(path);
        try w.writeAll("\x1b\\");
    }

    /// Send a picture without showing it yet; needs `files`.
    pub fn upload(t: *Term, id: u32, c: *const Canvas) !void {
        var head: [80]u8 = undefined;
        try t.sendFile(std.mem.sliceAsBytes(c.px), try std.fmt.bufPrint(&head, "a=t,q=2,f=32,i={d},s={d},v={d}", .{ id, c.w, c.h }));
    }
    /// The same for the contents of a PNG file.
    pub fn uploadPng(t: *Term, id: u32, bytes: []const u8) !void {
        var head: [80]u8 = undefined;
        try t.sendFile(bytes, try std.fmt.bufPrint(&head, "a=t,q=2,f=100,i={d}", .{id}));
    }
    fn sendFile(t: *Term, bytes: []const u8, head: []const u8) !void {
        const w = &t.out.writer;
        if (t.shmFile(bytes)) |path| {
            try w.print("\x1b_G{s},t=t;", .{head});
            try w.printBase64(path.slice());
            return w.writeAll("\x1b\\");
        } else |_| {}
        var i: usize = 0;
        while (i < bytes.len) : (i += 3072) {
            const more = @intFromBool(i + 3072 < bytes.len);
            if (i == 0) try w.print("\x1b_G{s},t=d,m={d};", .{ head, more }) else try w.print("\x1b_Gm={d};", .{more});
            try w.printBase64(bytes[i..@min(i + 3072, bytes.len)]);
            try w.writeAll("\x1b\\");
        }
    }
    /// Show rows `sy` to `sy + sh` of an uploaded picture in a box of cells.
    pub fn placePart(t: *Term, id: u32, p: u32, z: i32, x: f32, y: f32, cols: u32, rows: u32, sx: u32, sy: u32, sw: u32, sh: u32) !void {
        const col = @floor(x / t.cw);
        const row = @floor(y / t.ch);
        try t.out.writer.print("\x1b[{d};{d}H\x1b_Ga=p,q=2,C=1,i={d},p={d},z={d},x={d},y={d},w={d},h={d},X={d},Y={d}", .{ @as(u32, @intFromFloat(row)) + 1, @as(u32, @intFromFloat(col)) + 1, id, p, z, sx, sy, sw, sh, @as(u32, @intFromFloat(x - col * t.cw)), @as(u32, @intFromFloat(y - row * t.ch)) });
        if (cols > 0) try t.out.writer.print(",c={d},r={d}", .{ cols, rows });
        try t.out.writer.writeAll("\x1b\\");
    }
    /// Show an uploaded picture; the same `p` again moves it.
    pub fn place(t: *Term, id: u32, p: u32, z: i32, x: f32, y: f32) !void {
        const col = @floor(x / t.cw);
        const row = @floor(y / t.ch);
        try t.out.writer.print("\x1b[{d};{d}H\x1b_Ga=p,q=2,C=1,i={d},p={d},z={d},X={d},Y={d}\x1b\\", .{ @as(u32, @intFromFloat(row)) + 1, @as(u32, @intFromFloat(col)) + 1, id, p, z, @as(u32, @intFromFloat(x - col * t.cw)), @as(u32, @intFromFloat(y - row * t.ch)) });
    }
    pub fn unplace(t: *Term, id: u32, p: u32) !void {
        try t.out.writer.print("\x1b_Ga=d,d=i,i={d},p={d},q=2\x1b\\", .{ id, p });
    }

    pub fn removeImage(t: *Term, id: u32) !void {
        try t.out.writer.print("\x1b_Ga=d,d=I,i={d},q=2\x1b\\", .{id});
    }

    // ---- input -----------------------------------------------------------

    /// Wait up to `ms` for input. Invalidates text from earlier events.
    pub fn poll(t: *Term, ms: i32) !void {
        const left = t.in.items.len - t.at;
        std.mem.copyForwards(u8, t.in.items[0..left], t.in.items[t.at..]);
        t.in.items.len = left;
        t.at = 0;
        const waiting = left > 0;
        var fds = [_]linux.pollfd{ .{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }, .{ .fd = t.wake, .events = linux.POLL.IN, .revents = 0 } };
        const r = linux.poll(&fds, 2, if (waiting) @min(ms, 30) else ms);
        if (linux.errno(r) != .SUCCESS) return; // a signal: let the caller look around
        // Nothing more came, or only news from the background.
        if (r == 0 or fds[0].revents == 0) {
            if (waiting and t.now() - t.came >= 25) t.stale = true;
            return;
        }
        t.came = t.now();
        if (fds[0].revents & linux.POLL.IN == 0) return error.TerminalClosed;
        while (t.in.items.len < 64 << 20) {
            try t.in.ensureUnusedCapacity(t.gpa, 64 * 1024);
            const n = try posix.read(0, t.in.unusedCapacitySlice());
            t.in.items.len += n;
            if (n == 0) break;
        }
    }

    pub fn next(t: *Term) ?Event {
        while (t.at < t.in.items.len) {
            const b = t.in.items[t.at..];
            const used, const ev = decode(b);
            if (used == 0) {
                if (!t.stale) return null;
                // Nothing followed: a lone Escape, or a broken sequence to drop.
                t.stale = false;
                t.at = t.in.items.len;
                return if (b.len == 1 and b[0] == 0x1b) .{ .key = .{ .code = key.escape } } else null;
            }
            t.at += used;
            t.stale = false;
            if (ev) |e| return e;
        }
        return null;
    }
};

/// Nearest entry of the xterm 256-colour cube or grey ramp.
fn palette256(c: Color) u8 {
    const steps = [_]i32{ 0, 95, 135, 175, 215, 255 };
    var idx: [3]u8 = undefined;
    var cube_err: i32 = 0;
    const v = [3]i32{ c.r, c.g, c.b };
    for (v, &idx) |x, *out| {
        var best: usize = 0;
        for (steps, 0..) |s, i| if (@abs(s - x) < @abs(steps[best] - x)) {
            best = i;
        };
        out.* = @intCast(best);
        cube_err += (steps[best] - x) * (steps[best] - x);
    }
    const avg = @divTrunc(v[0] + v[1] + v[2], 3);
    const g = std.math.clamp(@divTrunc(avg - 3, 10), 0, 23);
    var grey_err: i32 = 0;
    for (v) |x| grey_err += (8 + 10 * g - x) * (8 + 10 * g - x);
    if (grey_err <= cube_err) return @intCast(232 + g);
    return 16 + 36 * idx[0] + 6 * idx[1] + idx[2];
}

// ---- characters ----------------------------------------------------------

pub const Char = struct { cp: u21, len: usize };

/// Decode one character; a byte that is not UTF-8 becomes U+FFFD, length 1.
pub fn decodeChar(s: []const u8) Char {
    if (s[0] < 0x80) return .{ .cp = s[0], .len = 1 };
    const bad: Char = .{ .cp = 0xfffd, .len = 1 };
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return bad;
    if (n > s.len) return bad;
    return .{ .cp = std.unicode.utf8Decode(s[0..n]) catch return bad, .len = n };
}

pub fn charWidth(cp: u21) i32 {
    if (cp < 0x300) return 1;
    const zero = [_][2]u21{ .{ 0x300, 0x36f }, .{ 0x483, 0x489 }, .{ 0x591, 0x5bd }, .{ 0x610, 0x61a }, .{ 0x64b, 0x65f }, .{ 0x93c, 0x93c }, .{ 0x941, 0x948 }, .{ 0x94d, 0x94d }, .{ 0xe31, 0xe31 }, .{ 0xe34, 0xe3a }, .{ 0xe47, 0xe4e }, .{ 0x1ab0, 0x1aff }, .{ 0x1dc0, 0x1dff }, .{ 0x200b, 0x200f }, .{ 0x202a, 0x202e }, .{ 0x2060, 0x2064 }, .{ 0x20d0, 0x20ff }, .{ 0xfe00, 0xfe0f }, .{ 0xfe20, 0xfe2f }, .{ 0xfeff, 0xfeff }, .{ 0x1f3fb, 0x1f3ff }, .{ 0xe0000, 0xe0fff } };
    for (zero) |r| if (cp >= r[0] and cp <= r[1]) return 0;
    const wide = [_][2]u21{ .{ 0x1100, 0x115f }, .{ 0x231a, 0x231b }, .{ 0x23e9, 0x23ec }, .{ 0x23f0, 0x23f0 }, .{ 0x23f3, 0x23f3 }, .{ 0x25fd, 0x25fe }, .{ 0x2614, 0x2615 }, .{ 0x2648, 0x2653 }, .{ 0x267f, 0x267f }, .{ 0x2693, 0x2693 }, .{ 0x26a1, 0x26a1 }, .{ 0x26aa, 0x26ab }, .{ 0x26bd, 0x26be }, .{ 0x26c4, 0x26c5 }, .{ 0x26ce, 0x26ce }, .{ 0x26d4, 0x26d4 }, .{ 0x26ea, 0x26ea }, .{ 0x26f2, 0x26f3 }, .{ 0x26f5, 0x26f5 }, .{ 0x26fa, 0x26fa }, .{ 0x26fd, 0x26fd }, .{ 0x2705, 0x2705 }, .{ 0x270a, 0x270b }, .{ 0x2728, 0x2728 }, .{ 0x274c, 0x274c }, .{ 0x274e, 0x274e }, .{ 0x2753, 0x2755 }, .{ 0x2757, 0x2757 }, .{ 0x2795, 0x2797 }, .{ 0x27b0, 0x27b0 }, .{ 0x27bf, 0x27bf }, .{ 0x2b1b, 0x2b1c }, .{ 0x2b50, 0x2b50 }, .{ 0x2b55, 0x2b55 }, .{ 0x2e80, 0x303e }, .{ 0x3041, 0x33ff }, .{ 0x3400, 0x4dbf }, .{ 0x4e00, 0x9fff }, .{ 0xa000, 0xa4cf }, .{ 0xa960, 0xa97f }, .{ 0xac00, 0xd7a3 }, .{ 0xf900, 0xfaff }, .{ 0xfe30, 0xfe6f }, .{ 0xff00, 0xff60 }, .{ 0xffe0, 0xffe6 }, .{ 0x1f004, 0x1f004 }, .{ 0x1f0cf, 0x1f0cf }, .{ 0x1f18e, 0x1f18e }, .{ 0x1f191, 0x1f19a }, .{ 0x1f200, 0x1f320 }, .{ 0x1f32d, 0x1f335 }, .{ 0x1f337, 0x1f37c }, .{ 0x1f37e, 0x1f393 }, .{ 0x1f3a0, 0x1f3ca }, .{ 0x1f3cf, 0x1f3d3 }, .{ 0x1f3e0, 0x1f3f0 }, .{ 0x1f3f4, 0x1f3f4 }, .{ 0x1f3f8, 0x1f43e }, .{ 0x1f440, 0x1f440 }, .{ 0x1f442, 0x1f4fc }, .{ 0x1f4ff, 0x1f53d }, .{ 0x1f54b, 0x1f567 }, .{ 0x1f57a, 0x1f57a }, .{ 0x1f595, 0x1f596 }, .{ 0x1f5a4, 0x1f5a4 }, .{ 0x1f5fb, 0x1f64f }, .{ 0x1f680, 0x1f6c5 }, .{ 0x1f6cc, 0x1f6cc }, .{ 0x1f6d0, 0x1f6d7 }, .{ 0x1f6dc, 0x1f6df }, .{ 0x1f6eb, 0x1f6ec }, .{ 0x1f6f4, 0x1f6fc }, .{ 0x1f7e0, 0x1f7f0 }, .{ 0x1f90c, 0x1f9ff }, .{ 0x1fa70, 0x1faff }, .{ 0x20000, 0x3fffd } };
    for (wide) |r| if (cp >= r[0] and cp <= r[1]) return 2;
    return 1;
}

pub fn width(s: []const u8) i32 {
    var n: i32 = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = decodeChar(s[i..]);
        n += charWidth(c.cp);
        i += c.len;
    }
    return n;
}

// ---- input decoding --------------------------------------------------------

const Decoded = struct { usize, ?Event };

/// Returns bytes consumed (0 = need more) and the event, if any.
fn decode(b: []const u8) Decoded {
    if (b[0] != 0x1b) return plain(b);
    if (b.len < 2) return .{ 0, null };
    switch (b[1]) {
        '[' => {
            if (std.mem.startsWith(u8, b, "\x1b[200~")) {
                const end = std.mem.findPos(u8, b, 6, "\x1b[201~") orelse return .{ 0, null };
                return .{ end + 6, .{ .paste = b[6..end] } };
            }
            var i: usize = 2;
            while (i < b.len and (b[i] < 0x40 or b[i] > 0x7e)) i += 1;
            if (i == b.len) return .{ 0, null };
            return .{ i + 1, csi(b[2..i], b[i]) };
        },
        'O' => {
            if (b.len < 3) return .{ 0, null };
            return .{ 3, csi("", b[2]) };
        },
        '_', ']', 'P' => {
            for (2..b.len) |i| {
                if (b[i] == 7) return .{ i + 1, string(b[1], b[2..i]) };
                if (b[i] == 0x1b) {
                    if (i + 1 == b.len) return .{ 0, null };
                    return .{ i + 2, string(b[1], b[2..i]) };
                }
            }
            return .{ 0, null };
        },
        0x1b => return .{ 1, .{ .key = .{ .code = key.escape } } },
        else => {
            const used, const ev = plain(b[1..]);
            if (used == 0) return .{ 0, null };
            return switch (ev.?) {
                .text => |s| .{ 1 + decodeChar(s).len, .{ .key = .{ .code = std.ascii.toLower(@truncate(decodeChar(s).cp)), .mods = .{ .alt = true, .shift = std.ascii.isUpper(s[0]) } } } },
                .key => |k| .{ 1 + used, .{ .key = .{ .code = k.code, .mods = .{ .alt = true, .ctrl = k.mods.ctrl, .shift = k.mods.shift } } } },
                else => .{ 1 + used, null },
            };
        },
    }
}

fn plain(b: []const u8) Decoded {
    const ctrl: Mods = .{ .ctrl = true };
    switch (b[0]) {
        '\r', '\n' => return .{ 1, .{ .key = .{ .code = key.enter } } },
        '\t' => return .{ 1, .{ .key = .{ .code = key.tab } } },
        0x7f, 8 => return .{ 1, .{ .key = .{ .code = key.backspace } } },
        0 => return .{ 1, .{ .key = .{ .code = ' ', .mods = ctrl } } },
        0x1f => return .{ 1, .{ .key = .{ .code = '/', .mods = ctrl } } },
        1...7, 11, 12, 14...26 => return .{ 1, .{ .key = .{ .code = 'a' + @as(u21, b[0]) - 1, .mods = ctrl } } },
        0x1b, 0x1c...0x1e => return .{ 1, null },
        else => {},
    }
    var n: usize = 0;
    while (n < b.len and b[n] >= 0x20 and b[n] != 0x7f) {
        const want = std.unicode.utf8ByteSequenceLength(b[n]) catch 1;
        if (n + want > b.len) break;
        n += want;
    }
    return if (n == 0) .{ 0, null } else .{ n, .{ .text = b[0..n] } };
}

fn csi(params: []const u8, final: u8) ?Event {
    var p: [6]i32 = @splat(0);
    var it = std.mem.splitScalar(u8, std.mem.trimStart(u8, params, "<?"), ';');
    for (&p) |*v| {
        const field = it.next() orelse break;
        // Sub-fields after ':' are alternate keys and event types.
        const end = std.mem.findAny(u8, field, ":$") orelse field.len;
        v.* = std.fmt.parseInt(i32, field[0..end], 10) catch 0;
    }
    // What happened to the key: 1 pressed, 2 repeated, 3 released.
    const released = blk: {
        var fields = std.mem.splitScalar(u8, params, ';');
        _ = fields.next();
        const x = fields.next() orelse break :blk false;
        break :blk std.mem.endsWith(u8, x, ":3");
    };
    const mods: Mods = @bitCast(@as(u3, @truncate(@as(u32, @intCast(@max(p[1] - 1, 0))))));
    // The text that a key stands for, in any layout.
    if (final == 'u' and !released and p[2] >= ' ' and p[2] != 0x7f and !mods.ctrl and !mods.alt) if (textOf(params)) |s| return .{ .text = s };
    const code: u21 = switch (final) {
        'A' => key.up,
        'B' => key.down,
        'C' => key.right,
        'D' => key.left,
        'H' => key.home,
        'F' => key.end,
        'P', 'Q', 'R', 'S' => key.f1 + (final - 'P'),
        'Z' => return .{ .key = .{ .code = key.tab, .mods = .{ .shift = true } } },
        'I' => return .{ .focus = true },
        'O' => return .{ .focus = false },
        'u' => switch (p[0]) {
            57399...57408 => return .{ .text = "0123456789"[@intCast(p[0] - 57399)..][0..1] },
            57414 => key.enter,
            // Text comes like this while keys are watched.
            32...126 => |c| if (mods.ctrl or mods.alt) @intCast(c) else return if (released) null else .{ .text = ascii[@intCast((if (mods.shift) std.ascii.toUpper(@intCast(c)) else c) - 32)..][0..1] },
            1...31, 127...57343 => @intCast(p[0]),
            57441...57454 => return if (released) .{ .released = @intCast(p[0]) } else .{ .held = @intCast(p[0]) },
            else => return null,
        },
        '~' => switch (p[0]) {
            1, 7 => key.home,
            2 => key.insert,
            3 => key.delete,
            4, 8 => key.end,
            5 => key.page_up,
            6 => key.page_down,
            11...15 => key.f1 + @as(u21, @intCast(p[0] - 11)),
            17...21 => key.f1 + @as(u21, @intCast(p[0] - 12)),
            23, 24 => key.f1 + @as(u21, @intCast(p[0] - 13)),
            else => return null,
        },
        'M', 'm' => {
            if (params.len == 0 or params[0] != '<') return null;
            const b = p[0];
            const low: u2 = @truncate(@as(u32, @intCast(@max(b, 0))));
            return .{ .mouse = .{
                .x = @floatFromInt(p[1] - 1),
                .y = @floatFromInt(p[2] - 1),
                .mods = .{ .shift = b & 4 != 0, .alt = b & 8 != 0, .ctrl = b & 16 != 0 },
                .button = if (b & 64 != 0) .none else @fromBackingInt(low),
                .kind = if (b & 64 != 0) switch (low) {
                    0 => .wheel_up,
                    1 => .wheel_down,
                    2 => .wheel_left,
                    3 => .wheel_right,
                } else if (b & 32 != 0) .move else if (final == 'm') .release else .press,
            } };
        },
        't' => return if (p[0] == 6 and p[1] > 0 and p[2] > 0)
            .{ .cell_size = .{ .h = @floatFromInt(p[1]), .w = @floatFromInt(p[2]) } }
        else
            null,
        'y' => return if (p[0] == 1016) .{ .pixel_mouse = p[1] == 1 or p[1] == 2 } else null,
        'c' => return .device_attributes,
        else => return null,
    };
    return if (released) .{ .released = code } else .{ .key = .{ .code = code, .mods = mods } };
}
var typed_text: [64]u8 = undefined;
fn textOf(params: []const u8) ?[]const u8 {
    var fields = std.mem.splitScalar(u8, params, ';');
    _ = fields.next();
    _ = fields.next();
    var it = std.mem.splitScalar(u8, fields.next() orelse return null, ':');
    var n: usize = 0;
    while (it.next()) |x| {
        const cp = std.fmt.parseInt(u21, x, 10) catch return null;
        if (cp < ' ' or n + 4 > typed_text.len) return null;
        n += std.unicode.utf8Encode(cp, typed_text[n..]) catch return null;
    }
    return typed_text[0..n];
}
const ascii = blk: {
    var s: [95]u8 = undefined;
    for (&s, 32..) |*c, i| c.* = i;
    break :blk s;
};

fn string(kind: u8, s: []const u8) ?Event {
    if (kind == '_' and s.len > 0 and s[0] == 'G') {
        const semi = std.mem.findScalar(u8, s, ';') orelse return null;
        const at = std.mem.find(u8, s[0..semi], "i=") orelse return null;
        const rest = s[at + 2 .. semi];
        const end = std.mem.findScalar(u8, rest, ',') orelse rest.len;
        return .{ .graphics = .{
            .id = std.fmt.parseInt(u32, rest[0..end], 10) catch return null,
            .ok = std.mem.eql(u8, s[semi + 1 ..], "OK"),
        } };
    }
    if (kind == ']' and s.len > 7 and std.mem.eql(u8, s[2..7], ";rgb:")) {
        var it = std.mem.splitScalar(u8, s[7..], '/');
        var c: [3]u8 = undefined;
        for (&c) |*v| {
            const part = it.next() orelse return null;
            if (part.len < 2) return null;
            v.* = std.fmt.parseInt(u8, part[0..2], 16) catch return null;
        }
        const rgb: Color = .{ .r = c[0], .g = c[1], .b = c[2] };
        if (std.mem.eql(u8, s[0..2], "10")) return .{ .foreground = rgb };
        if (std.mem.eql(u8, s[0..2], "11")) return .{ .background = rgb };
        if (std.mem.eql(u8, s[0..2], "12")) return .{ .cursor_color = rgb };
    }
    return null;
}

test "decode input" {
    const eq = std.testing.expectEqual;
    try eq(Event{ .key = .{ .code = key.up, .mods = .{ .shift = true, .ctrl = true } } }, decode("\x1b[1;6A")[1].?);
    try eq(Event{ .key = .{ .code = 'f', .mods = .{ .shift = true, .ctrl = true } } }, decode("\x1b[102:70;6u")[1].?);
    try eq(Event{ .key = .{ .code = 's', .mods = .{ .ctrl = true } } }, decode("\x13")[1].?);
    try eq(Event{ .key = .{ .code = 'b', .mods = .{ .alt = true } } }, decode("\x1bb")[1].?);
    try eq(Event{ .released = key.left_ctrl }, decode("\x1b[57442;5:3u")[1].?);
    try eq(Event{ .held = key.left_ctrl }, decode("\x1b[57442;5u")[1].?);
    try std.testing.expectEqualStrings("é", decode("\x1b[101;;233u")[1].?.text);
    try std.testing.expectEqualStrings("!", decode("\x1b[49;2;33u")[1].?.text);
    try eq(null, decode("\x1b[49;2:3u")[1]);
    try std.testing.expectEqualStrings("A", decode("\x1b[97:65;2u")[1].?.text);
    try eq(Event{ .key = .{ .code = key.tab, .mods = .{ .ctrl = true } } }, decode("\x1b[9;5:2u")[1].?);
    try eq(0, decode("\x1b[<35;10")[0]);
    try eq(0, decode("\x1b[200~partial")[0]);
    try std.testing.expectEqualStrings("a\nb", decode("\x1b[200~a\nb\x1b[201~x")[1].?.paste);
    try std.testing.expectEqualStrings("hé", decode("hé\x1b[A")[1].?.text);
    try eq(1, decode("h\xc3")[0]); // half a character waits
    const m = decode("\x1b[<40;101;51M")[1].?.mouse;
    try eq(100, m.x);
    try eq(.move, m.kind);
    try eq(true, m.mods.alt);
    try eq(.wheel_down, decode("\x1b[<65;1;1M")[1].?.mouse.kind);
    try eq(true, decode("\x1b_Gi=901;OK\x1b\\")[1].?.graphics.ok);
    try eq(Color{ .r = 0x1a, .g = 0x2b, .b = 0x3c }, decode("\x1b]12;rgb:1a1a/2b2b/3c3c\x1b\\")[1].?.cursor_color);
}
