//! Native key presses describe shortcuts and movement. Only text commits
//! insert printable characters, including text from alternate layouts.
const std = @import("std");
const os = @import("zer0").os;
const term = @import("../screen/term.zig");
const App = @import("../ui/ui.zig").App;
const Screen = @import("screen.zig").Screen;
const key = term.key;
const Event = term.Event;

fn mods(m: os.Modifiers) term.Mods {
    return .{ .ctrl = m.ctrl and !m.alt_gr, .alt = m.alt and !m.alt_gr, .shift = m.shift };
}

fn shortcut(k: os.Key) ?u21 {
    const n: u21 = @backingInt(k);
    if (n >= @backingInt(os.Key.key_a) and n <= @backingInt(os.Key.key_z)) return 'a' + n - @backingInt(os.Key.key_a);
    if (n >= @backingInt(os.Key.digit_0) and n <= @backingInt(os.Key.digit_9)) return '0' + n - @backingInt(os.Key.digit_0);
    return switch (k) {
        .space => ' ',
        .minus, .kp_subtract => '-',
        .equals, .kp_add => '=',
        .left_bracket => '[',
        .right_bracket => ']',
        .backslash => '\\',
        .grave => '`',
        .apostrophe => '\'',
        .comma => ',',
        .period => '.',
        .slash, .kp_divide => '/',
        .semicolon => ';',
        else => null,
    };
}

fn translate(k: os.Event.KeyEvent) ?Event {
    const name = k.key.unified();
    const m = mods(k.mods);
    const modifier: ?u21 = switch (name) {
        .left_alt => key.left_alt,
        .right_alt => key.right_alt,
        .left_ctrl => key.left_ctrl,
        .right_ctrl => key.right_ctrl,
        else => null,
    };
    if (modifier) |code| return if (k.down) .{ .held = code } else .{ .released = code };
    if (k.mods.super) return null;
    const n: u21 = @backingInt(name);
    const code: u21 = switch (name) {
        .escape => key.escape,
        .enter => key.enter,
        .tab => key.tab,
        .backspace => key.backspace,
        .insert => key.insert,
        .delete => key.delete,
        .arrow_left => key.left,
        .arrow_right => key.right,
        .arrow_up => key.up,
        .arrow_down => key.down,
        .page_up => key.page_up,
        .page_down => key.page_down,
        .home => key.home,
        .end => key.end,
        else => if (n >= @backingInt(os.Key.f1) and n <= @backingInt(os.Key.f12))
            key.f1 + n - @backingInt(os.Key.f1)
        else if (m.alt or m.ctrl)
            shortcut(name) orelse shortcut(k.physical.unified()) orelse return null
        else
            return null,
    };
    return if (k.down) .{ .key = .{ .code = code, .mods = m } } else .{ .released = code };
}

// A clipboard reply can arrive after another file has taken focus.
const Destination = struct {
    focus: @FieldType(App, "focus"),
    pane: u32,
    doc: usize = 0,
    version: u64 = 0,
    head: usize = 0,
    anchor: usize = 0,

    fn current(a: *App) Destination {
        var d: Destination = .{ .focus = a.focus, .pane = a.p.slot };
        if (a.doc()) |file| {
            d.doc = file.uid;
            d.version = file.version;
            d.head = file.main().head;
            d.anchor = file.main().anchor;
        }
        return d;
    }
};

pub const Input = struct {
    modifiers: os.Modifiers = .{},
    request: u32 = 0,
    destination: Destination = undefined,
    dx: f32 = 0,
    dy: f32 = 0,
    /// How fast fingers move the page, in device pixels each millisecond.
    speed: f32 = 0,
    moved_at: i64 = 0,
    /// Fingers hardly move straight, so the way they set out counts until
    /// they rest.
    across: bool = false,
    wheel: term.Mouse = .{ .x = 0, .y = 0, .kind = .move },
    remaining: usize = 0,

    /// Ask for what was copied; it comes as an event, if the same text still
    /// has the keyboard by then.
    pub fn paste(in: *Input, a: *App) void {
        in.destination = .current(a);
        in.request = a.t.platform.readClipboardText(.clipboard);
    }

    pub fn next(in: *Input, t: *Screen, a: *App) ?Event {
        if (in.remaining > 0) {
            in.remaining -= 1;
            return .{ .mouse = in.wheel };
        }
        while (t.platform.next()) |ev| if (in.one(t, a, ev.data)) |e| return e;
        return null;
    }

    fn mouse(in: *const Input, t: *const Screen, x: f32, y: f32) term.Mouse {
        return .{ .kind = .move, .x = x * t.scale, .y = if (y < 0) y else @max(y * t.scale - t.top(), 0), .mods = mods(in.modifiers) };
    }

    fn wheelOf(in: *const Input, px: f32) @FieldType(term.Mouse, "kind") {
        return if (in.across) (if (px > 0) .wheel_right else .wheel_left) else (if (px > 0) .wheel_down else .wheel_up);
    }
    fn one(in: *Input, t: *Screen, a: *App, data: os.Event.Data) ?Event {
        switch (data) {
            .resized, .visible, .mode => t.dirty = true,
            .frame => t.sent = null,
            .close_requested => return .{ .command = .quit },
            .focus => |on| {
                if (!on) in.modifiers = .{};
                t.dirty = true;
                return .{ .focus = on };
            },
            .modifiers => |m| in.modifiers = m,
            .key => |k| {
                in.modifiers = k.mods;
                const e = translate(k) orelse return null;
                return if (t.watching or (e != .held and e != .released)) e else null;
            },
            .text => |s| {
                const m = mods(in.modifiers);
                if (m.ctrl or m.alt or in.modifiers.super or s.len == 0) return null;
                if (s[0] >= ' ' and s[0] != 127) return .{ .text = s };
            },
            .pointer_enter, .pointer_motion => |p| {
                // What is being dragged may leave its place.
                if (a.drag == .none) {
                    const before = t.title.hover;
                    const was = t.title.cursor;
                    const ours = t.title.motion(t.window, p, t.empty(a, p.x, p.y));
                    if (before != t.title.hover) t.dirty = true;
                    if (ours or was != t.title.cursor) t.showPointer();
                    if (ours) return .{ .mouse = in.mouse(t, -1, -1) };
                }
                return .{ .mouse = in.mouse(t, p.x, p.y) };
            },
            .pointer_leave => {
                if (t.title.hover != null) t.dirty = true;
                t.title.hover = null;
                if (a.drag == .none) return .{ .mouse = in.mouse(t, -1, -1) };
            },
            .pointer_button => |b| {
                if (a.drag == .none) switch (t.title.button(t.window, b, t.empty(a, b.x, b.y))) {
                    .none => {},
                    .taken => {
                        t.dirty = true;
                        return null;
                    },
                    .close => return .{ .command = .quit },
                };
                var m = in.mouse(t, b.x, b.y);
                m.kind = if (b.down) .press else .release;
                m.button = switch (b.button) {
                    .left => .left,
                    .right => .right,
                    .middle => .middle,
                    else => return null,
                };
                return .{ .mouse = m };
            },
            .scroll => |s| {
                const now = t.now();
                if (s.phase == .stop) {
                    in.dx = 0;
                    in.dy = 0;
                    // Let go in the middle of a move, the page goes on.
                    defer in.speed = 0;
                    if (@abs(in.speed) < 0.25 or now - in.moved_at > 60) return null;
                    var e = in.mouse(t, s.x, s.y);
                    e.kind = in.wheelOf(in.speed);
                    e.px = in.speed;
                    e.flung = true;
                    return .{ .mouse = e };
                }
                if (s.source == .finger and s.steps_y == 0 and s.steps_x == 0) {
                    if (s.dx == 0 and s.dy == 0) return null;
                    if (now - in.moved_at > 100) in.across = @abs(s.dx) > @abs(s.dy);
                    const px = (if (in.across) s.dx else s.dy) * t.scale;
                    const ms: f32 = @floatFromInt(std.math.clamp(now - in.moved_at, 4, 100));
                    in.speed += (px / ms - in.speed) * @as(f32, if (now - in.moved_at > 100) 1 else 0.35);
                    in.moved_at = now;
                    in.dx = 0;
                    var e = in.mouse(t, s.x, s.y);
                    e.kind = in.wheelOf(px);
                    e.px = px;
                    return .{ .mouse = e };
                }
                in.dx += if (s.steps_x != 0) s.steps_x else s.dx / 40;
                in.dy += if (s.steps_y != 0) s.steps_y else s.dy / 40;
                const vertical = @abs(in.dy) >= @abs(in.dx);
                const delta = if (vertical) &in.dy else &in.dx;
                const steps = @trunc(delta.*);
                if (steps == 0) return null;
                delta.* -= steps;
                in.remaining = @as(usize, @intFromFloat(@min(@abs(steps), 32))) - 1;
                in.wheel = in.mouse(t, s.x, s.y);
                in.wheel.kind = if (vertical) (if (steps > 0) .wheel_down else .wheel_up) else (if (steps > 0) .wheel_right else .wheel_left);
                return .{ .mouse = in.wheel };
            },
            .clipboard_data => |d| {
                if (d.request != in.request or in.request == 0) return null;
                in.request = 0;
                if (std.meta.eql(in.destination, Destination.current(a))) return .{ .paste = d.bytes orelse a.clip };
            },
            else => {},
        }
        return null;
    }
};

test "printable keys wait for committed text, shortcuts and navigation do not" {
    const t = std.testing;
    var k: os.Event.KeyEvent = .{ .physical = .key_s, .key = .key_s, .down = true };
    try t.expect(translate(k) == null);
    k.mods.ctrl = true;
    try t.expectEqual(@as(u21, 's'), translate(k).?.key.code);
    k.mods.alt_gr = true;
    try t.expect(translate(k) == null);
    k.mods = .{ .shift = true };
    k.key = .tab;
    try t.expect(translate(k).?.key.mods.shift);
    k.key = .f12;
    try t.expectEqual(key.f1 + 11, translate(k).?.key.code);
    k.down = false;
    try t.expectEqual(key.f1 + 11, translate(k).?.released);
    k.key = .left_ctrl;
    try t.expectEqual(key.left_ctrl, translate(k).?.released);
}
