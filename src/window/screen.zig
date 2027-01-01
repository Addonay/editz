//! The native window that the editor draws in. It keeps what is on screen, as
//! cells of text and pictures at depths around them, and puts that on the GPU
//! together with the buttons of the window. Everything the editor sees is in
//! device pixels, measured from its first row, a little below the edge of the
//! window; the window's own parts are in logical points.
const std = @import("std");
const others = @import("../screen/others.zig");
const bidi = @import("../text/bidi.zig");
const z = @import("zer0");
const gpu = @import("gpu");
const wuffz = @import("wuffz");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const scene = @import("scene.zig");
const layout = @import("layout.zig");
const titlebar = @import("titlebar.zig");
const pictures = @import("pictures.zig");
const Glass = @import("glass.zig").Glass;
const Input = @import("input.zig").Input;
const App = @import("../ui/ui.zig").App;
const vk = gpu.vulkan;
const os = z.os;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Canvas = canvas.Canvas;
const Color = canvas.Color;
const Cell = term.Cell;
const f = scene.f;
const ms = std.time.ns_per_ms;

/// Half of a blink, as in the code.
const blink = 530;
/// A window that is out of view is not told when to draw, and does so rarely.
const unseen: i64 = 100;

pub const Options = struct { app_id: []const u8, title: []const u8 = "editz", size: Size = own.default_size };
const own = @import("../ui/window.zig");
const Size = own.Size;

/// Xlib ends the program when its server goes away, so unsaved work has to be
/// kept from inside of that.
const Farewell = struct {
    var app: ?*App = null;
    const Set = *const fn (?*const fn (?*anyopaque) callconv(.c) c_int) callconv(.c) ?*const anyopaque;

    fn arm(a: *App) void {
        var lib = std.DynLib.open("libX11.so.6") catch return;
        const set = lib.lookup(Set, "XSetIOErrorHandler") orelse return;
        app = a;
        _ = set(gone);
    }
    fn gone(_: ?*anyopaque) callconv(.c) c_int {
        const a = app orelse return 0;
        app = null;
        a.rescue();
        return 0;
    }
};

pub const Screen = struct {
    io: Io,
    gpa: Allocator,
    /// Also end `poll` when this can be read.
    wake: i32 = -1,
    watched: i32 = -1,

    platform: *os.Platform,
    window: *os.Window,
    shape: titlebar.Shape = .{},
    glass: Glass = .{},
    title: titlebar.Titlebar = .{},
    ctx: vk.Context,
    chain: vk.WindowSwapchain,
    device: gpu.Device,
    renderer: z.renderer.GpuRenderer,
    paint: scene.Canvas,
    pics: pictures.Store,
    input: Input = .{},
    app: ?*App = null,
    /// Shapes and pictures that come and go together, by depth.
    sheets: std.ArrayList(Sheet) = .empty,
    /// Pictures of others on the GPU, and the frame that last had them.
    stamps: std.AutoHashMapUnmanaged(u32, usize) = .empty,

    /// What to open the next window with.
    size: Size,
    cols: usize = 0,
    rows: usize = 0,
    cw: f32 = 8,
    ch: f32 = 27,
    wide: f32 = 0,
    /// Device pixels in a point.
    scale: f32 = 1,
    /// Rows of text for the sidebar and the bars, in points; 0 for automatic.
    text_size: i32 = 0,
    text_px: f32 = 14,
    background: Color = .hex(0x101014),
    foreground: ?Color = null,
    cursor_color: ?Color = null,
    base: Color = .hex(0x101014),
    /// Below 1, what is behind the window shines through.
    opacity: f32 = 1,
    cursor_ink: Color = .hex(0x74ade8),
    // What terminals differ in, and this window can always do.
    comptime graphics: bool = true,
    comptime files: bool = true,
    comptime pixel_mouse: bool = true,

    front: []Cell = &.{},
    back: []Cell = &.{},
    list: List = .{},
    cursor: ?[2]i32 = null,
    /// Where typed text goes, for input methods.
    caret: ?canvas.Rect = null,
    cursor_shape: u8 = 6,
    pointer: []const u8 = "",
    titled: u64 = 0,
    watching: bool = false,
    typed_at: i64 = 0,
    drawn_blink: bool = true,
    /// The window has to be drawn again.
    dirty: bool = true,
    /// The desktop was not ready for another frame.
    late: bool = false,
    /// When a frame was sent that the Wayland compositor has yet to show; it
    /// tells when the next one can come.
    sent: ?i64 = null,
    drew: usize = 0,

    /// In place, as the parts point at each other.
    pub fn init(t: *Screen, io: Io, gpa: Allocator, o: Options) !void {
        term.catchQuit();
        const platform = try os.Platform.init(.{ .allocator = gpa, .app_id = o.app_id });
        errdefer platform.deinit();
        const window = try platform.createWindow(.{
            .title = o.title,
            .size = .{ .width = o.size.width, .height = o.size.height },
            .min_size = .{ .width = own.smallest.width, .height = own.smallest.height },
            .mode = if (o.size.maximized) .maximized else .normal,
            .accept_drops = false,
            .decorations = .none,
            .transparent = true,
        });
        errdefer window.destroy();
        setIcon(window, gpa) catch |e| std.log.warn("The window has no icon: {s}", .{@errorName(e)});
        t.* = .{
            .size = o.size,
            .io = io,
            .gpa = gpa,
            .platform = platform,
            .window = window,
            .ctx = undefined,
            .chain = undefined,
            .device = undefined,
            .renderer = undefined,
            .paint = undefined,
            .pics = undefined,
        };
        const surface = try z.app.platform.nativeSurface(window);
        t.ctx = try vk.Context.init(switch (surface) {
            .x11 => .x11,
            .wayland => .wayland,
        }, .any);
        errdefer t.ctx.deinit();
        const px = window.pixelSize();
        t.chain = try vk.WindowSwapchain.init(&t.ctx, surface, px.width, px.height, .{ .linear_blending = false, .transparent = true, .externally_paced = surface == .wayland });
        errdefer t.chain.deinit();
        // Each of these exists once for every frame on its way. What they are
        // by default is meant for games.
        var backend = t.ctx.device_options();
        backend.vulkan.transient_staging_buffer_size = 8 << 20;
        backend.vulkan.descriptor_buffer_size = 4 << 20;
        t.device = try gpu.Device.init(gpa, .{
            .backend = backend,
            .uniform_buffer_size = 2 << 20,
            .defaults = .{ .color_format = t.chain.color_format, .depth_format = .depth },
            .pools = .{ .images = 2048, .views = 4096 },
        });
        errdefer t.device.deinit();
        t.renderer = try z.renderer.GpuRenderer.init(gpa, &t.device, 16384);
        errdefer t.renderer.deinit();
        t.paint = try scene.Canvas.init(gpa, io, &t.device);
        t.pics = .init(gpa, &t.device);
        t.paint.pics = &t.pics;
        t.scale = window.scale();
        t.glass.init(window);
    }

    /// Desktops know the icon of an app that is installed. This is for one that
    /// is started from the folder it was built in.
    fn setIcon(window: *os.Window, gpa: Allocator) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const file = for (own.icons) |x| {
            if (x.side == 128) break x.png;
        } else unreachable;
        const pix = try wuffz.Image.decode(arena.allocator(), file, .rgba8);
        try window.setIcon(&.{.{ .width = pix.width, .height = pix.height, .rgba = pix.pixels }});
    }

    pub fn deinit(t: *Screen) void {
        Farewell.app = null;
        t.ctx.wait_idle();
        t.glass.deinit();
        for (t.sheets.items) |*s| s.ops.deinit(t.gpa);
        t.sheets.deinit(t.gpa);
        t.stamps.deinit(t.gpa);
        t.pics.deinit();
        t.paint.deinit();
        t.renderer.deinit();
        t.device.deinit();
        t.chain.deinit();
        t.ctx.deinit();
        t.gpa.free(t.front);
        t.gpa.free(t.back);
        t.list.cells.deinit(t.gpa);
        t.window.destroy();
        t.platform.deinit();
        // The X extension outlives the display.
        t.shape.deinit();
    }

    /// Everything is drawn in the colours of this editor.
    pub fn attach(t: *Screen, a: *App) !void {
        t.app = a;
        if (t.platform.backend() == .x11) Farewell.arm(a);
        try t.setFont(a.g.uiFont(a), a.set.ui_weight);
    }

    /// The font for everything in cells.
    pub fn setFont(t: *Screen, family: []const u8, weight: i32) !void {
        try t.paint.setFont(t.io, family, weight);
        t.measure();
        // What is drawn next must fit the window already, or a click on it
        // would miss.
        _ = try t.resize();
        t.dirty = true;
    }
    fn measure(t: *Screen) void {
        const size: f32 = f(if (t.text_size > 0) t.text_size else 14);
        t.text_px = size * t.scale;
        t.cw = @max(@round(size * t.scale * t.paint.advance), 4);
        t.ch = @max(@round(size * t.scale * 1.7), 8);
    }

    /// How large text in cells really is. Whole pixels in a cell make the
    /// letters of a fixed width a little wider or narrower than asked for.
    pub fn labelSize(t: *const Screen) f32 {
        return if (t.paint.fixed) t.cw / t.paint.advance else t.text_px;
    }

    /// Milliseconds on a steady clock.
    pub fn now(t: *const Screen) i64 {
        return @intCast(@divFloor(Io.Clock.awake.now(t.io).nanoseconds, ms));
    }

    /// The same in nanoseconds.
    pub fn clock(t: *const Screen) i64 {
        return @intCast(Io.Clock.awake.now(t.io).nanoseconds);
    }

    /// Where the editor's own pixels begin.
    pub fn top(t: *const Screen) f32 {
        return @round(layout.above * t.scale);
    }
    /// How high the first row is with the room around it, in points.
    fn strip(t: *const Screen) f32 {
        return (2 * t.top() + t.ch) / t.scale;
    }
    /// The columns at the end of the first row that the window's buttons take.
    pub fn taken(t: *const Screen) i32 {
        return @intFromFloat(@ceil(layout.controls * t.scale / t.cw));
    }
    /// Whether a click there, in points, is for the frame: nothing of the
    /// editor is under it in the first row.
    pub fn empty(t: *const Screen, a: *const App, x: f32, y: f32) bool {
        if (y >= t.top() / t.scale + t.ch / t.scale) return false;
        return a.actAt(x * t.scale, @max(y * t.scale - t.top(), 0)) == null;
    }

    pub fn setTitle(t: *Screen, s: []const u8) !void {
        const hash = std.hash.Wyhash.hash(1, s);
        if (t.titled == hash) return;
        t.titled = hash;
        t.window.setTitle(s);
    }

    pub fn setColors(t: *Screen, bg: ?Color, cursor: ?Color, opacity: f32) !void {
        t.base = bg orelse t.background;
        t.opacity = opacity;
        if (cursor) |c| t.cursor_ink = c;
        t.dirty = true;
    }

    /// 1 to 6: block, underline and bar, the odd ones blinking.
    pub fn setCursor(t: *Screen, shape: u8) !void {
        t.cursor_shape = shape;
    }

    /// Learn when keys are let go, and of keys such as Ctrl alone.
    pub fn watchKeys(t: *Screen, on: bool) !void {
        t.watching = on;
    }

    /// Change the mouse pointer to one of the names CSS has.
    pub fn setPointer(t: *Screen, name: []const u8) !void {
        t.pointer = name;
        t.showPointer();
    }
    pub fn showPointer(t: *Screen) void {
        if (t.title.cursor) |c| return t.window.setCursor(c);
        for (std.enums.values(os.Cursor)) |c| if (std.mem.eql(u8, c.themeName(), t.pointer)) return t.window.setCursor(c);
        t.window.setCursor(.default);
    }

    /// Returns true when the size changed.
    pub fn resize(t: *Screen) !bool {
        const px = t.window.pixelSize();
        if (px.width == 0 or px.height == 0) return false;
        // The size below a maximized window stays what it was.
        switch (t.window.mode()) {
            .normal => t.size = .{ .width = t.window.logicalSize().width, .height = t.window.logicalSize().height, .maximized = false },
            .maximized => t.size.maximized = true,
            else => {},
        }
        const scale = f(px.width) / t.window.logicalSize().width;
        const want = if (t.app) |a| a.set.ui_size else 0;
        const before = .{ t.cols, t.rows, t.cw, t.ch, t.wide };
        t.scale = scale;
        t.text_size = want;
        t.measure();
        const high = f(px.height) - t.top();
        const rows = @max(@floor(high / t.ch), 1);
        // Rows are stretched by a part of a pixel, so that none is cut off
        // and the last one ends where the window does.
        t.ch = @max(high / rows, 1);
        t.wide = f(px.width);
        const cols: usize = @intFromFloat(@max(@floor(t.wide / t.cw), 1));
        if (cols != t.cols or rows != f(t.rows)) {
            const n = cols * @as(usize, @intFromFloat(rows));
            const front = try t.gpa.alloc(Cell, n);
            errdefer t.gpa.free(front);
            const back = try t.gpa.alloc(Cell, n);
            t.gpa.free(t.front);
            t.gpa.free(t.back);
            t.front = front;
            t.back = back;
            @memset(front, .{});
            @memset(back, .{});
            t.cols = cols;
            t.rows = @intFromFloat(rows);
        }
        return !std.meta.eql(before, .{ t.cols, t.rows, t.cw, t.ch, t.wide });
    }

    // ---- text ------------------------------------------------------------

    /// Rows with cells of their own, in the sidebar, which can stand between
    /// two rows of the window. That is how a list scrolls by pixels.
    pub const List = struct {
        cells: std.ArrayList(Cell) = .empty,
        x: i32 = 0,
        y: i32 = 0,
        cols: usize = 0,
        rows: usize = 0,
        /// How many pixels of the first row are out of view.
        slip: f32 = 0,
        /// How many pixels of the first column are.
        slide: f32 = 0,
        /// What is drawn now moves sideways with the text.
        across: bool = false,
        clip: canvas.Rect = canvas.everywhere,
        /// There is one in this frame.
        shown: bool = false,
        /// What is written goes there now.
        open: bool = false,
        /// The cursor is in it.
        cursor: bool = false,
    };
    /// Until `closeList`, cells are those of a list in place of the window's.
    /// They keep their numbers, and there is one more row below and one
    /// more column at the right.
    pub fn openList(t: *Screen, x: i32, y: i32, cols: i32, rows: i32, slip: f32, slide: f32, clip: canvas.Rect) !void {
        const l = &t.list;
        const w: usize = @intCast(@max(cols + 1, 0));
        const h: usize = @intCast(@max(rows + 1, 0));
        l.cells.clearRetainingCapacity();
        try l.cells.appendNTimes(t.gpa, .{}, w * h);
        l.* = .{ .cells = l.cells, .x = x, .y = y, .cols = w, .rows = h, .slip = @round(slip), .slide = @round(slide), .clip = clip, .shown = true, .open = true };
    }
    pub fn closeList(t: *Screen, cursor: bool) void {
        t.list.open = false;
        t.list.cursor = cursor;
    }

    pub fn clear(t: *Screen) void {
        @memset(t.back, .{});
        t.list.shown = false;
        t.list.cursor = false;
    }
    pub fn cell(t: *Screen, x: i32, y: i32) ?*Cell {
        if (t.list.open) {
            const l = &t.list;
            if (x < l.x or y < l.y or x - l.x >= l.cols or y - l.y >= l.rows) return null;
            return &l.cells.items[@as(usize, @intCast(y - l.y)) * l.cols + @as(usize, @intCast(x - l.x))];
        }
        if (x < 0 or y < 0 or x >= t.cols or y >= t.rows) return null;
        return &t.back[@as(usize, @intCast(y)) * t.cols + @as(usize, @intCast(x))];
    }
    pub const write = term.write;
    pub fn put(t: *Screen, x: i32, y: i32, max: i32, style: term.Style, str: []const u8) i32 {
        return term.write(t, x, y, max, style, str);
    }

    pub fn beginFrame(_: *Screen) !void {}

    pub fn endFrame(t: *Screen, cursor: ?[2]i32) !void {
        @memcpy(t.front, t.back);
        t.cursor = cursor;
        if (cursor) |c| t.caret = .{ .x = f(c[0]) * t.cw - t.slid(), .y = f(c[1]) * t.ch - t.slipped(), .w = 1, .h = t.ch };
        t.window.setTextInput(.{ .caret = if (t.caret) |c| .{
            .x = c.x / t.scale,
            .y = (c.y + t.top()) / t.scale,
            .width = c.w / t.scale,
            .height = c.h / t.scale,
        } else .{} });
        t.caret = null;
        t.dirty = true;
        try t.present();
    }

    // ---- pictures --------------------------------------------------------

    /// A shape, or a picture in its own size.
    pub const Op = struct {
        clip: canvas.Rect,
        what: union(enum) { shape: canvas.Shape, picture: struct { id: u32, x: f32, y: f32 } },
    };
    const Sheet = struct {
        id: u32,
        z: i32,
        ops: std.ArrayList(Op) = .empty,

        fn before(_: void, a: Sheet, b: Sheet) bool {
            return if (a.z != b.z) a.z < b.z else a.id < b.id;
        }
    };

    /// Show these, the later ones above, in place of what sheet `id` had.
    pub fn sheet(t: *Screen, id: u32, depth: i32, ops: []const Op) !void {
        const s = for (t.sheets.items) |*s| {
            if (s.id == id) break s;
        } else blk: {
            try t.sheets.append(t.gpa, .{ .id = id, .z = depth });
            std.mem.sort(Sheet, t.sheets.items, {}, Sheet.before);
            for (t.sheets.items) |*s| if (s.id == id) break :blk s;
            unreachable;
        };
        s.ops.clearRetainingCapacity();
        try s.ops.appendSlice(t.gpa, ops);
    }
    /// The picture of a canvas that is kept, for use in a sheet. It is only
    /// sent once.
    pub fn stamp(t: *Screen, c: *const Canvas) !u32 {
        std.debug.assert(c.uid != 0);
        const id = first_stamp + c.uid;
        const e = try t.stamps.getOrPut(t.gpa, id);
        if (!e.found_existing) {
            errdefer _ = t.stamps.remove(id);
            try t.pics.add(id, c);
        }
        e.value_ptr.* = t.drew;
        return id;
    }
    const first_stamp = 0x4000_0000;
    fn forgetStamps(t: *Screen) !void {
        if (t.stamps.count() < 1500) return;
        var old: std.ArrayList(u32) = .empty;
        defer old.deinit(t.gpa);
        var it = t.stamps.iterator();
        while (it.next()) |e| if (e.value_ptr.* + 60 < t.drew) try old.append(t.gpa, e.key_ptr.*);
        // Sheets that did not change since then may still show some.
        for (t.sheets.items) |s| for (s.ops.items) |op| if (op.what == .picture) {
            for (old.items, 0..) |id, i| if (id == op.what.picture.id) {
                _ = old.swapRemove(i);
                break;
            };
        };
        for (old.items) |id| {
            t.pics.remove(id);
            _ = t.stamps.remove(id);
        }
    }

    /// Show `c` with its top-left at pixel (x, y), replacing picture `id`.
    pub fn image(t: *Screen, id: u32, depth: i32, x: f32, y: f32, c: *const Canvas) !void {
        try t.pics.add(id, c);
        try t.pics.place(.{ .id = id, .z = depth, .x = x, .y = y, .w = f(c.w), .h = f(c.h) });
    }
    /// Read a PNG file and fit it into a box of cells.
    pub fn png(t: *Screen, id: u32, depth: i32, x: i32, y: i32, cols: i32, rows: i32, path: []const u8) !void {
        const bytes = Io.Dir.cwd().readFileAlloc(t.io, path, t.gpa, .limited(256 << 20)) catch return t.pics.remove(id);
        defer t.gpa.free(bytes);
        const w = f(cols) * t.cw;
        const h = f(rows) * t.ch;
        try t.pics.addPng(id, bytes, @intFromFloat(@ceil(w)));
        try t.pics.place(.{ .id = id, .z = depth, .x = f(x) * t.cw, .y = f(y) * t.ch, .w = w, .h = h });
    }
    /// Keep a picture without showing it yet.
    pub fn upload(t: *Screen, id: u32, c: *const Canvas) !void {
        try t.pics.add(id, c);
    }
    pub fn uploadPng(t: *Screen, id: u32, bytes: []const u8) !void {
        try t.pics.addPng(id, bytes, null);
    }
    /// Show a part of a picture, in a box of cells or in its own size.
    pub fn placePart(t: *Screen, id: u32, p: u32, depth: i32, x: f32, y: f32, cols: u32, rows: u32, sx: u32, sy: u32, sw: u32, sh: u32) !void {
        try t.pics.place(.{
            .id = id,
            .copy = p,
            .z = depth,
            .x = x,
            .y = y,
            .w = if (cols > 0) f(cols) * t.cw else f(sw),
            .h = if (cols > 0) f(rows) * t.ch else f(sh),
            .part = .{ .x = f(sx), .y = f(sy), .w = f(sw), .h = f(sh) },
        });
    }
    /// Show a picture in its own size, as far as it is in `clip`; the same `p`
    /// again moves it.
    pub fn place(t: *Screen, id: u32, p: u32, depth: i32, x: f32, y: f32, clip: canvas.Rect) !void {
        const size = t.pics.size(id) orelse return;
        try t.pics.place(.{ .id = id, .copy = p, .z = depth, .x = x, .y = y, .w = size[0], .h = size[1], .clip = clip });
    }
    pub fn unplace(t: *Screen, id: u32, p: u32) !void {
        t.pics.unplace(id, p);
    }
    pub fn removeImage(t: *Screen, id: u32) !void {
        t.pics.remove(id);
    }

    // ---- input -----------------------------------------------------------

    /// Wait up to `wait` ms for input. Invalidates text from earlier events.
    /// Something else that `poll` should not sleep through.
    pub fn listen(t: *Screen, fd: i32) !void {
        try t.platform.watchFd(fd);
    }
    pub fn unlisten(t: *Screen, fd: i32) void {
        t.platform.unwatchFd(fd);
    }
    /// Somebody asked for this window. Without a token from what they used for
    /// that, the desktop may only say that it is ready.
    pub fn comeForward(t: *Screen, token: []const u8) void {
        if (token.len > 0) t.window.activateWith(token) else t.window.activate();
    }

    pub fn poll(t: *Screen, wait: i32) !void {
        if (t.watched != t.wake) {
            if (t.watched >= 0) t.platform.unwatchFd(t.watched);
            t.watched = -1;
            if (t.wake >= 0) {
                try t.platform.watchFd(t.wake);
                t.watched = t.wake;
            }
        }
        if (t.blinkOn() != t.drawn_blink) t.dirty = true;
        const held = t.late;
        if (t.dirty) try t.present();
        var left: i64 = @max(wait, 0);
        if (t.late) left = @min(left, if (t.sent != null) unseen else 4);
        // Something may have waited for this.
        if (held and !t.late) left = 0;
        if (t.blinks()) left = @min(left, blink - @mod(t.now() - t.typed_at, blink) + 1);
        t.platform.pump(@as(u64, @intCast(left)) * ms);
        // Nobody could answer a question any more.
        if (t.platform.impl == .wayland and t.platform.impl.wayland.dead) return error.DesktopGone;
    }

    pub fn next(t: *Screen) ?term.Event {
        const a = t.app orelse return null;
        const e = t.input.next(t, a) orelse return null;
        t.typed_at = t.now();
        return e;
    }

    fn blinks(t: *const Screen) bool {
        return t.cursor != null and t.cursor_shape % 2 == 1 and t.window.isFocused();
    }
    fn blinkOn(t: *const Screen) bool {
        return !t.blinks() or @mod(@divFloor(t.now() - t.typed_at, blink), 2) == 0;
    }

    // ---- output ----------------------------------------------------------

    /// Put what is known on screen. Tries again from `poll` when the desktop
    /// wants no other frame yet.
    fn present(t: *Screen) !void {
        t.late = false;
        const size = t.window.logicalSize();
        const px = t.window.pixelSize();
        // Becoming visible asks for a frame again.
        if (!t.window.isVisible() or px.width == 0 or px.height == 0) return;
        if (t.sent) |at| if (t.now() - at < unseen) {
            t.late = true;
            return;
        };
        const swap = try t.chain.acquire(px.width, px.height) orelse {
            t.late = true;
            return;
        };
        t.dirty = false;
        t.shape.update(t.window, t.scale);
        try t.forgetStamps();
        try t.pics.flush();
        const frame = t.paint.frame + 1;
        var snap = try scene.Snapshot.init(t.gpa, @fromBackingInt(@intCast(frame)), .{
            .device = 1,
            .surface = 1,
            .scene = frame,
            .sequence = 0,
        }, .init(0, 0, size.width, size.height), t.scale);
        defer snap.deinit();
        const c = &t.paint;
        c.begin(&snap);
        const radius = titlebar.radius(t.window.mode());
        try c.windowClip(size.width, size.height, radius);
        try c.rect(0, 0, size.width, size.height, t.base.alpha(t.opacity));
        t.glass.update(t.opacity < 1, size.width, size.height, radius);
        try t.content();
        c.resetClip();
        if (t.app) |a| {
            try t.title.draw(a, c, t.window, size.width, t.strip());
            if (radius > 0) try c.outline(size.width, size.height, radius, if (a.th.dark) a.th.fg.alpha(0.16) else a.th.border);
        }
        const prep = try t.renderer.prepareSnapshot(&snap, .{
            .color_format = t.chain.color_format,
            .depth_format = .depth,
            .sample_count = 1,
        }, px.width, px.height, .transparent, .{ .ctx = c, .resolve_fn = scene.Canvas.resolve });
        c.engine.syncAtlasToGpu();
        t.renderer.executePass(prep, .{ .swapchain = swap }, true);
        if (t.platform.impl == .wayland) {
            t.sent = t.now();
            t.window.requestFrame();
        }
        try t.chain.present();
        t.drew += 1;
        if (t.chain.needs_recreate) {
            t.dirty = true;
            t.late = true;
        }
    }

    fn content(t: *Screen) !void {
        const c = &t.paint;
        const k = 1 / t.scale;
        const y0 = t.top();
        for (t.front, 0..) |x, i| if (x.style.bg) |bg| {
            try c.rect(f(i % t.cols) * t.cw * k, (@round(f(i / t.cols) * t.ch) + y0) * k, t.cw * k, @ceil(t.ch) * k, bg);
        };
        t.pics.sort();
        const shown = t.pics.shown.items;
        var n: usize = 0;
        var written = false;
        var listed = false;
        for (t.sheets.items) |s| {
            // Under everything that opens over the sidebar.
            if (s.z >= above_list and !listed) {
                while (n < shown.len and shown[n].z < above_list) : (n += 1) try c.picture(&t.pics, shown[n], y0, k);
                try t.listTexts(y0, k);
                listed = true;
            }
            if (s.z >= 0 and !written) {
                while (n < shown.len and shown[n].z < 0) : (n += 1) try c.picture(&t.pics, shown[n], y0, k);
                try t.texts(y0, k);
                written = true;
            }
            while (n < shown.len and shown[n].z < s.z) : (n += 1) try c.picture(&t.pics, shown[n], y0, k);
            for (s.ops.items) |op| switch (op.what) {
                .shape => |x| try c.shape(x, op.clip, y0, k),
                .picture => |p| {
                    const px = t.pics.size(p.id) orelse continue;
                    try c.picture(&t.pics, .{ .id = p.id, .z = s.z, .x = p.x, .y = p.y, .w = px[0], .h = px[1], .clip = op.clip }, y0, k);
                },
            };
        }
        if (!listed) try t.listTexts(y0, k);
        if (!written) try t.texts(y0, k);
        while (n < shown.len) : (n += 1) try c.picture(&t.pics, shown[n], y0, k);
    }

    /// The depth of menus and dialogs.
    const above_list = -10;

    /// How far the row with the cursor is above its place.
    fn slipped(t: *const Screen) f32 {
        return if (t.list.shown and t.list.cursor) t.list.slip else 0;
    }

    /// How far the cursor is left of its place.
    fn slid(t: *const Screen) f32 {
        return if (t.list.shown and t.list.cursor) t.list.slide else 0;
    }

    fn listTexts(t: *Screen, y0: f32, k: f32) !void {
        const l = &t.list;
        if (!l.shown) return;
        t.paint.resetClip();
        try t.paint.keep(l.clip, y0, k);
        defer t.paint.resetClip();
        const at: ?[2]i32 = if (t.cursor) |at| if (l.cursor) .{ at[0] - l.x, at[1] - l.y } else null else null;
        const x = try t.rowsOf(l.cells.items, l.cols, l.rows, f(l.x) * t.cw - l.slide, f(l.y) * t.ch - l.slip, at, y0, k);
        if (at != null) try t.drawCursor(x, y0, k);
    }
    fn texts(t: *Screen, y0: f32, k: f32) !void {
        t.paint.resetClip();
        const at = if (t.list.shown and t.list.cursor) null else t.cursor;
        const x = try t.rowsOf(t.front, t.cols, t.rows, 0, 0, at, y0, k);
        if (at != null) try t.drawCursor(x, y0, k);
    }

    /// Draw cells whose first one is at (left, high), and tell where the
    /// cursor is if that is not where its cell is.
    fn rowsOf(t: *Screen, cells: []const Cell, cols: usize, rows: usize, left: f32, high: f32, cursor: ?[2]i32, y0: f32, k: f32) !?f32 {
        const c = &t.paint;
        const size = t.labelSize();
        var cursor_x: ?f32 = null;
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(t.gpa);
        for (0..rows) |y| {
            const row = cells[y * cols ..][0..cols];
            const top_px = @round(high + f(y) * t.ch) + y0;
            var x: usize = 0;
            while (x < row.len) {
                const first = row[x];
                const from = x;
                x += 1;
                if (first.cp == 0) continue;
                const lined = first.style.underline or first.style.strike or first.style.curl != null;
                if (first.cp == ' ' and !lined) continue;
                line.clearRetainingCapacity();
                try add(t.gpa, &line, first);
                // Letters beside each other go together, unless the font may
                // not have them in the width of a cell.
                if (others.joins(first.cp)) {
                    // Words of these are drawn as a whole.
                    const back = bidi.rtl(first.cp);
                    const to = if (bidi.stretch(row, from)) |r| r[1] else 0;
                    while (x < row.len and std.meta.eql(row[x].style, first.style) and (if (back) x < to else others.joins(row[x].cp))) : (x += 1) try add(t.gpa, &line, row[x]);
                }
                if (plain(first)) while (x < row.len and plain(row[x]) and std.meta.eql(row[x].style, first.style)) : (x += 1) try add(t.gpa, &line, row[x]);
                const s = first.style;
                const face: scene.Face = if (s.italic) .italic else if (s.bold) .bold else .plain;
                if (!c.fixed) if (cursor) |at| if (at[1] == y and at[0] > from and at[0] <= x) {
                    // The cursor is behind letters that are not as wide as cells.
                    var n: usize = 0;
                    for (row[from..@intCast(at[0])]) |q| n += if (q.cp == 0) 0 else std.unicode.utf8CodepointSequenceLength(q.cp) catch 0;
                    cursor_x = left + f(from) * t.cw + try c.measure(line.items[0..@min(n, line.items.len)], size, face);
                };
                try c.draw((left + f(from) * t.cw) * k, top_px * k, s.fg, line.items, .{
                    // Emoji are wider than the two cells they have.
                    .size = (if (others.emoji(first.cp)) @min(size, 1.6 * t.cw) else size) * k,
                    .height = @floor(t.ch) * k,
                    .face = face,
                });
                if (lined) {
                    const w = f(x - from) * t.cw * k;
                    const thick = @max(@round(size / 14), 1) * k;
                    if (s.underline or s.curl != null) try c.rect((left + f(from) * t.cw) * k, (top_px + @round(t.ch * 0.84)) * k, w, thick, s.curl orelse s.fg);
                    if (s.strike) try c.rect((left + f(from) * t.cw) * k, (top_px + @round(t.ch * 0.52)) * k, w, thick, s.fg);
                }
            }
        }
        return cursor_x;
    }
    fn drawCursor(t: *Screen, cursor_x: ?f32, y0: f32, k: f32) !void {
        const c = &t.paint;
        const size = t.labelSize();
        const at = t.cursor orelse return;
        t.drawn_blink = t.blinkOn();
        if (!t.drawn_blink) return;
        const thick = @max(@round(size / 9), 1);
        const px: canvas.Rect = .{ .x = cursor_x orelse f(at[0]) * t.cw - t.slid(), .y = @round(f(at[1]) * t.ch - t.slipped()) + y0, .w = t.cw, .h = @floor(t.ch) };
        const r: canvas.Rect = switch (t.cursor_shape) {
            1, 2 => px,
            3, 4 => .{ .x = px.x, .y = px.bottom() - 2 * thick, .w = px.w, .h = thick },
            else => .{ .x = px.x, .y = px.y + 2, .w = thick, .h = px.h - 4 },
        };
        try c.rect(r.x * k, r.y * k, r.w * k, r.h * k, if (t.cursor_shape < 3) t.cursor_ink.alpha(0.55) else t.cursor_ink);
    }

    fn plain(c: Cell) bool {
        return c.cp >= ' ' and c.cp < 0x300 and c.mark == 0;
    }
    fn add(gpa: Allocator, out: *std.ArrayList(u8), c: Cell) !void {
        var buf: [8]u8 = undefined;
        try out.appendSlice(gpa, @import("../screen/term.zig").textOf(c, &buf));
    }
};
