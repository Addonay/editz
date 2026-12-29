//! Tags that close themselves, in HTML and what is like it, and in JSX.
const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("../syntax/syntax.zig");
const doc_mod = @import("doc.zig");
const Doc = doc_mod.Doc;
const Edit = doc_mod.Edit;
const expectText = doc_mod.expectText;
const testDoc = doc_mod.testDoc;

/// How far back a tag can begin.
const reach = 8192;
/// In bigger files nobody counts whether a tag is closed already.
const most = 2 << 20;

/// These never have an end.
const alone = [_][]const u8{ "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr" };

fn able(d: *const Doc) bool {
    return doc_mod.prefs.close_tags and (d.lang.style == .markup or d.lang.has.jsx);
}
fn named(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "-.:_", c) != null;
}
fn isXml(d: *const Doc) bool {
    const p = d.path orelse return false;
    return std.mem.endsWith(u8, p, ".xml") or std.mem.endsWith(u8, p, ".svg");
}

/// Put in a typed `>`, with the end of the tag that it completes. False when
/// it completes none.
pub fn closeTag(d: *Doc) !bool {
    if (!able(d)) return false;
    var arena: std.heap.ArenaAllocator = .init(d.gpa);
    defer arena.deinit();
    const al = arena.allocator();
    const edits = try al.alloc(Edit, d.sels.items.len);
    var any = false;
    for (edits, d.sels.items) |*e, s| {
        e.* = .{ .lo = s.lo(), .hi = s.hi(), .text = ">" };
        if (!s.empty()) continue;
        const name = try unfinished(d, al, s.head) orelse continue;
        e.text = try std.mem.concat(al, u8, &.{ "></", name, ">" });
        e.caret = 1;
        any = true;
    }
    if (any) try d.apply(.none, edits, true);
    return any;
}

/// The name of the tag that a `>` at `p` would complete, if that needs an end.
fn unfinished(d: *Doc, al: Allocator, p: usize) !?[]const u8 {
    const line = d.buf.lineOf(p);
    const start = d.buf.lineStart(line);
    if (p == start and line == 0 or p - start > doc_mod.lex_limit) return null;
    const head = d.buf.read(start, try al.alloc(u8, p - start));
    // Only the highlighter knows a tag from `a < b`, and from text in quotes.
    const st = syntax.line(d.lang, d.stateAt(line), head, try al.alloc(syntax.Kind, head.len));
    const from = p -| reach;
    const s = d.buf.read(from, try al.alloc(u8, p - from));
    if (s.len == 0) return null;
    if (d.lang.has.jsx and s[s.len - 1] == '<' and (st.in == .code or st.in == .text)) {
        // `<>`, but not the types of something.
        const before = if (s.len > 1) s[s.len - 2] else ' ';
        return if (named(before) or before == ')' or before == ']') null else "";
    }
    if (!(st.in == .jsx or st.in == .tag and st.inner == .none and st.quote == .none)) return null;
    const at = opening(s) orelse return null;
    if (d.lang.has.jsx and at > 0 and named(s[at - 1])) return null;
    const name = s[at + 1 ..][0..nameLen(s[at + 1 ..])];
    if (!isXml(d)) for (alone) |x| {
        if (if (std.mem.eql(u8, d.lang.name, "HTML")) std.ascii.eqlIgnoreCase(x, name) else std.mem.eql(u8, x, name)) return null;
    };
    if (d.buf.len() <= most) {
        const all = d.buf.read(0, try al.alloc(u8, d.buf.len()));
        if (closed(all, name, from + at)) return null;
    }
    return name;
}

fn nameLen(s: []const u8) usize {
    var i: usize = 0;
    while (i < s.len and named(s[i])) i += 1;
    return i;
}

/// Where the tag begins that `s` ends inside of.
fn opening(s: []const u8) ?usize {
    var i = s.len;
    if (i == 0 or s[i - 1] == '/') return null;
    var deep: usize = 0;
    while (i > 0) {
        i -= 1;
        switch (s[i]) {
            '"', '\'' => |q| i = std.mem.findScalarLast(u8, s[0..i], q) orelse return null,
            '}' => deep += 1,
            '{' => {
                if (deep == 0) return null;
                deep -= 1;
            },
            '>' => if (deep == 0) return null,
            '<' => if (deep == 0) return if (i + 1 < s.len and std.ascii.isAlphabetic(s[i + 1])) i else null,
            else => {},
        }
    }
    return null;
}

/// Whether there are ends enough for every tag with this name. The one at
/// `at` is not finished yet, and counts.
fn closed(s: []const u8, name: []const u8, at: usize) bool {
    var open: isize = 0;
    var i: usize = 0;
    while (std.mem.findPos(u8, s, i, name)) |x| {
        i = x + name.len;
        if (x == 0 or i < s.len and named(s[i])) continue;
        if (s[x - 1] == '<') {
            if (x - 1 == at or !single(s[i..])) open += 1;
        } else if (s[x - 1] == '/' and x > 1 and s[x - 2] == '<') open -= 1;
    }
    return open <= 0;
}

/// Whether the tag whose name was before `s` ends with `/>`.
fn single(s: []const u8) bool {
    var deep: usize = 0;
    var i: usize = 0;
    while (i < @min(s.len, reach)) : (i += 1) switch (s[i]) {
        '"', '\'' => |q| i = std.mem.findScalarPos(u8, s, i + 1, q) orelse return false,
        '{' => deep += 1,
        '}' => deep -|= 1,
        '>' => if (deep == 0) return i > 0 and s[i - 1] == '/',
        '<' => if (deep == 0) return false,
        else => {},
    };
    return false;
}

/// Between a tag and its end, so that Enter makes a line for what goes inside.
pub fn between(d: *Doc, p: usize) bool {
    if (!able(d) or p == 0 or d.buf.byte(p - 1) != '>' or d.buf.byte(p) != '<' or d.buf.byte(p + 1) != '/') return false;
    var a: [reach]u8 = undefined;
    var b: [200]u8 = undefined;
    const from = p -| reach;
    const s = d.buf.read(from, a[0 .. p - 1 - from]);
    const end = d.buf.read(p + 2, &b);
    if (std.mem.endsWith(u8, s, "<")) return std.mem.startsWith(u8, end, ">");
    const at = opening(s) orelse return false;
    const name = s[at + 1 ..][0..nameLen(s[at + 1 ..])];
    return std.mem.eql(u8, name, end[0..nameLen(end)]);
}

fn check(file: []const u8, before: []const u8, after: []const u8, want: []const u8) !void {
    const t = std.testing;
    doc_mod.prefs.close_tags = true;
    defer doc_mod.prefs = .{};
    const all = try std.mem.concat(t.allocator, u8, &.{ before, after });
    defer t.allocator.free(all);
    const d = try testDoc(all, file);
    defer d.destroy();
    if (d.path == null) d.path = try d.gpa.dupe(u8, file);
    d.select(.at(before.len));
    try d.typed(">");
    try expectText(d, want);
    try t.expectEqual(before.len + 1, d.main().head);
}

test "tags are closed" {
    try check("a.html", "<div", "", "<div></div>");
    try check("a.html", "<p>x</p>\n<a href=\"x > y\"\n  title='it'", "\n", "<p>x</p>\n<a href=\"x > y\"\n  title='it'></a>\n");
    try check("a.vue", "<my-list :x=\"{ a: 1 }\"", "", "<my-list :x=\"{ a: 1 }\"></my-list>");
    try check("a.svelte", "{#if a}<b on:click={() => go(1)}", "{/if}", "{#if a}<b on:click={() => go(1)}></b>{/if}");
    try check("a.tsx", "const x = <Foo.Bar a={1 > 2}", ";", "const x = <Foo.Bar a={1 > 2}></Foo.Bar>;");
    try check("a.tsx", "return <", "", "return <></>");
    // Inside of another with the same name.
    try check("a.html", "<div>", "", "<div>>");
    try check("a.html", "<div>\n<div", "\n</div>", "<div>\n<div></div>\n</div>");
    try check("a.xml", "<link", "", "<link></link>");
}

test "what is no tag, or has its end" {
    try check("a.html", "<br", "", "<br>");
    try check("a.html", "<IMG src=x", "", "<IMG src=x>");
    try check("a.html", "<br /", "", "<br />");
    try check("a.html", "<div", "</div>", "<div></div>");
    try check("a.html", "<div", " class=\"a\"></div>", "<div> class=\"a\"></div>");
    try check("a.html", "</div", "", "</div>");
    try check("a.html", "<a title=\"x ", "\"></a>", "<a title=\"x >\"></a>");
    try check("a.html", "<!-- <div", "", "<!-- <div>");
    try check("a.svelte", "{#if a ", " b}{/if}", "{#if a > b}{/if}");
    try check("a.tsx", "if (a < b && c ", "", "if (a < b && c >");
    try check("a.tsx", "const m = new Map<string, number", "();", "const m = new Map<string, number>();");
    try check("a.tsx", "const f = () =", "", "const f = () =>");
    try check("a.tsx", "const s = \"<div", "\"", "const s = \"<div>\"");
    try check("a.ts", "let a: Array<string", "", "let a: Array<string>");
    try check("a.zig", "a <b", "", "a <b>");
}

test "Enter between a tag and its end" {
    doc_mod.prefs = .{ .close_tags = true, .indent = 2 };
    defer doc_mod.prefs = .{};
    for ([_][3][]const u8{
        .{ "  <ul class=\"a\">", "</ul>", "  <ul class=\"a\">\n    \n  </ul>" },
        .{ "<b>x</b>", "</div>", "<b>x</b>\n</div>" },
    }) |x| {
        const all = try std.mem.concat(std.testing.allocator, u8, x[0..2]);
        defer std.testing.allocator.free(all);
        const d = try testDoc(all, "a.html");
        defer d.destroy();
        d.indent = 2;
        d.select(.at(x[0].len));
        try d.newline();
        try expectText(d, x[2]);
    }
}
