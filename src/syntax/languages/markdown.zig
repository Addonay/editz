//! Markdown, with the colours of their language in blocks of code.
const std = @import("std");

const Lang = @import("../language.zig").Lang;
const closingParen = @import("css.zig").closingParen;
const Kind = @import("../state.zig").Kind;
const State = @import("../state.zig").State;
const byName = @import("../syntax.zig").byName;
const syntax = @import("../syntax.zig");
const line = @import("../syntax.zig").line;

pub const grammar: Lang = .{
    .name = "Markdown",
    .files = &.{ ".md", ".markdown", ".mdx" },
    .style = .markdown,
    .quotes = "",
    .indent_after = "",
};

pub fn markdown(from: State, s: []const u8, out: []Kind) State {
    const st = from;
    const t = std.mem.trimStart(u8, s, " \t");
    const lead = s.len - t.len;
    const c0 = if (t.len > 0) t[0] else 0;
    const ticks = if (c0 == '`' or c0 == '~') std.mem.findNone(u8, t, t[0..1]) orelse t.len else 0;
    if (st.ticks > 0) {
        if (ticks >= st.ticks and st.tilde == (c0 == '~') and std.mem.trim(u8, t[ticks..], " \t\r").len == 0) {
            @memset(out[0..s.len], .comment);
            return .{};
        }
        if (st.fence == 0 or st.fence > syntax.langs.len) {
            @memset(out[0..s.len], .string);
            return st;
        }
        // Coloured as what it says it is.
        var in = st;
        in.fence = 0;
        in.ticks = 0;
        in.tilde = false;
        if (in.in == .fence) in.in = .code;
        in = line(&syntax.langs[st.fence - 1], in, s, out);
        in.fence = st.fence;
        in.ticks = st.ticks;
        in.tilde = st.tilde;
        return in;
    }
    if (ticks >= 3 and (c0 == '~' or std.mem.findScalar(u8, t[ticks..], '`') == null)) {
        @memset(out[0..s.len], .comment);
        const info = std.mem.trim(u8, t[ticks..], " \t\r{.");
        const name = info[0 .. std.mem.findAny(u8, info, " ,{}:") orelse info.len];
        const lang = byName(name);
        const at = (@intFromPtr(lang) -% @intFromPtr(&syntax.langs)) / @sizeOf(Lang);
        // Not itself, which would have fences of its own.
        const known = name.len > 0 and at < syntax.langs.len and lang.style != .markdown;
        return .{ .in = .fence, .fence = if (known) @intCast(at + 1) else 0, .ticks = @intCast(@min(ticks, 15)), .tilde = c0 == '~' };
    }
    if (t.len == 0) return st;
    if (c0 == '#') {
        const n = std.mem.findNone(u8, t, "#") orelse t.len;
        if (n <= 6 and (n == t.len or t[n] == ' ')) {
            @memset(out[0..s.len], .heading);
            return st;
        }
    }
    var i = lead;
    while (i < s.len and (s[i] == '>' or s[i] == ' ')) : (i += 1) if (s[i] == '>') {
        out[i] = .comment;
    };
    const quoted = i > lead;
    const rest = s[i..];
    if (rest.len > 1 and (rest[1] == ' ' or rest[1] == '\t') and std.mem.findScalar(u8, "-*+", rest[0]) != null) {
        out[i] = .keyword;
        i += 2;
        if (i + 2 < s.len and s[i] == '[' and s[i + 2] == ']') {
            @memset(out[i..][0..3], .constant);
            i += 3;
        }
    } else if (std.mem.findNone(u8, rest, "0123456789")) |n| {
        if (n > 0 and n < 10 and n + 1 < rest.len and (rest[n] == '.' or rest[n] == ')') and rest[n + 1] == ' ') {
            @memset(out[i..][0 .. n + 1], .keyword);
            i += n + 1;
        }
    }
    const grid = !quoted and c0 == '|';
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '\\' => {
                const e = @min(i + 2, s.len);
                @memset(out[i..e], .escape);
                i = e;
                continue;
            },
            '`' => {
                const n = (std.mem.findNonePos(u8, s, i, "`") orelse s.len) - i;
                if (std.mem.findPos(u8, s, i + n, s[i..][0..n])) |e| {
                    @memset(out[i .. e + n], .string);
                    i = e + n;
                    continue;
                }
                i += n;
                continue;
            },
            '*', '_', '~' => {
                const n = @min((std.mem.findNonePos(u8, s, i, s[i..][0..1]) orelse s.len) - i, 3);
                const before = i > 0 and std.ascii.isAlphanumeric(s[i - 1]);
                const opens = i + n < s.len and s[i + n] != ' ' and !(c == '_' and before) and !(c == '~' and n != 2);
                if (opens) if (std.mem.findPos(u8, s, i + n + 1, s[i..][0..n])) |e| if (s[e - 1] != ' ') {
                    @memset(out[i .. e + n], if (c == '~') .comment else if (n == 1) .func else .constant);
                    i = e + n;
                    continue;
                };
                i += n;
                continue;
            },
            '[' => {
                if (std.mem.findScalarPos(u8, s, i, ']')) |m| if (m + 1 < s.len and (s[m + 1] == '(' or s[m + 1] == '[' or s[m + 1] == ':' and i == lead)) {
                    const to = s[m + 1];
                    const e = if (to == ':') s.len else if (to == '(') closingParen(s, m + 1) else if (std.mem.findScalarPos(u8, s, m + 2, ']')) |x| x + 1 else {
                        i += 1;
                        continue;
                    };
                    @memset(out[i .. m + 1], .func);
                    @memset(out[m + 1 .. e], .comment);
                    i = e;
                    continue;
                };
            },
            '<' => if (std.mem.findScalarPos(u8, s, i, '>')) |e| if (i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '/' or s[i + 1] == '!')) {
                @memset(out[i .. e + 1], if (std.mem.find(u8, s[i..e], "://") != null) .func else .keyword);
                i = e + 1;
                continue;
            },
            '|' => if (grid) {
                out[i] = .punct;
            },
            else => {},
        }
        i += 1;
    }
    return st;
}

test "Markdown" {
    try @import("../check.zig").colours("a.md", &.{ "1. *a* **b** `c` [d](e(f)g)", "```rs", "let s = \"a", "b\";", "```", "let" }, &.{ "kk fff ooooo sss fffccccccc", "ccccc", "kkk v . ss", "ss.", "ccc", "..." });
}
