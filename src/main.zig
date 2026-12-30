const std = @import("std");
const z = @import("zer0");
const gpu = @import("gpu");
const vk = gpu.vulkan;
const gfx = @import("graphics.zig");
const App = @import("editor.zig").App;
const theme = @import("syntax.zig");

const help =
    \\editz [--smoke] [folder] [file[:line[:column]]]...
    \\Open a native Editz window. Ctrl+E finds files, Ctrl+P lists commands.
    \\
;

pub fn main(args: std.process.Init) !void {
    const argv = (try args.minimal.args.toSlice(args.arena.allocator()))[1..];
    if (argv.len == 1 and (std.mem.eql(u8, argv[0], "--help") or std.mem.eql(u8, argv[0], "-h")))
        return std.Io.File.stdout().writeStreamingAll(args.io, help);
    const a = args.gpa;
    const smoke = argv.len > 0 and std.mem.eql(u8, argv[0], "--smoke");
    var app = try App.init(args, if (smoke) argv[1..] else argv);
    defer app.deinit();
    const platform = try z.os.Platform.init(.{ .allocator = a, .app_id = "dev.editz.Editz" });
    defer platform.deinit();
    const window = try platform.createWindow(.{
        .title = if (app.active()) |d| try std.fmt.allocPrint(args.arena.allocator(), "editz — {s}", .{d.name()}) else "editz",
        .size = .{ .width = 1360, .height = 756 },
        .min_size = .{ .width = 360, .height = 240 },
        .accept_drops = false,
    });
    defer window.destroy();
    window.setTextInput(.{});
    const surface = try z.app.platform.nativeSurface(window);
    var ctx = try vk.Context.init(switch (surface) {
        .x11 => .x11,
        .wayland => .wayland,
    }, .any);
    defer ctx.deinit();
    const initial = window.pixelSize();
    var chain = try vk.WindowSwapchain.init(&ctx, surface, initial.width, initial.height, .{ .linear_blending = false });
    defer chain.deinit();
    var device = try gpu.Device.init(a, .{
        .backend = ctx.device_options(),
        .defaults = .{ .color_format = chain.color_format, .depth_format = .depth },
    });
    defer device.deinit();
    var renderer = try z.renderer.GpuRenderer.init(a, &device, 131072);
    defer renderer.deinit();
    var canvas = try gfx.Canvas.init(&device, args);
    defer canvas.deinit();
    defer ctx.wait_idle();
    var presented: usize = 0;
    var dirty = true;
    var retry = false;
    while (!app.quit) {
        platform.pump(if (dirty) (if (retry) 4 * std.time.ns_per_ms else 0) else app.timeout());
        while (platform.next()) |event| {
            if (app.event(window, event.data) catch |err| app.report(err)) dirty = true;
            if (app.quit) break;
        }
        if (app.quit) break;
        if (app.tick()) dirty = true;
        if (!dirty) continue;
        const size = window.logicalSize();
        const px = window.pixelSize();
        if (!window.isVisible() or px.width == 0 or px.height == 0 or size.width < 1 or size.height < 1) {
            dirty = false;
            continue;
        }
        const scale = @as(f64, @floatFromInt(px.width)) / size.width;
        const frame = canvas.frame + 1;
        var snap = try gfx.Snapshot.init(a, @fromBackingInt(@intCast(frame)), .{
            .device = 1,
            .surface = 1,
            .scene = frame,
            .sequence = 0,
        }, .init(0, 0, size.width, size.height), scale);
        defer snap.deinit();
        canvas.begin(&snap);
        try app.paint(&canvas, size.width, size.height, window);
        const prep = try renderer.prepareSnapshot(&snap, .{
            .color_format = chain.color_format,
            .depth_format = .depth,
            .sample_count = 1,
        }, px.width, px.height, gfx.rgb(theme.bg), .{ .ctx = &canvas, .resolve_fn = gfx.Canvas.resolve });
        const swap = try chain.acquire(px.width, px.height) orelse {
            retry = true;
            continue;
        };
        canvas.engine.syncAtlasToGpu();
        renderer.executePass(prep, .{ .swapchain = swap }, true);
        try chain.present();
        presented += 1;
        if (smoke and presented == 3) {
            std.debug.print("editz presented three frames on {s}\n", .{@tagName(surface)});
            return;
        }
        dirty = smoke or chain.needs_recreate;
        retry = dirty;
    }
}

test {
    _ = @import("document.zig");
    _ = @import("project.zig");
    _ = @import("syntax.zig");
    _ = @import("layout.zig");
    _ = @import("editor.zig");
}
