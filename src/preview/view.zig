//! What can be done with a page: select and copy its text, search it, move
//! long code sideways, and go between it and the source.
const std = @import("std");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const rows = @import("../text/rows.zig");
const window = @import("../settings/window.zig");
const pages = @import("page.zig");
const panes = @import("../ui/panes.zig");
const Doc = @import("../text/doc.zig").Doc;
const Sel = @import("../text/doc.zig").Sel;
const Piece = @import("layout.zig").Piece;
const App = @import("../ui/ui.zig").App;
const Rect = canvas.Rect;
const State = pages.State;

pub const Match = struct { at: usize, end: usize };

/// The file in front, when it is shown as a page of text.
pub fn front(a: *App) ?*Doc {
    const d = a.file() orelse return null;
    if (d.view != .preview or d.is_pdf or d.binary) return null;
    return if (pages.previewOf(d.name()) == .picture) null else d;
}

// ---- lines of the source ---------------------------------------------------

/// The line of the source at a height of the page, and the other way around.
pub fn lineAt(st: *const State, y: f32) f32 {
    const p = st.places;
    if (p.len < 2) return 0;
    var i: usize = 0;
    while (i + 2 < p.len and p[i + 1].y <= y) i += 1;
    const share = (y - p[i].y) / @max(p[i + 1].y - p[i].y, 1);
    return p[i].line + std.math.clamp(share, 0, 1) * (p[i + 1].line - p[i].line);
}
pub fn yOf(st: *const State, line: f32) f32 {
    const p = st.places;
    if (p.len < 2) return 0;
    var i: usize = 0;
    while (i + 2 < p.len and p[i + 1].line <= line) i += 1;
    const share = (line - p[i].line) / @max(p[i + 1].line - p[i].line, 1);
    return p[i].y + std.math.clamp(share, 0, 1) * (p[i + 1].y - p[i].y);
}

/// Before the page is shown: the line of the cursor stays where it is.
pub fn come(a: *App, d: *Doc) void {
    d.view_top = 0;
    a.p.page.came = null;
    a.p.page.goal = null;
    // Pictures and PDF files have no lines, and other views no cursor.
    if (d.binary or d.view != .text or d.top >= d.buf.lineCount()) return;
    const cursor = rows.rowOf(d, d.main().head);
    var r: rows.Row = .{ .head = d.top, .y = d.skip };
    const h: usize = @intCast(@max(a.p.code.h, 1));
    for (0..h) |n| {
        if (std.meta.eql(r, cursor)) {
            a.p.page.goal = .{ .line = @floatFromInt(d.buf.lineOf(d.main().head)), .y = if (d.top == 0 and d.skip == 0 and n < h / 2) 1e9 else @as(f32, @floatFromInt(n)) * a.p.text.ch };
            break;
        }
        const next = rows.step(d, r, 1, false);
        if (std.meta.eql(next, r)) break;
        r = next;
    }
    if (a.p.page.goal == null) a.p.page.goal = .{ .line = @floatFromInt(d.top), .y = 0 };
    a.p.page.made = 0;
}

/// Before the text is shown again: go to what was read, if that is elsewhere.
pub fn back(a: *App, d: *Doc) void {
    const st = &a.p.page;
    if (st.uid != d.uid or st.places.len < 2 or st.came == d.view_top) return;
    const top: f32 = @floatFromInt(d.view_top);
    const last = d.buf.lineCount() - 1;
    const line = @min(@as(usize, @intFromFloat(@max(lineAt(st, top + window.textSize(a)), 0))), last);
    const y = yOf(st, @floatFromInt(d.buf.lineOf(d.main().head)));
    if (y < top or y > top + st.seen * 0.9) d.select(.at(d.buf.lineStart(line)));
    d.reveal = .no;
    _ = rows.unhide(d, d.buf.lineStart(line), d.buf.lineStart(line));
    d.top = if (d.view_top == 0) 0 else line;
    d.skip = 0;
}

// ---- side by side ----------------------------------------------------------

/// A view of the same file as text.
pub fn mate(a: *App, d: *Doc) ?*panes.Pane {
    for (a.views.items) |v| if (v != a.p and v.file() == d) {
        d.sit(v.slot);
        defer d.sit(a.p.slot);
        if (d.view == .text) return v;
    };
    return null;
}

/// Open the page to the right of the text, or close it.
pub fn beside(a: *App) !void {
    const d = a.file() orelse return;
    if (d.view == .preview) {
        if (mate(a, d) != null and !d.is_pdf) return a.closeTab(a.p, d);
        return a.say(false, "Show the text first, then its preview beside it", .{});
    }
    if (d.binary or d.image != null) return;
    if (pages.previewOf(d.name()) == null and !std.mem.eql(u8, d.lang.name, "Markdown")) return a.say(false, "Markdown and HTML have a preview; {s} does not", .{d.name()});
    const from = a.p;
    for (a.views.items) |v| if (v != from and v.file() == d) {
        d.sit(v.slot);
        const there = d.view == .preview;
        d.sit(from.slot);
        if (there) return a.closeTab(v, d);
    };
    const v = try panes.split(a, from, .right) orelse return panes.tooMany(a);
    try a.enter(v);
    try a.showDoc(d);
    pages.toggle(a);
    try a.enter(from);
}

/// The line at the top of the text, and how much of it has gone by.
fn topLine(d: *const Doc) f32 {
    const share = if (d.skip == 0) 0 else @as(f32, @floatFromInt(d.skip)) / @as(f32, @floatFromInt(@max(rows.height(d, d.top), 1)));
    return @as(f32, @floatFromInt(d.top)) + @min(share, 1);
}
/// Drawing has moved one of two views, so the other has to follow.
pub fn behind(a: *App) bool {
    const was = a.p;
    defer {
        a.p = was;
        if (was.file()) |d| d.sit(was.slot);
    }
    for (a.views.items) |v| {
        const st = &v.page;
        if (st.mate_line < 0) continue;
        a.p = v;
        const d = a.file() orelse continue;
        if (d.view != .preview or st.uid != d.uid) continue;
        if (d.view_top != st.mate_top) return true;
        const o = mate(a, d) orelse continue;
        d.sit(o.slot);
        defer d.sit(v.slot);
        if (topLine(d) != st.mate_line) return true;
    }
    return false;
}

/// Pages and texts of the same file scroll together, whichever is moved.
pub fn together(a: *App) void {
    const was = a.p;
    defer {
        a.p = was;
        if (was.file()) |d| d.sit(was.slot);
    }
    for (a.views.items) |v| {
        a.p = v;
        const d = a.file() orelse continue;
        const st = &v.page;
        if (d.view != .preview or d.is_pdf or d.binary or st.uid != d.uid or st.places.len < 2 or st.goal != null) continue;
        const o = mate(a, d) orelse {
            st.mate_line = -1;
            continue;
        };
        d.sit(o.slot);
        const line = topLine(d);
        d.sit(v.slot);
        if (line != st.mate_line) {
            d.view_top = @intFromFloat(@max(@round(yOf(st, line)), 0));
            d.view_top = @min(d.view_top, @as(usize, @intFromFloat(@max(st.height - st.seen, 0))));
            st.mate_line = line;
        } else if (d.view_top != st.mate_top) {
            d.view_top = @min(d.view_top, @as(usize, @intFromFloat(@max(st.height - st.seen, 0))));
            const at = @max(lineAt(st, @floatFromInt(d.view_top)), 0);
            const to = @min(@as(usize, @intFromFloat(at)), d.buf.lineCount() - 1);
            d.sit(o.slot);
            d.top = rows.lineAt(d, rows.before(d, to));
            const tall = rows.height(d, d.top);
            d.skip = if (d.top == to) @min(@as(usize, @intFromFloat((at - @floor(at)) * @as(f32, @floatFromInt(tall)))), tall -| 1) else 0;
            d.reveal = .no;
            st.mate_line = topLine(d);
            d.sit(v.slot);
        }
        st.mate_top = d.view_top;
    }
}

// ---- selecting -------------------------------------------------------------

/// The place in the page's text that is nearest to the mouse.
fn under(a: *App) usize {
    const st = &a.p.page;
    const d = a.file() orelse return 0;
    const x = a.mouse.x;
    const y = a.mouse.y - pageTop(a) + @as(f32, @floatFromInt(d.view_top));
    var best: ?Piece = null;
    var near: [2]f32 = .{ 1e9, 1e9 };
    for (st.pieces) |p| {
        if (p.what != .text or p.what.text.at == null) continue;
        var r = p.r;
        if (p.code) |c| r.x -= slideOf(st, c);
        const dy = @max(r.y - y, y - r.bottom() + 1, 0);
        if (dy > near[0]) continue;
        const dx = @max(r.x - x, x - (r.right() - 4), 0);
        if (dy == near[0] and dx >= near[1]) continue;
        near = .{ dy, dx };
        best = p;
        best.?.r = r;
    }
    const p = best orelse return 0;
    const t = p.what.text;
    const at = x - p.r.x;
    if (t.s[0] == '\t') return t.at.? + @intFromBool(at > p.r.w / 2);
    const f = a.g.faces.getPtr(t.face);
    var n = f.fit(t.size, t.s, @max(at, 0));
    if (n < t.s.len) {
        const c = @min(n + term.decodeChar(t.s[n..]).len, t.s.len);
        if (at > (f.width(t.size, t.s[0..n]) + f.width(t.size, t.s[0..c])) / 2) n = c;
    }
    return t.at.? + n;
}
fn pageTop(a: *const App) f32 {
    return a.px(a.p.code).y;
}

fn letter(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}
/// The word or paragraph around a place.
fn whole(st: *const State, p: usize) Sel {
    const s = st.text;
    var lo = @min(p, s.len);
    var hi = lo;
    switch (st.grain) {
        .letter => {},
        .word => {
            if (hi < s.len and !letter(s[hi]) and lo > 0 and letter(s[lo - 1])) lo -= 1;
            if (lo >= s.len or !letter(s[lo])) return .{ .anchor = lo, .head = @min(lo + 1, s.len) };
            hi = lo;
            while (lo > 0 and letter(s[lo - 1])) lo -= 1;
            while (hi < s.len and letter(s[hi])) hi += 1;
        },
        .paragraph => {
            lo = if (std.mem.findScalarLast(u8, s[0..lo], '\n')) |x| x + 1 else 0;
            hi = std.mem.findScalarPos(u8, s, hi, '\n') orelse s.len;
        },
    }
    return .{ .anchor = lo, .head = hi };
}

pub fn press(a: *App, x: pages.Act, m: term.Mouse) !void {
    const st = &a.p.page;
    a.focus = .code;
    if (front(a) == null) return pages.click(a, x);
    if (m.button != .left) return;
    if (x == .copy) return copyCode(a, x.copy);
    const p = under(a);
    st.pressed = x;
    a.drag = .page;
    if (m.mods.shift and !st.sel.empty()) {
        st.sel.head = p;
        st.from = .at(st.sel.anchor);
        st.grain = .letter;
        return;
    }
    st.grain = switch (a.click.n) {
        1 => .letter,
        2 => .word,
        else => .paragraph,
    };
    st.from = whole(st, p);
    st.sel = st.from;
}
pub fn drag(a: *App) void {
    const st = &a.p.page;
    const p = whole(st, under(a));
    const f = st.from;
    st.sel = if (p.lo() < f.lo()) .{ .anchor = f.hi(), .head = p.lo() } else .{ .anchor = f.lo(), .head = @max(p.hi(), f.hi()) };
}
pub fn release(a: *App) !void {
    const st = &a.p.page;
    const x = st.pressed orelse return;
    st.pressed = null;
    // A click on a link; dragging over it only selects its text.
    if (x == .link and st.sel.empty()) try pages.click(a, x);
}
/// Dragging past an edge goes on there. True when something moved.
pub fn pull(a: *App) bool {
    const d = front(a) orelse return false;
    const st = &a.p.page;
    const r = a.px(a.p.code);
    var moved = false;
    if (a.mouse.y < r.y or a.mouse.y >= r.bottom() - 1) {
        const n: usize = @intFromFloat(@max(@abs(if (a.mouse.y < r.y) r.y - a.mouse.y else a.mouse.y - r.bottom()) / 2, 6));
        if (a.mouse.y < r.y) d.view_top -|= n else d.view_top += n;
        d.view_top = @min(d.view_top, @as(usize, @intFromFloat(@max(st.height - st.seen, 0))));
        moved = true;
    }
    if (st.pressed) |x| if (x == .code and x.code < st.codes.len) {
        const c = st.codes[x.code];
        const by = window.textSize(a);
        if (a.mouse.x > c.box.right() - by) moved = slideBy(a, x.code, by) or moved else if (a.mouse.x < c.box.x + by) moved = slideBy(a, x.code, -by) or moved;
    };
    if (moved) drag(a);
    return moved;
}

fn copyCode(a: *App, i: usize) !void {
    const st = &a.p.page;
    if (i >= st.codes.len) return;
    try a.setClip(st.codes[i].text);
    a.say(false, "Copied", .{});
    st.copied = i;
    st.copied_until = a.msg_until;
}

/// Commands that mean the page and not the text behind it.
pub fn command(a: *App, c: @import("../ui/commands.zig").Cmd) !bool {
    switch (c) {
        .copy, .select_all, .cut, .find, .replace, .find_next, .find_prev => {},
        else => return false,
    }
    if (front(a) == null) return false;
    const st = &a.p.page;
    switch (c) {
        .copy, .cut => {
            if (st.sel.empty()) {
                a.say(false, "Select some text first, or use the button of a piece of code", .{});
                return true;
            }
            try a.setClip(st.text[st.sel.lo()..@min(st.sel.hi(), st.text.len)]);
            a.say(false, "Copied", .{});
        },
        .select_all => st.sel = .{ .anchor = 0, .head = st.text.len },
        .find => try a.openFind(false),
        .replace => a.say(false, "Show the text first; Escape goes there", .{}),
        .find_next => try a.step(false),
        .find_prev => try a.step(true),
        else => {},
    }
    return true;
}

/// Show what of a piece of text is selected or was searched for.
pub fn marks(a: *App, st: *const State, p: Piece, r: Rect) void {
    const t = p.what.text;
    const at = t.at orelse return;
    const end = at + t.s.len;
    if (a.p.find_open) {
        var lo: usize = 0;
        var hi = st.hits.len;
        while (lo < hi) {
            const m = (lo + hi) / 2;
            if (st.hits[m].end <= at) lo = m + 1 else hi = m;
        }
        while (lo < st.hits.len and st.hits[lo].at < end) : (lo += 1) band(a, p, r, st.hits[lo].at, st.hits[lo].end, a.th.match);
    }
    if (!st.sel.empty() and st.sel.lo() < end and st.sel.hi() > at) {
        // As strong as it takes on the grounds that pages have.
        const f = a.th;
        band(a, p, r, st.sel.lo(), st.sel.hi(), if (a.p.find_open and rank(st) > 0) f.match.mix(.hex(0xf5c542), 0.35) else f.selection.mix(f.accent, 0.25));
    }
}
fn band(a: *App, p: Piece, r: Rect, lo: usize, hi: usize, color: canvas.Color) void {
    const t = p.what.text;
    const x0 = @max(lo, t.at.?) - t.at.?;
    const x1 = @min(hi -| t.at.?, t.s.len);
    if (x1 <= x0) return;
    const f = a.g.faces.getPtr(t.face);
    const tab = t.s[0] == '\t';
    const b = r.x + if (x0 == 0) 0 else f.width(t.size, t.s[0..x0]);
    const e = r.x + if (tab) r.w - 4 else f.width(t.size, t.s[0..x1]);
    a.g.shape(.{ .x = @round(b), .y = r.y, .w = @round(e) - @round(b), .h = r.h }, 0, color);
}

// ---- code ------------------------------------------------------------------

pub fn slideOf(st: *const State, i: usize) f32 {
    const c = st.codes[i];
    return @min(st.slides.get(i) orelse 0, @max(c.wide - c.room, 0));
}
pub fn slideTo(a: *App, i: usize, x: f32) void {
    const st = &a.p.page;
    if (i >= st.codes.len) return;
    const c = st.codes[i];
    st.slides.put(a.gpa, i, std.math.clamp(@round(x), 0, @max(c.wide - c.room, 0))) catch {};
}
fn slideBy(a: *App, i: usize, by: f32) bool {
    const was = slideOf(&a.p.page, i);
    slideTo(a, i, was + by);
    return slideOf(&a.p.page, i) != was;
}
/// The wheel, sideways. False when nothing under the mouse is that wide.
pub fn sideways(a: *App, left: bool) bool {
    if (front(a) == null) return false;
    const x = a.hitAt() orelse return false;
    const i = if (x == .page) switch (x.page) {
        .code, .copy => |n| n,
        else => return false,
    } else if (x == .bar and x.bar.of == .page_x) x.bar.i else return false;
    if (i >= a.p.page.codes.len) return false;
    const by = window.textSize(a) * 3;
    return slideBy(a, i, if (left) -by else by);
}

/// Its bar, the name of its language, and the button to copy it.
pub fn drawCode(a: *App, st: *State, i: usize, dy: f32, body: Rect) void {
    const c = st.codes[i];
    var b = c.box;
    b.y += dy;
    if (b.bottom() < body.y or b.y > body.bottom()) return;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a) * 0.9;
    const back_color = f.bg.mix(f.fg, 0.075);
    const on = a.hovered(.{ .page = .{ .code = i } }) or a.hovered(.{ .page = .{ .copy = i } });
    if (c.wide > c.room) {
        const track: Rect = .{ .x = b.x + 8 * u, .y = b.bottom() - 9 * u, .w = b.w - 16 * u, .h = 8 * u };
        const w = @max(track.w * c.room / c.wide, 30 * u);
        const most = c.wide - c.room;
        const thumb: Rect = .{ .x = track.x + (track.w - w) * slideOf(st, i) / most, .y = track.y + 2 * u, .w = w, .h = 4 * u };
        const id: @import("../ui/ui.zig").BarId = .{ .of = .page_x, .i = i, .pane = a.p.slot };
        const held = a.hovered(.{ .bar = id }) or a.drag == .bar and std.meta.eql(a.held, id);
        a.g.shape(thumb, 2 * u, f.bg.mix(f.fg, if (held) 0.55 else 0.3));
        if (track.y >= body.y and track.bottom() <= body.bottom()) {
            a.noteBar(.{ .id = id, .track = track, .thumb = thumb, .max = most, .across = true });
            a.hitRect(track, .{ .bar = id });
        }
    }
    const done = st.copied == i and a.t.now() < st.copied_until;
    if (!on and !done) {
        if (!c.named) return;
        const w = a.g.width(.ui, size, c.lang);
        _ = a.g.text(a, .ui, size, .{ .x = b.right() - w - 12 * u, .y = b.y + c.line[0], .w = w + 2, .h = c.line[1] }, .left, f.fg.mix(f.bg, 0.5), c.lang);
        return;
    }
    // It stays in view while there is code beside it.
    // It hides the line below it as a whole, not half of it.
    const h = @max(26 * u, c.line[1]);
    const label = if (done) "Copied" else "Copy";
    const lw = a.g.width(.ui, size, label);
    const name = if (c.lang.len > 0) a.g.width(.ui, size, c.lang) + 14 * u else 0;
    const w = lw + 34 * u;
    const y = @min(@max(b.y + c.line[0] + (c.line[1] - h) / 2, body.y + 4 * u), b.bottom() - h - 4 * u);
    const r: Rect = .{ .x = @round(b.right() - w - 5 * u), .y = @round(y), .w = @round(w), .h = @round(h) };
    a.g.shape(.{ .x = r.x - name - 8 * u, .y = r.y, .w = r.w + name + 8 * u, .h = r.h }, 5 * u, back_color);
    if (name > 0) _ = a.g.text(a, .ui, size, .{ .x = r.x - name, .y = r.y, .w = name, .h = r.h }, .left, f.fg.mix(f.bg, 0.5), c.lang);
    a.g.shape(r, 5 * u, f.bg.mix(f.fg, if (a.hovered(.{ .page = .{ .copy = i } })) 0.26 else 0.17));
    a.g.sym(a, if (done) .check else .copy, .{ .x = r.x + 7 * u, .y = r.y, .w = 14 * u, .h = r.h }, 13 * u, f.fg);
    _ = a.g.text(a, .ui, size, .{ .x = r.x + 26 * u, .y = r.y, .w = lw + 4, .h = r.h }, .left, f.fg, label);
    const y0 = @max(r.y, body.y);
    if (r.bottom() > y0) a.hitRect(.{ .x = r.x, .y = y0, .w = r.w, .h = r.bottom() - y0 }, .{ .page = .{ .copy = i } });
}

// ---- searching -------------------------------------------------------------

/// Look through the page again if it or the question has changed.
pub fn find(a: *App, st: *State) void {
    if (!a.p.find_open) return;
    const q = &a.finder.q;
    var h: std.hash.Wyhash = .init(5);
    h.update(q.needle.items);
    h.update(&.{ @intFromBool(q.nocase), @intFromBool(q.word), @intFromBool(q.regex != null) });
    h.update(std.mem.asBytes(&st.made));
    const now = h.final();
    if (now == st.hits_of) return;
    st.hits_of = now;
    st.hits = &.{};
    _ = st.hits_arena.reset(.retain_capacity);
    if (!q.usable()) return;
    var list: std.ArrayList(Match) = .empty;
    var from: usize = 0;
    while (q.find(st.text, from, true) catch null) |m| {
        list.append(st.hits_arena.allocator(), .{ .at = m.at, .end = m.end }) catch break;
        from = m.end;
        if (list.items.len >= 100_000) break;
    }
    st.hits = list.items;
}

/// Go to a match, seen from what is selected or else from what is in view.
pub fn seek(a: *App, d: *Doc, how: enum { none, here, next, back }) void {
    const st = &a.p.page;
    find(a, st);
    if (st.hits.len == 0) {
        if (how == .here) st.sel = .at(0);
        return;
    }
    if (how == .none) return;
    const n = st.hits.len;
    const at = if (!st.sel.empty()) st.sel.lo() + @intFromBool(how == .next) else firstSeen(st, @floatFromInt(d.view_top));
    var i: usize = 0;
    while (i < n and st.hits[i].at < at) i += 1;
    st.hit = if (how == .back) (i + n - 1) % n else i % n;
    const m = st.hits[st.hit];
    st.sel = .{ .anchor = m.at, .head = m.end };
    // Bring it into view, sideways too.
    for (st.pieces) |p| {
        if (p.what != .text) continue;
        const t = p.what.text;
        const from = t.at orelse continue;
        if (m.at < from or m.at >= from + t.s.len) continue;
        const top: f32 = @floatFromInt(d.view_top);
        if (p.r.y < top + 10 or p.r.bottom() > top + st.seen - 10) d.view_top = @intFromFloat(@max(p.r.y - st.seen * 0.4, 0));
        if (p.code) |c| {
            const x = p.r.x + a.g.width(t.face, t.size, t.s[0 .. m.at - from]) - st.codes[c].box.x;
            const s = slideOf(st, c);
            if (x < s or x > s + st.codes[c].room * 0.9) slideTo(a, c, x - st.codes[c].room * 0.4);
        }
        break;
    }
}
fn firstSeen(st: *const State, top: f32) usize {
    for (st.pieces) |p| if (p.what == .text) if (p.what.text.at) |at| if (p.r.y >= top) return at;
    return 0;
}
/// Which match is selected, counted from 1, or 0.
pub fn rank(st: *const State) usize {
    if (st.hit >= st.hits.len) return 0;
    const m = st.hits[st.hit];
    return if (st.sel.lo() == m.at and st.sel.hi() == m.end) st.hit + 1 else 0;
}
/// What is selected, if it can be searched for.
pub fn chosen(st: *const State) ?[]const u8 {
    if (st.sel.empty() or st.sel.hi() > st.text.len or st.sel.hi() - st.sel.lo() >= 200) return null;
    const s = st.text[st.sel.lo()..st.sel.hi()];
    return if (std.mem.findScalar(u8, s, '\n') == null) s else null;
}

test "lines and heights" {
    const t = std.testing;
    var st: State = .{ .arena = .init(t.allocator), .hits_arena = .init(t.allocator) };
    defer st.deinit();
    st.places = &.{ .{ .line = 0, .y = 0 }, .{ .line = 10, .y = 100 }, .{ .line = 12, .y = 500 }, .{ .line = 20, .y = 900 } };
    for ([_][2]f32{ .{ 0, 0 }, .{ 5, 50 }, .{ 11, 300 }, .{ 16, 700 }, .{ 20, 900 } }) |x| {
        try t.expectEqual(x[1], yOf(&st, x[0]));
        try t.expectEqual(x[0], lineAt(&st, x[1]));
    }
    st.text = "one two_x\n\n3";
    st.grain = .word;
    try t.expectEqualStrings("two_x", st.text[whole(&st, 6).lo()..whole(&st, 6).hi()]);
    try t.expectEqual(9, whole(&st, 9).hi());
    st.grain = .paragraph;
    try t.expectEqual(9, whole(&st, 0).hi());
}
