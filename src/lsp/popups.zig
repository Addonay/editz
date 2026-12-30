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
const levelColor = @import("problems.zig").levelColor;
const drawMenu = @import("servers.zig").drawMenu;

pub fn draw(a: *App) void {
    const st = &a.intel;
    st.card_box = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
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

fn drawCard(a: *App) void {
    const st = &a.intel;
    const c = &st.card.?;
    const d = cardDoc(a) orelse return;
    const aim: Aim = .at(a, d);
    defer aim.back();
    const at = cellOf(a, d, c.lo) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const pad = 14 * u;
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    // As wide as the text needs, within reason.
    const most = @min(660 * u, W - 8 - 2 * pad);
    var flow: Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = most, .h = 0 }, .y = 0, .size = window.textSize(a), .dry = true, .fg = f.pop.mix(f.fg, 0.88), .dim = f.dim };
    cardBody(&flow, d, c);
    const w = @min(@ceil(flow.far) + 1, most);
    flow.r.w = w;
    flow.y = 0;
    cardBody(&flow, d, c);
    const full = flow.y;
    if (full < 1) return;
    const h = @round(@min(full + 2 * pad * 0.8, H * 0.45));
    // Right at the word, above it if there is room, as in Zed.
    var before: usize = 0;
    for (d.hints.items) |x| if (x.pos == c.lo) {
        before += x.width;
    };
    const word_x = a.p.text.x + @as(f32, @floatFromInt(at[0] + @as(i32, @intCast(before)))) * a.p.text.cw;
    const word_y = a.p.text.y + @as(f32, @floatFromInt(at[1])) * a.p.text.ch;
    const view = a.px(a.p.box);
    const under = word_y - h < view.y;
    const box: Rect = .{ .x = @round(std.math.clamp(word_x, 4, @max(W - w - 2 * pad - 8, 4))), .y = @round(if (under) @min(word_y + a.p.text.ch, @max(H - h - 2, 2)) else word_y - h), .w = w + 2 * pad, .h = h };
    st.card_box = box;
    a.g.surface(a, box, 8 * u);
    a.g.hit(box, .{ .intel = .card });
    c.scroll = @min(c.scroll, @max(full + 1.6 * pad - h, 0));
    a.g.clip = box.inset(2);
    flow.dry = false;
    flow.r.x = box.x + pad;
    flow.y = @round(box.y + pad * 0.8 - c.scroll);
    cardBody(&flow, d, c);
    a.g.clip = gui.everywhere;
    if (full + 1.6 * pad > h + 2) {
        const k = h / (full + 1.6 * pad);
        a.g.shape(.{ .x = box.right() - 6 * u, .y = box.y + 4 * u + (h - 8 * u) * (c.scroll / (full + 1.6 * pad)), .w = 3 * u, .h = (h - 8 * u) * k }, 1.5 * u, f.pop.mix(f.fg, 0.25));
    }
}
fn cardBody(f: *Flow, d: *Doc, c: *const Card) void {
    const a = f.a;
    var any = false;
    for (d.diags.items) |x| {
        if (x.lo > c.hi or x.hi < c.lo) continue;
        any = true;
        const u = window.unit(a);
        if (!f.dry) a.g.sym(a, if (x.level == 1) .failure else if (x.level == 2) .warning else .info, .{ .x = f.r.x, .y = f.y, .w = 17 * u, .h = f.size * 1.55 }, 16 * u, levelColor(a, x.level));
        const sw = a.g.width(.ui, f.size * 0.86, x.source);
        if (!f.dry) _ = a.g.text(a, .ui, f.size * 0.86, .{ .x = f.r.right() - sw - 1, .y = f.y, .w = sw + 2, .h = f.size * 1.55 }, .left, f.dim, x.source);
        const r = f.r;
        const far = f.far;
        f.far = 0;
        f.r = .{ .x = r.x + 24 * u, .y = r.y, .w = r.w - 34 * u - sw, .h = r.h };
        var it = std.mem.splitScalar(u8, x.text, '\n');
        while (it.next()) |l| if (l.len > 0) f.prose(l, 0, .ui);
        f.r = r;
        f.far = @max(far, f.far + 10 * u + sw + 1);
        f.y += f.size * 0.3;
    }
    if (std.mem.trim(u8, c.text, " \n").len == 0) return;
    if (any) {
        if (!f.dry) a.g.shape(.{ .x = f.r.x, .y = f.y + f.size * 0.2, .w = f.r.w, .h = 1 }, 0, a.th.border);
        f.y += f.size * 0.8;
    }
    f.markdown(c.text, d.lang);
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
        9 => .{ .package, .string, "m" },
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

pub fn oneLine(a: *App, s: []const u8) []const u8 {
    const out = a.frame.allocator().dupe(u8, s[0..@min(s.len, 160)]) catch return "";
    for (out) |*c| if (c.* < ' ') {
        c.* = ' ';
    };
    return out;
}

/// A label with the letters that were typed standing out.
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
        x += a.g.text(a, .code, size, .{ .x = x, .y = r.y, .w = r.right() - x, .h = r.h }, .left, if (on) a.th.accent else color, label[i..j]);
        i = j;
    }
    return x - r.x;
}

fn drawList(a: *App) void {
    const c = &a.intel.comp.?;
    const d = a.doc() orelse return;
    const at = cellOf(a, d, c.from) orelse return;
    const f = a.th;
    const u = window.unit(a);
    const size = window.textSize(a);
    const small = size * 0.86;
    const quiet = f.pop.mix(f.fg, 0.6);
    const rh = @round(28 * u);
    const n = @min(c.items.items.len, 11);
    if (c.row < c.top) c.top = c.row;
    if (c.row >= c.top + n) c.top = c.row + 1 - n;
    c.top = @min(c.top, c.items.items.len - n);
    var w: f32 = 260 * u;
    for (c.items.items[c.top..][0..n]) |i| {
        const v = c.list[i.index];
        w = @max(w, a.g.width(.code, size, str(get(v, "label")) orelse "") + @min(a.g.width(.code, small, sideNote(a, v)), 220 * u) + 72 * u);
    }
    w = @round(@min(w, 540 * u));
    const prediction = @import("../zeta/view.zig").completionRow(a, d);
    const height = rh * @as(f32, @floatFromInt(n)) + 10 * u;
    const box = beside(a, at, w, height + (if (prediction != null) rh else 0), false);
    a.g.surface(a, box, 7 * u);
    a.g.hit(box, .{ .intel = .nothing });
    if (prediction) |label| {
        const row: Rect = .{ .x = box.x + 5 * u, .y = box.y + height - 5 * u, .w = w - 10 * u, .h = rh };
        _ = a.g.text(a, .code, small, row.inset(4 * u), .left, f.accent, label);
        a.g.hit(row, .{ .cmd = .zeta_accept });
    }
    var tmp: [200]u8 = undefined;
    const word = d.buf.read(c.from, tmp[0..@min(d.main().head -| c.from, tmp.len)]);
    for (c.items.items[c.top..][0..n], c.top..) |it, i| {
        const v = c.list[it.index];
        const q: Rect = .{ .x = box.x + 5 * u, .y = box.y + 5 * u + rh * @as(f32, @floatFromInt(i - c.top)), .w = w - 10 * u, .h = rh };
        const on = i == c.row;
        if (on) a.g.shape(q, 5 * u, f.pop.mix(f.accent, 0.24)) else if (a.hovered(.{ .intel = .{ .item = i } })) a.g.shape(q, 5 * u, f.pop.mix(f.fg, 0.07));
        a.g.hit(q, .{ .intel = .{ .item = i } });
        const look = lookOf(int(get(v, "kind")) orelse 0);
        a.g.sym(a, look[0], .{ .x = q.x + 6 * u, .y = q.y, .w = 18 * u, .h = rh }, 16 * u, f.kinds[@backingInt(look[1])]);
        const x = q.x + 31 * u;
        const label = str(get(v, "label")) orelse "";
        const more = str(get(get(v, "labelDetails"), "detail")) orelse "";
        const tags = arr(get(v, "tags"));
        const old = tags.len > 0 and num(tags[0]) == 1;
        var used = marked(a, .{ .x = x, .y = q.y, .w = q.right() - x - 6 * u, .h = rh }, size, if (old) quiet else if (on) f.fg else f.pop.mix(f.fg, 0.88), label, word);
        if (old) a.g.shape(.{ .x = x, .y = @round(q.y + rh / 2), .w = used, .h = 1 }, 0, quiet);
        if (more.len > 0) used += a.g.text(a, .code, size, .{ .x = x + used, .y = q.y, .w = q.right() - x - used - 6 * u, .h = rh }, .left, quiet, oneLine(a, more));
        const note = sideNote(a, v);
        if (note.len > 0) _ = a.g.text(a, .code, small, .{ .x = x + used + 18 * u, .y = q.y, .w = q.right() - x - used - 26 * u, .h = rh }, .right, quiet, note);
    }
    if (c.items.items.len > n) {
        const total: f32 = @floatFromInt(c.items.items.len);
        const track = box.h - 12 * u;
        a.g.shape(.{ .x = box.right() - 5 * u, .y = box.y + 6 * u + track * @as(f32, @floatFromInt(c.top)) / total, .w = 3 * u, .h = @max(track * @as(f32, @floatFromInt(n)) / total, 12 * u) }, 1.5 * u, f.pop.mix(f.fg, 0.28));
    }
    // What the chosen one is about, beside the list.
    c.side.w = 0;
    const v = c.entry(c.items.items[c.row].index);
    var doc: std.ArrayList(u8) = .empty;
    contents(a.frame.allocator(), get(v, "documentation"), &doc) catch return;
    const detail = str(get(v, "detail")) orelse "";
    if (std.mem.trim(u8, doc.items, " \n").len == 0 and a.g.width(.code, small, detail) < 190 * u) return;
    const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
    const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
    const pw = @min(440 * u, @max(W - box.right() - 14 * u, box.x - 14 * u));
    if (pw < 220 * u) return;
    const x = if (box.right() + 6 * u + pw < W) box.right() + 6 * u else box.x - 6 * u - pw;
    var flow: Flow = .{ .a = a, .r = .{ .x = x + 14 * u, .y = 0, .w = pw - 28 * u, .h = 0 }, .y = 0, .size = size * 0.94, .dry = true, .fg = f.pop.mix(f.fg, 0.88), .dim = quiet };
    listBody(&flow, d, detail, doc.items);
    const full = flow.y + 22 * u;
    const h = @round(@min(full, @min(@max(box.h, 320 * u), H - box.y - 4)));
    const side: Rect = .{ .x = x, .y = box.y, .w = pw, .h = h };
    c.side = side;
    c.scroll = std.math.clamp(c.scroll, 0, @max(full - h, 0));
    a.g.surface(a, side, 7 * u);
    a.g.hit(side, .{ .intel = .nothing });
    a.g.clip = side.inset(2);
    flow.dry = false;
    flow.y = @round(side.y + 10 * u - c.scroll);
    listBody(&flow, d, detail, doc.items);
    a.g.clip = gui.everywhere;
    if (full > h + 1) a.g.shape(.{ .x = side.right() - 5 * u, .y = side.y + 4 * u + (h - 8 * u) * c.scroll / full, .w = 3 * u, .h = (h - 8 * u) * h / full }, 1.5 * u, f.pop.mix(f.fg, 0.28));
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
    a.g.surface(a, box, 7 * u);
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
    a.g.surface(a, box, 7 * u);
    a.g.hit(box, .{ .intel = .nothing });
    for (c.list.items[top..][0..n], top..) |x, i| {
        const q: Rect = .{ .x = box.x + 5 * u, .y = box.y + 5 * u + rh * @as(f32, @floatFromInt(i - top)), .w = w - 10 * u, .h = rh };
        const act: ui.Act = .{ .intel = .{ .fix = i } };
        if (i == c.row) a.g.shape(q, 5 * u, f.pop.mix(f.accent, 0.24)) else if (a.hovered(act)) a.g.shape(q, 5 * u, f.pop.mix(f.fg, 0.07));
        a.g.hit(q, act);
        const quick = std.mem.startsWith(u8, str(get(x.value, "kind")) orelse "quickfix", "quickfix");
        a.g.sym(a, if (quick) .bulb else .pencil, .{ .x = q.x + 7 * u, .y = q.y, .w = 18 * u, .h = rh }, 16 * u, if (quick) f.warn else f.dim);
        _ = a.g.text(a, .ui, size, .{ .x = q.x + 34 * u, .y = q.y, .w = q.w - 42 * u, .h = rh }, .left, if (i == c.row) f.fg else f.pop.mix(f.fg, 0.88), x.title);
    }
}
fn listBody(f: *Flow, d: *Doc, detail: []const u8, doc: []const u8) void {
    if (detail.len > 0) {
        f.code(d.lang, detail);
        f.y += f.size * 0.5;
    }
    f.markdown(doc, d.lang);
}
