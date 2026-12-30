//! Suggested changes shown inside of the code: what goes is struck through and
//! what comes stands after it, while the rest of the row makes room.
const std = @import("std");
const term = @import("../screen/term.zig");
const ui = @import("ui.zig");
const rows = @import("../text/rows.zig");
const App = ui.App;
const Doc = @import("../text/doc.zig").Doc;
const cellOf = @import("../lsp/popups.zig").cellOf;

pub const Change = struct {
    lo: usize,
    hi: usize,
    text: []const u8,
    /// The one that is next; the others stay in the background.
    next: bool = false,
};

/// Cells put into rows of this frame, so that the mouse finds the text.
pub const State = struct {
    list: [256]struct { y: i32, x: i32, n: i32 } = undefined,
    len: usize = 0,

    /// The column that a cell would have without them.
    pub fn plain(s: *const State, x: f32, y: i32) f32 {
        var at = x;
        // They were put in from right to left, so the leftmost comes last.
        var i = s.len;
        while (i > 0) {
            i -= 1;
            const e = s.list[i];
            if (e.y != y) continue;
            const from: f32 = @floatFromInt(e.x);
            const n: f32 = @floatFromInt(e.n);
            if (at < from) break;
            if (at < from + n) return from;
            at -= n;
        }
        return at;
    }
};

/// The first and last position on screen.
pub fn onScreen(a: *App, d: *Doc) [2]usize {
    var w: rows.Walk = .init(d, d.top);
    var out: [2]usize = .{ std.math.maxInt(usize), 0 };
    while (w.next()) |p| {
        if (p.y >= d.skip + @as(usize, @intCast(@max(a.p.code.h, 0)))) break;
        if (p.y < d.skip) continue;
        out[0] = @min(out[0], p.from);
        out[1] = p.to;
    }
    return out;
}

/// Where the text of a change begins, after hints that stand before it.
fn startOf(a: *App, d: *Doc, c: Change) ?[2]i32 {
    var at = cellOf(a, d, c.lo) orelse return null;
    if (c.hi > c.lo) for (d.hintsFrom(c.lo)) |h| {
        if (h.pos != c.lo) break;
        at[0] += h.width;
    };
    return at;
}

/// Whether all of a change is on one row that has room for it.
pub fn fits(a: *App, d: *Doc, box: ui.Box, c: Change) bool {
    const at = startOf(a, d, c) orelse return false;
    const end = cellOf(a, d, c.hi) orelse return false;
    return at[1] == end[1] and at[0] <= end[0] and at[0] >= box.x and at[1] >= box.y and at[1] < box.y + box.h and end[0] + term.width(c.text) <= box.x + box.w;
}

/// Show changes, which are in order and apart. True if the next one is there.
pub fn draw(a: *App, d: *Doc, box: ui.Box, list: []const Change) bool {
    const f = a.th;
    const right = box.x + box.w;
    const seen = onScreen(a, d);
    const cursor = a.cursor;
    var done = false;
    var i = list.len;
    // From the right, so that places on the same row stay where they are.
    while (i > 0) {
        i -= 1;
        const c = list[i];
        if (c.lo > seen[1] or c.hi < seen[0] or !fits(a, d, box, c)) continue;
        const at = startOf(a, d, c).?;
        const end = @max(cellOf(a, d, c.hi).?[0], at[0]);
        const y = at[1];
        const n = term.width(c.text);
        var x = right;
        while (x > end + n) {
            x -= 1;
            if (a.cell(x, y)) |to| if (a.cell(x - n, y)) |from| {
                to.* = from.*;
            };
        }
        x = at[0];
        while (x < end) : (x += 1) if (a.cell(x, y)) |q| {
            q.style.strike = true;
            q.style.fg = if (c.next) f.fg.mix(f.failure, 0.55) else f.bg.mix(f.failure, 0.5);
        };
        _ = a.write(end, y, n, .{ .fg = f.bg.mix(f.good, if (c.next) 0.95 else 0.55), .bold = c.next, .italic = true }, c.text);
        if (cursor) |k| if (k[1] == y and k[0] >= end and !(k[0] == at[0])) {
            a.cursor.?[0] += n;
        };
        const s = &a.splices;
        if (n > 0 and s.len < s.list.len) {
            s.list[s.len] = .{ .y = y, .x = end, .n = n };
            s.len += 1;
        }
        if (c.next) done = true;
    }
    return done;
}

/// What a key does here, at the right end of a row.
pub fn label(a: *App, box: ui.Box, y: i32, text: []const u8) void {
    if (y < box.y or y >= box.y + box.h) return;
    const x = @max(box.x, box.x + box.w - term.width(text));
    _ = a.write(x, y, box.x + box.w - x, .{ .fg = a.th.accent, .bg = a.th.pop }, text);
}

test "the mouse finds text behind what was put in" {
    var s: State = .{};
    s.list[0] = .{ .y = 1, .x = 20, .n = 5 };
    s.list[1] = .{ .y = 1, .x = 10, .n = 3 };
    s.len = 2;
    try std.testing.expectEqual(9, s.plain(9, 1));
    try std.testing.expectEqual(10, s.plain(12, 1));
    try std.testing.expectEqual(15, s.plain(18, 1));
    try std.testing.expectEqual(20, s.plain(25, 1));
    try std.testing.expectEqual(22, s.plain(30, 1));
    try std.testing.expectEqual(30, s.plain(30, 2));
}
