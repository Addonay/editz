//! Drawing the cards and lists beside the cursor.
const std = @import("std");
const Value = std.json.Value;
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const folding = @import("../text/rows.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Color = canvas.Color;
const Rect = canvas.Rect;

const Flow = @import("flow.zig").Flow;
const Aim = @import("hover.zig").Aim;
const cardDoc = @import("hover.zig").cardDoc;
const intel_mod = @import("intel.zig");
const Card = @import("intel.zig").Card;
const contents = @import("intel.zig").contents;
const plainCard = @import("plain.zig").plainCard;
const plainFixes = @import("plain.zig").plainFixes;
const plainList = @import("plain.zig").plainList;
const plainMenu = @import("plain.zig").plainMenu;
const plainSig = @import("plain.zig").plainSig;
const arr = @import("positions.zig").arr;
const get = @import("positions.zig").get;
const int = @import("positions.zig").int;
const num = @import("positions.zig").num;
const str = @import("positions.zig").str;
const drawMenu = @import("servers.zig").drawMenu;

pub fn draw(a: *App) void {
    const st = &a.intel;
    st.card_box = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    st.cards = @splat(st.card_box);
    if (a.focus != .code) {
        st.closeComp(a.gpa);
        // Pointing at code also works from the sidebar.
        if (a.focus != .tree and a.focus != .git) st.closeCard(a.gpa);
        st.closeSig(a.gpa);
        st.closeFixes(a.gpa);
        if (a.focus != .tree) st.menu = false;
    }
    const fixes = st.fixes != null and st.fixes.?.list.items.len > 0;
    // Fonts are only looked up once there is something to draw.
    if (a.zeta.alt and st.comp != null and !fixes and !st.menu) {
        if (a.doc()) |d| if (@import("../zeta/zeta.zig").active(a, d) != null) return;
    }
    const pixels = (st.comp != null or st.card != null or st.sig != null or fixes or st.menu) and a.g.ready(a);
    if (st.sig != null) if (pixels) drawSig(a) else plainSig(a);
    if (fixes) (if (pixels) drawFixes(a) else plainFixes(a)) //
    else if (st.comp != null) (if (pixels) drawList(a) else plainList(a)) //
    else if (st.card) |c| {
        // Over the view that has the word.
        const from = a.look(for (a.views.items) |v| {
            if (v.slot == c.view) break v;
        } else a.p);
        defer _ = a.look(from);
        if (pixels) drawCard(a) else plainCard(a);
    }
    if (st.menu) if (pixels) drawMenu(a) else plainMenu(a);
}

/// The cell where a position is on screen.
pub fn cellOf(a: *App, d: *Doc, pos: usize) ?[2]i32 {
    var w: folding.Walk = .init(d, d.top);
    const at = @min(pos, d.buf.len());
    while (w.next()) |p| {
        if (p.y >= d.skip + @as(usize, @intCast(@max(a.p.code.h, 0)))) break;
        if (p.y < d.skip or !p.has(at)) continue;
        const col = folding.colOn(d, p, at);
        if (col < d.left) return null;
        return .{ a.p.code.x + a.p.gutter + @as(i32, @intCast(col - d.left)), a.p.code.y + @as(i32, @intCast(p.y - d.skip)) };
    }
    return null;
}

/// Room for a box of this size next to a spot in the text.
fn beside(a: *App, at: [2]i32, w: f32, h: f32, above: bool) Rect {
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const x = a.p.text.x + @as(f32, @floatFromInt(at[0])) * a.p.text.cw;
    const y = a.p.text.y + @as(f32, @floatFromInt(at[1])) * a.p.text.ch;
    const up = y - h - 4;
    const down = y + a.p.text.ch + 4;
    const over = if (above) up >= 0 or down + h > H else down + h > H and up >= 0;
    return .{ .x = @round(std.math.clamp(x - a.p.text.cw, 4, @max(W - w - 4, 4))), .y = @round(std.math.clamp(if (over) up else down, 2, @max(H - h - 2, 2))), .w = w, .h = h };
}

/// The problems at a place, then what is known about it, each on a card of
/// its own, as in Zed.
fn drawCard(a: *App) void {
    const st = &a.intel;
    const c = &st.card.?;
    const d = cardDoc(a) orelse return;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const at = cellOf(a, d, c.lo) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const view = a.px(a.p.box);
    // Text as large as the code it is about.
    const size = a.codeSize() orelse window.textSize(a);
    const widest = @min(@max(view.w / 2, 420 * u), W - 16);
    const tallest = @max(view.h / 2, 120 * u);

    const One = struct { diag: ?usize, box: Rect, full: f32, flow: Flow };
    var list: [intel_mod.most_cards]One = undefined;
    var n: usize = 0;
    for (d.diags.items, 0..) |x, i| if (n + 1 < list.len and c.covers(x)) {
        list[n].diag = i;
        n += 1;
    };
    if (std.mem.trim(u8, c.text, " \n").len > 0) {
        list[n].diag = null;
        n += 1;
    }
    if (n == 0) return;
    const gap = 10 * u;
    var sum: f32 = gap * @as(f32, @floatFromInt(n - 1));
    for (list[0..n]) |*o| {
        const left, const right, const top = roomOf(o.diag != null, u);
        o.flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = widest - left - right, .h = 0 }, .y = 0, .size = size, .dry = true, .fg = f.fg, .dim = f.dim };
        cardBody(&o.flow, d, c, o.diag);
        o.flow.r.w = @min(@ceil(o.flow.far) + 1, o.flow.r.w);
        o.flow.y = 0;
        cardBody(&o.flow, d, c, o.diag);
        o.full = @round(o.flow.y + 2 * top);
        o.box = .{ .x = 0, .y = 0, .w = @round(o.flow.r.w + left + right), .h = @round(@min(o.full, tallest)) };
        sum += o.box.h;
    }
    // Right at the word, above it if there is room.
    var before: usize = 0;
    for (d.hints.items) |x| if (x.pos == c.lo) {
        before += x.width;
    };
    const word_x = a.p.text.x + @as(f32, @floatFromInt(at[0] + @as(i32, @intCast(before)))) * a.p.text.cw;
    const word_y = a.p.text.y + @as(f32, @floatFromInt(at[1])) * a.p.text.ch;
    const under = word_y - sum < view.y;
    var y = if (under) @max(@min(word_y + a.p.text.ch, H - sum - 2), 2) else word_y;
    for (list[0..n], 0..) |*o, i| {
        if (!under) y -= o.box.h;
        o.box.x = @round(std.math.clamp(word_x, 4, @max(W - o.box.w - 8, 4)));
        o.box.y = @round(y);
        y += if (under) o.box.h + gap else -gap;
        st.cards[i] = o.box;
        const b = &st.card_box;
        if (i == 0) b.* = o.box else {
            const right = @max(b.right(), o.box.right());
            const bottom = @max(b.bottom(), o.box.bottom());
            b.x = @min(b.x, o.box.x);
            b.y = @min(b.y, o.box.y);
            b.w = right - b.x;
            b.h = bottom - b.y;
        }
    }
    for (list[0..n], c.scroll[0..n]) |*o, *scroll| {
        const box = o.box;
        const left, const right, const top = roomOf(o.diag != null, u);
        const mark = if (o.diag) |i| f.marks[d.diags.items[i].level - 1] else null;
        const round = 11 * u;
        a.g.surface(a, box, round);
        if (mark) |m| a.g.box(box, round, m.edge, m.back);
        a.g.hit(box, .{ .intel = .card });
        scroll.* = std.math.clamp(scroll.*, 0, @max(o.full - box.h, 0));
        a.g.clip = box.inset(2);
        o.flow.dry = false;
        o.flow.r.x = box.x + left;
        o.flow.y = @round(box.y + top - scroll.*);
        cardBody(&o.flow, d, c, o.diag);
        a.g.clip = gui.everywhere;
        if (o.diag) |i| {
            const act: ui.Act = .{ .intel = .{ .copy_problem = i } };
            const line = @round(size * Flow.line);
            const r: Rect = .{ .x = box.right() - right + 2 * u, .y = box.y + top + (line - 24 * u) / 2, .w = 24 * u, .h = 24 * u };
            if (a.hovered(act)) a.g.shape(r, 5 * u, mark.?.back.mix(f.fg, 0.15));
            a.g.sym(a, if (c.copied == i) .check else .copy, r, 16 * u, if (c.copied == i) f.good else f.fg);
            a.g.hit(r, act);
        }
        if (o.full > box.h + 2) {
            const h = box.h - 2 * round;
            a.g.shape(.{ .x = box.right() - 7 * u, .y = box.y + round + h * scroll.* / o.full, .w = 4 * u, .h = h * box.h / o.full }, 2 * u, f.pop.mix(f.fg, 0.25));
        }
    }
}
/// Room at the left, at the right, and at the top and bottom of a card.
fn roomOf(problem: bool, u: f32) [3]f32 {
    return if (problem) .{ 12 * u, 36 * u, 5 * u } else .{ 12 * u, 13 * u, 8 * u };
}
fn cardBody(f: *Flow, d: *Doc, c: *const Card, diag: ?usize) void {
    const x = d.diags.items[diag orelse return f.markdown(c.text, d.lang)];
    const said = std.mem.trim(u8, x.text, " \n");
    const all = if (x.source.len > 0) f.a.print("{s} ({s})", .{ said, x.source }) else said;
    var it = std.mem.splitScalar(u8, all, '\n');
    while (it.next()) |l| if (l.len > 0) f.prose(l, 0, .ui);
}

const Look = struct { gui.Sym, syntax.Kind, []const u8 };
/// An icon and a colour for each kind of completion, and a letter for
/// terminals without pictures.
pub fn lookOf(kind: i64) Look {
    return switch (kind) {
        2, 3 => .{ .function, .func, "ƒ" },
        4 => .{ .function, .type, "ƒ" },
        5, 10 => .{ .tag, .property, "p" },
        6 => .{ .variable, .variable, "x" },
        7, 22 => .{ .box, .type, "T" },
        8 => .{ .blocks, .type, "I" },
        9 => .{ .package, .variable, "m" },
        17 => .{ .file, .string, "m" },
        19 => .{ .folder, .string, "m" },
        13 => .{ .list, .type, "E" },
        20 => .{ .list, .constant, "e" },
        12, 21 => .{ .pi, .constant, "c" },
        14 => .{ .key, .keyword, "k" },
        15 => .{ .snippet, .string, "s" },
        else => .{ .text, .text, "·" },
    };
}

/// The colour of a suggestion's name: that of the same name in the code.
/// Servers call a module a type, say, and an argument a constant.
pub fn inkOf(kind: i64, lang: *const syntax.Lang, label: []const u8) syntax.Kind {
    var kinds: [100]syntax.Kind = undefined;
    const t = label[0..@min(label.len, kinds.len)];
    if (t.len == 0) return .text;
    _ = syntax.line(lang, .{}, t, &kinds);
    const known = kinds[0];
    const first = std.mem.trimStart(u8, t, "_");
    const small = first.len > 0 and std.ascii.isLower(first[0]);
    return switch (kind) {
        // These stand for more than a name.
        15, 17, 19 => .text,
        14 => if (known == .type or known == .constant) known else .keyword,
        7, 21, 22 => if (small and known != .type and known != .constant) .variable else lookOf(kind)[1],
        else => lookOf(kind)[1],
    };
}
pub fn oneLine(a: *App, s: []const u8) []const u8 {
    const out = a.frame.allocator().dupe(u8, s[0..@min(s.len, 160)]) catch return "";
    for (out) |*c| if (c.* < ' ') {
        c.* = ' ';
    };
    return out;
}

/// A label with the letters that were typed in bold.
fn marked(a: *App, r: Rect, size: f32, color: Color, label: []const u8, word: []const u8) f32 {
    var x = r.x;
    var i: usize = 0;
    var q: usize = 0;
    // Prefer the letters in a row, as the ranking does.
    const whole_at = if (word.len > 0) std.ascii.findIgnoreCase(label, word) else null;
    while (i < label.len and x < r.right()) {
        var on = false;
        var j = i;
        while (j < label.len) {
            const n = term.decodeChar(label[j..]).len;
            const hit = if (whole_at) |w| j >= w and j < w + word.len else q < word.len and std.ascii.toLower(label[j]) == std.ascii.toLower(word[q]);
            if (j == i) on = hit else if (hit != on) break;
            if (hit) q += 1;
            j += n;
        }
        x += a.g.text(a, if (on) .strong else .code, size, .{ .x = x, .y = r.y, .w = r.right() - x, .h = r.h }, .left, color, label[i..j]);
        i = j;
    }
    return x - r.x;
}

/// The suggestions at the cursor, in the measures of Zed's list.
fn drawList(a: *App) void {
    const c = &a.intel.comp.?;
    const d = a.doc() orelse return;
    const at = cellOf(a, d, d.main().head) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const size = a.codeSize() orelse window.textSize(a);
    const quiet = f.tree.name;
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const rh = @round(size * 1.625);
    const px = @round(size / 3);
    const py = @round(size / 5);
    const x0 = a.p.text.x + @as(f32, @floatFromInt(at[0])) * a.p.text.cw;
    const y0 = a.p.text.y + @as(f32, @floatFromInt(at[1])) * a.p.text.ch;
    const y1 = y0 + a.p.text.ch;
    const prediction = @import("../zeta/view.zig").completionRow(a, d);
    const extra: f32 = if (prediction != null) rh else 0;
    // Fewer rows where the window is low.
    const fits = @floor((@max(y0, H - y1) - 2 * py - extra - 4) / rh);
    const n = @min(c.items.items.len, 12, @as(usize, @intFromFloat(@max(fits, 3))));
    if (c.row < c.top) c.top = c.row;
    if (c.row >= c.top + n) c.top = c.row + 1 - n;
    c.top = @min(c.top, c.items.items.len - n);
    const w = @round(@min(size * 38.25, W - 8));
    const height = rh * @as(f32, @floatFromInt(n)) + 2 * py;
    const h = height + extra;
    const over = y1 + h > H and y0 >= h;
    const box: Rect = .{
        .x = @round(std.math.clamp(x0, 4, @max(W - w - 4, 4))),
        .y = @round(if (over) y0 - h else @max(@min(y1, H - h - 2), 2)),
        .w = w,
        .h = h,
    };
    const round = 11 * u;
    a.g.surface(a, box, round);
    a.g.hit(box, .{ .intel = .nothing });
    if (prediction) |label| {
        const row: Rect = .{ .x = box.x + px, .y = box.y + height - py, .w = w - 2 * px, .h = rh };
        _ = a.g.text(a, .code, size * 0.86, .{ .x = row.x + px, .y = row.y, .w = row.w - 2 * px, .h = rh }, .left, f.accent, label);
        a.g.hit(row, .{ .cmd = .zeta_accept });
    }
    var tmp: [200]u8 = undefined;
    const word = d.buf.read(c.from, tmp[0..@min(d.main().head -| c.from, tmp.len)]);
    for (c.items.items[c.top..][0..n], c.top..) |it, i| {
        const v = c.list[it.index];
        const q: Rect = .{ .x = box.x + px, .y = box.y + py + rh * @as(f32, @floatFromInt(i - c.top)), .w = w - 2 * px, .h = rh };
        if (i == c.row) a.g.shape(q, 6 * u, f.picked) else if (a.hovered(.{ .intel = .{ .item = i } })) a.g.shape(q, 6 * u, f.pop.mix(f.picked, 0.5));
        a.g.hit(q, .{ .intel = .{ .item = i } });
        const kind = int(get(v, "kind")) orelse 0;
        const look = lookOf(kind);
        const label = str(get(v, "label")) orelse "";
        const ink = a.th.kinds[@backingInt(inkOf(kind, d.lang, label))];
        a.g.sym(a, look[0], .{ .x = q.x + px, .y = q.y, .w = size * 0.8, .h = rh }, @round(size * 0.75), if (kind == 15 or kind == 17 or kind == 19) f.kinds[@backingInt(look[1])] else ink);
        var x = q.x + px + @round(size * 1.2);
        const end = q.right() - px;
        const tags = arr(get(v, "tags"));
        const old = tags.len > 0 and num(tags[0]) == 1;
        const used = marked(a, .{ .x = x, .y = q.y, .w = end - x, .h = rh }, size, if (old) quiet else ink, label, word);
        if (old) a.g.shape(.{ .x = x, .y = @round(q.y + rh / 2), .w = used, .h = 1 }, 0, quiet);
        x += used;
        // Then what it is, right behind the name.
        const more = str(get(get(v, "labelDetails"), "detail")) orelse "";
        if (more.len > 0) x += a.g.text(a, .code, size, .{ .x = x, .y = q.y, .w = end - x, .h = rh }, .left, quiet, oneLine(a, more));
        // "Python object" would read like a name.
        const note = if (c.server == null) "" else sideNote(a, v);
        x += a.g.width(.code, size, " ");
        // Not when there is only room for the dots.
        if (note.len > 0 and end - x > 2 * size) _ = a.g.text(a, .code, size, .{ .x = x, .y = q.y, .w = end - x, .h = rh }, .left, quiet, note);
    }
    if (c.items.items.len > n) {
        const total: f32 = @floatFromInt(c.items.items.len);
        const track = height - 2 * round;
        const long = @max(track * @as(f32, @floatFromInt(n)) / total, 20 * u);
        const way = @as(f32, @floatFromInt(c.top)) / @as(f32, @floatFromInt(c.items.items.len - n));
        a.g.shape(.{ .x = box.right() - 6 * u, .y = box.y + round + (track - long) * way, .w = 4 * u, .h = long }, 2 * u, f.pop.mix(f.fg, 0.25));
    }

    // What the chosen one is about: at the right, or else below or above.
    c.side.w = 0;
    var doc: std.ArrayList(u8) = .empty;
    contents(a.frame.allocator(), get(c.entry(c.items.items[c.row].index), "documentation"), &doc) catch return;
    if (std.mem.trim(u8, doc.items, " \n").len == 0) return;
    const gap = 5 * u;
    const pad = 9 * u;
    const right = W - box.right() - gap - 4;
    const beyond = right >= 260 * u;
    const widest = if (beyond) @min(right, 28 * size) else w;
    var flow: Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = widest - 2 * pad, .h = 0 }, .y = 0, .size = size, .dry = true, .fg = f.fg, .dim = f.dim };
    flow.markdown(doc.items, d.lang);
    flow.r.w = @min(@ceil(flow.far) + 1, flow.r.w);
    flow.y = 0;
    flow.markdown(doc.items, d.lang);
    const full = @round(flow.y + 2 * py);
    var side: Rect = .{ .x = box.right() + gap, .y = box.y, .w = @round(flow.r.w + 2 * pad), .h = 0 };
    if (beyond) {
        // As tall as the longest list, whatever this one has.
        side.h = @min(full, rh * 12 + 2 * py, H - 4);
        side.y = @max(@min(if (over) box.bottom() - side.h else box.y, H - side.h - 2), 2);
    } else {
        const below = H - @max(box.bottom(), y1) - gap - 2;
        const above = @min(box.y, y0) - gap - 2;
        const under = below >= @min(full, 4 * rh) or below >= above;
        side.h = @min(full, rh * 12 + 2 * py, if (under) below else above);
        if (side.h < 2 * rh and side.h < full) return;
        side.x = box.x;
        side.y = if (under) @max(box.bottom(), y1) + gap else @min(box.y, y0) - gap - side.h;
    }
    side.h = @round(side.h);
    side.y = @round(side.y);
    c.side = side;
    c.scroll = std.math.clamp(c.scroll, 0, @max(full - side.h, 0));
    a.g.surface(a, side, round);
    a.g.hit(side, .{ .intel = .nothing });
    a.g.clip = side.inset(2);
    flow.dry = false;
    flow.r.x = side.x + pad;
    flow.y = @round(side.y + py - c.scroll);
    flow.markdown(doc.items, d.lang);
    a.g.clip = gui.everywhere;
    if (full > side.h + 2) {
        const track = side.h - 2 * round;
        a.g.shape(.{ .x = side.right() - 6 * u, .y = side.y + round + track * c.scroll / full, .w = 4 * u, .h = track * side.h / full }, 2 * u, f.pop.mix(f.fg, 0.25));
    }
}
/// Where an entry comes from, or else its type.
fn sideNote(a: *App, v: Value) []const u8 {
    return oneLine(a, str(get(get(v, "labelDetails"), "description")) orelse str(get(v, "detail")) orelse "");
}

/// The call around the cursor, with the parameter that is next in colour.
fn drawSig(a: *App) void {
    const c = &a.intel.sig.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const most = @min(640 * u, W - 40 * u);
    const cw = a.g.width(.code, size, "0");
    const rh = @round(size * 1.55);
    const cols: usize = @intFromFloat(@max(@floor(most / cw), 10));
    // Broken after commas when it is long.
    const Line = struct { lo: usize, hi: usize };
    var lines: std.ArrayList(Line) = .empty;
    const al = a.frame.allocator();
    var from: usize = 0;
    while (from < c.text.len and lines.items.len < 8) {
        var end = from;
        var good: usize = 0;
        while (end < c.text.len and c.text[end] != '\n' and term.width(c.text[from..end]) < cols) {
            end += term.decodeChar(c.text[end..]).len;
            if (c.text[end - 1] == ' ' or c.text[end - 1] == ',') good = end;
        }
        if (end < c.text.len and c.text[end] != '\n' and good > from) end = good;
        lines.append(al, .{ .lo = from, .hi = end }) catch return;
        from = if (end < c.text.len and c.text[end] == '\n') end + 1 else end;
    }
    var w: f32 = 0;
    for (lines.items) |l| w = @max(w, a.g.width(.code, size, c.text[l.lo..l.hi]));
    const about = std.mem.trim(u8, c.about, " \n");
    if (about.len > 0) w = @max(w, @min(most, 380 * u));
    var flow: Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = w + 2, .h = 0 }, .y = 0, .size = size * 0.92, .dry = true, .fg = f.pop.mix(f.fg, 0.85), .dim = f.dim };
    if (about.len > 0) flow.markdown(about, d.lang);
    const h = @round(rh * @as(f32, @floatFromInt(lines.items.len)) + @min(flow.y, 120 * u) + (if (about.len > 0) 24 * u else 14 * u));
    const box = beside(a, at, @round(w + 28 * u), h, true);
    a.g.surface(a, box, 11 * u);
    a.g.hit(box, .{ .intel = .nothing });
    for (lines.items, 0..) |l, i| {
        var x = box.x + 14 * u;
        const y = box.y + 7 * u + rh * @as(f32, @floatFromInt(i));
        const lo = std.math.clamp(c.lo, l.lo, l.hi);
        const hi = std.math.clamp(c.hi, lo, l.hi);
        if (hi > lo) {
            const bx = x + a.g.width(.code, size, c.text[l.lo..lo]);
            a.g.shape(.{ .x = bx - 2 * u, .y = y + 2 * u, .w = a.g.width(.code, size, c.text[lo..hi]) + 4 * u, .h = rh - 4 * u }, 3 * u, f.pop.mix(f.accent, 0.24));
        }
        for ([_][]const u8{ c.text[l.lo..lo], c.text[lo..hi], c.text[hi..l.hi] }, 0..) |s, k| if (s.len > 0) {
            x += a.g.text(a, .code, size, .{ .x = x, .y = y, .w = box.right() - x, .h = rh }, .left, if (k == 1) f.fg else f.pop.mix(f.fg, 0.7), s);
        };
    }
    if (about.len > 0) {
        const y = box.y + 11 * u + rh * @as(f32, @floatFromInt(lines.items.len));
        a.g.shape(.{ .x = box.x + 1, .y = @round(y), .w = box.w - 2, .h = 1 }, 0, f.border);
        a.g.clip = box.inset(3);
        flow.dry = false;
        flow.r.x = box.x + 14 * u;
        flow.y = @round(y + 5 * u);
        flow.markdown(about, d.lang);
        a.g.clip = gui.everywhere;
    }
}

fn drawFixes(a: *App) void {
    const c = &a.intel.fixes.?;
    const d = a.doc() orelse return;
    if (d.uid != c.doc) return;
    const at = cellOf(a, d, c.pos) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const rh = @round(30 * u);
    const n = @min(c.list.items.len, 12);
    const top = @min(c.row -| (n - 1), c.list.items.len - n);
    var w: f32 = 220 * u;
    for (c.list.items) |x| w = @max(w, a.g.width(.ui, size, x.title) + 50 * u);
    w = @round(@min(w, 560 * u));
    const box = beside(a, at, w, rh * @as(f32, @floatFromInt(n)) + 10 * u, false);
    a.g.surface(a, box, 11 * u);
    a.g.hit(box, .{ .intel = .nothing });
    for (c.list.items[top..][0..n], top..) |x, i| {
        const q: Rect = .{ .x = box.x + 5 * u, .y = box.y + 5 * u + rh * @as(f32, @floatFromInt(i - top)), .w = w - 10 * u, .h = rh };
        const act: ui.Act = .{ .intel = .{ .fix = i } };
        if (i == c.row) a.g.shape(q, 6 * u, f.picked) else if (a.hovered(act)) a.g.shape(q, 6 * u, f.pop.mix(f.picked, 0.5));
        a.g.hit(q, act);
        const quick = std.mem.startsWith(u8, str(get(x.value, "kind")) orelse "quickfix", "quickfix");
        a.g.sym(a, if (quick) .bulb else .pencil, .{ .x = q.x + 7 * u, .y = q.y, .w = 18 * u, .h = rh }, 16 * u, if (quick) f.warn else f.dim);
        _ = a.g.text(a, .ui, size, .{ .x = q.x + 34 * u, .y = q.y, .w = q.w - 42 * u, .h = rh }, .left, if (i == c.row) f.fg else f.pop.mix(f.fg, 0.88), x.title);
    }
}

test inkOf {
    const t = std.testing;
    const zig = syntax.detect("a.zig", "");
    const py = syntax.detect("a.py", "");
    for ([_]struct { i64, *const syntax.Lang, []const u8, syntax.Kind }{
        .{ 22, zig, "ArrayList", .type },
        .{ 22, zig, "mem", .variable },
        .{ 21, zig, "init", .variable },
        .{ 21, zig, "MAX", .constant },
        .{ 3, zig, "main", .func },
        .{ 14, zig, "inline", .keyword },
        .{ 14, zig, "c_int", .type },
        .{ 7, py, "int", .type },
        .{ 7, py, "limit", .variable },
        .{ 15, zig, "print", .text },
    }) |x| try t.expectEqual(x[3], inkOf(x[0], x[1], x[2]));
}
