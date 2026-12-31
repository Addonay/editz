//! Colouring code: words, numbers, strings and brackets.
const std = @import("std");

const beginsElement = @import("jsx.zig").beginsElement;
const children = @import("jsx.zig").children;
const element = @import("jsx.zig").element;
const opening = @import("jsx.zig").opening;
const Lang = @import("language.zig").Lang;
const css = @import("languages/css.zig").css;
const Kind = @import("state.zig").Kind;
const State = @import("state.zig").State;
const Str = @import("state.zig").Str;
const levels = @import("state.zig").levels;
const Table = @import("tables.zig").Table;
const mark16 = @import("tables.zig").mark16;
const tableOf = @import("tables.zig").tableOf;

pub fn starts(s: []const u8, i: usize, p: []const u8) bool {
    return p.len > 0 and std.mem.startsWith(u8, s[i..], p);
}

/// Colour code from `from` on. With `closing` it ends after the bracket that
/// closes the first one. Returns where it ended.
pub fn scan(lang: *const Lang, state: *State, s: []const u8, from: usize, out: []Kind, closing: bool) usize {
    if (lang.style == .css) return css(lang, state, s, from, out);
    const t = tableOf(lang);
    var st = state.*;
    defer state.* = st;
    var i = from;
    const lead = for (s[from..], from..) |c, n| {
        if (c != ' ' and c != '\t') break n;
    } else s.len;
    // What came before could be divided or compared, so / and < are that.
    var value = false;
    // The keyword before says what kind of name follows.
    var names: Kind = .text;
    // Shells: the next word is what will be run.
    var command = true;
    var said = false;
    var assigning = false;
    if (lang.has.shell and st.in == .code) {
        if (st.end != 0) {
            // Text for a command, up to a line with only one word.
            if (mark16(std.mem.trim(u8, s, " \t\r")) == st.end) st.end = 0;
            @memset(out[from..s.len], .string);
            return s.len;
        }
        command = !st.live;
        st.live = std.mem.endsWith(u8, s, "\\");
    }
    scan: while (i < s.len) {
        switch (st.in) {
            .comment => {
                const b = i;
                while (i < s.len) {
                    if (starts(s, i, lang.close)) {
                        i += lang.close.len;
                        st.n -|= 1;
                        if (st.n == 0) {
                            st.in = .code;
                            break;
                        }
                    } else if (lang.nested and starts(s, i, lang.open)) {
                        i += lang.open.len;
                        st.n +|= 1;
                    } else i += 1;
                }
                @memset(out[b..i], .comment);
                continue :scan;
            },
            .string => {
                i = string(lang, &st, s, i, out);
                value = st.in == .code and !(i > 0 and s[i - 1] == '{');
                if (lang.has.shell and st.in == .code and s[i - 1] == '(') {
                    command = true;
                    said = false;
                } else said = true;
                continue :scan;
            },
            .jsx, .text => {
                i = if (st.in == .jsx) element(&st, s, i, out) else children(&st, s, i, out);
                value = true;
                if (st.in == .code and i > 0 and s[i - 1] == '{') value = false;
                continue :scan;
            },
            else => {},
        }
        const c = s[i];
        const is = t.class[c];
        if (is.space) {
            if (said) command = false;
            if (assigning) command = true;
            assigning = false;
            i += 1;
            continue;
        }
        if (is.special) {
            if (starts(s, i, lang.open)) {
                st.in = .comment;
                st.n = 1;
                @memset(out[i..][0..lang.open.len], .comment);
                i += lang.open.len;
                continue;
            }
            for (lang.line) |p| if (starts(s, i, p) and (p[0] != '#' or i == 0 or s[i - 1] == ' ' or s[i - 1] == '\t')) {
                @memset(out[i..s.len], .comment);
                return s.len;
            };
            for (lang.multi, 0..) |d, n| if (starts(s, i, d)) {
                @memset(out[i..][0..d.len], .string);
                i += d.len;
                st.in = .string;
                st.n = @bitCast(Str{ .n = @intCast(n), .raw = lang.has.shell and d[0] == '\'', .holes = d[0] == '`' and lang.has.regex or lang.has.shell and d[0] == '"' });
                said = true;
                continue :scan;
            };
            if (c == '$' and lang.has.shell) if (shellName(s, i)) |e| {
                @memset(out[i..e], .variable);
                i = e;
                said = true;
                continue;
            };
            if (c == '\\') {
                if (lang.has.shell) {
                    const e = @min(i + 2, s.len);
                    @memset(out[i..e], .escape);
                    i = e;
                    continue;
                }
                if (starts(s, i, "\\\\")) {
                    @memset(out[i..s.len], .string); // Zig multi-line string
                    return s.len;
                }
            }
            if (c == '/' and !value and lang.has.regex) if (regexEnd(s, i)) |e| {
                @memset(out[i..e], .escape);
                i = e;
                value = true;
                continue;
            };
            if (c == '<' and lang.has.jsx and !value and beginsElement(s, i)) {
                st.push(.code);
                st.depth +|= 1;
                i = opening(&st, s, i, out);
                continue;
            }
            if (lang.has.shell and starts(s, i, "<<<")) {
                @memset(out[i..][0..3], .punct);
                i += 3;
                command = false;
                continue;
            }
            // In sums it shifts.
            if (c == '<' and lang.has.shell and starts(s, i, "<<") and std.mem.find(u8, s[0..i], "((") == null) {
                var b = i + 2;
                while (b < s.len and std.mem.findScalar(u8, "- '\"\\", s[b]) != null) b += 1;
                var e = b;
                while (e < s.len and (std.ascii.isAlphanumeric(s[e]) or s[e] == '_')) e += 1;
                if (e > b and !std.ascii.isDigit(s[b])) {
                    st.end = mark16(s[b..e]);
                    if (e < s.len and (s[e] == '\'' or s[e] == '"')) e += 1;
                    @memset(out[i..e], .string);
                    i = e;
                    continue;
                }
            }
            if (c == '[' and lang.has.sections and i == lead and st.depth == 0) {
                var e = i;
                while (e < s.len and s[e] != ']') e += 1;
                for (out[i..e], s[i..e]) |*k, x| k.* = if (x == '[' or x == '.') .punct else .type;
                while (e < s.len and s[e] == ']') : (e += 1) out[e] = .punct;
                i = e;
                continue;
            }
        }
        if (is.quote) {
            if (c == '\'' and lang.char_quote) {
                const e = charEnd(s, i) orelse {
                    var e = i + 1;
                    if (lang.has.lifetimes) {
                        while (e < s.len and t.class[s[e]].more) e += 1;
                        @memset(out[i..e], .constant);
                    }
                    i = e;
                    continue;
                };
                paintString(s, i, e, out);
                i = e;
                value = true;
                continue;
            }
            const e = stringEnd(s, i);
            var k: Kind = .string;
            if (lang.json_keys or lang.has.objects) {
                var j = e;
                while (j < s.len and s[j] == ' ') j += 1;
                if (j < s.len and s[j] == ':' and (lang.json_keys or beginsEntry(s, i, lead))) k = .property;
            }
            if (k == .string) paintString(s, i, e, out) else @memset(out[i..e], k);
            i = e;
            value = true;
            continue;
        }
        if (is.digit) {
            const b = i;
            i = numberEnd(s, i);
            // 1'000
            while (lang.has.c and i + 1 < s.len and s[i] == '\'' and std.ascii.isAlphanumeric(s[i + 1])) i = numberEnd(s, i + 1);
            @memset(out[b..i], .number);
            value = true;
            said = true;
            continue;
        }
        const sigil = is.special and std.mem.findScalar(u8, lang.sigils, c) != null and i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '_');
        if (sigil or is.start) {
            const b = i;
            i += 1;
            while (i < s.len and t.class[s[i]].more) i += 1;
            const w = s[b..i];
            if (sigil) {
                @memset(out[b..i], if (c == '$') .variable else if (lang.has.c or lang.has.literals and among("@import @cImport", w)) .keyword else .func);
                value = true;
                said = true;
                if (lang.has.c and among("#error #warning", w)) {
                    @memset(out[i..s.len], .string);
                    return s.len;
                }
                if (lang.has.c and std.mem.eql(u8, w, "#include")) {
                    const o = std.mem.findNonePos(u8, s, i, " ") orelse continue;
                    if (s[o] == '<') if (std.mem.findScalarPos(u8, s, o, '>')) |e| {
                        @memset(out[o .. e + 1], .string);
                        i = e + 1;
                    };
                }
                continue;
            }
            if (lang.has.lifetimes and i + 1 < s.len and w.len == 1 and c == 'r' and s[i] == '#' and t.class[s[i + 1]].start) {
                // A name that would be a keyword.
                i += 1;
                while (i < s.len and t.class[s[i]].more) i += 1;
                @memset(out[b..i], if (names != .text) names else if (i < s.len and s[i] == '(') .func else .variable);
                names = .text;
                value = true;
                continue;
            }
            if (i < s.len and (s[i] == '"' or s[i] == '\'' or s[i] == '#') and w.len <= 3 and foldedAmong(lang.prefix, w)) if (prefixed(lang, &st, s, b, i, out)) |e| {
                i = e;
                value = true;
                continue;
            };
            if (lang.has.shell) {
                const known = t.find(w);
                const assigns = i < s.len and s[i] == '=';
                const key = known != null and (command or std.mem.eql(u8, w, "in"));
                @memset(out[b..i], if (key and !assigns) known.?.kind else if (assigns) .variable else if (command and (b == 0 or s[b - 1] != '-')) .func else .text);
                assigning = assigns;
                said = !assigns and !(key and among("if then else elif do while until not and or begin", w));
                if (key and !said) command = true;
                continue;
            }
            const kind = word(lang, t, s, b, i, lead, names);
            // The mark belongs to the name of a macro.
            if (kind == .func and s.len > i and s[i] == '!') i += 1;
            @memset(out[b..i], kind);
            value = kind != .keyword or among("this super self", w);
            names = if (kind != .keyword) .text else if (among("fn func fun def function", w)) .func else if (among("struct class enum union trait interface type", w)) .type else .text;
            continue;
        }
        value = is.close;
        names = .text;
        if (is.open) {
            st.depth +|= 1;
            out[i] = bracket(st.depth);
            command = true;
            said = false;
        } else if (is.close) {
            out[i] = bracket(st.depth);
            st.depth -|= 1;
            i += 1;
            if (st.pop()) |to| st.in = switch (to) {
                .code => .code,
                .string => .string,
                .jsx => .jsx,
                .text => .text,
            };
            if (st.in == .string) st.n = @bitCast(Str{ .holes = true });
            if (closing and st.depth == 0 and st.in == .code) return i;
            continue;
        } else {
            out[i] = .punct;
            if (c == ';' or c == '|' or c == '&' or c == '!') {
                command = true;
                said = false;
            } else if (c == '>' or c == '<') {
                command = false;
            } else said = true;
        }
        i += 1;
    }
    return i;
}

pub fn bracket(depth: u16) Kind {
    return @fromBackingInt(@backingInt(Kind.bracket1) + @as(u8, @intCast((depth -| 1) % levels)));
}

/// Whether one of some words is `w`.
pub fn among(words: []const u8, w: []const u8) bool {
    var it = std.mem.splitScalar(u8, words, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, w)) return true;
    return false;
}

fn foldedAmong(words: []const u8, w: []const u8) bool {
    var it = std.mem.splitScalar(u8, words, ' ');
    while (it.next()) |x| if (std.ascii.eqlIgnoreCase(x, w)) return true;
    return false;
}

/// A string that is open, up to its end, a hole in it, or that of the line.
pub fn string(lang: *const Lang, st: *State, s: []const u8, from: usize, out: []Kind) usize {
    const how: Str = @bitCast(st.n);
    const d: []const u8 = if (how.kind == .plain) lang.multi[@min(how.n, lang.multi.len - 1)] else "\"";
    var i = from;
    while (i < s.len) {
        const c = s[i];
        if (c == '\\' and how.kind == .plain and !(how.raw and (lang.has.shell or how.holes and i + 1 < s.len and s[i + 1] == '{'))) {
            const e = @min(i + 2, s.len);
            @memset(out[i..e], if (how.raw) .string else .escape);
            i = e;
            continue;
        }
        const ends: ?usize = switch (how.kind) {
            .plain => if (c == d[0] and starts(s, i, d)) i + d.len else null,
            .hashes => blk: {
                if (c != '"' or s.len - i <= how.n) break :blk null;
                break :blk if (std.mem.allEqual(u8, s[i + 1 ..][0..how.n], '#')) i + 1 + how.n else null;
            },
            .word => blk: {
                if (c != ')') break :blk null;
                const e = std.mem.findScalarPos(u8, s, i, '"') orelse break :blk null;
                break :blk if (mark16(s[i + 1 .. e]) == st.end) e + 1 else null;
            },
        };
        if (ends) |e| {
            @memset(out[i..e], .string);
            st.in = .code;
            st.n = 0;
            if (how.kind == .word) st.end = 0;
            return e;
        }
        if (how.holes) {
            if (c == '$' and i + 1 < s.len) {
                const x = s[i + 1];
                if (x == '{' and !lang.has.shell or x == '(' and lang.has.shell) {
                    st.push(.string);
                    st.in = .code;
                    st.n = 0;
                    st.depth +|= 1;
                    out[i] = .punct;
                    out[i + 1] = bracket(st.depth);
                    return i + 2;
                }
                if (lang.has.shell) if (shellName(s, i)) |e| {
                    @memset(out[i..e], .variable);
                    i = e;
                    continue;
                };
            } else if (c == '{' and lang.multi.len > 0 and lang.multi[0].len == 3) {
                i = hole(lang, s, i, s.len, out);
                continue;
            }
        }
        out[i] = .string;
        i += 1;
    }
    return i;
}

/// The end of `$name`, `${name:-x}` or `$?`.
fn shellName(s: []const u8, at: usize) ?usize {
    if (at + 1 >= s.len) return null;
    const x = s[at + 1];
    if (x == '{') {
        var quote = false;
        var i = at + 2;
        var depth: usize = 1;
        while (i < s.len) : (i += 1) switch (s[i]) {
            '\\' => i += 1,
            '"' => quote = !quote,
            '{' => depth += @intFromBool(!quote),
            '}' => if (!quote) {
                depth -= 1;
                if (depth == 0) return i + 1;
            },
            else => {},
        };
        return s.len;
    }
    if (std.mem.findScalar(u8, "@?#*!$-0123456789", x) != null) return at + 2;
    var e = at + 1;
    while (e < s.len and (std.ascii.isAlphanumeric(s[e]) or s[e] == '_')) e += 1;
    return if (e > at + 1) e else null;
}

/// Code in braces in a Python string, which has to end before `to`.
fn hole(lang: *const Lang, s: []const u8, at: usize, to: usize, out: []Kind) usize {
    if (at + 1 < to and s[at + 1] == '{') {
        @memset(out[at..][0..2], .escape);
        return at + 2;
    }
    var depth: usize = 0;
    const end = for (s[at..to], at..) |c, i| {
        if (c == '{') depth += 1;
        if (c == '}') {
            depth -= 1;
            if (depth == 0) break i;
        }
    } else {
        out[at] = .string;
        return at + 1;
    };
    var st: State = .{ .depth = 1 };
    // What follows a colon says how to write it.
    var stop = end;
    var deep: usize = 0;
    for (s[at + 1 .. end], at + 1..) |c, i| switch (c) {
        '(', '[', '{' => deep += 1,
        ')', ']', '}' => deep -|= 1,
        ':' => if (deep == 0) {
            stop = i;
            break;
        },
        else => {},
    };
    _ = scan(lang, &st, s[0..stop], at + 1, out, false);
    @memset(out[stop..end], .constant);
    out[at] = .bracket1;
    out[end] = .bracket1;
    return end + 1;
}

/// A string with letters before it. `at` is where those begin.
fn prefixed(lang: *const Lang, st: *State, s: []const u8, at: usize, quote: usize, out: []Kind) ?usize {
    const letters = s[at..quote];
    const raw = std.mem.findAny(u8, letters, "rR") != null;
    if (s[quote] == '#' or raw and lang.has.lifetimes) {
        if (!raw or !lang.has.lifetimes) return null;
        const o = std.mem.findNonePos(u8, s, quote, "#") orelse return null;
        if (s[o] != '"' or o - quote > 60) return null;
        @memset(out[at .. o + 1], .string);
        st.in = .string;
        st.n = @bitCast(Str{ .kind = .hashes, .n = @intCast(o - quote), .raw = true });
        return o + 1;
    }
    if (raw and lang.has.c) {
        if (s[quote] != '"') return null;
        const o = std.mem.findScalarPos(u8, s, quote, '(') orelse return null;
        if (o - quote > 17) return null;
        @memset(out[at .. o + 1], .string);
        st.in = .string;
        st.n = @bitCast(Str{ .kind = .word, .raw = true });
        st.end = mark16(s[quote + 1 .. o]);
        return o + 1;
    }
    const holes = std.mem.findAny(u8, letters, "ftFT") != null and !lang.has.c;
    for (lang.multi, 0..) |d, n| if (starts(s, quote, d)) {
        @memset(out[at .. quote + d.len], .string);
        st.in = .string;
        st.n = @bitCast(Str{ .n = @intCast(n), .raw = raw, .holes = holes });
        return quote + d.len;
    };
    if (lang.has.lifetimes and s[quote] == '\'') {
        const e = charEnd(s, quote) orelse return null;
        paintString(s, at, e, out);
        return e;
    }
    const e = stringEnd(s, quote);
    if (raw) @memset(out[at..e], .string) else paintString(s, at, e, out);
    if (holes) {
        var i = quote + 1;
        while (i < e) {
            if (s[i] == '\\' and !(raw and i + 1 < e and s[i + 1] != s[quote])) i += 2 else if (s[i] == '{') i = hole(lang, s, i, e, out) else i += 1;
        }
    }
    return e;
}

/// A string, with its backslash escapes marked.
pub fn paintString(s: []const u8, from: usize, to: usize, out: []Kind) void {
    @memset(out[from..to], .string);
    var i = from;
    while (i + 1 < to) : (i += 1) if (s[i] == '\\') {
        @memset(out[i .. i + 2], .escape);
        i += 1;
    };
}

pub fn stringEnd(s: []const u8, at: usize) usize {
    var i = at + 1;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\') i += 1 else if (s[i] == s[at]) return i + 1;
    }
    return s.len;
}

/// The end of one character in quotes, if this is one.
fn charEnd(s: []const u8, at: usize) ?usize {
    if (at + 2 >= s.len or s[at + 1] == '\'') return null;
    if (s[at + 1] == '\\') {
        const e = std.mem.findScalarPos(u8, s, at + 3, '\'') orelse return null;
        return if (e - at <= 12) e + 1 else null;
    }
    const n = std.unicode.utf8ByteSequenceLength(s[at + 1]) catch 1;
    return if (at + 1 + n < s.len and s[at + 1 + n] == '\'') at + 2 + n else null;
}

pub fn numberEnd(s: []const u8, at: usize) usize {
    var i = at;
    const hex = s[at] == '0' and at + 1 < s.len and std.ascii.isAlphabetic(s[at + 1]);
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (std.ascii.isAlphanumeric(c) or c == '_') continue;
        const more = i + 1 < s.len and std.ascii.isDigit(s[i + 1]);
        if (c == '.' and more) continue;
        if ((c == '-' or c == '+') and more and !hex and (s[i - 1] == 'e' or s[i - 1] == 'E')) continue;
        if ((c == '-' or c == '+') and more and hex and (s[i - 1] == 'p' or s[i - 1] == 'P')) continue;
        break;
    }
    return i;
}

/// The end of a regular expression that begins here, with its flags.
fn regexEnd(s: []const u8, at: usize) ?usize {
    var i = at + 1;
    if (i >= s.len or s[i] == '/' or s[i] == '*') return null;
    var set = false;
    while (i < s.len) : (i += 1) switch (s[i]) {
        '\\' => i += 1,
        '[' => set = true,
        ']' => set = false,
        '/' => if (!set) {
            i += 1;
            while (i < s.len and std.ascii.isAlphabetic(s[i])) i += 1;
            return i;
        },
        else => {},
    };
    return null;
}

/// Before `at` there is only what comes before a name in an object.
fn beginsEntry(s: []const u8, at: usize, lead: usize) bool {
    if (at <= lead) return true;
    const before = std.mem.trimEnd(u8, s[0..at], " ");
    return before.len > 0 and (before[before.len - 1] == '{' or before[before.len - 1] == ',');
}

pub fn word(lang: *const Lang, t: *const Table, s: []const u8, b: usize, e: usize, lead: usize, names: Kind) Kind {
    const w = s[b..e];
    var j = e;
    while (j < s.len and s[j] == ' ') j += 1;
    const next = if (j < s.len) s[j] else 0;
    if (lang.keys and (next == ':' or next == '=')) {
        const before = std.mem.trimEnd(u8, s[0..b], " ");
        if (b == lead or b == lead + 2 and s[lead] == '-' or before.len > 0 and std.mem.findScalar(u8, "{;,", before[before.len - 1]) != null) return .property;
    }
    const member = b > 0 and s[b - 1] == '.' and !(b > 1 and s[b - 2] == '.');
    if (member and lang.has.lifetimes and std.mem.eql(u8, w, "await")) return .keyword;
    const known = if (member) null else t.find(w);
    if (lang.has.objects and next == ':' and j == e and beginsEntry(s, b, lead) and !std.mem.eql(u8, w, "default")) return .property;
    if (known) |k| {
        // `type = 1` and `from.x` use a keyword as a name.
        const block = b == lead and (std.mem.eql(u8, w, "match") or std.mem.eql(u8, w, "case")) and std.mem.endsWith(u8, std.mem.trimEnd(u8, s, " "), ":");
        const name = k.soft and !block and (next == 0 or std.mem.findScalar(u8, "=.,;)?:]}>+|!", next) != null or next == '(' and !among("async as of is", w));
        if (!name) return k.kind;
    }
    if (t.words.len == 0 or lang.keywords.len == 0) return .text;
    if (names != .text) return names;
    if (w.len > 1 and (w[0] == 'u' or w[0] == 'i') and lang.char_quote) {
        for (w[1..]) |c| {
            if (!std.ascii.isDigit(c)) break;
        } else return .type;
    }
    if (e < s.len and (s[e] == '(' or s[e] == '!' and e + 1 < s.len and lang.has.lifetimes and std.mem.findScalar(u8, "([{ ", s[e + 1]) != null and !starts(s, e, "! ="))) return .func;
    if (lang.has.lifetimes and starts(s, e, "::<")) return .func;
    if (lang.has.c and w.len > 2 and std.mem.endsWith(u8, w, "_t")) return .type;
    if (std.ascii.isUpper(w[0])) {
        for (w) |c| if (std.ascii.isLower(c)) return .type;
        return if (w.len == 1 and (lang.has.objects or lang.has.lifetimes)) .type else .constant;
    }
    // `.name` with nothing before it is a value, unless one is given to it.
    if (member and lang.has.literals and !(next == '=' and (j + 1 >= s.len or s[j + 1] != '=')) and (b < 2 or !t.class[s[b - 2]].more and std.mem.findScalar(u8, ")]}?*\"'", s[b - 2]) == null)) return .constant;
    return if (member) .property else .variable;
}
