//! What is behind the window, blurred: `ext-background-effect-v1` of Wayland,
//! which zer0 does not speak. It has an event queue of its own beside the
//! window's, on the same connection.
const std = @import("std");
const os = @import("zer0").os;

const Proxy = opaque {};
const Interface = extern struct {
    name: [*:0]const u8,
    version: c_int,
    method_count: c_int,
    methods: ?[*]const Message,
    event_count: c_int,
    events: ?[*]const Message,
};
const Message = extern struct { name: [*:0]const u8, signature: [*:0]const u8, types: [*]const ?*const Interface };
const Arg = extern union { i: i32, u: u32, s: ?[*:0]const u8, o: ?*Proxy };
const destroy_flag = 1;

const none = [_]?*const Interface{ null, null, null, null };
const region_types = [_]?*const Interface{&region_interface};
const surface_types = [_]?*const Interface{ &effect_interface, null };
const compositor_methods = [_]Message{
    .{ .name = "create_surface", .signature = "n", .types = &none },
    .{ .name = "create_region", .signature = "n", .types = &region_types },
};
const compositor_interface: Interface = .{ .name = "wl_compositor", .version = 1, .method_count = 2, .methods = &compositor_methods, .event_count = 0, .events = null };
const region_methods = [_]Message{
    .{ .name = "destroy", .signature = "", .types = &none },
    .{ .name = "add", .signature = "iiii", .types = &none },
    .{ .name = "subtract", .signature = "iiii", .types = &none },
};
const region_interface: Interface = .{ .name = "wl_region", .version = 1, .method_count = 3, .methods = &region_methods, .event_count = 0, .events = null };
const manager_methods = [_]Message{
    .{ .name = "destroy", .signature = "", .types = &none },
    .{ .name = "get_background_effect", .signature = "no", .types = &surface_types },
};
const manager_events = [_]Message{.{ .name = "capabilities", .signature = "u", .types = &none }};
const manager_interface: Interface = .{ .name = "ext_background_effect_manager_v1", .version = 1, .method_count = 2, .methods = &manager_methods, .event_count = 1, .events = &manager_events };
const effect_methods = [_]Message{
    .{ .name = "destroy", .signature = "", .types = &none },
    .{ .name = "set_blur_region", .signature = "?o", .types = &none },
};
const effect_interface: Interface = .{ .name = "ext_background_effect_surface_v1", .version = 1, .method_count = 2, .methods = &effect_methods, .event_count = 0, .events = null };

const Lib = struct {
    wl_display_create_queue: *const fn (*Proxy) callconv(.c) ?*anyopaque,
    wl_event_queue_destroy: *const fn (*anyopaque) callconv(.c) void,
    wl_display_roundtrip_queue: *const fn (*Proxy, *anyopaque) callconv(.c) c_int,
    wl_proxy_create_wrapper: *const fn (*Proxy) callconv(.c) ?*Proxy,
    wl_proxy_wrapper_destroy: *const fn (*Proxy) callconv(.c) void,
    wl_proxy_set_queue: *const fn (*Proxy, ?*anyopaque) callconv(.c) void,
    wl_proxy_marshal_array_flags: *const fn (*Proxy, u32, ?*const Interface, u32, u32, [*]Arg) callconv(.c) ?*Proxy,
    wl_proxy_add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    wl_proxy_destroy: *const fn (*Proxy) callconv(.c) void,
};

const Shape = struct { w: i32, h: i32, r: i32 };

pub const Glass = struct {
    lib: std.DynLib = undefined,
    c: Lib = undefined,
    registry_interface: *const Interface = undefined,
    queue: ?*anyopaque = null,
    registry: ?*Proxy = null,
    compositor: ?*Proxy = null,
    manager: ?*Proxy = null,
    effect: ?*Proxy = null,
    can_blur: bool = false,
    last: ?Shape = null,

    /// In place, as events come to it. Without the protocol nothing is
    /// blurred and nothing else changes.
    pub fn init(g: *Glass, w: *os.Window) void {
        g.* = .{};
        const native = switch (w.nativeSurface()) {
            .wayland => |x| x,
            else => return,
        };
        g.lib = std.DynLib.open("libwayland-client.so.0") catch return;
        g.start(@ptrCast(native.display), @ptrCast(native.surface)) catch g.deinit();
    }

    fn start(g: *Glass, display: *Proxy, surface: *Proxy) !void {
        const none_yet = error.NoSymbol;
        errdefer if (g.queue == null) g.lib.close();
        inline for (@typeInfo(Lib).@"struct".field_names) |name| @field(g.c, name) = g.lib.lookup(@FieldType(Lib, name), name) orelse return none_yet;
        g.registry_interface = g.lib.lookup(*const Interface, "wl_registry_interface") orelse return none_yet;
        const queue = g.c.wl_display_create_queue(display) orelse return none_yet;
        g.queue = queue;
        // Objects begin in the queue of what they are made with.
        const own = g.c.wl_proxy_create_wrapper(display) orelse return none_yet;
        defer g.c.wl_proxy_wrapper_destroy(own);
        g.c.wl_proxy_set_queue(own, queue);
        g.registry = g.make(own, 1, g.registry_interface, 1, &.{.{ .o = null }}) orelse return none_yet;
        _ = g.c.wl_proxy_add_listener(g.registry.?, &registry_listener, g);
        if (g.c.wl_display_roundtrip_queue(display, queue) < 0) return error.Gone;
        const manager = g.manager orelse return error.Unknown;
        if (g.compositor == null) return error.Unknown;
        // What it can do comes right after it is bound.
        if (g.c.wl_display_roundtrip_queue(display, queue) < 0) return error.Gone;
        if (!g.can_blur) return error.Unknown;
        g.effect = g.make(manager, 1, &effect_interface, 1, &.{ .{ .o = null }, .{ .o = surface } });
    }

    pub fn deinit(g: *Glass) void {
        const queue = g.queue orelse return;
        if (g.effect) |x| g.send(x, 0, destroy_flag, &.{});
        if (g.manager) |x| g.send(x, 0, destroy_flag, &.{});
        if (g.compositor) |x| g.c.wl_proxy_destroy(x);
        if (g.registry) |x| g.c.wl_proxy_destroy(x);
        g.c.wl_event_queue_destroy(queue);
        g.lib.close();
        g.* = .{};
    }

    /// Whether what is behind the window can be blurred here.
    pub fn works(g: *const Glass) bool {
        return g.effect != null;
    }

    /// Blur behind a window with round corners, from its next frame on.
    pub fn update(g: *Glass, on: bool, w: f32, h: f32, radius: f32) void {
        const effect = g.effect orelse return;
        const now: Shape = if (on) .{ .w = @intFromFloat(w), .h = @intFromFloat(h), .r = @intFromFloat(@ceil(radius)) } else .{ .w = 0, .h = 0, .r = 0 };
        if (g.last) |x| if (std.meta.eql(x, now)) return;
        g.last = now;
        if (!on) return g.send(effect, 1, 0, &.{.{ .o = null }});
        const region = g.make(g.compositor.?, 1, &region_interface, 1, &.{.{ .o = null }}) orelse return;
        const r: usize = @intCast(@min(now.r, @divFloor(now.h, 2)));
        for (0..r) |i| {
            const cut = inset(r, i);
            const y: i32 = @intCast(i);
            for ([_]i32{ y, now.h - 1 - y }) |at| g.send(region, 1, 0, &.{ .{ .i = cut }, .{ .i = at }, .{ .i = now.w - 2 * cut }, .{ .i = 1 } });
        }
        const top: i32 = @intCast(r);
        g.send(region, 1, 0, &.{ .{ .i = 0 }, .{ .i = top }, .{ .i = now.w }, .{ .i = now.h - 2 * top } });
        g.send(effect, 1, 0, &.{.{ .o = region }});
        g.send(region, 0, destroy_flag, &.{});
    }

    fn make(g: *Glass, p: *Proxy, opcode: u32, i: *const Interface, version: u32, args: []const Arg) ?*Proxy {
        var own: [4]Arg = undefined;
        @memcpy(own[0..args.len], args);
        return g.c.wl_proxy_marshal_array_flags(p, opcode, i, version, 0, &own);
    }
    fn send(g: *Glass, p: *Proxy, opcode: u32, flags: u32, args: []const Arg) void {
        var own: [4]Arg = undefined;
        @memcpy(own[0..args.len], args);
        _ = g.c.wl_proxy_marshal_array_flags(p, opcode, null, 1, flags, &own);
    }

    const registry_listener = extern struct {
        global: *const fn (?*anyopaque, *Proxy, u32, [*:0]const u8, u32) callconv(.c) void = onGlobal,
        remove: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void = onRemove,
    }{};
    const manager_listener = extern struct {
        capabilities: *const fn (?*anyopaque, *Proxy, u32) callconv(.c) void = onCapabilities,
    }{};

    fn onGlobal(data: ?*anyopaque, registry: *Proxy, name: u32, interface: [*:0]const u8, _: u32) callconv(.c) void {
        const g: *Glass = @ptrCast(@alignCast(data.?));
        for ([_]*const Interface{ &compositor_interface, &manager_interface }) |i| {
            if (!std.mem.eql(u8, std.mem.span(i.name), std.mem.span(interface))) continue;
            const p = g.make(registry, 0, i, 1, &.{ .{ .u = name }, .{ .s = i.name }, .{ .u = 1 }, .{ .o = null } }) orelse return;
            if (i == &compositor_interface) {
                g.compositor = p;
            } else {
                g.manager = p;
                _ = g.c.wl_proxy_add_listener(p, &manager_listener, g);
            }
        }
    }
    fn onRemove(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}
    fn onCapabilities(data: ?*anyopaque, _: *Proxy, flags: u32) callconv(.c) void {
        const g: *Glass = @ptrCast(@alignCast(data.?));
        g.can_blur = flags & 1 != 0;
    }
};

/// How much a round corner takes from row `i`.
fn inset(r: usize, i: usize) i32 {
    const f: f32 = @floatFromInt(r);
    const dy = f - @as(f32, @floatFromInt(i)) - 0.5;
    return @intFromFloat(@round(f - @sqrt(f * f - dy * dy)));
}

test "corners are cut most at the top" {
    try std.testing.expectEqual(5, inset(8, 0));
    try std.testing.expectEqual(0, inset(8, 7));
}
