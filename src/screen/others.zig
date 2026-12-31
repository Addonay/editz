//! Characters that the chosen fonts lack, such as emoji and most scripts of
//! the world, in whichever installed font has them. HarfBuzz puts letters
//! together where a script asks for it, and colours are kept.
const std = @import("std");
const cozmic = @import("cozmic");
const canvas = @import("canvas.zig");
const gfx = @import("gfx.zig");
const term = @import("term.zig");
const bidi = @import("../text/bidi.zig");
const hb = cozmic.harfbuzz;
const Allocator = std.mem.Allocator;
const Color = canvas.Color;

/// Scripts whose letters change with their neighbours, or are put on top of
/// each other. The editor's own reader of fonts cannot do that.
pub fn joins(cp: u21) bool {
    return bidi.rtl(cp) or (cp >= 0x900 and cp <= 0x109f) or (cp >= 0x1780 and cp <= 0x18af);
}
/// Shown as a picture unless a text says otherwise.
pub fn emoji(cp: u21) bool {
    if (cp >= 0x1f000) return cp <= 0x1faff;
    return cp >= 0x231a and cp <= 0x2b55 and term.charWidth(cp) == 2;
}
/// A character that is no use on its own.
fn joined(cp: u21) bool {
    return cp >= 0x300 and term.charWidth(cp) == 0;
}

/// Places are for a size of 1.
pub const Glyph = struct { glyph: u16, at: u32, x: f32, y: f32 };
pub const Run = struct { font: u8, w: f32, rtl: bool, glyphs: []Glyph };

const Image = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: usize = 0,
    h: usize = 0,
    cov: []u8 = &.{},
    px: []Color = &.{},
};

const Source = struct {
    file: []const u8,
    index: i32,
    has: []const [2]u21,
    state: enum { unread, ready, bad } = .unread,
    font: hb.Font = undefined,

    fn covers(s: *const Source, cp: u21) bool {
        var lo: usize = 0;
        var hi = s.has.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (cp < s.has[mid][0]) hi = mid else if (cp > s.has[mid][1]) lo = mid + 1 else return true;
        }
        return false;
    }
};

pub const Others = struct {
    gpa: Allocator,
    io: std.Io,
    arena: std.heap.ArenaAllocator,
    /// The first is for emoji. Empty until something is missing.
    fonts: []Source = &.{},
    looked: bool = false,
    raster: ?cozmic.Raster = null,
    runs: std.AutoHashMapUnmanaged(u64, ?Run) = .empty,
    images: std.AutoHashMapUnmanaged(Key, Image) = .empty,

    const Key = struct { font: u8, shift: u8, glyph: u16, size: u16 };
    const unit = 16384;

    pub fn init(gpa: Allocator, io: std.Io) Others {
        return .{ .gpa = gpa, .io = io, .arena = .init(gpa) };
    }
    pub fn deinit(o: *Others) void {
        o.forgetRuns();
        o.runs.deinit(o.gpa);
        o.forgetImages();
        o.images.deinit(o.gpa);
        for (o.fonts) |*f| if (f.state == .ready) f.font.destroy();
        if (o.raster) |*r| r.deinit();
        o.arena.deinit();
    }
    fn forgetRuns(o: *Others) void {
        var it = o.runs.valueIterator();
        while (it.next()) |r| if (r.*) |x| o.gpa.free(x.glyphs);
        o.runs.clearRetainingCapacity();
    }
    fn forgetImages(o: *Others) void {
        var it = o.images.valueIterator();
        while (it.next()) |m| {
            o.gpa.free(m.cov);
            o.gpa.free(m.px);
        }
        o.images.clearRetainingCapacity();
    }

    /// Ask Fontconfig what there is, in its order of preference. It leaves out
    /// fonts that add nothing. This takes about 20 ms, once.
    fn look(o: *Others) void {
        o.looked = true;
        var list: std.ArrayList(Source) = .empty;
        const al = o.arena.allocator();
        o.ask(&list, &.{ "fc-match", "-f", format, "emoji" }) catch {};
        o.ask(&list, &.{ "fc-match", "-s", "-f", format, "monospace" }) catch {};
        if (list.items.len > 255) list.shrinkRetainingCapacity(255);
        o.fonts = list.toOwnedSlice(al) catch &.{};
        o.raster = cozmic.Raster.init(o.gpa) catch null;
    }
    const format = "%{file}\t%{index}\t%{charset}\n";
    fn ask(o: *Others, list: *std.ArrayList(Source), argv: []const []const u8) !void {
        const al = o.arena.allocator();
        const r = try std.process.run(o.gpa, o.io, .{ .argv = argv, .stdout_limit = .limited(8 << 20), .stderr_limit = .limited(65536) });
        defer o.gpa.free(r.stdout);
        defer o.gpa.free(r.stderr);
        if (!r.term.success()) return error.NoFonts;
        var lines = std.mem.tokenizeScalar(u8, r.stdout, '\n');
        while (lines.next()) |line| try list.append(al, parse(al, line) catch continue);
    }
    fn parse(al: Allocator, line: []const u8) !Source {
        var parts = std.mem.splitScalar(u8, line, '\t');
        const file = parts.next() orelse return error.Bad;
        const index = try std.fmt.parseInt(i32, parts.next() orelse return error.Bad, 10);
        var has: std.ArrayList([2]u21) = .empty;
        var ranges = std.mem.tokenizeScalar(u8, parts.next() orelse return error.Bad, ' ');
        while (ranges.next()) |r| {
            const dash = std.mem.findScalar(u8, r, '-') orelse r.len;
            const from = try std.fmt.parseInt(u21, r[0..dash], 16);
            try has.append(al, .{ from, if (dash < r.len) try std.fmt.parseInt(u21, r[dash + 1 ..], 16) else from });
        }
        return .{ .file = try al.dupe(u8, file), .index = index, .has = try has.toOwnedSlice(al) };
    }

    /// The font for a character.
    pub fn pick(o: *Others, cp: u21, picture: bool) ?u8 {
        if (!o.looked) o.look();
        if (o.fonts.len == 0) return null;
        if (picture and o.ready(0) and o.fonts[0].covers(cp)) return 0;
        for (o.fonts[1..], 1..) |*f, i| if (f.covers(cp) and o.ready(i)) return @intCast(i);
        return if (o.fonts[0].covers(cp) and o.ready(0)) 0 else null;
    }
    fn ready(o: *Others, i: usize) bool {
        const f = &o.fonts[i];
        if (f.state == .unread) {
            f.state = .bad;
            o.open(i) catch {};
        }
        return f.state == .ready;
    }
    fn open(o: *Others, i: usize) !void {
        const f = &o.fonts[i];
        const r = if (o.raster) |*r| r else return error.NoFonts;
        const id: u32 = @intCast(i);
        try r.addFontSource(id, f.file, f.index);
        _ = try r.ensureFace(id) orelse return error.BadFont;
        const bytes = (r.faces.items[r.id_to_index.get(id).?].blob orelse return error.BadFont).bytes;
        var blob: hb.Blob = try .create(bytes, .readonly);
        defer blob.destroy();
        var face: hb.Face = .{ .handle = hb.c.hb_face_create(blob.handle, @intCast(f.index & 0xffff)) orelse return error.BadFont };
        defer face.destroy();
        f.font = try .create(face);
        f.font.setOtFuncs();
        f.font.setScale(unit, unit);
        hb.c.hb_font_set_variation(f.font.handle, 0x77676874, 400);
        f.state = .ready;
    }

    /// Put the letters of a text in one script together.
    pub fn shape(o: *Others, s: []const u8) ?*const Run {
        const key = std.hash.Wyhash.hash(5, s);
        if (o.runs.getPtr(key)) |r| return if (r.*) |*x| x else null;
        if (o.runs.count() > 8000) o.forgetRuns();
        const made = o.make(s) catch null;
        o.runs.put(o.gpa, key, made) catch {
            if (made) |x| o.gpa.free(x.glyphs);
            return null;
        };
        return if (o.runs.getPtr(key).?.*) |*x| x else null;
    }
    fn make(o: *Others, s: []const u8) !?Run {
        const first = term.decodeChar(s);
        const i = o.pick(first.cp, first.wide or emoji(first.cp) or std.mem.find(u8, s, "\u{fe0f}") != null) orelse return null;
        var buf: hb.Buffer = try .create();
        defer buf.destroy();
        buf.addUTF8(s);
        buf.guessSegmentProperties();
        const back = bidi.rtl(first.cp) and !bidi.digit(first.cp);
        buf.setDirection(if (back) .rtl else .ltr);
        hb.shape(o.fonts[i].font, buf, null);
        const infos = buf.getGlyphInfos();
        const places = buf.getGlyphPositions() orelse return null;
        const out = try o.gpa.alloc(Glyph, infos.len);
        var x: f32 = 0;
        for (infos, places, out) |g, p, *to| {
            to.* = .{ .glyph = @truncate(g.codepoint), .at = g.cluster, .x = x + em(p.x_offset), .y = em(p.y_offset) };
            x += em(p.x_advance);
        }
        return .{ .font = i, .w = x, .rtl = back, .glyphs = out };
    }
    fn em(n: i32) f32 {
        return @as(f32, @floatFromInt(n)) / unit;
    }

    pub fn draw(o: *Others, c: *canvas.Canvas, r: *const Run, size: f32, x: f32, y: f32, color: Color, clip: canvas.Rect) void {
        for (r.glyphs) |g| o.one(c, r, g, size, x, y, color, clip);
    }
    /// Draw a glyph of a run that starts at (x, y).
    pub fn one(o: *Others, c: *canvas.Canvas, r: *const Run, g: Glyph, size: f32, x: f32, y: f32, color: Color, clip: canvas.Rect) void {
        const quarter = @floor((x + g.x * size) * 4 + 0.5);
        const whole = @floor(quarter / 4);
        const m = o.image(.{
            .font = r.font,
            .glyph = g.glyph,
            .size = @intFromFloat(std.math.clamp(size * 16, 16, 60_000)),
            .shift = @intFromFloat(quarter - whole * 4),
        }) orelse return;
        const px: i32 = @intFromFloat(whole);
        const py: i32 = @intFromFloat(@round(y - g.y * size));
        if (m.px.len == 0) return gfx.stampText(c, .{ .x = m.x, .y = m.y, .w = m.w, .h = m.h, .cov = m.cov }, px, py, color, clip);
        for (0..m.h) |row| for (m.px[row * m.w ..][0..m.w], 0..) |q, col| {
            const at_x = px + m.x + @as(i32, @intCast(col));
            const at_y = py + m.y + @as(i32, @intCast(row));
            if (at_x < 0 or at_y < 0 or at_x >= c.w or at_y >= c.h) continue;
            if (!clip.contains(@as(f32, @floatFromInt(at_x)) + 0.5, @as(f32, @floatFromInt(at_y)) + 0.5)) continue;
            canvas.Canvas.blend(&c.px[@as(usize, @intCast(at_y)) * c.w + @as(usize, @intCast(at_x))], q, @as(f32, @floatFromInt(color.a)) / 255);
        };
    }

    fn image(o: *Others, k: Key) ?Image {
        if (o.images.get(k)) |m| return m;
        if (o.images.count() > 2000) o.forgetImages();
        const m = o.render(k) catch Image{};
        o.images.put(o.gpa, k, m) catch {
            o.gpa.free(m.cov);
            o.gpa.free(m.px);
            return null;
        };
        return m;
    }
    fn render(o: *Others, k: Key) !Image {
        const flags: cozmic.CacheKeyFlags = .DISABLE_HINTING;
        const r = try o.raster.?.rasterize(k.font, k.glyph, @as(f32, @floatFromInt(k.size)) / 16, 400, @as(f32, @floatFromInt(k.shift)) / 4, 0, flags) orelse return .{};
        if (r.width == 0 or r.height == 0) return .{};
        // Pictures of one size only are made smaller here.
        const scale = r.strike_scale;
        const colored = r.pixel_mode == cozmic.raster_ft.FT_PIXEL_MODE_BGRA;
        if (!colored and r.pixel_mode != cozmic.raster_ft.FT_PIXEL_MODE_GRAY) return .{};
        const w: usize = @intFromFloat(@max(@ceil(@as(f32, @floatFromInt(r.width)) * scale), 1));
        const h: usize = @intFromFloat(@max(@ceil(@as(f32, @floatFromInt(r.height)) * scale), 1));
        if (w > 4096 or h > 4096) return .{};
        var m: Image = .{
            .x = @intFromFloat(@round(@as(f32, @floatFromInt(r.left)) * scale)),
            .y = -@as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(r.top)) * scale))),
            .w = w,
            .h = h,
        };
        if (!colored) {
            m.cov = try o.gpa.alloc(u8, w * h);
            @memset(m.cov, 0);
            for (0..@min(h, r.height)) |y| {
                const from = r.rowSlice(@intCast(y));
                const n = @min(from.len, w);
                @memcpy(m.cov[y * w ..][0..n], from[0..n]);
            }
            return m;
        }
        m.px = try o.gpa.alloc(Color, w * h);
        for (0..h) |y| for (0..w) |x| {
            const x0 = part(x, w, r.width);
            const y0 = part(y, h, r.height);
            const x1 = @max(part(x + 1, w, r.width), x0 + 1);
            const y1 = @max(part(y + 1, h, r.height), y0 + 1);
            var sum: [4]u32 = @splat(0);
            for (y0..y1) |sy| {
                const from = r.rowSlice(@intCast(sy));
                for (x0..x1) |sx| if (sx * 4 + 4 <= from.len) for (&sum, from[sx * 4 ..][0..4]) |*s, v| {
                    s.* += v;
                };
            }
            // Its colours have been multiplied by how much of them shows.
            const a = sum[3];
            const n: u32 = @intCast((x1 - x0) * (y1 - y0));
            m.px[y * w + x] = if (a == 0) .clear else .{
                .b = @intCast(@min(sum[0] * 255 / a, 255)),
                .g = @intCast(@min(sum[1] * 255 / a, 255)),
                .r = @intCast(@min(sum[2] * 255 / a, 255)),
                .a = @intCast(a / n),
            };
        };
        return m;
    }
    fn part(i: usize, of: usize, n: usize) usize {
        return i * n / of;
    }

    /// The end of a stretch of `s` that is drawn in one go from here, if the
    /// character at `i` is one for these fonts.
    pub fn end(o: *Others, f: *const gfx.Face, s: []const u8, i: usize) ?usize {
        const first = term.decodeChar(s[i..]);
        const font = o.wanted(f, first, s[i..]) orelse return null;
        const back = bidi.rtl(first.cp);
        const number = bidi.digit(first.cp);
        var n = i + first.len;
        var j = n;
        while (j < s.len) {
            const c = term.decodeChar(s[j..]);
            j += c.len;
            if (joined(c.cp)) {
                n = j;
                continue;
            }
            if (back and !number and c.cp == ' ') continue;
            if (bidi.rtl(c.cp) != back or bidi.digit(c.cp) != number) break;
            if ((o.wanted(f, c, s[j - c.len ..]) orelse break) != font) break;
            n = j;
        }
        return n;
    }
    fn wanted(o: *Others, f: *const gfx.Face, c: term.Char, s: []const u8) ?u8 {
        if (c.cp < 0x300 and !std.mem.startsWith(u8, s[c.len..], "\u{fe0f}")) return null;
        if (joined(c.cp)) return null;
        const picture = c.wide or emoji(c.cp) or c.cp < 0x300;
        if (!picture and !joins(c.cp) and f.glyphOf(c.cp)[1] != 0) return null;
        return o.pick(c.cp, picture);
    }
    /// Whether a cell is one for these fonts.
    pub fn wants(o: *Others, f: *const gfx.Face, c: term.Cell) bool {
        if (c.cp < 0x300 and c.mark == 0) return false;
        var buf: [8]u8 = undefined;
        const s = term.textOf(c, &buf);
        const picture = emoji(c.cp) or std.mem.find(u8, s, "\u{fe0f}") != null;
        // A letter with one mark works without, if both are there.
        const lone = c.mark == 0 or (c.mark < 0x110000 and f.glyphOf(c.mark)[1] != 0);
        if (!picture and !joins(c.cp) and lone and f.glyphOf(c.cp)[1] != 0) return false;
        return o.pick(c.cp, picture) != null;
    }
};

test "ranges of characters" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const s = try Others.parse(arena.allocator(), "/a b/c.ttf\t65536\t20-7e a0 1f600-1f64f");
    try t.expectEqualStrings("/a b/c.ttf", s.file);
    try t.expectEqual(65536, s.index);
    try t.expect(s.covers('A') and s.covers(0xa0) and s.covers(0x1f64f));
    try t.expect(!s.covers(0x7f) and !s.covers(0x1f650) and !s.covers(0x1f));
}

test "letters are put together" {
    const t = std.testing;
    var o: Others = .init(t.allocator, t.io);
    defer o.deinit();
    // Which fonts there are depends on the system.
    if (o.shape("\u{645}\u{631}")) |r| {
        try t.expect(r.rtl and r.glyphs.len > 0 and r.w > 0);
        // The first letter is on the right.
        try t.expect(r.glyphs[0].at > r.glyphs[r.glyphs.len - 1].at);
    }
    if (o.shape("👨‍👩‍👧")) |r| if (r.font == 0) {
        try t.expectEqual(1, r.glyphs.len);
        const m = o.image(.{ .font = 0, .glyph = r.glyphs[0].glyph, .size = 320, .shift = 0 }).?;
        try t.expect(m.px.len > 0);
    };
}
