//! After a name is changed by hand, its other places show the new one too. Tab
//! changes the next of them and goes on, or goes there first if it is out of sight. See `text/renames.zig` for how the places are found.
const std = @import("std");
const splice = @import("splice.zig");
const term = @import("../screen/term.zig");
const ui = @import("ui.zig");
const App = ui.App;
const Doc = @import("../text/doc.zig").Doc;
const renames = @import("../text/renames.zig");
const cellOf = @import("../lsp/popups.zig").cellOf;
const key = term.key;

pub const State = struct {
    names: renames.Renames = .{},
    /// The place to change next.
    aim: ?usize = null,
    /// It was suggested on screen, so its keys may be taken.
    shown: bool = false,
    /// When the last place was changed, and the text then. Tabs that come
    /// right after were meant for one more place, not for spaces.
    ended: struct { at: i64 = 0, uid: usize = 0, version: u64 = 0 } = .{},

    /// Milliseconds until a suggestion is due.
    pub fn patience(s: *const State, now: i64) i32 {
        const c = s.names.chase orelse return 1000;
        const left = c.changed + renames.pause - now;
        return if (left <= 0) 1000 else @intCast(@min(left, 1000));
    }
};

pub fn tick(a: *App) !bool {
    const s = &a.follow;
    const was = s.aim;
    if (!a.set.rename_jumps) {
        s.names.clear();
        s.aim = null;
        return was != null;
    }
    const d = a.doc() orelse {
        s.names.clear();
        s.aim = null;
        return was != null;
    };
    const same = &a.intel.same;
    const found: []const [2]usize = if (same.around(d, d.main().lo())) same.list.items else &.{};
    const changed = try s.names.sync(a.gpa, d, a.p.slot, found, a.t.now());
    s.aim = s.names.target(a.gpa, d, a.t.now());
    // Suggestions for a name that is being made up only keep Tab away.
    if (s.aim != null and was == null and s.names.declares()) if (a.intel.comp) |c| if (c.row == 0) a.intel.closeComp(a.gpa);
    return changed or !std.meta.eql(was, s.aim);
}

/// Whether the cursor is on the line that was edited or the one to change.
fn near(a: *App, d: *Doc, aim: usize) bool {
    const row = d.buf.lineOf(d.main().head);
    return row == d.buf.lineOf(aim) or row == d.buf.lineOf(a.follow.names.chase.?.lo);
}

fn go(a: *App, d: *Doc, to: usize) void {
    const seen = cellOf(a, d, to) != null;
    d.select(.at(to));
    d.reveal = if (seen) .yes else .center;
}

pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    const s = &a.follow;
    const d = a.doc() orelse return false;
    if (code == key.tab and !mods.ctrl and !mods.alt and s.ended.uid == d.uid and s.ended.version == d.version and a.t.now() - s.ended.at < 500) {
        s.ended.at = a.t.now();
        return true;
    }
    if (!s.shown) return false;
    const aim = s.aim orelse return false;
    if (s.names.version != d.version or s.names.uid != d.uid) return false;
    if (code == key.escape and mods.none()) {
        s.names.stop();
        s.aim = null;
        return true;
    }
    const skip = code == key.tab and mods.shift and !mods.ctrl and !mods.alt;
    var yes = code == key.tab and mods.none();
    for (a.keysOf(.zeta_accept)) |b| if (b.code == code and b.mods == mods) {
        yes = true;
    };
    if (!yes and !skip) return false;
    // What can be seen is changed right away.
    if (yes and cellOf(a, d, aim) == null) {
        go(a, d, aim);
        return true;
    }
    if (yes) try s.names.accept(d, aim) else s.names.drop(aim);
    a.intel.closeComp(a.gpa);
    s.aim = s.names.target(a.gpa, d, a.t.now());
    if (s.aim) |next| go(a, d, next) else {
        s.ended = .{ .at = a.t.now(), .uid = d.uid, .version = d.version };
        a.say(false, "No more places of {s}", .{a.print("{s}", .{s.names.chase.?.old.text()})});
    }
    return true;
}

pub fn draw(a: *App, d: *Doc, box: ui.Box) void {
    const s = &a.follow;
    const aim = s.aim orelse return;
    if (a.passive or a.focus != .code or s.names.uid != d.uid or s.names.version != d.version or
        a.intel.menu or a.intel.fixes != null or !near(a, d, aim)) return;
    const cursor = a.cursor orelse return;
    const c = &s.names.chase.?;
    // All the places at once, so that it is clear what Tab is going to do.
    const seen = splice.onScreen(a, d);
    var list: std.ArrayList(splice.Change) = .empty;
    for (s.names.places.items) |p| {
        if (p < seen[0] or p > seen[1] or !s.names.holds(d, p)) continue;
        list.append(a.frame.allocator(), .{ .lo = p, .hi = p + c.old.len, .text = c.new.text(), .next = p == aim }) catch return;
    }
    const tab = if (a.intel.comp == null) "Tab" else a.keyName(.zeta_accept);
    const at = if (seen[0] <= aim and aim <= seen[1]) cellOf(a, d, aim) else null;
    _ = splice.draw(a, d, box, list.items);
    if (at) |x|
        splice.label(a, box, x[1], a.print(" {s} rename · Shift+Tab skip · {d} left ", .{ tab, s.names.places.items.len }))
    else
        splice.label(a, box, cursor[1], a.print(" {s} → line {d} · {d} left ", .{ tab, d.buf.lineOf(aim) + 1, s.names.places.items.len }));
    s.shown = true;
}
