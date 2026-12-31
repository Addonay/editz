//! Views side by side. Each has its own tabs, and its own cursor and place in
//! every file it shows. They sit in a tree of rows and columns.
const std = @import("std");
const ui = @import("ui.zig");
const canvas = @import("../screen/canvas.zig");
const term = @import("../screen/term.zig");
const pages = @import("../preview/page.zig");
const doc_mod = @import("../text/doc.zig");
const Doc = doc_mod.Doc;
const moving = @import("../project/moving.zig");
const App = ui.App;
const Box = ui.Box;
const Rect = canvas.Rect;
const Allocator = std.mem.Allocator;

pub const Side = enum { left, right, up, down };

pub const Pane = struct {
    /// Small and unique; tells apart what each has on the screen.
    slot: u32,
    tabs: std.ArrayList(*Doc) = .empty,
    front: usize = 0,
    /// A file that is only being looked at; the next one takes its tab.
    glance: ?*Doc = null,
    /// When it was last in use; larger is later.
    turn: u64 = 0,
    up: ?*Axis = null,
    box: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    grid: ui.Grid,
    /// Where code is on screen, and the size of its cells.
    text: ui.Metrics = .{},
    code: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    gutter: i32 = 0,
    /// Where the view ends, in pixels; its last whole line can end before that.
    floor: f32 = 0,
    /// How much of the first row of code is out of view, in pixels.
    slip: f32 = 0,
    /// What is in the first row; `slip` means nothing for another one.
    slipped: struct { doc: usize = 0, top: usize = 0, skip: usize = 0 } = .{},
    /// The same sideways, for the first column, and which one that is.
    slip_x: f32 = 0,
    slipped_x: struct { doc: usize = 0, left: usize = 0 } = .{},
    /// How many columns of text there is room for.
    wide: usize = 0,
    /// Rows that are drawn though they are not all in view.
    extra: i32 = 0,
    /// Where the view shows code.
    seen: Rect = canvas.everywhere,
    tab_left: i32 = 0,
    map: ?Rect = null,
    map_first: usize = 0,
    map_pitch: f32 = 3,
    map_hash: u64 = 0,
    map_shown: bool = false,
    map_late: bool = false,
    picture: ?*const Doc = null,
    picture_now: ?*const Doc = null,
    picture_box: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    marks: @import("marks.zig").State = .{},
    page: pages.State,
    find_open: bool = false,
    replacing: bool = false,

    pub fn file(p: *const Pane) ?*Doc {
        return if (p.tabs.items.len == 0) null else p.tabs.items[@min(p.front, p.tabs.items.len - 1)];
    }
    pub fn indexOf(p: *const Pane, d: *const Doc) ?usize {
        for (p.tabs.items, 0..) |x, i| if (x == d) return i;
        return null;
    }
};

pub const Node = union(enum) { pane: *Pane, axis: *Axis };
/// Panes in a row, or above each other.
pub const Axis = struct {
    id: u32,
    across: bool,
    up: ?*Axis = null,
    parts: std.ArrayList(Node) = .empty,
    /// How much of the room each part gets.
    flex: std.ArrayList(f32) = .empty,
    box: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
};

pub fn create(gpa: Allocator, slot: u32) !*Pane {
    const p = try gpa.create(Pane);
    p.* = .{ .slot = slot, .grid = .{ .paint = .{ .gpa = gpa } }, .page = .{ .arena = .init(gpa), .hits_arena = .init(gpa) } };
    return p;
}
pub fn destroy(gpa: Allocator, p: *Pane) void {
    p.tabs.deinit(gpa);
    p.grid.cells.deinit(gpa);
    p.grid.strips.deinit(gpa);
    p.grid.shown.deinit(gpa);
    p.grid.paint.deinit();
    p.page.deinit();
    p.marks.deinit(gpa);
    gpa.destroy(p);
}
pub fn destroyTree(gpa: Allocator, n: Node) void {
    switch (n) {
        .pane => |p| destroy(gpa, p),
        .axis => |x| {
            for (x.parts.items) |c| destroyTree(gpa, c);
            freeAxis(gpa, x);
        },
    }
}
fn freeAxis(gpa: Allocator, x: *Axis) void {
    x.parts.deinit(gpa);
    x.flex.deinit(gpa);
    gpa.destroy(x);
}

/// Panes of terminals have numbers from here on. They are in a tree of their
/// own, which works the same.
pub const shells = 1000;
const Tree = struct { top: *Node, views: *std.ArrayList(*Pane) };
fn treeOf(a: *App, slot: u32) Tree {
    return if (slot >= shells) .{ .top = &a.shell.top.?, .views = &a.shell.views } else .{ .top = &a.top, .views = &a.views };
}
fn slotIn(n: Node) u32 {
    return switch (n) {
        .pane => |p| p.slot,
        .axis => |x| slotIn(x.parts.items[0]),
    };
}

/// List the panes again, after a change.
fn relist(t: Tree) void {
    t.views.clearRetainingCapacity();
    collect(t.top.*, t.views);
}
/// There is always room: it is made before a pane is.
fn collect(n: Node, out: *std.ArrayList(*Pane)) void {
    switch (n) {
        .pane => |p| out.appendAssumeCapacity(p),
        .axis => |x| for (x.parts.items) |c| collect(c, out),
    }
}
/// The one under the mouse.
pub fn under(a: *const App) ?*Pane {
    for (a.views.items) |p| if (a.px(p.box).contains(a.mouse.x, a.mouse.y)) return p;
    return null;
}
/// Take out those without a file, but one.
pub fn sweep(a: *App) void {
    var i = a.views.items.len;
    while (i > 0) {
        i -= 1;
        if (i < a.views.items.len and a.views.items[i].tabs.items.len == 0) remove(a, a.views.items[i]);
    }
}
pub fn many(a: *const App) bool {
    return a.top == .axis;
}

fn setUp(n: Node, up: ?*Axis) void {
    switch (n) {
        .pane => |p| p.up = up,
        .axis => |x| x.up = up,
    }
}
fn same(x: Node, y: Node) bool {
    return switch (x) {
        .pane => |p| y == .pane and y.pane == p,
        .axis => |q| y == .axis and y.axis == q,
    };
}
fn placeIn(x: *const Axis, n: Node) usize {
    for (x.parts.items, 0..) |c, i| if (same(c, n)) return i;
    unreachable;
}
/// Put `new` where `old` was.
fn swap(a: *App, up: ?*Axis, old: Node, new: Node) void {
    if (up) |x| x.parts.items[placeIn(x, old)] = new else treeOf(a, slotIn(new)).top.* = new;
    setUp(new, up);
}

const most = 20;

/// A new pane beside another one; null when there are enough.
pub fn split(a: *App, at: *Pane, side: Side) !?*Pane {
    const t = treeOf(a, at.slot);
    var slot: u32 = if (at.slot >= shells) shells else 1;
    const list = t.views.items;
    if (list.len >= most) return null;
    try t.views.ensureUnusedCapacity(a.gpa, 1);
    while (for (list) |p| {
        if (p.slot == slot) break true;
    } else false) slot += 1;
    const across = side == .left or side == .right;
    const after = side == .right or side == .down;
    const p = try create(a.gpa, slot);
    errdefer destroy(a.gpa, p);
    const axis = if (at.up != null and at.up.?.across == across) at.up.? else blk: {
        const x = try a.gpa.create(Axis);
        a.last_axis += 1;
        x.* = .{ .id = a.last_axis, .across = across };
        errdefer freeAxis(a.gpa, x);
        try x.parts.append(a.gpa, .{ .pane = at });
        try x.flex.append(a.gpa, 1);
        swap(a, at.up, .{ .pane = at }, .{ .axis = x });
        at.up = x;
        break :blk x;
    };
    try axis.flex.append(a.gpa, 1);
    try axis.parts.insert(a.gpa, placeIn(axis, .{ .pane = at }) + @intFromBool(after), .{ .pane = p });
    p.up = axis;
    // Everything in the row is the same size again.
    @memset(axis.flex.items, 1);
    relist(t);
    return p;
}

/// Take an empty pane out. The last one stays.
pub fn remove(a: *App, p: *Pane) void {
    const x = p.up orelse return;
    const t = treeOf(a, p.slot);
    // What it has on the screen goes with the next frame.
    var it = p.grid.strips.valueIterator();
    while (it.next()) |s| a.dead.append(a.gpa, s.id) catch {};
    if (p.map_shown) a.dead.append(a.gpa, ui.map_image + p.slot) catch {};
    if (p.picture != null) a.dead.append(a.gpa, ui.picture_image + p.slot) catch {};
    for (a.docs.items) |d| d.unseat(p.slot);
    const i = placeIn(x, .{ .pane = p });
    _ = x.parts.orderedRemove(i);
    _ = x.flex.orderedRemove(i);
    @memset(x.flex.items, 1);
    if (a.p == p) {
        // The one that was used last takes over.
        var next: ?*Pane = null;
        for (a.views.items) |q| if (q != p and (next == null or q.turn > next.?.turn)) {
            next = q;
        };
        a.p = next.?;
    }
    if (a.hover_in == p) {
        a.hover_in = null;
        a.hover = null;
    }
    destroy(a.gpa, p);
    defer relist(t);
    if (x.parts.items.len > 1) return;
    const only = x.parts.items[0];
    const up = x.up;
    swap(a, up, .{ .axis = x }, only);
    freeAxis(a.gpa, x);
    // A row in a row is one row.
    if (only == .axis and up != null and up.?.across == only.axis.across) {
        const q = only.axis;
        const at = placeIn(up.?, only);
        for (q.parts.items, 0..) |c, k| {
            setUp(c, up);
            if (k == 0) up.?.parts.items[at] = c else {
                up.?.parts.insert(a.gpa, at + k, c) catch return;
                up.?.flex.insert(a.gpa, at + k, 1) catch return;
            }
        }
        @memset(up.?.flex.items, 1);
        freeAxis(a.gpa, q);
    }
}

/// Give every pane its place.
pub fn arrange(n: Node, b: Box) void {
    switch (n) {
        .pane => |p| p.box = b,
        .axis => |x| {
            x.box = b;
            const room = if (x.across) b.w else b.h;
            var sum: f32 = 0;
            for (x.flex.items) |f| sum += f;
            var from: i32 = 0;
            var part: f32 = 0;
            for (x.parts.items, x.flex.items, 0..) |c, f, i| {
                part += f;
                const to: i32 = if (i + 1 == x.parts.items.len) room else @intFromFloat(@round(@as(f32, @floatFromInt(room)) * part / sum));
                arrange(c, if (x.across) .{ .x = b.x + from, .y = b.y, .w = to - from, .h = b.h } else .{ .x = b.x, .y = b.y + from, .w = b.w, .h = to - from });
                from = to;
            }
        },
    }
}

pub fn boxOf(n: Node) Box {
    return switch (n) {
        .pane => |p| p.box,
        .axis => |x| x.box,
    };
}

/// A line between two parts of an axis.
pub const Edge = struct { axis: u32, i: u32 };
fn axisOf(n: Node, id: u32) ?*Axis {
    if (n != .axis) return null;
    if (n.axis.id == id) return n.axis;
    for (n.axis.parts.items) |c| if (axisOf(c, id)) |x| return x;
    return null;
}

fn axisFor(a: *const App, id: u32) ?*Axis {
    return axisOf(a.top, id) orelse axisOf(a.shell.top orelse return null, id);
}

/// The thin lines between panes, which can be dragged.
pub fn drawEdges(a: *App, n: Node) void {
    if (n != .axis) return;
    const x = n.axis;
    for (x.parts.items, 0..) |c, i| {
        drawEdges(a, c);
        if (i == 0) continue;
        const b = boxOf(c);
        const r = a.px(b);
        const act: ui.Act = .{ .divider = .{ .axis = x.id, .i = @intCast(i - 1) } };
        const on = a.hovered(act) or a.drag == .divider and a.divider.axis == x.id and a.divider.i == i - 1;
        const ink = if (on) a.th.accent else a.th.border;
        const k = a.u();
        if (a.t.graphics) {
            const wide: f32 = if (on) @max(k, 2) else 1;
            a.shape(.guides, if (x.across) .{ .x = r.x, .y = r.y, .w = wide, .h = r.h } else .{ .x = r.x, .y = r.y, .w = r.w, .h = wide }, @splat(0), ink);
        } else if (x.across) for (0..@intCast(@max(b.h, 0))) |y| {
            _ = a.put(b.x, b.y + @as(i32, @intCast(y)), 1, ink, "│");
        };
        const near = if (a.t.pixel_mouse) 3 * k else if (x.across) a.t.cw / 2 else a.t.ch / 2;
        const from: f32 = if (a.t.pixel_mouse) near else 0;
        const over: Rect = if (x.across) .{ .x = r.x - from, .y = r.y, .w = near * 2, .h = r.h } else .{ .x = r.x, .y = r.y - from, .w = r.w, .h = near * 2 };
        // A whole row is taken up by tabs; what is left of it can be dragged.
        if (!x.across and !a.t.pixel_mouse) a.hits.insert(a.gpa, 0, .{ .r = over, .act = act }) catch {} else a.hitRect(over, act);
    }
}

pub fn pullEdge(a: *App) void {
    const x = axisFor(a, a.divider.axis) orelse return;
    const i = a.divider.i;
    if (i + 1 >= x.parts.items.len) return;
    const p = a.px(boxOf(x.parts.items[i]));
    const q = a.px(boxOf(x.parts.items[i + 1]));
    const lo = if (x.across) p.x else p.y;
    const hi = if (x.across) q.right() else q.bottom();
    const least = @min(if (x.across) 14 * a.t.cw else 4 * a.t.ch, (hi - lo) / 2);
    const at = std.math.clamp(if (x.across) a.mouse.x else a.mouse.y, lo + least, hi - least);
    const sum = x.flex.items[i] + x.flex.items[i + 1];
    x.flex.items[i] = sum * (at - lo) / @max(hi - lo, 1);
    x.flex.items[i + 1] = sum - x.flex.items[i];
}
/// True when the parts are beside each other.
pub fn lies(a: *App, e: Edge) bool {
    return if (axisFor(a, e.axis)) |x| x.across else true;
}
/// Make the parts the same size again.
pub fn even(a: *App, e: Edge) void {
    if (axisFor(a, e.axis)) |x| @memset(x.flex.items, 1);
}

/// The pane next to this one.
pub fn beside(a: *App, p: *Pane, side: Side) ?*Pane {
    const b = p.box;
    const x = switch (side) {
        .left => b.x - 1,
        .right => b.x + b.w,
        else => b.x + @divFloor(b.w, 2),
    };
    const y = switch (side) {
        .up => b.y - 1,
        .down => b.y + b.h,
        else => b.y + @divFloor(b.h, 2),
    };
    for (treeOf(a, p.slot).views.items) |q| if (x >= q.box.x and x < q.box.x + q.box.w and y >= q.box.y and y < q.box.y + q.box.h) return q;
    return null;
}

// ---- dragging files --------------------------------------------------------

/// What is being dragged: a tab, or a file from the sidebar.
pub const Carry = struct {
    from: union(enum) { tab: struct { pane: *Pane, doc: *Doc }, row },
    x: f32,
    y: f32,
    /// How many clicks this was.
    n: u32 = 1,
    /// It has moved far enough to be a drag and not a click.
    on: bool = false,
    copy: bool = false,
    /// Folders cannot be shown in a pane.
    dir: bool = false,
    /// Set for the frame that is being drawn.
    to: ?Drop = null,
};
/// Where it would go: beside a pane, into it, or before one of its tabs.
pub const Drop = struct { pane: *Pane, side: ?Side = null, tab: ?usize = null };

pub fn target(a: *App) ?Drop {
    if (a.carry) |c| if (c.dir) return null;
    const x = a.mouse.x;
    const y = a.mouse.y;
    for (a.views.items) |p| {
        const r = a.px(p.box);
        if (!r.contains(x, y)) continue;
        const bar: f32 = if (a.set.tabs) a.t.ch else 0;
        if (y < r.y + bar) {
            // The tabs say themselves where they are.
            var at = p.tabs.items.len;
            for (a.hits.items) |h| if (h.pane == p and h.act == .tab and h.r.contains(x, y)) {
                at = h.act.tab + @intFromBool(x > h.r.x + h.r.w / 2);
            };
            return .{ .pane = p, .tab = at };
        }
        const w = r.w;
        const h = r.h - bar;
        const dx = x - r.x;
        const dy = y - r.y - bar;
        const edge = @min(w, h) * 0.2;
        const room = [_]f32{ dx, w - dx, dy, h - dy };
        var best: usize = 0;
        for (room, 0..) |v, i| if (v < room[best]) {
            best = i;
        };
        return .{ .pane = p, .side = if (room[best] < edge) @as(Side, @fromBackingInt(@intCast(best))) else null };
    }
    return null;
}

/// A key can close the file or its pane while its tab is being dragged.
fn letGo(a: *App) void {
    const c = a.carry orelse return;
    switch (c.from) {
        .row => return,
        .tab => |t| if (std.mem.indexOfScalar(*Pane, a.views.items, t.pane) != null and t.pane.indexOf(t.doc) != null) return,
    }
    a.carry = null;
}

/// Show where it would go, and what it is.
pub fn drawCarry(a: *App) void {
    letGo(a);
    const c = &(a.carry orelse return);
    if (!c.on) return;
    c.to = target(a);
    moving.draw(a);
    const name = switch (c.from) {
        .tab => |t| t.doc.name(),
        .row => std.fs.path.basename(a.carried),
    };
    const ink = a.th.accent;
    if (c.to) |t| {
        const r = a.px(t.pane.box);
        const bar: f32 = if (a.set.tabs) a.t.ch else 0;
        var b: Rect = .{ .x = r.x, .y = r.y + bar, .w = r.w, .h = r.h - bar };
        if (t.tab) |i| {
            var x = r.x + a.t.cw;
            for (a.hits.items) |h| if (h.pane == t.pane and h.act == .tab) {
                if (h.act.tab < i) x = @max(x, h.r.right());
            };
            a.shape(.ctl, .{ .x = x - 1, .y = r.y + 2, .w = @max(a.u(), 2), .h = bar - 4 }, @splat(1), ink);
        } else {
            if (t.side) |s| switch (s) {
                .left => b.w /= 2,
                .right => {
                    b.x += b.w / 2;
                    b.w /= 2;
                },
                .up => b.h /= 2,
                .down => {
                    b.y += b.h / 2;
                    b.h /= 2;
                },
            };
            if (a.t.graphics) a.shape(.ctl, b, @splat(0), a.th.fg.alpha(0.12)) else a.shape(.ctl, b, @splat(0), a.th.bg.mix(ink, 0.3));
        }
    }
    const s = a.print(" {s} ", .{name});
    const cx: i32 = @intFromFloat(@floor(a.mouse.x / a.t.cw));
    const cy: i32 = @intFromFloat(@floor(a.mouse.y / a.t.ch));
    if (a.g.ready(a)) {
        const u = @import("../settings/window.zig").unit(a);
        const size = 14 * u;
        const w = a.g.width(.ui, size, name) + 20 * u;
        const r: Rect = .{ .x = a.mouse.x + 10 * u, .y = a.mouse.y + 6 * u, .w = w, .h = 28 * u };
        a.g.box(r, 4 * u, a.th.border, a.th.pop);
        _ = a.g.text(a, .ui, size, r, .center, a.th.fg, name);
    } else {
        const w = @min(term.width(s), 40);
        const at: Box = .{ .x = @min(cx + 1, @as(i32, @intCast(a.t.cols)) - w), .y = @min(cy + 1, @as(i32, @intCast(a.t.rows)) - 1), .w = w, .h = 1 };
        _ = a.t.put(at.x, at.y, w, .{ .fg = a.th.fg, .bg = a.th.pop }, s);
    }
}

/// Let go of it.
pub fn drop(a: *App) !void {
    letGo(a);
    if (try moving.drop(a)) {
        a.carry = null;
        return;
    }
    const t = target(a);
    const c = a.carry orelse return;
    a.carry = null;
    try dropAt(a, c, t orelse return);
}
fn dropAt(a: *App, c: Carry, t: Drop) !void {
    var to = t.pane;
    switch (c.from) {
        .row => {
            if (t.side) |s| to = try split(a, to, s) orelse return tooMany(a);
            try a.enter(to);
            try a.openPath(a.carried);
            // It did not open, so the new pane has nothing to show.
            if (to.tabs.items.len == 0) remove(a, to) else if (t.tab) |at| move(to, to.front, at);
        },
        .tab => |x| {
            const from = x.pane;
            const d = x.doc;
            const i = from.indexOf(d) orelse return;
            if (from.glance == d) from.glance = null;
            if (t.side) |s| {
                // Alone in its pane it would only move into its own place.
                if (from == to and from.tabs.items.len == 1 and !c.copy) return;
                to = try split(a, to, s) orelse return tooMany(a);
            } else if (from == to) {
                if (t.tab) |at| move(from, i, at);
                return a.showDoc(d);
            }
            try a.enter(to);
            try a.showDoc(d);
            if (t.tab) |at| move(to, to.front, at);
            if (c.copy) return;
            const k = from.indexOf(d) orelse return;
            _ = from.tabs.orderedRemove(k);
            if (from.front > k or from.front == from.tabs.items.len) from.front -|= 1;
            d.unseat(from.slot);
            if (from.tabs.items.len == 0) remove(a, from);
        },
    }
}
pub fn tooMany(a: *App) void {
    a.say(true, "There is no room for more views", .{});
}
/// Put tab `i` of a pane before the one that is at `at`.
fn move(p: *Pane, i: usize, at: usize) void {
    const d = p.tabs.orderedRemove(i);
    const to = @min(if (at > i) at - 1 else at, p.tabs.items.len);
    p.tabs.insertAssumeCapacity(to, d);
    p.front = to;
}

// ---- remembering -----------------------------------------------------------

/// The arrangement, for the next start. Files go by their place in a list.
pub const Saved = struct {
    files: []const usize = &.{},
    front: usize = 0,
    across: bool = true,
    parts: []const Saved = &.{},
    flex: []const f32 = &.{},
    used: bool = false,
};
pub fn save(a: *App, al: Allocator, n: Node, index: []const ?usize) !Saved {
    switch (n) {
        .pane => |p| {
            var out: std.ArrayList(usize) = .empty;
            var front: usize = 0;
            for (p.tabs.items, 0..) |d, i| {
                const at = index[std.mem.findScalar(*Doc, a.docs.items, d) orelse continue] orelse continue;
                if (i == p.front) front = out.items.len;
                try out.append(al, at);
            }
            return .{ .files = out.items, .front = front, .used = p == a.p };
        },
        .axis => |x| {
            const parts = try al.alloc(Saved, x.parts.items.len);
            for (x.parts.items, parts) |c, *s| s.* = try save(a, al, c, index);
            return .{ .across = x.across, .parts = parts, .flex = x.flex.items };
        },
    }
}
/// Build the arrangement again from pane `at` on. `list` holds the files.
pub fn restore(a: *App, at: *Pane, s: Saved, list: []const ?*Doc, used: *?*Pane, depth: usize) !void {
    if (s.parts.len == 0 or depth > 8) {
        for (s.files) |i| if (i < list.len) if (list[i]) |d| if (at.indexOf(d) == null) try at.tabs.append(a.gpa, d);
        at.front = @min(s.front, at.tabs.items.len -| 1);
        if (s.used) used.* = at;
        return;
    }
    // First all the places, then what is in them.
    var made: std.ArrayList(*Pane) = .empty;
    try made.append(a.frame.allocator(), at);
    for (1..@min(s.parts.len, most)) |_| {
        const p = try split(a, made.items[made.items.len - 1], if (s.across) .right else .down) orelse break;
        try made.append(a.frame.allocator(), p);
    }
    if (at.up) |x| if (x.across == s.across and x.parts.items.len == s.flex.len) for (x.flex.items, s.flex) |*f, v| {
        f.* = if (v > 0 and v < 1000) v else 1;
    };
    for (made.items, s.parts[0..made.items.len]) |p, c| try restore(a, p, c, list, used, depth + 1);
}
