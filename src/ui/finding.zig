//! Finding and replacing in the current file.
const std = @import("std");
const doc_mod = @import("../text/doc.zig");
const Doc = doc_mod.Doc;
const search = @import("search.zig");
const view = @import("../preview/view.zig");

const App = @import("ui.zig").App;

pub fn research(a: *App, go: bool) !void {
    if (view.front(a)) |d| {
        a.finder.within = null;
        a.finder.phase = .done;
        a.want = .none;
        try a.finder.aim(a.find_in.buf.items);
        return view.seek(a, d, if (go) .here else .none);
    }
    if (search.book(a)) |n| {
        a.finder.within = null;
        a.finder.phase = .done;
        a.want = .none;
        try a.finder.aim(a.find_in.buf.items);
        if (!go) return search.look(a, n);
        return search.step(a, n, .here);
    }
    const d = a.doc() orelse return;
    if (a.finder.doc != d) a.finder.within = null;
    try a.finder.start(d, a.find_in.buf.items, @min(if (go) a.drag_from.lo() else d.main().lo(), d.buf.len()));
    a.want = if (go and a.finder.q.usable()) .first else .none;
}

/// Carry out a waiting jump if the scan has found its answer.
pub fn settle(a: *App) void {
    const d = a.doc() orelse return;
    if (a.want == .none or !a.finder.fresh(d)) return;
    const s = d.main();
    const r = switch (a.want) {
        .none => return,
        .first => a.finder.next(a.finder.origin),
        .next => a.finder.next(if (s.empty()) s.head else s.lo() + 1),
        .prev => a.finder.prev(s.lo()),
    };
    switch (r) {
        .wait => return,
        .none => {},
        .at => |m| {
            d.select(.{ .anchor = m.at, .head = m.at + m.size });
            d.reveal = .center;
        },
    }
    a.want = .none;
}

pub fn step(a: *App, back: bool) !void {
    if (a.find_in.buf.items.len == 0) return a.openFind(false);
    if (view.front(a)) |d| {
        a.p.find_open = true;
        try a.finder.aim(a.find_in.buf.items);
        return view.seek(a, d, if (back) .back else .next);
    }
    if (search.book(a)) |n| {
        try a.finder.aim(a.find_in.buf.items);
        return search.step(a, n, if (back) .back else .next);
    }
    const d = a.doc() orelse return;
    if (!a.finder.fresh(d) or !std.mem.eql(u8, a.finder.q.needle.items, a.find_in.buf.items)) try a.research(false);
    a.want = if (back) .prev else .next;
    a.settle();
}

pub fn openFind(a: *App, replacing: bool) !void {
    if (view.front(a) != null) {
        a.p.find_open = true;
        a.p.replacing = false;
        a.focus = .find;
        if (view.chosen(&a.p.page)) |s| try a.find_in.set(a.gpa, s) else a.find_in.all = a.find_in.buf.items.len > 0;
        return a.research(false);
    }
    const d = a.doc() orelse return;
    if (!search.possible(a)) return;
    if (!a.p.find_open) a.finder.within = null;
    a.p.find_open = true;
    a.p.replacing = replacing;
    a.focus = .find;
    const s = if (d.view == .notebook) doc_mod.Sel.at(0) else d.main();
    a.drag_from = s;
    if (!s.empty() and s.hi() - s.lo() < 200 and d.buf.lineOf(s.lo()) == d.buf.lineOf(s.hi())) {
        var tmp: [200]u8 = undefined;
        try a.find_in.set(a.gpa, d.buf.read(s.lo(), tmp[0 .. s.hi() - s.lo()]));
    } else a.find_in.all = a.find_in.buf.items.len > 0;
    try a.research(false);
}

/// Why this text cannot be changed, if so.
fn locked(d: *const Doc) ?[]const u8 {
    if (d.binary) return "Binary files are read-only here";
    if (d.image != null) return "This is a picture";
    if (d.view != .text and d.view != .table) return "Show the text first; this view is read-only";
    return null;
}

pub fn replaceOne(a: *App) !void {
    const d = a.doc() orelse return;
    if (search.book(a) == null) if (locked(d)) |why| return a.say(true, "{s}", .{why});
    return search.replaceOne(a);
}
pub fn replaceAll(a: *App) !void {
    const d = a.doc() orelse return;
    if (search.book(a) == null) if (locked(d)) |why| return a.say(true, "{s}", .{why});
    return search.replaceAll(a);
}
