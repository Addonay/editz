//! Tags in JavaScript and TypeScript.
const std = @import("std");

const bracket = @import("code.zig").bracket;
const starts = @import("code.zig").starts;
const Kind = @import("state.zig").Kind;
const State = @import("state.zig").State;

/// Whether `<` begins a tag, and not the types of a function.
pub fn beginsElement(s: []const u8, at: usize) bool {
    var i = at + 1;
    if (i >= s.len) return false;
    if (s[i] == '>') return true;
    if (!std.ascii.isAlphabetic(s[i])) return false;
    while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "-.:_", s[i]) != null)) i += 1;
    if (i == s.len) return true;
    if (starts(s, i, " extends ") or starts(s, i, " = ")) return false;
    // `<T>(x: T) => T` is a type.
    if (starts(s, i, ">(")) return std.mem.findPos(u8, s, i, "</") != null;
    return s[i] == ' ' or s[i] == '>' or s[i] == '/' or s[i] == '<' and std.mem.findScalarPos(u8, s, i, '>') != null;
}
/// The start of a tag, up to its name.
pub fn opening(st: *State, s: []const u8, at: usize, out: []Kind) usize {
    var i = at + 1;
    out[at] = .punct;
    if (i < s.len and s[i] == '/') {
        out[i] = .punct;
        i += 1;
    }
    const b = i;
    while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "-.:_", s[i]) != null)) i += 1;
    @memset(out[b..i], if (i > b and (std.ascii.isUpper(s[b]) or std.mem.findScalar(u8, s[b..i], '.') != null)) .type else .keyword);
    if (i < s.len and s[i] == '<') {
        // The types that it is given.
        const e = std.mem.findScalarPos(u8, s, i, '>') orelse s.len - 1;
        for (s[i .. e + 1], out[i .. e + 1]) |c, *k| k.* = if (std.ascii.isAlphanumeric(c)) .type else .punct;
        i = e + 1;
    }
    st.in = .jsx;
    st.live = i > at + 1 and s[at + 1] == '/';
    return i;
}
/// One thing inside of a tag.
pub fn element(st: *State, s: []const u8, at: usize, out: []Kind) usize {
    const c = s[at];
    const alone = c == '/' and at + 1 < s.len and s[at + 1] == '>';
    if (c == '>' or alone) {
        const e = at + 1 + @as(usize, @intFromBool(alone));
        @memset(out[at..e], .punct);
        if (alone or st.live) {
            st.depth -|= 1;
            st.in = if (st.pop() != null) .code else if (st.frames == 0 and st.depth == 0) .code else .text;
        } else st.in = .text;
        st.live = false;
        return e;
    }
    if (starts(s, at, "//") or starts(s, at, "/*")) {
        const e = if (s[at + 1] == '/') s.len else if (std.mem.findPos(u8, s, at, "*/")) |x| x + 2 else s.len;
        @memset(out[at..e], .comment);
        return e;
    }
    if (c == '{') {
        st.push(.jsx);
        st.depth +|= 1;
        out[at] = bracket(st.depth);
        st.in = .code;
        return at + 1;
    }
    if (c == '"' or c == '\'') {
        const e = if (std.mem.findScalarPos(u8, s, at + 1, c)) |x| x + 1 else s.len;
        @memset(out[at..e], .string);
        return e;
    }
    if (std.ascii.isAlphabetic(c) or c == '_') {
        var i = at;
        while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "-_:$", s[i]) != null)) i += 1;
        @memset(out[at..i], .property);
        return i;
    }
    if (c != ' ' and c != '\t') out[at] = .punct;
    return at + 1;
}
/// What is between two tags.
pub fn children(st: *State, s: []const u8, at: usize, out: []Kind) usize {
    const i = std.mem.findAnyPos(u8, s, at, "<{") orelse return s.len;
    if (s[i] == '{') {
        st.push(.text);
        st.depth +|= 1;
        out[i] = bracket(st.depth);
        st.in = .code;
        return i + 1;
    }
    const next = if (i + 1 < s.len) s[i + 1] else 0;
    if (next != '/' and next != '>' and !std.ascii.isAlphabetic(next)) return i + 1;
    if (next != '/') st.depth +|= 1;
    return opening(st, s, i, out);
}
