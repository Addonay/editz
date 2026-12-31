//! Notices when a name in the code is given another one, and leads to the
//! other places of the old name. Nothing leaves the machine: the places come
//! from a language server that was asked before the edit, or from the text.
const std = @import("std");
const doc = @import("doc.zig");
const syntax = @import("../syntax/syntax.zig");
const Doc = doc.Doc;
const Allocator = std.mem.Allocator;
const testing = std.testing;

/// Longer names, bigger files and more places are left alone.
const longest = 128;
const biggest = 2 << 20;
const most = 2000;
/// Suggestions wait for a pause, so that they do not flash by with each letter.
pub const pause = 200;

const Name = struct {
    buf: [longest]u8 = undefined,
    len: usize = 0,

    fn of(s: []const u8) Name {
        var n: Name = .{ .len = s.len };
        @memcpy(n.buf[0..s.len], s);
        return n;
    }
    pub fn text(n: *const Name) []const u8 {
        return n.buf[0..n.len];
    }
};

/// The name at the cursor as it was before the next edit. An empty one is a
/// spot where a new name may be typed.
const Watch = struct { lo: usize, size: usize, name: Name };

const Chase = struct {
    old: Name,
    new: Name,
    /// The place that was edited by hand.
    lo: usize,
    /// Go on from here, and around at the end of the file.
    from: usize,
    changed: i64,
    /// The cursor has not left the name since.
    typing: bool = true,
    /// Some place was changed or skipped.
    begun: bool = false,
    stopped: bool = false,
    /// Whether this is a new name rather than another variable; not known yet
    /// when null.
    fresh: ?bool = null,
};

pub const Renames = struct {
    uid: usize = 0,
    slot: u32 = 0,
    version: u64 = 0,
    /// The last edit; undoing makes no new one.
    edit: u64 = 0,
    len: usize = 0,
    sel: doc.Sel = .at(0),
    watch: ?Watch = null,
    /// Where the server found the watched name.
    marks: std.ArrayList(usize) = .empty,
    exact: bool = false,
    chase: ?Chase = null,
    /// Starts of the old name in the text as it is now, in order.
    places: std.ArrayList(usize) = .empty,
    /// The last names that were suggested. Doing the same by hand elsewhere
    /// goes on with it, though the new name exists by then.
    last: u64 = 0,

    pub fn deinit(r: *Renames, gpa: Allocator) void {
        r.marks.deinit(gpa);
        r.places.deinit(gpa);
        r.* = .{};
    }

    pub fn clear(r: *Renames) void {
        r.chase = null;
        r.watch = null;
        r.places.clearRetainingCapacity();
        r.marks.clearRetainingCapacity();
        r.exact = false;
        r.uid = 0;
    }

    /// Follow what happened to the text. `same` is what a server says about
    /// the name at the cursor in this version. True when the screen may differ.
    pub fn sync(r: *Renames, gpa: Allocator, d: *Doc, slot: u32, same: []const [2]usize, now: i64) !bool {
        const had = r.chase != null;
        if (d.sels.items.len != 1 or d.view != .text or d.binary or d.asleep or d.unread or d.image != null or
            d.buf.indexing() or d.buf.len() > biggest or !suits(d.lang))
        {
            r.clear();
            return had;
        }
        const sel = d.main();
        if (r.uid != d.uid or r.slot != slot) {
            r.clear();
            r.uid = d.uid;
            r.slot = slot;
            r.look(d);
            return had;
        }
        if (r.version == d.version) {
            const moved = !std.meta.eql(sel, r.sel);
            if (moved) {
                if (r.chase) |*c| if (sel.lo() < c.lo or sel.hi() > c.lo + c.new.len) {
                    c.typing = false;
                };
                r.sel = sel;
                const stays = if (r.watch) |w| w.size > 0 and sel.lo() >= w.lo and sel.hi() <= w.lo + w.size else false;
                if (!stays) r.look(d);
            }
            if (!r.exact and same.len > 0) if (r.watch) |w| if (w.name.len > 0) {
                r.marks.clearRetainingCapacity();
                for (same) |x| if (x[1] -| x[0] == w.size and r.marks.items.len < most) try r.marks.append(gpa, x[0]);
                std.mem.sort(usize, r.marks.items, {}, std.sort.asc(usize));
                r.exact = std.mem.findScalar(usize, r.marks.items, w.lo) != null;
            };
            return had and moved;
        }
        if (!try r.edited(gpa, d, now)) {
            r.chase = null;
            r.places.clearRetainingCapacity();
            r.look(d);
        }
        return had or r.chase != null;
    }

    /// Whether the edit was only to the name at the cursor.
    fn edited(r: *Renames, gpa: Allocator, d: *Doc, now: i64) !bool {
        // Undoing a new name is not giving it the old one.
        if (d.last_id == r.edit or d.id != d.last_id) return false;
        const w = r.watch orelse return false;
        const sel = d.main();
        const len = d.buf.len();
        if (w.size + len < r.len) return false;
        const size = w.size + len - r.len;
        if (size > longest or !sel.empty() or sel.head < w.lo or sel.head > w.lo + size) return false;
        const now_there: Name = .of(blk: {
            var tmp: [longest]u8 = undefined;
            break :blk d.buf.read(w.lo, tmp[0..size]);
        });
        if (!whole(d, w.lo, size)) return false;
        if (!typable(d.lang, now_there.text())) return false;
        if (size > 0 and std.ascii.isDigit(now_there.buf[0])) return false;

        const goes_on = if (r.chase) |c| c.lo == w.lo and (c.typing or (!c.begun and r.places.items.len > 0)) else false;
        if (goes_on) {
            const c = &r.chase.?;
            shift(r.places.items, w.lo, w.size, size);
            c.new = now_there;
            c.changed = now;
            c.fresh = null;
        } else {
            r.chase = .{ .old = w.name, .new = now_there, .lo = w.lo, .from = w.lo, .changed = now };
            r.places.clearRetainingCapacity();
            if (w.name.len > 0) {
                if (r.exact) {
                    for (r.marks.items) |p| if (p != w.lo) try r.places.append(gpa, p);
                    shift(r.places.items, w.lo, w.size, size);
                } else try scan(gpa, d, w.name.text(), w.lo, &r.places);
            }
        }
        r.watch = .{ .lo = w.lo, .size = size, .name = now_there };
        r.exact = false;
        r.note(d);
        return true;
    }

    fn note(r: *Renames, d: *Doc) void {
        r.version = d.version;
        r.edit = d.last_id;
        r.len = d.buf.len();
        r.sel = d.main();
    }

    fn look(r: *Renames, d: *Doc) void {
        r.note(d);
        r.exact = false;
        r.marks.clearRetainingCapacity();
        const s = d.main();
        var lo = s.lo();
        var hi = lo;
        while (lo > 0 and hi - lo <= longest and wordy(d.lang, d.buf.byte(lo - 1).?)) lo -= 1;
        while (hi - lo <= longest and wordy(d.lang, d.buf.byte(hi) orelse ' ')) hi += 1;
        r.watch = null;
        if (hi - lo > longest or s.hi() > hi) return;
        var tmp: [longest]u8 = undefined;
        const name = d.buf.read(lo, tmp[0 .. hi - lo]);
        r.watch = .{ .lo = lo, .size = hi - lo, .name = if (named(d, lo, name)) .of(name) else .{} };
    }

    /// The place to change next, if there is something to suggest.
    pub fn target(r: *Renames, gpa: Allocator, d: *Doc, now: i64) ?usize {
        const c = &(r.chase orelse return null);
        if (c.stopped or c.old.len == 0 or c.new.len == 0 or r.uid != d.uid or r.version != d.version) return null;
        if (std.mem.eql(u8, c.old.text(), c.new.text())) return null;
        if (!spelled(c.new.text())) return null;
        if (!c.begun and now - c.changed < pause) return null;
        // The text is looked at again, whoever said that the name is there.
        while (r.places.items.len > 0) {
            const i = r.following();
            const p = r.places.items[i];
            if (r.holds(d, p)) {
                if (c.fresh == null) c.fresh = r.isFresh(gpa, d) catch false;
                return if (c.fresh.?) p else null;
            }
            _ = r.places.orderedRemove(i);
        }
        return null;
    }

    /// Whether the old name is still at `p`.
    pub fn holds(r: *const Renames, d: *const Doc, p: usize) bool {
        const c = &r.chase.?;
        return whole(d, p, c.old.len) and has(d, p, c.old.text());
    }

    fn following(r: *const Renames) usize {
        for (r.places.items, 0..) |p, i| if (p > r.chase.?.from) return i;
        return 0;
    }

    /// Putting a variable that exists in place of another is no renaming,
    /// unless it is done where the name first appears.
    fn isFresh(r: *Renames, gpa: Allocator, d: *Doc) !bool {
        const c = &r.chase.?;
        var h: std.hash.Wyhash = .init(d.uid);
        h.update(c.old.text());
        h.update("\x00");
        h.update(c.new.text());
        const pair = h.final();
        if (pair != r.last and c.lo > r.places.items[0]) {
            var found: std.ArrayList(usize) = .empty;
            defer found.deinit(gpa);
            try scan(gpa, d, c.new.text(), c.lo, &found);
            if (found.items.len > 0) return false;
        }
        r.last = pair;
        return true;
    }

    /// The name is edited where it first appears, most likely its declaration.
    pub fn declares(r: *const Renames) bool {
        const c = r.chase orelse return false;
        return !c.begun and r.places.items.len > 0 and c.lo < r.places.items[0];
    }

    /// Change the place `p`, that `target` gave, as an undo step of its own.
    pub fn accept(r: *Renames, d: *Doc, p: usize) !void {
        const c = &r.chase.?;
        const new = c.new;
        try d.apply(.none, &.{.{ .lo = p, .hi = p + c.old.len, .text = new.text() }}, false);
        r.drop(p);
        shift(r.places.items, p, c.old.len, new.len);
        if (c.lo > p) c.lo = c.lo + new.len - c.old.len;
        d.select(.at(p + new.len));
        r.look(d);
    }

    /// Leave the place `p` as it is.
    pub fn drop(r: *Renames, p: usize) void {
        const c = &r.chase.?;
        if (std.mem.findScalar(usize, r.places.items, p)) |i| _ = r.places.orderedRemove(i);
        c.from = p;
        c.begun = true;
        c.typing = false;
    }

    pub fn stop(r: *Renames) void {
        if (r.chase) |*c| c.stopped = true;
    }
};

/// Languages where the same word means the same thing.
fn suits(lang: *const syntax.Lang) bool {
    if (lang.style != .code and lang.style != .markup) return false;
    for ([_][]const u8{ "Plain Text", "Unknown", "Diff", "JSON", "TOML", "HTML", "Typst" }) |n| if (std.mem.eql(u8, lang.name, n)) return false;
    return true;
}

fn wordy(lang: *const syntax.Lang, c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80 or std.mem.findScalar(u8, lang.ident, c) != null;
}

/// Whether this is a name, or on the way to one. Zig takes any text as a name
/// in quotes: @"a name".
fn typable(lang: *const syntax.Lang, s: []const u8) bool {
    const quoted = std.mem.eql(u8, lang.name, "Zig");
    if (quoted and std.mem.startsWith(u8, s, "@\"")) {
        if (std.mem.findScalar(u8, s, '\n') != null) return false;
        const end = std.mem.findScalarPos(u8, s, 2, '"') orelse return true;
        if (end + 1 == s.len) return true;
    }
    for (s) |c| if (!wordy(lang, c) and !(quoted and (c == '@' or c == '"'))) return false;
    return true;
}

/// Quotes of a name are both there, or none are.
fn spelled(name: []const u8) bool {
    const inner = if (std.mem.startsWith(u8, name, "@\"") and std.mem.endsWith(u8, name, "\"") and name.len > 3) name[2 .. name.len - 1] else name;
    return std.mem.findAny(u8, inner, "@\"") == null;
}

/// No name goes on before or after it.
fn whole(d: *const Doc, lo: usize, size: usize) bool {
    if (lo > 0 and wordy(d.lang, d.buf.byte(lo - 1).?)) return false;
    return !wordy(d.lang, d.buf.byte(lo + size) orelse ' ');
}

fn has(d: *const Doc, at: usize, name: []const u8) bool {
    var tmp: [longest]u8 = undefined;
    return std.mem.eql(u8, d.buf.read(at, tmp[0..name.len]), name);
}

fn shift(places: []usize, lo: usize, was: usize, is: usize) void {
    for (places) |*p| if (p.* > lo) {
        p.* = p.* + is - was;
    };
}

/// Whether this is a name the program gives, not a word of the language.
fn named(d: *Doc, at: usize, name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for ([_][]const u8{ d.lang.types, d.lang.constants }) |list| {
        var it = std.mem.tokenizeAny(u8, list, " \n");
        while (it.next()) |x| if (std.mem.eql(u8, x, name)) return false;
    }
    // u8, i32, f64...
    if (name.len > 1 and std.mem.findScalar(u8, "uif", name[0]) != null and std.mem.findNone(u8, name[1..], "0123456789") == null and
        std.mem.eql(u8, d.lang.name, "Zig")) return false;
    var line: Lexed = .{};
    return line.code(d, at);
}

/// The colours of one line, kept for the next place on it.
const Lexed = struct {
    row: ?usize = null,
    start: usize = 0,
    len: usize = 0,
    script: bool = true,
    kinds: [doc.lex_limit]syntax.Kind = undefined,

    fn code(l: *Lexed, d: *Doc, at: usize) bool {
        const row = d.buf.lineOf(at);
        if (l.row != row) {
            var tmp: [doc.lex_limit]u8 = undefined;
            const s = d.lineHead(row, &tmp);
            const st = d.stateAt(row);
            _ = syntax.line(d.lang, st, s, &l.kinds);
            l.row = row;
            l.start = d.buf.lineStart(row);
            l.len = s.len;
            l.script = d.lang.style == .code or st.inner == .js or st.inner == .ts or st.inner == .tsx;
        }
        if (!l.script or at - l.start >= l.len) return false;
        return switch (l.kinds[at - l.start]) {
            .comment, .string, .escape, .number, .keyword, .heading => false,
            else => true,
        };
    }
};

/// Every place of `name` in the code, except the one at `but`.
fn scan(gpa: Allocator, d: *Doc, name: []const u8, but: usize, out: *std.ArrayList(usize)) !void {
    const all = try gpa.alloc(u8, d.buf.len());
    defer gpa.free(all);
    const s = d.buf.read(0, all);
    var line: Lexed = .{};
    var from: usize = 0;
    while (std.mem.findPos(u8, s, from, name)) |p| {
        from = p + name.len;
        if (p == but or (p > 0 and wordy(d.lang, s[p - 1])) or (from < s.len and wordy(d.lang, s[from]))) continue;
        if (!line.code(d, p)) continue;
        if (out.items.len == most) return;
        try out.append(gpa, p);
    }
}

// ---- tests -----------------------------------------------------------------

const Try = struct {
    d: *Doc,
    r: Renames = .{},
    now: i64 = 0,

    fn init(s: []const u8, name: []const u8) !Try {
        return .{ .d = try doc.testDoc(s, name) };
    }
    fn deinit(t: *Try) void {
        t.r.deinit(testing.allocator);
        t.d.destroy();
    }
    fn step(t: *Try, same: []const [2]usize) !void {
        t.now += 10;
        _ = try t.r.sync(testing.allocator, t.d, 0, same, t.now);
    }
    fn put(t: *Try, sel: doc.Sel) !void {
        t.d.select(sel);
        try t.step(&.{});
    }
    fn keys(t: *Try, s: []const u8) !void {
        for (s) |c| {
            if (c == '<') try t.d.erase(.left) else try t.d.typed(&.{c});
            try t.step(&.{});
        }
    }
    fn next(t: *Try) ?usize {
        return t.r.target(testing.allocator, t.d, t.now + pause);
    }
    fn all(t: *Try) !usize {
        var n: usize = 0;
        while (t.next()) |p| : (n += 1) try t.r.accept(t.d, p);
        return n;
    }
};

test "a new name is taken to the other places, one at a time" {
    var t: Try = try .init("const foo = 1;\n// foo\nf(foo, \"foo\", food, a.foo);\nfoo;", "a.zig");
    defer t.deinit();
    try t.step(&.{});
    try t.put(.at(9));
    try t.keys("<<<");
    try testing.expect(t.next() == null);
    try t.keys("total");
    // Only after a pause.
    try testing.expect(t.r.target(testing.allocator, t.d, t.now) == null);
    const p = t.next().?;
    try testing.expectEqual(2, t.d.buf.lineOf(p));
    try t.r.accept(t.d, p);
    try doc.expectText(t.d, "const total = 1;\n// foo\nf(total, \"foo\", food, a.foo);\nfoo;");
    t.r.drop(t.next().?);
    try testing.expectEqual(1, try t.all());
    try doc.expectText(t.d, "const total = 1;\n// foo\nf(total, \"foo\", food, a.foo);\ntotal;");
    try testing.expect(try t.d.undo());
    try t.step(&.{});
    try testing.expect(t.next() == null);
}

test "a selected name can be typed over, and it goes around the end" {
    var t: Try = try .init("ab(x);\nx = 1;\ny(x, x);", "a.js");
    defer t.deinit();
    try t.step(&.{});
    try t.put(.{ .anchor = 7, .head = 8 });
    try t.keys("count");
    const p = t.next().?;
    try testing.expectEqual(2, t.d.buf.lineOf(p));
    try testing.expectEqual(3, try t.all());
    try doc.expectText(t.d, "ab(count);\ncount = 1;\ny(count, count);");
}

test "a quoted name in Zig" {
    var t: Try = try .init("var total = 0;\ntotal += total;", "a.zig");
    defer t.deinit();
    try t.step(&.{});
    try t.put(.at(4));
    try t.keys("@\"");
    try testing.expect(t.next() == null);
    for (0..5) |_| try t.put(.at(t.d.main().head + 1));
    try t.keys("\"");
    try testing.expectEqual(2, try t.all());
    try doc.expectText(t.d, "var @\"total\" = 0;\n@\"total\" += @\"total\";");
}

test "undo and redo suggest nothing" {
    var t: Try = try .init("foo = 1;\nfoo;\nfoo;", "a.js");
    defer t.deinit();
    try t.step(&.{});
    try t.put(.at(3));
    try t.keys("d");
    try t.r.accept(t.d, t.next().?);
    try testing.expect(try t.d.undo());
    try t.step(&.{});
    try testing.expect(t.next() == null);
    try testing.expect(try t.d.redo());
    try t.step(&.{});
    try testing.expect(t.next() == null);
}

test "what the server found is used instead of the text" {
    var t: Try = try .init("fn a(n) { n } fn b(n) { n }", "a.rs");
    defer t.deinit();
    try t.step(&.{});
    try t.put(.at(5));
    try t.step(&.{ .{ 5, 6 }, .{ 10, 11 } });
    try t.d.erase(.right);
    try t.step(&.{});
    try t.keys("size");
    try testing.expectEqual(1, try t.all());
    try doc.expectText(t.d, "fn a(size) { size } fn b(n) { n }");
}

test "typing something new or another variable suggests nothing" {
    var t: Try = try .init("let i = 1; let j = 2;\ni + i;\n", "a.js");
    defer t.deinit();
    try t.step(&.{});
    // `i` is only on the way to `if`.
    try t.put(.at(t.d.buf.len()));
    try t.keys("if");
    try testing.expect(t.next() == null);
    try t.keys(" (");
    try testing.expect(t.next() == null);
    // The second `i` becomes `j`, which exists.
    try t.put(.at(23));
    try t.keys("<j");
    try testing.expect(t.next() == null);
    // Changed back.
    try t.keys("<i");
    try testing.expect(t.next() == null);
    // An edit beside the name ends it.
    try t.keys("dx");
    try testing.expect(t.next() != null);
    try t.keys(";");
    try testing.expect(t.next() == null);
}

test "words of the language and plain text are left alone" {
    var t: Try = try .init("a: u8, b: u8, const x = true; true", "a.zig");
    defer t.deinit();
    try t.step(&.{});
    try t.put(.at(5));
    try t.keys("<16");
    try testing.expect(t.next() == null);
    var p: Try = try .init("the cat and the dog", "a.txt");
    defer p.deinit();
    try p.step(&.{});
    try p.put(.at(3));
    try p.keys("m");
    try testing.expect(p.next() == null);
}
