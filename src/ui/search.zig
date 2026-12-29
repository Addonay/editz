//! The bar to find and replace, under the tabs, for one file or all cells of
//! a notebook.
const std = @import("std");
const view = @import("../preview/view.zig");
const ui = @import("ui.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const notebook = @import("../notebook/notebook.zig");
const Finder = @import("../text/finder.zig").Finder;
const Doc = @import("../text/doc.zig").Doc;
const App = ui.App;
const Box = ui.Box;
const Rect = canvas.Rect;

pub const Act = enum { case, word, regex, within, every, replace };

const Hit = struct { cell: usize, at: usize, size: usize };

pub const State = struct {
    /// Matches in the cells of a notebook, in order.
    hits: std.ArrayList(Hit) = .empty,
    /// What `hits` were found in.
    key: u64 = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.hits.deinit(gpa);
    }
};

/// The notebook that is searched as a whole.
pub fn book(a: *App) ?*notebook.Notebook {
    const d = a.file() orelse return null;
    if (d.view != .notebook) return null;
    const n = notebook.of(a, d) catch return null;
    return if (n.broken == null) n else null;
}

/// Whether the file in front can be searched.
pub fn possible(a: *App) bool {
    const d = a.file() orelse return false;
    return d.image == null and d.view != .changes and (d.view != .preview or view.front(a) != null);
}

/// Look through the cells again if one has changed.
pub fn look(a: *App, n: *notebook.Notebook) !void {
    const s = &a.search;
    const f = &a.finder;
    var h: std.hash.Wyhash = .init(3);
    h.update(f.q.needle.items);
    h.update(&.{ @intFromBool(f.q.nocase), @intFromBool(f.q.word), @intFromBool(f.q.regex != null) });
    for (n.cells.items) |c| h.update(std.mem.asBytes(&[_]u64{ c.doc.uid, c.doc.version }));
    const now = h.final();
    if (now == s.key) return;
    s.key = now;
    s.hits.clearRetainingCapacity();
    for (n.cells.items, 0..) |c, i| {
        const buf = try a.gpa.alloc(u8, c.doc.buf.len());
        defer a.gpa.free(buf);
        const t = c.doc.buf.read(0, buf);
        var from: usize = 0;
        while (try f.q.find(t, from, true)) |m| {
            try s.hits.append(a.gpa, .{ .cell = i, .at = m.at, .size = m.end - m.at });
            from = m.end;
        }
    }
}

/// Where the cursor is in the notebook, as the number of the hit there or the
/// one that comes next.
fn place(a: *App, n: *notebook.Notebook, past: bool) usize {
    const pos = if (n.sel < n.cells.items.len and n.editing) n.cells.items[n.sel].doc.main().lo() + @intFromBool(past) else 0;
    const list = a.search.hits.items;
    for (list, 0..) |h, i| if (h.cell > n.sel or (h.cell == n.sel and h.at >= pos)) return i;
    return list.len;
}

fn visit(n: *notebook.Notebook, h: Hit) void {
    if (n.current()) |c| c.doc.select(.at(c.doc.main().head));
    n.sel = h.cell;
    n.editing = true;
    n.seek = true;
    const d = n.cells.items[h.cell].doc;
    d.select(.{ .anchor = h.at, .head = h.at + h.size });
    d.reveal = .center;
}

/// Go to another match of the notebook.
pub fn step(a: *App, n: *notebook.Notebook, how: enum { here, next, back }) !void {
    try look(a, n);
    const list = a.search.hits.items;
    if (list.len == 0) return;
    const on = if (n.current()) |c| n.editing and !c.doc.main().empty() else false;
    const i = place(a, n, how == .next and on);
    visit(n, list[
        switch (how) {
            .here, .next => i % list.len,
            .back => (i + list.len - 1) % list.len,
        }
    ]);
}

/// The match that is selected, if one is.
fn current(a: *App) ?struct { d: *Doc, m: Finder.Match } {
    const d = a.doc() orelse return null;
    const s = d.main();
    if (s.empty()) return null;
    if (book(a)) |n| {
        look(a, n) catch return null;
        const i = place(a, n, false);
        if (i >= a.search.hits.items.len) return null;
        const h = a.search.hits.items[i];
        if (h.cell != n.sel or h.at != s.lo() or h.size != s.hi() - s.lo()) return null;
        return .{ .d = d, .m = .{ .at = h.at, .size = h.size } };
    }
    if (!a.finder.fresh(d)) return null;
    const i = a.finder.rank(s.lo()) orelse return null;
    const m = a.finder.nth(i - 1);
    return if (m.size == s.hi() - s.lo()) .{ .d = d, .m = m } else null;
}

pub fn replaceOne(a: *App) !void {
    // It takes a finished scan to know the match.
    if (book(a) == null) if (a.doc()) |d| if (a.finder.fresh(d)) while (a.finder.scanning()) try a.finder.step(a.scan);
    if (current(a)) |x| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a.gpa);
        try a.finder.becomes(x.d, x.m, a.replace_in.buf.items, &out);
        x.d.select(.{ .anchor = x.m.at, .head = x.m.at + x.m.size });
        try x.d.insert(.none, &.{out.items});
        if (a.finder.within) |*w| w[1] = @max(w[1] + out.items.len -| x.m.size, w[0]);
    }
    try a.step(false);
}

fn replaceIn(a: *App, d: *Doc, at: []const usize, sizes: []const u32) !void {
    const with = a.replace_in.buf.items;
    if (a.finder.q.regex == null) return d.replaceEach(at, &.{}, a.finder.q.needle.items.len, &.{with});
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(a.gpa);
    const ends = try a.gpa.alloc(usize, at.len);
    defer a.gpa.free(ends);
    for (at, sizes, ends) |p, n, *e| {
        try a.finder.becomes(d, .{ .at = p, .size = n }, with, &all);
        e.* = all.items.len;
    }
    const texts = try a.gpa.alloc([]const u8, at.len);
    defer a.gpa.free(texts);
    for (texts, 0..) |*t, i| t.* = all.items[if (i == 0) 0 else ends[i - 1]..ends[i]];
    try d.replaceEach(at, sizes, 0, texts);
}

pub fn replaceAll(a: *App) !void {
    const f = &a.finder;
    if (!f.q.usable()) return;
    if (book(a)) |n| {
        try look(a, n);
        const list = a.search.hits.items;
        var i: usize = 0;
        while (i < list.len) {
            var e = i;
            while (e < list.len and list[e].cell == list[i].cell) e += 1;
            const at = try a.gpa.alloc(usize, e - i);
            defer a.gpa.free(at);
            const sizes = try a.gpa.alloc(u32, e - i);
            defer a.gpa.free(sizes);
            for (list[i..e], at, sizes) |h, *p, *s| {
                p.* = h.at;
                s.* = @intCast(h.size);
            }
            try replaceIn(a, n.cells.items[list[i].cell].doc, at, sizes);
            i = e;
        }
        a.say(false, "Replaced {d} matches", .{list.len});
        return look(a, n);
    }
    const d = a.doc() orelse return;
    if (!f.fresh(d)) try a.research(false);
    // Finish the scan here: the result must cover the whole text.
    while (f.scanning()) try f.step(a.scan);
    const all = try f.all(a.gpa);
    defer all.free(a.gpa);
    const before = d.buf.len();
    try replaceIn(a, d, all.at, all.size);
    if (f.within) |*w| w[1] = @max(w[1] + d.buf.len() -| before, w[0]);
    if (f.full) a.say(true, "Replaced the first {d} matches; there are more, so run it again", .{all.at.len}) else a.say(false, "Replaced {d} matches", .{all.at.len});
    try a.research(false);
}

/// A button of the bar, or its key.
pub fn act(a: *App, x: Act) !void {
    const f = &a.finder;
    if (view.front(a) != null and (x == .replace or x == .within or x == .every)) return a.say(false, "Show the text first; Escape goes there", .{});
    switch (x) {
        .case => f.exact = f.ignores(a.find_in.buf.items),
        .word => f.word = !f.word,
        .regex => f.regex = !f.regex,
        .replace => {
            a.p.replacing = !a.p.replacing;
            a.focus = if (a.p.replacing) .replace else .find;
            return;
        },
        .within => {
            const d = a.doc() orelse return;
            if (f.within != null) f.within = null else {
                const s = if (a.drag_from.empty()) d.main() else a.drag_from;
                if (book(a) != null) return a.say(false, "A notebook is searched as a whole", .{});
                if (s.empty() or s.hi() > d.buf.len()) return a.say(false, "Select some text first, then look only there", .{});
                f.within = .{ s.lo(), s.hi() };
            }
        },
        .every => return selectAll(a),
    }
    if (a.focus != .replace) a.focus = .find;
    try a.research(true);
}

/// A cursor at every match.
fn selectAll(a: *App) !void {
    if (book(a) != null) return a.say(false, "Cursors can only be in one cell; use Ctrl+Shift+L inside it", .{});
    const d = a.doc() orelse return;
    if (d.view != .text) return;
    const f = &a.finder;
    if (!f.fresh(d)) try a.research(false);
    while (f.scanning()) try f.step(a.scan);
    const n = f.count();
    if (n == 0) return;
    if (n > 10_000) return a.say(true, "{d} are too many cursors; Replace all has no limit", .{n});
    const here = d.main().lo();
    var main_at: usize = 0;
    for (0..n) |i| {
        const m = f.nth(i);
        if (m.at <= here) main_at = i;
    }
    // The one that was selected stays in view.
    const first = f.nth(main_at);
    d.select(.{ .anchor = first.at, .head = first.at + first.size });
    for (0..n) |i| if (i != main_at) {
        const m = f.nth(i);
        try d.sels.append(d.gpa, .{ .anchor = m.at, .head = m.at + m.size });
    };
    d.normalize();
    a.focus = .code;
}

/// The keys of the bar, as in Zed. True when it was one.
pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    if (!mods.alt or mods.shift) return false;
    const x: Act = switch (code) {
        'c' => .case,
        'w' => .word,
        'r' => .regex,
        term.key.enter => if (a.focus == .find) .every else return false,
        'l' => .within,
        else => return false,
    };
    if (mods.ctrl) return false;
    try act(a, x);
    return true;
}

// ---- drawing ---------------------------------------------------------------

fn lineHeight(a: *App) f32 {
    return @round(32 * window.unit(a));
}
fn gap(a: *App) f32 {
    return @round(7 * window.unit(a));
}

/// The rows of cells that the bar takes.
pub fn height(a: *App) i32 {
    const wrong = a.finder.q.wrong != null;
    if (!a.g.ready(a)) return 2 + @as(i32, @intFromBool(a.p.replacing)) + @as(i32, @intFromBool(wrong));
    const lines: f32 = if (a.p.replacing) 2 else 1;
    const h = lines * lineHeight(a) + (lines + 1) * gap(a) + (if (wrong) window.textSize(a) * 1.4 else 0);
    return @intFromFloat(@ceil(h / a.t.ch - 0.05));
}

fn counted(a: *App) struct { text: []const u8, none: bool } {
    const page = view.front(a) != null;
    const f = &a.finder;
    if (a.find_in.buf.items.len == 0 or f.q.wrong != null) return .{ .text = "0/0", .none = false };
    if (page) {
        view.find(a, &a.p.page);
        const all = a.p.page.hits.len;
        return .{ .text = a.print("{d}/{d}", .{ view.rank(&a.p.page), all }), .none = all == 0 };
    }
    const d = a.doc() orelse return .{ .text = "", .none = false };
    if (book(a)) |n| {
        look(a, n) catch {};
        const all = a.search.hits.items.len;
        const at = if (current(a) != null) place(a, n, false) + 1 else 0;
        return .{ .text = a.print("{d}/{d}", .{ at, all }), .none = all == 0 };
    }
    const n = f.count();
    if (!f.fresh(d)) return .{ .text = "…", .none = false };
    if (f.scanning()) return .{ .text = a.print("{d}… {d}%", .{ n, 100 * (if (f.phase == .after) f.pos - f.origin else d.buf.len() - f.origin + f.pos) / @max(d.buf.len(), 1) }), .none = false };
    return .{ .text = a.print("{d}/{d}{s}", .{ f.rank(d.main().lo()) orelse 0, n, if (f.full) "+" else "" }), .none = n == 0 };
}

const Toggle = struct { act: Act, text: []const u8 };
const toggles = [_]Toggle{ .{ .act = .case, .text = "Aa" }, .{ .act = .word, .text = "wd" }, .{ .act = .regex, .text = ".*" } };

fn isOn(a: *App, x: Act) bool {
    const f = &a.finder;
    return switch (x) {
        .case => f.exact orelse (a.find_in.buf.items.len > 0 and !f.q.nocase),
        .word => f.word,
        .regex => f.regex,
        .within => f.within != null,
        .replace => a.p.replacing,
        .every => false,
    };
}

pub fn draw(a: *App, b: Box) void {
    if (!a.g.ready(a)) return plain(a, b);
    const f = a.th;
    const g = &a.g;
    const s = window.unit(a);
    const size = window.textSize(a);
    const r = a.toEdge(b);
    a.hitRect(r, .block);
    g.lower(true);
    defer g.lower(false);
    g.clip = r;
    defer g.clip = gui.everywhere;
    g.shape(r, 0, f.bg);
    g.shape(.{ .x = r.x, .y = r.bottom() - 1, .w = r.w, .h = 1 }, 0, f.border);
    const side = @round(8 * s);
    const h = lineHeight(a);
    const y = r.y + gap(a);
    const c = counted(a);
    const step_w = @round(26 * s);
    // From the right: close, count, arrows, a line, three buttons.
    const count_w = @max(@ceil(g.width(.ui, size * 0.9, c.text)), @round(36 * s)) + 8 * s;
    const tools = 3 * step_w + 9 * s + 2 * step_w + count_w + step_w;
    const roomy = r.w > tools + 160 * s;
    const right = r.right() - side;
    // Pages cannot be changed.
    const page = view.front(a) != null;
    const less = if (page) 3 * step_w + 9 * s else 0;
    const query: Rect = .{ .x = r.x + side, .y = y, .w = right - (r.x + side) - (if (roomy) tools - less + 6 * s else 0), .h = h };
    const wrong = a.finder.q.wrong;
    field(a, query, &a.find_in, a.focus == .find, "Search…", .find_field, if (wrong != null) f.failure else null, if (c.none) f.failure else f.fg, 3 * step_w);
    var x = query.right() - 3 * step_w - 3 * s;
    for (toggles) |t| {
        const at: Rect = .{ .x = x, .y = y + (h - step_w) / 2, .w = step_w, .h = step_w };
        const on = isOn(a, t.act);
        const over = a.hovered(.{ .find = t.act });
        if (on or over) g.shape(at.inset(1), 4 * s, f.bg.mix(f.fg, if (on) 0.16 else 0.09));
        const ink = if (on) f.accent else if (over) f.fg else f.bg.mix(f.fg, 0.8);
        const n = g.width(.bold, size * 0.82, t.text);
        _ = g.text(a, .bold, size * 0.82, .{ .x = at.x - 4, .y = at.y - @as(f32, if (t.act == .word) s else 0), .w = at.w + 8, .h = at.h }, .center, ink, t.text);
        if (t.act == .word) g.shape(.{ .x = @round(at.x + (at.w - n) / 2), .y = @round(at.y + at.h * 0.74), .w = @round(n), .h = @max(@round(1.3 * s), 1) }, 0, ink);
        a.hitRect(at, .{ .find = t.act });
        x += step_w;
    }
    if (roomy) {
        x = query.right() + 6 * s;
        if (!page) {
            for ([_]struct { gui.Sym, Act }{ .{ .replace, .replace }, .{ .text_quote, .within }, .{ .text_select, .every } }) |t| {
                button(a, .{ .x = x, .y = y + (h - step_w) / 2, .w = step_w, .h = step_w }, t[0], isOn(a, t[1]), .{ .find = t[1] });
                x += step_w;
            }
            x += 4 * s;
            g.shape(.{ .x = @round(x), .y = y + h * 0.22, .w = 1, .h = h * 0.56 }, 0, f.border);
            x += 5 * s;
        }
        for ([_]struct { gui.Sym, ui.Act }{ .{ .left, .{ .cmd = .find_prev } }, .{ .right, .{ .cmd = .find_next } } }) |t| {
            button(a, .{ .x = x, .y = y + (h - step_w) / 2, .w = step_w, .h = step_w }, t[0], false, t[1]);
            x += step_w;
        }
        _ = g.text(a, .ui, size * 0.9, .{ .x = x + 4 * s, .y = y, .w = count_w, .h = h }, .left, if (c.none) f.failure else f.dim, c.text);
        button(a, .{ .x = right - step_w, .y = y + (h - step_w) / 2, .w = step_w, .h = step_w }, .close, false, .close_find);
    }
    var below = y + h;
    if (wrong) |w| {
        _ = g.text(a, .ui, size * 0.86, .{ .x = query.x + 4 * s, .y = below + 1, .w = query.w, .h = size * 1.4 }, .left, f.failure, w);
        below += size * 1.4;
    }
    if (!a.p.replacing) return;
    const with: Rect = .{ .x = query.x, .y = below + gap(a), .w = query.w - (if (roomy) 0 else 2 * step_w + 6 * s), .h = h };
    field(a, with, &a.replace_in, a.focus == .replace, "Replace with…", .replace_field, null, f.fg, 0);
    x = with.right() + 6 * s;
    button(a, .{ .x = x, .y = with.y + (h - step_w) / 2, .w = step_w, .h = step_w }, .replace_next, false, .replace_one);
    button(a, .{ .x = x + step_w, .y = with.y + (h - step_w) / 2, .w = step_w, .h = step_w }, .replace_all, false, .replace_all);
}

fn button(a: *App, r: Rect, sym: gui.Sym, on: bool, what: ui.Act) void {
    const f = a.th;
    const s = window.unit(a);
    const over = a.hovered(what);
    if (on or over) a.g.shape(r.inset(1), 4 * s, f.bg.mix(f.fg, if (on) 0.16 else 0.09));
    a.g.sym(a, sym, r, 15 * s, if (on) f.accent else if (over) f.fg else f.bg.mix(f.fg, 0.72));
    a.hitRect(r, what);
}

fn field(a: *App, r: Rect, in: *const ui.Input, focused: bool, hint: []const u8, what: ui.Act, edge: ?canvas.Color, ink: canvas.Color, taken: f32) void {
    const f = a.th;
    const s = window.unit(a);
    a.g.box(r, 6 * s, edge orelse if (focused) f.bg.mix(f.accent, 0.5) else f.border, f.bg);
    a.hitRect(r, what);
    input(a, .code, window.textSize(a) * 0.92, .{ .x = r.x + 10 * s, .y = r.y, .w = r.w - 16 * s - taken, .h = r.h }, in, focused, hint, ink);
}

/// The text of a field with its cursor, in pixels. Also for the pickers.
pub fn input(a: *App, face: gui.FaceName, size: f32, t: Rect, in: *const ui.Input, focused: bool, hint: []const u8, ink: canvas.Color) void {
    const f = a.th;
    const g = &a.g;
    const s = in.buf.items;
    if (s.len == 0) _ = g.text(a, face, size, t, .left, f.pop.mix(f.fg, 0.45), hint);
    // Keep the end in view while typing.
    var from: usize = 0;
    while (from < in.cur and g.width(face, size, s[from..in.cur]) > t.w - 4) from += @min(term.decodeChar(s[from..]).len, in.cur - from);
    const shown = s[from..];
    const n = g.faces.getPtrConst(face).fit(size, shown, t.w);
    const high = @round(size * 1.35);
    const y = @round(t.y + (t.h - high) / 2);
    if (in.all and s.len > 0 and focused) g.shape(.{ .x = t.x, .y = y, .w = g.width(face, size, shown[0..n]), .h = high }, 2, f.selection);
    _ = g.text(a, face, size, t, .left, ink, shown[0..n]);
    if (focused) g.shape(.{ .x = @round(t.x + g.width(face, size, s[from..in.cur])), .y = y, .w = @max(@round(size / 9), 1), .h = high }, 0, f.accent);
}

/// The bar in letters, where there are no pictures.
fn plain(a: *App, b: Box) void {
    const f = a.th;
    a.hit(b, .block);
    const c = counted(a);
    const count_w = @max(term.width(c.text), 5);
    const roomy = b.w > 60;
    const tools: i32 = if (roomy) 12 + count_w + 12 else count_w + 3;
    const in: Box = .{ .x = b.x + 1, .y = b.y, .w = b.w - tools - 14, .h = 1 };
    a.field(.under, in, &a.find_in, a.focus == .find, "Search…");
    a.hit(in, .find_field);
    var x = in.x + in.w + 1;
    for (toggles) |t| {
        const on = isOn(a, t.act);
        _ = a.t.put(x, b.y, 2, .{ .fg = if (on) f.accent else if (a.hovered(.{ .find = t.act })) f.fg else f.dim, .bold = on, .underline = t.act == .word }, t.text);
        a.hit(.{ .x = x - 1, .y = b.y, .w = 4, .h = 1 }, .{ .find = t.act });
        x += 4;
    }
    const Tool = struct { []const u8, ui.Act, bool };
    if (roomy) {
        for ([_]Tool{ .{ "⇄", .{ .find = .replace }, a.p.replacing }, .{ "¶", .{ .find = .within }, a.finder.within != null }, .{ "∀", .{ .find = .every }, false }, .{ "‹", .{ .cmd = .find_prev }, false }, .{ "›", .{ .cmd = .find_next }, false } }) |t| {
            _ = a.put(x, b.y, 1, if (t[2]) f.accent else if (a.hovered(t[1])) f.fg else f.dim, t[0]);
            a.hit(.{ .x = x - 1, .y = b.y, .w = 3, .h = 1 }, t[1]);
            x += 3;
        }
        x += 1;
    }
    _ = a.put(x, b.y, count_w, if (c.none) f.failure else f.dim, c.text);
    const shut = b.x + b.w - 2;
    _ = a.put(shut, b.y, 1, if (a.hovered(.close_find)) f.fg else f.dim, "×");
    a.hit(.{ .x = shut - 1, .y = b.y, .w = 3, .h = 1 }, .close_find);
    var y = b.y + 1;
    if (a.finder.q.wrong) |w| {
        _ = a.put(in.x + 1, y, b.w - 4, f.failure, w);
        y += 1;
    }
    if (a.p.replacing) {
        const with: Box = .{ .x = in.x, .y = y, .w = in.w, .h = 1 };
        a.field(.under, with, &a.replace_in, a.focus == .replace, "Replace with…");
        a.hit(with, .replace_field);
        x = with.x + with.w + 1;
        _ = a.put(x, y, 7, if (a.hovered(.replace_one)) f.fg else f.dim, "Replace");
        a.hit(.{ .x = x, .y = y, .w = 7, .h = 1 }, .replace_one);
        _ = a.put(x + 9, y, 3, if (a.hovered(.replace_all)) f.fg else f.dim, "All");
        a.hit(.{ .x = x + 8, .y = y, .w = 5, .h = 1 }, .replace_all);
        y += 1;
    }
    var i = b.x;
    while (i < b.x + b.w) : (i += 1) _ = a.put(i, y, 1, f.border, "─");
}
