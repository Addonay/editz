//! Native scene construction. Text is shaped by Cozmic and cached between
//! frames. Use the UNORM surface so editor palette values stay in sRGB.
const std = @import("std");
const z = @import("zer0");
const gpu = @import("gpu");
const icons = @import("icons.zig");
const Box = @import("layout.zig").Box;
const scene = z.scene;
const Color = scene.color_space.LinearPremul;
const owner = scene.ids.MountId.init(1, 1);
const Label = z.renderer.ShapedLabel;
const Binding = z.renderer.gpu_renderer.TextureBinding;
pub const Snapshot = scene.snapshot.SceneSnapshot;
const Allocator = std.mem.Allocator;

pub fn rgb(c: u24) Color {
    return .{ .r = f(c >> 16) / 255, .g = f((c >> 8) & 255) / 255, .b = f(c & 255) / 255, .a = 1 };
}
pub fn f(n: anytype) f32 {
    return @floatFromInt(n);
}

fn font(engine: *z.renderer.TextEngine, io: std.Io, pattern: []const u8, family: []const u8, italic: bool) !void {
    const a = engine.allocator;
    const r = try std.process.run(a, io, .{ .argv = &.{ "fc-match", "-f", "%{file}", "--", pattern }, .stdout_limit = .limited(8192) });
    defer a.free(r.stdout);
    defer a.free(r.stderr);
    if (!r.term.success() or r.stdout.len == 0) return error.FontNotFound;
    _ = try engine.loadFontFileWithOptions(io, r.stdout, .{ .family = family, .mono = true, .style = if (italic) .italic else .normal });
}

pub const Canvas = struct {
    a: Allocator,
    engine: z.renderer.TextEngine,
    atlas: icons.Atlas,
    snap: *Snapshot = undefined,
    clip: scene.ids.ClipId = undefined,
    frame: u64 = 0,
    labels: std.ArrayList(Label) = .empty,
    used: usize = 0,
    mono: f32,
    ui: f32,

    pub fn init(dev: *gpu.Device, args: std.process.Init) !Canvas {
        const a = args.gpa;
        var engine = try z.renderer.TextEngine.init(a, dev, 1024, 1024);
        errdefer engine.deinit();
        engine.bindRaster();
        try font(&engine, args.io, "Iosevka Nerd Font Mono,monospace:weight=50", "Code", false);
        try font(&engine, args.io, "Iosevka Nerd Font Mono,monospace:weight=50:slant=100", "Code", true);
        try font(&engine, args.io, "Iosevka Nerd Font,monospace", "UI", false);
        font(&engine, args.io, "DejaVu Sans Mono", "Fallback", false) catch {};
        var sample = try Label.init(a, 16, 27);
        defer sample.deinit();
        _ = try sample.update(&engine, .{ .text = "0", .family = "Code", .font_size = 24, .line_height = 31 });
        const mono = sample.measured_width / 24;
        _ = try sample.update(&engine, .{ .text = "0", .family = "UI", .font_size = 16, .line_height = 27 });
        return .{
            .a = a,
            .engine = engine,
            .atlas = try icons.Atlas.init(dev, args),
            .mono = if (mono > 0) mono else 0.6,
            .ui = @max(7, sample.measured_width),
        };
    }
    pub fn deinit(c: *Canvas) void {
        for (c.labels.items) |*l| l.deinit();
        c.labels.deinit(c.a);
        c.atlas.deinit(c.engine.dev);
        c.engine.deinit();
    }

    pub fn begin(c: *Canvas, snap: *Snapshot) void {
        c.snap = snap;
        c.engine.bindRaster();
        c.frame += 1;
        c.used = 0;
        c.resetClip();
    }
    pub fn resolve(raw: ?*anyopaque, id: u32) ?Binding {
        const c: *Canvas = @ptrCast(@alignCast(raw.?));
        if (id == icons.texture_id) return .{ .view = c.atlas.view, .sampler = c.engine.atlas_sampler };
        const r = c.engine.resolver();
        return r.resolve_fn(r.ctx, id);
    }

    pub fn crop(c: *Canvas, b: Box) !void {
        const s = c.snap;
        c.clip = try s.clips.add(s.clips.root_id, s.transforms.root_id, .rect, .{ .rect = .init(b.x, b.y, @max(0, b.w), @max(0, b.h)) });
    }
    pub fn resetClip(c: *Canvas) void {
        c.clip = c.snap.clips.root_id;
    }
    pub fn box(c: *Canvas, b: Box, radius: f32, color: u24) !void {
        if (b.w <= 0 or b.h <= 0) return;
        const s = c.snap;
        const r = z.Rect.init(b.x, b.y, b.w, b.h);
        if (radius <= 0) return s.paint.emitSolidRect(s.transforms.root_id, c.clip, s.effects.root_id, r, rgb(color), owner);
        try s.paint.emitRoundedRect(s.transforms.root_id, c.clip, s.effects.root_id, .{ .rect = r, .radii = .uniform(radius) }, rgb(color), owner);
    }
    pub fn rect(c: *Canvas, x: f32, y: f32, w: f32, h: f32, color: u24) !void {
        try c.box(.{ .x = x, .y = y, .w = w, .h = h }, 0, color);
    }

    pub fn icon(c: *Canvas, which: icons.Icon, x: f32, y: f32, size: f32) !void {
        const r = z.Rect.init(@round(x), @round(y), size, size);
        const s = c.snap;
        try s.paint.emit(.{
            .kind = .image,
            .transform = s.transforms.root_id,
            .clip = c.clip,
            .effect = s.effects.root_id,
            .local_bounds = r,
            .ink_bounds = .fromRect(r),
            .texture_id = icons.texture_id,
            .source_uv = which.uv(),
            .color = .white_opaque,
            .mount = owner,
        });
    }
    pub fn text(c: *Canvas, x: f32, y: f32, color: u24, str: []const u8) !void {
        try c.draw(x, y, color, str, 16, 27, false, false);
    }
    pub fn draw(c: *Canvas, x: f32, y: f32, color: u24, str: []const u8, size: f32, height: f32, code: bool, italic: bool) !void {
        if (str.len == 0 or std.mem.trim(u8, str, " ").len == 0) return;
        if (c.used == c.labels.items.len) {
            try c.labels.ensureUnusedCapacity(c.a, 1);
            c.labels.appendAssumeCapacity(try Label.init(c.a, size, height));
        }
        const label = &c.labels.items[c.used];
        c.used += 1;
        _ = try label.update(&c.engine, .{
            .text = str,
            .family = if (code) "Code" else "UI",
            .wrap = .none,
            .font_size = size,
            .line_height = height,
            .style = if (italic) .italic else .normal,
        });
        const s = c.snap;
        _ = try label.emitToSnapshotCached(&c.engine, s, s.transforms.root_id, c.clip, s.effects.root_id, x, y, rgb(color), owner, c.frame);
    }
};
