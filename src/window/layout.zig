//! The parts of the window, in logical points. There is no title bar: the
//! window is dragged by what is empty in its first row, and its buttons are
//! at the end of that.
const std = @import("std");
const zafi = @import("zafi");
const p = zafi.prelude;

/// Above the first row, so that what is in it is in the middle of the strip.
pub const above = 6;
const button = .{ 28, 24 };
const gap = 2;
const margin = 8;
/// What the buttons take away from the first row.
pub const controls = 3 * button[0] + 2 * gap + 2 * margin;

pub const Box = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn contains(b: Box, x: f32, y: f32) bool {
        return x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h;
    }
    fn from(l: zafi.Layout) Box {
        return .{ .x = l.location.x, .y = l.location.y, .w = l.size.width, .h = l.size.height };
    }
};

/// Where the three buttons are in a strip of this size, from its top left.
pub fn buttons(a: std.mem.Allocator, width: f32, height: f32) ![3]Box {
    var t = zafi.Tree.init(a);
    defer t.deinit();
    var ids: [3]zafi.NodeId = undefined;
    for (&ids) |*id| id.* = try t.new_leaf(.{ .size = .{ .width = p.length(button[0]), .height = p.length(button[1]) }, .flex_shrink = 0 });
    const root = try t.new_with_children(.{
        .size = .{ .width = p.length(width), .height = p.length(height) },
        .justify_content = .flex_end,
        .align_items = .center,
        .gap = .{ .width = .length(gap), .height = .zero() },
        .padding = .{ .left = .zero(), .right = .length(margin), .top = .zero(), .bottom = .zero() },
    }, &ids);
    try t.compute_layout(root, .{ .width = .{ .definite = width }, .height = .{ .definite = height } });
    var out: [3]Box = undefined;
    for (ids, &out) |id, *b| b.* = .from(try t.layout_of(id));
    return out;
}

test "the buttons end the first row" {
    const b = try buttons(std.testing.allocator, 1360, 36);
    try std.testing.expectEqual(1360 - margin, b[2].x + b[2].w);
    try std.testing.expectEqual(6, b[0].y);
    try std.testing.expect(b[0].x >= 1360 - controls);
}
