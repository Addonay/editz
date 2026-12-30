const std = @import("std");
const zafi = @import("zafi");
const p = zafi.prelude;
pub const bar = 27;
pub const Box = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    pub fn contains(b: Box, x: f32, y: f32) bool {
        return x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h;
    }
    pub fn from(l: zafi.Layout) Box {
        return .{ .x = l.location.x, .y = l.location.y, .w = l.size.width, .h = l.size.height };
    }
};

pub const Layout = struct {
    side: Box,
    tabs: Box,
    body: Box,
    status: Box,

    pub fn compute(a: std.mem.Allocator, width: f32, height: f32, side_width: f32, right: bool) !Layout {
        var t = zafi.Tree.init(a);
        defer t.deinit();
        const strip: zafi.Style = .{ .size = .{ .height = p.length(bar), .width = p.auto() }, .flex_shrink = 0 };
        const tabs = try t.new_leaf(strip);
        const body = try t.new_leaf(.{ .flex_grow = 1 });
        const editor = try t.new_with_children(.{ .flex_direction = .column, .flex_grow = 1 }, &.{ tabs, body });
        const w = if (width >= 480) @min(side_width, width - 300) else 0;
        const side = try t.new_leaf(.{ .size = .{ .width = p.length(w), .height = p.auto() }, .flex_shrink = 0 });
        const top = try t.new_with_children(.{ .flex_grow = 1 }, if (right) &.{ editor, side } else &.{ side, editor });
        const status = try t.new_leaf(strip);
        const root = try t.new_with_children(.{
            .size = .{ .width = p.length(width), .height = p.length(height) },
            .flex_direction = .column,
        }, &.{ top, status });
        try t.compute_layout(root, .{ .width = .{ .definite = width }, .height = .{ .definite = height } });
        var l: Layout = .{
            .side = .from(try t.layout_of(side)),
            .tabs = .from(try t.layout_of(tabs)),
            .body = .from(try t.layout_of(body)),
            .status = .from(try t.layout_of(status)),
        };
        const offset = (try t.layout_of(editor)).location.x;
        l.tabs.x += offset;
        l.body.x += offset;
        return l;
    }
};

test "sidebar swaps sides and collapses on a narrow window" {
    const t = std.testing;
    const r = try Layout.compute(t.allocator, 1360, 756, 256, true);
    try t.expectEqual(1104, r.side.x);
    try t.expectEqual(27, r.body.y);
    try t.expectEqual(702, r.body.h);
    const l = try Layout.compute(t.allocator, 900, 600, 200, false);
    try t.expectEqual(200, l.body.x);
    try t.expectEqual(700, l.tabs.w);
    const small = try Layout.compute(t.allocator, 400, 400, 200, true);
    try t.expectEqual(400, small.body.w);
}
