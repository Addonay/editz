//! Apply the same path rules to the active file, edit history and related files.
const std = @import("std");
const files = @import("../project/files.zig");
const doc = @import("../text/doc.zig");
const syntax = @import("../syntax/syntax.zig");
const App = @import("../ui/ui.zig").App;

const defaults = [_][]const u8{
    "**/.env*",              "**/*.pem",             "**/*.key",           "**/*.cert",            "**/*.crt",           "**/.dev.vars",           "**/secrets.yml",
    "**/.zed/settings.json", "**/zed/settings.json", "**/zed/keymap.json", "**/zeb/settings.json", "**/zeb/keymap.json", "**/editz/settings.json",
};

fn segment(pattern: []const u8, name: []const u8) bool {
    var p: usize = 0;
    var i: usize = 0;
    var star: ?usize = null;
    var next: usize = 0;
    while (i < name.len) {
        if (p < pattern.len and pattern[p] == '*') {
            p += 1;
            star = p;
            next = i;
        } else if (p < pattern.len and (pattern[p] == name[i] or pattern[p] == '?')) {
            i += 1;
            p += 1;
        } else if (star) |s| {
            next += 1;
            i = next;
            p = s;
        } else return false;
    }
    return std.mem.trimStart(u8, pattern[p..], "*").len == 0;
}

/// ** spans zero or more complete path components. Backtrack only to the
/// last ** so even user patterns with many wildcards take bounded space.
fn glob(pattern: []const u8, path: []const u8) bool {
    var p = pattern;
    var s = path;
    var many: ?[]const u8 = null;
    var retry = s;
    while (true) {
        const part = std.mem.sliceTo(p, '/');
        const name = std.mem.sliceTo(s, '/');
        const rest = p[@min(part.len + 1, p.len)..];
        if (std.mem.eql(u8, part, "**")) {
            if (rest.len == 0) return true;
            p = rest;
            many = p;
            retry = s;
        } else if (segment(part, name) and (rest.len > 0 or s.len == name.len)) {
            if (rest.len == 0) return true;
            p = rest;
            s = s[@min(name.len + 1, s.len)..];
        } else {
            p = many orelse return false;
            retry = retry[(std.mem.findScalar(u8, retry, '/') orelse return false) + 1 ..];
            s = retry;
        }
    }
}

fn excluded(path: []const u8, relative: []const u8, extra: []const []const u8, home: ?[]const u8) bool {
    for (defaults) |g| if (glob(g, path)) return true;
    for (extra) |g| {
        if (std.mem.startsWith(u8, g, "~/")) {
            if (files.relative(home orelse continue, path)) |sub| if (glob(g[2..], sub)) return true;
        } else if (glob(g, if (std.fs.path.isAbsolute(g)) path else relative)) return true;
    }
    return false;
}

pub fn allowed(a: *App, path: []const u8) bool {
    const rel = files.relative(a.root, path) orelse return false;
    if (!std.unicode.utf8ValidateSlice(rel)) return false;
    if (excluded(path, rel, a.store.prediction_globs, a.env.get("HOME"))) return false;
    // Also check the target of a symlink before including any text.
    var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const n = std.Io.Dir.cwd().realPathFile(a.io, path, &buf) catch return false;
    const real = buf[0..n];
    if (std.mem.eql(u8, path, real)) return true;
    return !excluded(real, files.relative(a.root, real) orelse return false, a.store.prediction_globs, a.env.get("HOME"));
}

pub fn automatic(a: *App, d: *doc.Doc) bool {
    return d.predict orelse a.store.prediction_languages.get(d.lang.name) orelse
        (a.set.show_edit_predictions and !std.mem.eql(u8, d.lang.name, "Diff"));
}

fn disabledScope(d: *doc.Doc, scopes: []const []const u8) bool {
    if (scopes.len == 0) return false;
    const head = d.main().head;
    const line = d.buf.lineOf(head);
    const col = head - d.buf.lineStart(line);
    if (col > doc.lex_limit) return true;
    var bytes: [doc.lex_limit]u8 = undefined;
    var kinds: [doc.lex_limit]syntax.Kind = undefined;
    const text = d.lineHead(line, &bytes);
    if (col > text.len) return true;
    const st = d.stateAt(line);
    _ = syntax.line(d.lang, st, text, &kinds);
    const kind: syntax.Kind = if (col > 0) kinds[col - 1] else if (st.in == .comment) .comment else if (st.in == .string) .string else .text;
    for (scopes) |scope| if (std.mem.eql(u8, scope, @tagName(kind)) or
        (kind == .escape and std.mem.eql(u8, scope, "string"))) return true;
    return false;
}

pub fn eligible(a: *App, d: *doc.Doc) bool {
    if (d.sels.items.len != 1 or !d.main().empty() or d.binary or d.asleep or d.unread or
        d.view != .text or d.image != null or d.buf.indexing() or d.damaged()) return false;
    if (d.title != null and d.path == null and d.owner == null) return false;
    if (d.owner) |f| if (f.view != .notebook) return false;
    if ((d.owner orelse d).path) |path| if (!allowed(a, path)) return false;
    return !disabledScope(d, a.store.prediction_scopes);
}

pub fn cursorPath(a: *App, d: *doc.Doc) []const u8 {
    const path = (d.owner orelse d).path orelse return a.print("untitled-{d}", .{d.uid});
    const rel = files.relative(a.root, path) orelse d.name();
    return if (d.owner != null) a.print("{s}#cell-{d}", .{ rel, d.uid }) else rel;
}

test "protected files, recursive and user globs" {
    for ([_][]const u8{ "/.env", "/p/.env.prod", "/p/cert.key", "/x/zed/keymap.json", "/a/.zed/settings.json", "/p/.dev.vars", "/a/secrets.yml" }) |p|
        try std.testing.expect(excluded(p, p[1..], &.{}, null));
    try std.testing.expect(!excluded("/p/a.zig", "a.zig", &.{}, null));
    try std.testing.expect(excluded("/p/a.zig", "a.zig", &.{"**/*.zig"}, null));
    try std.testing.expect(excluded("/p/a/b/c.txt", "a/b/c.txt", &.{"a/**/?.txt"}, null));
    try std.testing.expect(excluded("/p/a.txt", "a.txt", &.{"~/a.*"}, "/p"));
    try std.testing.expect(!glob("a/*.txt", "a/b/c.txt"));
}

test "scope exclusions follow the syntax highlighter" {
    const d = try doc.testDoc("const x = 1; // stuff", "x.zig");
    defer d.destroy();
    d.select(.at(d.buf.len()));
    try std.testing.expect(disabledScope(d, &.{"comment"}));
    d.select(.at(2));
    try std.testing.expect(!disabledScope(d, &.{"comment"}));
}
