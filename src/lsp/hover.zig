//! What is known about the name under the mouse or at the cursor.
const std = @import("std");
const notebook = @import("../notebook/notebook.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const isSettings = @import("completion.zig").isSettings;
const learn = @import("completion.zig").learn;
const textOf = @import("completion.zig").textOf;
const ask = @import("jumps.zig").ask;
const askIn = @import("jumps.zig").askIn;
const back = @import("jumps.zig").back;
const docOf = @import("positions.zig").docOf;

pub fn pointed(a: *App) !void {
    const from = a.look(a.hover_in orelse a.p);
    defer _ = a.look(from);
    const d = pointedDoc(a) orelse return;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const pos = a.textAt(d);
    const w = d.wordAt(pos);
    // Only on the text itself, not beside it.
    const over = pos < d.buf.len() and (d.buf.byte(@min(pos, d.buf.len() - 1)) orelse '\n') != '\n';
    if (!over) return;
    if (a.intel.card) |c| if (c.doc == d.uid and pos >= c.lo and pos <= c.hi) return;
    for (d.diags.items) |x| if (pos >= x.lo and pos <= x.hi) {
        try showCard(a, d, .{ @min(x.lo, w.lo()), @max(x.hi, w.hi()) }, "", false);
        break;
    };
    if (try explain(a, d, pos, false)) return;
    const c = d.buf.byte(w.lo()) orelse return;
    if (std.ascii.isAlphanumeric(c) or c == '_' or c == '@' or c >= 0x80) try askIn(a, d, .hover, w.lo());
}

pub fn atCursor(a: *App) !void {
    const d = a.doc() orelse return;
    if (try explain(a, d, d.main().head, true)) return;
    const w = d.wordAt(d.main().head);
    try showCard(a, d, .{ w.lo(), w.hi() }, "", true);
    try ask(a, .hover, d.main().head);
}

/// What a name in the settings file means.
fn explain(a: *App, d: *Doc, pos: usize, by_key: bool) !bool {
    if (!isSettings(a, d)) return false;
    const h = try @import("../settings/schema.zig").help(a.frame.allocator(), try textOf(a, d), pos) orelse return false;
    try showCard(a, d, .{ h.lo, h.hi }, h.text, by_key);
    return true;
}

pub fn showCard(a: *App, d: *Doc, span: [2]usize, text: []const u8, by_key: bool) !void {
    a.intel.closeCard(a.gpa);
    const problem = for (d.diags.items) |x| {
        if (x.lo <= span[1] and x.hi >= span[0]) break true;
    } else false;
    if (std.mem.trim(u8, text, " \n").len == 0 and !problem) {
        if (by_key) a.intel.card = .{ .doc = d.uid, .lo = span[0], .hi = span[1], .text = try a.gpa.dupe(u8, ""), .by_key = true, .view = a.p.slot };
        return;
    }
    a.intel.card = .{ .doc = d.uid, .lo = span[0], .hi = span[1], .text = try a.gpa.dupe(u8, text), .by_key = by_key, .view = a.p.slot };
}

/// The text under the mouse, which can be a cell that is not being edited.
pub fn pointedDoc(a: *App) ?*Doc {
    return switch (a.hover orelse return null) {
        .code => a.doc(),
        .note => |x| if (x == .cell) notebook.pointedAt(a, x.cell) else null,
        else => null,
    };
}
/// Makes places on the screen mean places in `d` for a while.
pub const Aim = struct {
    a: *App,
    d: *Doc,
    code: ui.Box,
    gutter: i32,
    top: usize,
    skip: usize,

    pub fn at(a: *App, d: *Doc) Aim {
        const x: Aim = .{ .a = a, .d = d, .code = a.p.code, .gutter = a.p.gutter, .top = d.top, .skip = d.skip };
        if (a.doc() != d) if (notebook.boxOf(a, d)) |b| {
            a.p.code = b;
            a.p.gutter = 2;
            d.top = 0;
            d.skip = 0;
        };
        return x;
    }
    pub fn back(x: Aim) void {
        x.a.p.code = x.code;
        x.a.p.gutter = x.gutter;
        x.d.top = x.top;
        x.d.skip = x.skip;
    }
};
/// The text a card is about, if it is on the screen.
pub fn cardDoc(a: *App) ?*Doc {
    const d = docOf(a, (a.intel.card orelse return null).doc) orelse return null;
    return if (a.doc() == d or notebook.boxOf(a, d) != null) d else null;
}

/// The mouse moved: maybe ask what it is on, maybe drop the card.
pub fn mouseMoved(a: *App) bool {
    const st = &a.intel;
    st.rested = a.t.now();
    const c = st.card orelse return false;
    if (c.by_key) return false;
    // Room to travel from the word to the card.
    const near = st.card_box.inset(-1.5 * a.t.ch);
    if (st.card_box.w > 0 and near.contains(a.mouse.x, a.mouse.y)) return false;
    if (pointedDoc(a)) |d| {
        const aim: Aim = .at(a, d);
        defer aim.back();
        const pos = a.textAt(d);
        if (d.uid == c.doc and pos >= c.lo and pos <= c.hi) return false;
    }
    st.closeCard(a.gpa);
    return true;
}

pub fn wheel(a: *App, up: bool) bool {
    if (a.intel.comp) |*c| {
        if (c.side.w > 0 and c.side.contains(a.mouse.x, a.mouse.y)) {
            c.scroll = @max(c.scroll + (if (up) -a.t.ch else a.t.ch) * 2, 0);
            return true;
        }
        if (up) c.row -|= 3 else c.row = @min(c.row + 3, c.items.items.len -| 1);
        learn(a) catch {};
        return true;
    }
    if (a.intel.card) |*c| for (a.intel.cards, &c.scroll) |r, *s| if (r.w > 0 and r.contains(a.mouse.x, a.mouse.y)) {
        s.* = @max(s.* + (if (up) -a.t.ch else a.t.ch) * 2, 0);
        return true;
    };
    return false;
}
