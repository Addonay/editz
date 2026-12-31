//! Native scene construction. Text is shaped by Cozmic and cached between
//! frames. Use the UNORM surface so editor palette values stay in sRGB.
const std = @import("std");
const z = @import("zer0");
const gpu = @import("gpu");
const icons = @import("icons.zig");
const others = @import("../screen/others.zig");
const Others = others.Others;
const term = @import("../screen/term.zig");
const pictures = @import("pictures.zig");
const Box = @import("layout.zig").Box;
const canvas = @import("../screen/canvas.zig");
const Ink = canvas.Color;
const Rect = canvas.Rect;
const scene = z.scene;
const Color = scene.color_space.LinearPremul;
const owner = scene.ids.MountId.init(1, 1);
const Label = z.renderer.ShapedLabel;
const Binding = z.renderer.gpu_renderer.TextureBinding;
pub const Snapshot = scene.snapshot.SceneSnapshot;
const Allocator = std.mem.Allocator;

pub fn rgb(c: Ink) Color {
    const a = f(c.a) / 255;
    return .{ .r = f(c.r) / 255 * a, .g = f(c.g) / 255 * a, .b = f(c.b) / 255 * a, .a = a };
}
pub fn f(n: anytype) f32 {
    return @floatFromInt(n);
}

/// Load what Fontconfig finds under a name of our own.
fn font(engine: *z.renderer.TextEngine, io: std.Io, pattern: []const u8, family: []const u8) !void {
    const a = engine.allocator;
    const r = try std.process.run(a, io, .{ .argv = &.{ "fc-match", "-f", "%{file}", "--", pattern }, .stdout_limit = .limited(8192) });
    defer a.free(r.stdout);
    defer a.free(r.stderr);
    if (!r.term.success() or r.stdout.len == 0) return error.FontNotFound;
    try register(engine, r.stdout, 0, family);
}
fn register(engine: *z.renderer.TextEngine, file: []const u8, index: i32, family: []const u8) !void {
    // By its path: the file is mapped once it is needed. Loading it would
    // keep a copy of all of it, and some fonts have 15 MB.
    const id = try engine.fsys.dbMut().addFace(file, @intCast(index), &.{family}, family, 400, .normal, .normal, true);
    try engine.fsys.addFontSource(id, file, @intCast(index), false, true, null);
    try engine.raster.addFromFontSystem(&engine.fsys, &.{id});
    engine.bindRaster();
}

pub const Face = enum { plain, bold, italic };
pub const Look = struct { size: f32, height: f32, face: Face = .plain };

pub const Canvas = struct {
    a: Allocator,
    engine: z.renderer.TextEngine,
    atlas: icons.Atlas,
    pics: *const pictures.Store = undefined,
    snap: *Snapshot = undefined,
    frame_clip: scene.ids.ClipId = undefined,
    clip: scene.ids.ClipId = undefined,
    frame: u64 = 0,
    labels: std.ArrayList(Label) = .empty,
    used: usize = 0,
    /// Names of the fonts in use. Each choice gets new ones, as the engine
    /// keeps what it has loaded.
    names: std.EnumArray(Face, [16]u8) = undefined,
    name_len: std.EnumArray(Face, usize) = .initFill(0),
    chosen: u32 = 0,
    /// What they were chosen for.
    of: u64 = 0,
    /// Fonts for what these lack, and which of them the engine has got.
    others: ?*Others = null,
    given: std.StaticBitSet(256) = .empty,
    /// How wide a letter is, for a font size of 1.
    /// All letters have the same width.
    fixed: bool = true,
    advance: f32 = 0.5,
    /// The last of the clips that were made for this frame.
    within: Rect = canvas.everywhere,

    pub fn init(a: Allocator, io: std.Io, dev: *gpu.Device) !Canvas {
        var engine = try z.renderer.TextEngine.init(a, dev, 1024, 1024);
        errdefer engine.deinit();
        engine.bindRaster();
        font(&engine, io, "DejaVu Sans Mono", "Fallback") catch {};
        return .{ .a = a, .engine = engine, .atlas = try icons.Atlas.init(a, dev) };
    }
    pub fn deinit(c: *Canvas) void {
        for (c.labels.items) |*l| l.deinit();
        c.labels.deinit(c.a);
        c.atlas.deinit(c.engine.dev);
        c.engine.deinit();
    }

    pub fn setFont(c: *Canvas, io: std.Io, family: []const u8, weight: i32) !void {
        const of = std.hash.Wyhash.hash(@as(u32, @bitCast(weight)), family);
        if (c.of == of) return;
        c.engine.bindRaster();
        c.chosen += 1;
        // Fontconfig's own numbers for thin, regular and bold.
        const w: i32 = if (weight < 350) 50 else if (weight < 450) 80 else if (weight < 550) 100 else 180;
        for (std.enums.values(Face)) |x| {
            const style = switch (x) {
                .plain => try std.fmt.allocPrint(c.a, "{s},monospace:weight={d}", .{ family, w }),
                .bold => try std.fmt.allocPrint(c.a, "{s},monospace:weight={d}", .{ family, @max(w + 100, 180) }),
                .italic => try std.fmt.allocPrint(c.a, "{s},monospace:weight={d}:slant=100", .{ family, w }),
            };
            defer c.a.free(style);
            const name = try std.fmt.bufPrint(c.names.getPtr(x), "{t}{d}", .{ x, c.chosen });
            c.name_len.set(x, name.len);
            try font(&c.engine, io, style, name);
        }
        const one = try c.measure("0", 100, .plain);
        c.fixed = @abs(one - try c.measure("i", 100, .plain)) < 0.5 and @abs(one - try c.measure("M", 100, .plain)) < 0.5;
        // Cells for letters of different widths have room for usual words.
        const usual = "The quick brown fox jumps over_the lazy dog 0123.zig";
        c.advance = if (c.fixed) one / 100 else 1.06 * (try c.measure(usual, 100, .plain)) / 100 / @as(f32, usual.len);
        if (c.advance <= 0) c.advance = 0.6;
        c.of = of;
    }
    /// How wide a piece of text is.
    pub fn measure(c: *Canvas, s: []const u8, size: f32, face: Face) !f32 {
        if (s.len == 0) return 0;
        var sample = try Label.init(c.a, size, size);
        defer sample.deinit();
        _ = try sample.update(&c.engine, .{ .text = s, .family = c.nameOf(face), .wrap = .none, .font_size = size, .line_height = size });
        return sample.measured_width;
    }
    fn nameOf(c: *const Canvas, x: Face) []const u8 {
        return c.names.getPtrConst(x)[0..c.name_len.get(x)];
    }

    pub fn begin(c: *Canvas, snap: *Snapshot) void {
        c.snap = snap;
        c.engine.bindRaster();
        c.frame += 1;
        c.used = 0;
        c.frame_clip = snap.clips.root_id;
        c.resetClip();
    }
    pub fn resolve(raw: ?*anyopaque, id: u32) ?Binding {
        const c: *Canvas = @ptrCast(@alignCast(raw.?));
        if (id == icons.texture_id) return .{ .view = c.atlas.view, .sampler = c.engine.atlas_sampler };
        if (id >= pictures.first_texture) return .{ .view = c.pics.view(id) orelse return null, .sampler = c.engine.atlas_sampler };
        const r = c.engine.resolver();
        return r.resolve_fn(r.ctx, id);
    }

    // Every local scissor inherits the outer rounded clip. Pixel alpha
    // remains zero outside it, even for the title and status backgrounds.
    pub fn windowClip(c: *Canvas, w: f32, h: f32, radius: f32) !void {
        if (radius <= 0) return;
        const s = c.snap;
        c.frame_clip = try s.clips.add(s.clips.root_id, s.transforms.root_id, .rounded_rect, .{
            .rect = .init(0, 0, w, h),
            .radii = .uniform(radius),
        });
        c.resetClip();
    }
    pub fn outline(c: *Canvas, w: f32, h: f32, radius: f32, color: Ink) !void {
        const s = c.snap;
        const r = z.Rect.init(0, 0, w, h);
        try s.paint.emit(.{ .kind = .border, .transform = s.transforms.root_id, .clip = c.frame_clip, .effect = s.effects.root_id, .local_bounds = r, .ink_bounds = .fromRect(r), .border_width = 1, .radii = .uniform(radius), .color = rgb(color), .mount = owner });
    }

    /// Keep to a part of the window, in device pixels.
    pub fn keep(c: *Canvas, r: Rect, top: f32, k: f32) !void {
        if (std.meta.eql(r, c.within)) return;
        if (std.meta.eql(r, canvas.everywhere)) return c.resetClip();
        const s = c.snap;
        c.clip = try s.clips.add(c.frame_clip, s.transforms.root_id, .rect, .{ .rect = .init(r.x * k, (r.y + top) * k, @max(0, r.w) * k, @max(0, r.h) * k) });
        c.within = r;
    }
    pub fn resetClip(c: *Canvas) void {
        c.clip = c.frame_clip;
        c.within = canvas.everywhere;
    }
    /// A shape on whole device pixels, `k` points each.
    pub fn shape(c: *Canvas, x: canvas.Shape, clip: Rect, top: f32, k: f32) !void {
        const x0 = @round(x.rect.x);
        const y0 = @round(x.rect.y);
        const w = @round(x.rect.right()) - x0;
        const h = @round(x.rect.bottom()) - y0;
        if (w <= 0 or h <= 0 or x.color.a == 0) return;
        try c.keep(clip, top, k);
        const s = c.snap;
        const r = z.Rect.init(x0 * k, (y0 + top) * k, w * k, h * k);
        const color = rgb(x.color);
        const most = @min(w, h) / 2;
        const radii: @FieldType(scene.paint_record.PaintOp, "radii") = .{ .tl = @min(x.radii[0], most) * k, .tr = @min(x.radii[1], most) * k, .br = @min(x.radii[2], most) * k, .bl = @min(x.radii[3], most) * k };
        if (x.blur > 0) return s.paint.emit(.{ .kind = .shadow, .transform = s.transforms.root_id, .clip = c.clip, .effect = s.effects.root_id, .local_bounds = r, .ink_bounds = z.scene.geometry.InkBounds.fromRect(r).expand(x.blur * k * 2), .radii = radii, .color = color, .blur_sigma = x.blur * k / 2, .shadow_step = true, .mount = owner });
        if (radii.tl + radii.tr + radii.br + radii.bl == 0) return s.paint.emitSolidRect(s.transforms.root_id, c.clip, s.effects.root_id, r, color, owner);
        try s.paint.emitRoundedRect(s.transforms.root_id, c.clip, s.effects.root_id, .{ .rect = r, .radii = radii }, color, owner);
    }
    pub fn box(c: *Canvas, b: Box, radius: f32, color: Ink) !void {
        if (b.w <= 0 or b.h <= 0) return;
        const s = c.snap;
        const r = z.Rect.init(b.x, b.y, b.w, b.h);
        if (radius <= 0) return s.paint.emitSolidRect(s.transforms.root_id, c.clip, s.effects.root_id, r, rgb(color), owner);
        try s.paint.emitRoundedRect(s.transforms.root_id, c.clip, s.effects.root_id, .{ .rect = r, .radii = .uniform(radius) }, rgb(color), owner);
    }
    pub fn rect(c: *Canvas, x: f32, y: f32, w: f32, h: f32, color: Ink) !void {
        try c.box(.{ .x = x, .y = y, .w = w, .h = h }, 0, color);
    }

    pub fn tint(c: *Canvas, which: icons.Icon, x: f32, y: f32, size: f32, color: Ink) !void {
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
            .color = rgb(color),
            .mount = owner,
        });
    }
    /// Show a picture whose place is in device pixels, `k` points each.
    pub fn picture(c: *Canvas, store: *const pictures.Store, p: pictures.Placed, top: f32, k: f32) !void {
        const texture, const uv = store.source(p) orelse return;
        try c.keep(p.clip, top, k);
        const r = z.Rect.init(@round(p.x) * k, (@round(p.y) + top) * k, p.w * k, p.h * k);
        const s = c.snap;
        try s.paint.emit(.{
            .kind = .image,
            .transform = s.transforms.root_id,
            .clip = c.clip,
            .effect = s.effects.root_id,
            .local_bounds = r,
            .ink_bounds = .fromRect(r),
            .texture_id = texture,
            .source_uv = uv,
            .color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
            .mount = owner,
        });
    }

    /// Give the engine the fonts that a text needs.
    fn lend(c: *Canvas, str: []const u8) void {
        const o = c.others orelse return;
        var i: usize = 0;
        while (i < str.len) {
            if (str[i] < 0xcc) {
                i += 1;
                continue;
            }
            const q = term.decodeChar(str[i..]);
            i += q.len;
            // Symbols that all fonts for code have, and icons of their own.
            if ((q.cp >= 0x2000 and q.cp < 0x2300) or (q.cp >= 0x2500 and q.cp < 0x2600) or (q.cp >= 0xe000 and q.cp < 0xf900)) continue;
            const n = o.pick(q.cp, q.wide or others.emoji(q.cp)) orelse continue;
            if (c.given.isSet(n)) continue;
            c.given.set(n);
            var name: [16]u8 = undefined;
            const from = o.fonts[n];
            register(&c.engine, from.file, from.index, std.fmt.bufPrint(&name, "Other{d}", .{n}) catch continue) catch {};
        }
    }

    pub fn draw(c: *Canvas, x: f32, y: f32, color: Ink, str: []const u8, look: Look) !void {
        if (str.len == 0 or std.mem.trim(u8, str, " ").len == 0) return;
        if (c.used == c.labels.items.len) {
            try c.labels.ensureUnusedCapacity(c.a, 1);
            c.labels.appendAssumeCapacity(try Label.init(c.a, look.size, look.height));
        }
        c.lend(str);
        const label = &c.labels.items[c.used];
        c.used += 1;
        _ = try label.update(&c.engine, .{
            .text = str,
            .family = c.nameOf(look.face),
            .wrap = .none,
            // Also what is read from the right.
            .alignment = .left,
            .font_size = look.size,
            .line_height = look.height,
        });
        const s = c.snap;
        _ = try label.emitToSnapshotCached(&c.engine, s, s.transforms.root_id, c.clip, s.effects.root_id, x, y, rgb(color), owner, c.frame);
        // The engine mixes by coverage alone, which leaves light letters thin.
        // Once more on top, as strong as the curve for this colour asks for.
        const more = (@import("../screen/gfx.zig").Curve.of(color).at(0.5) - 0.5) * 4;
        if (more > 0.05) _ = try label.emitToSnapshotCached(&c.engine, s, s.transforms.root_id, c.clip, s.effects.root_id, x, y, rgb(color.alpha(f(color.a) / 255 * @min(more, 1))), owner, c.frame);
    }
};
