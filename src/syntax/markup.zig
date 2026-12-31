//! Files made of tags, with styles, scripts and code in them.
const std = @import("std");

const bracket = @import("code.zig").bracket;
const scan = @import("code.zig").scan;
const starts = @import("code.zig").starts;
const Lang = @import("language.zig").Lang;
const Inner = @import("state.zig").Inner;
const Kind = @import("state.zig").Kind;
const State = @import("state.zig").State;
const of = @import("syntax.zig").of;

/// A file with tags, and with code between and inside of them.
pub fn mixed(lang: *const Lang, st: *State, s: []const u8, out: []Kind) void {
    var i: usize = 0;
    if (lang.mix == .astro and st.* == State{} and std.mem.eql(u8, std.mem.trimEnd(u8, s, " \t"), "---")) {
        @memset(out[0..s.len], .punct);
        st.* = .{ .inner = .ts, .until = .rule };
        return;
    }
    while (true) {
        if (st.inner != .none) {
            i = inside(st, s, i, out);
            if (i >= s.len) return;
            continue;
        }
        if (i >= s.len) return;
        if (st.in == .comment) {
            const mark: []const u8 = if (st.n == 2) "--}}" else "-->";
            const e = if (std.mem.findPos(u8, s, i, mark)) |x| x + mark.len else s.len;
            const over = e >= mark.len and std.mem.endsWith(u8, s[i..e], mark);
            @memset(out[i..e], .comment);
            i = e;
            if (over) {
                st.in = .code;
                st.n = 0;
            }
            continue;
        }
        if (enter(lang, st, s, i, out)) |to| {
            i = to;
            continue;
        }
        if (st.quote != .none) {
            const q: u8 = if (st.quote == .single) '\'' else '"';
            out[i] = .string;
            if (s[i] == q) {
                st.quote = .none;
                st.live = false;
            }
            i += 1;
            continue;
        }
        if (st.in != .tag and starts(s, i, "<!--")) {
            st.in = .comment;
            st.n = 1;
            @memset(out[i..][0..4], .comment);
            i += 4;
            continue;
        }
        i = if (st.in == .tag) tag(lang, st, s, i, out) else between(st, s, i, out);
    }
}

/// Go into code that begins here, if there is any.
fn enter(lang: *const Lang, st: *State, s: []const u8, i: usize, out: []Kind) ?usize {
    const c = s[i];
    const tagged = st.in == .tag;
    if (c != '{') return null;
    switch (lang.mix) {
        .vue => if (tagged or !starts(s, i, "{{")) return null,
        .svelte, .astro => {},
        else => return null,
    }
    go(st, if (lang.mix == .astro) .tsx else .ts, .bracket, tagged);
    if (lang.mix == .svelte and i + 1 < s.len and std.mem.findScalar(u8, "#:/@", s[i + 1]) != null) {
        // {#if}, {:else}, {/if}, {@html}
        var e = i + 2;
        while (e < s.len and std.ascii.isAlphabetic(s[e])) e += 1;
        if (e > i + 2) {
            out[i] = bracket(1);
            @memset(out[i + 1 .. e], .keyword);
            st.depth = 1;
            return e;
        }
    }
    return i;
}
fn go(st: *State, inner: Inner, until: @FieldType(State, "until"), tagged: bool) void {
    st.inner = inner;
    st.until = until;
    st.tagged = tagged;
    st.in = .code;
    st.n = 0;
    st.depth = 0;
    st.live = false;
    st.end = 0;
    st.frames = 0;
    st.stack = 0;
}

/// Code in the middle of tags, up to its end or that of the line.
fn inside(st: *State, s: []const u8, from: usize, out: []Kind) usize {
    const lang = of(st.inner);
    const mark: []const u8 = switch (st.until) {
        .script => "</script",
        .style => "</style",
        .quote => if (st.quote == .single) "'" else "\"",
        .rule => {
            if (from == 0 and std.mem.eql(u8, std.mem.trimEnd(u8, s, " \t"), "---")) {
                @memset(out[0..s.len], .punct);
                // Not the same as at the top of the file.
                st.* = .{ .tagged = true };
            } else _ = scan(lang, st, s, from, out, false);
            return s.len;
        },
        .bracket => {
            const e = scan(lang, st, s, from, out, true);
            if (st.depth == 0 and st.in == .code and e > from and std.mem.findScalar(u8, ")]}", s[e - 1]) != null) leave(st);
            return e;
        },
    };
    const found = std.ascii.findIgnoreCasePos(s, from, mark);
    const e = found orelse s.len;
    _ = scan(lang, st, s[0..e], from, out, false);
    if (found == null) return s.len;
    leave(st);
    return e;
}
fn leave(st: *State) void {
    st.inner = .none;
    st.in = if (st.tagged) .tag else .code;
    st.n = 0;
    st.depth = 0;
    st.live = false;
    st.end = 0;
    st.frames = 0;
    st.stack = 0;
}

/// Text between tags.
fn between(st: *State, s: []const u8, from: usize, out: []Kind) usize {
    var i = from;
    if (s[i] == '<' and i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '/' or s[i + 1] == '!' or s[i + 1] == '?')) {
        out[i] = .punct;
        i += 1;
        const opens = std.ascii.isAlphabetic(s[i]);
        if (!opens) {
            out[i] = .punct;
            i += 1;
        }
        const b = i;
        while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "-:.", s[i]) != null)) i += 1;
        // A component is not a plain tag.
        @memset(out[b..i], if (i > b and (std.ascii.isUpper(s[b]) or std.mem.findScalar(u8, s[b..i], '.') != null)) .type else .keyword);
        st.in = .tag;
        st.quote = .none;
        st.live = false;
        st.next = if (!opens) .none else if (std.ascii.eqlIgnoreCase(s[b..i], "script")) .js else if (std.ascii.eqlIgnoreCase(s[b..i], "style")) .css else .none;
        return i;
    }
    if (s[i] == '&') {
        const b = i;
        while (i < s.len and s[i] != ';' and s[i] != ' ' and s[i] != '<') i += 1;
        if (i < s.len and s[i] == ';') i += 1;
        @memset(out[b..i], .constant);
        return i;
    }
    return i + 1;
}

/// Between the name of a tag and its end.
pub fn tag(lang: *const Lang, st: *State, s: []const u8, from: usize, out: []Kind) usize {
    var i = from;
    const c = s[i];
    if (c == '>') {
        out[i] = .punct;
        const next = if (i > 0 and s[i - 1] == '/') Inner.none else st.next;
        st.* = .{ .tagged = st.tagged };
        if (next != .none) go(st, next, if (next == .css) .style else .script, false);
        return i + 1;
    }
    if (c == '"' or c == '\'') {
        out[i] = .string;
        st.quote = if (c == '"') .double else .single;
        if (st.next == .js) for ([_][]const u8{ "ts\"", "ts'", "tsx\"", "typescript\"", "typescript'" }) |x| {
            if (starts(s, i + 1, x)) st.next = .ts;
        };
        if (st.live) go(st, .ts, .quote, true);
        return i + 1;
    }
    if (std.ascii.isAlphabetic(c) or std.mem.findScalar(u8, ":@#_", c) != null) {
        while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "-:@._#|", s[i]) != null)) i += 1;
        const name = s[from..i];
        @memset(out[from..i], .property);
        st.live = lang.mix == .vue and (c == ':' or c == '@' or c == '#' or std.mem.startsWith(u8, name, "v-"));
        return i;
    }
    if (c != ' ' and c != '\t') out[i] = .punct;
    return i + 1;
}
