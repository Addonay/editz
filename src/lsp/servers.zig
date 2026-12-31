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
const cardDoc = @import("hover.zig").cardDoc;
const Act = @import("intel.zig").Act;
const Texts = @import("positions.zig").Texts;
const serverAt = @import("positions.zig").serverAt;
const expand = @import("problems.zig").expand;
const problems = @import("problems.zig").problems;
const detach = @import("sync.zig").detach;
const wanted = @import("sync.zig").wanted;

pub fn click(a: *App, act: Act) !void {
    const c = &a.intel.client;
    const list = c.servers.items;
    switch (act) {
        .servers => {
            a.intel.menu = !a.intel.menu;
            // Keys go to the one for the file on screen.
            a.intel.menu_at = for (list, 0..) |s, i| {
                if (serving(a, s)) break i;
            } else null;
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
        .message => try expand(a),
        .copy_problem => |i| if (a.intel.card) |*card| if (cardDoc(a)) |d| if (i < d.diags.items.len) {
            try a.setClip(d.diags.items[i].text);
            card.copied = i;
        },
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

/// The texts that a server looks after, and what it found in them.
const Row = struct {
    name: []const u8,
    note: []const u8 = "",
    dot: Color,
    langs: []const u8,
    bytes: usize = 0,
    files: usize,
    bad: [2]usize = .{ 0, 0 },
    /// Null when it is not installed.
    server: ?usize = null,
};
fn rowsOf(a: *App) []const Row {
    const al = a.frame.allocator();
    const f = a.th;
    var out: std.ArrayList(Row) = .empty;
    for (a.intel.client.servers.items, 0..) |s, i| {
        const k = known(a, s);
        const off = s.state == .stopped or s.state == .failed;
        out.append(al, .{
            .name = s.name(),
            .note = switch (s.state) {
                .running => s.progress,
                .failed => if (s.crashes > 0) "Crashed" else "Cannot start",
                else => stateName(s),
            },
            .dot = stateColor(a, s),
            .langs = langsOf(a, s.config),
            .bytes = if (s.state == .running) s.memory() else 0,
            .files = if (off) covered(a, s.config) else k.files,
            .bad = k.bad,
            .server = i,
        }) catch break;
    }
    for (absent(a)) |k| out.append(al, .{ .name = k.name, .dot = f.faint, .langs = langsOf(a, k), .files = covered(a, k) }) catch break;
    return out.items;
}
/// How many open files it could look after.
fn covered(a: *App, k: *const lsp.Config) usize {
    var n: usize = 0;
    for (a.docs.items) |d| if (d.path) |path| if (k.covers(d.lang.name, path)) {
        n += 1;
    };
    return n;
}
/// The languages of its open files, or else the first that it knows.
fn langsOf(a: *App, k: *const lsp.Config) []const u8 {
    const al = a.frame.allocator();
    var out: std.ArrayList([]const u8) = .empty;
    for (k.langs) |lang| for (a.docs.items) |d| if (d.path) |path| if (std.mem.eql(u8, d.lang.name, lang) and k.covers(lang, path)) {
        out.append(al, lang) catch {};
        break;
    };
    return if (out.items.len == 0) k.langs[0] else std.mem.join(al, ", ", out.items) catch "";
}

/// A table with a line for each server.
pub fn drawMenu(a: *App) void {
    const st = &a.intel;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const small = size * 0.93;
    const quiet = f.pop.mix(f.fg, 0.66);
    const faint = f.pop.mix(f.fg, 0.54);
    const list = st.client.servers.items;
    const rows = rowsOf(a);
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows - 1)) * a.t.ch;
    const top = @round(44 * u);
    const names = @round(32 * u);
    const row = @round(40 * u);
    const room: usize = @intFromFloat(@max(@floor((H - 14 * u - top - names) / row), 1));
    const shown = @min(rows.len, room);
    const h = top + if (rows.len == 0) @round(54 * u) else names + row * @as(f32, @floatFromInt(shown));
    const w = @round(@min(760 * u, W - 2 * a.t.cw));
    const box: Rect = .{ .x = @round(std.math.clamp(st.button_x, 6 * u, @max(W - w - 6 * u, 6 * u))), .y = @round(H - h - 6 * u), .w = w, .h = h };
    a.g.surface(a, box, 9 * u);
    a.g.hit(box, .{ .intel = .nothing });

    // What can be done to all, from the right.
    var right = box.right() - 8 * u;
    const bar: Rect = .{ .x = box.x + 14 * u, .y = box.y, .w = 0, .h = top };
    for ([_]Act{ .settings, .stop_all, .restart_all }, [_][]const u8{ "", "Stop all", "Restart all" }, [_]gui.Sym{ .gear, .power, .restart }) |act, s, icon| {
        if (list.len == 0 and act != .settings) continue;
        const bw = if (s.len == 0) 30 * u else a.g.width(.ui, small, s) + 40 * u;
        right -= bw;
        const r: Rect = .{ .x = right, .y = @round(bar.y + (top - 30 * u) / 2), .w = bw, .h = 30 * u };
        right -= 4 * u;
        const over = a.hovered(.{ .intel = act });
        if (over) a.g.shape(r, 6 * u, f.pop.mix(f.fg, 0.1));
        const color = if (over) f.fg else quiet;
        a.g.sym(a, icon, .{ .x = r.x + if (s.len == 0) 0 else 9 * u, .y = r.y, .w = if (s.len == 0) r.w else 16 * u, .h = r.h }, 15 * u, color);
        if (s.len > 0) _ = a.g.text(a, .ui, small, .{ .x = r.x + 31 * u, .y = r.y, .w = bw - 32 * u, .h = r.h }, .left, color, s);
        a.g.hit(r, .{ .intel = act });
    }
    const tw = a.g.text(a, .bold, size, .{ .x = bar.x, .y = bar.y, .w = right - bar.x, .h = top }, .left, f.fg, "Language servers");
    _ = a.g.text(a, .ui, small, .{ .x = bar.x + tw + 11 * u, .y = bar.y, .w = right - bar.x - tw - 16 * u, .h = top }, .left, quiet, about(a, rows));
    a.g.shape(.{ .x = box.x + 1, .y = box.y + top - 1, .w = box.w - 2, .h = 1 }, 0, f.border);
    if (rows.len == 0) {
        _ = a.g.text(a, .ui, size, .{ .x = bar.x, .y = box.y + top, .w = box.w - 28 * u, .h = 54 * u }, .left, quiet, if (a.set.lsp) "None is needed for the open files" else "Turned off in the settings");
        return;
    }

    // Narrow windows do without the languages and the number of files.
    const wide = w > 560 * u;
    const parts: [6]f32 = if (wide) .{ 0.27, 0.16, 0.13, 0.10, 0.14, 0.20 } else .{ 0.42, 0, 0.2, 0, 0.15, 0.23 };
    var cells: [6]Rect = undefined;
    var x = box.x;
    for (parts, &cells, 0..) |part, *c, i| {
        c.* = .{ .x = x + 14 * u, .y = box.y + top, .w = part * w - @as(f32, if (i == 1) 8 else 28) * u, .h = names };
        x += part * w;
    }
    for ([_][]const u8{ "Server", "Language", "Memory", "Files", "Problems" }, cells[0..5], 0..) |s, c, i|
        _ = a.g.text(a, .ui, small, c, if (i == 2 or i == 3) .right else .left, faint, s);

    const picked = if (st.menu_at) |at| @min(at, rows.len - 1) else 0;
    const first = (picked + 1) -| shown;
    for (rows[first..][0..shown], 0..) |r, line| {
        const y = box.y + top + names + row * @as(f32, @floatFromInt(line));
        for (&cells) |*c| {
            c.y = y;
            c.h = row;
        }
        const q: Rect = .{ .x = box.x + 1, .y = y, .w = box.w - 2, .h = row };
        if (r.server != null and st.menu_at == r.server) {
            const round: f32 = if (line + 1 == shown) 8 * u else 0;
            a.g.corners(.{ .x = q.x, .y = q.y, .w = q.w, .h = q.h - 1 }, .{ 0, 0, round, round }, f.pop.mix(f.fg, 0.07));
        }
        a.g.shape(.{ .x = q.x, .y = y, .w = q.w, .h = 1 }, 0, f.pop.mix(f.fg, 0.08));
        if (r.server) |i| a.g.hit(q, .{ .intel = .{ .server = i } });
        a.g.shape(.{ .x = cells[0].x, .y = @round(y + row / 2 - 4 * u), .w = 8 * u, .h = 8 * u }, 4 * u, r.dot);
        const nx = cells[0].x + 18 * u;
        const end = cells[0].right() + 14 * u;
        const nw = a.g.text(a, .ui, size, .{ .x = nx, .y = y, .w = end - nx, .h = row }, .left, if (r.server == null) quiet else f.fg, r.name);
        if (end - nx - nw > 30 * u) _ = a.g.text(a, .ui, small, .{ .x = nx + nw + 10 * u, .y = y, .w = end - nx - nw - 10 * u, .h = row }, .left, if (std.meta.eql(r.dot, f.faint)) quiet else r.dot, r.note);
        _ = a.g.text(a, .ui, small, cells[1], .left, quiet, r.langs);
        if (r.bytes > 0) _ = a.g.text(a, .ui, small, cells[2], .right, f.fg, megabytes(a, r.bytes));
        if (wide and r.files > 0) _ = a.g.text(a, .ui, small, cells[3], .right, f.fg, a.print("{d}", .{r.files}));
        var px = cells[4].x;
        for (r.bad, [_]gui.Sym{ .failure, .warning }, [_]Color{ f.failure, f.warn }) |n, icon, color| if (n > 0) {
            a.g.sym(a, icon, .{ .x = px, .y = y, .w = 14 * u, .h = row }, 14 * u, color);
            px += 19 * u;
            px += 10 * u + a.g.text(a, .ui, small, .{ .x = px, .y = y, .w = @max(cells[5].x - px, 0), .h = row }, .left, quiet, a.print("{d}", .{n}));
        };
        const i = r.server orelse {
            _ = a.g.text(a, .ui, small, cells[5], .right, faint, "Not installed");
            continue;
        };
        const off = list[i].state == .stopped or list[i].state == .failed;
        var bx = box.right() - 8 * u;
        for ([_]Act{ .{ .stop = i }, .{ .restart = i }, .{ .log = i } }, [_]gui.Sym{ .power, if (off) .play else .restart, .file_text }) |act, icon| {
            if (act == .stop and off) continue;
            bx -= 30 * u;
            const b: Rect = .{ .x = bx, .y = @round(y + (row - 28 * u) / 2), .w = 30 * u, .h = 28 * u };
            bx -= 2 * u;
            const over = a.hovered(.{ .intel = act });
            if (over) a.g.shape(b, 6 * u, f.pop.mix(f.fg, 0.13));
            a.g.sym(a, icon, b, 16 * u, if (over and act == .stop) f.failure else if (over) f.fg else quiet);
            a.g.hit(b, .{ .intel = act });
        }
    }
}
/// Beside the title: what the button under the mouse is for, which version
/// the server under it has, or all of them together.
fn about(a: *App, rows: []const Row) []const u8 {
    const list = a.intel.client.servers.items;
    if (a.hover) |x| if (x == .intel) switch (x.intel) {
        .log => |i| if (i < list.len) return a.print("Open the log of {s}  (L)", .{list[i].name()}),
        .restart => |i| if (i < list.len) return a.print("{s} {s}  (R)", .{ if (list[i].state == .stopped or list[i].state == .failed) "Start" else "Restart", list[i].name() }),
        .stop => |i| if (i < list.len) return a.print("Stop {s}  (S)", .{list[i].name()}),
        .settings => return "Settings",
        .server => |i| if (i < list.len and list[i].version.len > 0) return a.print("{s} {s}", .{ list[i].name(), std.mem.sliceTo(list[i].version, ' ') }),
        else => {},
    };
    if (list.len == 0) return "";
    var bytes: usize = 0;
    for (rows) |r| bytes += r.bytes;
    return a.print("{s}, {s}", .{ plural(a, list.len, "server"), megabytes(a, bytes) });
}
fn megabytes(a: *App, n: usize) []const u8 {
    return a.print("{d:.0} MB", .{@as(f64, @floatFromInt(n)) / 1e6});
}
