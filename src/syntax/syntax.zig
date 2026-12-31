//! Line-at-a-time highlighting. Each line starts from a small state (inside a
//! comment, a multi-line string...), so any part of a file can be coloured
//! once the state at its first line is known.
const std = @import("std");

const scan = @import("code.zig").scan;
const starts = @import("code.zig").starts;
pub const Lang = @import("language.zig").Lang;
const markdown = @import("languages/markdown.zig").markdown;
const yaml = @import("languages/yaml.zig").yaml;
const mixed = @import("markup.zig").mixed;
const Inner = @import("state.zig").Inner;
pub const Kind = @import("state.zig").Kind;
pub const State = @import("state.zig").State;
pub const levels = @import("state.zig").levels;

pub const langs = [_]Lang{
    @import("languages/zig.zig").grammar,
    @import("languages/rust.zig").grammar,
    @import("languages/c.zig").grammar,
    @import("languages/cpp.zig").grammar,
    @import("languages/go.zig").grammar,
    @import("languages/typescript.zig").grammar,
    @import("languages/typescript.zig").tsx,
    @import("languages/javascript.zig").grammar,
    @import("languages/python.zig").grammar,
    @import("languages/java.zig").grammar,
    @import("languages/json.zig").grammar,
    @import("languages/toml.zig").grammar,
    @import("languages/yaml.zig").grammar,
    @import("languages/shell.zig").grammar,
    @import("languages/make.zig").grammar,
    @import("languages/lua.zig").grammar,
    @import("languages/ruby.zig").grammar,
    @import("languages/sql.zig").grammar,
    @import("languages/css.zig").grammar,
    @import("languages/html.zig").grammar,
    @import("languages/svelte.zig").grammar,
    @import("languages/vue.zig").grammar,
    @import("languages/astro.zig").grammar,
    @import("languages/markdown.zig").grammar,
    @import("languages/diff.zig").grammar,
    @import("languages/typst.zig").grammar,
    @import("languages/log.zig").grammar,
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
    return if (std.mem.endsWith(u8, name, ".txt")) &Lang.plain else &Lang.unknown;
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
    if (lang.name.len == 3 and std.mem.eql(u8, lang.name, "Log")) {
        @import("languages/log.zig").line(s, out);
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
pub fn of(x: Inner) *const Lang {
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

// ---- Markdown --------------------------------------------------------------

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

test "the language around a line" {
    try std.testing.expectEqualStrings("CSS", around(detect("a.svelte", ""), .{ .inner = .css }).name);
}
