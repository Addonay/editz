//! Text in any font and size, and SVG icons, drawn into pixels. Fonts and
//! icons come from the user's disk, so every offset in them is checked.
const std = @import("std");
const shape = @import("shape.zig");
const Others = @import("others.zig").Others;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const canvas = @import("canvas.zig");
const Canvas = canvas.Canvas;
const Color = canvas.Color;
const Rect = canvas.Rect;

pub const Point = struct { x: f32, y: f32 };
const Seg = struct { a: Point, b: Point };

/// How much of each pixel a shape covers, placed relative to its origin.
pub const Mask = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: usize = 0,
    h: usize = 0,
    cov: []u8 = &.{},
};

pub const Path = struct {
    gpa: Allocator,
    segs: std.ArrayList(Seg) = .empty,
    acc: std.ArrayList(f32) = .empty,
    cur: Point = .{ .x = 0, .y = 0 },
    start: Point = .{ .x = 0, .y = 0 },

    pub fn deinit(p: *Path) void {
        p.segs.deinit(p.gpa);
        p.acc.deinit(p.gpa);
    }
    pub fn move(p: *Path, x: f32, y: f32) void {
        p.cur = .{ .x = x, .y = y };
        p.start = p.cur;
    }
    pub fn line(p: *Path, x: f32, y: f32) void {
        const to: Point = .{ .x = x, .y = y };
        p.segs.append(p.gpa, .{ .a = p.cur, .b = to }) catch return;
        p.cur = to;
    }
    pub fn quad(p: *Path, cx: f32, cy: f32, x: f32, y: f32) void {
        const a = p.cur;
        const n = steps(@abs(cx - a.x) + @abs(cy - a.y) + @abs(x - cx) + @abs(y - cy));
        for (1..n + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const v = 1 - t;
            p.line(v * v * a.x + 2 * v * t * cx + t * t * x, v * v * a.y + 2 * v * t * cy + t * t * y);
        }
    }
    pub fn close(p: *Path) void {
        p.line(p.start.x, p.start.y);
    }
    fn circle(p: *Path, x: f32, y: f32, r: f32) void {
        const n = std.math.clamp(@as(usize, @intFromFloat(@min(r, 100) * 3)), 10, 64);
        p.move(x + r, y);
        for (1..n) |i| {
            const t = @as(f32, @floatFromInt(i)) * std.math.tau / @as(f32, @floatFromInt(n));
            p.line(x + r * @cos(t), y + r * @sin(t));
        }
        p.close();
    }
    /// One straight piece of a pen stroke, with round ends. Every piece winds
    /// the same way, so overlaps add up instead of cancelling out.
    fn stroke(p: *Path, a: Point, b: Point, width: f32) void {
        const hw = width / 2;
        p.circle(b.x, b.y, hw);
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const len = @sqrt(dx * dx + dy * dy);
        if (len < 0.001) return;
        const nx = -dy / len * hw;
        const ny = dx / len * hw;
        p.move(a.x - nx, a.y - ny);
        p.line(b.x - nx, b.y - ny);
        p.line(b.x + nx, b.y + ny);
        p.line(a.x + nx, a.y + ny);
        p.close();
    }

    /// Turn the collected outline into coverage and forget it. Exact-area
    /// accumulation, as in font-rs.
    pub fn mask(p: *Path, even_odd: bool) !Mask {
        defer p.segs.clearRetainingCapacity();
        if (p.segs.items.len == 0) return .{};
        const big = std.math.floatMax(f32);
        var x0: f32 = big;
        var y0: f32 = big;
        var x1: f32 = -big;
        var y1: f32 = -big;
        for (p.segs.items) |s| for ([_]Point{ s.a, s.b }) |q| {
            x0 = @min(x0, q.x);
            x1 = @max(x1, q.x);
            y0 = @min(y0, q.y);
            y1 = @max(y1, q.y);
        };
        // Also false for anything that is not a number.
        if (!(x0 > -30_000 and y0 > -30_000 and x1 < 30_000 and y1 < 30_000 and (x1 - x0) * (y1 - y0) < 16_000_000)) return .{};
        const ox = @floor(x0);
        const oy = @floor(y0);
        const w: usize = @as(usize, @intFromFloat(@ceil(x1) - ox)) + 2;
        const h: usize = @as(usize, @intFromFloat(@ceil(y1) - oy)) + 1;
        try p.acc.resize(p.gpa, w * h);
        @memset(p.acc.items, 0);
        for (p.segs.items) |s| accumulate(p.acc.items, w, h, .{ .x = s.a.x - ox, .y = s.a.y - oy }, .{ .x = s.b.x - ox, .y = s.b.y - oy });
        const cov = try p.gpa.alloc(u8, w * h);
        for (0..h) |y| {
            var sum: f32 = 0;
            for (p.acc.items[y * w ..][0..w], cov[y * w ..][0..w]) |v, *out| {
                sum += v;
                var c = @abs(sum);
                if (even_odd) {
                    c = @mod(c, 2);
                    if (c > 1) c = 2 - c;
                }
                out.* = @intFromFloat(@min(c, 1) * 255 + 0.5);
            }
        }
        return .{ .x = @intFromFloat(ox), .y = @intFromFloat(oy), .w = w, .h = h, .cov = cov };
    }
};

fn steps(len: f32) usize {
    if (!(len < 100_000)) return 1;
    return std.math.clamp(@as(usize, @intFromFloat(@sqrt(len) * 1.4)), 3, 48);
}

fn accumulate(acc: []f32, w: usize, h: usize, a: Point, b: Point) void {
    if (a.y == b.y) return;
    const dir: f32 = if (a.y < b.y) 1 else -1;
    const p0 = if (a.y < b.y) a else b;
    const p1 = if (a.y < b.y) b else a;
    const slope = (p1.x - p0.x) / (p1.y - p0.y);
    var x = p0.x;
    var y: usize = @intFromFloat(@max(p0.y, 0));
    const end = @min(h, @as(usize, @intFromFloat(@ceil(@max(p1.y, 0)))));
    while (y < end) : (y += 1) {
        const row = acc[y * w ..][0..w];
        const fy: f32 = @floatFromInt(y);
        const dy = @min(fy + 1, p1.y) - @max(fy, p0.y);
        // Rounding may step a hair outside the bounding box.
        const xn = std.math.clamp(x + slope * dy, 0, @as(f32, @floatFromInt(w - 1)));
        const d = dy * dir;
        const xa = @min(x, xn);
        const xb = @max(x, xn);
        const fa = @floor(xa);
        const ia: usize = @min(@as(usize, @intFromFloat(fa)), w - 2);
        const cb = @ceil(xb);
        const ib: usize = @min(@as(usize, @intFromFloat(cb)), w - 1);
        if (ib <= ia + 1) {
            const m = 0.5 * (x + xn) - fa;
            row[ia] += d - d * m;
            row[ia + 1] += d * m;
        } else {
            const s = 1 / (xb - xa);
            const f0 = xa - fa;
            const a0 = 0.5 * s * (1 - f0) * (1 - f0);
            const f1 = xb - cb + 1;
            const am = 0.5 * s * f1 * f1;
            row[ia] += d * a0;
            if (ib == ia + 2) {
                row[ia + 1] += d * (1 - a0 - am);
            } else {
                const a1 = s * (1.5 - f0);
                row[ia + 1] += d * (a1 - a0);
                for (row[ia + 2 .. ib - 1]) |*v| v.* += d * s;
                const a2 = a1 + @as(f32, @floatFromInt(ib - ia - 3)) * s;
                row[ib - 1] += d * (1 - a2 - am);
            }
            row[ib] += d * am;
        }
        x = xn;
    }
}

/// How much of a letter's edge shows, for each part of a pixel it covers.
/// Mixing colours by that part alone makes light letters on a dark ground thin
/// and grey. These are the contrast and the gamma of 1.8 that DirectWrite uses
/// (from Microsoft Terminal, MIT), which Zed's text has as well.
pub const Curve = struct {
    contrast: f32,
    square: f32,
    plain: f32,

    pub fn of(c: Color) Curve {
        const b = (0.30 * @as(f32, @floatFromInt(c.r)) + 0.59 * @as(f32, @floatFromInt(c.g)) + 0.11 * @as(f32, @floatFromInt(c.b))) / 255;
        return .{
            .contrast = std.math.clamp(4 * (0.75 - b), 0, 1),
            .square = 0.1481 * b - 0.8946,
            .plain = 1.4763 * b - 0.3247,
        };
    }
    pub fn at(q: Curve, part: f32) f32 {
        const a = part * (q.contrast + 1) / (part * q.contrast + 1);
        return std.math.clamp(a + a * (1 - a) * (q.square * a + q.plain), 0, 1);
    }
};

test Curve {
    const t = std.testing;
    const light: Curve = .of(.hex(0xe15687));
    try t.expectEqual(0, light.at(0));
    try t.expectEqual(1, light.at(1));
    try t.expect(light.at(0.5) > 0.6 and light.at(0.5) < 0.7);
    // Dark letters on a light ground stay about as they are.
    try t.expectApproxEqAbs(0.5, Curve.of(.hex(0x202020)).at(0.5), 0.08);
}

/// Paint a letter. Its edges are made to look right for its colour.
pub fn stampText(c: *Canvas, m: Mask, x: i32, y: i32, color: Color, clip: Rect) void {
    const q: Curve = .of(color);
    var table: [256]f32 = undefined;
    for (&table, 0..) |*v, i| v.* = q.at(@as(f32, @floatFromInt(i)) / 255);
    stampBy(c, m, x, y, color, clip, &table);
}
const straight: [256]f32 = blk: {
    var t: [256]f32 = undefined;
    for (&t, 0..) |*v, i| v.* = @as(f32, @floatFromInt(i)) / 255;
    break :blk t;
};

/// Paint `color` through a mask whose origin is at (x, y), inside `clip`.
pub fn stamp(c: *Canvas, m: Mask, x: i32, y: i32, color: Color, clip: Rect) void {
    stampBy(c, m, x, y, color, clip, &straight);
}
fn stampBy(c: *Canvas, m: Mask, x: i32, y: i32, color: Color, clip: Rect, table: *const [256]f32) void {
    const cx0: i32 = @intFromFloat(@max(clip.x, 0));
    const cy0: i32 = @intFromFloat(@max(clip.y, 0));
    const cx1: i32 = @intFromFloat(std.math.clamp(clip.right(), 0, @as(f32, @floatFromInt(c.w))));
    const cy1: i32 = @intFromFloat(std.math.clamp(clip.bottom(), 0, @as(f32, @floatFromInt(c.h))));
    const mx = x + m.x;
    const my = y + m.y;
    const x0 = @max(mx, cx0);
    const x1 = @min(mx + @as(i32, @intCast(m.w)), cx1);
    var py = @max(my, cy0);
    if (x1 <= x0) return;
    while (py < @min(my + @as(i32, @intCast(m.h)), cy1)) : (py += 1) {
        const src = m.cov[@as(usize, @intCast(py - my)) * m.w + @as(usize, @intCast(x0 - mx)) ..];
        const dst = c.px[@as(usize, @intCast(py)) * c.w + @as(usize, @intCast(x0)) ..];
        for (src[0..@intCast(x1 - x0)], dst[0..@intCast(x1 - x0)]) |v, *d| if (v > 1) Canvas.blend(d, color, table[v]);
    }
}

// ---- fonts -----------------------------------------------------------------

/// Enough TrueType for on-screen text: cmap 4 and 12, simple and composite
/// glyphs. No hinting, no substitutions.
pub const Font = struct {
    data: []const u8,
    glyf: usize = 0,
    loca: usize = 0,
    hmtx: usize = 0,
    cmap: usize = 0,
    wide_cmap: bool = false,
    /// Its rules for ligatures, if any.
    gsub: usize = 0,
    shaper: ?shape.Shaper = null,
    long_loca: bool = false,
    metrics: usize = 1,
    glyphs: usize = 0,
    em: f32 = 1000,
    ascent: f32 = 0,
    descent: f32 = 0,

    pub fn init(data: []const u8) !Font {
        var f: Font = .{ .data = data };
        var base: usize = 0;
        if (std.mem.startsWith(u8, data, "ttcf")) base = f.long(12);
        const n = f.word(base + 4);
        var hhea: usize = 0;
        for (0..n) |i| {
            const rec = base + 12 + i * 16;
            if (rec + 16 > data.len) return error.BadFont;
            const off = f.long(rec + 8);
            const tag = data[rec..][0..4];
            if (std.mem.eql(u8, tag, "glyf")) f.glyf = off;
            if (std.mem.eql(u8, tag, "loca")) f.loca = off;
            if (std.mem.eql(u8, tag, "hmtx")) f.hmtx = off;
            if (std.mem.eql(u8, tag, "hhea")) hhea = off;
            if (std.mem.eql(u8, tag, "GSUB")) f.gsub = off;
            if (std.mem.eql(u8, tag, "maxp")) f.glyphs = f.word(off + 4);
            if (std.mem.eql(u8, tag, "head")) {
                f.em = @floatFromInt(@max(f.word(off + 18), 1));
                f.long_loca = f.word(off + 50) != 0;
            }
            if (std.mem.eql(u8, tag, "cmap")) {
                for (0..f.word(off + 2)) |k| {
                    const at = off + f.long(off + 4 + k * 8 + 4);
                    const kind = f.word(at);
                    if (kind == 12 or (kind == 4 and !f.wide_cmap)) {
                        f.cmap = at;
                        f.wide_cmap = kind == 12;
                    }
                }
            }
        }
        // Fonts with PostScript outlines have no glyf table.
        if (f.glyf == 0 or f.loca == 0 or f.hmtx == 0 or f.cmap == 0 or hhea == 0) return error.BadFont;
        f.metrics = @max(f.word(hhea + 34), 1);
        f.ascent = f.short(hhea + 4) / f.em;
        f.descent = -f.short(hhea + 6) / f.em;
        return f;
    }

    fn word(f: *const Font, off: usize) usize {
        return if (off + 2 <= f.data.len) std.mem.readInt(u16, f.data[off..][0..2], .big) else 0;
    }
    fn long(f: *const Font, off: usize) usize {
        return if (off + 4 <= f.data.len) std.mem.readInt(u32, f.data[off..][0..4], .big) else 0;
    }
    fn short(f: *const Font, off: usize) f32 {
        return @floatFromInt(@as(i16, @bitCast(@as(u16, @intCast(f.word(off))))));
    }
    fn byte(f: *const Font, off: usize) u8 {
        return if (off < f.data.len) f.data[off] else 0;
    }

    pub fn glyph(f: *const Font, cp: u21) usize {
        if (f.wide_cmap) {
            var lo: usize = 0;
            var hi = @min(f.long(f.cmap + 12), f.data.len / 12);
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const at = f.cmap + 16 + mid * 12;
                if (cp < f.long(at)) hi = mid else if (cp > f.long(at + 4)) lo = mid + 1 else return f.long(at + 8) + cp - f.long(at);
            }
            return 0;
        }
        if (cp > 0xffff) return 0;
        const n2 = f.word(f.cmap + 6);
        const ends = f.cmap + 14;
        const starts = ends + n2 + 2;
        var i: usize = 0;
        while (i < n2) : (i += 2) {
            if (cp > f.word(ends + i)) continue;
            const first = f.word(starts + i);
            if (cp < first) return 0;
            const delta = f.word(starts + n2 + i);
            const at = starts + 2 * n2 + i;
            const range = f.word(at);
            if (range == 0) return (cp + delta) & 0xffff;
            const g = f.word(at + range + 2 * (cp - first));
            return if (g == 0) 0 else (g + delta) & 0xffff;
        }
        return 0;
    }

    pub fn advance(f: *const Font, g: usize) f32 {
        return @as(f32, @floatFromInt(f.word(f.hmtx + 4 * @min(g, f.metrics - 1)))) / f.em;
    }

    fn offset(f: *const Font, g: usize) usize {
        return if (f.long_loca) f.long(f.loca + g * 4) else f.word(f.loca + g * 2) * 2;
    }

    fn outline(f: *const Font, p: *Path, g: usize, ox: f32, oy: f32, k: f32, depth: u8) void {
        if (g >= f.glyphs or depth > 4) return;
        const from = f.offset(g);
        if (f.offset(g + 1) <= from) return;
        const at = f.glyf + from;
        const contours = f.short(at);
        var i = at + 10;
        if (contours < 0) {
            for (0..32) |_| {
                const flags = f.word(i);
                const child = f.word(i + 2);
                i += 4;
                var dx: f32 = 0;
                var dy: f32 = 0;
                if (flags & 1 != 0) {
                    dx = f.short(i);
                    dy = f.short(i + 2);
                    i += 4;
                } else {
                    dx = @floatFromInt(@as(i8, @bitCast(f.byte(i))));
                    dy = @floatFromInt(@as(i8, @bitCast(f.byte(i + 1))));
                    i += 2;
                }
                if (flags & 8 != 0) i += 2;
                if (flags & 0x40 != 0) i += 4;
                if (flags & 0x80 != 0) i += 8;
                f.outline(p, child, ox + dx * k, oy - dy * k, k, depth + 1);
                if (flags & 0x20 == 0) return;
            }
            return;
        }
        const nc: usize = @intFromFloat(contours);
        if (nc == 0) return;
        const ends = i;
        const n = f.word(ends + 2 * (nc - 1)) + 1;
        i = ends + 2 * nc;
        i += 2 + f.word(i);
        const max = 3000;
        if (n > max) return;
        var flags: [max]u8 = undefined;
        var xs: [max]f32 = undefined;
        var ys: [max]f32 = undefined;
        var j: usize = 0;
        while (j < n) {
            const fl = f.byte(i);
            i += 1;
            flags[j] = fl;
            j += 1;
            if (fl & 8 != 0) {
                for (0..@min(f.byte(i), n - j)) |_| {
                    flags[j] = fl;
                    j += 1;
                }
                i += 1;
            }
        }
        for ([_]*[max]f32{ &xs, &ys }, [_]u8{ 2, 4 }, [_]u8{ 16, 32 }) |axis, tiny, same| {
            var v: f32 = 0;
            for (0..n) |q| {
                if (flags[q] & tiny != 0) {
                    const d: f32 = @floatFromInt(f.byte(i));
                    v += if (flags[q] & same != 0) d else -d;
                    i += 1;
                } else if (flags[q] & same == 0) {
                    v += f.short(i);
                    i += 2;
                }
                axis[q] = v;
            }
        }
        for (0..n) |q| {
            xs[q] = ox + xs[q] * k;
            ys[q] = oy - ys[q] * k;
        }
        var first: usize = 0;
        for (0..nc) |ci| {
            const last = f.word(ends + 2 * ci);
            defer first = last + 1;
            if (last >= n or last < first + 1) continue;
            const on = flags[first] & 1 != 0;
            // Start on the curve, on a point in between if there is none.
            const sx = if (on) xs[first] else if (flags[last] & 1 != 0) xs[last] else (xs[first] + xs[last]) / 2;
            const sy = if (on) ys[first] else if (flags[last] & 1 != 0) ys[last] else (ys[first] + ys[last]) / 2;
            p.move(sx, sy);
            var bend: ?Point = null;
            for (first + @intFromBool(on)..last + 1) |q| {
                const pt: Point = .{ .x = xs[q], .y = ys[q] };
                if (flags[q] & 1 != 0) {
                    if (bend) |b| p.quad(b.x, b.y, pt.x, pt.y) else p.line(pt.x, pt.y);
                    bend = null;
                } else {
                    if (bend) |b| p.quad(b.x, b.y, (b.x + pt.x) / 2, (b.y + pt.y) / 2);
                    bend = pt;
                }
            }
            if (bend) |b| p.quad(b.x, b.y, sx, sy) else p.line(sx, sy);
        }
    }
};

/// Fonts in the order they are tried for a character, with finished glyphs.
pub const Face = struct {
    gpa: Allocator,
    /// Where characters come from that none of them has.
    others: ?*Others = null,
    fonts: std.ArrayList(Font) = .empty,
    cache: std.AutoHashMapUnmanaged(Key, Mask) = .empty,
    path: Path,
    /// Fonts for code: whether their ligatures can be used, and whether they are.
    code: bool = false,
    ligatures: bool = false,
    items: shape.Items = .empty,
    /// Runs that were shaped before; pages draw the same ones many times.
    runs: std.AutoHashMapUnmanaged(u64, []shape.Item) = .empty,

    const Key = struct { font: u8, glyph: u32, size: u16, shift: u8 };

    pub fn init(gpa: Allocator) Face {
        return .{ .gpa = gpa, .path = .{ .gpa = gpa } };
    }
    pub fn deinit(f: *Face) void {
        f.forget();
        f.cache.deinit(f.gpa);
        f.forgetRuns();
        f.runs.deinit(f.gpa);
        f.items.deinit(f.gpa);
        for (f.fonts.items) |*x| {
            if (x.shaper) |*q| q.deinit(f.gpa);
            std.posix.munmap(@alignCast(x.data));
        }
        f.fonts.deinit(f.gpa);
        f.path.deinit();
    }
    fn forgetRuns(f: *Face) void {
        var it = f.runs.valueIterator();
        while (it.next()) |x| f.gpa.free(x.*);
        f.runs.clearRetainingCapacity();
    }
    fn forget(f: *Face) void {
        var it = f.cache.valueIterator();
        while (it.next()) |m| f.gpa.free(m.cov);
        f.cache.clearRetainingCapacity();
    }
    /// Use a font file; later ones fill the gaps of earlier ones. It is
    /// mapped, so only the parts that are looked at take memory, and once for
    /// all faces.
    pub fn add(f: *Face, io: Io, file: []const u8) !void {
        const from = try Io.Dir.cwd().openFile(io, file, .{});
        defer from.close(io);
        const size = (try from.stat(io)).size;
        if (size == 0 or size > 256 << 20) return error.NotAFont;
        const data = try std.posix.mmap(null, @intCast(size), .{ .READ = true }, .{ .TYPE = .PRIVATE }, from.handle, 0);
        errdefer std.posix.munmap(data);
        var font: Font = try .init(data);
        try f.fonts.ensureUnusedCapacity(f.gpa, 1);
        if (f.code and font.gsub != 0) font.shaper = try .init(f.gpa, data, font.gsub, font.glyphs);
        f.fonts.appendAssumeCapacity(font);
    }

    fn find(f: *const Face, cp: u21) struct { usize, usize } {
        for (f.fonts.items, 0..) |x, i| {
            const g = x.glyph(cp);
            if (g != 0) return .{ i, g };
        }
        return .{ 0, 0 };
    }

    pub fn width(f: *const Face, size: f32, s: []const u8) f32 {
        if (f.fonts.items.len == 0) return 0;
        var w: f32 = 0;
        var it = f.parts(s);
        while (it.next()) |p| {
            if (p.run) |r| {
                w += r.w * size;
                continue;
            }
            var of = chars(p.s);
            while (of.next()) |cp| w += f.pace(cp) * size;
        }
        return w;
    }

    /// The longest start of `s` that fits into `room`.
    pub fn fit(f: *const Face, size: f32, s: []const u8, room: f32) usize {
        if (f.fonts.items.len == 0) return 0;
        var w: f32 = 0;
        var it = f.parts(s);
        while (it.next()) |p| {
            const from = it.i - p.s.len;
            if (p.run) |r| {
                if (w + r.w * size <= room + 0.01) {
                    w += r.w * size;
                    continue;
                }
                // The last glyph that starts in the room, from where reading does.
                var at: usize = 0;
                for (r.glyphs) |g| {
                    const x = if (r.rtl) r.w - g.x else g.x;
                    if (g.at > at and w + x * size <= room + 0.01) at = g.at;
                }
                return from + at;
            }
            var of = chars(p.s);
            while (true) {
                const at = of.i;
                const cp = of.next() orelse break;
                w += f.pace(cp) * size;
                if (w > room + 0.01) return from + at;
            }
        }
        return s.len;
    }
    /// How far a character moves the pen, for a size of 1.
    fn pace(f: *const Face, cp: u21) f32 {
        const i, const g = f.find(cp);
        return if (g == 0 and unseen(cp)) 0 else f.fonts.items[i].advance(g);
    }
    fn unseen(cp: u21) bool {
        return cp >= 0x300 and @import("term.zig").charWidth(cp) == 0;
    }

    /// Stretches that are drawn in one go: by these fonts, or by others.
    const Part = struct { s: []const u8, run: ?*const @import("others.zig").Run };
    const Parts = struct {
        f: *const Face,
        s: []const u8,
        i: usize = 0,

        fn next(p: *Parts) ?Part {
            if (p.i >= p.s.len) return null;
            const from = p.i;
            const o = p.f.others orelse {
                p.i = p.s.len;
                return .{ .s = p.s, .run = null };
            };
            while (p.i < p.s.len) {
                if (p.s[p.i] < 0x80 and (p.i + 1 == p.s.len or p.s[p.i + 1] < 0x80)) {
                    p.i += 1;
                    continue;
                }
                const end = o.end(p.f, p.s, p.i) orelse {
                    p.i += @import("term.zig").decodeOne(p.s[p.i..]).len;
                    continue;
                };
                if (p.i > from) break;
                p.i = end;
                return .{ .s = p.s[from..end], .run = o.shape(p.s[from..end]) };
            }
            return .{ .s = p.s[from..p.i], .run = null };
        }
    };
    fn parts(f: *const Face, s: []const u8) Parts {
        return .{ .f = f, .s = s };
    }

    /// Distance from the top of a line this tall to its baseline.
    pub fn baseline(f: *const Face, size: f32, height: f32) f32 {
        if (f.fonts.items.len == 0) return height;
        const x = f.fonts.items[0];
        return @round((height - (x.ascent + x.descent) * size) / 2 + x.ascent * size);
    }

    /// Draw one line with its baseline at `y`; returns where it ends.
    pub fn draw(f: *Face, c: *Canvas, size: f32, x: f32, y: f32, color: Color, s: []const u8, clip: Rect) f32 {
        if (f.fonts.items.len == 0) return x;
        var pen = x;
        var it = f.parts(s);
        while (it.next()) |p| {
            if (p.run) |r| {
                f.others.?.draw(c, r, size, pen, y, color, clip);
                pen += r.w * size;
            } else pen = f.drawOwn(c, size, pen, y, color, p.s, clip);
        }
        return pen;
    }
    fn drawOwn(f: *Face, c: *Canvas, size: f32, x: f32, y: f32, color: Color, s: []const u8, clip: Rect) f32 {
        var pen = x;
        var it = chars(s);
        if (!f.ligatures or s.len < 2) {
            while (it.next()) |cp| {
                const i, const g = f.find(cp);
                if (g == 0 and unseen(cp)) continue;
                if (cp != ' ') f.one(c, i, g, size, pen, y, color, clip);
                pen += f.fonts.items[i].advance(g) * size;
            }
            return pen;
        }
        // Characters of one font, each with its own place.
        var glyphs: [run_max]u16 = undefined;
        var places: [run_max]f32 = undefined;
        var n: usize = 0;
        var font: usize = 0;
        while (it.next()) |cp| {
            const i, const g = f.find(cp);
            if (g == 0 and unseen(cp)) continue;
            if (n == run_max or n > 0 and i != font) {
                f.drawRun(c, font, glyphs[0..n], places[0..n], size, y, color, clip);
                n = 0;
            }
            font = i;
            glyphs[n] = @truncate(g);
            places[n] = pen;
            n += 1;
            pen += f.fonts.items[i].advance(g) * size;
        }
        if (n > 0) f.drawRun(c, font, glyphs[0..n], places[0..n], size, y, color, clip);
        return pen;
    }
    fn drawRun(f: *Face, c: *Canvas, font: usize, glyphs: []const u16, places: []const f32, size: f32, y: f32, color: Color, clip: Rect) void {
        var last: ?u16 = null;
        var x: f32 = 0;
        for (f.shaped(font, glyphs)) |q| {
            if (last != q.at) x = places[q.at];
            last = q.at;
            f.one(c, font, q.glyph, size, x, y, color, clip);
            x += f.fonts.items[font].advance(q.glyph) * size;
        }
    }

    pub const run_max = 256;
    /// The font and the glyph for a character.
    pub fn glyphOf(f: *const Face, cp: u21) struct { usize, usize } {
        return f.find(cp);
    }
    /// What becomes of glyphs beside each other. It is good until the next
    /// call.
    pub fn shaped(f: *Face, font: usize, glyphs: []const u16) []const shape.Item {
        const own = if (f.ligatures and glyphs.len > 1) if (f.fonts.items[font].shaper) |*x| x else null else null;
        const key = std.hash.Wyhash.hash(font, std.mem.sliceAsBytes(glyphs));
        if (own != null) if (f.runs.get(key)) |l| return l;
        f.items.clearRetainingCapacity();
        for (glyphs, 0..) |g, i| f.items.append(f.gpa, .{ .glyph = g, .at = @intCast(i) }) catch return &.{};
        const q = own orelse return f.items.items;
        q.apply(f.gpa, &f.items) catch return f.items.items;
        if (f.runs.count() > 8000) f.forgetRuns();
        const kept = f.gpa.dupe(shape.Item, f.items.items) catch return f.items.items;
        f.runs.put(f.gpa, key, kept) catch {
            f.gpa.free(kept);
            return f.items.items;
        };
        return kept;
    }
    /// Draw one glyph.
    pub fn one(f: *Face, c: *Canvas, i: usize, g: usize, size: f32, pen: f32, y: f32, color: Color, clip: Rect) void {
        const font = &f.fonts.items[i];
        const step = font.advance(g) * size;
        // Ligatures can reach far to both sides of their own place.
        const far = (if (f.ligatures) @as(f32, 5) else 2) * @max(step, size / 2);
        if (pen - far >= clip.right() or pen + far < clip.x) return;
        const quarter = @floor(pen * 4 + 0.5);
        const whole = @floor(quarter / 4);
        const shift: u8 = @intFromFloat(quarter - whole * 4);
        if (f.get(font, .{ .font = @intCast(i), .glyph = @intCast(g), .size = @intFromFloat(std.math.clamp(size * 16, 1, 60_000)), .shift = shift })) |m|
            stampText(c, m, @intFromFloat(whole), @intFromFloat(@round(y)), color, clip);
    }

    fn get(f: *Face, font: *const Font, k: Key) ?Mask {
        if (f.cache.get(k)) |m| return m;
        if (f.cache.count() > 4000) f.forget();
        const size = @as(f32, @floatFromInt(k.size)) / 16;
        font.outline(&f.path, k.glyph, @as(f32, @floatFromInt(k.shift)) / 4, 0, size / font.em, 0);
        const m = f.path.mask(false) catch return null;
        f.cache.put(f.gpa, k, m) catch {
            f.gpa.free(m.cov);
            return null;
        };
        return m;
    }
};

const Chars = struct {
    s: []const u8,
    i: usize = 0,
    fn next(c: *Chars) ?u21 {
        if (c.i >= c.s.len) return null;
        const d = @import("term.zig").decodeOne(c.s[c.i..]);
        c.i += d.len;
        return d.cp;
    }
};
fn chars(s: []const u8) Chars {
    return .{ .s = s };
}

// ---- SVG -------------------------------------------------------------------

/// `[a c e; b d f]`, as SVG writes it.
const Matrix = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    e: f32 = 0,
    f: f32 = 0,

    fn mul(m: Matrix, n: Matrix) Matrix {
        return .{
            .a = m.a * n.a + m.c * n.b,
            .b = m.b * n.a + m.d * n.b,
            .c = m.a * n.c + m.c * n.d,
            .d = m.b * n.c + m.d * n.d,
            .e = m.a * n.e + m.c * n.f + m.e,
            .f = m.b * n.e + m.d * n.f + m.f,
        };
    }
    fn at(m: Matrix, x: f32, y: f32) Point {
        return .{ .x = m.a * x + m.c * y + m.e, .y = m.b * x + m.d * y + m.f };
    }
    fn scale(m: Matrix) f32 {
        return @sqrt(@abs(m.a * m.d - m.b * m.c));
    }
};

const Look = struct {
    m: Matrix = .{},
    fill: ?Color = .{},
    pen: ?Color = null,
    width: f32 = 1,
    opacity: f32 = 1,
    even_odd: bool = false,
    hidden: bool = false,
};

/// How large an SVG file says it is.
pub fn svgSize(src: []const u8) ?[2]f32 {
    const at = std.mem.find(u8, src, "<svg") orelse return null;
    const tag = src[at .. std.mem.findScalarPos(u8, src, at, '>') orelse return null];
    var out: [2]f32 = .{ 0, 0 };
    for ([_][]const u8{ "width", "height" }, &out) |name, *x| if (attr(tag, name)) |v| if (std.mem.findScalar(u8, v, '%') == null) {
        x.* = number(v) orelse 0;
        if (std.mem.endsWith(u8, v, "em")) x.* *= 16;
    };
    var box: [4]f32 = .{ 0, 0, 0, 0 };
    if (attr(tag, "viewBox")) |v| {
        var n: Numbers = .{ .s = v };
        for (&box) |*x| x.* = n.next() orelse 0;
    }
    if (out[0] <= 0 and out[1] > 0 and box[3] > 0) out[0] = out[1] * box[2] / box[3];
    if (out[1] <= 0 and out[0] > 0 and box[2] > 0) out[1] = out[0] * box[3] / box[2];
    if (out[0] <= 0 or out[1] <= 0) out = .{ box[2], box[3] };
    return if (out[0] > 0 and out[1] > 0 and out[0] < 1e5 and out[1] < 1e5) out else null;
}

/// Draw the plain shapes of an SVG file to fill `size` pixels square.
/// `ink` stands in for `currentColor`.
pub fn svg(gpa: Allocator, src: []const u8, size: usize, ink: Color) !Canvas {
    var c: Canvas = .{ .gpa = gpa };
    errdefer c.deinit();
    try c.reset(size, size);
    var p: Path = .{ .gpa = gpa };
    defer p.deinit();
    var pts: std.ArrayList(Seg) = .empty;
    defer pts.deinit(gpa);
    var stack: [32]Look = undefined;
    var depth: usize = 0;
    stack[0] = .{ .fill = .{} };
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, src, i, '<')) |open| {
        const end = std.mem.findScalarPos(u8, src, open, '>') orelse break;
        i = end + 1;
        const tag = src[open + 1 .. end];
        if (tag.len == 0 or tag[0] == '!' or tag[0] == '?') continue;
        if (tag[0] == '/') {
            const name = tag[1..];
            if (isGroup(name)) depth -|= 1;
            continue;
        }
        const name = tag[0 .. std.mem.findAny(u8, tag, " \t\r\n/") orelse tag.len];
        const single = tag[tag.len - 1] == '/';
        var look = stack[depth];
        restyle(&look, tag, ink);
        if (std.mem.eql(u8, name, "defs") or std.mem.eql(u8, name, "clipPath") or std.mem.eql(u8, name, "mask") or std.mem.eql(u8, name, "symbol")) look.hidden = true;
        if (std.mem.eql(u8, name, "svg")) {
            var box: [4]f32 = .{ 0, 0, 16, 16 };
            if (attr(tag, "viewBox")) |v| {
                var n: Numbers = .{ .s = v };
                for (&box) |*x| x.* = n.next() orelse x.*;
            } else {
                if (attr(tag, "width")) |v| box[2] = number(v) orelse 16;
                if (attr(tag, "height")) |v| box[3] = number(v) orelse 16;
            }
            const full: f32 = @floatFromInt(size);
            const k = full / @max(box[2], box[3], 0.01);
            look.m = .{ .a = k, .d = k, .e = (full - box[2] * k) / 2 - box[0] * k, .f = (full - box[3] * k) / 2 - box[1] * k };
        }
        if (isGroup(name)) {
            if (single) continue;
            if (depth + 1 >= stack.len) return error.TooDeep;
            depth += 1;
            stack[depth] = look;
            continue;
        }
        if (look.hidden) continue;
        pts.clearRetainingCapacity();
        var pen: Pen = .{ .gpa = gpa, .out = &pts, .m = look.m };
        if (std.mem.eql(u8, name, "path")) {
            try pen.data(attr(tag, "d") orelse continue);
        } else if (std.mem.eql(u8, name, "circle") or std.mem.eql(u8, name, "ellipse")) {
            const r = num(tag, "r", 0);
            try pen.ellipse(num(tag, "cx", 0), num(tag, "cy", 0), num(tag, "rx", r), num(tag, "ry", r));
        } else if (std.mem.eql(u8, name, "rect")) {
            try pen.rect(num(tag, "x", 0), num(tag, "y", 0), num(tag, "width", 0), num(tag, "height", 0), num(tag, "rx", num(tag, "ry", 0)));
        } else if (std.mem.eql(u8, name, "line")) {
            try pen.move(num(tag, "x1", 0), num(tag, "y1", 0));
            try pen.line(num(tag, "x2", 0), num(tag, "y2", 0));
        } else if (std.mem.eql(u8, name, "polygon") or std.mem.eql(u8, name, "polyline")) {
            var n: Numbers = .{ .s = attr(tag, "points") orelse continue };
            var first = true;
            while (n.next()) |x| {
                const y = n.next() orelse break;
                if (first) try pen.move(x, y) else try pen.line(x, y);
                first = false;
            }
            if (name.len == 7) try pen.close();
        } else continue;
        const whole: Rect = .{ .x = 0, .y = 0, .w = @floatFromInt(size), .h = @floatFromInt(size) };
        if (look.fill) |color| {
            // Every subpath counts as closed when filling.
            var from: ?Point = null;
            var last: Point = .{ .x = 0, .y = 0 };
            for (pts.items) |s| {
                if (from == null or s.a.x != last.x or s.a.y != last.y) {
                    if (from != null) p.close();
                    p.move(s.a.x, s.a.y);
                    from = s.a;
                }
                p.line(s.b.x, s.b.y);
                last = s.b;
            }
            if (from != null) p.close();
            const m = try p.mask(look.even_odd);
            defer gpa.free(m.cov);
            stamp(&c, m, 0, 0, fade(color, look.opacity), whole);
        }
        if (look.pen) |color| {
            const w = @max(look.width * look.m.scale(), 0.6);
            for (pts.items, 0..) |s, n| {
                if (n == 0 or pts.items[n - 1].b.x != s.a.x or pts.items[n - 1].b.y != s.a.y) p.circle(s.a.x, s.a.y, w / 2);
                p.stroke(s.a, s.b, w);
            }
            const m = try p.mask(false);
            defer gpa.free(m.cov);
            stamp(&c, m, 0, 0, fade(color, look.opacity), whole);
        }
    }
    return c;
}

fn fade(c: Color, k: f32) Color {
    return c.alpha(@as(f32, @floatFromInt(c.a)) / 255 * std.math.clamp(k, 0, 1));
}

fn isGroup(name: []const u8) bool {
    for ([_][]const u8{ "svg", "g", "defs", "clipPath", "mask", "symbol" }) |x| if (std.mem.eql(u8, name, x)) return true;
    return false;
}

fn attr(tag: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.mem.findPos(u8, tag, i, name)) |at| {
        i = at + name.len;
        if (at == 0 or !std.ascii.isWhitespace(tag[at - 1])) continue;
        if (i + 1 >= tag.len or tag[i] != '=' or (tag[i + 1] != '"' and tag[i + 1] != '\'')) continue;
        const end = std.mem.findScalarPos(u8, tag, i + 2, tag[i + 1]) orelse return null;
        return tag[i + 2 .. end];
    }
    // `style="fill:#fff"` means the same.
    if (std.mem.eql(u8, name, "style")) return null;
    var it = std.mem.splitScalar(u8, attr(tag, "style") orelse return null, ';');
    while (it.next()) |part| {
        const colon = std.mem.findScalar(u8, part, ':') orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, part[0..colon], " \n\t"), name)) return std.mem.trim(u8, part[colon + 1 ..], " \n\t");
    }
    return null;
}

fn number(s: []const u8) ?f32 {
    var n: Numbers = .{ .s = s };
    return n.next();
}
fn num(tag: []const u8, name: []const u8, default: f32) f32 {
    return number(attr(tag, name) orelse return default) orelse default;
}

fn paint(s: []const u8, ink: Color, old: ?Color) ?Color {
    if (std.mem.eql(u8, s, "none") or std.mem.eql(u8, s, "transparent")) return null;
    if (std.mem.eql(u8, s, "currentColor")) return ink;
    if (std.mem.eql(u8, s, "white")) return .hex(0xffffff);
    if (std.mem.eql(u8, s, "black")) return .hex(0);
    if (s.len > 0 and s[0] == '#') return @import("theme.zig").parse(s) orelse old;
    return old;
}

fn restyle(l: *Look, tag: []const u8, ink: Color) void {
    if (attr(tag, "fill")) |v| l.fill = paint(v, ink, l.fill);
    if (attr(tag, "stroke")) |v| l.pen = paint(v, ink, l.pen);
    if (attr(tag, "stroke-width")) |v| l.width = number(v) orelse l.width;
    if (attr(tag, "opacity")) |v| l.opacity *= number(v) orelse 1;
    if (attr(tag, "fill-rule")) |v| l.even_odd = std.mem.eql(u8, v, "evenodd");
    if (attr(tag, "display")) |v| if (std.mem.eql(u8, v, "none")) {
        l.hidden = true;
    };
    var rest = attr(tag, "transform") orelse return;
    while (std.mem.findScalar(u8, rest, '(')) |at| {
        const end = std.mem.findScalarPos(u8, rest, at, ')') orelse return;
        const what = std.mem.trim(u8, rest[0..at], " ,\n\t");
        var n: Numbers = .{ .s = rest[at + 1 .. end] };
        rest = rest[end + 1 ..];
        const x = n.next() orelse continue;
        if (std.mem.eql(u8, what, "translate")) {
            l.m = l.m.mul(.{ .e = x, .f = n.next() orelse 0 });
        } else if (std.mem.eql(u8, what, "scale")) {
            l.m = l.m.mul(.{ .a = x, .d = n.next() orelse x });
        } else if (std.mem.eql(u8, what, "rotate")) {
            const t = x * std.math.pi / 180.0;
            const cx = n.next() orelse 0;
            const cy = n.next() orelse 0;
            l.m = l.m.mul(.{ .e = cx, .f = cy }).mul(.{ .a = @cos(t), .b = @sin(t), .c = -@sin(t), .d = @cos(t) }).mul(.{ .e = -cx, .f = -cy });
        } else if (std.mem.eql(u8, what, "matrix")) {
            var v: [5]f32 = .{ 0, 0, 1, 0, 0 };
            for (&v) |*q| q.* = n.next() orelse q.*;
            l.m = l.m.mul(.{ .a = x, .b = v[0], .c = v[1], .d = v[2], .e = v[3], .f = v[4] });
        }
    }
}

const Numbers = struct {
    s: []const u8,
    i: usize = 0,

    fn skip(n: *Numbers) void {
        while (n.i < n.s.len and (std.ascii.isWhitespace(n.s[n.i]) or n.s[n.i] == ',')) n.i += 1;
    }
    fn next(n: *Numbers) ?f32 {
        n.skip();
        const from = n.i;
        var dot = false;
        while (n.i < n.s.len) : (n.i += 1) switch (n.s[n.i]) {
            '0'...'9' => {},
            '+', '-' => if (n.i != from and n.s[n.i - 1] != 'e' and n.s[n.i - 1] != 'E') break,
            '.' => {
                if (dot) break;
                dot = true;
            },
            'e', 'E' => if (n.i == from) break,
            else => break,
        };
        return std.fmt.parseFloat(f32, n.s[from..n.i]) catch {
            n.i = from;
            return null;
        };
    }
    /// Arc flags may be written without anything between them.
    fn flag(n: *Numbers) ?bool {
        n.skip();
        if (n.i >= n.s.len or (n.s[n.i] != '0' and n.s[n.i] != '1')) return null;
        n.i += 1;
        return n.s[n.i - 1] == '1';
    }
};

/// Follows path commands, writing straight pieces in pixels.
const Pen = struct {
    gpa: Allocator,
    out: *std.ArrayList(Seg),
    m: Matrix,
    x: f32 = 0,
    y: f32 = 0,
    sx: f32 = 0,
    sy: f32 = 0,

    fn move(p: *Pen, x: f32, y: f32) !void {
        p.x = x;
        p.y = y;
        p.sx = x;
        p.sy = y;
    }
    fn line(p: *Pen, x: f32, y: f32) !void {
        if (p.out.items.len > 100_000) return error.TooBig;
        try p.out.append(p.gpa, .{ .a = p.m.at(p.x, p.y), .b = p.m.at(x, y) });
        p.x = x;
        p.y = y;
    }
    fn close(p: *Pen) !void {
        try p.line(p.sx, p.sy);
    }
    fn cubic(p: *Pen, x1: f32, y1: f32, x2: f32, y2: f32, x: f32, y: f32) !void {
        const x0 = p.x;
        const y0 = p.y;
        const n = steps((@abs(x1 - x0) + @abs(y1 - y0) + @abs(x2 - x1) + @abs(y2 - y1) + @abs(x - x2) + @abs(y - y2)) * p.m.scale());
        for (1..n + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            const v = 1 - t;
            const a = v * v * v;
            const b = 3 * v * v * t;
            const c = 3 * v * t * t;
            const d = t * t * t;
            try p.line(a * x0 + b * x1 + c * x2 + d * x, a * y0 + b * y1 + c * y2 + d * y);
        }
    }
    fn ellipse(p: *Pen, cx: f32, cy: f32, rx: f32, ry: f32) !void {
        const n = 36;
        try p.move(cx + rx, cy);
        for (1..n) |i| {
            const t = @as(f32, @floatFromInt(i)) * std.math.tau / n;
            try p.line(cx + rx * @cos(t), cy + ry * @sin(t));
        }
        try p.close();
    }
    fn rect(p: *Pen, x: f32, y: f32, w: f32, h: f32, radius: f32) !void {
        const r = std.math.clamp(radius, 0, @max(@min(w, h) / 2, 0));
        const k = r * 0.4477;
        try p.move(x + r, y);
        try p.line(x + w - r, y);
        if (r > 0) try p.cubic(x + w - k, y, x + w, y + k, x + w, y + r);
        try p.line(x + w, y + h - r);
        if (r > 0) try p.cubic(x + w, y + h - k, x + w - k, y + h, x + w - r, y + h);
        try p.line(x + r, y + h);
        if (r > 0) try p.cubic(x + k, y + h, x, y + h - k, x, y + h - r);
        try p.line(x, y + r);
        if (r > 0) try p.cubic(x, y + k, x + k, y, x + r, y);
    }
    /// From the SVG notes on elliptical arcs.
    fn arc(p: *Pen, rx0: f32, ry0: f32, turn: f32, large: bool, sweep: bool, x: f32, y: f32) !void {
        var rx = @abs(rx0);
        var ry = @abs(ry0);
        if (rx < 1e-6 or ry < 1e-6 or (p.x == x and p.y == y)) return p.line(x, y);
        const cosp = @cos(turn * std.math.pi / 180.0);
        const sinp = @sin(turn * std.math.pi / 180.0);
        const dx = (p.x - x) / 2;
        const dy = (p.y - y) / 2;
        const px = cosp * dx + sinp * dy;
        const py = -sinp * dx + cosp * dy;
        const grow = px * px / (rx * rx) + py * py / (ry * ry);
        if (grow > 1) {
            rx *= @sqrt(grow);
            ry *= @sqrt(grow);
        }
        const den = rx * rx * py * py + ry * ry * px * px;
        var k = @sqrt(@max(0, (rx * rx * ry * ry - den) / den));
        if (large == sweep) k = -k;
        const qx = k * rx * py / ry;
        const qy = -k * ry * px / rx;
        const cx = cosp * qx - sinp * qy + (p.x + x) / 2;
        const cy = sinp * qx + cosp * qy + (p.y + y) / 2;
        const from = std.math.atan2((py - qy) / ry, (px - qx) / rx);
        var span = std.math.atan2((-py - qy) / ry, (-px - qx) / rx) - from;
        if (sweep and span < 0) span += std.math.tau;
        if (!sweep and span > 0) span -= std.math.tau;
        const n = steps(@abs(span) * @max(rx, ry) * p.m.scale() * 2);
        for (1..n) |i| {
            const t = from + span * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            try p.line(cx + rx * @cos(t) * cosp - ry * @sin(t) * sinp, cy + rx * @cos(t) * sinp + ry * @sin(t) * cosp);
        }
        try p.line(x, y);
    }

    fn data(p: *Pen, d: []const u8) !void {
        var n: Numbers = .{ .s = d };
        var cmd: u8 = 0;
        // The last control point, for the smooth commands.
        var hx: f32 = 0;
        var hy: f32 = 0;
        var before: u8 = 0;
        while (true) {
            n.skip();
            if (n.i >= d.len) return;
            if (std.ascii.isAlphabetic(d[n.i])) {
                cmd = d[n.i];
                n.i += 1;
            } else if (cmd == 0 or cmd == 'z' or cmd == 'Z') return;
            const rel = std.ascii.isLower(cmd);
            const ox: f32 = if (rel) p.x else 0;
            const oy: f32 = if (rel) p.y else 0;
            const kind = std.ascii.toLower(cmd);
            var v: [6]f32 = undefined;
            const count: usize = switch (kind) {
                'm', 'l', 't' => 2,
                'h', 'v' => 1,
                'c' => 6,
                's', 'q' => 4,
                'a' => 3,
                'z' => 0,
                else => return,
            };
            for (v[0..count]) |*q| q.* = n.next() orelse return;
            switch (kind) {
                'm' => {
                    try p.move(ox + v[0], oy + v[1]);
                    cmd = if (rel) 'l' else 'L';
                },
                'l' => try p.line(ox + v[0], oy + v[1]),
                'h' => try p.line(ox + v[0], p.y),
                'v' => try p.line(p.x, oy + v[0]),
                'z' => try p.close(),
                'c' => {
                    hx = ox + v[2];
                    hy = oy + v[3];
                    try p.cubic(ox + v[0], oy + v[1], hx, hy, ox + v[4], oy + v[5]);
                },
                's' => {
                    const smooth = before == 'c' or before == 's';
                    const x1 = if (smooth) 2 * p.x - hx else p.x;
                    const y1 = if (smooth) 2 * p.y - hy else p.y;
                    hx = ox + v[0];
                    hy = oy + v[1];
                    try p.cubic(x1, y1, hx, hy, ox + v[2], oy + v[3]);
                },
                'q', 't' => {
                    const smooth = before == 'q' or before == 't';
                    hx = if (kind == 'q') ox + v[0] else if (smooth) 2 * p.x - hx else p.x;
                    hy = if (kind == 'q') oy + v[1] else if (smooth) 2 * p.y - hy else p.y;
                    const x = ox + v[count - 2];
                    const y = oy + v[count - 1];
                    try p.cubic(p.x + (hx - p.x) * 2 / 3, p.y + (hy - p.y) * 2 / 3, x + (hx - x) * 2 / 3, y + (hy - y) * 2 / 3, x, y);
                },
                'a' => {
                    const large = n.flag() orelse return;
                    const sweep = n.flag() orelse return;
                    const x = n.next() orelse return;
                    const y = n.next() orelse return;
                    try p.arc(v[0], v[1], v[2], large, sweep, ox + x, oy + y);
                },
                else => unreachable,
            }
            before = kind;
        }
    }
};

test "shapes of an icon" {
    const t = std.testing;
    var c = try svg(t.allocator,
        \\<svg viewBox="0 0 16 16"><defs><rect width="16" height="16"/></defs>
        \\<g fill="none" stroke="#ff0000" stroke-width="2"><path d="M2 8h12"/></g>
        \\<rect x="6" y="1" width="4" height="3" fill="#00ff00"/>
        \\<path fill="#0000ff" d="M8 10a2 2 0 1 1 0 4 2 2 0 0 1 0-4z"/></svg>
    , 32, .{});
    defer c.deinit();
    const at = struct {
        fn at(q: *const Canvas, x: usize, y: usize) Color {
            return q.px[y * q.w + x];
        }
    }.at;
    try t.expectEqual(Color.hex(0xff0000), at(&c, 16, 16));
    try t.expectEqual(Color.hex(0x00ff00), at(&c, 16, 5));
    try t.expectEqual(Color.hex(0x0000ff), at(&c, 16, 24));
    try t.expectEqual(0, at(&c, 1, 1).a);
    try t.expectEqual(0, at(&c, 16, 11).a);
}

test "broken icons and fonts" {
    const t = std.testing;
    for ([_][]const u8{ "", "<", "<svg", "<svg viewBox=\"0 0 0 0\"><path d=\"M1e30 1L-1e30 5a1 1 0 0\"/>", "<path d=\"zzzz\"/></g></g><path d='M0 0A0 0 0 1 1 5 5'/>", "<svg><path d=\"M nan 3 l inf\"/>" }) |s| {
        var c = svg(t.allocator, s, 16, .{}) catch continue;
        c.deinit();
    }
    try t.expectError(error.BadFont, Font.init("\x00\x01\x00\x00\x00\x40"));
    try t.expectError(error.BadFont, Font.init(""));
}
