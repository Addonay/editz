//! CSS, SCSS and Less.
const std = @import("std");

const among = @import("../code.zig").among;
const bracket = @import("../code.zig").bracket;
const paintString = @import("../code.zig").paintString;
const starts = @import("../code.zig").starts;
const stringEnd = @import("../code.zig").stringEnd;
const Lang = @import("../language.zig").Lang;
const Kind = @import("../state.zig").Kind;
const State = @import("../state.zig").State;
const tableOf = @import("../tables.zig").tableOf;

pub const grammar: Lang = .{
    .name = "CSS",
    .files = &.{ ".css", ".scss", ".less" },
    .open = "/*",
    .close = "*/",
    .line = &.{},
    .ident = "-",
    .style = .css,
    .sigils = "@#.$",
    .keys = true,
    .constants = "none auto inherit initial unset important",
};

pub fn css(lang: *const Lang, state: *State, s: []const u8, from: usize, out: []Kind) usize {
    const t = tableOf(lang);
    var st = state.*;
    defer state.* = st;
    var i = from;
    // Where in a rule this is; a value can go on from the line before.
    var part: enum { start, selector, value, at } = if (st.live) .value else .start;
    st.live = false;
    while (i < s.len) {
        if (st.in == .comment) {
            const e = if (std.mem.findPos(u8, s, i, "*/")) |x| x + 2 else s.len;
            if (e >= 2 and e <= s.len and std.mem.endsWith(u8, s[i..e], "*/")) st.in = .code;
            @memset(out[i..e], .comment);
            i = e;
            continue;
        }
        const c = s[i];
        if (c == ' ' or c == '\t') {
            i += 1;
            continue;
        }
        if (starts(s, i, "/*")) {
            st.in = .comment;
            @memset(out[i..][0..2], .comment);
            i += 2;
            continue;
        }
        if (part == .start) {
            if (starts(s, i, "//")) {
                @memset(out[i..], .comment);
                return s.len;
            }
            part = if (c == '@') .at else if (declares(s, i, st.depth)) .value else .selector;
            if (part == .value) {
                const e = std.mem.findScalarPos(u8, s, i, ':').?;
                @memset(out[i..e], if (starts(s, i, "--") or c == '$') .variable else .property);
                out[e] = .punct;
                i = e + 1;
                continue;
            }
        }
        const b = i;
        switch (c) {
            '"', '\'' => {
                i = stringEnd(s, i);
                paintString(s, b, i, out);
                continue;
            },
            '{', '(', '[' => {
                st.depth +|= 1;
                out[i] = bracket(st.depth);
                if (c == '{') part = .start;
            },
            '}', ')', ']' => {
                out[i] = bracket(st.depth);
                st.depth -|= 1;
                if (c == '}') part = .start;
            },
            ';' => {
                out[i] = .punct;
                part = .start;
            },
            '#', '.', '@', '$', '!', ':' => {
                i += 1;
                if (c == ':' and i < s.len and s[i] == ':') i += 1;
                const n = i;
                while (i < s.len and (t.class[s[i]].more or s[i] == '\\')) i += if (s[i] == '\\') 2 else 1;
                i = @min(i, s.len);
                if (c == '.' and part == .value and i > n and std.ascii.isDigit(s[n])) {
                    @memset(out[b..i], .number);
                } else if (i == n) {
                    out[b] = .punct;
                } else @memset(out[b..i], switch (c) {
                    '@' => .keyword,
                    '$' => .variable,
                    '!' => .keyword,
                    ':' => .constant,
                    '#' => if (part == .value) .number else .func,
                    else => .func,
                });
                continue;
            },
            else => if (std.ascii.isDigit(c) or c == '-' and i + 1 < s.len and (std.ascii.isDigit(s[i + 1]) or s[i + 1] == '.')) {
                i += 1;
                while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '.' or s[i] == '%')) i += 1;
                @memset(out[b..i], .number);
                continue;
            } else if (t.class[c].more and !(c == '-' and i + 1 < s.len and s[i + 1] == ' ')) {
                while (i < s.len and t.class[s[i]].more) i += 1;
                const w = s[b..i];
                const next = if (i < s.len) s[i] else 0;
                if (next == '(' and std.mem.eql(u8, w, "url") and i + 1 < s.len and s[i + 1] != '"' and s[i + 1] != '\'') {
                    @memset(out[b..i], .func);
                    const e = closingParen(s, i);
                    @memset(out[i..e], .string);
                    i = e;
                    continue;
                }
                @memset(out[b..i], if (std.mem.startsWith(u8, w, "--")) .variable else if (next == '(') .func else switch (part) {
                    .value => .constant,
                    .at => if (next == ':') .property else if (among("and or not only from to layer", w)) .keyword else .text,
                    else => if (st.depth > 0 and next == '=') .property else .keyword,
                });
                continue;
            } else {
                out[i] = .punct;
            },
        }
        i += 1;
    }
    st.live = part == .value and st.depth > 0;
    return i;
}
/// After the bracket that closes the one at `at`.
pub fn closingParen(s: []const u8, at: usize) usize {
    var depth: usize = 0;
    var i = at;
    while (i < s.len) : (i += 1) switch (s[i]) {
        '\\' => i += 1,
        '(' => depth += 1,
        ')' => {
            depth -= 1;
            if (depth == 0) return i + 1;
        },
        else => {},
    };
    return s.len;
}
/// Whether `name: value` begins here, and not `a:hover {`.
fn declares(s: []const u8, at: usize, depth: u16) bool {
    var i = at;
    while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "-_$", s[i]) != null)) i += 1;
    if (i == at) return false;
    while (i < s.len and s[i] == ' ') i += 1;
    if (i >= s.len or s[i] != ':') return false;
    if (depth == 0 and s[at] != '$' and !starts(s, at, "--")) return false;
    const end = std.mem.findAnyPos(u8, s, i, ";{}") orelse s.len;
    if (end < s.len) return s[end] != '{';
    return i + 1 == s.len or s[i + 1] == ' ' or !std.mem.endsWith(u8, s, ",");
}

test "CSS" {
    try @import("../check.zig").colours("a.css", &.{ "a:hover, .b {", "  margin: -1px auto; --c: #fff;", "  &:focus { width: calc(1px + var(--d)) }", "}" }, &.{ "koooooo. ff .", "  pppppp. nnnn oooo. vvv. nnnn.", "  .oooooo . ppppp. ffff.nnn . fff.vvv.. .", "." });
}
