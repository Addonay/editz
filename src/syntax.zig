//! Line-at-a-time highlighting. Each line starts from a small state (inside a
//! comment, a multi-line string...), so any part of a file can be coloured
//! once the state at its first line is known.
const std = @import("std");

pub const Kind = enum(u8) { text, comment, string, number, keyword, type, func, constant, property, punct, heading, variable, escape, bracket1, bracket2, bracket3, bracket4, bracket5, bracket6, bracket7, bracket8, bracket9, bracket10, bracket11, bracket12, bracket13 };
/// Levels of brackets with a colour of their own.
pub const levels = 13;

/// Where a line begins. It is kept for each line that was looked at.
pub const State = packed struct(u192) {
    /// `jsx` is inside of a tag and `text` between tags, in JavaScript.
    in: enum(u4) { code, comment, string, fence, tag, jsx, text } = .code,
    /// Comment depth, or what kind of string is open; see `Str`.
    n: u12 = 0,
    /// Open brackets around this point.
    depth: u16 = 0,
    // The next are for languages inside of another.
    /// What this is written in, if not in the language of the file.
    inner: Inner = .none,
    /// What ends that.
    until: enum(u3) { script, style, bracket, rule, quote } = .script,
    /// It began inside a tag.
    tagged: bool = false,
    /// Inside a value in a tag.
    quote: enum(u2) { none, single, double } = .none,
    /// What follows the tag that is open.
    next: Inner = .none,
    /// The attribute before this point runs code; a tag in JavaScript is a
    /// closing one; a value in CSS or a command in a shell goes on.
    live: bool = false,
    /// The word that ends a string, as a number, or the least indentation
    /// that goes on with one in YAML.
    end: u16 = 0,
    /// The language of a fence in Markdown, counted from one, and the fence.
    fence: u6 = 0,
    ticks: u4 = 0,
    tilde: bool = false,
    /// What to go back to after the brackets that are open now.
    frames: u4 = 0,
    stack: u112 = 0,
    _: u4 = 0,

    const Back = enum(u2) { code, string, jsx, text };
    const Frame = packed struct(u8) { to: Back, depth: u6 };

    /// After the brackets that open next, go back to where this is.
    /// Deeper than there is room for, it just goes on as code.
    fn push(st: *State, to: Back) void {
        if (st.frames == 14) return;
        const f: Frame = .{ .to = to, .depth = @truncate(st.depth) };
        const at: u7 = @as(u7, st.frames) * 8;
        st.stack = st.stack & ~(@as(u112, 0xff) << at) | @as(u112, @as(u8, @bitCast(f))) << at;
        st.frames += 1;
    }
    /// The brackets since the last `push` have closed.
    fn pop(st: *State) ?Back {
        if (st.frames == 0) return null;
        const at: u7 = @as(u7, st.frames - 1) * 8;
        const f: Frame = @bitCast(@as(u8, @truncate(st.stack >> at)));
        if (f.depth != @as(u6, @truncate(st.depth))) return null;
        st.frames -= 1;
        st.stack &= ~(@as(u112, 0xff) << at);
        return f.to;
    }
};
const Inner = enum(u3) { none, js, ts, tsx, css };
/// Strings that can go over several lines, in `State.n`.
const Str = packed struct(u12) {
    /// Which of `Lang.multi`, or how many # follow the end in Rust.
    n: u6 = 0,
    kind: enum(u2) { plain, hashes, word } = .plain,
    /// Backslashes are nothing special.
    raw: bool = false,
    /// There can be code inside.
    holes: bool = false,
    _: u2 = 0,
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
    style: enum { code, markdown, markup, css, yaml } = .code,
    /// What else is in a file with tags.
    mix: enum { html, svelte, vue, astro } = .html,
    /// Words that are only keywords when something follows that suits them.
    soft: []const u8 = "",
    /// Letters that can stand before a string.
    prefix: []const u8 = "",
    /// Things that only some languages have.
    has: packed struct { jsx: bool = false, regex: bool = false, objects: bool = false, lifetimes: bool = false, literals: bool = false, shell: bool = false, c: bool = false, sections: bool = false } = .{},
    pub const plain: Lang = .{ .name = "Text", .files = &.{}, .quotes = "", .constants = "" };
};

const c_words = "if else for while do switch case default break continue return goto sizeof typedef struct union enum static const extern inline volatile register restrict auto";
const js_words = "if else for while do switch case default break continue return function const let var class extends new delete typeof instanceof in of import export from as async await yield try catch finally throw static get set super this void with debugger interface type enum implements declare namespace abstract readonly public private protected keyof infer is satisfies override accessor";

pub const langs = [_]Lang{
    .{ .name = "Zig", .files = &.{ ".zig", ".zon" }, .line = &.{"//"}, .char_quote = true, .sigils = "@", .has = .{ .literals = true }, .keywords = "addrspace align allowzero and asm break callconv catch comptime const continue defer else enum errdefer error export extern fn for if inline linksection noalias noinline nosuspend opaque or orelse packed pub resume return struct suspend switch test threadlocal try union var volatile while", .types = "anyframe anytype bool void noreturn type anyerror anyopaque usize isize f16 f32 f64 f80 f128 comptime_int comptime_float c_int c_uint c_long c_ulong c_char", .constants = "true false null undefined unreachable" },
    .{ .name = "Rust", .files = &.{".rs"}, .line = &.{"//"}, .open = "/*", .close = "*/", .nested = true, .char_quote = true, .multi = &.{"\""}, .soft = "union", .prefix = "r b br c cr", .has = .{ .lifetimes = true }, .keywords = "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type union unsafe use where while", .types = "bool char str u8 u16 u32 u64 u128 usize i8 i16 i32 i64 i128 isize f32 f64", .constants = "true false" },
    .{ .name = "C", .files = &.{ ".c", ".h" }, .line = &.{"//"}, .open = "/*", .close = "*/", .sigils = "#", .prefix = "L u U u8", .has = .{ .c = true }, .keywords = c_words, .types = "int char float double void long short signed unsigned bool size_t ssize_t uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t uintptr_t FILE", .constants = "NULL true false" },
    .{ .name = "C++", .files = &.{ ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".cu", ".glsl", ".wgsl", ".hlsl" }, .line = &.{"//"}, .open = "/*", .close = "*/", .sigils = "#", .soft = "final override import module export fn let var", .prefix = "L u U u8 R LR uR UR u8R", .has = .{ .c = true }, .keywords = c_words ++ " class public private protected virtual override final namespace using template typename new delete this try catch throw operator friend constexpr noexcept concept requires import module export co_await co_return co_yield fn let var", .types = "int char float double void long short signed unsigned bool size_t string vector uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t vec2 vec3 vec4 mat4", .constants = "nullptr NULL true false" },
    .{ .name = "Go", .files = &.{".go"}, .line = &.{"//"}, .open = "/*", .close = "*/", .multi = &.{"`"}, .keywords = "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var", .types = "bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any", .constants = "true false nil iota" },
    .{ .name = "TypeScript", .files = &.{ ".ts", ".mts", ".cts" }, .line = &.{"//"}, .open = "/*", .close = "*/", .multi = &.{"`"}, .ident = "$", .has = .{ .regex = true, .objects = true }, .soft = "type get set of from as is infer declare namespace abstract readonly public private protected satisfies async static enum interface implements debugger override accessor", .keywords = js_words, .types = "string number boolean any unknown never object symbol bigint", .constants = "true false null undefined NaN Infinity" },
    .{ .name = "TypeScript", .files = &.{".tsx"}, .line = &.{"//"}, .open = "/*", .close = "*/", .multi = &.{"`"}, .ident = "$", .has = .{ .regex = true, .objects = true, .jsx = true }, .soft = "type get set of from as is infer declare namespace abstract readonly public private protected satisfies async static enum interface implements debugger override accessor", .keywords = js_words, .types = "string number boolean any unknown never object symbol bigint", .constants = "true false null undefined NaN Infinity" },
    .{ .name = "JavaScript", .files = &.{ ".js", ".jsx", ".mjs", ".cjs" }, .line = &.{"//"}, .open = "/*", .close = "*/", .multi = &.{"`"}, .ident = "$", .has = .{ .regex = true, .objects = true, .jsx = true }, .soft = "type get set of from as is infer declare namespace abstract readonly public private protected satisfies async static enum interface implements debugger override accessor", .keywords = js_words, .constants = "true false null undefined NaN Infinity" },
    .{ .name = "Python", .files = &.{ ".py", ".pyi" }, .line = &.{"#"}, .multi = &.{ "\"\"\"", "'''" }, .sigils = "@", .prefix = "r b f u t rb br fr rf tr rt", .soft = "match case type", .indent_after = "{([:", .keywords = "and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal type not or pass raise return try while with yield", .types = "int float str bool bytes list dict set tuple object type", .constants = "True False None self cls" },
    .{ .name = "Java", .files = &.{ ".java", ".kt", ".kts", ".cs", ".swift", ".scala", ".dart" }, .line = &.{"//"}, .open = "/*", .close = "*/", .sigils = "@", .keywords = "abstract as break case catch class const continue data default do else enum extends final finally for fun func guard if implements import in instanceof interface internal is let namespace native new object open override package private protected public return sealed static struct super switch synchronized this throw throws try using val var virtual void volatile when where while", .types = "boolean bool byte char double float int long short string", .constants = "true false null nil" },
    .{ .name = "JSON", .files = &.{ ".json", ".jsonc", ".jsonl", ".webmanifest", "bun.lock" }, .line = &.{"//"}, .open = "/*", .close = "*/", .quotes = "\"", .json_keys = true },
    .{ .name = "TOML", .files = &.{ ".toml", ".ini", ".cfg", ".conf", ".desktop", ".service", ".env", ".properties", "Cargo.lock" }, .line = &.{ "#", ";" }, .multi = &.{ "\"\"\"", "'''" }, .ident = "-.", .has = .{ .sections = true }, .keys = true },
    .{ .name = "YAML", .files = &.{ ".yaml", ".yml" }, .line = &.{"#"}, .ident = "-", .style = .yaml, .keys = true, .json_keys = true, .constants = "true false null yes no on off", .indent_after = "{[:" },
    .{ .name = "Shell", .files = &.{ ".sh", ".bash", ".zsh", ".fish", ".bashrc", ".zshrc", ".profile", "PKGBUILD" }, .line = &.{"#"}, .sigils = "$", .quotes = "", .multi = &.{ "\"", "'" }, .has = .{ .shell = true }, .ident = "-", .constants = "", .keywords = "if then else elif fi for in do done while until case esac function return local export readonly declare unset end begin switch and or not exit break continue" },
    .{ .name = "Make", .files = &.{ "Makefile", "makefile", ".mk", "Dockerfile", "Containerfile", "justfile", ".cmake", "CMakeLists.txt" }, .line = &.{"#"}, .sigils = "$", .ident = "-", .keywords = "include ifeq ifneq ifdef ifndef else endif define endef export FROM RUN COPY ADD CMD ENTRYPOINT ENV ARG WORKDIR EXPOSE VOLUME USER LABEL" },
    .{ .name = "Lua", .files = &.{".lua"}, .line = &.{"--"}, .keywords = "and break do else elseif end for function goto if in local not or repeat return then until while", .constants = "true false nil self" },
    .{ .name = "Ruby", .files = &.{ ".rb", "Gemfile", "Rakefile", ".ex", ".exs" }, .line = &.{"#"}, .sigils = "@", .keywords = "alias and begin break case class def defmodule defp do else elsif end ensure fn for if in module next not or raise redo require rescue retry return self super then unless until when while yield", .constants = "true false nil" },
    .{ .name = "SQL", .files = &.{".sql"}, .line = &.{"--"}, .open = "/*", .close = "*/", .keywords = "select from where insert into values update set delete create table index view drop alter add primary key foreign references join left right inner outer on group by order having limit offset as and or not in is distinct union all case when then else end begin commit rollback SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE INDEX VIEW DROP ALTER ADD PRIMARY KEY FOREIGN REFERENCES JOIN LEFT RIGHT INNER OUTER ON GROUP BY ORDER HAVING LIMIT OFFSET AS AND OR NOT IN IS DISTINCT UNION ALL CASE WHEN THEN ELSE END BEGIN COMMIT ROLLBACK", .constants = "true false null NULL TRUE FALSE" },
    .{ .name = "CSS", .files = &.{ ".css", ".scss", ".less" }, .open = "/*", .close = "*/", .line = &.{}, .ident = "-", .style = .css, .sigils = "@#.$", .keys = true, .constants = "none auto inherit initial unset important" },
    .{ .name = "HTML", .files = &.{ ".html", ".htm", ".xml", ".svg" }, .open = "<!--", .close = "-->", .style = .markup },
    .{ .name = "Svelte", .files = &.{".svelte"}, .open = "<!--", .close = "-->", .style = .markup, .mix = .svelte },
    .{ .name = "Vue", .files = &.{".vue"}, .open = "<!--", .close = "-->", .style = .markup, .mix = .vue },
    .{ .name = "Astro", .files = &.{".astro"}, .open = "<!--", .close = "-->", .style = .markup, .mix = .astro },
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

// ---- tables ----------------------------------------------------------------

const Entry = struct { word: []const u8, kind: Kind, soft: bool = false };
const Class = packed struct(u8) {
    space: bool = false,
    /// Begins a word, and goes on with one.
    start: bool = false,
    more: bool = false,
    digit: bool = false,
    open: bool = false,
    close: bool = false,
    quote: bool = false,
    /// Something to look at more closely.
    special: bool = false,
};
/// What is worked out about a language before the program runs.
const Table = struct {
    class: [256]Class,
    words: []const Entry,
    slots: [512]u8,

    fn find(t: *const Table, w: []const u8) ?Entry {
        if (w.len > 24) return null;
        var i = hash(w);
        while (t.slots[i] != 0) : (i = (i + 1) % 512) {
            const e = t.words[t.slots[i] - 1];
            if (std.mem.eql(u8, e.word, w)) return e;
        }
        return null;
    }
};
fn hash(w: []const u8) usize {
    return (w.len * 37 + @as(usize, w[0]) * 11 + @as(usize, w[w.len - 1]) * 131 + @as(usize, w[w.len / 2]) * 29) % 512;
}
/// A few bytes as a number that is never zero.
fn mark16(w: []const u8) u16 {
    return @as(u16, @truncate(std.hash.Fnv1a_32.hash(w))) | 1;
}

fn tableFor(comptime l: Lang) Table {
    @setEvalBranchQuota(400_000);
    var t: Table = .{ .class = @splat(.{}), .words = &.{}, .slots = @splat(0) };
    for (&t.class, 0..) |*c, i| {
        const b: u8 = i;
        c.space = b == ' ' or b == '\t';
        c.start = std.ascii.isAlphabetic(b) or b == '_' or b >= 0x80;
        c.digit = std.ascii.isDigit(b);
        c.more = c.start or c.digit;
        c.open = b == '(' or b == '[' or b == '{';
        c.close = b == ')' or b == ']' or b == '}';
    }
    for (l.ident) |b| t.class[b].more = true;
    if (std.mem.findScalar(u8, l.ident, '$') != null) t.class['$'].start = true;
    for (l.quotes) |b| t.class[b].quote = true;
    if (l.open.len > 0) t.class[l.open[0]].special = true;
    for (l.line) |x| t.class[x[0]].special = true;
    for (l.multi) |x| t.class[x[0]].special = true;
    for (l.sigils) |b| t.class[b].special = true;
    if (l.char_quote or l.has.shell) t.class['\\'].special = true;
    if (l.has.regex) t.class['/'].special = true;
    if (l.has.jsx or l.has.shell) t.class['<'].special = true;
    if (l.has.sections) t.class['['].special = true;
    var words: []const Entry = &.{};
    for (.{ l.keywords, l.constants, l.types }, .{ Kind.keyword, Kind.constant, Kind.type }) |all, kind| {
        var it = std.mem.tokenizeScalar(u8, all, ' ');
        while (it.next()) |w| {
            var soft = false;
            var is = std.mem.tokenizeScalar(u8, l.soft, ' ');
            while (is.next()) |x| if (std.mem.eql(u8, x, w)) {
                soft = kind == .keyword;
            };
            var at = hash(w);
            const twice = while (t.slots[at] != 0) : (at = (at + 1) % 512) {
                if (std.mem.eql(u8, words[t.slots[at] - 1].word, w)) break true;
            } else false;
            if (twice) continue;
            words = words ++ .{Entry{ .word = w, .kind = kind, .soft = soft }};
            t.slots[at] = words.len;
        }
    }
    t.words = words;
    return t;
}
const plain_table = tableFor(Lang.plain);
const tables = blk: {
    var t: [langs.len]Table = undefined;
    for (&t, langs) |*x, l| x.* = tableFor(l);
    break :blk t;
};
fn tableOf(lang: *const Lang) *const Table {
    const at = (@intFromPtr(lang) -% @intFromPtr(&langs)) / @sizeOf(Lang);
    return if (at < langs.len) &tables[at] else &plain_table;
}

/// The language that a fence in Markdown names.
pub fn byName(name: []const u8) *const Lang {
    const Short = struct { []const u8, []const u8 };
    const short = [_]Short{ .{ "python", "py" }, .{ "javascript", "js" }, .{ "typescript", "ts" }, .{ "rust", "rs" }, .{ "bash", "sh" }, .{ "shell", "sh" }, .{ "console", "sh" }, .{ "fish", "sh" }, .{ "c++", "cpp" }, .{ "golang", "go" }, .{ "markdown", "md" }, .{ "yml", "yaml" }, .{ "make", "mk" }, .{ "makefile", "mk" } };
    var ending = name;
    for (short) |x| if (std.ascii.eqlIgnoreCase(x[0], name)) {
        ending = x[1];
    };
    var tmp: [40]u8 = undefined;
    const s = std.fmt.bufPrint(&tmp, "x.{s}", .{ending}) catch return &Lang.plain;
    _ = std.ascii.lowerString(&tmp, s);
    return detect(s, "");
}

fn starts(s: []const u8, i: usize, p: []const u8) bool {
    return p.len > 0 and std.mem.startsWith(u8, s[i..], p);
}

/// Colour one line (without its newline) and return the next line's state.
pub fn line(lang: *const Lang, from: State, s: []const u8, out: []Kind) State {
    @memset(out[0..s.len], .text);
    var st = from;
    if (starts(s, 0, "#!/")) {
        @memset(out[0..s.len], .comment);
        return st;
    }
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
    switch (lang.style) {
        .markdown => return markdown(st, s, out),
        .markup => mixed(lang, &st, s, out),
        .yaml => yaml(lang, &st, s, out),
        .code, .css => _ = scan(lang, &st, s, 0, out, false),
    }
    return st;
}

/// The language around a line that begins with `st`.
pub fn around(lang: *const Lang, st: State) *const Lang {
    if (st.fence > 0 and st.fence <= langs.len) return &langs[st.fence - 1];
    return switch (st.inner) {
        .none => lang,
        else => |x| of(x),
    };
}
fn of(x: Inner) *const Lang {
    return switch (x) {
        .none => &Lang.plain,
        .js => named("JavaScript"),
        .ts => named("TypeScript"),
        .tsx => comptime detect("x.tsx", ""),
        .css => named("CSS"),
    };
}
fn named(comptime name: []const u8) *const Lang {
    return comptime for (&langs) |*l| {
        if (std.mem.eql(u8, l.name, name)) break l;
    } else unreachable;
}

/// Colour code from `from` on. With `closing` it ends after the bracket that
/// closes the first one. Returns where it ended.
fn scan(lang: *const Lang, state: *State, s: []const u8, from: usize, out: []Kind, closing: bool) usize {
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

fn bracket(depth: u16) Kind {
    return @fromBackingInt(@backingInt(Kind.bracket1) + @as(u8, @intCast((depth -| 1) % levels)));
}

/// Whether one of some words is `w`.
fn among(words: []const u8, w: []const u8) bool {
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
fn string(lang: *const Lang, st: *State, s: []const u8, from: usize, out: []Kind) usize {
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

fn numberEnd(s: []const u8, at: usize) usize {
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

fn word(lang: *const Lang, t: *const Table, s: []const u8, b: usize, e: usize, lead: usize, names: Kind) Kind {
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

// ---- tags in JavaScript ----------------------------------------------------

/// Whether `<` begins a tag, and not the types of a function.
fn beginsElement(s: []const u8, at: usize) bool {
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
fn opening(st: *State, s: []const u8, at: usize, out: []Kind) usize {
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
fn element(st: *State, s: []const u8, at: usize, out: []Kind) usize {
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
fn children(st: *State, s: []const u8, at: usize, out: []Kind) usize {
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

// ---- CSS -------------------------------------------------------------------

fn css(lang: *const Lang, state: *State, s: []const u8, from: usize, out: []Kind) usize {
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
fn closingParen(s: []const u8, at: usize) usize {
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

// ---- YAML ------------------------------------------------------------------

fn yaml(lang: *const Lang, st: *State, s: []const u8, out: []Kind) void {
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

/// A file with tags, and with code between and inside of them.
fn mixed(lang: *const Lang, st: *State, s: []const u8, out: []Kind) void {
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
fn tag(lang: *const Lang, st: *State, s: []const u8, from: usize, out: []Kind) usize {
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

// ---- Markdown --------------------------------------------------------------

fn markdown(from: State, s: []const u8, out: []Kind) State {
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
        if (st.fence == 0 or st.fence > langs.len) {
            @memset(out[0..s.len], .string);
            return st;
        }
        // Coloured as what it says it is.
        var in = st;
        in.fence = 0;
        in.ticks = 0;
        in.tilde = false;
        if (in.in == .fence) in.in = .code;
        in = line(&langs[st.fence - 1], in, s, out);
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
        const at = (@intFromPtr(lang) -% @intFromPtr(&langs)) / @sizeOf(Lang);
        // Not itself, which would have fences of its own.
        const known = name.len > 0 and at < langs.len and lang.style != .markdown;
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
            for (&buf) |*c| c.* = "\"'`\\/*-<>!&#@.a1 =:[](){}\xff$rfR|;~_+ "[prng.random().uintLessThan(usize, 37)];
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
    // Every level has its own colour, and then they start again.
    _ = line(zig, .{}, "((((((((((((((", &k);
    for (0..14) |i| try eq(@as(Kind, @fromBackingInt(@intCast(@backingInt(Kind.bracket1) + i % levels))), k[i]);
}

test "code inside of tags" {
    const eq = std.testing.expectEqual;
    var k: [120]Kind = undefined;
    const Case = struct { file: []const u8, lines: []const []const u8, marks: []const []const u8 };
    // One letter for each byte: k keyword, v variable, s string, p property,
    // f function, t type, c comment, n number, o constant, . anything.
    const cases = [_]Case{
        .{ .file = "a.svelte", .lines = &.{
            "<script lang=\"ts\">",
            "  let n: number = $state(1); /* x",
            "  y */ const s = `a",
            "  b`;</script>",
            "{#if n > 1}<b class=\"x {n} y\" on:click={() => go(1)}>hi {n}</b>{:else}no{/if}",
            "<style>",
            ".a { color: red }",
            "</style><p>let</p>",
        }, .marks = &.{ ".kkkkkk pppp.ssss.", "  kkk v. tttttt . ffffff.n.. cccc", "cccccc kkkkk v . ss", "ssss...kkkkkk.", ".kkk v . n..k ppppp.sss.v.sss pppppppp.... .. ff.n...   .v...k..kkkkk.  .kkk.", ".kkkkk.", "ff . ppppp.     .", "..kkkkk..k.   ..k." } },
        .{ .file = "a.rs", .lines = &.{
            "impl<'a> Foo<'a> { fn b(c: &'a str) -> char { 'x' } }",
            "let s = r#\"a\" b\"#; let r#type = f().await;",
            "let t = \"one",
            "two\"; vec![1.5e-3, 0xff]",
        }, .marks = &.{ "kkkk.oo. ttt.oo. . kk f.v. .oo ttt. .. tttt . sss . .", "kkk v . sssssssss. kkk vvvvvv . f...kkkkk.", "kkk v . ssss", "ssss. ffff.nnnnnn. nnnn." } },
        .{ .file = "a.ts", .lines = &.{
            "const a = b / c / d, e = /[/\"]+/g.test(f);",
            "x = `a ${{ b: `n ${1}` }} c",
            "d`; type T = { type: number }; type.of = from;",
        }, .marks = &.{ "kkkkk v . v . v . v. v . eeeeeeee.ffff.v..", "v . sss... p. sss..n.s ..ss", "ss. kkkk t . . pppp. tttttt .. vvvv.pp . vvvv." } },
        .{ .file = "a.tsx", .lines = &.{
            "return <A.B c=\"d\" e={f < 1} g>",
            "  it's {h ? <i /> : `j`} for if",
            "</A.B>;",
            "const k = <T,>(x: T) => a < b;",
        }, .marks = &.{ "kkkkkk .ttt p.sss p..v . n. p.", "       .v . .k .. . sss.       ", "..ttt..", "kkkkk v . .t...v. t. .. v . v." } },
        .{ .file = "a.py", .lines = &.{
            "a = f\"b {c + 1:>4} {{d}}\" + rb'\\'",
            "match (a, b):",
            "match = \"\"\"x",
            "y\"\"\"",
        }, .marks = &.{ "v . ssss.v . nooo.seessss . sssss", "kkkkk .v. v..", "vvvvv . ssss", "ssss" } },
        .{ .file = "a.zig", .lines = &.{"const a = @import(b); .{ .c = .d, .e == x.f }"}, .marks = &.{"kkkkk.v...kkkkkkk.v.......p....o...o....v.p.."} },
        .{ .file = "a.c", .lines = &.{ "#include <a.h>", "size_t n = 1'000;", "#error don't" }, .marks = &.{ "kkkkkkkk sssss", "tttttt v . nnnnn.", "kkkkkkssssss" } },
        .{ .file = "a.sh", .lines = &.{
            "A=1 ls -l \"$B $(c d)\" # e's",
            "if f; then g <<'H'",
            "it's $x",
            "H",
            "fi",
        }, .marks = &.{ "v.n ff .  svvs..f  .s ccccc", "kk f. kkkk f sssss", "sssssss", "s", "kk" } },
        .{ .file = "a.css", .lines = &.{ "a:hover, .b {", "  margin: -1px auto; --c: #fff;", "  &:focus { width: calc(1px + var(--d)) }", "}" }, .marks = &.{ "koooooo. ff .", "  pppppp. nnnn oooo. vvv. nnnn.", "  .oooooo . ppppp. ffff.nnn . fff.vvv.. .", "." } },
        .{ .file = "a.yaml", .lines = &.{ "a: b c # d", "- e: |", "    x: y", "", "  f: [1, true]", "g: 1.2.3" }, .marks = &.{ "p. sss ccc", ". p. k", "ssssssss", "", "  p. .n. oooo.", "p. sssss" } },
        .{ .file = "a.toml", .lines = &.{ "[a.b] # c", "d = 1" }, .marks = &.{ ".t.t. ccc", "p . n" } },
        .{ .file = "a.md", .lines = &.{ "1. *a* **b** `c` [d](e(f)g)", "```rs", "let s = \"a", "b\";", "```", "let" }, .marks = &.{ "kk fff ooooo sss fffccccccc", "ccccc", "kkk v . ss", "ss.", "ccc", "..." } },
        .{ .file = "a.vue", .lines = &.{"<A :x=\"n + 1\" y=\"n\" @click=\"go(1)\">{{ n }}</A>"}, .marks = &.{".t pp.sv . ns p.sss pppppp.sff.n.s... v ....t."} },
        .{ .file = "a.astro", .lines = &.{ "---", "const a = 1", "---", "<p>{a}</p>" }, .marks = &.{ "...", "kkkkk v . n", "...", ".k..v...k." } },
    };
    for (cases) |c| {
        const lang = detect(c.file, "");
        var st: State = .{};
        for (c.lines, c.marks) |l, m| {
            st = line(lang, st, l, &k);
            for (m, 0..) |x, i| {
                const want: ?Kind = switch (x) {
                    'k' => .keyword,
                    'v' => .variable,
                    's' => .string,
                    'p' => .property,
                    'f' => .func,
                    't' => .type,
                    'c' => .comment,
                    'n' => .number,
                    'o' => .constant,
                    'e' => .escape,
                    else => null,
                };
                if (want) |w| eq(w, k[i]) catch |e| {
                    std.debug.print("{s}: {s} at {d}\n", .{ c.file, l, i });
                    return e;
                };
            }
        }
    }
    try std.testing.expectEqualStrings("CSS", around(detect("a.svelte", ""), .{ .inner = .css }).name);
}
