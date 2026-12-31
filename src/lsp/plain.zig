//! The same cards, lists and menu without graphics.
const std = @import("std");
const Allocator = std.mem.Allocator;
const ui = @import("../ui/ui.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Color = canvas.Color;

const Flow = @import("flow.zig").Flow;
const Aim = @import("hover.zig").Aim;
const cardDoc = @import("hover.zig").cardDoc;
const Act = @import("intel.zig").Act;
const cellOf = @import("popups.zig").cellOf;
const inkOf = @import("popups.zig").inkOf;
const lookOf = @import("popups.zig").lookOf;
const oneLine = @import("popups.zig").oneLine;
const get = @import("positions.zig").get;
const int = @import("positions.zig").int;
const str = @import("positions.zig").str;
const levelColor = @import("problems.zig").levelColor;
const details = @import("servers.zig").details;
const stateColor = @import("servers.zig").stateColor;
const stateName = @import("servers.zig").stateName;

fn plainBox(a: *App, at: [2]i32, w: i32, h: i32, above: bool) ui.Box {
    const cols: i32 = @intCast(a.t.cols);
    const rows: i32 = @intCast(a.t.rows);
    const over = if (above) at[1] - h >= 0 else at[1] + 1 + h > rows and at[1] - h >= 0;
    const b: ui.Box = .{ .x = std.math.clamp(at[0] - 1, 0, @max(cols - w, 0)), .y = std.math.clamp(if (over) at[1] - h else at[1] + 1, 0, @max(rows - h, 0)), .w = @min(w, cols), .h = @min(h, rows) };
    a.popup(b);
    return b;
}

pub fn plainCard(a: *App) void {
    const c = &a.intel.card.?;
    const d = cardDoc(a) orelse return;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const at = cellOf(a, d, c.lo) orelse return;
    const al = a.frame.allocator();
    const Line = struct { []const u8, Color };
    var out: std.ArrayList(Line) = .empty;
    const room: usize = @min(a.t.cols -| 6, 76);
    for (d.diags.items) |x| if (x.lo <= c.hi and x.hi >= c.lo) wrap(al, &out, x.text, levelColor(a, x.level), room);
    var it = std.mem.splitScalar(u8, plainTables(al, std.mem.trim(u8, c.text, "\n ")), '\n');
    while (it.next()) |l| if (!std.mem.startsWith(u8, l, "```")) wrap(al, &out, l, a.th.fg, room);
    if (out.items.len == 0) return;
    const skip: usize = @min(@as(usize, @intFromFloat(c.scroll[0] / a.t.ch)), out.items.len - 1);
    const n = @min(out.items.len - skip, @max(a.t.rows / 2, 3));
    var w: i32 = 0;
    for (out.items) |l| w = @max(w, term.width(l[0]));
    const b = plainBox(a, at, w + 4, @intCast(n), true);
    a.intel.card_box = a.px(b);
    a.intel.cards[0] = a.px(b);
    a.hit(b, .{ .intel = .card });
    for (out.items[skip..][0..n], 0..) |l, i| _ = a.put(b.x + 2, b.y + @as(i32, @intCast(i)), b.w - 3, l[1], l[0]);
}
/// Tables with their columns in line.
fn plainTables(al: Allocator, s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l0| {
        if (!std.mem.startsWith(u8, l0, "|") or !Flow.ruled(it.rest())) {
            out.print(al, "{s}\n", .{l0}) catch return s;
            continue;
        }
        var list: std.ArrayList([]const u8) = .empty;
        list.append(al, l0) catch return s;
        _ = it.next();
        while (it.peek()) |l| {
            if (!std.mem.startsWith(u8, l, "|")) break;
            list.append(al, l) catch return s;
            _ = it.next();
        }
        var wide: [Flow.most_columns]usize = @splat(0);
        var c: [Flow.most_columns][]const u8 = undefined;
        for (list.items) |l| for (c[0..Flow.cells(l, &c)], 0..) |x, k| {
            wide[k] = @max(wide[k], @as(usize, @intCast(term.width(x))));
        };
        for (list.items) |l| {
            const n = Flow.cells(l, &c);
            for (c[0..n], 0..) |x, k| {
                out.appendSlice(al, x) catch return s;
                if (k + 1 == n) break;
                out.appendNTimes(al, ' ', wide[k] - @as(usize, @intCast(term.width(x)))) catch return s;
                out.appendSlice(al, " │ ") catch return s;
            }
            out.append(al, '\n') catch return s;
        }
    }
    return std.mem.trimEnd(u8, out.items, "\n");
}
fn wrap(al: Allocator, out: anytype, s: []const u8, color: Color, room: usize) void {
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l0| {
        var l = l0;
        while (term.width(l) > room) {
            var n: usize = 0;
            var space: usize = 0;
            while (n < l.len and term.width(l[0..n]) < room) {
                if (l[n] == ' ') space = n;
                n += term.decodeChar(l[n..]).len;
            }
            if (space > 0) n = space;
            out.append(al, .{ l[0..n], color }) catch return;
            l = std.mem.trimStart(u8, l[n..], " ");
        }
        out.append(al, .{ l, color }) catch return;
    }
}

pub fn plainList(a: *App) void {
    const c = &a.intel.comp.?;
    const d = a.doc() orelse return;
    const at = cellOf(a, d, c.from) orelse return;
    const n = @min(c.items.items.len, 10);
    if (c.row < c.top) c.top = c.row;
    if (c.row >= c.top + n) c.top = c.row + 1 - n;
    c.top = @min(c.top, c.items.items.len - n);
    var w: i32 = 24;
    for (c.items.items[c.top..][0..n]) |i| w = @max(w, term.width(str(get(c.list[i.index], "label")) orelse "") + 26);
    w = @min(w, 70);
    const prediction = @import("../zeta/view.zig").completionRow(a, d);
    if (prediction != null) w = @max(w, 42);
    const b = plainBox(a, at, w, @intCast(n + @as(usize, @intFromBool(prediction != null))), false);
    if (prediction) |label| {
        const row: ui.Box = .{ .x = b.x, .y = b.y + @as(i32, @intCast(n)), .w = b.w, .h = 1 };
        _ = a.put(row.x + 1, row.y, row.w - 2, a.th.accent, label);
        a.hit(row, .{ .cmd = .zeta_accept });
    }
    for (c.items.items[c.top..][0..n], c.top..) |it, i| {
        const v = c.list[it.index];
        const q: ui.Box = .{ .x = b.x, .y = b.y + @as(i32, @intCast(i - c.top)), .w = b.w, .h = 1 };
        const on = i == c.row;
        if (on) a.shape(.pop, a.px(q), @splat(0), a.th.pop.mix(a.th.accent, 0.3));
        a.hit(q, .{ .intel = .{ .item = i } });
        const look = lookOf(int(get(v, "kind")) orelse 0);
        _ = a.put(q.x + 1, q.y, 1, a.th.kinds[@backingInt(look[1])], look[2]);
        const m = a.put(q.x + 3, q.y, q.w - 4, a.th.kinds[@backingInt(inkOf(int(get(v, "kind")) orelse 0, d.lang, str(get(v, "label")) orelse ""))], str(get(v, "label")) orelse "");
        const t = oneLine(a, str(get(v, "detail")) orelse "");
        const tw = @min(term.width(t), q.w - m - 7);
        if (tw > 3) _ = a.put(q.x + q.w - 1 - tw, q.y, tw, a.th.faint, t);
    }
}

pub fn plainSig(a: *App) void {
    const c = &a.intel.sig.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const b = plainBox(a, at, @min(term.width(c.text) + 4, @as(i32, @intCast(a.t.cols)) - 2), 1, true);
    var x = b.x + 2;
    const end = b.x + b.w - 1;
    for ([_][]const u8{ c.text[0..c.lo], c.text[c.lo..c.hi], c.text[c.hi..] }, 0..) |s, i| if (x < end) {
        x += a.put(x, b.y, end - x, if (i == 1) a.th.accent else a.th.dim, oneLine(a, s));
    };
}
pub fn plainFixes(a: *App) void {
    const c = &a.intel.fixes.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const n = @min(c.list.items.len, 12);
    const top = @min(c.row -| (n - 1), c.list.items.len - n);
    var w: i32 = 20;
    for (c.list.items) |x| w = @max(w, term.width(x.title) + 4);
    const b = plainBox(a, at, @min(w, 80), @intCast(n), false);
    for (c.list.items[top..][0..n], top..) |x, i| {
        const q: ui.Box = .{ .x = b.x, .y = b.y + @as(i32, @intCast(i - top)), .w = b.w, .h = 1 };
        if (i == c.row) a.shape(.pop, a.px(q), @splat(0), a.th.pop.mix(a.th.accent, 0.3));
        a.hit(q, .{ .intel = .{ .fix = i } });
        _ = a.put(q.x + 2, q.y, q.w - 3, if (i == c.row) a.th.fg else a.th.dim, x.title);
    }
}

pub fn plainMenu(a: *App) void {
    const st_at = a.intel.menu_at;
    const list = a.intel.client.servers.items;
    const h: i32 = @intCast(@max(list.len, 1) * 2 + 3);
    const rows: i32 = @intCast(a.t.rows);
    const b: ui.Box = .{ .x = 1, .y = @max(rows - 1 - h, 0), .w = @min(46, @as(i32, @intCast(a.t.cols)) - 2), .h = h };
    a.popup(b);
    _ = a.put(b.x + 2, b.y, b.w - 4, a.th.dim, std.fs.path.basename(a.root));
    var y = b.y + 1;
    if (list.len == 0) _ = a.put(b.x + 2, y, b.w - 4, a.th.faint, "No servers for these files");
    for (list, 0..) |s, i| {
        const m = a.put(b.x + 2, y, 24, a.th.fg, a.print("● {s}", .{s.name()}));
        if (a.cell(b.x + 2, y)) |c| c.style.fg = stateColor(a, s);
        _ = a.put(b.x + 4 + m, y, b.w - m - 5, a.th.dim, a.print("{s}  {s}", .{ stateName(s), details(a, s) }));
        var x = b.x + 4;
        for ([_][]const u8{ if (st_at == i) "l Log" else "Log", if (st_at == i) "r Restart" else "Restart", if (st_at == i) "s Stop" else "Stop" }, [_]Act{ .{ .log = i }, .{ .restart = i }, .{ .stop = i } }) |t, act| {
            const w = a.put(x, y + 1, 10, if (a.hovered(.{ .intel = act })) a.th.fg else a.th.accent, t);
            a.hit(.{ .x = x, .y = y + 1, .w = w, .h = 1 }, .{ .intel = act });
            x += w + 2;
        }
        y += 2;
    }
    if (list.len == 0) y += 2;
    var x = b.x + 2;
    for ([_][]const u8{ "Restart all", "Stop all" }, [_]Act{ .restart_all, .stop_all }) |t, act| {
        const w = a.put(x, y, 14, if (a.hovered(.{ .intel = act })) a.th.fg else a.th.accent, t);
        a.hit(.{ .x = x, .y = y, .w = w, .h = 1 }, .{ .intel = act });
        x += w + 3;
    }
}
