//! What a view shows without a file: how the project is doing and the way
//! back into it, or only a cursor when there is nothing to tell yet. Typing
//! looks for a file.
const std = @import("std");
const Io = std.Io;
const term = @import("../screen/term.zig");
const files = @import("../project/files.zig");
const git = @import("../git/git.zig");
const changes = @import("../git/changes.zig");
const projects = @import("../project/projects.zig");
const picker = @import("picker.zig");
const key = term.key;

const App = @import("ui.zig").App;
const Box = @import("ui.zig").Box;
const Cmd = @import("ui.zig").Cmd;

/// How many files each of the two lists shows.
const most = 5;
const bars = git.Story.bars;

pub const State = struct {
    /// It is on the screen, so what it tells is kept up to date.
    shown: bool = false,
    /// Goes up each time it appears.
    turn: u64 = 0,
    /// The chosen row, first of the one list and then of the other.
    at: usize = 0,
    recent: []const projects.File = &.{},
    arena: ?std.heap.ArenaAllocator = null,
    /// Where one was in files that are closed now.
    lines: std.StringHashMapUnmanaged(usize) = .empty,
    /// The big letters wait for the fonts, and nothing else does.
    wants_fonts: bool = false,
    empty: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        if (s.arena) |*x| x.deinit();
        var it = s.lines.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        s.lines.deinit(gpa);
    }
};

/// Remember the place in a file that is being closed.
pub fn left(a: *App, path: []const u8, line: usize) void {
    const e = a.home.lines.getOrPut(a.gpa, path) catch return;
    if (!e.found_existing) e.key_ptr.* = a.gpa.dupe(u8, path) catch {
        a.home.lines.removeByPtr(e.key_ptr);
        return;
    };
    e.value_ptr.* = line;
}

/// The files of this project that were looked at last, newest first.
pub fn recent(a: *App, al: std.mem.Allocator, limit: usize) ![]projects.File {
    var out: std.ArrayList(projects.File) = .empty;
    for (a.pick.history.items) |p| {
        if (out.items.len == limit) break;
        if (files.relative(a.root, p) == null) continue;
        _ = Io.Dir.cwd().statFile(a.io, p, .{}) catch continue;
        const line = for (a.docs.items) |d| {
            if (d.path != null and std.mem.eql(u8, d.path.?, p)) break if (d.asleep) d.wake_line else d.buf.lineOf(d.main().head);
        } else a.home.lines.get(p) orelse 0;
        try out.append(al, .{ .path = try al.dupe(u8, p), .line = line });
    }
    return out.items;
}

/// Take in what was remembered about this project.
pub fn known(a: *App, list: []const projects.File) !void {
    a.home.shown = false;
    for (list) |f| {
        for (a.pick.history.items) |p| {
            if (std.mem.eql(u8, p, f.path)) break;
        } else {
            const own = try a.gpa.dupe(u8, f.path);
            errdefer a.gpa.free(own);
            try a.pick.history.append(a.gpa, own);
            left(a, f.path, f.line);
        }
    }
}

fn appear(a: *App) void {
    const s = &a.home;
    s.shown = true;
    s.turn += 1;
    s.at = 0;
    if (s.arena == null) s.arena = .init(a.gpa);
    _ = s.arena.?.reset(.retain_capacity);
    s.recent = recent(a, s.arena.?.allocator(), most) catch &.{};
}

/// True when the screen may differ.
pub fn tick(a: *App) bool {
    if (!a.home.shown or !a.home.wants_fonts) return false;
    a.home.wants_fonts = false;
    return a.g.ready(a);
}

/// Whether the big cursor is there to blink.
pub fn blinks(a: *const App) bool {
    return a.home.shown and a.home.empty and a.focus == .code;
}

fn changed(a: *const App) usize {
    return if (a.set.git and a.git.state == .ready) @min(a.git.entries.len, most) else 0;
}

// ---- drawing ---------------------------------------------------------------

pub fn draw(a: *App, b: Box) void {
    if (!a.home.shown) appear(a);
    const r = &a.git;
    const story = a.set.git and r.state == .ready and r.commit != 0;
    const asking = a.set.git and (r.state == .unknown or r.state == .asking or (r.state == .ready and r.hash == 0));
    const n = a.home.recent.len;
    a.home.empty = n == 0 and changed(a) == 0 and !story;
    // For a moment nobody knows which of the two it is going to be.
    if (a.home.empty) return if (!asking) invite(a, b);

    const w = @min(b.w - 4, 92);
    if (w < 16) return;
    const big = a.t.graphics and b.h >= 18;
    const graph = story and b.h >= 20 and w >= bars and tall(a);
    const foot = b.h >= 14;
    const two = w >= 64 and n > 0 and changed(a) > 0;
    const rows: i32 = @intCast(if (two) @max(n, changed(a)) + @intFromBool(r.entries.len > most) else if (n > 0) n else changed(a) + @intFromBool(r.entries.len > most));
    const title: i32 = if (big) 3 else 1;
    const need = title + 2 + @as(i32, if (graph) 5 else 0) + (if (rows > 0) rows + 1 else 0) + @as(i32, if (foot) 2 else 0);
    const x = b.x + @divFloor(b.w - w, 2);
    var y = b.y + @max(@divFloor(b.h - need, 2), 0);

    const name = std.fs.path.basename(a.root);
    if (!big or !letters(a, name, .{ .x = x, .y = y, .w = w, .h = title }, .left)) _ = a.write(x, y + title - 1, w, .{ .fg = a.th.fg, .bold = true }, name);
    y += title;
    tell(a, x, y, w, story);
    y += 2;
    if (graph) {
        drawBars(a, .{ .x = x, .y = y, .w = w, .h = 3 });
        const s = &r.story;
        _ = a.put(x, y + 3, 20, a.th.faint, if (s.days) a.print("{d} days ago", .{bars - 1}) else "a year ago");
        const mid = if (s.days) "commits each day" else "commits each week";
        _ = a.put(x + @divFloor(w - term.width(mid), 2), y + 3, 20, a.th.faint, mid);
        _ = a.put(x + w - 3, y + 3, 3, a.th.faint, "now");
        y += 5;
    }
    const half = if (two) @divFloor(w - 6, 2) else w;
    const room = b.y + b.h - y - 1;
    if (rows > 0 and room > 0) {
        if (n > 0) listRecent(a, .{ .x = x, .y = y, .w = half, .h = room });
        if (two) listChanged(a, .{ .x = x + w - half, .y = y, .w = half, .h = room }) else if (n == 0) listChanged(a, .{ .x = x, .y = y, .w = w, .h = room });
        y += rows + 2;
    }
    if (foot and y < b.y + b.h) hints(a, x, y, w);
}

/// Without anything to go back to: a name, and a cursor that takes text.
fn invite(a: *App, b: Box) void {
    const big = a.t.graphics and b.h >= 12 and b.w >= 40;
    const h: i32 = if (big) 5 else 1;
    var y = b.y + @max(@divFloor(b.h - h - 5, 2), 0);
    const at: Box = .{ .x = b.x, .y = y, .w = b.w, .h = h };
    if (!big or !letters(a, "editz", at, .center)) _ = a.write(b.x + @divFloor(b.w - 5, 2), y + h - 1, 5, .{ .fg = a.th.fg, .bold = true }, "editz");
    y += h + 1;
    const s = "Type to find a file";
    if (y < b.y + b.h) _ = a.put(b.x + @max(@divFloor(b.w - term.width(s), 2), 0), y, b.w, a.th.dim, s);
    y += 2;
    if (y < b.y + b.h) hints(a, b.x + @max(@divFloor(b.w - hintWidth(a, b.w - 2), 2), 1), y, b.w - 2);
}

/// Text in the height of `b`. False when there are no fonts for it.
fn letters(a: *App, s: []const u8, b: Box, side: enum { left, center }) bool {
    if (a.g.state == .unread) {
        // They take a moment to find; the rest is shown before that.
        a.home.wants_fonts = true;
        return true;
    }
    if (!a.g.ready(a)) return false;
    const r = a.px(b);
    var size = @round(r.h * 0.82);
    const w = a.g.width(.ui, size, s);
    if (w > r.w * 0.9) size = @floor(size * r.w * 0.9 / w);
    if (size < a.t.ch * 0.7) return false;
    const c = a.g.textImage(a, .ui, size, a.th.fg, s) orelse return false;
    const cw: f32 = @floatFromInt(c.w);
    const x = if (side == .left) r.x else r.x + (r.w - cw) / 2;
    const y = r.y + (r.h - @as(f32, @floatFromInt(c.h))) / 2;
    a.layer(.under).pics.append(a.gpa, .{ .at = c, .x = @round(x), .y = @round(y), .clip = a.bounds }) catch {};
    if (side == .center) {
        const on = a.focus == .code and (!a.set.blink or @mod(@divFloor(a.t.now() - a.last_input, 530), 2) == 0);
        const thick = @max(@round(size / 26), 2);
        if (on) a.shape(.under, .{ .x = @round(x + cw + size * 0.08), .y = @round(r.y + r.h * 0.14), .w = thick, .h = @round(r.h * 0.72) }, @splat(0), a.th.cursor);
    }
    return true;
}

/// Branch and last commit, or where the project is.
fn tell(a: *App, x: i32, y: i32, w: i32, story: bool) void {
    const f = a.th;
    const r = &a.git;
    var at = x;
    const end = x + w;
    if (!a.set.git or r.state != .ready or r.branch.len == 0) {
        _ = a.put(x, y, w, f.faint, a.short(a.root));
        return;
    }
    at += a.put(at, y, end - at, f.faint, "on ");
    at += a.put(at, y, end - at, f.dim, r.branch);
    if (!story) {
        _ = a.put(at, y, end - at, f.faint, ", nothing committed yet");
        return;
    }
    if (r.story.subject.len == 0) return;
    var buf: [32]u8 = undefined;
    const now: i64 = @intCast(@divFloor(Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s));
    const ago = git.ago(&buf, r.story.time, now);
    at += a.put(at, y, end - at, f.faint, ", last commit ");
    // A long message gives way to the time, and a bit of one says nothing.
    const room = end - at - term.width(ago) - 2;
    if (room >= @min(term.width(r.story.subject), 12)) {
        at += a.put(at, y, room, f.dim, r.story.subject);
        at += a.put(at, y, end - at, f.faint, ", ");
    }
    _ = a.put(at, y, end - at, f.faint, a.print("{s}", .{ago}));
}

/// One or two bars say less than the line above them.
fn tall(a: *const App) bool {
    var n: usize = 0;
    for (a.git.story.counts) |c| n += @intFromBool(c > 0);
    return n > 2;
}

fn drawBars(a: *App, b: Box) void {
    const s = &a.git.story;
    const top: f32 = @floatFromInt(std.mem.max(u32, &s.counts));
    const quiet = a.th.bg.mix(a.th.accent, 0.38);
    if (!a.t.graphics) {
        const steps = [_][]const u8{ " ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" };
        for (s.counts, 0..) |c, i| {
            var left_: usize = if (c == 0) 0 else @max(@as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(c)) / top * @as(f32, @floatFromInt(b.h * 8))))), 1);
            var y = b.y + b.h - 1;
            const x = b.x + @divFloor(@as(i32, @intCast(i)) * b.w, bars);
            while (left_ > 0) : (y -= 1) {
                const part = @min(left_, 8);
                _ = a.put(x, y, 1, if (i + 4 >= bars) a.th.accent else quiet, steps[part]);
                left_ -= part;
            }
        }
        return;
    }
    const r = a.px(b);
    const step = r.w / bars;
    const wide = @round(step * 0.62);
    const base = @round(r.bottom()) - 1;
    a.shape(.under, .{ .x = r.x, .y = base, .w = r.w, .h = 1 }, @splat(0), a.th.border);
    for (s.counts, 0..) |c, i| if (c > 0) {
        const h = @max(@round(@as(f32, @floatFromInt(c)) / top * (r.h - 4)), 3);
        const x = @round(r.x + step * @as(f32, @floatFromInt(i)));
        a.shape(.under, .{ .x = x, .y = base - h, .w = wide, .h = h }, .{ 2, 2, 0, 0 }, if (i + 4 >= bars) a.th.accent else quiet);
    };
}

/// The background of a row, and where it takes the mouse.
fn back(a: *App, line: Box, i: usize) void {
    const at: Box = .{ .x = line.x - 1, .y = line.y, .w = line.w + 2, .h = 1 };
    const over = a.hovered(.{ .home = i });
    if (over or (i == a.home.at and a.focus == .code)) a.shape(.under, a.px(at), @splat(3 * a.u()), if (i == a.home.at) a.th.active else a.th.hover);
    a.hit(at, .{ .home = i });
}

fn listRecent(a: *App, b: Box) void {
    _ = a.put(b.x, b.y, b.w, a.th.faint, "Recent files");
    for (a.home.recent, 0..) |f, i| {
        const line: Box = .{ .x = b.x, .y = b.y + 1 + @as(i32, @intCast(i)), .w = b.w, .h = 1 };
        if (line.y >= b.y + b.h) break;
        back(a, line, i);
        const end = b.x + b.w;
        var x = b.x;
        _ = a.put(x, line.y, 1, a.th.faint, a.print("{d}", .{i + 1}));
        x += 3;
        const name = std.fs.path.basename(f.path);
        if (a.showIcons()) {
            a.icon(.under, x, line.y, name, null, false);
            x += 3;
        }
        x += a.put(x, line.y, end - x, changes.nameColor(a, f.path, false) orelse a.th.tree.name, name);
        const rel = files.relative(a.root, f.path) orelse continue;
        if (std.fs.path.dirname(rel)) |dir| if (end - x > 6) {
            _ = a.put(x + 2, line.y, end - x - 2, a.th.faint, dir);
        };
    }
}

fn listChanged(a: *App, b: Box) void {
    _ = a.put(b.x, b.y, b.w, a.th.faint, "Not committed yet");
    const list = a.git.entries;
    const n = changed(a);
    var y = b.y + 1;
    for (list[0..n], 0..) |e, i| {
        if (y >= b.y + b.h) return;
        back(a, .{ .x = b.x, .y = y, .w = b.w, .h = 1 }, a.home.recent.len + i);
        var end = b.x + b.w;
        if (a.git.sizes.get(e.path)) |s| {
            if (s[1] > 0) {
                const gone = a.print("-{d}", .{s[1]});
                end -= term.width(gone);
                _ = a.put(end, y, 12, a.th.tree.deleted, gone);
                end -= 1;
            }
            if (s[0] > 0) {
                const new = a.print("+{d}", .{s[0]});
                end -= term.width(new);
                _ = a.put(end, y, 12, a.th.tree.created, new);
            }
            if (s[0] + s[1] == 0 and e.mark == .renamed) {
                end -= 5;
                _ = a.put(end, y, 5, a.th.faint, "moved");
            }
        } else if (e.mark == .untracked) {
            end -= 3;
            _ = a.put(end, y, 3, a.th.faint, "new");
        }
        // The end of a path says more than its start.
        const room = end - b.x - 2;
        var s = e.path;
        while (term.width(s) > room and s.len > 0) {
            s = s[(std.mem.findScalar(u8, s[1..], '/') orelse break) + 1 ..];
        }
        _ = a.put(b.x, y, room, changes.treeColor(a, a.git.marks.get(e.path) orelse e.mark) orelse a.th.tree.name, if (s.len == e.path.len) s else a.print("…{s}", .{s}));
        y += 1;
    }
    if (list.len <= n or y >= b.y + b.h) return;
    const more = a.print("and {d} more", .{list.len - n});
    const at: Box = .{ .x = b.x, .y = y, .w = term.width(more), .h = 1 };
    _ = a.put(at.x, y, at.w, if (a.hovered(.{ .cmd = .git_panel })) a.th.fg else a.th.faint, more);
    a.hit(at, .{ .cmd = .git_panel });
}

const Hint = struct { []const u8, Cmd };
const offered = [_]Hint{ .{ "Open file", .open }, .{ "Search", .grep }, .{ "Projects", .projects }, .{ "Commands", .commands } };
const gap = 4;

fn hintWidth(a: *App, w: i32) i32 {
    var n: i32 = 0;
    for (offered) |o| {
        const one = term.width(o[0]) + 1 + term.width(a.keyName(o[1]));
        if (n + one > w) break;
        n += one + gap;
    }
    return @max(n - gap, 0);
}

fn hints(a: *App, x0: i32, y: i32, w: i32) void {
    const end = x0 + hintWidth(a, w);
    var x = x0;
    for (offered) |o| {
        if (x >= end) break;
        const k = a.keyName(o[1]);
        const at: Box = .{ .x = x, .y = y, .w = term.width(o[0]) + 1 + term.width(k), .h = 1 };
        const over = a.hovered(.{ .cmd = o[1] });
        _ = a.put(x, y, at.w, if (over) a.th.fg else a.th.faint, o[0]);
        _ = a.put(x + term.width(o[0]) + 1, y, at.w, a.th.fg, k);
        a.hit(at, .{ .cmd = o[1] });
        x += at.w + gap;
    }
}

// ---- keys and mouse --------------------------------------------------------

/// Go to what a row stands for.
pub fn choose(a: *App, i: usize) !void {
    const n = a.home.recent.len;
    if (i >= n) return if (i - n < changed(a)) changes.open(a, i - n);
    const f = a.home.recent[i];
    // Opening it changes the list.
    try a.openAt(try a.frame.allocator().dupe(u8, f.path), if (f.line > 0) f.line + 1 else 0);
}

pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    if (!mods.none() or !a.home.shown) return false;
    const s = &a.home;
    const n = s.recent.len;
    const all = n + changed(a);
    if (all == 0) return false;
    s.at = @min(s.at, all - 1);
    switch (code) {
        key.up => s.at = if (s.at == 0 or s.at == n) s.at else s.at - 1,
        key.down => s.at = if (s.at + 1 == n or s.at + 1 == all) s.at else s.at + 1,
        key.left => if (s.at >= n and n > 0) {
            s.at = @min(s.at - n, n - 1);
        },
        key.right => if (s.at < n and all > n) {
            s.at = @min(n + s.at, all - 1);
        },
        key.enter => try choose(a, s.at),
        else => return false,
    }
    return true;
}

/// A number opens a recent file; anything else is the start of a name.
pub fn typed(a: *App, s: []const u8) !void {
    if (!a.home.shown or s.len == 0 or s[0] <= ' ') return;
    if (s.len == 1 and s[0] >= '1' and s[0] <= '9' and s[0] - '1' < a.home.recent.len) return choose(a, s[0] - '1');
    const own = try a.frame.allocator().dupe(u8, s);
    try a.openPicker(.files);
    try a.pick_in.insert(a.gpa, own);
    try picker.query(a);
}
