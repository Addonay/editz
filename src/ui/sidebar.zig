//! The tree of files beside the code.
const std = @import("std");
const canvas = @import("../screen/canvas.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const Rect = canvas.Rect;
const Color = canvas.Color;
const term = @import("../screen/term.zig");
const Act = @import("ui.zig").Act;

const App = @import("ui.zig").App;
const BarId = @import("ui.zig").BarId;
const Box = @import("ui.zig").Box;

pub fn drawSide(a: *App, b: Box) void {
    var r = a.toEdge(b);
    // Up to the edge of the window, above the first row.
    r.y -= a.t.top();
    r.h += a.t.top();
    a.side_end = b.y + b.h;
    a.side_list = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    const round = roundness(a);
    // The outer side goes on to the edge of the window.
    if (!std.meta.eql(a.th.card, a.th.bg)) a.shape(.card, r, if (a.set.side_right) .{ round, 0, 0, round } else .{ 0, round, round, 0 }, a.th.card);
    if (!a.set.side_card) a.shape(.card, .{ .x = if (a.set.side_right) r.x else r.right() - 1, .y = r.y, .w = 1, .h = r.h }, @splat(0), a.th.border);
    const list: Box = .{ .x = b.x, .y = b.y + 1, .w = b.w, .h = b.h - 1 };
    a.hit(list, .side_head);
    if (!a.set.git or a.git.state != .ready) a.side = .files;
    const focused = a.focus == .tree;
    if (a.side == .git) {
        _ = a.t.put(b.x + 1, b.y, headRoom(a, b) - 2, .{ .fg = a.th.fg, .bold = true }, "Changes");
        changes.draw(a, list);
        a.sideEdge(b);
        const seen = a.changes.seen;
        a.sideBar(.git, .{ .x = list.x, .y = list.y, .w = list.w, .h = @min(@as(i32, @intCast(seen[1])), list.h) }, a.changes.top, a.changes.slip, seen[0], seen[1]);
        return;
    }
    if (a.tree.rows.len > 0) drawHead(a, .{ .x = b.x, .y = b.y, .w = headRoom(a, b), .h = 1 });
    const rows = a.tree.rows.len;
    // Where a name is being typed: an extra row, or over the old name.
    var typing: ?usize = null;
    var depth: u16 = 0;
    var extra = false;
    if (a.naming) |q| {
        extra = q.kind != .move;
        typing = for (a.tree.rows, 0..) |x, i| {
            if (!std.mem.eql(u8, x.path, a.menu.path)) continue;
            depth = x.depth + @intFromBool(extra);
            break i + @intFromBool(extra);
        } else null;
        // A file comes after the folders, where it will be.
        if (typing) |*at| if (q.kind == .new_file) while (at.* < rows) : (at.* += 1) {
            const x = a.tree.rows[at.*];
            if (x.depth < depth or (x.depth == depth and !x.dir)) break;
        };
        if (typing == null) a.unname();
    }
    if (typing == null) extra = false;
    const n = rows + @intFromBool(extra);
    // One column is free at each side, and a name being typed has some room.
    const wide = @max(a.tree.width(step(a)), if (typing != null) (depth + 1) * step(a) + @max(term.width(a.name_in.buf.items) + 1, 16) else 0) + 2;
    a.row_past = @as(f32, @floatFromInt(@max(wide - list.w, 0))) * a.t.cw;
    // The last row can go above the bar at the bottom.
    const h: usize = @intCast(@max(list.h - @intFromBool(a.row_past > 0), 1));
    if (!a.saw_row or (typing != null and !a.naming.?.seen)) {
        // Nothing is selected when the row is past the end.
        const at = typing orelse if (a.row < rows) a.row else a.row_top;
        if (at <= a.row_top) {
            a.row_top = at;
            a.row_slip = 0;
        }
        if (at >= a.row_top + h) {
            a.row_top = at + 1 - h;
            a.row_slip = 0;
        }
        if (typing != null) {
            revealAcross(a, list, depth, 16);
        } else if (at > 0 and at < rows and at == a.row) {
            const x = a.tree.rows[at];
            revealAcross(a, list, x.depth, term.width(x.name));
        }
        a.saw_row = true;
        if (a.naming) |*q| q.seen = true;
    }
    // The project itself is always there, in the first row.
    if (a.row_top < 1 or a.row_top >= n -| h) a.row_slip = 0;
    a.row_top = @max(@min(a.row_top, n -| h), 1);
    a.row_seen = .{ n -| 1, h };
    a.row_left = std.math.clamp(a.row_left, 0, a.row_past);
    a.openList(list, a.row_slip, a.row_left - @as(f32, @floatFromInt(passed(a))) * a.t.cw);
    const open: ?[]const u8 = if (a.file()) |d| d.path else null;
    for (a.row_top..@min(n, a.row_top + @as(usize, @intCast(@max(list.h, 0))) + 1), 0..) |v, y| {
        const line: Box = .{ .x = list.x, .y = list.y + @as(i32, @intCast(y)), .w = list.w, .h = 1 };
        const p = a.toEdge(line);
        if (typing == v) {
            a.drawName(line, depth);
            continue;
        }
        const i = if (extra and v > typing.?) v - 1 else v;
        var e = a.tree.rows[i];
        const mark = if (a.set.git and a.set.git_status) a.git.markOf(e.path, e.dir) else .none;
        if (mark == .ignored) e.quiet = true;
        const current = open != null and std.mem.eql(u8, open.?, e.path);
        if (current) a.shape(.tree, if (focused and i == a.row) a.px(line) else p, corners(a, line), a.th.active) else if (a.hovered(.{ .row = i })) a.shape(.tree, p, corners(a, line), a.th.hover);
        if (focused and i == a.row) a.ring(line, if (current) a.th.active else if (a.hovered(.{ .row = i })) a.th.hover else a.th.card);
        a.hit(line, .{ .row = i });
        a.t.list.across = true;
        defer a.t.list.across = false;
        var x = indentRow(a, line, e.depth);
        // Names are only cut short while nothing has moved.
        const end = if (a.row_left > 0) x + step(a) + term.width(e.name) else line.x + line.w - 1;
        if (a.showIcons()) {
            a.icon(.tree, x, line.y, e.name, if (e.dir) e.open else null, e.quiet);
            x += 3;
        } else if (e.dir) {
            // Without pictures only this tells a folder.
            x += a.put(x, line.y, 1, a.th.faint, if (e.open) "▾" else "▸") + 1;
        } else x += 2;
        const changed = for (a.docs.items) |d| {
            if (d.dirty() and d.path != null and std.mem.eql(u8, d.path.?, e.path)) break true;
        } else false;
        const bad = if (e.dir) 0 else intel.worst(a, e.path);
        _ = a.put(x, line.y, end - x, if (bad > 0) intel.levelColor(a, bad) else if (changed) a.th.warn else if (changes.nameColor(a, e.path, e.dir)) |q| q else if (current) a.th.fg else if (e.quiet) a.th.tree.ignored else a.th.tree.name, e.name);
    }
    a.closeList();
    a.sideEdge(b);
    a.sideBar(.tree, list, a.row_top - 1, a.row_slip, n -| 1, h);
    if (a.row_past > 0) {
        // Between the edge that resizes the sidebar and the other bar.
        const area = a.px(.{ .x = list.x + 1, .y = list.y + list.h - 1, .w = list.w - 2, .h = 1 });
        const thick = if (a.t.graphics) 6 * a.u() else area.h;
        a.addBarAt(.{ .of = .tree_x }, .{ .x = area.x, .y = area.bottom() - thick, .w = area.w, .h = thick }, true, a.row_left, @intFromFloat(@ceil(a.row_past)), @as(f32, @floatFromInt(list.w)) / @as(f32, @floatFromInt(wide)));
    }
}

/// What is drawn until `closeList` is in rows that are `slip` pixels above
/// their places and only show in `list`. One more row than fits can be drawn.
/// Text is `slide` pixels further left, and so is the rest while `across`.
pub fn openList(a: *App, list: Box, slip: f32, slide: f32) void {
    a.side_list = a.px(list);
    const clip = a.toEdge(list);
    a.t.openList(list.x, list.y, list.w, list.h, slip, slide, clip) catch return;
    a.bounds = clip;
    a.outside = a.cursor;
    a.cursor = null;
}
pub fn closeList(a: *App) void {
    if (!a.t.list.open) return;
    a.t.closeList(a.cursor != null);
    if (a.cursor == null) a.cursor = a.outside;
    a.outside = null;
    a.bounds = canvas.everywhere;
}
/// Scroll what the sidebar shows by pixels. False at the end of it.
pub fn slideList(a: *App, by: f32) bool {
    const at = if (a.side == .git) @as(f32, @floatFromInt(a.changes.top)) * a.t.ch + a.changes.slip else @as(f32, @floatFromInt(a.row_top -| 1)) * a.t.ch + a.row_slip;
    return a.scrollList(at + by);
}
/// Scroll it to so many pixels from its beginning.
pub fn scrollList(a: *App, to: f32) bool {
    const seen = if (a.side == .git) a.changes.seen else a.row_seen;
    const ch = a.t.ch;
    const most = @as(f32, @floatFromInt(seen[0] -| seen[1])) * ch;
    const at = std.math.clamp(to, 0, most);
    // Many small steps add up to a little less than whole rows.
    const row = @floor(at / ch + 0.002);
    const top: usize = @intFromFloat(row);
    const slip = @max(at - row * ch, 0);
    if (a.side == .git) {
        a.changes.top = top;
        a.changes.slip = slip;
    } else {
        a.row_top = top + 1;
        a.row_slip = slip;
    }
    // Another row comes under the mouse, though that does not move.
    const under = a.side_list.contains(a.mouse.x, a.mouse.y);
    if (under and a.drag == .none) if (a.hover) |x| {
        const i = top + @as(usize, @intFromFloat(@floor(@max(a.mouse.y - a.side_list.y + slip, 0) / ch)));
        if (x == .row and x.row > 0 and i + 1 < a.tree.rows.len) a.hover = .{ .row = i + 1 };
        if (x == .git and (x.git == .row or x.git == .check) and i < seen[0]) a.hover = .{ .git = .{ .row = i } };
    };
    return at == to;
}
/// Put so many pixels of the rows left of the sidebar. False at the ends.
pub fn crossList(a: *App, to: f32) bool {
    a.row_left = std.math.clamp(to, 0, a.row_past);
    return a.row_left == to;
}
/// Whole columns of that.
fn passed(a: *const App) i32 {
    // Many small steps add up to a little less than whole columns.
    return @intFromFloat(@floor(a.row_left / a.t.cw + 0.002));
}
/// Bring a name this far in into view, or its beginning if it is too long.
fn revealAcross(a: *App, list: Box, depth: u16, n: i32) void {
    const cw = a.t.cw;
    const start = @as(i32, depth) * step(a);
    a.row_left = @max(a.row_left, @as(f32, @floatFromInt(start + step(a) + n + 2 - list.w)) * cw);
    // The level above it shows, too.
    a.row_left = @min(a.row_left, @as(f32, @floatFromInt(@max(start - step(a), 0))) * cw);
}
/// The columns of the first row that the window's buttons leave.
fn headRoom(a: *const App, b: Box) i32 {
    return if (b.x + b.w >= a.t.cols) @max(b.w - a.t.taken(), 2) else b.w;
}
/// The project, as the title of the sidebar. The rest of the row is free, to
/// drag the window by.
fn drawHead(a: *App, b: Box) void {
    const e = a.tree.rows[0];
    var x = b.x + 1;
    const icons: i32 = if (a.showIcons()) 3 else 0;
    const n = @min(term.width(e.name), b.x + b.w - x - icons - 1);
    if (n <= 0) return;
    const act: Act = .{ .row = 0 };
    const at: Box = .{ .x = b.x, .y = b.y, .w = icons + n + 2, .h = 1 };
    const over = a.hovered(act);
    const k = a.u();
    const chosen = a.focus == .tree and a.row == 0;
    if (over or chosen) {
        const r = a.px(at);
        a.shape(.tree, .{ .x = r.x + 2 * k, .y = r.y, .w = r.w - 2 * k, .h = r.h }, @splat(3 * k), if (chosen) a.th.active else a.th.hover);
    }
    if (icons > 0) a.icon(.tree, x, b.y, e.name, e.open, false);
    x += icons;
    _ = a.t.put(x, b.y, n, .{ .fg = if (over or chosen) a.th.fg else a.th.tree.name, .bold = true }, e.name);
    a.hit(at, act);
}
/// Over the edge that resizes the sidebar, only the inner half is the bar.
pub fn sideBar(a: *App, of: @FieldType(BarId, "of"), list: Box, top: usize, slip: f32, n: usize, h: usize) void {
    if (n <= h or (!a.set.side_right and !a.t.graphics)) return;
    const area = a.px(list);
    const cw = a.t.cw;
    a.addBar(.{ .of = of }, .{ .x = area.right() - cw, .y = area.y, .w = if (a.set.side_right) cw else cw * 0.6, .h = area.h }, false, @intFromFloat(@as(f32, @floatFromInt(top)) * a.t.ch + slip), @intFromFloat(@as(f32, @floatFromInt(n - h)) * a.t.ch), @as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(n)));
}

/// What is inside of a folder is as far in as its icon is wide.
fn step(a: *const App) i32 {
    return if (a.showIcons()) 3 else 2;
}
/// Where the contents of a row start.
fn indentRow(a: *const App, line: Box, depth: u16) i32 {
    return line.x + 1 + @as(i32, depth) * step(a) - passed(a);
}

fn roundness(a: *App) f32 {
    return if (a.set.side_card and a.t.graphics) 12 * a.u() else 0;
}
/// A row follows the corners of the sidebar.
pub fn corners(a: *App, line: Box) [4]f32 {
    // Between two rows it is not at the corner.
    if (a.t.list.open and a.t.list.slip > 0) return @splat(0);
    const top = if (line.y == 0) roundness(a) else 0;
    const low = if (line.y + line.h == a.side_end) roundness(a) else 0;
    return if (a.set.side_right) .{ top, 0, 0, low } else .{ 0, top, low, 0 };
}

/// Around the row in the sidebar that has the keyboard.
pub fn ring(a: *App, line: Box, inside: Color) void {
    var r = a.px(line);
    if (line.x + line.w >= a.t.cols) {
        // Also over what is left of the window beside the last column.
        const left = a.t.wide - r.right();
        if (left > 0 and left < a.t.cw) r.w += left;
    }
    if (!a.t.graphics) return a.shape(.tree, r, @splat(0), a.th.card.mix(a.th.tree.ring, 0.45));
    const t = @max(@round(a.u()), 1);
    const round = corners(a, line);
    if (round[0] + round[1] + round[2] + round[3] > 0) {
        a.shape(.tree, r, round, a.th.tree.ring);
        var inner = round;
        for (&inner) |*x| x.* = @max(x.* - t, 0);
        return a.shape(.tree, .{ .x = r.x + t, .y = r.y + t, .w = r.w - 3 * t, .h = r.h - 2 * t }, inner, inside);
    }
    for ([_]Rect{
        .{ .x = r.x, .y = r.y, .w = r.w, .h = t },
        .{ .x = r.x, .y = r.bottom() - t, .w = r.w, .h = t },
        .{ .x = r.x, .y = r.y, .w = t, .h = r.h },
        // Thicker at the end, as in Zed.
        .{ .x = r.right() - 2 * t, .y = r.y, .w = 2 * t, .h = r.h },
    }) |q| a.shape(.tree, q, @splat(0), a.th.tree.ring);
}

/// The row where a file or folder gets its name.
pub fn drawName(a: *App, line: Box, depth: u16) void {
    const s = std.mem.trim(u8, a.name_in.buf.items, " ");
    const dir = a.naming.?.dir or std.mem.endsWith(u8, s, "/");
    a.ring(line, a.th.card);
    a.hit(line, .name_field);
    a.t.list.across = true;
    defer a.t.list.across = false;
    var x = indentRow(a, line, depth);
    if (a.showIcons()) {
        a.icon(.tree, x, line.y, std.fs.path.basename(s), if (dir) false else null, false);
        x += 3;
    } else x += 2;
    a.fieldText(.tree, .{ .x = x, .y = line.y, .w = line.x + line.w - x - 1, .h = 1 }, &a.name_in, true);
}

pub fn sideEdge(a: *App, b: Box) void {
    const k = a.u();
    const edge: Box = .{ .x = if (a.set.side_right) b.x else b.x + b.w - 1, .y = b.y, .w = 1, .h = b.h };
    a.hit(edge, .side_edge);
    if (a.hovered(.side_edge) or a.drag == .edge) {
        const er = a.px(edge);
        a.shape(.tree, .{ .x = if (a.set.side_right) er.x else er.right() - k, .y = er.y + 6 * k, .w = k, .h = er.h - 12 * k }, @splat(k), a.th.accent);
    }
}
