//! What has to change in a file's imports when a file or folder moves. Paths
//! in JavaScript, TypeScript, CSS, HTML, Vue, Svelte, Astro, Markdown, Zig and
//! C are followed, and the modules of Python. Only names that lead to a file
//! that is really there are touched.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Edit = @import("../text/doc.zig").Edit;
const relative = @import("files.zig").relative;

const Kind = enum { script, style, page, markdown, zig, c, python };

pub fn kindOf(path: []const u8) ?Kind {
    const table = [_]struct { Kind, []const []const u8 }{
        .{ .script, &.{ ".js", ".jsx", ".mjs", ".cjs", ".ts", ".tsx", ".mts", ".cts" } },
        .{ .style, &.{ ".css", ".scss", ".sass", ".less" } },
        .{ .page, &.{ ".html", ".htm", ".vue", ".svelte", ".astro" } },
        .{ .markdown, &.{ ".md", ".mdx", ".markdown" } },
        .{ .zig, &.{".zig"} },
        .{ .c, &.{ ".c", ".h", ".cc", ".cpp", ".cxx", ".hpp", ".hh", ".hxx", ".m", ".mm" } },
        .{ .python, &.{ ".py", ".pyi" } },
    };
    const ext = std.fs.path.extension(path);
    for (table) |t| for (t[1]) |e| if (std.ascii.eqlIgnoreCase(e, ext)) return t[0];
    return null;
}

/// Endings that scripts leave out.
const script_ends = [_][]const u8{ ".ts", ".tsx", ".d.ts", ".js", ".jsx", ".mts", ".cts", ".mjs", ".cjs", ".json", ".vue", ".svelte" };
const style_ends = [_][]const u8{ ".css", ".scss", ".sass", ".less" };

/// `from` was moved to `to`; both are full paths.
pub const Move = struct { from: []const u8, to: []const u8 };

/// Where a path from before the move is now.
pub fn mapped(al: Allocator, m: Move, p: []const u8) ![]const u8 {
    if (std.mem.eql(u8, p, m.from)) return m.to;
    const rest = relative(m.from, p) orelse return p;
    return std.fs.path.join(al, &.{ m.to, rest });
}

/// Works through any number of files after one move. The move has been done.
pub const Fixer = struct {
    /// Lives as long as the fixer; it also holds the edits.
    al: Allocator,
    io: Io,
    root: []const u8,
    move: Move,
    /// What kind of thing was found at a path from before.
    seen: std.StringHashMapUnmanaged(What) = .empty,
    /// Other names for folders, by the folder they are good for.
    aliases: std.StringHashMapUnmanaged([]const Alias) = .empty,

    const What = enum { none, file, dir };
    const Alias = struct { before: []const u8, after: []const u8, star: bool, to: []const u8, end: []const u8 };

    /// Whether a file can have anything to do with the move at all.
    pub fn concerns(f: *const Fixer, old: []const u8, s: []const u8) bool {
        if (std.mem.eql(u8, old, f.move.from) or relative(f.move.from, old) != null) return true;
        const stem = std.fs.path.stem(f.move.from);
        // These are found by the name of their folder, or by a dot.
        if (std.mem.eql(u8, stem, "index") or std.mem.eql(u8, stem, "__init__")) return true;
        return std.mem.find(u8, s, stem) != null;
    }

    /// The edits for a file that was at `old` and has the text `s`.
    pub fn edits(f: *Fixer, old: []const u8, s: []const u8) ![]const Edit {
        const kind = kindOf(old) orelse return &.{};
        var out: std.ArrayList(Edit) = .empty;
        if (kind == .python) try f.python(old, s, &out) else {
            try f.quoted(kind, old, s, &out);
            if (kind == .style or kind == .page) try f.urls(old, s, &out);
            if (kind == .markdown) try f.links(old, s, &out);
        }
        std.mem.sort(Edit, out.items, {}, struct {
            fn less(_: void, x: Edit, y: Edit) bool {
                return x.lo < y.lo;
            }
        }.less);
        var n: usize = 0;
        for (out.items) |e| {
            if (n > 0 and e.lo < out.items[n - 1].hi) continue;
            out.items[n] = e;
            n += 1;
        }
        return out.items[0..n];
    }

    /// What was at a path before the move.
    fn was(f: *Fixer, p: []const u8) !What {
        if (f.seen.get(p)) |x| return x;
        const now = try mapped(f.al, f.move, p);
        const x: What = if (Io.Dir.cwd().statFile(f.io, now, .{})) |st| switch (st.kind) {
            .file => .file,
            .directory => .dir,
            else => .none,
        } else |_| .none;
        try f.seen.put(f.al, try f.al.dupe(u8, p), x);
        return x;
    }

    // ---- paths -------------------------------------------------------------

    /// How a written path left out part of the file's.
    const How = enum { whole, end, script, index };
    const Found = struct { path: []const u8, how: How };

    fn resolve(f: *Fixer, kind: Kind, base: []const u8) !?Found {
        if (try f.was(base) == .file) return .{ .path = base, .how = .whole };
        const ends: []const []const u8 = switch (kind) {
            .script, .page => &script_ends,
            .style => &style_ends,
            else => return null,
        };
        for (ends) |e| {
            const p = try std.mem.concat(f.al, u8, &.{ base, e });
            if (try f.was(p) == .file) return .{ .path = p, .how = .end };
        }
        if (kind == .style) return null;
        // `./a.js` can stand for `a.ts`.
        const ext = std.fs.path.extension(base);
        for ([_][]const u8{ ".js", ".jsx", ".mjs", ".cjs" }) |e| if (std.mem.eql(u8, e, ext)) {
            for ([_][]const u8{ ".ts", ".tsx", ".mts", ".cts" }) |t| {
                const p = try std.mem.concat(f.al, u8, &.{ base[0 .. base.len - ext.len], t });
                if (try f.was(p) == .file) return .{ .path = p, .how = .script };
            }
        };
        if (try f.was(base) != .dir) return null;
        for (script_ends) |e| {
            const p = try std.mem.concat(f.al, u8, &.{ base, "/index", e });
            if (try f.was(p) == .file) return .{ .path = p, .how = .index };
        }
        return null;
    }

    /// The path of `p` as it is written, when it was written like `how`.
    fn shorten(f: *Fixer, p: []const u8, how: How, written: []const u8) ![]const u8 {
        if (how == .whole) return p;
        const stem = for (script_ends ++ style_ends) |e| {
            if (std.mem.endsWith(u8, p, e)) break p[0 .. p.len - e.len];
        } else return p;
        return switch (how) {
            .whole => unreachable,
            .end => stem,
            .script => std.mem.concat(f.al, u8, &.{ stem, std.fs.path.extension(written) }),
            .index => if (std.mem.eql(u8, std.fs.path.basename(stem), "index")) std.fs.path.dirname(stem) orelse "/" else stem,
        };
    }

    /// From a folder to a path, always with `./` or `../` before it.
    fn way(f: *Fixer, dir: []const u8, to: []const u8) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var up = dir;
        while (!std.mem.eql(u8, up, to) and relative(up, to) == null) {
            try out.appendSlice(f.al, "../");
            up = std.fs.path.dirname(up) orelse break;
        }
        if (out.items.len == 0) try out.appendSlice(f.al, "./");
        try out.appendSlice(f.al, relative(up, to) orelse "");
        return if (out.items[out.items.len - 1] == '/') out.items[0 .. out.items.len - 1] else out.items;
    }

    /// What to write now instead of `spec`; null when it can stay.
    fn respell(f: *Fixer, kind: Kind, old: []const u8, spec: []const u8) !?[]const u8 {
        const cut = std.mem.findAny(u8, spec, "?#") orelse spec.len;
        const path = spec[0..cut];
        if (path.len == 0 or path[0] == '/' or std.mem.find(u8, path, ":") != null or std.mem.findAny(u8, path, "%*{}$\\\n") != null) return null;
        const near = std.mem.eql(u8, path, ".") or std.mem.eql(u8, path, "..") or std.mem.startsWith(u8, path, "./") or std.mem.startsWith(u8, path, "../");
        const dir = std.fs.path.dirname(old) orelse return null;
        if (!near and (kind == .script or kind == .page)) {
            if (try f.respellAlias(dir, path)) |x| return try std.mem.concat(f.al, u8, &.{ x, spec[cut..] });
            if (kind == .script) return null;
        }
        var from = dir;
        var found = try f.resolve(kind, try std.fs.path.resolve(f.al, &.{ dir, path }));
        if (found == null and kind == .c) for ([_][]const u8{ "", "include", "src" }) |sub| {
            from = try std.fs.path.resolve(f.al, &.{ f.root, sub });
            found = try f.resolve(kind, try std.fs.path.resolve(f.al, &.{ from, path }));
            if (found != null) break;
        };
        const x = found orelse return null;
        const to = try mapped(f.al, f.move, x.path);
        // Folders that headers are searched in stay where they are.
        const here = if (std.mem.eql(u8, from, dir)) std.fs.path.dirname(try mapped(f.al, f.move, old)) orelse return null else from;
        if (!std.mem.eql(u8, from, dir) and relative(from, to) == null) return null;
        const before = try f.way(from, try f.shorten(x.path, x.how, path));
        const now = try f.way(here, try f.shorten(to, x.how, path));
        if (std.mem.eql(u8, before, now)) return null;
        const bare = kind != .script and !std.mem.startsWith(u8, path, "./") and std.mem.startsWith(u8, now, "./");
        return try std.mem.concat(f.al, u8, &.{ if (bare) now[2..] else now, spec[cut..] });
    }

    /// The same for names such as `@/lib/x` from a `tsconfig.json`.
    fn respellAlias(f: *Fixer, dir: []const u8, path: []const u8) !?[]const u8 {
        const list = try f.aliasesFor(dir);
        for (list) |x| {
            const mid = if (x.star) blk: {
                if (path.len < x.before.len + x.after.len or !std.mem.startsWith(u8, path, x.before) or !std.mem.endsWith(u8, path, x.after)) continue;
                break :blk path[x.before.len .. path.len - x.after.len];
            } else if (std.mem.eql(u8, path, x.before)) "" else continue;
            const base = try std.fs.path.resolve(f.al, &.{try std.mem.concat(f.al, u8, &.{ x.to, mid, x.end })});
            const found = try f.resolve(.script, base) orelse continue;
            const to = try mapped(f.al, f.move, found.path);
            if (std.mem.eql(u8, to, found.path)) return null;
            const short = try f.shorten(to, found.how, path);
            // The same name first, and then any other that leads there.
            for ([_]bool{ true, false }) |same| for (list) |y| {
                if (!y.star or same != std.mem.eql(u8, y.before, x.before)) continue;
                if (!same and y.before.len == 0) continue;
                if (short.len < y.to.len + y.end.len or !std.mem.startsWith(u8, short, y.to) or !std.mem.endsWith(u8, short, y.end)) continue;
                return try std.mem.concat(f.al, u8, &.{ y.before, short[y.to.len .. short.len - y.end.len], y.after });
            };
            return try f.way(try mapped(f.al, f.move, dir), short);
        }
        return null;
    }

    /// The nearest configuration above a folder, as long as it has some.
    fn aliasesFor(f: *Fixer, dir: []const u8) ![]const Alias {
        if (f.aliases.get(dir)) |x| return x;
        var list: std.ArrayList(Alias) = .empty;
        for ([_][]const u8{ "tsconfig.json", "jsconfig.json", "tsconfig.app.json" }) |name| {
            if (list.items.len == 0) try f.readConfig(try std.fs.path.join(f.al, &.{ dir, name }), &list, 0);
        }
        const all = if (list.items.len > 0 or std.mem.eql(u8, dir, f.root) or relative(f.root, dir) == null) list.items else try f.aliasesFor(std.fs.path.dirname(dir) orelse return &.{});
        try f.aliases.put(f.al, try f.al.dupe(u8, dir), all);
        return all;
    }
    fn readConfig(f: *Fixer, path: []const u8, list: *std.ArrayList(Alias), depth: usize) !void {
        const now = try mapped(f.al, f.move, path);
        const raw = Io.Dir.cwd().readFileAlloc(f.io, now, f.al, .limited(1 << 20)) catch return;
        const v = std.json.parseFromSliceLeaky(std.json.Value, f.al, try plainJson(f.al, raw), .{}) catch return;
        if (v != .object) return;
        const dir = std.fs.path.dirname(path) orelse "/";
        const o = if (v.object.get("compilerOptions")) |x| (if (x == .object) x.object else null) else null;
        const own = if (o) |x| x.get("baseUrl") else null;
        const base = if (own != null and own.? == .string) try std.fs.path.resolve(f.al, &.{ dir, own.?.string }) else dir;
        if (o) |x| if (x.get("paths")) |p| if (p == .object) {
            var it = p.object.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* != .array) continue;
                for (e.value_ptr.array.items) |t| {
                    if (t != .string) continue;
                    const star = std.mem.findScalar(u8, e.key_ptr.*, '*');
                    const to = try std.fs.path.resolve(f.al, &.{ base, t.string });
                    const ts = std.mem.findScalar(u8, to, '*');
                    if ((star == null) != (ts == null)) continue;
                    try list.append(f.al, .{ .before = e.key_ptr.*[0 .. star orelse e.key_ptr.len], .after = if (star) |i| e.key_ptr.*[i + 1 ..] else "", .star = star != null, .to = to[0 .. ts orelse to.len], .end = if (ts) |i| to[i + 1 ..] else "" });
                }
            }
        };
        if (own != null) try list.append(f.al, .{ .before = "", .after = "", .star = true, .to = try std.mem.concat(f.al, u8, &.{ base, "/" }), .end = "" });
        if (list.items.len > 0 or depth > 5) return;
        const up = v.object.get("extends") orelse return;
        if (up != .string or up.string.len == 0 or up.string[0] != '.') return;
        const next = try std.fs.path.resolve(f.al, &.{ dir, up.string });
        try f.readConfig(if (std.mem.endsWith(u8, next, ".json")) next else try std.mem.concat(f.al, u8, &.{ next, ".json" }), list, depth + 1);
    }

    fn put(f: *Fixer, kind: Kind, old: []const u8, s: []const u8, lo: usize, hi: usize, out: *std.ArrayList(Edit)) !void {
        if (hi <= lo or hi - lo > 1000) return;
        if (try f.respell(kind, old, s[lo..hi])) |new| try out.append(f.al, .{ .lo = lo, .hi = hi, .text = new });
    }

    /// Paths in quotes, after a word that says that they are paths.
    fn quoted(f: *Fixer, kind: Kind, old: []const u8, s: []const u8, out: *std.ArrayList(Edit)) !void {
        var i: usize = 0;
        while (std.mem.findAnyPos(u8, s, i, "\"'`")) |q| {
            i = q + 1;
            const e = std.mem.findAnyPos(u8, s, i, if (s[q] == '"') "\"\n" else if (s[q] == '\'') "'\n" else "`\n") orelse return;
            if (s[e] == '\n') continue;
            if (!leads(kind, s[0..q])) continue;
            // An import in a page belongs to its script or its style.
            const as: Kind = if (kind == .page and std.mem.findScalar(u8, s[q -| 1..q], '=') == null) .script else kind;
            try f.put(as, old, s, i, e, out);
            i = e + 1;
        }
    }
    fn leads(kind: Kind, before: []const u8) bool {
        var b = std.mem.trimEnd(u8, before, " \t\r\n");
        if (b.len == 0) return false;
        const call = b[b.len - 1] == '(';
        if (call) b = std.mem.trimEnd(u8, b[0 .. b.len - 1], " ");
        const attribute = !call and b.len > 0 and b[b.len - 1] == '=';
        if (attribute) b = b[0 .. b.len - 1];
        var at = b.len;
        while (at > 0 and (std.ascii.isAlphanumeric(b[at - 1]) or std.mem.findScalar(u8, "@#_$.-:", b[at - 1]) != null)) at -= 1;
        const name = b[at..];
        const plain: []const []const u8 = switch (kind) {
            .script => &.{ "from", "import" },
            .style => &.{ "@import", "@use", "@forward" },
            .page => &.{ "from", "import", "@import", "@use" },
            .c => &.{ "#include", "#import", "include" },
            else => &.{},
        };
        const calls: []const []const u8 = switch (kind) {
            .script, .page => &.{ "import", "require", "require.resolve", "URL", "jest.mock", "jest.unmock", "jest.requireActual", "vi.mock", "vi.unmock", "vi.importActual" },
            .zig => &.{ "@import", "@embedFile" },
            else => &.{},
        };
        const names: []const []const u8 = if (kind == .page or kind == .markdown) &.{ "src", "href", "poster" } else &.{};
        for (if (call) calls else if (attribute) names else plain) |x| if (std.mem.eql(u8, x, name)) return true;
        return false;
    }

    /// `url(…)` in styles.
    fn urls(f: *Fixer, old: []const u8, s: []const u8, out: *std.ArrayList(Edit)) !void {
        var i: usize = 0;
        while (std.mem.findPos(u8, s, i, "url(")) |x| {
            var lo = x + 4;
            i = lo;
            var hi = std.mem.findAnyPos(u8, s, lo, ")\n") orelse return;
            while (lo < hi and std.mem.findScalar(u8, " \"'", s[lo]) != null) lo += 1;
            while (hi > lo and std.mem.findScalar(u8, " \"'", s[hi - 1]) != null) hi -= 1;
            try f.put(.style, old, s, lo, hi, out);
        }
    }
    /// `[text](path)` and `[name]: path` in Markdown.
    fn links(f: *Fixer, old: []const u8, s: []const u8, out: *std.ArrayList(Edit)) !void {
        var i: usize = 0;
        while (std.mem.findScalarPos(u8, s, i, ']')) |x| {
            i = x + 1;
            if (i + 1 >= s.len) return;
            const end: []const u8 = if (s[i] == '(') ") \n" else if (s[i] == ':' and s[i + 1] == ' ') " \n" else continue;
            var lo = i + 1;
            while (lo < s.len and s[lo] == ' ') lo += 1;
            const angle = lo < s.len and s[lo] == '<';
            if (angle) lo += 1;
            const hi = std.mem.findAnyPos(u8, s, lo, if (angle) ">\n" else end) orelse s.len;
            try f.put(.markdown, old, s, lo, hi, out);
        }
    }

    // ---- Python ------------------------------------------------------------

    /// A module by its path without the ending; a folder is one too.
    const Module = struct { base: []const u8, file: bool, root: []const u8 = "" };

    fn module(f: *Fixer, base: []const u8) !?Module {
        for ([_][]const u8{ ".py", ".pyi" }) |e| if (try f.was(try std.mem.concat(f.al, u8, &.{ base, e })) == .file) return .{ .base = base, .file = true };
        return if (try f.was(base) == .dir) .{ .base = base, .file = false } else null;
    }
    fn after(f: *Fixer, m: Module) ![]const u8 {
        if (!m.file) return mapped(f.al, f.move, m.base);
        for ([_][]const u8{ ".py", ".pyi" }) |e| {
            const p = try std.mem.concat(f.al, u8, &.{ m.base, e });
            if (try f.was(p) != .file) continue;
            const to = try mapped(f.al, f.move, p);
            if (std.mem.eql(u8, to, p)) return m.base;
            const stem = if (std.mem.endsWith(u8, to, e)) to[0 .. to.len - e.len] else return m.base;
            return if (std.mem.eql(u8, std.fs.path.basename(stem), "__init__")) std.fs.path.dirname(stem).? else stem;
        }
        return m.base;
    }
    /// Find `a.b.c` from the places that Python looks in.
    fn lookUp(f: *Fixer, old: []const u8, name: []const u8) !?Module {
        const path = try std.mem.replaceOwned(u8, f.al, name, ".", "/");
        var roots: std.ArrayList([]const u8) = .empty;
        try roots.appendSlice(f.al, &.{ f.root, try std.fs.path.join(f.al, &.{ f.root, "src" }) });
        var up = std.fs.path.dirname(old);
        while (up) |d| : (up = std.fs.path.dirname(d)) {
            if (relative(f.root, d) == null) break;
            try roots.append(f.al, d);
        }
        for (roots.items) |r| if (try f.module(try std.fs.path.join(f.al, &.{ r, path }))) |m| return .{ .base = m.base, .file = m.file, .root = r };
        return null;
    }
    /// `a.b.c` for a path, below one of the places it can be found from.
    fn dotted(f: *Fixer, root: []const u8, to: []const u8) !?[]const u8 {
        const src = try std.fs.path.join(f.al, &.{ f.root, "src" });
        const rel = relative(root, to) orelse relative(src, to) orelse relative(f.root, to) orelse return null;
        for (rel) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '/' and c < 0x80) return null;
        return try std.mem.replaceOwned(u8, f.al, rel, "/", ".");
    }
    /// The same with dots for the folders above the file.
    fn upward(f: *Fixer, here: []const u8, to: []const u8) !?[]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.append(f.al, '.');
        var dir = here;
        while (!std.mem.eql(u8, dir, to) and relative(dir, to) == null) {
            if (std.mem.eql(u8, dir, f.root)) return null;
            dir = std.fs.path.dirname(dir) orelse return null;
            try out.append(f.al, '.');
        }
        const rel = relative(dir, to) orelse "";
        for (rel) |c| try out.append(f.al, if (c == '/') '.' else c);
        return out.items;
    }

    fn python(f: *Fixer, old: []const u8, s: []const u8, out: *std.ArrayList(Edit)) !void {
        var at: usize = 0;
        while (at < s.len) {
            const eol = std.mem.findScalarPos(u8, s, at, '\n') orelse s.len;
            var i = at;
            at = eol + 1;
            while (i < eol and (s[i] == ' ' or s[i] == '\t')) i += 1;
            if (std.mem.startsWith(u8, s[i..eol], "from ")) {
                at = @max(try f.fromLine(old, s, i, out), at);
            } else if (std.mem.startsWith(u8, s[i..eol], "import ")) try f.importLine(old, s, i + 7, eol, out);
        }
    }
    fn lineStart(s: []const u8, i: usize) usize {
        return if (std.mem.findScalarLast(u8, s[0..i], '\n')) |x| x + 1 else 0;
    }
    fn word(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
    }

    /// `import a.b, c.d as e`
    fn importLine(f: *Fixer, old: []const u8, s: []const u8, from: usize, eol: usize, out: *std.ArrayList(Edit)) !void {
        var i = from;
        while (i < eol) {
            while (i < eol and (s[i] == ' ' or s[i] == ',')) i += 1;
            const lo = i;
            while (i < eol and (word(s[i]) or s[i] == '.')) i += 1;
            if (i == lo) return;
            const name = s[lo..i];
            const rest = std.mem.trimStart(u8, s[i..eol], " ");
            const as = std.mem.startsWith(u8, rest, "as ");
            if (try f.lookUp(old, name)) |m| {
                const to = try f.after(m);
                if (!std.mem.eql(u8, to, m.base)) if (try f.dotted(m.root, to)) |new| if (!std.mem.eql(u8, new, name)) {
                    try out.append(f.al, .{ .lo = lo, .hi = i, .text = new });
                    if (!as) try f.uses(s, name, new, lineStart(s, lo), eol, out);
                };
            }
            i = std.mem.findScalarPos(u8, s[0..eol], i, ',') orelse return;
        }
    }
    /// After `import a.b` the code says `a.b.c()`.
    fn uses(f: *Fixer, s: []const u8, name: []const u8, new: []const u8, lo: usize, hi: usize, out: *std.ArrayList(Edit)) !void {
        var i: usize = 0;
        while (std.mem.findPos(u8, s, i, name)) |x| {
            i = x + name.len;
            if (x >= lo and x < hi) continue;
            if (x > 0 and (word(s[x - 1]) or s[x - 1] == '.') or i >= s.len or s[i] != '.' and std.mem.findScalar(u8, name, '.') == null or word(s[i])) continue;
            const l = std.mem.trimStart(u8, s[lineStart(s, x)..x], " \t");
            if (std.mem.startsWith(u8, l, "import ") or std.mem.startsWith(u8, l, "from ") or std.mem.findScalar(u8, l, '#') != null) continue;
            // Not in a text on this line.
            if (std.mem.countScalar(u8, l, '"') % 2 == 1 or std.mem.countScalar(u8, l, '\'') % 2 == 1) continue;
            try out.append(f.al, .{ .lo = x, .hi = i, .text = new });
        }
    }

    /// `from a.b import c, d as e`. Returns where the statement ends.
    fn fromLine(f: *Fixer, old: []const u8, s: []const u8, start: usize, out: *std.ArrayList(Edit)) !usize {
        const eol = std.mem.findScalarPos(u8, s, start, '\n') orelse s.len;
        var i = start + 5;
        while (i < eol and s[i] == ' ') i += 1;
        const lo = i;
        while (i < eol and (word(s[i]) or s[i] == '.')) i += 1;
        const spec = s[lo..i];
        const rest = std.mem.trimStart(u8, s[i..eol], " ");
        if (spec.len == 0 or !std.mem.startsWith(u8, rest, "import")) return eol;
        var b = eol - rest.len + 6;
        while (b < eol and s[b] == ' ') b += 1;
        const paren = b < eol and s[b] == '(';
        if (paren) b += 1;
        const e = if (paren) std.mem.findScalarPos(u8, s, b, ')') orelse return eol else std.mem.findAnyPos(u8, s[0..eol], b, "#;\r") orelse eol;

        // What the first part leads to.
        const dots = std.mem.findNone(u8, spec, ".") orelse spec.len;
        const m: Module = if (dots > 0) blk: {
            var dir = std.fs.path.dirname(old) orelse return e;
            for (1..dots) |_| dir = std.fs.path.dirname(dir) orelse return e;
            if (dots == spec.len) break :blk .{ .base = dir, .file = false };
            break :blk try f.module(try std.fs.path.join(f.al, &.{ dir, try std.mem.replaceOwned(u8, f.al, spec[dots..], ".", "/") })) orelse return e;
        } else try f.lookUp(old, spec) orelse return e;

        const Name = struct { text: []const u8, from: []const u8, moved: bool };
        const stays = try f.write(old, m, dots > 0, try f.after(m)) orelse return e;
        var names: std.ArrayList(Name) = .empty;
        var it = std.mem.splitScalar(u8, s[b..e], ',');
        var noted = false;
        var any = false;
        while (it.next()) |raw| {
            if (std.mem.findScalar(u8, raw, '#') != null) noted = true;
            const t = std.mem.trim(u8, raw, " \t\r\n\\");
            if (t.len == 0) continue;
            var n: usize = 0;
            while (n < t.len and word(t[n])) n += 1;
            var x: Name = .{ .text = t, .from = stays, .moved = false };
            // A name can be a module of its own, with a place of its own.
            if (!m.file and n > 0) if (try f.module(try std.fs.path.join(f.al, &.{ m.base, t[0..n] }))) |sub| {
                const to = try f.after(sub);
                const stem = std.fs.path.basename(to);
                if (try f.write(old, m, dots > 0, std.fs.path.dirname(to) orelse "/")) |w| {
                    x.from = w;
                    x.moved = !std.mem.eql(u8, w, stays);
                    if (!std.mem.eql(u8, stem, t[0..n])) {
                        x.text = if (std.mem.trim(u8, t[n..], " ").len > 0) try std.mem.concat(f.al, u8, &.{ stem, t[n..] }) else try std.mem.concat(f.al, u8, &.{ stem, " as ", t[0..n] });
                        any = true;
                    }
                }
            };
            if (x.moved) any = true;
            try names.append(f.al, x);
        }
        if (!any) {
            if (!std.mem.eql(u8, stays, spec)) try out.append(f.al, .{ .lo = lo, .hi = i, .text = stays });
            return e;
        }
        // Comments between the names would get lost.
        if (noted) return e;
        const lead = s[lineStart(s, start)..start];
        const eol_text: []const u8 = if (eol > 0 and eol < s.len and s[eol - 1] == '\r') "\r\n" else "\n";
        var kept: std.ArrayList(u8) = .empty;
        var gone: std.ArrayList(u8) = .empty;
        const wide = std.mem.findScalar(u8, s[b..e], '\n') != null;
        for (names.items) |x| if (x.moved) {
            try gone.print(f.al, "from {s} import {s}{s}{s}", .{ x.from, x.text, eol_text, lead });
        } else {
            if (wide) try kept.print(f.al, "{s}{s}    {s},", .{ eol_text, lead, x.text }) else try kept.print(f.al, "{s}{s}", .{ if (kept.items.len > 0) ", " else "", x.text });
        };
        if (kept.items.len == 0) {
            // The whole statement goes; its replacement has one break too many.
            const text = gone.items[0 .. gone.items.len - lead.len - eol_text.len];
            const end = if (paren) e + 1 else b + std.mem.trimEnd(u8, s[b..e], " ").len;
            try out.append(f.al, .{ .lo = start, .hi = end, .text = text });
            return e;
        }
        if (wide) try kept.print(f.al, "{s}{s}", .{ eol_text, lead });
        if (gone.items.len > 0) try out.append(f.al, .{ .lo = start, .hi = start, .text = gone.items });
        if (!std.mem.eql(u8, stays, spec)) try out.append(f.al, .{ .lo = lo, .hi = i, .text = stays });
        const end = if (paren) e else b + std.mem.trimEnd(u8, s[b..e], " ").len;
        try out.append(f.al, .{ .lo = b, .hi = end, .text = kept.items });
        return e;
    }
    /// A module's name for the file that was at `old`.
    fn write(f: *Fixer, old: []const u8, m: Module, by_dots: bool, to: []const u8) !?[]const u8 {
        if (by_dots) {
            const here = std.fs.path.dirname(try mapped(f.al, f.move, old)) orelse return null;
            return f.upward(here, to);
        }
        return f.dotted(m.root, to);
    }
};

/// JSON without comments and commas that lead to nothing.
fn plainJson(al: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '"') {
            const b = i;
            i += 1;
            while (i < s.len and s[i] != '"') i += if (s[i] == '\\') 2 else 1;
            i = @min(i + 1, s.len);
            try out.appendSlice(al, s[b..i]);
        } else if (std.mem.startsWith(u8, s[i..], "//")) {
            i = std.mem.findScalarPos(u8, s, i, '\n') orelse s.len;
        } else if (std.mem.startsWith(u8, s[i..], "/*")) {
            i = if (std.mem.findPos(u8, s, i + 2, "*/")) |x| x + 2 else s.len;
        } else {
            if (c == '}' or c == ']') {
                const kept = std.mem.trimEnd(u8, out.items, " \t\r\n");
                if (kept.len > 0 and kept[kept.len - 1] == ',') out.items.len = kept.len - 1;
            }
            try out.append(al, c);
            i += 1;
        }
    }
    return out.items;
}

/// The text with its edits made.
pub fn applied(al: Allocator, s: []const u8, list: []const Edit) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var at: usize = 0;
    for (list) |e| {
        try out.appendSlice(al, s[at..e.lo]);
        try out.appendSlice(al, e.text);
        at = e.hi;
    }
    try out.appendSlice(al, s[at..]);
    return out.items;
}

// ---- tests -----------------------------------------------------------------

const Case = struct { path: []const u8, text: []const u8, want: ?[]const u8 = null };

/// Make a project, move something in it, and look at every file.
fn check(from: []const u8, to: []const u8, cases: []const Case) !void {
    const t = std.testing;
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    for (cases) |c| {
        if (std.fs.path.dirname(c.path)) |d| try tmp.dir.createDirPath(io, d);
        try tmp.dir.writeFile(io, .{ .sub_path = c.path, .data = c.text });
    }
    if (std.fs.path.dirname(to)) |d| try tmp.dir.createDirPath(io, d);
    try tmp.dir.rename(from, tmp.dir, to, io);
    var buf: [4096]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(io, &buf)];
    const move: Move = .{ .from = try std.fs.path.join(al, &.{ root, from }), .to = try std.fs.path.join(al, &.{ root, to }) };
    var f: Fixer = .{ .al = al, .io = io, .root = root, .move = move };
    for (cases) |c| {
        const old = try std.fs.path.join(al, &.{ root, c.path });
        const list = if (f.concerns(old, c.text)) try f.edits(old, c.text) else &.{};
        try t.expectEqualStrings(c.want orelse c.text, try applied(al, c.text, list));
    }
}

test "imports in scripts follow a file" {
    try check("src/db.ts", "src/lib/store/data.ts", &.{
        .{ .path = "src/db.ts", .text = "import { a } from './util';\nimport x from \"react\";\nimport './db.css'", .want = "import { a } from '../../util';\nimport x from \"react\";\nimport '../../db.css'" },
        .{ .path = "src/util.ts", .text = "export const a = './db';\n" },
        .{ .path = "src/db.css", .text = "a { b: url(./db.png) }" },
        .{ .path = "src/a.tsx", .text = "import { db } from \"./db\";\nexport * from './db.js'\nconst m = await import(\n  './db.ts'\n);\n", .want = "import { db } from \"./lib/store/data\";\nexport * from './lib/store/data.js'\nconst m = await import(\n  './lib/store/data.ts'\n);\n" },
        .{ .path = "src/lib/b.js", .text = "const db = require('../db'), n = require('./db');\njest.mock('../db')", .want = "const db = require('./store/data'), n = require('./db');\njest.mock('./store/data')" },
        .{ .path = "tests/c.ts", .text = "import type { D } from '../src/db'", .want = "import type { D } from '../src/lib/store/data'" },
        .{ .path = "app.vue", .text = "<script>\nimport { d } from './src/db'\n</script>\n<style>@import './src/db.css';</style><img src=\"src/db.css\">", .want = "<script>\nimport { d } from './src/lib/store/data'\n</script>\n<style>@import './src/db.css';</style><img src=\"src/db.css\">" },
    });
}

test "imports follow a folder, an index and other names for folders" {
    try check("src/ui", "src/shared/kit", &.{
        .{ .path = "tsconfig.json", .text = "{ // like this\n \"compilerOptions\": { \"paths\": { \"@/*\": [\"./src/*\"], \"~ui\": [\"./src/ui/index.ts\"], }, }, }" },
        .{ .path = "src/ui/index.ts", .text = "export * from './button';\nimport { u } from '../util';\nimport '@/ui/button'", .want = "export * from './button';\nimport { u } from '../../util';\nimport '@/shared/kit/button'" },
        .{ .path = "src/ui/button.tsx", .text = "export {} from '.'" },
        .{ .path = "src/util.ts", .text = "" },
        .{ .path = "src/app.ts", .text = "import a from './ui';\nimport b from '@/ui/button';\nimport c from '@/ui';\nimport d from 'ui/button';\nimport e from './ui/button?raw';", .want = "import a from './shared/kit';\nimport b from '@/shared/kit/button';\nimport c from '@/shared/kit';\nimport d from 'ui/button';\nimport e from './shared/kit/button?raw';" },
    });
    try check("a/index.ts", "a/main.ts", &.{
        .{ .path = "a/index.ts", .text = "" },
        .{ .path = "b.ts", .text = "import './a'; import './a/index'", .want = "import './a/main'; import './a/main'" },
        .{ .path = "a/c.ts", .text = "import '.'", .want = "import './main'" },
    });
}

test "paths in styles, pages, Markdown, Zig and C" {
    try check("img/a.png", "assets/pics/b.png", &.{
        .{ .path = "img/a.png", .text = "" },
        .{ .path = "css/x.css", .text = "a { background: url(\"../img/a.png\") } b { c: url(https://x/a.png) }", .want = "a { background: url(\"../assets/pics/b.png\") } b { c: url(https://x/a.png) }" },
        .{ .path = "index.html", .text = "<img src=\"img/a.png\"><a href=\"/img/a.png\">", .want = "<img src=\"assets/pics/b.png\"><a href=\"/img/a.png\">" },
        .{ .path = "docs/a.md", .text = "![a](../img/a.png \"t\") [b](#a)\n\n[c]: ../img/a.png\n", .want = "![a](../assets/pics/b.png \"t\") [b](#a)\n\n[c]: ../assets/pics/b.png\n" },
    });
    try check("src/a.zig", "src/text/b.zig", &.{
        .{ .path = "src/a.zig", .text = "const c = @import(\"c.zig\");\nconst std = @import(\"std\");", .want = "const c = @import(\"../c.zig\");\nconst std = @import(\"std\");" },
        .{ .path = "src/c.zig", .text = "const x = @import(\"a.zig\").x; // \"a.zig\"", .want = "const x = @import(\"text/b.zig\").x; // \"a.zig\"" },
    });
    try check("include/a.h", "include/x/a.h", &.{
        .{ .path = "include/a.h", .text = "#include \"b.h\"\n", .want = "#include \"../b.h\"\n" },
        .{ .path = "include/b.h", .text = "" },
        .{ .path = "src/m.c", .text = "#include \"a.h\"\n#include <a.h>\n", .want = "#include \"x/a.h\"\n#include <a.h>\n" },
    });
}

test "modules of Python" {
    try check("shop/tax.py", "shop/money/vat.py", &.{
        .{ .path = "shop/__init__.py", .text = "from .tax import rate\n", .want = "from .money.vat import rate\n" },
        .{ .path = "shop/tax.py", .text = "from . import cart\nfrom .cart import total\nimport os\nfrom shop.cart import x\n", .want = "from .. import cart\nfrom ..cart import total\nimport os\nfrom shop.cart import x\n" },
        .{ .path = "shop/cart.py", .text = "from . import tax\nfrom . import tax, items\n    from shop import (\n        items,\n        tax as t,\n    )\n", .want = "from .money import vat as tax\nfrom .money import vat as tax\nfrom . import items\n    from shop.money import vat as t\n    from shop import (\n        items,\n    )\n" },
        .{ .path = "shop/items.py", .text = "" },
        .{ .path = "main.py", .text = "import shop.tax\nimport shop.tax as t, os\nfrom shop.tax import rate  # tax\nprint(shop.tax.rate, 'shop.tax.x', myshop.tax.y)\n", .want = "import shop.money.vat\nimport shop.money.vat as t, os\nfrom shop.money.vat import rate  # tax\nprint(shop.money.vat.rate, 'shop.tax.x', myshop.tax.y)\n" },
    });
    try check("src/a", "src/core/a", &.{
        .{ .path = "src/a/__init__.py", .text = "" },
        .{ .path = "src/a/b.py", .text = "from a.c import d\nfrom .c import d\nfrom ..e import f\n", .want = "from core.a.c import d\nfrom .c import d\nfrom ...e import f\n" },
        .{ .path = "src/a/c.py", .text = "" },
        .{ .path = "src/e.py", .text = "import a\nimport a.b\na.b.x()\n", .want = "import core.a\nimport core.a.b\ncore.a.b.x()\n" },
    });
}
