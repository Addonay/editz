//! The menu of language servers.
const std = @import("std");
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Color = canvas.Color;
const Rect = canvas.Rect;
const key = term.key;

const accept = @import("completion.zig").accept;
const useFix = @import("fixes.zig").useFix;
const Act = @import("intel.zig").Act;
const Texts = @import("positions.zig").Texts;
const serverAt = @import("positions.zig").serverAt;
const problems = @import("problems.zig").problems;
const detach = @import("sync.zig").detach;
const wanted = @import("sync.zig").wanted;

pub fn click(a: *App, act: Act) !void {
    const c = &a.intel.client;
    const list = c.servers.items;
    switch (act) {
        .servers => {
            a.intel.menu = !a.intel.menu;
            a.intel.menu_at = null;
        },
        .server => |i| a.intel.menu_at = i,
        .log => |i| {
            a.intel.menu = false;
            if (i < list.len) try openLog(a, list[i]);
        },
        // These stay open, to show what comes of it.
        .restart => |i| if (i < list.len) restart(a, list[i]),
        .stop => |i| if (i < list.len) {
            detach(a, list[i]);
            list[i].stop();
        },
        .restart_all => restartAll(a),
        .stop_all => for (list) |s| {
            detach(a, s);
            s.stop();
        },
        .settings => {
            a.intel.menu = false;
            try a.command(.settings);
        },
        .item => |i| try accept(a, i),
        .fix => |i| try useFix(a, i),
        .problems => try problems(a),
        .card, .nothing => {},
    }
}

fn restart(a: *App, s: *lsp.Server) void {
    detach(a, s);
    s.stop();
    s.crashes = 0;
    a.intel.client.launch(s) catch |e| {
        s.state = .failed;
        a.say(true, "Cannot start {s}: {s}", .{ s.name(), @errorName(e) });
    };
}
pub fn restartAll(a: *App) void {
    // One may have been installed meanwhile.
    a.intel.client.missing = .empty;
    for (a.intel.client.servers.items) |s| restart(a, s);
}
pub fn openLog(a: *App, s: *lsp.Server) !void {
    try a.showText(s.name(), if (s.log.items.len > 0) s.log.items else "Nothing yet.\n");
}
pub fn anyLog(a: *App) !void {
    if (a.doc()) |d| for (0..2) |i| if (serverAt(d, i)) |s| return openLog(a, s);
    const l = a.intel.client.servers.items;
    if (l.len == 0) return a.say(false, "No language server is running", .{});
    try openLog(a, l[0]);
}

/// Size of the button in the status bar, in cells.
pub const button_width = 3;

pub fn stateColor(a: *App, s: *const lsp.Server) Color {
    return switch (s.state) {
        .running => if (s.progress.len > 0) a.th.warn else a.th.good,
        .starting => a.th.warn,
        .stopped => a.th.faint,
        .failed => a.th.failure,
    };
}
pub fn stateName(s: *const lsp.Server) []const u8 {
    return switch (s.state) {
        .running => if (s.progress.len > 0) "Working" else "Running",
        .starting => "Starting",
        .stopped => "Stopped",
        .failed => "Not running",
    };
}
/// The servers of the file on screen.
pub fn serving(a: *App, s: *const lsp.Server) bool {
    const d = a.file() orelse return false;
    return s.config.covers(if (d.note != null) "Python" else d.lang.name, d.path orelse return false);
}
/// The colour of the status bar's button, for the file on screen only.
pub fn buttonColor(a: *App) Color {
    var any = false;
    var busy = false;
    for (a.intel.client.servers.items) |s| if (serving(a, s)) switch (s.state) {
        .failed => return a.th.failure,
        .starting => busy = true,
        .running => {
            any = true;
            if (s.progress.len > 0) busy = true;
        },
        .stopped => {},
    };
    return if (busy) a.th.warn else if (any) a.th.good else a.th.faint;
}

/// Servers that would know an open file but are not installed. Those with a
/// stand-in that is are left out.
fn absent(a: *App) []const *const lsp.Config {
    var out: std.ArrayList(*const lsp.Config) = .empty;
    const c = &a.intel.client;
    for (&lsp.configs, 0..) |*k, i| if (c.missing.isSet(i)) {
        var it: Texts = .{ .a = a };
        const used = while (it.next()) |d| {
            const file = d.owner orelse d;
            if (!wanted(d) or !k.covers(d.lang.name, file.path.?)) continue;
            const other = for (c.servers.items) |s| {
                if (s.config.helper == k.helper and s.config.covers(d.lang.name, file.path.?)) break true;
            } else false;
            if (!other) break true;
        } else false;
        if (used) out.append(a.frame.allocator(), k) catch break;
    };
    return out.items;
}

fn plural(a: *App, n: usize, what: []const u8) []const u8 {
    return a.print("{d} {s}{s}", .{ n, what, if (n == 1) "" else "s" });
}
/// Languages, version, memory and what it looks after.
pub fn details(a: *App, s: *const lsp.Server) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    const al = a.frame.allocator();
    out.appendSlice(al, std.mem.join(al, ", ", s.config.langs) catch "") catch return "";
    if (s.version.len > 0) {
        const v = if (std.mem.findScalar(u8, s.version, ' ')) |i| s.version[0..i] else s.version;
        out.print(al, "  ·  {s}", .{v}) catch {};
    }
    if (s.state == .running) out.print(al, "  ·  {d:.0} MB", .{@as(f64, @floatFromInt(s.memory())) / 1e6}) catch {};
    return out.items;
}
fn known(a: *App, s: *const lsp.Server) struct { files: usize, bad: [2]usize } {
    var n: usize = 0;
    var bad: [2]usize = .{ 0, 0 };
    var last: ?*Doc = null;
    var it: Texts = .{ .a = a };
    while (it.next()) |d| for (0..2) |i| if (d.servers[i] == @as(?*const anyopaque, @ptrCast(s))) {
        const file = d.owner orelse d;
        if (file != last) n += 1;
        last = file;
        for (d.diags.items) |x| if (x.by == i and x.level <= 2) {
            bad[x.level - 1] += 1;
        };
    };
    return .{ .files = n, .bad = bad };
}

/// Keys while the panel is open. It takes them all.
pub fn menuKey(a: *App, code: u21, mods: term.Mods) !bool {
    const st = &a.intel;
    const n = st.client.servers.items.len;
    const at = st.menu_at orelse 0;
    if (!mods.none()) return false;
    switch (code) {
        key.escape => st.menu = false,
        key.up => st.menu_at = if (st.menu_at == null) 0 else at -| 1,
        key.down => st.menu_at = if (st.menu_at == null) 0 else @min(at + 1, n -| 1),
        key.enter, 'l' => if (n > 0) try click(a, .{ .log = at }),
        'r' => if (n > 0) try click(a, .{ .restart = at }),
        's', key.delete => if (n > 0) try click(a, .{ .stop = at }),
        else => {},
    }
    return true;
}
/// Letters mean the same as those keys. True when used.
pub fn menuTyped(a: *App, s: []const u8) !bool {
    if (!a.intel.menu) return false;
    return menuKey(a, std.ascii.toLower(s[0]), .{});
}

pub fn drawMenu(a: *App) void {
    const st = &a.intel;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const small = size * 0.86;
    const quiet = f.pop.mix(f.fg, 0.62);
    const list = st.client.servers.items;
    const lack = absent(a);
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows - 1)) * a.t.ch;
    const card = @round(66 * u);
    const gap = 6 * u;
    const row = @round(28 * u);
    var h = 44 * u + 46 * u;
    h += if (list.len == 0) (if (lack.len > 0) 0 else 54 * u) else (card + gap) * @as(f32, @floatFromInt(list.len));
    if (lack.len > 0) h += 26 * u + row * @as(f32, @floatFromInt(lack.len));
    h = @round(@min(h, H - 8 * u));
    const w = @round(@min(440 * u, W - 2 * a.t.cw));
    const box: Rect = .{ .x = @round(@min(a.t.cw, W - w)), .y = @round(H - h - 6 * u), .w = w, .h = h };
    a.g.surface(a, box, 9 * u);
    a.g.hit(box, .{ .intel = .nothing });
    const in: Rect = .{ .x = box.x + 10 * u, .y = box.y, .w = box.w - 20 * u, .h = box.h };
    const tw = a.g.text(a, .bold, size, .{ .x = in.x + 4 * u, .y = box.y + 8 * u, .w = in.w, .h = 28 * u }, .left, f.fg, "Language servers");
    _ = a.g.text(a, .ui, small, .{ .x = in.x + tw + 20 * u, .y = box.y + 8 * u, .w = in.w - tw - 24 * u, .h = 28 * u }, .right, quiet, std.fs.path.basename(a.root));
    var y = box.y + 42 * u;
    const foot = box.bottom() - 40 * u;
    a.g.clip = .{ .x = box.x, .y = y, .w = box.w, .h = foot - y };
    if (list.len == 0 and lack.len == 0) {
        _ = a.g.text(a, .ui, size, .{ .x = in.x + 4 * u, .y = y + 4 * u, .w = in.w - 8 * u, .h = 36 * u }, .left, quiet, if (a.set.lsp) "None is needed for the open files" else "Turned off in the settings");
        y += 54 * u;
    }
    for (list, 0..) |s, i| {
        const q: Rect = .{ .x = in.x, .y = @round(y), .w = in.w, .h = card };
        y += card + gap;
        const here = st.menu_at == i;
        a.g.box(q, 7 * u, if (here) f.pop.mix(f.accent, 0.6) else f.pop.mix(f.fg, 0.1), f.pop.mix(f.fg, 0.035));
        a.g.hit(q, .{ .intel = .{ .server = i } });
        a.g.shape(.{ .x = q.x + 13 * u, .y = q.y + 20 * u, .w = 8 * u, .h = 8 * u }, 4 * u, stateColor(a, s));
        const buttons = 3 * 32 * u;
        const x = q.x + 32 * u;
        const room = q.w - 32 * u - buttons - 14 * u;
        const nw = a.g.text(a, .bold, size, .{ .x = x, .y = q.y + 11 * u, .w = room, .h = 24 * u }, .left, f.fg, s.name());
        const what = if (s.state == .running and s.progress.len > 0) s.progress else stateName(s);
        _ = a.g.text(a, .ui, small, .{ .x = x + nw + 9 * u, .y = q.y + 12 * u, .w = room - nw - 9 * u, .h = 24 * u }, .left, if (s.state == .failed) f.failure else quiet, what);
        const k = known(a, s);
        var lx = x;
        lx += a.g.text(a, .ui, small, .{ .x = lx, .y = q.y + 34 * u, .w = q.right() - lx - 12 * u, .h = 22 * u }, .left, quiet, a.print("{s}{s}", .{ details(a, s), if (k.files > 0) a.print("  ·  {s}", .{plural(a, k.files, "file")}) else "" }));
        for (k.bad, [_]gui.Sym{ .failure, .warning }, [_]Color{ f.failure, f.warn }) |n, icon, color| if (n > 0 and lx < q.right() - 60 * u) {
            lx += 12 * u;
            a.g.sym(a, icon, .{ .x = lx, .y = q.y + 34 * u, .w = 14 * u, .h = 22 * u }, 14 * u, color);
            lx += 18 * u + a.g.text(a, .ui, small, .{ .x = lx + 18 * u, .y = q.y + 34 * u, .w = 60 * u, .h = 22 * u }, .left, quiet, a.print("{d}", .{n}));
        };
        const off = s.state == .stopped or s.state == .failed;
        var bx = q.right() - buttons - 6 * u;
        for ([_]Act{ .{ .log = i }, .{ .restart = i }, .{ .stop = i } }, [_]gui.Sym{ .scroll, if (off) .play else .restart, .power }) |act, icon| {
            const r: Rect = .{ .x = bx, .y = q.y + 8 * u, .w = 29 * u, .h = 27 * u };
            bx += 32 * u;
            if (act == .stop and off) continue;
            const over = a.hovered(.{ .intel = act });
            if (over) a.g.shape(r, 5 * u, f.pop.mix(f.fg, 0.13));
            a.g.sym(a, icon, r, 16 * u, if (over and act == .stop) f.failure else if (over) f.fg else quiet);
            a.g.hit(r, .{ .intel = act });
        }
    }
    if (lack.len > 0) {
        _ = a.g.text(a, .ui, small, .{ .x = in.x + 4 * u, .y = y, .w = in.w, .h = 24 * u }, .left, quiet, "Not found in PATH or among Zed's servers");
        y += 26 * u;
        for (lack) |k| {
            a.g.shape(.{ .x = in.x + 13 * u, .y = @round(y + row / 2 - 4 * u), .w = 8 * u, .h = 8 * u }, 4 * u, f.warn);
            const nw = a.g.text(a, .ui, size, .{ .x = in.x + 32 * u, .y = y, .w = in.w * 0.6, .h = row }, .left, f.pop.mix(f.fg, 0.8), k.name);
            _ = a.g.text(a, .ui, small, .{ .x = in.x + 44 * u + nw, .y = y, .w = in.w - nw - 50 * u, .h = row }, .right, quiet, std.mem.join(a.frame.allocator(), ", ", k.langs) catch "");
            y += row;
        }
    }
    a.g.clip = gui.everywhere;
    a.g.shape(.{ .x = box.x + 1, .y = @round(foot), .w = box.w - 2, .h = 1 }, 0, f.border);
    // What the buttons are for, or what can be done to all.
    const line: Rect = .{ .x = in.x + 4 * u, .y = foot, .w = in.w - 8 * u, .h = 40 * u };
    const tip: ?[]const u8 = if (a.hover) |x| if (x == .intel) switch (x.intel) {
        .log => |i| a.print("Show the log of {s}   l", .{list[@min(i, list.len -| 1)].name()}),
        .restart => |i| a.print("Restart {s}   r", .{list[@min(i, list.len -| 1)].name()}),
        .stop => |i| a.print("Stop {s}   s", .{list[@min(i, list.len -| 1)].name()}),
        else => null,
    } else null else null;
    if (tip) |t| {
        _ = a.g.text(a, .ui, small, line, .left, quiet, t);
        return;
    }
    var x = line.x - 8 * u;
    for ([_]Act{ .restart_all, .stop_all, .settings }, [_][]const u8{ "Restart all", "Stop all", "Settings" }, [_]gui.Sym{ .restart, .power, .gear }) |act, s, icon| {
        if (list.len == 0 and act != .settings) continue;
        const bw = a.g.width(.ui, small, s) + 40 * u;
        const r: Rect = .{ .x = if (act == .settings) line.right() - bw + 8 * u else x, .y = foot + 6 * u, .w = bw, .h = 28 * u };
        x += bw + 4 * u;
        const over = a.hovered(.{ .intel = act });
        if (over) a.g.shape(r, 5 * u, f.pop.mix(f.fg, 0.1));
        a.g.sym(a, icon, .{ .x = r.x + 9 * u, .y = r.y, .w = 16 * u, .h = r.h }, 14 * u, if (over) f.fg else quiet);
        _ = a.g.text(a, .ui, small, .{ .x = r.x + 30 * u, .y = r.y, .w = bw - 32 * u, .h = r.h }, .left, if (over) f.fg else quiet, s);
        a.g.hit(r, .{ .intel = act });
    }
}
