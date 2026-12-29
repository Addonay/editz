//! Pages in real fonts, for the preview.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const canvas = @import("../screen/canvas.zig");
const gui = @import("../screen/gui.zig");
const pictures = @import("pictures.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Color = canvas.Color;
const Rect = canvas.Rect;

const Alert = @import("blocks.zig").Alert;
const Align = @import("blocks.zig").Align;
const Block = @import("blocks.zig").Block;
const Mark = @import("blocks.zig").Mark;
const Span = @import("blocks.zig").Span;
const plain = @import("blocks.zig").plain;
const nextWord = @import("cells.zig").nextWord;
const embedded = @import("page.zig").embedded;
const remote = @import("markdown.zig").remote;

pub const Piece = struct {
    r: Rect,
    what: union(enum) {
        text: struct { face: gui.FaceName, size: f32, color: Color, s: []const u8, strike: bool = false, at: ?usize = null },
        shape: struct { color: Color, radius: f32 = 0 },
        shot: pictures.Source,
        sym: struct { s: gui.Sym, color: Color },
        link: []const u8,
    },
    /// The code that it slides sideways with.
    code: ?usize = null,
};
/// A piece of code on the page.
pub const Code = struct {
    box: Rect,
    text: []const u8,
    lang: []const u8,
    /// How wide its longest line is, and the room for it.
    wide: f32,
    room: f32,
    /// The name of the language is not in the way.
    named: bool,
    /// Its first line, below the top of the box.
    line: [2]f32,
};
/// Where a line of the source is on the page.
pub const Place = struct { line: f32, y: f32 };
pub const Anchor = struct { name: []const u8, y: f32 };

pub const Layout = struct {
    a: *App,
    al: Allocator,
    out: std.ArrayList(Piece) = .empty,
    links: std.ArrayList([]const u8) = .empty,
    anchors: std.ArrayList(Anchor) = .empty,
    /// All that can be selected, as one text.
    text: std.ArrayList(u8) = .empty,
    codes: std.ArrayList(Code) = .empty,
    places: std.ArrayList(Place) = .empty,
    dir: []const u8,
    size: f32,
    x: f32,
    w: f32,
    y: f32,
    /// The end of the block before.
    bottom: f32 = 0,

    pub fn add(l: *Layout, p: Piece) !void {
        try l.out.append(l.al, p);
    }
    fn shape(l: *Layout, r: Rect, radius: f32, color: Color) !void {
        try l.add(.{ .r = r, .what = .{ .shape = .{ .color = color, .radius = radius } } });
    }

    fn faceOf(m: Mark, strong: bool) gui.FaceName {
        return if (m.code) .mono else if (m.bold or strong) .bold else if (m.italic) .slant else .ui;
    }

    pub fn tintOf(f: @import("../screen/theme.zig").Theme, x: Alert) Color {
        return switch (x) {
            .none => f.bg.mix(f.fg, 0.25),
            .note => f.accent,
            .tip => f.kinds[@backingInt(syntax.Kind.string)],
            .important => f.kinds[@backingInt(syntax.Kind.keyword)],
            .warning => f.kinds[@backingInt(syntax.Kind.type)],
            .caution => f.failure,
        };
    }

    fn sizeIn(m: Mark, size: f32) f32 {
        return if (m.raised or m.lowered) size * 0.72 else if (m.code) size * 0.94 else size;
    }

    /// Wrap spans into `r`'s width from its top. Returns the height used.
    fn flow(l: *Layout, spans: []const Span, r: Rect, size: f32, lh: f32, al: Align, strong: bool, color: Color, draw_it: bool) !f32 {
        const g = &l.a.g;
        const Bit = struct { s: []const u8, span: usize, x: f32, w: f32 };
        var bits: std.ArrayList(Bit) = .empty;
        var x: f32 = 0;
        var y: f32 = 0;
        const Done = struct {
            fn line(q: *Layout, sp: []const Span, bs: []const Bit, base: []const usize, at: Rect, y0: f32, sz: f32, h: f32, side: Align, st: bool, c: Color) !void {
                if (bs.len == 0) return;
                const last = bs[bs.len - 1];
                const used = last.x + last.w;
                const dx = switch (side) {
                    .left => 0,
                    .center => @max((at.w - used) / 2, 0),
                    .right => @max(at.w - used, 0),
                };
                // Neighbours with one style are drawn together.
                var i: usize = 0;
                while (i < bs.len) {
                    var j = i + 1;
                    while (j < bs.len and bs[j].span == bs[i].span) j += 1;
                    const s = sp[bs[i].span];
                    const off = base[bs[i].span] + @intFromPtr(bs[i].s.ptr) - @intFromPtr(s.text.ptr);
                    const text = s.text[@intFromPtr(bs[i].s.ptr) - @intFromPtr(s.text.ptr) .. @intFromPtr(bs[j - 1].s.ptr) - @intFromPtr(s.text.ptr) + bs[j - 1].s.len];
                    const w = bs[j - 1].x + bs[j - 1].w - bs[i].x;
                    const box: Rect = .{ .x = at.x + dx + bs[i].x, .y = at.y + y0, .w = w, .h = h };
                    const th = q.a.th;
                    const link = s.href.len > 0;
                    if (s.mark.marked) try q.shape(.{ .x = box.x - 1, .y = box.y + h * 0.13, .w = w + 2, .h = h * 0.74 }, sz * 0.15, th.bg.mix(th.kinds[@backingInt(syntax.Kind.type)], 0.35));
                    if (s.mark.code) try q.shape(.{ .x = box.x, .y = box.y + h * 0.13, .w = w, .h = h * 0.74 }, sz * 0.25, th.bg.mix(th.fg, 0.13));
                    const inset: f32 = if (s.mark.code) sz * 0.28 else 0;
                    const ink = if (link) th.accent else if (s.mark.code) th.fg.mix(th.kinds[@backingInt(syntax.Kind.string)], 0.4) else c;
                    try q.add(.{ .r = .{ .x = box.x + inset, .y = box.y + if (s.mark.raised) -h * 0.17 else if (s.mark.lowered) h * 0.13 else @as(f32, 0), .w = w + 4, .h = h }, .what = .{ .text = .{ .face = faceOf(s.mark, st), .size = sizeIn(s.mark, sz), .color = ink, .s = text, .strike = s.mark.strike, .at = off } } });
                    if (link) {
                        try q.add(.{ .r = box, .what = .{ .link = s.href } });
                    }
                    i = j;
                }
            }
        };
        const base = try l.al.alloc(usize, if (draw_it) spans.len else 0);
        if (draw_it) for (spans, base) |s, *b| {
            b.* = l.text.items.len;
            try l.text.appendSlice(l.al, s.text);
        };
        for (spans, 0..) |s, n| {
            const face = faceOf(s.mark, strong);
            const sz = sizeIn(s.mark, size);
            const pad: f32 = if (s.mark.code) size * 0.56 else 0;
            var i: usize = 0;
            while (i < s.text.len) {
                if (s.text[i] == '\n') {
                    if (draw_it) try Done.line(l, spans, bits.items, base, r, y, size, lh, al, strong, color);
                    bits.clearRetainingCapacity();
                    x = 0;
                    y += lh;
                    i += 1;
                    continue;
                }
                const j = nextWord(s.text, i);
                var word = s.text[i..j];
                const bare = std.mem.trimEnd(u8, word, " ");
                const edge: f32 = if (i == 0 or j == s.text.len) pad else 0;
                if (x > 0 and x + g.width(face, sz, bare) + edge > r.w) {
                    if (draw_it) try Done.line(l, spans, bits.items, base, r, y, size, lh, al, strong, color);
                    bits.clearRetainingCapacity();
                    x = 0;
                    y += lh;
                }
                i = j;
                if (x == 0) {
                    if (bare.len == 0) continue;
                    // Longer than a whole line: break it anywhere.
                    if (g.width(face, sz, bare) > r.w) {
                        const fits = @max(g.faces.getPtr(face).fit(sz, bare, r.w), term.decodeChar(bare).len);
                        if (fits < bare.len) {
                            i = i - word.len + fits;
                            word = word[0..fits];
                        }
                    }
                }
                const start = bits.items.len == 0 or bits.items[bits.items.len - 1].span != n;
                const w = g.width(face, sz, word) + (if (start) pad / 2 else 0) + (if (i == s.text.len) pad / 2 else 0);
                try bits.append(l.al, .{ .s = word, .span = n, .x = x, .w = w });
                x += w;
            }
        }
        if (bits.items.len > 0) {
            if (draw_it) try Done.line(l, spans, bits.items, base, r, y, size, lh, al, strong, color);
            y += lh;
        }
        return y;
    }

    fn code(l: *Layout, b: Block, x: f32, w: f32) !void {
        const f = l.a.th;
        const g = &l.a.g;
        const size = l.size * 0.94;
        const lh = @round(size * 1.55);
        const pad = l.size * 0.85;
        const lang = syntax.byName(b.lang);
        const id = l.codes.items.len;
        const cell = g.width(.mono, size, " ");
        var n: f32 = 0;
        var it = std.mem.splitScalar(u8, b.text, '\n');
        while (it.next()) |_| n += 1;
        var box: Rect = .{ .x = x, .y = l.y, .w = w, .h = @round(n * lh + 2 * pad * 0.8) };
        const frame = l.out.items.len;
        try l.shape(box, l.size * 0.4, f.bg.mix(f.fg, 0.17));
        try l.shape(box, l.size * 0.4, f.bg.mix(f.fg, 0.075));
        var y = l.y + pad * 0.8;
        var wide: f32 = 0;
        var first: f32 = 0;
        var state: syntax.State = .{};
        it.reset();
        while (it.next()) |raw| : (y += lh) {
            const base = l.text.items.len;
            const text = std.mem.trimEnd(u8, raw, "\r");
            try l.text.appendSlice(l.al, text);
            if (it.peek() != null) try l.text.append(l.al, '\n');
            const kinds = try l.al.alloc(syntax.Kind, text.len);
            // Nobody needs the colours of data in one huge line.
            if (text.len <= 20_000) state = syntax.line(lang, state, text, kinds) else @memset(kinds, .text);
            var i: usize = 0;
            var px: f32 = 0;
            while (i < text.len) {
                var j = i + 1;
                // Short pieces, as only what can be seen is drawn.
                if (text[i] != '\t') while (j < text.len and kinds[j] == kinds[i] and text[j] != '\t' and (j - i < 400 or text[j] & 0xc0 == 0x80)) {
                    j += 1;
                };
                const st = l.a.codeStyle(kinds[i]);
                const face: gui.FaceName = if (st.italic) .italic else .mono;
                const tw = if (text[i] == '\t') blk: {
                    const col = @round(px / cell);
                    break :blk (4 - @mod(col, 4)) * cell;
                } else g.width(face, size, text[i..j]);
                try l.add(.{ .r = .{ .x = x + pad + px, .y = y, .w = tw + 4, .h = lh }, .code = id, .what = .{ .text = .{ .face = face, .size = size, .color = if (kinds[i] == .text) f.fg else st.fg, .s = text[i..j], .at = base + i } } });
                px += tw;
                i = j;
            }
            wide = @max(wide, px);
            if (y == l.y + pad * 0.8) first = px;
        }
        const room = w - 2 * pad;
        const label = g.width(.ui, l.size * 0.78, b.lang) + l.size * 2;
        // Room for the bar that moves long lines.
        if (wide > room) {
            box.h += @round(l.size * 0.45);
            // The end of a line can be moved out from under the button.
            wide += label + l.size * 5;
        }
        l.out.items[frame].r = box;
        l.out.items[frame + 1].r = box.inset(1);
        try l.codes.append(l.al, .{ .box = box, .text = b.text, .lang = b.lang, .wide = wide, .room = room, .named = b.lang.len > 0 and first + label < room, .line = .{ pad * 0.8, lh } });
        l.y = box.bottom();
    }

    fn table(l: *Layout, b: Block, x0: f32, room: f32) !void {
        const f = l.a.th;
        const n = b.rows[0].cells.len;
        if (n == 0) return;
        const pad = l.size * 0.7;
        const lh = @round(l.size * 1.5);
        const wide = try l.al.alloc(f32, n);
        @memset(wide, l.size);
        for (b.rows) |r| for (r.cells, wide) |c, *w| {
            var sum: f32 = 0;
            for (c) |s| sum += l.a.g.width(faceOf(s.mark, r.head), l.size, s.text) + @as(f32, if (s.mark.code) l.size * 0.56 else 0);
            w.* = @max(w.*, @ceil(sum + 1));
        };
        var total: f32 = 0;
        for (wide) |w| total += w + 2 * pad;
        if (total > room) {
            // Narrow columns keep what they need; the others share the rest.
            const share = (room - 2 * pad * @as(f32, @floatFromInt(n))) / @as(f32, @floatFromInt(n));
            var spare: f32 = 0;
            var want: f32 = 0;
            for (wide) |w| if (w <= share) {
                spare += share - w;
            } else {
                want += w - share;
            };
            for (wide) |*w| if (w.* > share) {
                w.* = @max(share + spare * (w.* - share) / want, l.size * 2);
            };
            total = 0;
            for (wide) |w| total += w + 2 * pad;
        }
        const x = if (b.center) x0 + @max((room - total) / 2, 0) else x0;
        const top = l.y;
        const line = f.bg.mix(f.fg, 0.16);
        try l.shape(.{ .x = x, .y = top, .w = total, .h = 1 }, 0, line);
        for (b.rows, 0..) |r, i| {
            var h: f32 = lh;
            for (r.cells, wide) |c, w| h = @max(h, try l.flow(c, .{ .x = 0, .y = 0, .w = w, .h = 0 }, l.size, lh, .left, r.head, f.fg, false));
            h += pad * 0.7;
            if (r.head) try l.shape(.{ .x = x + 1, .y = l.y, .w = total - 2, .h = h }, 0, f.bg.mix(f.fg, 0.07));
            if (i > 0) try l.shape(.{ .x = x, .y = l.y, .w = total, .h = 1 }, 0, line);
            var cx = x;
            for (r.cells, wide, 0..) |c, w, k| {
                _ = try l.flow(c, .{ .x = cx + pad, .y = l.y + pad * 0.35, .w = w, .h = h }, l.size, lh, if (k < b.aligns.len) b.aligns[k] else .left, r.head, f.fg, true);
                try l.text.append(l.al, if (k + 1 < r.cells.len) '\t' else '\n');
                cx += w + 2 * pad;
            }
            l.y += h;
        }
        // A thin frame made of four lines.
        const h = l.y - top;
        try l.shape(.{ .x = x, .y = l.y, .w = total, .h = 1 }, 0, line);
        try l.shape(.{ .x = x, .y = top, .w = 1, .h = h }, 0, line);
        try l.shape(.{ .x = x + total - 1, .y = top, .w = 1, .h = h }, 0, line);
        l.y += 1;
    }

    /// Pictures that follow each other share rows, as badges do.
    fn images(l: *Layout, group: []const Block, x: f32, room: f32) !void {
        const f = l.a.th;
        const Item = struct { w: f32, h: f32, src: ?pictures.Source = null, s: []const u8 = "", href: []const u8, faint: bool = false };
        const gap = @round(l.size * 0.35);
        const small = l.size * 1.5;
        var row: std.ArrayList(Item) = .empty;
        for (group, 0..) |b, i| {
            const web = remote(b.text);
            const alt = if (b.lang.len > 0) b.lang else std.fs.path.basename(b.text);
            var it: Item = .{ .w = 0, .h = small, .href = if (b.href.len > 0) b.href else if (web) b.text else "" };
            const src = source(l.a, l.al, l.dir, b.text);
            const shot = if (src) |q| l.a.pics.get(q) else null;
            if (shot != null and shot.?.ready()) {
                const q = shot.?;
                // Drawings follow the size of the text.
                const k = if (q.real == .svg or b.width > 0) @max(l.size / 16, 1) else 1;
                it.w = @round(@min(if (b.width > 0) b.width * k else q.wide * k, room));
                it.h = @max(@round(it.w * q.h / q.w), 1);
                it.src = src;
                it.href = b.href;
            } else {
                const waits = shot != null and !shot.?.failed();
                it.s = if (waits or web) alt else if (src == null) try std.fmt.allocPrint(l.al, "{s} is not there", .{alt}) else try std.fmt.allocPrint(l.al, "Cannot show {s}", .{std.fs.path.basename(b.text)});
                it.faint = waits or !web;
                it.w = @min(l.a.g.width(.ui, l.size * 0.9, it.s) + l.size * 0.8, room);
            }
            try row.append(l.al, it);
            var used: f32 = -gap;
            for (row.items) |q| used += q.w + gap;
            const over = used > room and row.items.len > 1;
            if (over) row.items.len -= 1;
            if (over or i + 1 == group.len) {
                try rowOf(l, row.items, x, room, gap, b.center, f);
                row.clearRetainingCapacity();
                if (over) {
                    l.y += gap;
                    try row.append(l.al, it);
                    if (i + 1 == group.len) try rowOf(l, row.items, x, room, gap, b.center, f);
                }
            }
        }
    }
    fn rowOf(l: *Layout, row: anytype, x0: f32, room: f32, gap: f32, center: bool, f: anytype) !void {
        var used: f32 = -gap;
        var tall: f32 = 0;
        for (row) |q| {
            used += q.w + gap;
            tall = @max(tall, q.h);
        }
        var x = if (center) @round(x0 + @max((room - used) / 2, 0)) else x0;
        for (row) |q| {
            const r: Rect = .{ .x = x, .y = l.y + tall - q.h, .w = q.w, .h = q.h };
            if (q.src) |s| try l.add(.{ .r = r, .what = .{ .shot = s } }) else {
                try l.shape(r.inset(1), l.size * 0.25, f.bg.mix(f.fg, 0.07));
                try l.add(.{ .r = .{ .x = r.x + l.size * 0.4, .y = r.y, .w = r.w - l.size * 0.4, .h = r.h }, .what = .{ .text = .{ .face = .ui, .size = l.size * 0.9, .color = if (q.faint) f.dim else f.accent, .s = q.s } } });
            }
            if (q.href.len > 0) try l.add(.{ .r = r, .what = .{ .link = q.href } });
            x += q.w + gap;
        }
        l.y += tall;
    }

    /// Lay out the first of `rest`, and the pictures beside it. Returns how
    /// many that were.
    pub fn block(l: *Layout, rest: []const Block, first: bool) !usize {
        const b = rest[0];
        var n: usize = 1;
        while (b.kind == .image and n < rest.len and rest[n].kind == .image and rest[n].beside) n += 1;
        const f = l.a.th;
        const s = if (b.small) @round(l.size * 0.9) else l.size;
        const tint = tintOf(f, b.alert);
        if (b.anchor.len > 0) try l.anchors.append(l.al, .{ .name = b.anchor, .y = l.y });
        const quote = @as(f32, @floatFromInt(b.quote)) * s * 1.3;
        const dent = @as(f32, @floatFromInt(b.indent)) * s * 1.7;
        const x = l.x + quote + dent;
        const w = @max(l.w - quote - dent, s * 6);
        if (!first) l.y += if (b.tight) s * 0.2 else if (b.kind == .heading) s * 1.5 else s * 0.9;
        l.y = @round(l.y);
        const top = l.y;
        const line: f32 = @floatFromInt(b.line);
        if (l.places.items.len == 0 or l.places.items[l.places.items.len - 1].line < line) try l.places.append(l.al, .{ .line = line, .y = top });
        // What is copied keeps the breaks between blocks.
        const had = l.text.items.len;
        if (had > 0 and b.kind != .image and b.kind != .rule) {
            while (l.text.items.len > 0 and l.text.items[l.text.items.len - 1] == '\n') l.text.items.len -= 1;
            try l.text.appendSlice(l.al, if (b.tight) "\n" else "\n\n");
        }
        if (b.kind == .text and b.marker.len > 0) {
            try l.text.appendNTimes(l.al, ' ', 2 * @as(usize, b.indent -| 1));
            const eql = std.mem.eql;
            try l.text.appendSlice(l.al, if (eql(u8, b.marker, "•")) "-" else if (eql(u8, b.marker, "☐")) "- [ ]" else if (eql(u8, b.marker, "☑")) "- [x]" else b.marker);
            try l.text.append(l.al, ' ');
        }
        defer l.bottom = l.y;
        switch (b.kind) {
            .rule => {
                l.y += s * 0.4;
                try l.shape(.{ .x = l.x, .y = @round(l.y), .w = l.w, .h = 1 }, 0, f.bg.mix(f.fg, 0.2));
                l.y += s * 0.4;
            },
            .heading => {
                const k: f32 = switch (b.level) {
                    1 => 1.95,
                    2 => 1.5,
                    3 => 1.25,
                    4 => 1.1,
                    else => 1,
                };
                try l.anchors.append(l.al, .{ .name = try slug(l.al, try plain(l.al, b.spans)), .y = l.y });
                l.y += try l.flow(b.spans, .{ .x = x, .y = l.y, .w = w, .h = 0 }, @round(s * k), @round(s * k * 1.35), if (b.center) .center else .left, true, if (b.level > 4) f.dim else f.fg, true);
                if (b.level <= 2 and !b.center) {
                    l.y += s * 0.3;
                    try l.shape(.{ .x = l.x, .y = @round(l.y), .w = l.w, .h = 1 }, 0, f.bg.mix(f.fg, 0.14));
                }
            },
            .code => try l.code(b, x, w),
            .table => if (b.rows.len > 0) try l.table(b, x, w),
            .image => try l.images(rest[0..n], x, w),
            .text => {
                const lh = @round(s * 1.62);
                if (std.mem.eql(u8, b.marker, "•")) {
                    const d = @round(s * 0.32);
                    try l.shape(.{ .x = @round(x - s * 1.0), .y = @round(l.y + (lh - d) / 2), .w = d, .h = d }, d / 2, f.fg.mix(f.bg, 0.35));
                } else if (std.mem.eql(u8, b.marker, "☐") or std.mem.eql(u8, b.marker, "☑")) {
                    const d = @round(s * 0.95);
                    const done = std.mem.eql(u8, b.marker, "☑");
                    const q: Rect = .{ .x = @round(x - s * 1.4), .y = @round(l.y + (lh - d) / 2), .w = d, .h = d };
                    try l.shape(q, d * 0.22, if (done) f.accent else f.bg.mix(f.fg, 0.4));
                    if (done) try l.add(.{ .r = q.inset(d * 0.12), .what = .{ .sym = .{ .s = .check, .color = f.bg } } }) else try l.shape(q.inset(@max(d * 0.08, 1)), d * 0.18, f.bg);
                } else if (b.marker.len > 0) {
                    const mw = l.a.g.width(.ui, s, b.marker);
                    try l.add(.{ .r = .{ .x = x - mw - s * 0.45, .y = l.y, .w = mw + 4, .h = lh }, .what = .{ .text = .{ .face = .ui, .size = s, .color = f.fg.mix(f.bg, 0.35), .s = b.marker } } });
                }
                l.y += @max(try l.flow(b.spans, .{ .x = x, .y = l.y, .w = w, .h = 0 }, s, lh, if (b.center) .center else .left, false, if (b.title) tint else if (b.quote > 0 and b.alert == .none) f.dim else f.fg, true), if (b.marker.len > 0) lh else 0);
            },
        }
        for (0..b.quote) |q| {
            // The bar has no holes between what is in the same quote.
            const from = if (q < b.joined) l.bottom else top;
            try l.shape(.{ .x = l.x + @as(f32, @floatFromInt(b.outer)) * s * 1.7 + @as(f32, @floatFromInt(q)) * s * 1.3, .y = from, .w = @max(@round(s * 0.18), 2), .h = l.y - from }, 1, if (q + 1 == b.quote) tint else f.bg.mix(f.fg, 0.25));
        }
        return n;
    }
};

/// What a heading is called in links.
fn slug(al: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80) try out.append(al, std.ascii.toLower(c)) else if (c == ' ' or c == '-') try out.append(al, '-');
    }
    return out.items;
}

/// The bytes of a picture that a page names.
fn source(a: *App, al: Allocator, dir: []const u8, name: []const u8) ?pictures.Source {
    if (std.mem.startsWith(u8, name, "data:image/")) return embedded(al, name);
    if (remote(name)) return .of(.web, name);
    var path = name[0 .. std.mem.findAny(u8, name, "?#") orelse name.len];
    const kind = pictures.kindOf(path) orelse return null;
    if (std.mem.findScalar(u8, path, '%') != null) path = std.Uri.percentDecodeInPlace(al.dupe(u8, path) catch return null);
    const full = if (path.len > 0 and path[0] == '/') std.fs.path.join(al, &.{ a.root, path }) catch return null else std.fs.path.resolve(al, &.{ dir, path }) catch return null;
    const bytes = Io.Dir.cwd().readFileAlloc(a.io, full, al, .limited(48 << 20)) catch return null;
    return .of(kind, bytes);
}

/// Squares that show where a picture is see-through.
pub fn board(l: *Layout, r: Rect) !void {
    const f = l.a.th;
    try l.shape(r, 0, f.bg.mix(f.fg, 0.05));
    const n = @round(l.size * 1.2);
    var y: f32 = 0;
    var odd = false;
    while (y < r.h) : (y += n) {
        var x: f32 = if (odd) n else 0;
        odd = !odd;
        while (x < r.w) : (x += 2 * n) try l.shape(.{ .x = r.x + x, .y = r.y + y, .w = @min(n, r.w - x), .h = @min(n, r.h - y) }, 0, f.bg.mix(f.fg, 0.09));
    }
}
