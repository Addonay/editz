//! Predictions share the editor's normal cell grid, including custom fonts.
const std = @import("std");
const term = @import("../screen/term.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Doc = @import("../text/doc.zig").Doc;
const zeta = @import("zeta.zig");
const filter = @import("filter.zig");
const menu = @import("../ui/menu.zig");
const page = @import("../preview/page.zig");
const splice = @import("../ui/splice.zig");
const edits = @import("edits.zig");
const cellOf = @import("../lsp/popups.zig").cellOf;
const key = term.key;

pub fn command(a: *App, cmd: ui.Cmd) !void {
    const z = &a.zeta;
    switch (cmd) {
        .zeta_menu => menu.predictions(a),
        .zeta_login => try zeta.account(a, "login"),
        .zeta_logout => try zeta.account(a, "logout"),
        .zeta_refresh => try zeta.account(a, if (z.signed) "refresh" else "restore"),
        .zeta_account => try page.openWeb(a, "https://zed.dev/account"),
        .zeta_privacy => try page.openWeb(a, "https://zed.dev/docs/ai/privacy-and-security"),
        .zeta_show => zeta.show(a),
        .zeta_accept => try zeta.accept(a, .full),
        .zeta_word => try zeta.accept(a, .word),
        .zeta_line => try zeta.accept(a, .line),
        .zeta_dismiss => _ = zeta.dismiss(a),
        .zeta_clear => {
            zeta.clearHistory(a);
            a.say(false, "Cleared Zeta edit history", .{});
        },
        .zeta_provider => {
            if (a.set.disable_ai) return a.say(false, "Turn off Disable AI in Languages & Tools first", .{});
            a.set.edit_prediction_provider = if (a.set.edit_prediction_provider == .zed) .none else .zed;
        },
        .zeta_buffer => if (a.doc()) |d| {
            d.predict = !filter.automatic(a, d);
            z.clear(a.gpa);
            a.say(false, "Automatic predictions {s} for this buffer", .{if (d.predict.?) "on" else "off"});
        },
        .zeta_language => if (a.doc()) |d| {
            const lang = d.lang.name;
            const value = !language(a, d);
            try a.store.prediction_languages.put(a.store.arena.allocator(), lang, value);
            a.store.touched = true;
            d.predict = null;
            z.clear(a.gpa);
            a.say(false, "Automatic predictions {s} for {s}", .{ if (value) "on" else "off", lang });
        },
        .zeta_all => a.set.show_edit_predictions = !a.set.show_edit_predictions,
        .zeta_mode => a.set.prediction_mode = if (a.set.prediction_mode == .eager) .subtle else .eager,
        else => unreachable,
    }
}

fn language(a: *App, d: *Doc) bool {
    return a.store.prediction_languages.get(d.lang.name) orelse
        (a.set.show_edit_predictions and !std.mem.eql(u8, d.lang.name, "Diff"));
}

fn check(on: bool) []const u8 {
    return if (on) "[x]" else "[ ]";
}

pub fn label(a: *App, cmd: ui.Cmd) []const u8 {
    return switch (cmd) {
        .zeta_account => if (a.zeta.connecting) "Connecting to Zed…" else if (a.zeta.status.len != 0) (if (a.zeta.model.len != 0) a.print("{s} · {s}", .{ a.zeta.status, a.zeta.model }) else a.zeta.status) else "Zeta sends code context to Zed",
        .zeta_buffer => if (a.doc()) |d| a.print("{s}  This buffer", .{check(filter.automatic(a, d))}) else "This buffer",
        .zeta_language => if (a.doc()) |d| a.print("{s}  {s}", .{ check(language(a, d)), d.lang.name }) else "This language",
        .zeta_all => a.print("{s}  All files by default", .{check(a.set.show_edit_predictions)}),
        .zeta_mode => "Eager   Subtle",
        .zeta_provider => if (a.set.edit_prediction_provider == .none) "Enable Zed predictions" else "Turn off Zed predictions",
        else => ui.titleOf(cmd),
    };
}

/// Zed's icon, in the four cells from (x, y). Returns the columns used.
pub fn status(a: *App, x: i32, y: i32) i32 {
    const z = &a.zeta;
    z.button = null;
    if (!a.set.prediction_button or a.set.disable_ai) return 0;
    z.button = x;
    const d = a.doc();
    // While a renaming is suggested, Tab belongs to that.
    const c = if (a.follow.aim == null) z.current else null;
    const jump: ?bool = if (c) |show| (if (d) |on| (if (on.uid == show.at.id and show.set.first.jump(on) and cellOf(a, on, show.set.first.lo) == null) on.main().head < show.set.first.lo else null) else null) else null;
    const bad = z.failed or z.signed and !z.ready and !z.connecting or z.backoff > a.t.now();
    const off = a.set.edit_prediction_provider == .none or (if (d) |on| !filter.automatic(a, on) else false);
    const look: struct { Sym, []const u8 } = if (jump) |down|
        (if (down) .{ .zeta_down, "Z↓" } else .{ .zeta_up, "Z↑" })
    else if (bad) .{ .zeta_error, "Z!" } else if (off and c == null) .{ .zeta_off, "z" } else .{ .zeta, "Z" };
    const act: ui.Act = .{ .cmd = .zeta_menu };
    a.symButton(.under, x, y, look[0], c != null or z.pending != null or z.connecting, act, look[1]);
    return 4;
}

fn visible(a: *App, c: *zeta.Current) bool {
    if (a.intel.menu or a.intel.fixes != null or a.follow.shown) return false;
    return a.zeta.alt or (a.intel.comp == null and (a.set.prediction_mode == .eager or c.manual));
}

pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    if (code == key.escape and mods.none()) return zeta.dismiss(a);
    const d = a.doc() orelse return false;
    const c = zeta.active(a, d) orelse return false;
    if (code == key.tab and mods.none() and a.set.prediction_mode == .eager and visible(a, c) and c.shown) {
        try zeta.accept(a, .full);
        return true;
    }
    // Contextual shortcuts win over documentation only with a prediction.
    for ([_]ui.Cmd{ .zeta_accept, .zeta_word, .zeta_line }) |cmd| {
        for (a.keysOf(cmd)) |b| if (b.code == code and b.mods == mods) {
            try command(a, cmd);
            return true;
        };
    }
    return false;
}

/// Whether changes are shown inside of the text.
pub fn showing(a: *App, d: *Doc) bool {
    const c = zeta.active(a, d) orelse return false;
    return visible(a, c);
}

/// A change word by word, if its rows have room for that.
fn words(a: *App, d: *Doc, box: ui.Box, p: edits.Proposal) ?[]const edits.Small {
    const seen = splice.onScreen(a, d);
    if (p.lo > seen[1] or p.hi < seen[0]) return null;
    const list = (edits.small(a.frame.allocator(), d, p) catch return null) orelse return null;
    // Each row has to hold all that is put into it.
    var line: ?usize = null;
    var n: i32 = 0;
    for (list) |x| {
        const row = d.buf.lineOf(x.lo);
        if (line != row) n = 0;
        line = row;
        n += term.width(x.text);
        if (x.lo < seen[0] or x.lo > seen[1]) continue;
        if (!splice.fits(a, d, box, .{ .lo = x.lo, .hi = x.hi, .text = x.text })) return null;
        const end = cellOf(a, d, d.lineEnd(row)) orelse continue;
        if (end[0] + n > box.x + box.w) return null;
    }
    return list;
}

pub fn draw(a: *App, d: *Doc, box: ui.Box) void {
    const c = zeta.active(a, d) orelse return;
    if (!visible(a, c)) return;
    const cursor = a.cursor orelse return;
    const x = cursor[0];
    const y = cursor[1];
    const right = box.x + box.w;
    const bottom = box.y + box.h;
    if (x < box.x or x >= right or y < box.y or y >= bottom) return;
    const p = c.set.first;
    const f = a.th;
    const al = a.frame.allocator();
    const text = display(al, p.text, d.indent) catch return;
    const shortcut = if (a.set.prediction_mode == .eager and a.intel.comp == null) "Tab" else a.keyName(.zeta_accept);
    const place = cellOf(a, d, p.lo);
    // The other changes of the same reply wait in place.
    var list: std.ArrayList(splice.Change) = .empty;
    for (c.set.rest) |q| if (words(a, d, box, q)) |some| {
        for (some) |one| list.append(al, .{ .lo = one.lo, .hi = one.hi, .text = one.text }) catch return;
    };
    _ = splice.draw(a, d, box, list.items);
    if (p.jump(d)) {
        if (place == null) {
            splice.label(a, box, y, a.print(" {s} → line {d} ", .{ shortcut, d.buf.lineOf(p.lo) + 1 }));
            c.shown = true;
            return;
        }
    }
    if (!p.insertion(d.main().head)) if (words(a, d, box, p)) |some| {
        list.clearRetainingCapacity();
        for (some) |one| list.append(al, .{ .lo = one.lo, .hi = one.hi, .text = one.text, .next = true }) catch return;
        if (splice.draw(a, d, box, list.items)) {
            if (p.jump(d)) splice.label(a, box, place.?[1], a.print(" {s} ", .{shortcut}));
            c.shown = true;
            return;
        }
    };
    if (p.insertion(d.main().head) and std.mem.findScalar(u8, text, '\n') != null and y + 1 < bottom) {
        // Keep the first line at the caret. Continuations start in the same
        // column as real code, with indentation supplied by the model.
        const style: term.Style = .{ .fg = f.bg.mix(f.fg, 0.56), .italic = true };
        const count = @min(std.mem.countScalar(u8, text, '\n'), @as(usize, @intCast(bottom - y - 1)));
        const shift: i32 = @intCast(count);
        const edge = if (d.owner == null) a.p.code.x else box.x;
        c.virtual_top = y;
        c.virtual_rows = shift;
        var row = bottom - 1;
        while (row > y + shift) : (row -= 1) {
            var col = edge;
            while (col < right) : (col += 1) if (a.cell(col, row)) |to| {
                to.* = if (a.cell(col, row - shift)) |src| src.* else .{};
            };
        }
        var parts = std.mem.splitScalar(u8, text, '\n');
        for (0..count + 1) |i| {
            const line = parts.next() orelse break;
            const start = if (i == 0) x else box.x;
            const at = y + @as(i32, @intCast(i));
            var col = if (i == 0) start else edge;
            while (col < right) : (col += 1) if (a.cell(col, at)) |cell| {
                cell.* = .{};
            };
            const used = a.write(start, at, right - start, style, line);
            if (i == count) {
                if (parts.index != null) {
                    _ = a.put(right - 1, at, 1, f.dim, "…");
                } else {
                    const end = d.lineEnd(d.buf.lineOf(p.lo));
                    if (end > p.lo) {
                        var buf: [1024]u8 = undefined;
                        const suffix = d.buf.read(p.lo, buf[0..@min(end - p.lo, buf.len)]);
                        _ = a.put(start + used, at, right - start - used, f.fg, display(al, suffix, d.indent) catch "");
                    }
                }
            }
        }
        c.shown = true;
        return;
    }
    const first = std.mem.sliceTo(text, '\n');
    const ghost = p.insertion(d.main().head) and first.len > 0 and term.width(first) <= right - x;
    if (ghost) {
        // Make room before a closing quote, bracket, or other existing suffix.
        const n = term.width(first);
        var col = right;
        while (col > x + n) {
            col -= 1;
            if (a.cell(col, y)) |to| if (a.cell(col - n, y)) |from| {
                to.* = from.*;
            };
        }
        _ = a.write(x, y, right - x, .{ .fg = f.bg.mix(f.fg, 0.58), .italic = true }, first);
        c.shown = true;
        return;
    }
    // Anchor a replacement to the affected code, even if the caret is
    // elsewhere. Leave the original line intact and show the result below it.
    const from = cellOf(a, d, p.lo) orelse return;
    const to = cellOf(a, d, p.hi) orelse return;
    if (from[0] >= right or to[1] < from[1]) return;
    const start = d.buf.lineStart(d.buf.lineOf(p.lo));
    const end = d.lineEnd(d.buf.lineOf(p.hi));
    if (p.lo - start > 8192 or end - p.hi > 8192) return;
    const before = d.buf.read(start, al.alloc(u8, p.lo - start) catch return);
    const after = d.buf.read(p.hi, al.alloc(u8, end - p.hi) catch return);
    const revised = std.mem.concat(al, u8, &.{ before, p.text, after }) catch return;
    const preview = display(al, revised, d.indent) catch return;
    const available = bottom - to[1] - 1;
    const needed: i32 = @intCast(1 + std.mem.countScalar(u8, preview, '\n'));
    const height = @min(available, needed);
    if (height <= 0 and preview.len != 0) {
        // At the bottom edge, use the space after the real line if it fits.
        const last = cellOf(a, d, end) orelse return;
        const col = last[0] + 3;
        if (col >= right or needed != 1 or term.width(preview) > right - col) return;
        _ = a.write(col, last[1], right - col, .{ .fg = f.bg.mix(f.good, 0.82), .italic = true }, preview);
    }

    var row = from[1];
    while (row <= to[1]) : (row += 1) {
        var col = if (row == from[1]) from[0] else box.x;
        const limit = if (row == to[1]) @min(right, to[0]) else right;
        while (col < limit) : (col += 1) if (a.cell(col, row)) |q| {
            q.style.strike = true;
            q.style.fg = f.fg.mix(f.failure, 0.55);
        };
    }
    c.shown = true;
    if (preview.len == 0 or height <= 0) return;
    const edge = if (d.owner == null) a.p.code.x else box.x;
    c.virtual_top = to[1];
    c.virtual_rows = height;
    row = bottom - 1;
    while (row > to[1] + height) : (row -= 1) {
        var col = edge;
        while (col < right) : (col += 1) if (a.cell(col, row)) |dest| {
            dest.* = if (a.cell(col, row - height)) |src| src.* else .{};
        };
    }
    if (y > to[1]) a.cursor = if (y + height < bottom) .{ x, y + height } else null;
    var it = std.mem.splitScalar(u8, preview, '\n');
    row = to[1] + 1;
    while (row <= to[1] + height) : (row += 1) {
        var col = edge;
        while (col < right) : (col += 1) if (a.cell(col, row)) |q| {
            q.* = .{};
        };
        const line = it.next() orelse break;
        const shown = @import("../preview/page.zig").skipCols(line, d.left);
        _ = a.write(box.x, row, box.w, .{ .fg = f.bg.mix(f.good, 0.82), .italic = true }, shown);
    }
    if (needed > height) _ = a.put(right - 1, bottom - 1, 1, f.dim, "…");
}

fn display(al: std.mem.Allocator, text: []const u8, indent: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |ch| switch (ch) {
        '\r' => {},
        '\t' => try out.appendNTimes(al, ' ', indent),
        else => try out.append(al, if (ch < ' ' and ch != '\n') ' ' else ch),
    };
    return out.items;
}

/// A separate mouse target below the language server items. Arrow keys,
/// Enter and Tab continue to belong to the selected language server item.
pub fn completionRow(a: *App, d: *Doc) ?[]const u8 {
    const c = zeta.active(a, d) orelse return null;
    if (a.set.prediction_mode == .subtle and !c.manual) return null;
    const p = c.set.first;
    const text = std.mem.trim(u8, p.text, " \t\n\r");
    const first = std.mem.sliceTo(text, '\n');
    const summary = if (p.jump(d)) a.print("Go to line {d}", .{d.buf.lineOf(p.lo) + 1}) else if (p.text.len == 0) "Delete text" else if (first.len == 0) "Insert whitespace" else @import("../lsp/popups.zig").oneLine(a, first);
    c.shown = true;
    return a.print("Zeta  {s}  {s}", .{ a.keyName(.zeta_accept), summary });
}

const Rect = @import("../screen/canvas.zig").Rect;
const Sym = @import("../screen/gui.zig").Sym;

/// Draw controls in pixels so the selected state never depends on font coverage.
pub fn menuRow(a: *App, r: Rect, i: usize, cmd: ui.Cmd, title: []const u8, u: f32, size: f32) void {
    const f = a.th;
    const g = &a.g;
    if (cmd == .zeta_mode) {
        const track = r.inset(2 * u);
        g.shape(track, 6 * u, f.pop.mix(f.bg, 0.7));
        const width = track.w / 2;
        for ([_]([]const u8){ "Eager", "Subtle" }, 0..) |name, j| {
            const selected = (a.set.prediction_mode == .subtle) == (j == 1);
            const act: ui.Act = .{ .menu = .{ .subtle = j == 1 } };
            const tab: Rect = .{ .x = track.x + width * @as(f32, @floatFromInt(j)), .y = track.y, .w = width, .h = track.h };
            if (selected or a.hovered(act)) g.shape(tab.inset(2 * u), 4 * u, if (selected) f.pop.mix(f.accent, 0.24) else f.hover);
            _ = g.text(a, .ui, size * 0.94, tab, .center, if (selected) f.accent else f.dim, name);
            g.hit(tab, act);
        }
        return;
    }
    const act: ui.Act = .{ .menu = .{ .item = i } };
    if (a.hovered(act)) a.menu.at = i;
    if (a.menu.at == i) g.shape(r, 5 * u, f.pop.mix(f.fg, 0.08));
    const toggle: ?bool = switch (cmd) {
        .zeta_buffer => if (a.doc()) |d| filter.automatic(a, d) else false,
        .zeta_language => if (a.doc()) |d| language(a, d) else false,
        .zeta_all => a.set.show_edit_predictions,
        .zeta_provider => a.set.edit_prediction_provider == .zed,
        else => null,
    };
    const icon: Sym = switch (cmd) {
        .zeta_account => .bolt,
        .zeta_login, .zeta_logout => .person,
        .zeta_refresh => .refresh,
        .zeta_buffer => .text,
        .zeta_language => .code,
        .zeta_all => .layers,
        .zeta_clear => .trash,
        .zeta_privacy => .info,
        .zeta_provider => .power,
        else => .pencil,
    };
    const label_text = switch (cmd) {
        .zeta_buffer => "This buffer",
        .zeta_language => if (a.doc()) |d| d.lang.name else "This language",
        .zeta_all => "All files",
        .zeta_provider => "Zed predictions",
        .zeta_clear => "Clear edit history",
        .zeta_refresh => "Refresh usage",
        .zeta_show => "Predict edit at cursor",
        .zeta_privacy => "Privacy policy",
        else => title,
    };
    const ink = if (cmd == .zeta_account) f.accent else f.fg;
    g.sym(a, icon, .{ .x = r.x + 9 * u, .y = r.y, .w = 18 * u, .h = r.h }, 16 * u, if (cmd == .zeta_account) ink else f.dim);
    const text_box: Rect = .{ .x = r.x + 36 * u, .y = r.y, .w = r.w - 48 * u, .h = r.h };
    var room = text_box;
    if (toggle) |on| {
        const pill: Rect = .{ .x = r.right() - 42 * u, .y = r.y + (r.h - 16 * u) / 2, .w = 30 * u, .h = 16 * u };
        g.shape(pill, 8 * u, if (on) f.accent else f.pop.mix(f.fg, 0.24));
        g.shape(.{ .x = pill.x + (if (on) @as(f32, 16) else 2) * u, .y = pill.y + 2 * u, .w = 12 * u, .h = 12 * u }, 6 * u, if (on) f.bg else f.fg);
        room.w -= 40 * u;
    } else if (cmd == .zeta_show) {
        const shortcut = a.keyName(cmd);
        room.w -= g.width(.ui, size * 0.85, shortcut) + 10 * u;
        _ = g.text(a, .ui, size * 0.85, text_box, .right, f.dim, shortcut);
    }
    _ = g.text(a, .ui, size, room, .left, ink, label_text);
    g.hit(r, act);
}
