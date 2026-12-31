//! Pictures of the editor on the GPU. New ones wait for the next frame and
//! then go there together, many in one texture: every line of code is a
//! picture of its own, and sending each by itself would stall the GPU.
const std = @import("std");
const z = @import("zer0");
const gpu = @import("gpu");
const wuffz = @import("wuffz");
const canvas = @import("../screen/canvas.zig");
const Allocator = std.mem.Allocator;
const Canvas = canvas.Canvas;
const Rect = canvas.Rect;
const f = @import("scene.zig").f;

/// Above everything that the text's own textures use.
pub const first_texture: u32 = 0xc000_0000;
/// Pictures larger than this get a texture for themselves.
const alone = 512 * 1024;
const sheet_height = 4096;

const Sheet = struct { image: gpu.Image, view: gpu.View, w: f32, h: f32, used: usize };

const Picture = struct {
    w: u32,
    h: u32,
    /// How many times larger it was before it came here.
    shrunk: f32 = 1,
    /// Until it is on the GPU; premultiplied.
    pixels: ?[]u8 = null,
    sheet: u32 = 0,
    /// Where it begins in the sheet.
    y: u32 = 0,
};

pub const Placed = struct {
    id: u32,
    copy: u32 = 1,
    z: i32,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    part: ?Rect = null,
    /// What the window shows of it.
    clip: Rect = canvas.everywhere,

    fn before(_: void, a: Placed, b: Placed) bool {
        if (a.z != b.z) return a.z < b.z;
        return if (a.id != b.id) a.id < b.id else a.copy < b.copy;
    }
};

pub const Store = struct {
    gpa: Allocator,
    dev: *gpu.Device,
    pictures: std.AutoHashMapUnmanaged(u32, Picture) = .empty,
    sheets: std.AutoHashMapUnmanaged(u32, Sheet) = .empty,
    last: u32 = first_texture,
    shown: std.ArrayList(Placed) = .empty,
    sorted: bool = true,
    waiting: std.ArrayList(u32) = .empty,

    pub fn init(gpa: Allocator, dev: *gpu.Device) Store {
        return .{ .gpa = gpa, .dev = dev };
    }
    pub fn deinit(s: *Store) void {
        var it = s.pictures.valueIterator();
        while (it.next()) |p| if (p.pixels) |x| s.gpa.free(x);
        s.pictures.deinit(s.gpa);
        var sheets = s.sheets.valueIterator();
        while (sheets.next()) |x| {
            s.dev.destroy(x.view);
            s.dev.destroy(x.image);
        }
        s.sheets.deinit(s.gpa);
        s.shown.deinit(s.gpa);
        s.waiting.deinit(s.gpa);
    }

    pub fn view(s: *const Store, texture: u32) ?gpu.View {
        return (s.sheets.get(texture) orelse return null).view;
    }

    /// Where a picture, or a part of it, is on the GPU.
    pub fn source(s: *const Store, p: Placed) ?struct { u32, z.Rect } {
        const x = s.pictures.get(p.id) orelse return null;
        const sheet = s.sheets.get(x.sheet) orelse return null;
        var r: Rect = .{ .x = 0, .y = 0, .w = f(x.w), .h = f(x.h) };
        if (p.part) |q| r = .{ .x = q.x / x.shrunk, .y = q.y / x.shrunk, .w = q.w / x.shrunk, .h = q.h / x.shrunk };
        // Stretched pictures must not take in what is beside them.
        if (r.w != p.w or r.h != p.h) r = r.inset(@min(0.5, r.w / 4, r.h / 4));
        return .{ x.sheet, .init(r.x / sheet.w, (r.y + f(x.y)) / sheet.h, r.w / sheet.w, r.h / sheet.h) };
    }
    pub fn size(s: *const Store, id: u32) ?[2]f32 {
        const p = s.pictures.get(id) orelse return null;
        return .{ f(p.w) * p.shrunk, f(p.h) * p.shrunk };
    }

    pub fn add(s: *Store, id: u32, c: *const Canvas) !void {
        const out = try s.gpa.alloc(u8, c.px.len * 4);
        errdefer s.gpa.free(out);
        for (c.px, 0..) |p, i| {
            const a: u32 = p.a;
            out[i * 4 ..][0..4].* = if (a == 255) .{ p.r, p.g, p.b, 255 } else if (a == 0) @splat(0) else .{ scaled(p.r, a), scaled(p.g, a), scaled(p.b, a), p.a };
        }
        try s.take(id, @intCast(c.w), @intCast(c.h), out, 1);
    }
    fn scaled(v: u8, a: u32) u8 {
        return @intCast((@as(u32, v) * a + 127) / 255);
    }
    /// `wide` is how wide it will be shown, if that is known.
    pub fn addPng(s: *Store, id: u32, bytes: []const u8, wide: ?u32) !void {
        const got = wuffz.Image.decodeWithOptions(s.gpa, bytes, .{ .format = .rgba8_premultiplied, .max_dimension = 32768, .max_pixel_bytes = 1 << 30 }) catch return s.remove(id);
        var w = got.width;
        var h = got.height;
        var px = got.pixels;
        var shrunk: f32 = 1;
        errdefer s.gpa.free(px);
        // The GPU looks at four pixels for each one it draws, so what will
        // be much smaller is made smaller here. It also has a largest size.
        while (w > 1 and h > 1 and (@max(w, h) > 8192 or w / 2 >= (wide orelse w))) {
            const half = try halved(s.gpa, px, w, h);
            s.gpa.free(px);
            px = half;
            w /= 2;
            h /= 2;
            shrunk *= 2;
        }
        try s.take(id, w, h, px, shrunk);
    }
    /// The pixels belong to the store from here on.
    fn take(s: *Store, id: u32, w: u32, h: u32, pixels: []u8, shrunk: f32) !void {
        try s.waiting.ensureUnusedCapacity(s.gpa, 1);
        const e = try s.pictures.getOrPut(s.gpa, id);
        if (e.found_existing) s.drop(e.value_ptr.*);
        const queued = e.found_existing and e.value_ptr.pixels != null;
        e.value_ptr.* = .{ .w = w, .h = h, .pixels = pixels, .shrunk = shrunk };
        if (!queued) s.waiting.appendAssumeCapacity(id);
    }
    fn drop(s: *Store, p: Picture) void {
        if (p.pixels) |x| s.gpa.free(x);
        const sheet = s.sheets.getPtr(p.sheet) orelse return;
        sheet.used -= 1;
        if (sheet.used > 0) return;
        s.dev.destroy(sheet.view);
        s.dev.destroy(sheet.image);
        _ = s.sheets.remove(p.sheet);
    }
    pub fn remove(s: *Store, id: u32) void {
        const p = s.pictures.fetchRemove(id) orelse return;
        s.drop(p.value);
        var i: usize = s.shown.items.len;
        while (i > 0) {
            i -= 1;
            if (s.shown.items[i].id == id) _ = s.shown.orderedRemove(i);
        }
        if (p.value.pixels != null) for (s.waiting.items, 0..) |x, n| if (x == id) {
            _ = s.waiting.orderedRemove(n);
            break;
        };
    }

    pub fn place(s: *Store, p: Placed) !void {
        for (s.shown.items) |*x| if (x.id == p.id and x.copy == p.copy) {
            if (x.z != p.z) s.sorted = false;
            x.* = p;
            return;
        };
        try s.shown.append(s.gpa, p);
        s.sorted = false;
    }
    pub fn unplace(s: *Store, id: u32, copy: u32) void {
        for (s.shown.items, 0..) |x, i| if (x.id == id and x.copy == copy) {
            _ = s.shown.orderedRemove(i);
            return;
        };
    }
    pub fn sort(s: *Store) void {
        if (!s.sorted) std.mem.sort(Placed, s.shown.items, {}, Placed.before);
        s.sorted = true;
    }

    /// Send what is new, before drawing.
    pub fn flush(s: *Store) !void {
        var from: usize = 0;
        while (from < s.waiting.items.len) {
            const ids = s.waiting.items[from..];
            var n: usize = 0;
            var w: u32 = 1;
            var h: u32 = 0;
            for (ids) |id| {
                const p = s.pictures.get(id).?;
                const big = p.w * p.h > alone;
                if (n > 0 and (big or h + p.h > sheet_height)) break;
                n += 1;
                w = @max(w, p.w);
                h += p.h;
                if (big) break;
            }
            from += n;
            try s.send(ids[0..n], w, @max(h, 1));
        }
        s.waiting.clearRetainingCapacity();
    }
    fn send(s: *Store, ids: []const u32, w: u32, h: u32) !void {
        const row = @as(usize, w) * 4;
        const out = try s.gpa.alloc(u8, row * h);
        defer s.gpa.free(out);
        @memset(out, 0);
        const texture = s.last;
        s.last = if (s.last == std.math.maxInt(u32)) first_texture else s.last + 1;
        try s.sheets.ensureUnusedCapacity(s.gpa, 1);
        const image = try s.dev.createImage(.{ .width = @intCast(w), .height = @intCast(h), .format = .rgba8, .data = blk: {
            var y: usize = 0;
            for (ids) |id| {
                const p = s.pictures.getPtr(id).?;
                const own = @as(usize, p.w) * 4;
                for (0..p.h) |j| @memcpy(out[(y + j) * row ..][0..own], p.pixels.?[j * own ..][0..own]);
                y += p.h;
            }
            break :blk &.{out};
        } });
        errdefer s.dev.destroy(image);
        const view_of = try s.dev.createView(.{ .texture = .{ .image = image } });
        s.sheets.putAssumeCapacity(texture, .{ .image = image, .view = view_of, .w = f(w), .h = f(h), .used = ids.len });
        var y: u32 = 0;
        for (ids) |id| {
            const p = s.pictures.getPtr(id).?;
            s.gpa.free(p.pixels.?);
            p.pixels = null;
            p.sheet = texture;
            p.y = y;
            y += p.h;
        }
    }
};

/// Half as wide and high, each pixel the average of four.
fn halved(gpa: Allocator, px: []const u8, w: u32, h: u32) ![]u8 {
    const nw: usize = w / 2;
    const nh: usize = h / 2;
    const out = try gpa.alloc(u8, nw * nh * 4);
    const row = @as(usize, w) * 4;
    for (0..nh) |y| for (0..nw) |x| for (0..4) |c| {
        const at = 2 * y * row + 8 * x + c;
        out[(y * nw + x) * 4 + c] = @intCast((@as(u32, px[at]) + px[at + 4] + px[at + row] + px[at + row + 4] + 2) / 4);
    };
    return out;
}

test "halving averages" {
    const px = [_]u8{ 0, 0, 0, 255, 100, 0, 0, 255, 100, 0, 0, 255, 200, 0, 0, 255 };
    const out = try halved(std.testing.allocator, &px, 2, 2);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualSlices(u8, &.{ 100, 0, 0, 255 }, out);
}

test "deeper pictures come first" {
    var s: Store = .{ .gpa = std.testing.allocator, .dev = undefined };
    defer s.deinit();
    const at: Placed = .{ .id = 9, .z = 5, .x = 0, .y = 0, .w = 1, .h = 1 };
    try s.place(at);
    var low = at;
    low.id = 3;
    low.z = -20;
    try s.place(low);
    low.copy = 2;
    low.id = 2;
    try s.place(low);
    s.sort();
    try std.testing.expectEqual(2, s.shown.items[0].id);
    try std.testing.expectEqual(9, s.shown.items[2].id);
    // The same copy moves.
    low.x = 7;
    try s.place(low);
    try std.testing.expectEqual(3, s.shown.items.len);
    s.unplace(2, 2);
    try std.testing.expectEqual(3, s.shown.items[0].id);
}
