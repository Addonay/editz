//! RGBA pixels with anti-aliased rounded rectangles and soft shadows.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Color = extern struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,

    pub const clear: Color = .{ .a = 0 };

    pub fn hex(v: u24) Color {
        return .{ .r = @truncate(v >> 16), .g = @truncate(v >> 8), .b = @truncate(v) };
    }
    pub fn alpha(c: Color, a: f32) Color {
        return .{ .r = c.r, .g = c.g, .b = c.b, .a = @intFromFloat(std.math.clamp(a, 0, 1) * 255) };
    }
    pub fn mix(a: Color, b: Color, t: f32) Color {
        return .{ .r = lerp(a.r, b.r, t), .g = lerp(a.g, b.g, t), .b = lerp(a.b, b.b, t), .a = lerp(a.a, b.a, t) };
    }
    /// Lay `top`, with its alpha, over an opaque colour.
    pub fn over(below: Color, top: Color) Color {
        return below.mix(top.alpha(1), @as(f32, @floatFromInt(top.a)) / 255);
    }
    fn lerp(a: u8, b: u8, t: f32) u8 {
        const x: f32 = @floatFromInt(a);
        const y: f32 = @floatFromInt(b);
        return @intFromFloat(std.math.clamp(x + (y - x) * t + 0.5, 0, 255));
    }
    pub fn luminance(c: Color) f32 {
        return (0.2126 * @as(f32, @floatFromInt(c.r)) + 0.7152 * @as(f32, @floatFromInt(c.g)) + 0.0722 * @as(f32, @floatFromInt(c.b))) / 255;
    }
    pub fn saturation(c: Color) f32 {
        const hi = @max(c.r, c.g, c.b);
        const lo = @min(c.r, c.g, c.b);
        return if (hi == 0) 0 else @as(f32, @floatFromInt(hi - lo)) / @as(f32, @floatFromInt(hi));
    }
};

/// Larger than any window, on all sides.
pub const everywhere: Rect = .{ .x = -1e5, .y = -1e5, .w = 1e6, .h = 1e6 };

pub const Rect = extern struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn contains(r: Rect, x: f32, y: f32) bool {
        return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h;
    }
    pub fn right(r: Rect) f32 {
        return r.x + r.w;
    }
    pub fn bottom(r: Rect) f32 {
        return r.y + r.h;
    }
    pub fn inset(r: Rect, d: f32) Rect {
        return .{ .x = r.x + d, .y = r.y + d, .w = r.w - 2 * d, .h = r.h - 2 * d };
    }
};

pub const Shape = extern struct {
    rect: Rect,
    /// Top-left, top-right, bottom-right, bottom-left.
    radii: [4]f32 = @splat(0),
    color: Color,
    /// Above zero, draws only a soft shadow this wide around the rectangle.
    blur: f32 = 0,
    /// What the window shows of it.
    clip: Rect = everywhere,
};

pub const Canvas = struct {
    gpa: Allocator,
    w: usize = 0,
    h: usize = 0,
    px: []Color = &.{},
    /// Of a picture that is kept: its own number, for as long as it lives.
    uid: u32 = 0,
    /// Shapes stay inside this.
    limit: ?Rect = null,

    pub fn deinit(c: *Canvas) void {
        c.gpa.free(c.px);
    }

    pub fn reset(c: *Canvas, w: usize, h: usize) !void {
        if (c.px.len != w * h) {
            c.gpa.free(c.px);
            c.px = &.{};
            c.px = try c.gpa.alloc(Color, w * h);
        }
        c.w = w;
        c.h = h;
        @memset(c.px, .clear);
    }

    pub fn blend(dst: *Color, src: Color, cov: f32) void {
        const a = @as(f32, @floatFromInt(src.a)) / 255 * cov;
        if (a <= 0.002) return;
        if (a >= 0.998) {
            dst.* = src;
            return;
        }
        const da = @as(f32, @floatFromInt(dst.a)) / 255;
        const oa = a + da * (1 - a);
        const m = Color.mix(dst.*, src, a / oa);
        dst.* = .{ .r = m.r, .g = m.g, .b = m.b, .a = @intFromFloat(@min(oa * 255 + 0.5, 255)) };
    }

    /// Draw with the canvas origin at (ox, oy).
    pub fn shape(c: *Canvas, s: Shape, ox: f32, oy: f32) void {
        const x0 = @round(s.rect.x - ox);
        const y0 = @round(s.rect.y - oy);
        const x1 = @round(s.rect.right() - ox);
        const y1 = @round(s.rect.bottom() - oy);
        if (x1 <= x0 or y1 <= y0) return;
        const w: f32 = @floatFromInt(c.w);
        const h: f32 = @floatFromInt(c.h);
        const pad = s.blur;
        const lim = @min(x1 - x0, y1 - y0) / 2;
        const in: Rect = c.limit orelse .{ .x = 0, .y = 0, .w = w, .h = h };
        const left = std.math.clamp(in.x, 0, w);
        const top_edge = std.math.clamp(in.y, 0, h);
        const right_edge = std.math.clamp(in.right(), left, w);
        const bottom_edge = std.math.clamp(in.bottom(), top_edge, h);
        const xa: usize = @intFromFloat(std.math.clamp(x0 - pad, left, right_edge));
        const xb: usize = @intFromFloat(std.math.clamp(x1 + pad, left, right_edge));
        var y: usize = @intFromFloat(std.math.clamp(y0 - pad, top_edge, bottom_edge));
        const yb: usize = @intFromFloat(std.math.clamp(y1 + pad, top_edge, bottom_edge));
        while (y < yb) : (y += 1) {
            const row = c.px[y * c.w ..][0..c.w];
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            const top = fy < (y0 + y1) / 2;
            const rl = @min(if (top) s.radii[0] else s.radii[3], lim);
            const rr = @min(if (top) s.radii[1] else s.radii[2], lim);
            const edge = @min(fy - y0, y1 - fy);
            if (pad == 0) {
                // Everything between the corners is a plain run.
                const cl: usize = if (edge < rl) @intFromFloat(@ceil(rl)) else 0;
                const cr: usize = if (edge < rr) @intFromFloat(@ceil(rr)) else 0;
                const lo = std.math.clamp(@as(usize, @intFromFloat(@max(x0, 0))) + cl, xa, @max(xa, xb));
                const hi = std.math.clamp(@as(usize, @intFromFloat(@max(@min(x1, w), 0))) -| cr, lo, @max(lo, xb));
                if (s.color.a == 255) @memset(row[lo..hi], s.color) else for (row[lo..hi]) |*p| blend(p, s.color, 1);
                for (xa..lo) |x| blend(&row[x], s.color, inside(x, fy, x0, y0, x1, y1, rl, rr));
                for (hi..xb) |x| blend(&row[x], s.color, inside(x, fy, x0, y0, x1, y1, rl, rr));
                continue;
            }
            for (xa..xb) |x| {
                const d = distance(x, fy, x0, y0, x1, y1, rl, rr);
                if (d <= 0) continue;
                const k = 1 - @min(d / pad, 1);
                blend(&row[x], s.color, k * k);
            }
        }
    }

    /// Lay a picture over this one.
    pub fn paste(c: *Canvas, from: *const Canvas, x: f32, y: f32, clip: Rect) void {
        const ox: i32 = @intFromFloat(@round(x));
        const oy: i32 = @intFromFloat(@round(y));
        for (0..from.h) |j| {
            const py = oy + @as(i32, @intCast(j));
            if (py < 0 or py >= c.h or @as(f32, @floatFromInt(py)) < clip.y or @as(f32, @floatFromInt(py)) >= clip.bottom()) continue;
            for (from.px[j * from.w ..][0..from.w], 0..) |p, i| {
                const px = ox + @as(i32, @intCast(i));
                if (p.a == 0 or px < 0 or px >= c.w or @as(f32, @floatFromInt(px)) < clip.x or @as(f32, @floatFromInt(px)) >= clip.right()) continue;
                blend(&c.px[@as(usize, @intCast(py)) * c.w + @as(usize, @intCast(px))], p, 1);
            }
        }
    }

    fn inside(x: usize, fy: f32, x0: f32, y0: f32, x1: f32, y1: f32, rl: f32, rr: f32) f32 {
        return std.math.clamp(0.5 - distance(x, fy, x0, y0, x1, y1, rl, rr), 0, 1);
    }

    /// Signed distance from a pixel centre to the rounded outline.
    fn distance(x: usize, fy: f32, x0: f32, y0: f32, x1: f32, y1: f32, rl: f32, rr: f32) f32 {
        const fx = @as(f32, @floatFromInt(x)) + 0.5;
        const r = if (fx < (x0 + x1) / 2) rl else rr;
        const qx = @abs(fx - (x0 + x1) / 2) - (x1 - x0) / 2 + r;
        const qy = @abs(fy - (y0 + y1) / 2) - (y1 - y0) / 2 + r;
        const ax = @max(qx, 0);
        const ay = @max(qy, 0);
        return @sqrt(ax * ax + ay * ay) + @min(@max(qx, qy), 0) - r;
    }
};

test "rounded rectangle" {
    var c: Canvas = .{ .gpa = std.testing.allocator };
    defer c.deinit();
    try c.reset(20, 20);
    c.shape(.{ .rect = .{ .x = 102, .y = 52, .w = 12, .h = 12 }, .radii = @splat(5), .color = .hex(0xffffff) }, 100, 50);
    try std.testing.expectEqual(255, c.px[8 * 20 + 8].a);
    try std.testing.expectEqual(255, c.px[8 * 20 + 2].a);
    try std.testing.expect(c.px[2 * 20 + 2].a < 40);
    try std.testing.expectEqual(0, c.px[8 * 20 + 1].a);
    // Partly outside, and shadows, stay in bounds.
    c.shape(.{ .rect = .{ .x = -30, .y = 5, .w = 40, .h = 100 }, .radii = @splat(8), .color = .hex(0), .blur = 9 }, 0, 0);
    c.shape(.{ .rect = .{ .x = -30, .y = 5, .w = 40, .h = 100 }, .radii = @splat(8), .color = .hex(0) }, 0, 0);
    c.shape(.{ .rect = .{ .x = -30, .y = 5, .w = 10, .h = 10 }, .radii = @splat(8), .color = .hex(0) }, 0, 0);
}
