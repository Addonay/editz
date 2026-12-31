//! What the names around the cursor are, as code from where they are defined.
//! A small model guesses at everything it cannot see, so this is most of what
//! makes its predictions good. Language servers find the places. Only files of
//! the project that the filter allows are read.
const std = @import("std");
const doc = @import("../text/doc.zig");
const syntax = @import("../syntax/syntax.zig");
const lsp = @import("../lsp/lsp.zig");
const pos = @import("../lsp/positions.zig");
const files = @import("../project/files.zig");
const filter = @import("filter.zig");
const App = @import("../ui/ui.zig").App;
const Doc = doc.Doc;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const most_names = 32;
const most_files = 16;
/// Bigger files are mostly generated.
const biggest_file = 512 * 1024;
/// About 8000 tokens; the service takes what fits from the front.
const budget_all = 24 * 1024;
const budget_one = 3 * 1024;
/// Longer bodies are left out, only what is before and after them is sent.
const longest_body = 512;

const Target = struct { path: []u8, row: usize };
const Name = struct {
    hash: u64,
    /// Answers that are still to come.
    open: u8 = 0,
    asked: i64,
    targets: std.ArrayList(Target) = .empty,

    fn free(n: *Name, gpa: Allocator) void {
        for (n.targets.items) |t| gpa.free(t.path);
        n.targets.deinit(gpa);
    }
};
const Question = struct { pos: usize, version: u64, hash: u64, kind: lsp.Kind };
const File = struct { path: []u8, mtime: i96, size: u64, text: []u8 };

pub const Store = struct {
    from: usize = 0,
    names: std.ArrayList(Name) = .empty,
    questions: std.ArrayList(Question) = .empty,
    files: std.ArrayList(File) = .empty,

    pub fn clear(s: *Store, gpa: Allocator) void {
        s.forget(gpa);
        for (s.files.items) |f| {
            gpa.free(f.path);
            gpa.free(f.text);
        }
        s.files.deinit(gpa);
        s.names.deinit(gpa);
        s.questions.deinit(gpa);
        s.* = .{};
    }
    fn forget(s: *Store, gpa: Allocator) void {
        for (s.names.items) |*n| n.free(gpa);
        s.names.clearRetainingCapacity();
        s.questions.clearRetainingCapacity();
    }
    fn find(s: *Store, hash: u64) ?*Name {
        for (s.names.items) |*n| if (n.hash == hash) return n;
        return null;
    }
    /// Whether a server is about to tell more.
    pub fn waiting(s: *const Store, now: i64) bool {
        for (s.names.items) |n| if (n.open > 0 and now - n.asked < 400) return true;
        return false;
    }

    /// The text of a file that is not open, read again when it changed.
    fn read(s: *Store, a: *App, path: []const u8) !?[]const u8 {
        const io = a.io;
        const f = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
        defer f.close(io);
        const st = f.stat(io) catch return null;
        if (st.kind != .file or st.size > biggest_file) return null;
        for (s.files.items, 0..) |x, i| if (std.mem.eql(u8, x.path, path)) {
            if (x.mtime == st.mtime.nanoseconds and x.size == st.size) return x.text;
            a.gpa.free(x.path);
            a.gpa.free(x.text);
            _ = s.files.orderedRemove(i);
            break;
        };
        const text = try a.gpa.alloc(u8, @intCast(st.size));
        errdefer a.gpa.free(text);
        if ((f.readPositionalAll(io, text, 0) catch 0) != text.len) {
            a.gpa.free(text);
            return null;
        }
        const name = try a.gpa.dupe(u8, path);
        errdefer a.gpa.free(name);
        if (s.files.items.len == most_files) {
            const old = s.files.orderedRemove(0);
            a.gpa.free(old.path);
            a.gpa.free(old.text);
        }
        try s.files.append(a.gpa, .{ .path = name, .mtime = st.mtime.nanoseconds, .size = st.size, .text = text });
        return text;
    }
};

fn wordy(c: u8) bool {
    return c == '_' or c >= 0x80 or std.ascii.isAlphanumeric(c);
}

fn indentOf(line: []const u8) ?usize {
    const n = std.mem.findNone(u8, line, " \t\r") orelse return null;
    return n;
}

// ---- which names -------------------------------------------------------------

const Identifier = struct { at: usize, distance: usize, hash: u64 };

/// The lines that head the blocks around `row`, from the inside out.
fn headers(d: *Doc, row: usize, out: *[24]usize) []usize {
    var n: usize = 0;
    var tmp: [256]u8 = undefined;
    var within = indentOf(d.lineHead(row, &tmp)) orelse blk: {
        // On an empty line, go by the one above.
        var r = row;
        while (r > 0 and row - r < 20) {
            r -= 1;
            if (indentOf(d.lineHead(r, &tmp))) |i| break :blk i + 1;
        }
        return out[0..0];
    };
    var r = row;
    var closing = false;
    while (r > 0 and (within > 0 or closing) and row - r < 3000 and n < out.len) {
        r -= 1;
        const line = d.lineHead(r, &tmp);
        const i = indentOf(line) orelse continue;
        // Parameters on lines of their own, up to the name of the function.
        if (closing) {
            out[n] = r;
            n += 1;
            if (i <= within) closing = false;
            continue;
        }
        if (i >= within) continue;
        within = i;
        out[n] = r;
        n += 1;
        closing = line[i] == ')';
    }
    return out[0..n];
}

/// Names near the cursor and in what heads the code around it, closest first.
fn nearby(d: *Doc, storage: *[most_names]Identifier) []Identifier {
    var count: usize = 0;
    const head = d.main().head;
    const row = d.buf.lineOf(head);
    var rows: [32]usize = undefined;
    var n: usize = 0;
    for (row -| 3..@min(row + 4, d.buf.lineCount())) |r| {
        rows[n] = r;
        n += 1;
    }
    var above: [24]usize = undefined;
    for (headers(d, row, &above)) |r| if (r + 3 < row) {
        rows[n] = r;
        n += 1;
    };
    var tmp: [doc.lex_limit]u8 = undefined;
    var kinds: [doc.lex_limit]syntax.Kind = undefined;
    for (rows[0..n], 0..) |r, order| {
        const line = d.lineHead(r, &tmp);
        const start = d.buf.lineStart(r);
        _ = syntax.line(d.lang, d.stateAt(r), line, &kinds);
        var x: usize = 0;
        while (x < line.len) {
            if (!wordy(line[x])) {
                x += 1;
                continue;
            }
            const lo = x;
            while (x < line.len and wordy(line[x])) x += 1;
            switch (kinds[lo]) {
                .comment, .string, .escape, .keyword, .number => continue,
                else => {},
            }
            if (std.ascii.isDigit(line[lo]) or x - lo > 128) continue;
            // A function's own parameters matter more than their distance says.
            const distance = if (r + 3 < row) 200 + order * 40 + lo else (start + lo -| head) + (head -| (start + x));
            // `a.init` and `b.init` are not the same.
            var chain = lo;
            while (chain > 0 and (wordy(line[chain - 1]) or line[chain - 1] == '.')) chain -= 1;
            const hash = std.hash.Wyhash.hash(0, line[chain..x]);
            var j = count;
            for (storage[0..count], 0..) |v, k| if (v.hash == hash) {
                j = k;
                break;
            };
            if (j < count and storage[j].distance <= distance) continue;
            if (j == count) {
                if (count == storage.len) {
                    if (storage[count - 1].distance <= distance) continue;
                    j = count - 1;
                } else count += 1;
            }
            while (j > 0 and storage[j - 1].distance > distance) : (j -= 1) storage[j] = storage[j - 1];
            storage[j] = .{ .distance = distance, .at = start + lo, .hash = hash };
        }
    }
    return storage[0..count];
}

/// Ask the server about names it was not asked about yet. Nothing is sent to
/// Zed by this.
pub fn lookup(a: *App, d: *Doc) !void {
    const s = &a.zeta.related;
    if (!a.set.lsp or (d.path == null and d.owner == null)) return;
    const now = a.t.now();
    if (s.from != d.uid) s.forget(a.gpa);
    s.from = d.uid;
    var storage: [most_names]Identifier = undefined;
    const names = nearby(d, &storage);
    var i: usize = 0;
    while (i < s.names.items.len) {
        const n = &s.names.items[i];
        const near = for (names) |x| {
            if (x.hash == n.hash) break true;
        } else false;
        // Ask again now and then, since the code behind the name may be new.
        const old = now - n.asked > if (n.open > 0) @as(i64, 3000) else 30000;
        if (near and !old) {
            i += 1;
            continue;
        }
        n.free(a.gpa);
        _ = s.names.swapRemove(i);
    }
    const server = pos.serverFor(a, d, .definition) orelse return;
    const types = server.caps.contains(.prediction_type);
    for (names) |x| {
        if (s.find(x.hash) != null) continue;
        try s.names.append(a.gpa, .{ .hash = x.hash, .asked = now });
        for ([_]lsp.Kind{ .prediction_context, .prediction_type }) |kind| {
            if (kind == .prediction_type and !types) continue;
            if (s.questions.items.len > 256) _ = s.questions.orderedRemove(0);
            try s.questions.append(a.gpa, .{ .pos = x.at, .version = d.version, .hash = x.hash, .kind = kind });
            try @import("../lsp/jumps.zig").askIn(a, d, kind, x.at);
            s.names.items[s.names.items.len - 1].open += 1;
        }
    }
}

/// The text may have changed since the question; the name is the same.
pub fn answered(a: *App, q: lsp.Pending, r: ?std.json.Value) !bool {
    const s = &a.zeta.related;
    if (q.doc != s.from) return false;
    const hash = for (s.questions.items, 0..) |x, i| {
        if (x.pos == q.pos and x.version == q.version and x.kind == q.kind) {
            const hash = x.hash;
            _ = s.questions.swapRemove(i);
            break hash;
        }
    } else return false;
    const n = s.find(hash) orelse return false;
    n.open -|= 1;
    const response = r orelse return false;
    const list = switch (response) {
        .array => |x| x.items,
        .object => &[_]std.json.Value{response},
        else => return false,
    };
    for (list[0..@min(list.len, 3)]) |item| {
        const uri = pos.str(pos.get(item, "uri")) orelse pos.str(pos.get(item, "targetUri")) orelse continue;
        const span = pos.get(item, "targetSelectionRange") orelse pos.get(item, "range") orelse continue;
        const row = pos.num(pos.get(pos.get(span, "start"), "line"));
        // A whole module rather than a name in it.
        if (pos.num(pos.get(pos.get(span, "end"), "line")) > row) continue;
        const path = (try lsp.pathOf(a.gpa, uri)) orelse continue;
        const known = for (n.targets.items) |t| {
            if (t.row == row and std.mem.eql(u8, t.path, path)) break true;
        } else false;
        if (known or files.relative(a.root, path) == null) {
            a.gpa.free(path);
            continue;
        }
        errdefer a.gpa.free(path);
        try n.targets.append(a.gpa, .{ .path = path, .row = row });
    }
    return false;
}

// ---- what to show of them ----------------------------------------------------

const Text = struct {
    s: []const u8,
    starts: []const usize,

    fn init(al: Allocator, s: []const u8) !Text {
        var out: std.ArrayList(usize) = .empty;
        try out.append(al, 0);
        for (s, 0..) |c, i| if (c == '\n') try out.append(al, i + 1);
        return .{ .s = s, .starts = out.items };
    }
    fn line(t: Text, r: usize) []const u8 {
        const end = if (r + 1 < t.starts.len) t.starts[r + 1] - 1 else t.s.len;
        return std.mem.trimEnd(u8, t.s[t.starts[r]..end], "\r");
    }
    /// The last line of what begins at `row`. Code is indented the same way in
    /// nearly every language, and still is while something in it is unfinished.
    fn last(t: Text, row: usize) usize {
        const own = indentOf(t.line(row)) orelse return row;
        var end = row;
        for (row + 1..@min(t.starts.len, row + 5000)) |r| {
            const l = t.line(r);
            const i = indentOf(l) orelse continue;
            if (i > own) {
                end = r;
                continue;
            }
            const more = std.mem.findScalar(u8, ")]}", l[i]) != null or std.mem.eql(u8, l[i..], "end");
            // The brace has a line of its own, or parameters end here.
            const opens = std.mem.findScalar(u8, "{(:", l[l.len - 1]) != null;
            if (i == own and ((l[i] == '{' and end == row) or (more and opens))) {
                end = r;
                continue;
            }
            return if (i == own and more) r else end;
        }
        return end;
    }
    /// Where the body begins: after the line that opens it.
    fn body(t: Text, row: usize, end: usize) usize {
        const own = indentOf(t.line(row)) orelse 0;
        var at = row + 1;
        for (@min(row + 1, end)..end) |r| {
            const l = t.line(r);
            if ((indentOf(l) orelse continue) <= own) at = r + 1;
        }
        return at;
    }
};

const Block = struct { lo: usize, hi: usize, order: usize };

fn comment(l: []const u8) bool {
    const s = std.mem.trim(u8, l, " \t\r");
    return s.len == 0 or std.mem.startsWith(u8, s, "//") or s[0] == '#' or s[0] == '*' or std.mem.startsWith(u8, s, "/*");
}

/// Whether it has members, rather than steps.
fn container(head: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, head, " \t({:=<,)");
    while (it.next()) |w| for ([_][]const u8{ "struct", "class", "enum", "union", "interface", "trait", "impl", "type", "namespace", "module", "opaque", "record", "protocol", "extension" }) |k| {
        if (std.mem.eql(u8, w, k)) return true;
    };
    return false;
}

/// The lines that tell what is defined at `row`: all of something short, else
/// how it begins and ends and what its members are, and what it is inside of.
fn outline(al: Allocator, t: Text, row: usize, order: usize, out: *std.ArrayList(Block)) !void {
    if (row >= t.starts.len) return;
    const end = t.last(row);
    const from = t.body(row, end);
    const size = if (end > from) t.starts[end] - t.starts[from] else 0;
    if (size <= longest_body) {
        try out.append(al, .{ .lo = row, .hi = end, .order = order });
    } else {
        try out.append(al, .{ .lo = row, .hi = from - 1, .order = order });
        if (container(t.line(row))) {
            var member: ?usize = null;
            var spent: usize = 0;
            for (from..end) |r| {
                const l = t.line(r);
                const i = indentOf(l) orelse continue;
                if (member == null) member = i;
                if (i != member.? or comment(l) or std.mem.findScalar(u8, ")]}", l[i]) != null) continue;
                spent += l.len + 1;
                if (spent > budget_one) break;
                try out.append(al, .{ .lo = r, .hi = r, .order = order });
            }
        }
        try out.append(al, .{ .lo = end, .hi = end, .order = order });
    }
    var within = indentOf(t.line(row)) orelse 0;
    var r = row;
    while (r > 0 and within > 0) {
        r -= 1;
        const l = t.line(r);
        const i = indentOf(l) orelse continue;
        if (i >= within or comment(l)) continue;
        within = i;
        try out.append(al, .{ .lo = r, .hi = r, .order = order });
    }
}

/// In order, with those together that touch or have a single line in between.
fn merge(list: *std.ArrayList(Block)) void {
    std.mem.sort(Block, list.items, {}, struct {
        fn less(_: void, x: Block, y: Block) bool {
            return x.lo < y.lo;
        }
    }.less);
    var n: usize = 0;
    for (list.items) |b| {
        if (n > 0 and b.lo <= list.items[n - 1].hi + 2) {
            const p = &list.items[n - 1];
            p.hi = @max(p.hi, b.hi);
            p.order = @min(p.order, b.order);
        } else {
            list.items[n] = b;
            n += 1;
        }
    }
    list.items.len = n;
}

pub const Excerpt = struct {
    row_range: struct { start: usize, end: usize },
    text: []const u8,
    order: usize,
    context_source: []const u8 = "lsp",
};
pub const Related = struct {
    path: []const u8,
    max_row: usize,
    in_open_source_repo: bool = false,
    excerpts: []const Excerpt,
};

/// The text at `path`, if it may be sent.
fn source(a: *App, path: []const u8) !?[]const u8 {
    const al = a.frame.allocator();
    if (!filter.allowed(a, path)) return null;
    if (files.relative(a.root, path) == null) return null;
    for (a.docs.items) |d| if (d.path) |p| if (std.mem.eql(u8, p, path)) {
        if (d.note != null or d.binary or d.damaged() or !filter.automatic(a, d)) return null;
        if (d.asleep or d.unread) break;
        if (d.buf.indexing() or d.buf.len() > biggest_file) return null;
        return d.buf.read(0, try al.alloc(u8, d.buf.len()));
    };
    if (!a.set.prediction_context) return null;
    // Not before it is known what Git ignores.
    if (a.set.git) switch (a.git.state) {
        .unknown, .asking => return null,
        .none => {},
        .ready => if (a.git.hash == 0 or a.git.markOf(path, false) == .ignored) return null,
    };
    const lang = syntax.detect(std.fs.path.basename(path), "");
    if (a.store.prediction_languages.get(lang.name)) |on| if (!on) return null;
    return a.zeta.related.read(a, path);
}

/// Code for the names around the cursor, the closest first. Lines from `lo` to
/// `hi` of this file are sent anyway.
pub fn collect(a: *App, d: *Doc, lo: usize, hi: usize) ![]const Related {
    const al = a.frame.allocator();
    const s = &a.zeta.related;
    if (!a.set.lsp or s.from != d.uid) return &.{};
    const own = (d.owner orelse d).path;
    var storage: [most_names]Identifier = undefined;
    var out: std.ArrayList(Related) = .empty;
    var done: std.StringHashMapUnmanaged(void) = .empty;
    var left: usize = budget_all;
    const names = nearby(d, &storage);
    for (names) |first| for ((s.find(first.hash) orelse continue).targets.items) |t| {
        if (out.items.len == most_files or left == 0) return out.items;
        if ((try done.getOrPut(al, t.path)).found_existing) continue;
        const text = (try source(a, t.path)) orelse continue;
        if (!std.unicode.utf8ValidateSlice(text) or std.mem.findScalar(u8, text, 0) != null) continue;
        const lines: Text = try .init(al, text);
        // Everything that is wanted from this file.
        const here = own != null and std.mem.eql(u8, own.?, t.path);
        if (here and d.owner != null) continue;
        var blocks: std.ArrayList(Block) = .empty;
        for (names, 0..) |x, order| for ((s.find(x.hash) orelse continue).targets.items) |y| {
            if (!std.mem.eql(u8, y.path, t.path) or (here and y.row >= lo and y.row <= hi)) continue;
            try outline(al, lines, y.row, order, &blocks);
        };
        merge(&blocks);
        var list: std.ArrayList(Excerpt) = .empty;
        for (blocks.items) |b| {
            if (here and b.lo <= hi and b.hi >= lo) continue;
            const from = lines.starts[b.lo];
            const to = lines.starts[b.hi] + lines.line(b.hi).len;
            if (to - from > @min(left, 2 * budget_one)) continue;
            left -= to - from;
            try list.append(al, .{ .row_range = .{ .start = b.lo, .end = b.hi }, .text = text[from..to], .order = b.order });
        }
        if (list.items.len == 0) continue;
        try out.append(al, .{ .path = files.relative(a.root, t.path).?, .max_row = lines.starts.len - 1, .excerpts = list.items });
    };
    return out.items;
}

// ---- tests -------------------------------------------------------------------

const long = blk: {
    var s: []const u8 = "";
    for (0..60) |_| s = s ++ "        step();\n";
    break :blk s;
};

fn shown(al: Allocator, s: []const u8, row: usize) ![]const u8 {
    const t: Text = try .init(al, s);
    var list: std.ArrayList(Block) = .empty;
    try outline(al, t, row, 0, &list);
    merge(&list);
    var out: std.ArrayList(u8) = .empty;
    for (list.items) |b| try out.print(al, "{s}|", .{s[t.starts[b.lo] .. t.starts[b.hi] + t.line(b.hi).len]});
    return out.items;
}

test "a definition is shown whole when short, else its ends and members" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const zig = "const S = struct {\n    a: u8,\n\n    fn f(\n        x: u8,\n    ) u8 {\n        return x;\n    }\n};\nconst other = 1;\n";
    try testing.expectEqualStrings("const S = struct {\n    a: u8,\n\n    fn f(\n        x: u8,\n    ) u8 {\n        return x;\n    }\n};|", try shown(al, zig, 0));
    try testing.expectEqualStrings("const S = struct {|    fn f(\n        x: u8,\n    ) u8 {\n        return x;\n    }|", try shown(al, zig, 3));
    try testing.expectEqualStrings("const other = 1;|", try shown(al, zig, 9));

    const class = "class A:\n    b = 1\n\n    # Why\n    def f(self):\n" ++ long ++ "    def g(self):\n        pass\nx = A()\n";
    try testing.expectEqualStrings("class A:\n    b = 1|    def f(self):|    def g(self):\n        pass|", try shown(al, class, 0));
    const c = "int f(int a)\n{\n" ++ long ++ "}\nint g;\n";
    try testing.expectEqualStrings("int f(int a)\n{|}|", try shown(al, c, 0));
}

test "names near the cursor and in the signature around it" {
    const d = try doc.testDoc("fn run(\n    app: *App,\n) void {\n    // note\n" ++ "\n\n\n\n    pad();\n    pad();\n    pad();\n    pad();\n" ++ "    near(far);\n}\n", "a.zig");
    defer d.destroy();
    d.select(.at(d.buf.lineStart(12) + 6));
    var storage: [most_names]Identifier = undefined;
    const names = nearby(d, &storage);
    const at = struct {
        fn of(list: []const Identifier, s: []const u8) ?usize {
            for (list, 0..) |x, i| if (x.hash == std.hash.Wyhash.hash(0, s)) return i;
            return null;
        }
    }.of;
    try testing.expectEqual(0, at(names, "near"));
    try testing.expect(at(names, "far").? < at(names, "App").?);
    try testing.expect(at(names, "app") != null and at(names, "run") != null);
    try testing.expect(at(names, "note") == null and at(names, "fn") == null);
}

test "names for context are distinct and skip comments" {
    const d = try doc.testDoc("const distant = other; // ignored\nnear + near", "a.zig");
    defer d.destroy();
    d.select(.at(d.buf.len()));
    var storage: [most_names]Identifier = undefined;
    const names = nearby(d, &storage);
    try testing.expectEqual(3, names.len);
    try testing.expectEqual(d.buf.len() - 4, names[0].at);
}
