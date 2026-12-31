//! The frame is a part of the editor: buttons at the end of its first row,
//! and whatever is empty in that row drags the window. The window manager
//! still owns moves, resizes, minimization and the maximized state.
const std = @import("std");
const os = @import("zer0").os;
const App = @import("../ui/ui.zig").App;
const Color = @import("../screen/canvas.zig").Color;
const gfx = @import("scene.zig");
const layout = @import("layout.zig");
const Box = layout.Box;
const f = gfx.f;

pub fn radius(mode: os.WindowMode) f32 {
    return if (mode == .normal) 8 else 0;
}

const Button = enum { minimize, maximize, close };
const Edge = os.ResizeEdge;

fn resizeEdge(size: os.LogicalSize, x: f32, y: f32) ?Edge {
    const left = x < 5;
    const right = x >= size.width - 5;
    const top = y < 5;
    const bottom = y >= size.height - 5;
    // The rounding cuts the tips off, so a corner reaches further in.
    const l = x < 10;
    const r = x >= size.width - 10;
    if (y < 10 and (l or r)) return if (l) .top_left else .top_right;
    if (y >= size.height - 10 and (l or r)) return if (l) .bottom_left else .bottom_right;
    if ((left and y < 15) or (top and x < 15)) return .top_left;
    if ((right and y < 15) or (top and x >= size.width - 15)) return .top_right;
    if ((left and y >= size.height - 15) or (bottom and x < 15)) return .bottom_left;
    if ((right and y >= size.height - 15) or (bottom and x >= size.width - 15)) return .bottom_right;
    if (top) return .top;
    if (bottom) return .bottom;
    if (left) return .left;
    if (right) return .right;
    return null;
}

fn edgeCursor(edge: Edge) os.Cursor {
    return switch (edge) {
        .top, .bottom => .ns_resize,
        .left, .right => .ew_resize,
        .top_left, .bottom_right => .nwse_resize,
        .top_right, .bottom_left => .nesw_resize,
    };
}

fn maximize(w: *os.Window) void {
    w.setMode(if (w.mode() == .maximized or w.mode() == .fullscreen) .normal else .maximized);
}

/// What a click on the frame came to.
pub const Click = enum { none, taken, close };

pub const Titlebar = struct {
    buttons: std.EnumArray(Button, Box) = .initFill(.{}),
    hover: ?Button = null,
    pressed: ?Button = null,
    grab: ?os.LogicalPoint = null,
    /// The pointer over the frame; null leaves it to the editor.
    cursor: ?os.Cursor = null,

    fn hit(self: *const Titlebar, x: f32, y: f32) ?Button {
        for (std.enums.values(Button)) |id| if (self.buttons.get(id).contains(x, y)) return id;
        return null;
    }

    /// Whether the mouse is on the frame. A window is only moved once it is
    /// really dragged, so that the second press of a double click arrives.
    /// `empty` tells that nothing of the editor is there in the first row.
    pub fn motion(self: *Titlebar, w: *os.Window, p: os.LogicalPoint, empty: bool) bool {
        self.hover = null;
        self.cursor = .default;
        if (self.grab) |start| {
            if (@abs(start.x - p.x) >= 3 or @abs(start.y - p.y) >= 3) {
                self.grab = null;
                w.startMove();
            }
            return true;
        }
        if (w.mode() == .normal) if (resizeEdge(w.logicalSize(), p.x, p.y)) |edge| {
            self.cursor = edgeCursor(edge);
            return true;
        };
        self.hover = self.hit(p.x, p.y);
        if (self.hover != null or empty or self.pressed != null) return true;
        self.cursor = null;
        return false;
    }

    pub fn button(self: *Titlebar, w: *os.Window, b: os.Event.PointerButton, empty: bool) Click {
        if (!b.down) {
            const held = self.grab != null;
            self.grab = null;
            const id = self.pressed orelse return if (held) .taken else .none;
            self.pressed = null;
            if (b.button != .left or self.hit(b.x, b.y) != id) return .taken;
            switch (id) {
                .minimize => w.setMode(.minimized),
                .maximize => maximize(w),
                .close => return .close,
            }
            return .taken;
        }
        if (w.mode() == .normal and b.button == .left) {
            if (resizeEdge(w.logicalSize(), b.x, b.y)) |edge| {
                w.startResize(edge);
                return .taken;
            }
        }
        if (!empty and self.hit(b.x, b.y) == null) return .none;
        if (b.button == .right) {
            w.showWindowMenu(.{ .x = b.x, .y = b.y });
        } else if (b.button == .left) {
            self.pressed = self.hit(b.x, b.y);
            if (self.pressed == null) {
                if (b.clicks == 2) maximize(w) else self.grab = .{ .x = b.x, .y = b.y };
            }
        }
        return .taken;
    }

    /// The buttons, in a strip as high as this.
    pub fn draw(self: *Titlebar, a: *App, c: *gfx.Canvas, w: *os.Window, width: f32, high: f32) !void {
        const t = a.th;
        const focused = w.isFocused();
        for (std.enums.values(Button), try layout.buttons(a.gpa, width, high)) |id, r| {
            self.buttons.set(id, r);
            var ink = if (focused) t.dim else t.faint;
            if (self.hover == id) {
                const held = self.pressed == id;
                const fill: Color = if (id == .close) .hex(if (held) 0xb73340 else 0xd84250) else t.fg.alpha(if (held) 0.2 else 0.12);
                try c.box(r, 6, fill);
                ink = if (id == .close) .hex(0xffffff) else t.fg;
            }
            try c.tint(switch (id) {
                .minimize => .minimize,
                .maximize => if (w.mode() == .normal) .maximize else .restore,
                .close => .quit,
            }, r.x + (r.w - 14) / 2, r.y + (r.h - 14) / 2, 14, ink);
        }
    }
};

test "normal frame has eight resize targets and maximized windows have no radius" {
    const size: os.LogicalSize = .{ .width = 800, .height = 600 };
    for ([_]struct { f32, f32, Edge }{
        .{ 1, 2, .top_left }, .{ 798, 3, .top_right }, .{ 1, 597, .bottom_left }, .{ 799, 598, .bottom_right },
        .{ 400, 2, .top },    .{ 400, 599, .bottom },  .{ 2, 200, .left },        .{ 797, 200, .right },
    }) |p| try std.testing.expectEqual(p[2], resizeEdge(size, p[0], p[1]).?);
    try std.testing.expect(resizeEdge(size, 100, 16) == null);
    try std.testing.expectEqual(0, radius(.maximized));
    try std.testing.expectEqual(0, radius(.fullscreen));
}

/// Uncomposited X11 desktops ignore the alpha channel. Set a matching
/// bounding region there too, including for input. The X extension must
/// remain loaded until after the display closes.
pub const Shape = struct {
    const Rect = extern struct { x: i16, y: i16, width: u16, height: u16 };
    const Set = *const fn (*anyopaque, c_ulong, c_int, c_int, c_int, [*]const Rect, c_int, c_int, c_int) callconv(.c) void;
    lib: ?std.DynLib = null,
    set: ?Set = null,
    last: ?struct { w: u32, h: u32, r: u32 } = null,

    pub fn deinit(s: *Shape) void {
        if (s.lib) |*lib| lib.close();
    }

    pub fn update(s: *Shape, w: *os.Window, scale: f64) void {
        const x = switch (w.nativeSurface()) {
            .x11 => |v| v,
            else => return,
        };
        const size = w.pixelSize();
        const r: u32 = @min(64, size.width / 2, size.height / 2, @as(u32, @intFromFloat(@round(radius(w.mode()) * scale))));
        if (size.height > 32767 or size.width > 32767) return;
        if (s.last) |last| {
            if (last.w == size.width and last.h == size.height and last.r == r) return;
        } else {
            s.lib = std.DynLib.open("libXext.so.6") catch null;
            if (s.lib) |*lib| s.set = lib.lookup(Set, "XShapeCombineRectangles");
        }
        s.last = .{ .w = size.width, .h = size.height, .r = r };
        const set = s.set orelse return;
        var rows: [129]Rect = undefined;
        for (0..r) |i| {
            const dy = f(r) - f(i) - 0.5;
            const cut: u16 = @intFromFloat(@round(f(r) - @sqrt(f(r * r) - dy * dy)));
            rows[i] = .{ .x = @intCast(cut), .y = @intCast(i), .width = @intCast(size.width - 2 * cut), .height = 1 };
            rows[2 * r - i] = rows[i];
            rows[2 * r - i].y = @intCast(size.height - 1 - i);
        }
        rows[r] = .{ .x = 0, .y = @intCast(r), .width = @intCast(size.width), .height = @intCast(size.height - 2 * r) };
        set(x.display, x.window, 0, 0, 0, &rows, @intCast(2 * r + 1), 0, 0);
    }
};
