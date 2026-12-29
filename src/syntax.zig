//! Line-at-a-time highlighting. Each line starts from a small state (inside a
//! comment, a multi-line string...), so any part of a file can be coloured
//! once the state at its first line is known.
const std = @import("std");

pub const Kind = enum(u8) { text, comment, string, number, keyword, type, func, constant, property, punct, heading, variable, escape, bracket1, bracket2, bracket3 };

pub const State = packed struct(u32) {
    in: enum(u4) { code, comment, string, fence, tag } = .code,
    /// Comment depth, or which multi-line delimiter is open.
    n: u12 = 0,
    /// Open brackets around this point.
    depth: u16 = 0,
};

pub const Lang = struct {
    name: []const u8,
    /// Extensions with the dot, or whole file names.
    files: []const []const u8,
    line: []const []const u8 = &.{},
    open: []const u8 = "",
    close: []const u8 = "",
    nested: bool = false,
    quotes: []const u8 = "\"'",
    /// Delimiters of strings that span lines.
    multi: []const []const u8 = &.{},
    keywords: []const u8 = "",
    types: []const u8 = "",
    constants: []const u8 = "true false null",
    /// 'x' is a character and a lone ' is something else.
    char_quote: bool = false,
    /// `key:` or `key =` at the start of a line.
    keys: bool = false,
    /// `"key":`
    json_keys: bool = false,
    /// Identifier characters beyond letters, digits and _.
    ident: []const u8 = "",
    /// Prefixes that turn a word into a keyword: @import, #include, $var.
    sigils: []const u8 = "",
    indent_after: []const u8 = "{([",
    style: enum { code, markdown, markup } = .code,

    pub const plain: Lang = .{ .name = "Text", .files = &.{}, .quotes = "", .constants = "" };
};

const c_words = "if else for while do switch case default break continue return goto sizeof typedef struct union enum static const extern inline volatile register restrict auto";
const js_words = "if else for while do switch case default break continue return function const let var class extends new delete typeof instanceof in of import export from as async await yield try catch finally throw static get set super this void with debugger interface type enum implements declare namespace abstract readonly public private protected keyof infer is satisfies";

pub const langs = [_]Lang{
    .{ .name = "Zig", .files = &.{ ".zig", ".zon" }, .line = &.{"//"}, .char_quote = true, .sigils = "@", .keywords = "addrspace align allowzero and anyframe anytype asm break callconv catch comptime const continue defer else enum errdefer error export extern fn for if inline linksection noalias noinline nosuspend opaque or orelse packed pub resume return struct suspend switch test threadlocal try union unreachable var volatile while", .types = "bool void noreturn type anyerror anyopaque usize isize f16 f32 f64 f80 f128 comptime_int comptime_float c_int c_uint c_long c_ulong c_char", .constants = "true false null undefined" },
    .{ .name = "Rust", .files = &.{".rs"}, .line = &.{"//"}, .open = "/*", .close = "*/", .nested = true, .char_quote = true, .keywords = "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type union unsafe use where while", .types = "bool char str u8 u16 u32 u64 u128 usize i8 i16 i32 i64 i128 isize f32 f64", .constants = "true false" },
    .{ .name = "C", .files = &.{ ".c", ".h" }, .line = &.{"//"}, .open = "/*", .close = "*/", .sigils = "#", .keywords = c_words, .types = "int char float double void long short signed unsigned bool size_t ssize_t uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t uintptr_t FILE", .constants = "NULL true false" },
    .{ .name = "C++", .files = &.{ ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".cu", ".glsl", ".wgsl", ".hlsl" }, .line = &.{"//"}, .open = "/*", .close = "*/", .sigils = "#", .keywords = c_words ++ " class public private protected virtual override final namespace using template typename new delete this try catch throw operator friend constexpr noexcept concept requires co_await co_return co_yield fn let var", .types = "int char float double void long short signed unsigned bool size_t string vector uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t vec2 vec3 vec4 mat4", .constants = "nullptr NULL true false" },
    .{ .name = "Go", .files = &.{".go"}, .line = &.{"//"}, .open = "/*", .close = "*/", .multi = &.{"`"}, .keywords = "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var", .types = "bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any", .constants = "true false nil iota" },
    .{ .name = "TypeScript", .files = &.{ ".ts", ".tsx", ".mts", ".cts" }, .line = &.{"//"}, .open = "/*", .close = "*/", .multi = &.{"`"}, .ident = "$", .keywords = js_words, .types = "string number boolean any unknown never object symbol bigint", .constants = "true false null undefined NaN Infinity" },
    .{ .name = "JavaScript", .files = &.{ ".js", ".jsx", ".mjs", ".cjs" }, .line = &.{"//"}, .open = "/*", .close = "*/", .multi = &.{"`"}, .ident = "$", .keywords = js_words, .constants = "true false null undefined NaN Infinity" },
    .{ .name = "Python", .files = &.{ ".py", ".pyi" }, .line = &.{"#"}, .multi = &.{ "\"\"\"", "'''" }, .sigils = "@", .indent_after = "{([:", .keywords = "and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal not or pass raise return try while with yield", .types = "int float str bool bytes list dict set tuple object type", .constants = "True False None self cls" },
    .{ .name = "Java", .files = &.{ ".java", ".kt", ".kts", ".cs", ".swift", ".scala", ".dart" }, .line = &.{"//"}, .open = "/*", .close = "*/", .sigils = "@", .keywords = "abstract as break case catch class const continue data default do else enum extends final finally for fun func guard if implements import in instanceof interface internal is let namespace native new object open override package private protected public return sealed static struct super switch synchronized this throw throws try using val var virtual void volatile when where while", .types = "boolean bool byte char double float int long short string", .constants = "true false null nil" },
    .{ .name = "JSON", .files = &.{ ".json", ".jsonc", ".jsonl", ".webmanifest", "bun.lock" }, .line = &.{"//"}, .open = "/*", .close = "*/", .quotes = "\"", .json_keys = true },
    .{ .name = "TOML", .files = &.{ ".toml", ".ini", ".cfg", ".conf", ".desktop", ".service", ".env", ".properties", "Cargo.lock" }, .line = &.{ "#", ";" }, .multi = &.{ "\"\"\"", "'''" }, .ident = "-.", .keys = true },
    .{ .name = "YAML", .files = &.{ ".yaml", ".yml" }, .line = &.{"#"}, .ident = "-", .keys = true, .json_keys = true, .constants = "true false null yes no on off", .indent_after = "{[:" },
    .{ .name = "Shell", .files = &.{ ".sh", ".bash", ".zsh", ".fish", ".bashrc", ".zshrc", ".profile", "PKGBUILD" }, .line = &.{"#"}, .sigils = "$", .ident = "-", .keywords = "if then else elif fi for in do done while until case esac function return local export set end begin switch and or not test echo cd source alias exit" },
    .{ .name = "Make", .files = &.{ "Makefile", "makefile", ".mk", "Dockerfile", "Containerfile", "justfile", ".cmake", "CMakeLists.txt" }, .line = &.{"#"}, .sigils = "$", .ident = "-", .keywords = "include ifeq ifneq ifdef ifndef else endif define endef export FROM RUN COPY ADD CMD ENTRYPOINT ENV ARG WORKDIR EXPOSE VOLUME USER LABEL" },
    .{ .name = "Lua", .files = &.{".lua"}, .line = &.{"--"}, .keywords = "and break do else elseif end for function goto if in local not or repeat return then until while", .constants = "true false nil self" },
    .{ .name = "Ruby", .files = &.{ ".rb", "Gemfile", "Rakefile", ".ex", ".exs" }, .line = &.{"#"}, .sigils = "@", .keywords = "alias and begin break case class def defmodule defp do else elsif end ensure fn for if in module next not or raise redo require rescue retry return self super then unless until when while yield", .constants = "true false nil" },
    .{ .name = "SQL", .files = &.{".sql"}, .line = &.{"--"}, .open = "/*", .close = "*/", .keywords = "select from where insert into values update set delete create table index view drop alter add primary key foreign references join left right inner outer on group by order having limit offset as and or not in is distinct union all case when then else end begin commit rollback SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE INDEX VIEW DROP ALTER ADD PRIMARY KEY FOREIGN REFERENCES JOIN LEFT RIGHT INNER OUTER ON GROUP BY ORDER HAVING LIMIT OFFSET AS AND OR NOT IN IS DISTINCT UNION ALL CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK", .constants = "true false null NULL TRUE FALSE" },
    .{ .name = "CSS", .files = &.{ ".css", ".scss", ".less" }, .open = "/*", .close = "*/", .line = &.{}, .ident = "-", .sigils = "@#.$", .keys = true, .constants = "none auto inherit initial unset important" },
    .{ .name = "HTML", .files = &.{ ".html", ".htm", ".xml", ".svg", ".vue", ".svelte", ".astro" }, .open = "<!--", .close = "-->", .style = .markup },
    .{ .name = "Markdown", .files = &.{ ".md", ".markdown", ".mdx" }, .style = .markdown, .quotes = "", .indent_after = "" },
    .{ .name = "Diff", .files = &.{ ".diff", ".patch" }, .quotes = "", .constants = "" },
    .{ .name = "Typst", .files = &.{".typ"}, .line = &.{"//"}, .open = "/*", .close = "*/", .quotes = "\"", .sigils = "#", .ident = "-", .keywords = "let set show import include if else for while return", .constants = "true false none auto" },
};

pub fn detect(name: []const u8, head: []const u8) *const Lang {
    for (&langs) |*l| for (l.files) |f| if (std.mem.endsWith(u8, name, f) and (f[0] == '.' or f.len == name.len)) return l;
    if (std.mem.startsWith(u8, head, "#!")) {
        const first = head[0 .. std.mem.findScalar(u8, head, '\n') orelse head.len];
        const table = [_]struct { []const u8, []const u8 }{ .{ "python", "Python" }, .{ "node", "JavaScript" }, .{ "bun", "TypeScript" }, .{ "ruby", "Ruby" }, .{ "lua", "Lua" }, .{ "sh", "Shell" } };
        for (table) |t| if (std.mem.find(u8, first, t[0]) != null) {
            for (&langs) |*l| if (std.mem.eql(u8, l.name, t[1])) return l;
        };
    }
    return &Lang.plain;
}

fn has(words: []const u8, w: []const u8) bool {
    var it = std.mem.splitScalar(u8, words, ' ');
    while (it.next()) |x| if (std.mem.eql(u8, x, w)) return true;
    return false;
}

fn starts(s: []const u8, i: usize, p: []const u8) bool {
    return p.len > 0 and std.mem.startsWith(u8, s[i..], p);
}

/// Colour one line (without its newline) and return the next line's state.
pub fn line(lang: *const Lang, from: State, s: []const u8, out: []Kind) State {
    @memset(out[0..s.len], .text);
    var st = from;
    if (lang.name.len == 4 and std.mem.eql(u8, lang.name, "Diff")) {
        const k: Kind = if (s.len == 0) .text else switch (s[0]) {
            '+' => .string,
            '-' => .constant,
            '@' => .keyword,
            ' ' => .text,
            else => .comment,
        };
        @memset(out[0..s.len], k);
        return .{};
    }
    if (lang.style == .markdown) return markdown(st, s, out);

    var i: usize = 0;
    const lead = for (s, 0..) |c, n| {
        if (c != ' ' and c != '\t') break n;
    } else s.len;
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
                const d = lang.multi[st.n];
                const b = i;
                while (i < s.len) {
                    if (s[i] == '\\') {
                        i = @min(i + 2, s.len);
                    } else if (starts(s, i, d)) {
                        i += d.len;
                        st.in = .code;
                        st.n = 0;
                        break;
                    } else i += 1;
                }
                paintString(s, b, i, out);
                continue :scan;
            },
            else => {},
        }
        const c = s[i];
        if (starts(s, i, lang.open)) {
            st.in = .comment;
            st.n = 1;
            @memset(out[i..][0..lang.open.len], .comment);
            i += lang.open.len;
            continue;
        }
        if (lang.style == .markup) {
            i = markup(&st, s, i, out);
            continue;
        }
        for (lang.line) |p| if (starts(s, i, p) and (p[0] != '#' or i == 0 or s[i - 1] == ' ' or s[i - 1] == '\t')) {
            @memset(out[i..], .comment);
            return st;
        };
        for (lang.multi, 0..) |d, n| if (starts(s, i, d)) {
            @memset(out[i..][0..d.len], .string);
            i += d.len;
            st.in = .string;
            st.n = @intCast(n);
            continue :scan;
        };
        if (c == '\\' and starts(s, i, "\\\\") and lang.char_quote and i == lead) {
            @memset(out[i..], .string); // Zig multi-line string
            return st;
        }
        if (std.mem.findScalar(u8, lang.quotes, c) != null) {
            const e = stringEnd(s, i);
            if (c == '\'' and lang.char_quote and !(e - i >= 3 and e - i <= 12 and s[e - 1] == '\'')) {
                i += 1; // a lifetime
                continue;
            }
            var k: Kind = .string;
            if (lang.json_keys) {
                var j = e;
                while (j < s.len and s[j] == ' ') j += 1;
                if (j < s.len and s[j] == ':') k = .property;
            }
            if (k == .string) paintString(s, i, e, out) else @memset(out[i..e], k);
            i = e;
            continue;
        }
        if (std.ascii.isDigit(c)) {
            const b = i;
            while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '_' or (s[i] == '.' and i + 1 < s.len and std.ascii.isDigit(s[i + 1])))) i += 1;
            @memset(out[b..i], .number);
            continue;
        }
        const sigil = std.mem.findScalar(u8, lang.sigils, c) != null and i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '_');
        if (sigil or std.ascii.isAlphabetic(c) or c == '_' or c >= 0x80) {
            const b = i;
            i += 1;
            while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '_' or s[i] >= 0x80 or std.mem.findScalar(u8, lang.ident, s[i]) != null)) i += 1;
            @memset(out[b..i], if (sigil) .func else word(lang, s, b, i, lead));
            continue;
        }
        if (c != ' ' and c != '\t') out[i] = switch (c) {
            '(', '[', '{' => blk: {
                st.depth +|= 1;
                break :blk bracket(st.depth);
            },
            ')', ']', '}' => blk: {
                defer st.depth -|= 1;
                break :blk bracket(st.depth);
            },
            else => .punct,
        };
        i += 1;
    }
    return st;
}

fn bracket(depth: u16) Kind {
    return switch (depth % 3) {
        1 => .bracket1,
        2 => .bracket2,
        else => .bracket3,
    };
}

/// A string, with its backslash escapes marked.
fn paintString(s: []const u8, from: usize, to: usize, out: []Kind) void {
    @memset(out[from..to], .string);
    var i = from;
    while (i + 1 < to) : (i += 1) if (s[i] == '\\') {
        @memset(out[i .. i + 2], .escape);
        i += 1;
    };
}

fn stringEnd(s: []const u8, at: usize) usize {
    var i = at + 1;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\') i += 1 else if (s[i] == s[at]) return i + 1;
    }
    return s.len;
}

fn word(lang: *const Lang, s: []const u8, b: usize, e: usize, lead: usize) Kind {
    const w = s[b..e];
    var j = e;
    while (j < s.len and s[j] == ' ') j += 1;
    const next = if (j < s.len) s[j] else 0;
    if (lang.keys and (b == lead or (b == lead + 2 and s[lead] == '-')) and (next == ':' or next == '=')) return .property;
    const member = b > 0 and s[b - 1] == '.';
    if (!member) {
        if (has(lang.keywords, w)) return .keyword;
        if (has(lang.constants, w)) return .constant;
        if (has(lang.types, w)) return .type;
    }
    if (lang.keywords.len == 0) return .text;
    if (w.len > 1 and (w[0] == 'u' or w[0] == 'i') and lang.char_quote) {
        for (w[1..]) |c| {
            if (!std.ascii.isDigit(c)) break;
        } else return .type;
    }
    if (e < s.len and (s[e] == '(' or (s[e] == '!' and e + 1 < s.len and s[e + 1] == '('))) return .func;
    if (std.ascii.isUpper(w[0])) {
        for (w) |c| if (std.ascii.isLower(c)) return .type;
        return .constant;
    }
    return if (member) .property else .variable;
}

fn markup(st: *State, s: []const u8, at: usize, out: []Kind) usize {
    var i = at;
    if (st.in != .tag) {
        if (s[i] == '<' and i + 1 < s.len and (std.ascii.isAlphabetic(s[i + 1]) or s[i + 1] == '/' or s[i + 1] == '!' or s[i + 1] == '?')) {
            out[i] = .punct;
            i += 1;
            if (s[i] == '/' or s[i] == '!' or s[i] == '?') {
                out[i] = .punct;
                i += 1;
            }
            const b = i;
            while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '-' or s[i] == ':' or s[i] == '.')) i += 1;
            @memset(out[b..i], .keyword);
            st.in = .tag;
            return i;
        }
        if (s[i] == '&') {
            const b = i;
            while (i < s.len and s[i] != ';' and s[i] != ' ') i += 1;
            if (i < s.len) i += 1;
            @memset(out[b..i], .constant);
            return i;
        }
        return i + 1;
    }
    const c = s[i];
    if (c == '>') {
        out[i] = .punct;
        st.in = .code;
        return i + 1;
    }
    if (c == '"' or c == '\'') {
        const e = stringEnd(s, i);
        @memset(out[i..e], .string);
        return e;
    }
    if (std.ascii.isAlphabetic(c) or c == ':' or c == '@') {
        const b = i;
        while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "-:@._", s[i]) != null)) i += 1;
        @memset(out[b..i], .property);
        return i;
    }
    out[i] = .punct;
    return i + 1;
}

fn markdown(st: State, s: []const u8, out: []Kind) State {
    const t = std.mem.trimStart(u8, s, " ");
    if (std.mem.startsWith(u8, t, "```") or std.mem.startsWith(u8, t, "~~~")) {
        @memset(out[0..s.len], .comment);
        return if (st.in == .fence) .{} else .{ .in = .fence };
    }
    if (st.in == .fence) {
        @memset(out[0..s.len], .string);
        return st;
    }
    if (t.len == 0) return st;
    const lead = s.len - t.len;
    if (t[0] == '#') {
        @memset(out[0..s.len], .heading);
        return st;
    }
    if (t[0] == '>') {
        @memset(out[0..s.len], .comment);
        return st;
    }
    if (t.len > 1 and t[1] == ' ' and std.mem.findScalar(u8, "-*+", t[0]) != null) out[lead] = .keyword;
    var i = lead;
    while (i < s.len) {
        const c = s[i];
        const close: ?usize = switch (c) {
            '`' => std.mem.findScalarPos(u8, s, i + 1, '`'),
            '*' => if (starts(s, i, "**")) (if (std.mem.findPos(u8, s, i + 2, "**")) |e| e + 1 else null) else null,
            else => null,
        };
        if (close) |e| {
            @memset(out[i .. e + 1], if (c == '`') .string else .constant);
            i = e + 1;
            continue;
        }
        if (c == '[') if (std.mem.findPos(u8, s, i, "](")) |m| if (std.mem.findScalarPos(u8, s, m, ')')) |e| {
            @memset(out[i .. m + 1], .func);
            @memset(out[m + 1 .. e + 1], .comment);
            i = e + 1;
            continue;
        };
        i += 1;
    }
    return st;
}

test "states and kinds" {
    const eq = std.testing.expectEqual;
    var k: [80]Kind = undefined;
    const rust = detect("a.rs", "");
    const a = line(rust, .{}, "let x = 'a'; /* one /* two */", &k);
    try eq(.keyword, k[0]);
    try eq(.string, k[9]);
    try eq(State{ .in = .comment, .n = 1 }, a);
    try eq(State{}, line(rust, a, "end */ fn go(&'a self)", &k));
    try eq(.comment, k[0]);
    try eq(.keyword, k[7]);
    try eq(.func, k[10]);
    try eq(.keyword, k[17]); // self, not a string opened by the lifetime
    const py = detect("x", "#!/usr/bin/env python3\n");
    const b = line(py, .{}, "x = \"\"\"doc", &k);
    try eq(.string, b.in);
    try eq(State{}, line(py, b, "more\"\"\" + 12", &k));
    try eq(.number, k[10]);
    _ = line(detect("package.json", ""), .{}, "\"a\": \"b\"", &k);
    try eq(.property, k[1]);
    try eq(.string, k[6]);
    try eq(.fence, line(detect("README.md", ""), .{}, "```zig", &k).in);
    // Any bytes in any language must be survivable.
    var prng: std.Random.DefaultPrng = .init(3);
    for (&langs) |*l| {
        var st: State = .{};
        for (0..300) |_| {
            var buf: [60]u8 = undefined;
            for (&buf) |*c| c.* = "\"'`\\/*-<>!&#@.a1 =:[](){}\xff"[prng.random().uintLessThan(usize, 26)];
            st = line(l, st, buf[0..prng.random().uintAtMost(usize, 60)], &k);
        }
    }
}

test "brackets, escapes and names" {
    const eq = std.testing.expectEqual;
    var k: [80]Kind = undefined;
    const zig = detect("a.zig", "");
    const a = line(zig, .{}, "foo.bar({ \"a\\n\"", &k);
    try eq(.variable, k[0]);
    try eq(.func, k[4]);
    try eq(.bracket1, k[7]);
    try eq(.bracket2, k[8]);
    try eq(.string, k[11]);
    try eq(.escape, k[12]);
    try eq(2, a.depth);
    const b = line(zig, a, "})", &k);
    try eq(.bracket2, k[0]);
    try eq(.bracket1, k[1]);
    try eq(State{}, b);
}
