//! The scrollbar of code, which also shows where in the whole file something
//! is: changes at its left, matches in the middle, problems at its right.
const std = @import("std");
const canvas = @import("../screen/canvas.zig");
const doc_mod = @import("../text/doc.zig");
const folding = @import("../text/rows.zig");
const intel = @import("../lsp/intel.zig");
const window = @import("../settings/window.zig");
const Doc = doc_mod.Doc;
const Rect = canvas.Rect;
const Color = canvas.Color;

const App = @import("ui.zig").App;
const BarId = @import("ui.zig").BarId;

/// Selected text is looked for in files up to this size.
const largest = 256 << 20;

const Run = struct { col: u2, y0: f32, y1: f32, color: Color };

pub const State = struct {
    /// The selected text, and the file it was looked for in.
    want: [100]u8 = undefined,
    len: usize = 0,
    uid: usize = 0,
    version: u64 = 0,
    /// Where else it is, as far as the search has come.
    at: std.ArrayList(usize) = .empty,
    pos: usize = 0,
    /// What is drawn, and what that was made from.
    runs: std.ArrayList(Run) = .empty,
    hash: u64 = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.at.deinit(gpa);
        s.runs.deinit(gpa);
    }
    fn scanning(s: *const State, d: *const Doc) bool {
        return s.len > 0 and s.uid == d.uid and s.version == d.version and s.pos < d.buf.len();
    }
    /// Look through one more piece of the file.
    fn step(s: *State, gpa: std.mem.Allocator, d: *Doc, buf: []u8) !void {
        const got = d.buf.read(s.pos, buf);
        const end = s.pos + got.len >= d.buf.len();
        var from: usize = 0;
        while (std.mem.findPos(u8, got, from, s.want[0..s.len])) |i| {
            try s.at.append(gpa, s.pos + i);
            from = i + s.len;
        }
        // One may begin near the end of this piece.
        s.pos = if (end) d.buf.len() else s.pos + @max(from, got.len - (s.len - 1));
    }
};

/// The selected text, when other places with the same are shown.
pub fn selected(a: *const App, d: *const Doc, out: *[100]u8) ?[]const u8 {
    if (!a.set.occurrences or a.p.find_open or d.sels.items.len != 1) return null;
    const m = d.main();
    const size = m.hi() - m.lo();
    if (size < 2 or size > out.len) return null;
    const s = d.buf.read(m.lo(), out[0..size]);
    if (std.mem.findNone(u8, s, " \t") == null or std.mem.findScalar(u8, s, '\n') != null) return null;
    return s;
}

/// Begin with what is selected now.
fn aim(a: *App, d: *Doc) !void {
    const s = &a.p.marks;
    var tmp: [100]u8 = undefined;
    const want = if (d.buf.len() <= largest) selected(a, d, &tmp) orelse "" else "";
    if (s.uid == d.uid and s.version == d.version and std.mem.eql(u8, s.want[0..s.len], want)) return;
    s.uid = d.uid;
    s.version = d.version;
    s.len = want.len;
    @memcpy(s.want[0..want.len], want);
    s.at.clearRetainingCapacity();
    s.pos = 0;
    // Most files are done at once.
    try go(a, s, d, 3);
}
fn go(a: *App, s: *State, d: *Doc, ms: i64) !void {
    const until = a.t.now() + ms;
    while (s.scanning(d) and a.t.now() < until) try s.step(a.gpa, d, a.scan);
}

pub fn busy(a: *const App) bool {
    for (a.views.items) |v| if (v.file()) |d| if (v.marks.scanning(d)) return true;
    return false;
}
/// Go on looking. True when there is more to show.
pub fn tick(a: *App) !bool {
    var changed = false;
    for (a.views.items) |v| if (v.file()) |d| if (v.marks.scanning(d)) {
        try go(a, &v.marks, d, 5);
        if (!v.marks.scanning(d) or a.t.now() - a.last_draw > 100) changed = true;
    };
    return changed;
}

/// How wide the bar is, in pixels.
pub fn width(a: *const App) f32 {
    if (!a.set.scrollbar) return 0;
    const full = 15 * window.unit(a);
    return @round(if (a.p.text.cw >= full * 0.72) @min(a.p.text.cw, full) else full);
}
/// Where it goes: along the edge of the view.
fn track(a: *const App) Rect {
    const w = width(a);
    const right = @min(a.p.seen.right(), a.t.wide);
    return .{ .x = right - w, .y = a.p.seen.y, .w = w, .h = a.p.floor - a.p.seen.y };
}
/// The columns of text it takes; a part of one is often free at the edge.
pub fn columns(a: *const App, last: f32) i32 {
    if (!a.set.scrollbar) return 0;
    const t = track(a);
    return @intFromFloat(@max(@ceil((last - t.x - 0.5) / a.p.text.cw), 0));
}

/// Turns places in the text into heights on the bar.
const Scale = struct {
    d: *Doc,
    s: *State,
    gpa: std.mem.Allocator,
    h: f32,
    rows: f32,
    least: f32,

    fn y(m: *const Scale, row: usize) f32 {
        return @floor(@as(f32, @floatFromInt(row)) / m.rows * m.h);
    }
    /// Rows from `from` up to `to`; neighbours of one colour become one.
    fn add(m: *Scale, col: u2, from: usize, to: usize, color: Color) void {
        const y0 = @min(m.y(from), m.h - m.least);
        const y1 = @max(m.y(to), y0 + m.least);
        const list = m.s.runs.items;
        if (list.len > 0) {
            const last = &list[list.len - 1];
            if (last.col == col and std.meta.eql(last.color, color) and y0 <= last.y1 and y0 >= last.y0) {
                last.y1 = @max(last.y1, y1);
                return;
            }
        }
        m.s.runs.append(m.gpa, .{ .col = col, .y0 = y0, .y1 = y1, .color = color }) catch {};
    }
    fn at(m: *Scale, col: u2, pos: usize, color: Color) usize {
        const row = folding.rowsBefore(m.d, m.d.buf.lineOf(@min(pos, m.d.buf.len())));
        m.add(col, row, row + 1, color);
        return row;
    }
    /// The first position that is a pixel further down than `row`.
    fn past(m: *const Scale, row: usize) usize {
        const next = @max(row + 1, @as(usize, @intFromFloat(@ceil((m.y(row) + 1) / m.h * m.rows))));
        if (@as(f32, @floatFromInt(next)) >= m.rows) return std.math.maxInt(usize);
        return m.d.buf.lineStart(folding.rowAt(m.d, next).head);
    }
};

/// Work out the marks again if anything about them is different.
fn collect(a: *App, d: *Doc, h: f32, rows: usize) !void {
    const s = &a.p.marks;
    const f = &a.finder;
    const found = a.p.find_open and f.fresh(d);
    const changed = if (a.set.git and a.set.git_marks) if (a.git.files.get(d.uid)) |g| g.hunks.items else &.{} else &.{};
    const same = if (!a.p.find_open) intel.sameOf(a, d) else &.{};
    var key: std.hash.Wyhash = .init(0);
    key.update(std.mem.asBytes(&[_]u64{ d.uid, d.version, @intFromFloat(h), rows, d.folds.items.len, d.wrap, s.at.items.len, s.len, if (found) f.count() + 1 else 0, if (found) @intFromBool(f.scanning()) else 2, same.len, @intFromPtr(same.ptr) }));
    for (changed) |x| key.update(std.mem.asBytes(&[_]usize{ x.a0, x.a1, x.b0, x.b1 }));
    for (d.diags.items) |x| key.update(std.mem.asBytes(&[_]usize{ x.lo, x.level }));
    if (same.len > 0) key.update(std.mem.asBytes(&[_]usize{ same[0][0], same[same.len - 1][0] }));
    key.update(std.mem.asBytes(&a.th.tree.created));
    key.update(std.mem.asBytes(&a.th.accent));
    const now = key.final();
    if (now == s.hash) return;
    s.hash = now;
    s.runs.clearRetainingCapacity();
    var m: Scale = .{ .d = d, .s = s, .gpa = a.gpa, .h = h, .rows = @floatFromInt(@max(rows, 1)), .least = @max(@round(2 * window.unit(a)), 2) };
    const last = d.buf.lineCount();
    for (changed) |x| {
        const from = folding.rowsBefore(d, @min(x.b0, last - 1));
        const to = if (x.b1 > x.b0) folding.rowsBefore(d, @min(x.b1, last) - 1) + 1 else from;
        m.add(0, from, to, if (x.b0 == x.b1) a.th.tree.deleted else if (x.a0 == x.a1) a.th.tree.created else a.th.tree.modified);
    }
    if (found) {
        // There can be millions, of which most share a pixel.
        var i: usize = 0;
        while (i < f.count()) {
            const next = m.past(m.at(1, f.nth(i).at, a.th.accent));
            if (next == std.math.maxInt(usize)) break;
            i = @max(f.from(next), i + 1);
        }
    }
    var i: usize = 0;
    while (i < s.at.items.len) {
        const next = m.past(m.at(1, s.at.items[i], a.th.accent));
        if (next == std.math.maxInt(usize)) break;
        i = @max(std.sort.lowerBound(usize, s.at.items, next, order), i + 1);
    }
    for (same) |x| _ = m.at(1, x[0], a.th.accent);
    // The worst come last, on top of the others.
    var level: u8 = 3;
    while (level > 0) : (level -= 1) for (d.diags.items) |x| if (x.level == level) {
        _ = m.at(2, x.lo, intel.levelColor(a, level));
    };
}
fn order(p: usize, x: usize) std.math.Order {
    return std.math.order(p, x);
}

/// `lines` rows of code are in view.
pub fn draw(a: *App, d: *Doc, lines: usize) void {
    if (!a.set.scrollbar) return;
    const r = track(a);
    if (r.h < 20) return;
    aim(a, d) catch {};
    const now = folding.progress(d);
    const rows = @max(now[1], 1);
    // At the bottom once the last line shows; going on past it needs no bar.
    const max = now[1] -| lines;
    var id: BarId = .{ .of = .code };
    if (a.drawing) |v| id.pane = v.slot;
    const f = a.th;
    a.shape(.thumb, .{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, @splat(0), f.border);
    if (max > 0) {
        const total: f32 = @floatFromInt(rows);
        const size = std.math.clamp(@round(r.h * @as(f32, @floatFromInt(lines)) / total), @min(25 * window.unit(a), r.h), r.h);
        // Between two rows it is between two places, too.
        const slip = if (a.p.text.ch > 0) a.p.slip / a.p.text.ch else 0;
        const at = @min((@as(f32, @floatFromInt(now[0])) + slip) / @as(f32, @floatFromInt(max)), 1);
        const thumb: Rect = .{ .x = r.x + 1, .y = @round(r.y + (r.h - size) * at), .w = r.w - 1, .h = size };
        const on = a.hovered(.{ .bar = id }) or (a.drag == .bar and std.meta.eql(a.held, id));
        a.shape(.thumb, thumb, @splat(0), f.fg.alpha(if (on) 0.3 else 0.2));
        a.noteBar(.{ .id = id, .track = r, .thumb = thumb, .max = @floatFromInt(max), .across = false });
        a.hitRect(r, .{ .bar = id });
    }
    collect(a, d, r.h, rows) catch return;
    const third = (r.w - 1) / 3;
    for (a.p.marks.runs.items) |x| {
        const x0 = @round(r.x + 1 + third * @as(f32, @floatFromInt(x.col)));
        a.shape(.guides, .{ .x = x0, .y = r.y + x.y0, .w = @max(@round(r.x + 1 + third * @as(f32, @floatFromInt(x.col + 1))) - x0, 2), .h = x.y1 - x.y0 }, @splat(0), x.color);
    }
    // Where the cursor is.
    const row = folding.rowsBefore(d, d.buf.lineOf(d.main().head));
    const y = @floor((@as(f32, @floatFromInt(row)) + 0.5) / @as(f32, @floatFromInt(rows)) * r.h);
    a.shape(.guides, .{ .x = r.x + 1, .y = r.y + @min(y, r.h - 1), .w = r.w - 1, .h = @max(@round(window.unit(a)), 1) }, @splat(0), f.fg.alpha(0.55));
}

test "text is found over the edges of pieces" {
    const t = std.testing;
    const d = try Doc.create(t.allocator, t.io);
    defer d.destroy();
    try d.insert(.none, &.{"abc xabcx ab\ncabc"});
    for ([_]usize{ 4, 5, 7, 64 }) |n| {
        var s: State = .{ .len = 3, .uid = d.uid, .version = d.version };
        defer s.deinit(t.allocator);
        @memcpy(s.want[0..3], "abc");
        var buf: [64]u8 = undefined;
        while (s.scanning(d)) try s.step(t.allocator, d, buf[0..n]);
        try t.expectEqualSlices(usize, &.{ 0, 5, 14 }, s.at.items);
    }
}
