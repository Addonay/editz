const std = @import("std");
const z = @import("zer0");
const os = z.os;
const editor = @import("editor.zig");
const App = editor.App;
const Cmd = editor.Cmd;
const f = @import("graphics.zig").f;
const bar = @import("layout.zig").bar;

pub fn event(a: *App, w: *os.Window, data: os.Event.Data) !bool {
    switch (data) {
        .close_requested => try a.requestClose(true),
        .resized, .visible, .frame => {},
        .focus => |on| {
            a.interacted();
            if (!on) {
                a.drag = .none;
                a.mods = .{};
                if (a.field()) |field| field.cancelPreedit();
            }
        },
        .modifiers => |m| {
            a.mods = m;
            return false;
        },
        .key => |k| {
            a.mods = k.mods;
            if (!k.down or k.key.isModifier() or k.mods.super) return false;
            a.interacted();
            try key(a, w, k);
        },
        .text => |s| {
            if (s.len == 0 or s[0] < 32 or s[0] == 127 or a.mods.super or ((a.mods.ctrl or a.mods.alt) and !a.mods.alt_gr)) return false;
            if (!std.unicode.utf8ValidateSlice(s)) return false;
            a.interacted();
            // A printable key arrives twice, as a key and then as text. Only
            // answer on the second event, before the destination can change.
            if (a.mode == .confirm) {
                if (s.len == 1) try answer(a, switch (std.ascii.toLower(s[0])) {
                    'd' => .key_d,
                    'c' => .key_c,
                    's' => .key_s,
                    else => return false,
                });
                return true;
            }
            if (a.mode == .edit and a.active() == null) try a.prompt(.files);
            if (a.field()) |field| {
                if (field.composing) try field.commitPreedit(s) else try field.typeText(s);
                try a.changed();
            }
        },
        .preedit => |pre| if (a.field()) |field| try field.setPreedit(pre.text),
        .delete_surrounding => |d| if (a.field()) |field| {
            if (d.before == 0 and field.selectionRange().start == field.text().len) return false;
            if (try field.deleteSurrounding(d.before, d.after)) try a.changed();
        },
        .clipboard_data => |data_out| {
            const p = a.paste orelse return false;
            if (data_out.request != p.request) return false;
            a.paste = null;
            if (p.sequence != a.sequence) return false;
            const text = data_out.bytes orelse return false;
            if (!std.unicode.utf8ValidateSlice(text) or std.mem.findScalar(u8, text, 0) != null) return error.NotUtf8Text;
            if (a.field()) |field| {
                try field.insert(text);
                try a.changed();
            }
        },
        .pointer_motion, .pointer_enter => |p| {
            const prev = a.under();
            a.mx = p.x;
            a.my = p.y;
            const hit = a.under();
            w.setCursor(if (hit) |h| switch (h) {
                .body, .field => .text,
                .resize => .ew_resize,
                .scroll, .across => .default,
                else => .pointer,
            } else .default);
            if (a.drag != .none) {
                try drag(a);
            } else if (std.meta.eql(prev, hit)) return false else if (hit) |h| if (h == .item and h.item < a.matches.items.len) {
                a.selected = h.item;
            };
        },
        .pointer_leave => {
            if (a.drag != .none) return false;
            a.mx = -1;
            a.my = -1;
        },
        .pointer_button => |b| {
            a.mx = b.x;
            a.my = b.y;
            if (!b.down) {
                a.drag = .none;
                return false;
            }
            a.interacted();
            try click(a, b);
        },
        .scroll => |s| {
            a.scroll_y += if (s.steps_y != 0) s.steps_y * 3 else s.dy / a.lh;
            a.scroll_x += if (s.steps_x != 0) s.steps_x * 3 else s.dx / a.cw;
            const dy: isize = @intFromFloat(@trunc(a.scroll_y));
            const dx: isize = @intFromFloat(@trunc(a.scroll_x));
            a.scroll_y -= f(dy);
            a.scroll_x -= f(dx);
            if (a.mode != .edit) {
                a.selected = add(a.selected, dy, a.matches.items.len -| 1);
            } else if (a.bounds.side.contains(s.x, s.y)) {
                a.tree.first = add(a.tree.first, dy, a.tree.rows.items.len -| whole(a.bounds.side.h / bar));
            } else if (a.active()) |d| {
                if (a.mods.ctrl and dy != 0) {
                    try a.command(if (dy < 0) .bigger else .smaller);
                } else {
                    d.top = add(d.top, if (a.mods.shift) 0 else dy, d.lines.items.len -| a.rows);
                    d.left = add(d.left, if (a.mods.shift) dy else dx, d.longest + 1 -| a.cols);
                }
            }
        },
        else => return false,
    }
    return true;
}

fn add(v: usize, delta: isize, max: usize) usize {
    return @intCast(std.math.clamp(@as(isize, @intCast(v)) + delta, 0, @as(isize, @intCast(max))));
}
pub fn whole(v: f32) usize {
    return @intFromFloat(@max(0, v));
}

fn binding(k: os.Key, m: os.Modifiers) ?Cmd {
    if (m.alt_gr) return null;
    if (m.ctrl) return switch (k) {
        .key_e, .key_o => .open,
        .key_p => .commands,
        .key_n => .new,
        .key_s => if (m.shift) .save_as else .save,
        .key_w => .close,
        .key_q => .quit,
        .key_b => .sidebar,
        .comma => .settings,
        .key_f => .find,
        .key_h => .replace,
        .key_g => .goto,
        .tab => if (m.shift) .prev else .next,
        .page_up => .prev,
        .page_down => .next,
        .equals, .kp_add => .bigger,
        .minus, .kp_subtract => .smaller,
        .digit_0 => .normal,
        else => null,
    };
    if (m.alt) return switch (k) {
        .comma => .settings,
        .key_b => .flip,
        .key_s => if (m.shift) .save_as else null,
        .arrow_left => .prev,
        .arrow_right => .next,
        else => null,
    };
    return switch (k) {
        .f1 => .commands,
        .f5 => .refresh,
        else => null,
    };
}

fn cancel(a: *App) void {
    a.mode = .edit;
    a.closing = .none;
}

fn answer(a: *App, k: os.Key) !void {
    switch (k) {
        .key_s, .enter => try a.save(null),
        .key_d => try a.finishClose(),
        .escape, .key_c => cancel(a),
        else => {},
    }
}

fn key(a: *App, w: *os.Window, ev: os.Event.KeyEvent) !void {
    const k = ev.key.unified();
    const m = ev.mods;
    if (a.mode == .confirm) {
        if (k == .escape or k == .enter) try answer(a, k);
        return;
    }
    if (a.mode == .find) {
        if (m.ctrl and k == .key_h) {
            a.replace_open = true;
            a.editing_replacement = true;
            return;
        }
        if (k == .tab and a.replace_open) {
            a.editing_replacement = !a.editing_replacement;
            return;
        }
        if (k == .enter and a.editing_replacement) return a.search(if (m.ctrl) .all else .one);
    }
    if (a.mode != .edit) switch (k) {
        .escape => return cancel(a),
        .enter, .f3 => return a.submit(m.shift),
        .arrow_up, .arrow_down, .tab => {
            const n = a.matches.items.len;
            if (n > 0) a.selected = (a.selected + if (k == .arrow_up or (k == .tab and m.shift)) n - 1 else @as(usize, 1)) % n;
            return;
        },
        else => {},
    } else if (binding(k, m)) |cmd| return a.command(cmd);
    const field = a.field() orelse return;
    if (m.ctrl and !m.alt_gr) switch (k) {
        .key_a => {
            field.selectAll();
            a.reveal = true;
            return;
        },
        .key_c, .key_x => {
            if (!field.hasSelection()) return;
            try w.platform.setClipboardText(.clipboard, field.selectedText());
            if (k == .key_x) {
                try field.deleteSelection();
                try a.changed();
            }
            return;
        },
        .key_v => {
            a.paste = .{ .sequence = a.sequence, .request = w.platform.readClipboardText(.clipboard) };
            return;
        },
        .key_z, .key_y => {
            _ = if (k == .key_y or m.shift) try field.redo() else try field.undo();
            return a.changed();
        },
        else => {},
    };
    if (a.mode == .edit) {
        const d = a.active().?;
        if (k != .arrow_up and k != .arrow_down and k != .page_up and k != .page_down) d.goal = null;
        switch (k) {
            .arrow_up => d.vertical(-1, m.shift),
            .arrow_down => d.vertical(1, m.shift),
            .page_up => d.vertical(-@as(isize, @intCast(a.rows)), m.shift),
            .page_down => d.vertical(@intCast(a.rows), m.shift),
            .home => d.move(if (m.ctrl) 0 else d.lines.items[d.row()], m.shift),
            .end => d.move(if (m.ctrl) field.text().len else d.lines.items[d.row()] + d.line(d.row()).len, m.shift),
            .enter => try d.newline(),
            .tab => try field.insert("    "[0 .. 4 - d.column() % 4]),
            .escape => d.move(field.caret, false),
            else => if (!try common(field, k, m)) return,
        }
    } else if (!try common(field, k, m)) return;
    try a.changed();
}

fn common(t: *z.ui.TextField, k: os.Key, m: os.Modifiers) !bool {
    switch (k) {
        .arrow_left => if (m.ctrl) t.moveWordLeft(m.shift) else t.moveLeft(m.shift),
        .arrow_right => if (m.ctrl) t.moveWordRight(m.shift) else t.moveRight(m.shift),
        .home => t.moveHome(m.shift),
        .end => t.moveEnd(m.shift),
        .backspace => _ = if (m.ctrl) try t.deleteWordBackward() else try t.backspaceTyped(),
        .delete => _ = if (m.ctrl) try t.deleteWordForward() else try t.deleteForwardTyped(),
        else => return false,
    }
    return true;
}

fn click(a: *App, b: os.Event.PointerButton) !void {
    const hit = a.under() orelse {
        if (a.mode != .confirm) cancel(a);
        return;
    };
    if (a.mode != .edit and hit != .search and hit != .field and hit != .answer and hit != .item) {
        if (a.mode != .confirm) cancel(a);
        return;
    }
    if (b.button == .middle and hit == .tab and hit.tab < a.tabs.items.len) {
        a.current = hit.tab;
        return a.requestClose(false);
    }
    if (b.button != .left) return;
    switch (hit) {
        .cmd => |cmd| try a.command(cmd),
        .answer => |k| if (a.mode == .confirm) try answer(a, k),
        .tab, .close => |i| if (i < a.tabs.items.len) {
            a.current = i;
            a.reveal = true;
            if (hit == .close) try a.requestClose(false);
        },
        .tree => |i| if (i < a.tree.rows.items.len) {
            const entry = a.tree.rows.items[i];
            if (entry.dir) try a.tree.toggle(entry.path) else try a.open(entry.path);
        },
        .item => |i| if ((a.mode == .settings or a.mode == .commands or a.mode == .files) and i < a.matches.items.len) {
            a.selected = i;
            try a.submit(false);
        },
        .field => |hit_field| {
            if (a.mode == .edit or a.mode == .confirm) return;
            a.editing_replacement = hit_field.replacement;
            const field = a.field() orelse return;
            const column = whole((b.x - hit_field.origin) / hit_field.pitch + 0.5);
            const at = @import("document.zig").byteAt(field.text(), column);
            if (b.clicks == 2) field.selectWordAt(at) else field.moveTo(at, .downstream, a.mods.shift);
        },
        .search => |action| if (a.mode == .find) try a.search(action),
        .resize => a.drag = .resize,
        .scroll, .across => {
            a.drag = if (hit == .scroll) .scroll else .across;
            try drag(a);
        },
        .body => {
            const d = a.active() orelse return;
            const pos = pointed(a);
            if (b.clicks >= 3 or b.x < a.x0 - a.cw) {
                d.move(pos, false);
                const r = d.row();
                d.move(d.lines.items[r], false);
                d.move(d.at(r + 1, 0), true);
            } else if (b.clicks == 2) {
                d.field.selectWordAt(pos);
            } else {
                d.move(pos, a.mods.shift);
                a.drag = .select;
            }
        },
    }
}

fn pointed(a: *App) usize {
    const d = a.active().?;
    return d.at(d.top + whole((a.my - a.bounds.body.y) / a.lh), d.left + whole((a.mx - a.x0) / a.cw + 0.5));
}

fn drag(a: *App) !void {
    const b = a.bounds.body;
    switch (a.drag) {
        .none => {},
        .resize => a.side_width = std.math.clamp(if (a.right) a.bounds.side.x + a.bounds.side.w - a.mx else a.mx, 136, 600),
        .select => if (a.active()) |d| {
            d.move(pointed(a), true);
            a.reveal = true;
        },
        .scroll => if (a.active()) |d| {
            d.top = @min(d.lines.items.len -| a.rows, whole((a.my - b.y) / b.h * f(d.lines.items.len) - f(a.rows) / 2));
        },
        .across => if (a.active()) |d| {
            d.left = @min(d.longest + 1 -| a.cols, whole((a.mx - a.x0) / @max(1, b.x + b.w - a.x0) * f(d.longest + 1) - f(a.cols) / 2));
        },
    }
}
