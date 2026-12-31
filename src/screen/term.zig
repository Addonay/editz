//! What the editor's code and the window agree on: keys, events and cells of
//! text. The window itself is in `window/screen.zig`.
const std = @import("std");
const posix = std.posix;
const canvas = @import("canvas.zig");

pub const Term = @import("../window/screen.zig").Screen;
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
    /// From fingers, how far to scroll; a wheel turns by steps and has 0.
    px: f32 = 0,
    /// The fingers were lifted; `px` is how far it still goes in a millisecond.
    flung: bool = false,
};

pub const Event = union(enum) {
    /// Typed characters; borrowed until the next `poll`.
    text: []const u8,
    paste: []const u8,
    key: struct { code: u21, mods: Mods = .{} },
    /// A key such as Ctrl alone. Only while keys are watched, as `released`.
    held: u21,
    released: u21,
    mouse: Mouse,
    focus: bool,
    /// The window is being closed.
    command: @import("../ui/commands.zig").Cmd,
};

pub const Style = struct {
    fg: Color,
    bg: ?Color = null,
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    /// A wavy line below.
    curl: ?Color = null,
    strike: bool = false,
};

pub const Cell = struct {
    /// 0 marks the right half of a wide character.
    cp: u21 = ' ',
    /// Combining mark drawn on top, or the number of a text of several
    /// characters: see `textOf`.
    mark: u21 = 0,
    style: Style = .{ .fg = .hex(0) },
};

/// Set by SIGTERM and SIGHUP, so unsaved work can be rescued first.
pub var asked_to_quit: std.atomic.Value(bool) = .init(false);

fn onQuit(_: posix.SIG) callconv(.c) void {
    asked_to_quit.store(true, .release);
}

pub fn catchQuit() void {
    const quit: posix.Sigaction = .{ .handler = .{ .handler = onQuit }, .mask = posix.sigemptyset(), .flags = 0 };
    for ([_]posix.SIG{ .TERM, .HUP, .INT }) |s| posix.sigaction(s, &quit, null);
}

/// Put up to `max` cells of text into anything that has a `cell` function,
/// ending in "…" when cut. Returns cells used.
pub fn write(t: anytype, x: i32, y: i32, max: i32, style: Style, str: []const u8) i32 {
    const cut = width(str) > max;
    const limit = if (cut) max - 1 else max;
    var n: i32 = 0;
    var i: usize = 0;
    while (i < str.len) {
        const c = decodeChar(str[i..]);
        i += c.len;
        const w = c.width();
        if (w == 0) {
            if (n > 0 and isMark(c.cp)) if (t.cell(x + n - 1, y)) |p| if (p.cp > ' ') addMark(p, c.cp);
            continue;
        }
        if (n + w > limit) break;
        if (t.cell(x + n, y)) |p| p.* = .{ .cp = c.cp, .mark = markOf(str[i - c.len .. i]), .style = style };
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

// ---- characters ----------------------------------------------------------

pub const Char = struct {
    cp: u21,
    len: usize,
    /// It takes two cells, though the first character alone takes one.
    wide: bool = false,

    pub fn width(c: Char) i32 {
        return if (c.wide) 2 else charWidth(c.cp);
    }
};

/// Decode what shows as one character, if that is an emoji: with its colour of
/// skin, others that it is joined to, or both halves of a flag.
pub fn decodeChar(s: []const u8) Char {
    if (s[0] < 0xe2) return decodeOne(s);
    var c = decodeOne(s);
    if (c.cp < 0x2190 or (c.cp > 0x2bff and c.cp < 0x1f000) or c.cp > 0x1faff) return c;
    if (isFlag(c.cp)) {
        if (c.len < s.len) {
            const other = decodeOne(s[c.len..]);
            if (isFlag(other.cp)) c.len += other.len;
        }
        return c;
    }
    while (c.len < s.len and s[c.len] >= 0xe2) {
        const x = decodeOne(s[c.len..]);
        switch (x.cp) {
            0xfe0f => c.wide = true,
            0x20e3, 0x1f3fb...0x1f3ff, 0xe0020...0xe007f => {},
            0x200d => {
                const at = c.len + x.len;
                if (at >= s.len) break;
                const other = decodeOne(s[at..]);
                if (other.cp < 0x2190 or (other.cp > 0x2bff and other.cp < 0x1f000) or other.cp > 0x1faff) break;
                c.len = at + other.len;
                continue;
            },
            else => break,
        }
        c.len += x.len;
    }
    return c;
}
pub fn isFlag(cp: u21) bool {
    return cp >= 0x1f1e6 and cp <= 0x1f1ff;
}

/// Texts that are shown as one character, for cells. There are few of them.
var texts: std.array_hash_map.String(void) = .empty;
/// What to keep in a cell besides its first character.
pub fn markOf(s: []const u8) u21 {
    const first = decodeOne(s);
    if (first.len >= s.len) return 0;
    const next = decodeOne(s[first.len..]);
    if (first.len + next.len == s.len) return next.cp;
    const gpa = std.heap.smp_allocator;
    if (texts.getIndex(s)) |i| return @intCast(0x110000 + i);
    if (texts.count() >= 0xe0000 or s.len > 256) return next.cp;
    const own = gpa.dupe(u8, s) catch return next.cp;
    texts.put(gpa, own, {}) catch {
        gpa.free(own);
        return next.cp;
    };
    return @intCast(0x110000 + texts.count() - 1);
}
/// All characters of a cell.
pub fn textOf(c: Cell, buf: *[8]u8) []const u8 {
    if (c.mark >= 0x110000) return texts.keys()[c.mark - 0x110000];
    var n: usize = std.unicode.utf8Encode(c.cp, buf[0..4]) catch return "";
    if (c.mark != 0) n += std.unicode.utf8Encode(c.mark, buf[n..]) catch 0;
    return buf[0..n];
}
/// Put one more mark on a cell.
pub fn addMark(c: *Cell, cp: u21) void {
    var small: [8]u8 = undefined;
    var buf: [128]u8 = undefined;
    const s = textOf(c.*, &small);
    if (s.len + 4 > buf.len) return;
    @memcpy(buf[0..s.len], s);
    const n = std.unicode.utf8Encode(cp, buf[s.len..]) catch return;
    c.mark = markOf(buf[0 .. s.len + n]);
}
/// Whether it is drawn, and does not just change how others are.
pub fn isMark(cp: u21) bool {
    return cp >= 0x300 and charWidth(cp) == 0 and switch (cp) {
        0x200b, 0x200e, 0x200f, 0x202a...0x202e, 0x2060...0x2064, 0xfeff => false,
        else => true,
    };
}

test decodeChar {
    const t = std.testing;
    // A family, a hand with a colour, a flag, a heart, and one that is cut.
    for ([_][]const u8{ "👨‍👩‍👧", "👋🏽", "🇰🇪", "❤️", "🏳️‍🌈" }) |s| {
        const c = decodeChar(s);
        try t.expectEqual(s.len, c.len);
        try t.expectEqual(2, c.width());
        var buf: [8]u8 = undefined;
        try t.expectEqualStrings(s, textOf(.{ .cp = c.cp, .mark = markOf(s) }, &buf));
    }
    try t.expectEqual(4, decodeChar("😀😀").len);
    try t.expectEqual(8, decodeChar("🇰🇪🇰🇪").len);
    try t.expectEqual(4, decodeChar("👨‍").len);
    try t.expectEqual(3, decodeChar("✓x").len);
    try t.expectEqual(1, decodeChar("✓").width());
    var c: Cell = .{ .cp = 0x628 };
    addMark(&c, 0x651);
    addMark(&c, 0x64e);
    var buf: [8]u8 = undefined;
    try t.expectEqualStrings("\u{628}\u{651}\u{64e}", textOf(c, &buf));
}

/// Decode one character; a byte that is not UTF-8 becomes U+FFFD, length 1.
pub fn decodeOne(s: []const u8) Char {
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
    const wide = [_][2]u21{ .{ 0x1100, 0x115f }, .{ 0x231a, 0x231b }, .{ 0x23e9, 0x23ec }, .{ 0x23f0, 0x23f0 }, .{ 0x23f3, 0x23f3 }, .{ 0x25fd, 0x25fe }, .{ 0x2614, 0x2615 }, .{ 0x2648, 0x2653 }, .{ 0x267f, 0x267f }, .{ 0x2693, 0x2693 }, .{ 0x26a1, 0x26a1 }, .{ 0x26aa, 0x26ab }, .{ 0x26bd, 0x26be }, .{ 0x26c4, 0x26c5 }, .{ 0x26ce, 0x26ce }, .{ 0x26d4, 0x26d4 }, .{ 0x26ea, 0x26ea }, .{ 0x26f2, 0x26f3 }, .{ 0x26f5, 0x26f5 }, .{ 0x26fa, 0x26fa }, .{ 0x26fd, 0x26fd }, .{ 0x2705, 0x2705 }, .{ 0x270a, 0x270b }, .{ 0x2728, 0x2728 }, .{ 0x274c, 0x274c }, .{ 0x274e, 0x274e }, .{ 0x2753, 0x2755 }, .{ 0x2757, 0x2757 }, .{ 0x2795, 0x2797 }, .{ 0x27b0, 0x27b0 }, .{ 0x27bf, 0x27bf }, .{ 0x2b1b, 0x2b1c }, .{ 0x2b50, 0x2b50 }, .{ 0x2b55, 0x2b55 }, .{ 0x2e80, 0x303e }, .{ 0x3041, 0x33ff }, .{ 0x3400, 0x4dbf }, .{ 0x4e00, 0x9fff }, .{ 0xa000, 0xa4cf }, .{ 0xa960, 0xa97f }, .{ 0xac00, 0xd7a3 }, .{ 0xf900, 0xfaff }, .{ 0xfe30, 0xfe6f }, .{ 0xff00, 0xff60 }, .{ 0xffe0, 0xffe6 }, .{ 0x1f004, 0x1f004 }, .{ 0x1f0cf, 0x1f0cf }, .{ 0x1f18e, 0x1f18e }, .{ 0x1f191, 0x1f19a }, .{ 0x1f1e6, 0x1f1ff }, .{ 0x1f200, 0x1f320 }, .{ 0x1f32d, 0x1f335 }, .{ 0x1f337, 0x1f37c }, .{ 0x1f37e, 0x1f393 }, .{ 0x1f3a0, 0x1f3ca }, .{ 0x1f3cf, 0x1f3d3 }, .{ 0x1f3e0, 0x1f3f0 }, .{ 0x1f3f4, 0x1f3f4 }, .{ 0x1f3f8, 0x1f43e }, .{ 0x1f440, 0x1f440 }, .{ 0x1f442, 0x1f4fc }, .{ 0x1f4ff, 0x1f53d }, .{ 0x1f54b, 0x1f567 }, .{ 0x1f57a, 0x1f57a }, .{ 0x1f595, 0x1f596 }, .{ 0x1f5a4, 0x1f5a4 }, .{ 0x1f5fb, 0x1f64f }, .{ 0x1f680, 0x1f6c5 }, .{ 0x1f6cc, 0x1f6cc }, .{ 0x1f6d0, 0x1f6d7 }, .{ 0x1f6dc, 0x1f6df }, .{ 0x1f6eb, 0x1f6ec }, .{ 0x1f6f4, 0x1f6fc }, .{ 0x1f7e0, 0x1f7f0 }, .{ 0x1f90c, 0x1f9ff }, .{ 0x1fa70, 0x1faff }, .{ 0x20000, 0x3fffd } };
    for (wide) |r| if (cp >= r[0] and cp <= r[1]) return 2;
    return 1;
}

pub fn width(s: []const u8) i32 {
    var n: i32 = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = decodeChar(s[i..]);
        n += c.width();
        i += c.len;
    }
    return n;
}
