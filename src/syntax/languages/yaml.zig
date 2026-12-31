//! YAML.
const std = @import("std");

const numberEnd = @import("../code.zig").numberEnd;
const scan = @import("../code.zig").scan;
const starts = @import("../code.zig").starts;
const stringEnd = @import("../code.zig").stringEnd;
const Lang = @import("../language.zig").Lang;
const Kind = @import("../state.zig").Kind;
const State = @import("../state.zig").State;
const tableOf = @import("../tables.zig").tableOf;

pub const grammar: Lang = .{
    .name = "YAML",
    .files = &.{ ".yaml", ".yml" },
    .line = &.{"#"},
    .ident = "-",
    .style = .yaml,
    .keys = true,
    .json_keys = true,
    .constants = "true false null yes no on off",
    .indent_after = "{[:",
};

pub fn yaml(lang: *const Lang, st: *State, s: []const u8, out: []Kind) void {
    const lead = std.mem.findNone(u8, s, " ") orelse return;
    if (st.in == .string) {
        const e = yamlString(st, s, 0, out);
        if (e < s.len and st.depth > 0) _ = scan(lang, st, s, e, out, false);
        return;
    }
    if (st.end > 0) {
        if (lead >= st.end) return @memset(out[0..s.len], .string);
        st.end = 0;
    }
    if (st.depth > 0) {
        _ = scan(lang, st, s, 0, out, false);
        return;
    }
    if (std.mem.eql(u8, s, "---") or std.mem.eql(u8, s, "...")) return @memset(out[0..s.len], .punct);
    var i = lead;
    var column = lead;
    while (i + 1 < s.len and s[i] == '-' and s[i + 1] == ' ') {
        out[i] = .punct;
        column = i;
        i = std.mem.findNonePos(u8, s, i + 1, " ") orelse return;
    }
    if (yamlKey(s, i)) |e| {
        @memset(out[i..e], .property);
        out[e] = .punct;
        column = i;
        i = e + 1;
    }
    while (i < s.len) {
        const c = s[i];
        if (c == ' ') {
            i += 1;
            continue;
        }
        var e = std.mem.findScalarPos(u8, s, i, ' ') orelse s.len;
        switch (c) {
            '#' => return @memset(out[i..s.len], .comment),
            '&', '*', '!' => {
                @memset(out[i..e], if (c == '!') .type else .func);
                i = e;
                continue;
            },
            '|', '>' => if (std.mem.findNone(u8, s[i + 1 .. e], "+-0123456789") == null) {
                @memset(out[i..e], .keyword);
                st.end = @intCast(@min(column + 1, 60_000));
                i = e;
                continue;
            },
            '{', '[' => {
                _ = scan(lang, st, s, i, out, false);
                return;
            },
            '"', '\'' => {
                st.n = @intFromBool(c == '\'');
                out[i] = .string;
                i = yamlString(st, s, i + 1, out);
                continue;
            },
            else => {},
        }
        e = std.mem.findPos(u8, s, i, " #") orelse s.len;
        const text = std.mem.trimEnd(u8, s[i..e], " \r");
        const known = tableOf(lang).find(text);
        const digits = std.mem.trimStart(u8, text, "+-");
        const number = digits.len > 0 and std.ascii.isDigit(digits[0]) and numberEnd(digits, 0) == digits.len and std.mem.countScalar(u8, digits, '.') < 2;
        @memset(out[i..][0..text.len], if (known) |k| k.kind else if (number) .number else if (std.mem.eql(u8, text, "~")) .constant else .string);
        i = e;
    }
}
/// The rest of a string in quotes, which can go on in the next line.
fn yamlString(st: *State, s: []const u8, from: usize, out: []Kind) usize {
    var i = from;
    st.in = .string;
    while (i < s.len) {
        const single = st.n == 1;
        if (!single and s[i] == '\\' or single and starts(s, i, "''")) {
            const e = @min(i + 2, s.len);
            @memset(out[i..e], .escape);
            i = e;
            continue;
        }
        out[i] = .string;
        i += 1;
        if (s[i - 1] == '"' and !single or s[i - 1] == '\'' and single) {
            st.in = .code;
            st.n = 0;
            return i;
        }
    }
    return i;
}
/// The colon after a name that begins at `at`.
fn yamlKey(s: []const u8, at: usize) ?usize {
    if (at >= s.len) return null;
    var i = at;
    if (s[i] == '"' or s[i] == '\'') {
        i = stringEnd(s, i);
        while (i < s.len and s[i] == ' ') i += 1;
        return if (i < s.len and s[i] == ':' and (i + 1 == s.len or s[i + 1] == ' ')) i else null;
    }
    if (std.mem.findScalar(u8, "#{[|>&!%@`", s[i]) != null) return null;
    while (i < s.len) : (i += 1) {
        if (s[i] == ':' and (i + 1 == s.len or s[i + 1] == ' ' or s[i + 1] == '\r')) return i;
        if (s[i] == '#' and s[i - 1] == ' ') return null;
    }
    return null;
}

test "YAML" {
    try @import("../check.zig").colours("a.yaml", &.{ "a: b c # d", "- e: |", "    x: y", "", "  f: [1, true]", "g: 1.2.3" }, &.{ "p. sss ccc", ". p. k", "ssssssss", "", "  p. .n. oooo.", "p. sssss" });
}
