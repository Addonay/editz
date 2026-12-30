//! The One Dark Pro Glass palette used by Editz. Colors are sRGB.
const std = @import("std");
pub const bg = 0x080909;
pub const fg = 0xabb2bf;
pub const dim = 0x848a93;
pub const muted = 0x60656c;
pub const tree = 0x141516;
pub const border = 0x2c2e31;
pub const active = 0x2b2d30;
pub const hover = 0x202225;
pub const accent = 0x61afef;
pub const selection = 0x263851;
pub const green = 0x98c379;
pub const gold = 0xe5c07b;
pub const keyword = 0xc678dd;
pub const red = 0xe15687;
pub const number = 0xd19a66;
pub const comment = 0x7f838c;
pub const brackets = [_]u24{ 0x0090ff, 0xbdee63, 0x9757d0, 0xffc53d, 0x466ce7, 0xf76b15 };

const names = [_]struct { []const u8, []const u8 }{
    .{ ".zig", "Zig" },       .{ ".zon", "ZON" },       .{ ".md", "Markdown" }, .{ ".py", "Python" },
    .{ ".js", "JavaScript" }, .{ ".ts", "TypeScript" }, .{ ".rs", "Rust" },     .{ ".c", "C" },
    .{ ".h", "C" },           .{ ".cpp", "C++" },       .{ ".json", "JSON" },   .{ ".go", "Go" },
    .{ ".sh", "Shell" },      .{ ".toml", "TOML" },     .{ ".odin", "Odin" },   .{ ".css", "CSS" },
};

pub fn language(path: []const u8) []const u8 {
    for (names) |pair| if (std.mem.endsWith(u8, path, pair[0])) return pair[1];
    return "Plain Text";
}

fn member(comptime words: []const u8, word: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, words, ' ');
    while (it.next()) |s| if (std.mem.eql(u8, word, s)) return true;
    return false;
}

pub const Token = struct { start: usize, end: usize, color: u24, italic: bool = false };
pub const Lexer = struct {
    text: []const u8,
    lang: []const u8,
    i: usize = 0,
    depth: usize = 0,

    fn take(l: *Lexer, end: usize, color: u24, italic: bool) Token {
        defer l.i = end;
        return .{ .start = l.i, .end = end, .color = color, .italic = italic };
    }

    pub fn next(l: *Lexer) ?Token {
        const s = l.text;
        if (l.i == s.len) return null;
        const c = s[l.i];
        const eql = std.mem.eql;
        if (eql(u8, l.lang, "Plain Text")) return l.take(s.len, fg, false);
        if (eql(u8, l.lang, "Markdown")) return l.take(s.len, if (s[0] == '#') accent else fg, false);
        const hash = member("Python Shell TOML", l.lang);
        if ((hash and c == '#') or (!hash and std.mem.startsWith(u8, s[l.i..], "//")))
            return l.take(s.len, comment, true);
        if (std.mem.startsWith(u8, s[l.i..], "\\\\")) return l.take(s.len, green, false);
        var end = l.i + 1;
        if (c >= 128) return l.take(@import("cozmic").unicode.nextGraphemeEnd(s, l.i), fg, false);
        if (c == '"' or c == '\'' or c == '`') {
            while (end < s.len) {
                const ch = s[end];
                end += 1;
                if (ch == c) break;
                if (ch == '\\' and end < s.len) end += 1;
            }
            return l.take(end, green, false);
        }
        if (std.mem.findScalar(u8, "()[]{}", c)) |k| {
            if (k % 2 == 1) l.depth -|= 1;
            const color = brackets[l.depth % brackets.len];
            if (k % 2 == 0) l.depth += 1;
            return l.take(end, color, false);
        }
        if (std.ascii.isAlphanumeric(c) or c == '_' or c == '@') {
            while (end < s.len and (std.ascii.isAlphanumeric(s[end]) or s[end] == '_')) end += 1;
            const w = s[l.i..end];
            if (c == '@' or member("pub const var let fn def return if else while for in switch case break continue try catch defer errdefer orelse struct enum union error import from as class export function async await new throw impl match use package func type comptime test extern inline noinline volatile allowzero align anytype anyframe noalias threadlocal packed and or not raise pass with mut static", w))
                return l.take(end, keyword, true);
            if (std.ascii.isDigit(c) or member("true false null undefined unreachable None True False", w)) return l.take(end, number, false);
            if (end < s.len and s[end] == '(') return l.take(end, accent, false);
            if (std.ascii.isUpper(c) or member("void noreturn usize isize bool u8 u16 u32 u64 i8 i16 i32 i64 f16 f32 f64 int char float double str string", w)) return l.take(end, gold, false);
            return l.take(end, red, false);
        }
        while (end < s.len and s[end] == c) end += 1;
        return l.take(end, fg, false);
    }
};

test "a quoted slash pair is not a line comment" {
    var l: Lexer = .{ .text = "\"//\"//tail", .lang = "Zig" };
    try std.testing.expectEqual(green, l.next().?.color);
    try std.testing.expectEqual(comment, l.next().?.color);
    try std.testing.expect(l.next() == null);
}
