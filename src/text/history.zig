//! Undo and redo.
const std = @import("std");
const text = @import("text.zig");
const rows = @import("rows.zig");
const Buffer = text.Buffer;

const Doc = @import("doc.zig").Doc;
const Edit = @import("doc.zig").Edit;
const Group = @import("doc.zig").Group;
const Sel = @import("doc.zig").Sel;
const State = @import("doc.zig").State;

pub fn snapshot(d: *Doc, first: usize) !State {
    return .{ .sels = try d.gpa.dupe(Sel, d.sels.items), .root = Buffer.retain(d.buf.root), .primary = d.primary, .id = d.id, .first = first };
}
pub fn drop(d: *Doc, s: State) void {
    d.buf.release(s.root);
    d.gpa.free(s.sels);
}
pub fn clearHistory(d: *Doc, list: *std.ArrayList(State)) void {
    for (list.items) |s| d.drop(s);
    list.clearRetainingCapacity();
}

pub fn begin(d: *Doc, group: Group, first: usize) !void {
    if (group == .none or group != d.group or d.undos.items.len == 0) {
        const s = try d.snapshot(first);
        errdefer d.drop(s);
        try d.undos.append(d.gpa, s);
        if (d.undos.items.len > 10_000) d.drop(d.undos.orderedRemove(0));
        // Replacing a million words makes a new tree of pieces each time.
        while (d.buf.live > text.most_nodes and d.undos.items.len > 1) d.drop(d.undos.orderedRemove(0));
    }
    const last = &d.undos.items[d.undos.items.len - 1];
    last.first = @min(last.first, first);
    d.clearHistory(&d.redos);
    d.group = group;
    d.last_id += 1;
    d.id = d.last_id;
}

pub fn swapState(d: *Doc, from: *std.ArrayList(State), to: *std.ArrayList(State)) !bool {
    if (from.items.len == 0) return false;
    const s = from.items[from.items.len - 1];
    const cur = try d.snapshot(s.first);
    errdefer d.drop(cur);
    try to.append(d.gpa, cur);
    from.items.len -= 1;
    const old = try d.tail(s.first);
    defer if (old) |o| d.gpa.free(o);
    d.buf.release(d.buf.root);
    d.buf.root = s.root;
    d.refold(s.first, old);
    d.sels.clearRetainingCapacity();
    try d.sels.appendSlice(d.gpa, s.sels);
    d.gpa.free(s.sels);
    d.primary = s.primary;
    d.id = s.id;
    d.group = .none;
    // These cannot be followed back in time.
    d.stops.clearRetainingCapacity();
    d.hints.clearRetainingCapacity();
    for (d.diags.items) |*x| {
        x.lo = @min(x.lo, d.buf.len());
        x.hi = @min(x.hi, d.buf.len());
    }
    d.changedFrom(s.first);
    d.reveal = .yes;
    return true;
}
/// The text from `first` on, if folds need to be moved.
pub fn tail(d: *const Doc, first: usize) !?[]u8 {
    const n = d.buf.len() -| first;
    if (d.folds.items.len == 0 and d.seats.items.len == 0 or n > 8 << 20) return null;
    const out = try d.gpa.alloc(u8, n);
    _ = d.buf.read(first, out);
    return out;
}
/// Move the folds as if the change from `old` had been typed.
pub fn refold(d: *Doc, first: usize, old: ?[]const u8) void {
    if (d.folds.items.len == 0 and d.seats.items.len == 0) return;
    const was = old orelse return d.unfoldAll();
    const len = d.buf.len() -| first;
    var tmp: [4096]u8 = undefined;
    var same: usize = 0;
    const most = @min(was.len, len);
    outer: while (same < most) {
        const n = @min(tmp.len, most - same);
        const s = d.buf.read(first + len - same - n, tmp[0..n]);
        for (0..n) |i| if (s[n - 1 - i] != was[was.len - 1 - same - i]) {
            same += i;
            break :outer;
        };
        same += n;
    }
    const now = d.gpa.alloc(u8, len - same) catch return d.unfoldAll();
    defer d.gpa.free(now);
    const e = [_]Edit{.{ .lo = first, .hi = first + was.len - same, .text = now }};
    rows.follow(&d.folds, &e);
    d.followSeats(&e);
}
pub fn unfoldAll(d: *Doc) void {
    d.folds.clearRetainingCapacity();
    for (d.seats.items) |*x| x.folds.clearRetainingCapacity();
}
pub fn undo(d: *Doc) !bool {
    return d.swapState(&d.undos, &d.redos);
}
pub fn redo(d: *Doc) !bool {
    return d.swapState(&d.redos, &d.undos);
}
