//! Letters that are written from right to left. Positions in a file, and the
//! cells of a line, stay in the order in which they are typed. Only where they
//! show is turned around, for each stretch of such letters on its own.
const std = @import("std");
const term = @import("../screen/term.zig");
const Cell = term.Cell;

pub fn rtl(cp: u21) bool {
    if (cp < 0x590) return false;
    return cp <= 0x8ff or (cp >= 0xfb1d and cp <= 0xfdff) or (cp >= 0xfe70 and cp <= 0xfefc) or (cp >= 0x10800 and cp <= 0x10fff) or (cp >= 0x1e800 and cp <= 0x1efff);
}
/// Digits go from left to right all the same.
pub fn digit(cp: u21) bool {
    return (cp >= 0x660 and cp <= 0x669) or (cp >= 0x6f0 and cp <= 0x6f9);
}
/// These belong to it when they are between two such letters.
fn between(cp: u21) bool {
    return cp == ' ' or cp == '.' or cp == '-';
}

/// The stretch that cell `i` is in.
pub fn stretch(cells: []const Cell, i: usize) ?[2]usize {
    if (i >= cells.len) return null;
    var s = i;
    while (between(cells[s].cp)) {
        if (s == 0) return null;
        s -= 1;
    }
    var e = i;
    while (between(cells[e].cp)) {
        e += 1;
        if (e == cells.len) return null;
    }
    if (!rtl(cells[s].cp) or !rtl(cells[e].cp)) return null;
    var k = s;
    while (k > 0) {
        k -= 1;
        if (rtl(cells[k].cp)) s = k else if (!between(cells[k].cp)) break;
    }
    k = e;
    while (k < cells.len) : (k += 1) {
        if (rtl(cells[k].cp)) e = k else if (!between(cells[k].cp)) break;
    }
    return .{ s, e + 1 };
}

/// Where cell `i` shows.
pub fn seen(cells: []const Cell, i: usize) usize {
    const r = stretch(cells, i) orelse return i;
    return r[0] + r[1] - 1 - i;
}
/// Where the gap before cell `i` shows. Behind such letters it stays with them.
pub fn gap(cells: []const Cell, i: usize) usize {
    const r = (if (i > 0) stretch(cells, i - 1) else null) orelse stretch(cells, i) orelse return i;
    return r[0] + r[1] - i;
}
/// The other way: which gap was meant, for a click `x` cells from the left.
pub fn clicked(cells: []const Cell, x: f32) ?usize {
    if (x < 0) return null;
    const at: usize = @intFromFloat(x);
    const r = stretch(cells, at) orelse return null;
    return r[0] + r[1] - @as(usize, @intFromFloat(@round(x)));
}

test "what is written from right to left" {
    const t = std.testing;
    var cells: [9]Cell = undefined;
    // Two words between Latin letters.
    for (&cells, [_]u21{ 'a', ' ', 0x627, 0x628, ' ', 0x62a, ' ', 'b', 0x5d0 }) |*c, cp| c.* = .{ .cp = cp };
    try t.expectEqual([2]usize{ 2, 6 }, stretch(&cells, 4).?);
    try t.expectEqual(null, stretch(&cells, 1));
    try t.expectEqual(null, stretch(&cells, 6));
    try t.expectEqual(5, seen(&cells, 2));
    try t.expectEqual(2, seen(&cells, 5));
    try t.expectEqual(6, gap(&cells, 2));
    try t.expectEqual(2, gap(&cells, 6));
    try t.expectEqual(1, gap(&cells, 1));
    try t.expectEqual(6, clicked(&cells, 2.1).?);
    try t.expectEqual(2, clicked(&cells, 5.9).?);
    try t.expectEqual(null, clicked(&cells, 1.4));
}
