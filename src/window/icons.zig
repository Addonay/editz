//! The symbols of the buttons of the window, white in one texture to be tinted.
const std = @import("std");
const z = @import("zer0");
const gpu = @import("gpu");
const zvg = @import("zvg");
const side = 40;
const count = std.enums.values(Icon).len;
pub const texture_id = 1;

pub const Icon = enum {
    minimize,
    maximize,
    restore,
    quit,

    fn shape(i: Icon) []const u8 {
        return switch (i) {
            .minimize => "M4 12H20",
            .maximize => "M6 4H18Q20 4 20 6V18Q20 20 18 20H6Q4 20 4 18V6Q4 4 6 4Z",
            .restore => "M4 9H15V20H4ZM9 5H19V15",
            .quit => "M5 5L19 19M5 19L19 5",
        };
    }

    fn draw(i: Icon, a: std.mem.Allocator) !zvg.Pixmap {
        var buf: [512]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf,
            \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><path fill="none" stroke="#ffffff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" d="{s}"/></svg>
        , .{i.shape()});
        const svg = try zvg.parse(a, src, &.{});
        defer svg.deinit();
        return zvg.renderAlloc(a, svg, .{ .width = side });
    }

    pub fn uv(i: Icon) z.Rect {
        return .init(@as(f32, @floatFromInt(@backingInt(i))) / @as(f32, count), 0, 1.0 / @as(f32, count), 1);
    }
};

pub const Atlas = struct {
    image: gpu.Image,
    view: gpu.View,

    pub fn init(a: std.mem.Allocator, dev: *gpu.Device) !Atlas {
        const pixels = try a.alloc(u8, count * side * side * 4);
        defer a.free(pixels);
        @memset(pixels, 0);
        for (std.enums.values(Icon), 0..) |ic, n| {
            var pix = try ic.draw(a);
            defer pix.deinit(a);
            for (0..@min(pix.height, side)) |y| {
                const offset = (y * count + n) * side * 4;
                @memcpy(pixels[offset..][0 .. side * 4], pix.data[y * side * 4 ..][0 .. side * 4]);
            }
        }
        const image = try dev.createImage(.{ .width = side * count, .height = side, .format = .rgba8, .data = &.{pixels} });
        errdefer dev.destroy(image);
        return .{ .image = image, .view = try dev.createView(.{ .texture = .{ .image = image } }) };
    }

    pub fn deinit(atlas: Atlas, dev: *gpu.Device) void {
        dev.destroy(atlas.view);
        dev.destroy(atlas.image);
    }
};
