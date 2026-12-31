//! Search in all files, in a tab of its own with the same bar as the search
//! in one file. The matches are shown by file, with the lines around them,
//! as in Zed.
const std = @import("std");
const ui = @import("ui.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const files = @import("../project/files.zig");
const search = @import("search.zig");
const slider = @import("keymap.zig").slider;
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const syntax = @import("../syntax/syntax.zig");
const Finder = @import("../text/finder.zig").Finder;
const Doc = @import("../text/doc.zig").Doc;
const App = ui.App;
const Box = ui.Box;
const Rect = canvas.Rect;
const Color = canvas.Color;
const Grep = files.Grep;
const key = term.key;

const Field = enum { query, with, only, except };
pub const Act = union(enum) {
    nothing,
    field: Field,
    case,
    word,
    regex,
    /// Show the fields that choose files, or the one to replace with.
    filters,
    replacing,
    ignored,
    next,
    back,
    fold: usize,
    fold_all,
    open: usize,
    line: struct { file: usize, row: u32 },
    one,
    all,
};

/// What a file was before a replacement.
const Old = struct {
    path: []u8,
    /// Null for an open file, which has its own history.
    text: ?[]u8,
    version: u64 = 0,
    /// Of what it became.
    hash: u64 = 0,
};

pub const State = struct {
    fields: std.EnumArray(Field, ui.Input) = .initFill(.{}),
    /// The field that has the keyboard; null for the results.
    on: ?Field = .query,
    finder: Finder,
    walker: ?*files.Walker = null,
    grep: ?*Grep = null,
    filters: bool = false,
    replacing: bool = false,
    ignored: bool = false,
    folded: std.StringHashMapUnmanaged(void) = .empty,
    /// The number of the chosen match among all of them.
    at: usize = 0,
    y: f32 = 0,
    follow: bool = false,
    /// Files and matches that were known at the last look.
    seen: usize = 0,
    running: bool = false,
    title: [48]u8 = undefined,
    undo: std.ArrayList([]Old) = .empty,

    pub fn init(gpa: std.mem.Allocator) State {
        return .{ .finder = .init(gpa) };
    }
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.forget(gpa);
        for (&s.fields.values) |*f| f.buf.deinit(gpa);
        s.finder.deinit();
        s.folded.deinit(gpa);
        s.undo.deinit(gpa);
    }
    /// End the search and drop what it found.
    pub fn stop(s: *State) void {
        if (s.grep) |g| g.destroy();
        s.grep = null;
        if (s.walker) |w| w.destroy();
        s.walker = null;
        s.running = false;
    }
    fn unfold(s: *State, gpa: std.mem.Allocator) void {
        if (s.folded.count() == 0) return;
        var it = s.folded.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        s.folded.clearRetainingCapacity();
    }
    /// Another project: nothing of this one counts any more.
    pub fn forget(s: *State, gpa: std.mem.Allocator) void {
        s.stop();
        s.unfold(gpa);
        for (s.undo.items) |b| freeBatch(gpa, b);
        s.undo.clearRetainingCapacity();
        s.at = 0;
        s.y = 0;
    }
};
fn freeBatch(gpa: std.mem.Allocator, b: []Old) void {
    for (b) |x| {
        gpa.free(x.path);
        if (x.text) |t| gpa.free(t);
    }
    gpa.free(b);
}

pub fn open(a: *App) !void {
    const s = &a.hunt;
    const q = s.fields.getPtr(.query);
    var fresh = a.hunt.grep == null;
    // Look for what is selected, if that is part of a line.
    if (a.doc()) |d| if (d.view == .text) {
        const sel = d.main();
        var tmp: [200]u8 = undefined;
        if (!sel.empty() and sel.hi() - sel.lo() <= tmp.len) {
            const t = d.buf.read(sel.lo(), tmp[0 .. sel.hi() - sel.lo()]);
            if (std.mem.findScalar(u8, t, '\n') == null and !std.mem.eql(u8, t, q.buf.items)) {
                try q.set(a.gpa, t);
                fresh = true;
            }
        }
    };
    q.all = q.buf.items.len > 0;
    s.on = .query;
    s.finder.case = a.set.search_case;
    try a.showTool(.search, retitle(a));
    // Files may have changed since the last time.
    if (fresh or !s.running) try run(a);
}

fn retitle(a: *App) []const u8 {
    const s = &a.hunt;
    const q = s.fields.getPtr(.query).buf.items;
    if (q.len == 0) return "Project Search";
    var n = @min(q.len, s.title.len);
    while (n > 0 and n < q.len and q[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(s.title[0..n], q[0..n]);
    return s.title[0..n];
}

/// Search again from the beginning.
pub fn run(a: *App) !void {
    const s = &a.hunt;
    const q = s.fields.getPtr(.query).buf.items;
    for (a.docs.items) |d| if (d.view == .search) {
        d.title = retitle(a);
    };
    s.stop();
    s.seen = 0;
    try s.finder.aim(q);
    if (q.len == 0 or s.finder.q.wrong != null) return;
    // List the files again each time: they come and go.
    s.walker = try .start(a.gpa, a.io, a.root);
    const al = a.frame.allocator();
    var live: std.ArrayList(Grep.Live) = .empty;
    for (a.docs.items) |d| if (d.dirty() and d.path != null and !d.binary and d.buf.len() <= Grep.most) if (files.relative(a.root, d.path.?)) |rel| {
        try live.append(al, .{ .path = rel, .text = d.buf.read(0, try al.alloc(u8, d.buf.len())) });
    };
    var skip: std.ArrayList([]const u8) = .empty;
    if (!s.ignored and a.set.git and a.git.state == .ready and a.git.marks.count() > 0) {
        var it = a.git.marks.iterator();
        while (it.next()) |e| if (e.value_ptr.* == .ignored) {
            const abs = try std.fs.path.join(al, &.{ a.git.top, e.key_ptr.* });
            if (files.relative(a.root, abs)) |rel| if (rel.len > 0) try skip.append(al, rel);
        };
    }
    const only, const except = if (s.filters) .{ s.fields.getPtr(.only).buf.items, s.fields.getPtr(.except).buf.items } else .{ "", "" };
    a.hunt.grep = try .start(a.gpa, a.io, s.walker.?, q, &s.finder, .{ .live = live.items, .ignored = skip.items, .only = only, .except = except });
    s.running = true;
}
fn again(a: *App) !void {
    a.hunt.at = 0;
    a.hunt.y = 0;
    try run(a);
}

pub fn busy(a: *const App) bool {
    return a.hunt.running;
}
pub fn tick(a: *App) bool {
    const s = &a.hunt;
    if (!s.running) return false;
    const g = a.hunt.grep orelse return false;
    if (g.done.load(.acquire)) s.running = false;
    const n = g.found.slice().len;
    if (n == s.seen and s.running) return false;
    s.seen = n;
    return true;
}

fn found(a: *App) []const Grep.Found {
    return if (a.hunt.grep) |g| g.found.slice() else &.{};
}
fn count(a: *App) usize {
    var n: usize = 0;
    for (found(a)) |f| n += f.matches.len;
    return n;
}
/// The file and the number in it of the match `at`.
fn place(a: *App, at: usize) ?struct { file: usize, n: usize } {
    var left = at;
    for (found(a), 0..) |f, i| {
        if (left < f.matches.len) return .{ .file = i, .n = left };
        left -= f.matches.len;
    }
    return null;
}

fn step(a: *App, back: bool) void {
    const s = &a.hunt;
    const n = count(a);
    if (n == 0) return;
    s.at = if (back) (s.at + n - 1) % n else (s.at + 1) % n;
    reveal(a);
}
fn reveal(a: *App) void {
    const s = &a.hunt;
    s.follow = true;
    if (place(a, s.at)) |p| if (s.folded.fetchRemove(found(a)[p.file].path)) |kv| a.gpa.free(kv.key);
}

/// Go to the chosen match in its file.
fn goTo(a: *App, glance: bool) !void {
    const p = place(a, a.hunt.at) orelse return;
    const f = found(a)[p.file];
    const m = f.matches[p.n];
    const path = try std.fs.path.join(a.gpa, &.{ a.root, f.path });
    defer a.gpa.free(path);
    if (glance) try a.glanceAt(path) else try a.openPath(path);
    a.focus = .code;
    const d = a.doc() orelse return;
    if (d.path == null or !std.mem.eql(u8, d.path.?, path)) return;
    // The file can be another one by now.
    const row = f.lines[m.row];
    const same = m.line < d.buf.lineCount() and m.col >= row.from and blk: {
        const want = row.text[@min(m.col - row.from, row.text.len)..@min(m.col - row.from + m.len, row.text.len)];
        const now = d.buf.read(d.buf.lineStart(m.line) + m.col, try a.frame.allocator().alloc(u8, want.len));
        break :blk std.mem.eql(u8, now, want);
    };
    a.jump(d, m.line, m.col, if (same or d.buf.indexing()) m.len else 0);
}

// ---- replacing -------------------------------------------------------------

/// Change the matches in one text. Returns how many.
fn change(a: *App, d: *Doc, only: ?Grep.Match) !usize {
    const f = &a.hunt.finder;
    const with = a.hunt.fields.getPtr(.with).buf.items;
    const s = d.buf.read(0, try a.frame.allocator().alloc(u8, d.buf.len()));
    const al = a.frame.allocator();
    var at: std.ArrayList(usize) = .empty;
    var sizes: std.ArrayList(u32) = .empty;
    var from: usize = 0;
    if (only) |m| {
        if (m.line >= d.buf.lineCount()) return 0;
        from = d.buf.lineStart(m.line) + m.col;
        if (from > s.len) return 0;
    }
    while (try f.q.find(s, from, true)) |m| {
        if (only != null and m.at != from) return 0;
        try at.append(al, m.at);
        try sizes.append(al, @intCast(m.end - m.at));
        from = m.end;
        if (only != null) break;
    }
    if (at.items.len == 0) return 0;
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(a.gpa);
    const ends = try al.alloc(usize, at.items.len);
    for (at.items, sizes.items, ends) |p, n, *e| {
        try f.becomes(d, .{ .at = p, .size = n }, with, &all);
        e.* = all.items.len;
    }
    const texts = try al.alloc([]const u8, at.items.len);
    for (texts, 0..) |*t, i| t.* = all.items[if (i == 0) 0 else ends[i - 1]..ends[i]];
    try d.replaceEach(at.items, sizes.items, 0, texts);
    return at.items.len;
}

fn hashOf(a: *App, d: *Doc) u64 {
    const buf = a.frame.allocator().alloc(u8, d.buf.len()) catch return 0;
    return std.hash.Wyhash.hash(0, d.buf.read(0, buf));
}

/// Save a file that has no tab, and wait for it.
fn finish(d: *Doc) !void {
    try d.save();
    if (d.job) |j| if (j.thread) |t| {
        t.join();
        j.thread = null;
    };
    if (d.pollSave()) |r| try r;
}

fn openDoc(a: *App, path: []const u8) ?*Doc {
    for (a.docs.items) |d| if (!d.asleep) if (d.path) |p| if (std.mem.eql(u8, p, path)) return d;
    return null;
}

fn replace(a: *App, everything: bool) !void {
    const s = &a.hunt;
    if (s.running) return a.say(false, "Wait until the search is done", .{});
    if (!s.finder.q.usable()) return;
    const one = place(a, s.at) orelse return;
    var batch: std.ArrayList(Old) = .empty;
    errdefer batch.deinit(a.gpa);
    var total: usize = 0;
    var failed: usize = 0;
    var changed: usize = 0;
    for (found(a), 0..) |f, i| {
        if (!everything and i != one.file) continue;
        const only: ?Grep.Match = if (everything) null else f.matches[one.n];
        const path = try std.fs.path.join(a.gpa, &.{ a.root, f.path });
        var kept = false;
        defer if (!kept) a.gpa.free(path);
        try batch.ensureUnusedCapacity(a.gpa, 1);
        if (openDoc(a, path)) |d| {
            // An open file is changed like by typing, and saved by its owner.
            if (d.binary or d.view == .notebook) {
                failed += 1;
                continue;
            }
            const n = try change(a, d, only);
            if (n == 0) continue;
            total += n;
            changed += 1;
            kept = true;
            batch.appendAssumeCapacity(.{ .path = path, .text = null, .version = d.version });
            continue;
        }
        const d = Doc.open(a.gpa, a.io, path) catch {
            failed += 1;
            continue;
        };
        defer d.destroy();
        if (d.binary or d.image != null or d.damaged()) {
            failed += 1;
            continue;
        }
        const before = try a.gpa.alloc(u8, d.buf.len());
        _ = d.buf.read(0, before);
        const n = change(a, d, only) catch 0;
        if (n == 0) {
            a.gpa.free(before);
            continue;
        }
        finish(d) catch {
            a.gpa.free(before);
            failed += 1;
            continue;
        };
        total += n;
        changed += 1;
        kept = true;
        batch.appendAssumeCapacity(.{ .path = path, .text = before, .hash = hashOf(a, d) });
    }
    if (batch.items.len > 0) {
        try s.undo.append(a.gpa, try batch.toOwnedSlice(a.gpa));
        // Some steps back are enough.
        if (s.undo.items.len > 20) freeBatch(a.gpa, s.undo.orderedRemove(0));
    }
    a.git.stale = true;
    if (failed > 0) a.say(true, "Replaced {d} in {d} files; {d} files could not be changed", .{ total, changed, failed }) else if (everything) a.say(false, "Replaced {d} in {d} file{s}. Ctrl+Z here takes it back", .{ total, changed, if (changed == 1) "" else "s" });
    try run(a);
}

fn undo(a: *App) !void {
    const s = &a.hunt;
    const b = s.undo.pop() orelse return a.say(false, "Nothing to undo", .{});
    defer freeBatch(a.gpa, b);
    var bad: usize = 0;
    for (b) |x| {
        if (x.text == null) {
            const d = openDoc(a, x.path);
            if (d == null or d.?.version != x.version or !(d.?.undo() catch false)) bad += 1;
            continue;
        }
        if (openDoc(a, x.path)) |d| if (d.dirty()) {
            bad += 1;
            continue;
        };
        const d = Doc.open(a.gpa, a.io, x.path) catch {
            bad += 1;
            continue;
        };
        defer d.destroy();
        // Not when something else has changed it since.
        if (hashOf(a, d) != x.hash) {
            bad += 1;
            continue;
        }
        d.replaceEach(&.{0}, &.{@intCast(d.buf.len())}, 0, &.{x.text.?}) catch {
            bad += 1;
            continue;
        };
        finish(d) catch {
            bad += 1;
        };
    }
    a.git.stale = true;
    _ = try a.checkDisk();
    if (bad > 0) a.say(true, "{d} of {d} files were changed since and stay as they are", .{ bad, b.len }) else a.say(false, "Took back the changes in {d} file{s}", .{ b.len, if (b.len == 1) "" else "s" });
    try run(a);
}

// ---- keyboard and mouse ----------------------------------------------------

pub fn typed(a: *App, t: []const u8) !void {
    const s = &a.hunt;
    if (s.on == null) {
        s.on = .query;
        s.fields.getPtr(.query).all = true;
    }
    try s.fields.getPtr(s.on.?).insert(a.gpa, t);
    if (s.on.? != .with) try again(a);
}

/// A command while this tab is in front. True when it was for it.
pub fn command(a: *App, c: ui.Cmd) !bool {
    const s = &a.hunt;
    const in: ?*ui.Input = if (s.on) |x| s.fields.getPtr(x) else null;
    switch (c) {
        .find, .grep => {
            s.on = .query;
            const q = s.fields.getPtr(.query);
            q.all = q.buf.items.len > 0;
        },
        .replace => {
            s.replacing = !s.replacing;
            s.on = if (s.replacing) .with else .query;
        },
        .find_next => step(a, false),
        .find_prev => step(a, true),
        .undo => try undo(a),
        .select_all => if (in) |x| {
            x.all = x.buf.items.len > 0;
        },
        .copy, .cut => if (in) |x| {
            if (x.all) try a.setClip(x.buf.items);
        },
        else => return false,
    }
    return true;
}

/// True when the key was used.
pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    const s = &a.hunt;
    if (mods.alt and !mods.ctrl and !mods.shift) {
        switch (code) {
            'c' => try click(a, .case),
            'w' => try click(a, .word),
            'r' => try click(a, .regex),
            key.enter => try goTo(a, false),
            else => return false,
        }
        return true;
    }
    if (code == key.escape) {
        if (s.on != null and count(a) > 0) s.on = null else s.on = .query;
        return true;
    }
    if (s.on) |on| {
        switch (code) {
            key.enter => if (on == .with) try replace(a, mods.ctrl) else if (a.hunt.grep == null) try again(a) else step(a, mods.shift),
            key.down => if (count(a) > 0) {
                s.on = null;
                reveal(a);
            },
            key.up => {},
            key.tab => {
                var list: [4]Field = undefined;
                var n: usize = 0;
                for ([_]Field{ .query, .with, .only, .except }) |f| if (f == .query or (f == .with and s.replacing) or (f != .with and s.filters)) {
                    list[n] = f;
                    n += 1;
                };
                const i = std.mem.findScalar(Field, list[0..n], on) orelse 0;
                s.on = list[if (mods.shift) (i + n - 1) % n else (i + 1) % n];
            },
            else => {
                const ours = code == key.left or code == key.right or code == key.home or code == key.end or code == key.backspace or code == key.delete;
                if (!ours or mods.alt) return false;
                const had = s.fields.getPtr(on).buf.items.len;
                _ = s.fields.getPtr(on).press(code, mods);
                if (had != s.fields.getPtr(on).buf.items.len and on != .with) try again(a);
            },
        }
        return true;
    }
    if (!mods.none() and !(mods.shift and code == key.enter)) return false;
    const p = place(a, s.at);
    switch (code) {
        key.down => step(a, false),
        key.up => if (s.at == 0) {
            s.on = .query;
        } else step(a, true),
        key.enter => try goTo(a, false),
        key.page_down, key.page_up => {
            const n = count(a);
            if (n > 0) s.at = if (code == key.page_up) s.at -| 10 else @min(s.at + 10, n - 1);
            reveal(a);
        },
        key.home, key.end => {
            s.at = if (code == key.home) 0 else count(a) -| 1;
            reveal(a);
        },
        key.left, key.right => if (p) |x| {
            const is = s.folded.contains(found(a)[x.file].path);
            if (is == (code == key.right)) try click(a, .{ .fold = x.file });
        },
        key.tab => s.on = .query,
        else => return false,
    }
    return true;
}

pub fn click(a: *App, x: Act) !void {
    const s = &a.hunt;
    const f = &s.finder;
    switch (x) {
        .nothing => {},
        .field => |w| {
            s.on = w;
            const in = s.fields.getPtr(w);
            in.all = a.click.n == 2 and in.buf.items.len > 0;
        },
        .case, .word, .regex => {
            switch (x) {
                .case => f.exact = f.ignores(s.fields.getPtr(.query).buf.items),
                .word => f.word = !f.word,
                else => f.regex = !f.regex,
            }
            try again(a);
        },
        .filters => {
            s.filters = !s.filters;
            s.on = if (s.filters) .only else .query;
            if (s.fields.getPtr(.only).buf.items.len + s.fields.getPtr(.except).buf.items.len > 0) try again(a);
        },
        .replacing => _ = try command(a, .replace),
        .ignored => {
            s.ignored = !s.ignored;
            try again(a);
        },
        .next => step(a, false),
        .back => step(a, true),
        .fold => |i| {
            if (i >= found(a).len) return;
            const p = found(a)[i].path;
            if (s.folded.fetchRemove(p)) |kv| a.gpa.free(kv.key) else {
                const own = try a.gpa.dupe(u8, p);
                errdefer a.gpa.free(own);
                try s.folded.put(a.gpa, own, {});
            }
        },
        .fold_all => {
            const some = s.folded.count() > 0;
            s.unfold(a.gpa);
            if (!some) for (0..found(a).len) |i| try click(a, .{ .fold = i });
            s.y = 0;
        },
        .open => |i| {
            const p = place(a, s.at);
            if (p == null or p.?.file != i) {
                s.at = 0;
                for (found(a)[0..@min(i, found(a).len)]) |q| s.at += q.matches.len;
            }
            try goTo(a, false);
        },
        .line => |w| {
            if (w.file >= found(a).len) return;
            // The match nearest to the mouse, on this line or after it.
            var n: usize = 0;
            for (found(a)[0..w.file]) |q| n += q.matches.len;
            const list = found(a)[w.file].matches;
            const at = for (list, 0..) |m, i| {
                if (m.row >= w.row) break i;
            } else list.len - 1;
            s.on = null;
            s.at = n + at;
            if (a.ctrl or a.click.n == 2) try goTo(a, a.click.n != 2);
        },
        .one => try replace(a, false),
        .all => try replace(a, true),
    }
}

pub fn pointer(a: *const App, x: Act) []const u8 {
    return switch (x) {
        .nothing => "default",
        .field => "text",
        .line => if (a.ctrl) "pointer" else "default",
        else => "pointer",
    };
}

// ---- drawing ---------------------------------------------------------------

/// Heights in lines of code: the name of a file, and the space between two
/// places in it.
const head_rows = 2;

fn heightOf(s: *const State, f: Grep.Found) usize {
    if (s.folded.contains(f.path)) return head_rows;
    var n: usize = head_rows + f.lines.len;
    for (f.lines) |l| n += @intFromBool(l.gap);
    return n;
}

pub fn draw(a: *App, b: Box) void {
    const g = &a.g;
    if (!g.ready(a)) return;
    const r = a.toEdge(b);
    a.hitRect(r, .{ .hunt = .nothing });
    g.lower(true);
    defer g.lower(false);
    g.clip = r;
    defer g.clip = gui.everywhere;
    const y = bar(a, r);
    const view: Rect = .{ .x = r.x, .y = y, .w = r.w, .h = r.bottom() - y };
    const list = found(a);
    if (list.len == 0) return empty(a, view);
    results(a, view, list);
}

fn empty(a: *App, r: Rect) void {
    const s = &a.hunt;
    const u = window.unit(a);
    const size = window.textSize(a);
    const g = &a.g;
    const mid = r.y + r.h * 0.36;
    const dim = a.th.bg.mix(a.th.fg, 0.62);
    const title, const more = if (s.finder.q.wrong) |w| .{ "Not a Valid Pattern", w } //
        else if (a.hunt.grep == null) .{ "Search All Files", "Type to look for text in every file of the project." } //
        else if (s.running) .{ "Searching…", "" } //
        else .{ "No Results", if (s.ignored or a.git.state != .ready) "Nothing in this project fits the search." else "Files that git ignores are left out; a button beside the file patterns adds them." };
    _ = g.text(a, .ui, size * 1.1, .{ .x = r.x, .y = mid, .w = r.w, .h = 26 * u }, .center, a.th.fg, title);
    _ = g.text(a, .ui, size * 0.9, .{ .x = r.x + 10 * u, .y = mid + 28 * u, .w = r.w - 20 * u, .h = 22 * u }, .center, dim, more);
}

/// The bar at the top. Returns where it ends.
fn bar(a: *App, r: Rect) f32 {
    const s = &a.hunt;
    const f = a.th;
    const g = &a.g;
    const u = window.unit(a);
    const size = window.textSize(a);
    const h = search.lineHeight(a);
    const gap = search.gap(a);
    const b = @round(26 * u);
    const high: f32 = 1 + @as(f32, @floatFromInt(@intFromBool(s.filters))) + @as(f32, @floatFromInt(@intFromBool(s.replacing)));
    const whole: Rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = high * h + (high + 1) * gap };
    if (!f.glass) g.shape(whole, 0, f.bg);
    g.shape(.{ .x = r.x, .y = whole.bottom() - 1, .w = r.w, .h = 1 }, 0, f.border);
    var y = r.y + gap;
    const n = count(a);
    const wrong = s.finder.q.wrong != null;
    const full = if (a.hunt.grep) |x| x.full.load(.monotonic) else false;
    const total = a.print("{d}/{d}{s}{s}", .{ if (n == 0) 0 else @min(s.at + 1, n), n, if (full) "+" else "", if (s.running) "…" else "" });
    const count_w = @max(@ceil(g.width(.ui, size * 0.9, total)), 60 * u) + 12 * u;
    // From the left: fold all, the field, and what is right of it.
    const none = n == 0 and !s.running and a.hunt.grep != null;
    search.button(a, .{ .x = r.x + 6 * u, .y = y + (h - b) / 2, .w = b, .h = b }, if (s.folded.count() > 0) .up_down else .collapse, false, .{ .hunt = .fold_all });
    const x0 = r.x + 6 * u + b + 5 * u;
    const roomy = r.w > 420 * u;
    const tools = if (roomy) 4 * b + 20 * u + count_w else 8 * u;
    const query: Rect = .{ .x = x0, .y = y, .w = r.right() - tools - x0, .h = h };
    search.field(a, query, s.fields.getPtr(.query), focused(a, .query), "Search all files…", .{ .hunt = .{ .field = .query } }, if (wrong) f.failure else null, if (none or wrong) f.failure else f.fg, 3 * b);
    const ignores = s.finder.exact orelse (s.fields.getPtr(.query).buf.items.len > 0 and !s.finder.q.nocase);
    search.toggle(a, .{ .x = query.right() - 3 * b - 3 * u, .y = y + (h - b) / 2, .w = b, .h = b }, "Aa", ignores, .{ .hunt = .case }, false);
    search.toggle(a, .{ .x = query.right() - 2 * b - 3 * u, .y = y + (h - b) / 2, .w = b, .h = b }, "wd", s.finder.word, .{ .hunt = .word }, true);
    search.toggle(a, .{ .x = query.right() - b - 3 * u, .y = y + (h - b) / 2, .w = b, .h = b }, ".*", s.finder.regex, .{ .hunt = .regex }, false);
    if (roomy) {
        var x = query.right() + 5 * u;
        for ([_]struct { gui.Sym, Act, bool }{ .{ .filter, .filters, s.filters }, .{ .replace, .replacing, s.replacing } }) |t| {
            search.button(a, .{ .x = x, .y = y + (h - b) / 2, .w = b, .h = b }, t[0], t[2], .{ .hunt = t[1] });
            x += b;
        }
        x += 4 * u;
        g.shape(.{ .x = @round(x), .y = y + h * 0.22, .w = 1, .h = h * 0.56 }, 0, f.border);
        x += 5 * u;
        for ([_]struct { gui.Sym, Act }{ .{ .left, .back }, .{ .right, .next } }) |t| {
            search.button(a, .{ .x = x, .y = y + (h - b) / 2, .w = b, .h = b }, t[0], false, .{ .hunt = t[1] });
            x += b;
        }
        _ = g.text(a, .ui, size * 0.9, .{ .x = x + 5 * u, .y = y, .w = count_w, .h = h }, .left, if (none) f.failure else f.bg.mix(f.fg, 0.6), total);
    }
    if (s.replacing) {
        y += h + gap;
        const with: Rect = .{ .x = x0, .y = y, .w = query.w, .h = h };
        search.field(a, with, s.fields.getPtr(.with), focused(a, .with), "Replace in project…", .{ .hunt = .{ .field = .with } }, null, f.fg, if (roomy) 0 else 2 * b);
        const x = if (roomy) with.right() + 5 * u else with.right() - 2 * b - 3 * u;
        search.button(a, .{ .x = x, .y = y + (h - b) / 2, .w = b, .h = b }, .replace_next, false, .{ .hunt = .one });
        search.button(a, .{ .x = x + b, .y = y + (h - b) / 2, .w = b, .h = b }, .replace_all, false, .{ .hunt = .all });
    }
    if (s.filters) {
        y += h + gap;
        const half = @round((query.w - 6 * u) / 2);
        for ([_]Field{ .only, .except }, 0..) |w, i| {
            const at: Rect = .{ .x = x0 + @as(f32, @floatFromInt(i)) * (half + 6 * u), .y = y, .w = half, .h = h };
            search.field(a, at, s.fields.getPtr(w), focused(a, w), if (w == .only) "Include: e.g. src/**/*.zig" else "Exclude: e.g. vendor/*, *.lock", .{ .hunt = .{ .field = w } }, null, f.fg, 0);
        }
        if (roomy) search.button(a, .{ .x = query.right() + 5 * u, .y = y + (h - b) / 2, .w = b, .h = b }, .file_ignored, s.ignored, .{ .hunt = .ignored });
    }
    return whole.bottom();
}
fn focused(a: *const App, w: Field) bool {
    return a.focus == .code and a.hunt.on == w;
}

fn results(a: *App, r: Rect, list: []const Grep.Found) void {
    const s = &a.hunt;
    const f = a.th;
    const g = &a.g;
    const u = window.unit(a);
    const size = a.codeSize() orelse return;
    const ch = @max(@round(size * a.set.lineHeight()), 6);
    const cw = g.width(.code, size, "0");
    const slim = 12 * u;
    var rows: usize = 0;
    var digits: usize = 3;
    for (list) |x| {
        rows += heightOf(s, x);
        if (x.lines.len > 0) digits = @max(digits, std.math.log10_int(x.lines[x.lines.len - 1].no + 1) + 1);
    }
    const total = @as(f32, @floatFromInt(rows)) * ch + r.h * 0.5;
    s.at = @min(s.at, count(a) -| 1);
    const now = place(a, s.at);
    if (s.follow) if (now) |p| {
        var y: f32 = 0;
        for (list[0..p.file]) |x| y += @as(f32, @floatFromInt(heightOf(s, x))) * ch;
        const x = list[p.file];
        const row = x.matches[p.n].row;
        var n: usize = head_rows + row;
        for (x.lines[0 .. row + 1]) |l| n += @intFromBool(l.gap);
        y += @as(f32, @floatFromInt(n)) * ch;
        // Under the name of the file, which stays at the top.
        if (y < s.y + 3 * ch or y + 2 * ch > s.y + r.h) s.y = y - r.h * 0.4;
        s.follow = false;
    };
    s.y = std.math.clamp(s.y, 0, @max(total - r.h, 0));
    const numbers = r.x + @as(f32, @floatFromInt(digits + 2)) * cw + 8 * u;
    const text_x = numbers + 3 * cw;
    const right = r.right() - slim;
    var y = r.y - @round(s.y);
    const in: Rect = .{ .x = r.x, .y = r.y, .w = r.w - slim, .h = r.h };
    for (list, 0..) |x, i| {
        const h = @as(f32, @floatFromInt(heightOf(s, x))) * ch;
        defer y += h;
        if (y > r.bottom()) break;
        if (y + h < r.y) continue;
        const folded = s.folded.contains(x.path);
        // The name of the file stays in view while its lines go by.
        const head: Rect = .{ .x = r.x, .y = @min(@max(y, r.y), y + h - head_rows * ch), .w = in.w, .h = head_rows * ch };
        if (!folded) {
            g.clip = .{ .x = r.x, .y = @max(r.y, head.bottom()), .w = in.w, .h = @max(r.bottom() - @max(r.y, head.bottom()), 0) };
            lines(a, x, i, if (now != null and now.?.file == i) now.?.n else null, y + head_rows * ch, ch, size, numbers, text_x, right);
            g.clip = r;
        }
        g.clip = in;
        header(a, head, x, i, folded, size, ch);
        g.clip = r;
    }
    g.shape(.{ .x = right, .y = r.y, .w = 1, .h = r.h }, 0, f.border);
    if (total > r.h) slider(a, .{ .x = right + 1, .y = r.y, .w = slim - 1, .h = r.h }, s.y, r.h, total, .hunt);
}

fn header(a: *App, r: Rect, x: Grep.Found, i: usize, folded: bool, size: f32, ch: f32) void {
    const f = a.th;
    const g = &a.g;
    const u = window.unit(a);
    const at: Rect = .{ .x = r.x + 6 * u, .y = @round(r.y + ch * 0.22), .w = r.w - 12 * u, .h = @round(r.h - ch * 0.44) };
    // Not see-through, as lines go by under it.
    const fill = (if (f.glass) f.bg.mix(f.card, 0.5) else f.bg).mix(f.fg, 0.12);
    const over = a.hovered(.{ .hunt = .{ .fold = i } });
    g.shape(at, 5 * u, fill.alpha(1).mix(f.fg, if (over) 0.04 else 0));
    a.hitRect(at, .{ .hunt = .{ .fold = i } });
    g.sym(a, if (folded) .right else .down, .{ .x = at.x + 15 * u, .y = at.y, .w = 24 * u, .h = at.h }, 17 * u, f.fg);
    const big = @min(size, window.textSize(a) * 1.3);
    var x0 = at.x + 52 * u;
    const base = std.fs.path.basename(x.path);
    if (a.showIcons()) {
        const n = @round(big);
        const box: Rect = .{ .x = x0, .y = at.y, .w = n, .h = at.h };
        if (g.fileIcon(a, base, null, @intFromFloat(n))) |c| g.picture(c, box.x, box.y + (box.h - n) / 2) else {
            const kind = App.symbolOf(base);
            g.sym(a, kind[0], box, n, .hex(kind[1]));
        }
        x0 += n + 7 * u;
    }
    const keys = "Alt-Enter";
    const ow = g.width(.ui, big * 0.9, "Open File");
    const kw = g.width(.ui, big * 0.9, keys);
    var end = at.right() - 14 * u;
    if (at.w > 520 * u) {
        const go: Rect = .{ .x = end - ow - kw - 18 * u, .y = at.y + 4 * u, .w = ow + kw + 22 * u, .h = at.h - 8 * u };
        if (a.hovered(.{ .hunt = .{ .open = i } })) g.shape(go, 4 * u, fill.mix(f.fg, 0.14));
        _ = g.text(a, .ui, big * 0.9, .{ .x = go.x + 5 * u, .y = at.y, .w = ow + 2, .h = at.h }, .left, f.fg, "Open File");
        _ = g.text(a, .ui, big * 0.9, .{ .x = go.x + ow + 13 * u, .y = at.y, .w = kw + 2, .h = at.h }, .left, f.bg.mix(f.fg, 0.6), keys);
        a.hitRect(go, .{ .hunt = .{ .open = i } });
        end = go.x - 8 * u;
    }
    const name = @import("../git/changes.zig").nameColor(a, a.print("{s}/{s}", .{ a.root, x.path }), false) orelse f.fg;
    x0 += g.text(a, .ui, big, .{ .x = x0, .y = at.y, .w = end - x0, .h = at.h }, .left, name, base) + 10 * u;
    if (std.fs.path.dirname(x.path)) |d| if (end - x0 > 40 * u) {
        _ = g.text(a, .ui, big * 0.85, .{ .x = x0, .y = at.y, .w = end - x0, .h = at.h }, .left, f.bg.mix(f.fg, 0.6), a.print("{s}/", .{d}));
    };
}

fn lines(a: *App, x: Grep.Found, i: usize, chosen: ?usize, y0: f32, ch: f32, size: f32, numbers: f32, text_x: f32, right: f32) void {
    const f = a.th;
    const g = &a.g;
    const view = g.clip;
    const lang = syntax.detect(x.path, if (x.lines.len > 0 and x.lines[0].no == 0) x.lines[0].text else "");
    var state: syntax.State = .{};
    var kinds: [500]syntax.Kind = undefined;
    var y = y0;
    var m: usize = 0;
    for (x.lines, 0..) |l, row| {
        if (l.gap) {
            state = .{};
            const mid = @round(y + ch / 2);
            if (mid > view.y) g.shape(.{ .x = view.x, .y = mid, .w = view.w, .h = 1 }, 0, f.border);
            y += ch;
        }
        defer y += ch;
        if (y > view.bottom()) return;
        const t = l.text[0..@min(l.text.len, kinds.len)];
        state = syntax.line(lang, state, t, &kinds);
        const first = m;
        while (m < x.matches.len and x.matches[m].row == row) m += 1;
        if (y + ch < view.y) continue;
        const line: Rect = .{ .x = view.x, .y = y, .w = view.w, .h = ch };
        const top = @max(y, view.y);
        const act: ui.Act = .{ .hunt = .{ .line = .{ .file = i, .row = @intCast(row) } } };
        if (@min(line.bottom(), view.bottom()) > top) a.hitRect(.{ .x = line.x, .y = top, .w = line.w, .h = @min(line.bottom(), view.bottom()) - top }, act);
        var on = false;
        for (x.matches[first..m], first..) |q, n| {
            const from = @min(q.col -| l.from, t.len);
            const to = @min(q.col + q.len -| l.from, t.len);
            const at = text_x + width(a, size, t[0..from]);
            const box: Rect = .{ .x = at, .y = y, .w = @max(width(a, size, t[from..to]), 2), .h = ch };
            const mine = chosen != null and chosen.? == n;
            on = on or mine;
            g.shape(box, 2, f.match.alpha(1));
            if (mine) {
                const k = window.unit(a);
                for ([_]Rect{
                    .{ .x = box.x, .y = box.y, .w = box.w, .h = k },
                    .{ .x = box.x, .y = box.bottom() - k, .w = box.w, .h = k },
                    .{ .x = box.x, .y = box.y, .w = k, .h = box.h },
                    .{ .x = box.right() - k, .y = box.y, .w = k, .h = box.h },
                }) |e| g.shape(e, 0, f.warn);
            }
        }
        _ = g.text(a, .code, size, .{ .x = view.x, .y = y, .w = numbers - view.x, .h = ch }, .right, if (on) f.fg else f.number, a.print("{d}", .{l.no + 1}));
        var at = text_x;
        var p: usize = 0;
        while (p < t.len and at < right) {
            var e = p + 1;
            while (e < t.len and (t[e] & 0xc0 == 0x80 or kinds[e] == kinds[p])) e += 1;
            const part = shown(a, t[p..e]);
            const w = g.width(.code, size, part);
            if (std.mem.trim(u8, part, " ").len > 0) _ = g.text(a, if (a.codeStyle(kinds[p]).italic) .italic else .code, size, .{ .x = at, .y = y, .w = right - at, .h = ch }, .left, f.kinds[@backingInt(kinds[p])], part);
            at += w;
            p = e;
        }
    }
}
/// Tabs as spaces.
fn shown(a: *App, s: []const u8) []const u8 {
    if (std.mem.findScalar(u8, s, '\t') == null) return s;
    return std.mem.replaceOwned(u8, a.frame.allocator(), s, "\t", "        "[0..@intCast(std.math.clamp(a.set.tab_size, 1, 8))]) catch s;
}
fn width(a: *App, size: f32, s: []const u8) f32 {
    return a.g.width(.code, size, shown(a, s));
}
