//! Windows, menus and labels in pixels, above the terminal's text: any font,
//! any size, any position. One image holds all of it.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const canvas = @import("canvas.zig");
const gfx = @import("gfx.zig");
const icons = @import("icons.zig");
const lucide = @import("lucide.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Canvas = canvas.Canvas;
const Color = canvas.Color;
const Rect = canvas.Rect;

pub const everywhere: Rect = .{ .x = 0, .y = 0, .w = 1e6, .h = 1e6 };

pub const FaceName = enum { ui, bold, code, italic, slant, mono };
pub const Align = enum { left, center, right };

const Op = struct {
    clip: Rect,
    what: union(enum) {
        shape: canvas.Shape,
        text: struct { face: FaceName, size: f32, x: f32, y: f32, color: Color, s: []const u8 },
        image: struct { at: *const Canvas, x: f32, y: f32 },
    },
};
const Hit = struct { r: Rect, act: ui.Act };

pub const Sym = lucide.Sym;

const Sheet = struct { ops: std.ArrayList(Op) = .empty, id: u32, z: i32, hash: u64 = 0, shown: bool = false };

pub const Gui = struct {
    /// Changes with the fonts.
    version: u32 = 0,
    gpa: Allocator,
    faces: std.EnumArray(FaceName, gfx.Face),
    /// Fonts are only read when something needs them.
    state: enum { unread, ready, missing } = .unread,
    /// What goes above the terminal's text, and pages that go below it.
    above: Sheet = .{ .id = 9, .z = 5 },
    below: Sheet = .{ .id = 10, .z = -30 },
    /// Where drawing goes now.
    to_below: bool = false,
    hits: std.ArrayList(Hit) = .empty,
    clip: Rect = everywhere,
    images: std.AutoHashMapUnmanaged(u64, ?Canvas) = .empty,
    /// Zed's preferences, icon themes and font names; never freed early.
    arena: std.heap.ArenaAllocator,
    zed: icons.Zed = .{},
    themes: std.ArrayList(icons.Theme) = .empty,
    listed: bool = false,
    theme: ?usize = null,
    families: []const []const u8 = &.{},

    pub fn init(gpa: Allocator) Gui {
        return .{ .gpa = gpa, .faces = .initFill(.init(gpa)), .arena = .init(gpa) };
    }
    pub fn deinit(g: *Gui) void {
        for (&g.faces.values) |*f| f.deinit();
        g.forgetImages();
        g.images.deinit(g.gpa);
        g.above.ops.deinit(g.gpa);
        g.below.ops.deinit(g.gpa);
        g.hits.deinit(g.gpa);
        g.arena.deinit();
    }
    fn forgetImages(g: *Gui) void {
        var it = g.images.valueIterator();
        while (it.next()) |v| if (v.*) |*c| c.deinit();
        g.images.clearRetainingCapacity();
    }

    pub fn clear(g: *Gui) void {
        g.above.ops.clearRetainingCapacity();
        g.below.ops.clearRetainingCapacity();
        g.to_below = false;
        g.hits.clearRetainingCapacity();
        g.clip = everywhere;
    }

    /// Draw under the terminal's text and its pop-ups, or above them again.
    pub fn lower(g: *Gui, on: bool) void {
        g.to_below = on;
    }
    fn add(g: *Gui, op: Op) void {
        (if (g.to_below) &g.below else &g.above).ops.append(g.gpa, op) catch {};
    }
    fn stale(g: *Gui) void {
        g.above.hash = 0;
        g.below.hash = 0;
    }

    // ---- fonts -----------------------------------------------------------

    /// Whether pixel windows can be shown at all.
    pub fn ready(g: *Gui, a: *App) bool {
        if (!a.t.graphics) return false;
        if (g.state == .unread) g.loadFonts(a);
        return g.state == .ready;
    }

    pub fn uiFont(g: *const Gui, a: *const App) []const u8 {
        const own = a.store.texts.get(.ui_font);
        return if (own.len > 0) own else if (g.zed.ui_font.len > 0) g.zed.ui_font else "sans-serif";
    }
    pub fn codeFont(g: *const Gui, a: *const App) []const u8 {
        const own = a.store.texts.get(.code_font);
        return if (own.len > 0) own else if (g.zed.code_font.len > 0) g.zed.code_font else "monospace";
    }

    const code_faces = [_]FaceName{ .code, .italic, .mono };
    /// Draw ligatures in code from now on, or not.
    pub fn setLigatures(g: *Gui, on: bool) void {
        for (code_faces) |x| g.faces.getPtr(x).ligatures = on;
        g.version += 1;
        g.stale();
    }

    pub fn loadFonts(g: *Gui, a: *App) void {
        for (&g.faces.values) |*f| {
            f.deinit();
            f.* = .init(g.gpa);
        }
        g.stale();
        g.version += 1;
        for (code_faces) |x| g.faces.getPtr(x).code = true;
        for (code_faces) |x| g.faces.getPtr(x).ligatures = a.set.ligatures;
        const al = a.frame.allocator();
        const strong = std.math.clamp(a.set.ui_weight + 250, 600, 900);
        const want = [_]struct { FaceName, []const u8, []const u8 }{
            .{ .ui, g.uiFont(a), styled(al, "", a.set.ui_weight) },
            .{ .bold, g.uiFont(a), styled(al, "", strong) },
            .{ .code, g.codeFont(a), styled(al, "", a.set.code_weight) },
            .{ .italic, g.codeFont(a), styled(al, ":italic", a.set.code_weight) },
            .{ .slant, g.uiFont(a), styled(al, ":italic", a.set.ui_weight) },
            // Code between other text, which must not look thinner.
            .{ .mono, g.codeFont(a), styled(al, "", @max(a.set.code_weight, a.set.ui_weight)) },
        };
        // Each search is a program of its own, so run them side by side.
        const Search = struct {
            file: ?[]u8 = null,
            thread: ?std.Thread = null,
            fn run(s: *@This(), gpa: Allocator, io: Io, family: []const u8, style: []const u8) void {
                s.file = findFont(gpa, io, family, style) catch null;
            }
        };
        var found: [want.len][2]Search = @splat(@splat(.{}));
        for (want, &found) |w, *two| for (two, [_][]const u8{ w[1], if (w[0] == .ui or w[0] == .bold or w[0] == .slant) "DejaVu Sans" else "DejaVu Sans Mono" }) |*s, family| {
            s.thread = std.Thread.spawn(.{}, Search.run, .{ s, g.gpa, a.io, family, w[2] }) catch null;
            if (s.thread == null) s.run(g.gpa, a.io, family, w[2]);
        };
        // The second fills in characters the first lacks.
        for (want, &found) |w, *two| for (two) |*s| {
            if (s.thread) |t| t.join();
            const file = s.file orelse continue;
            defer g.gpa.free(file);
            g.faces.getPtr(w[0]).add(a.io, file) catch {};
        };
        g.state = if (g.faces.get(.ui).fonts.items.len > 0 and g.faces.get(.bold).fonts.items.len > 0 and g.faces.get(.code).fonts.items.len > 0) .ready else .missing;
    }

    fn styled(al: Allocator, slant: []const u8, weight: i32) []const u8 {
        return std.fmt.allocPrint(al, "{s}:weight={d}", .{ slant, fcWeight(weight) }) catch slant;
    }

    /// Fontconfig counts weights in its own way.
    fn fcWeight(css: i32) i32 {
        const known = [_][2]i32{ .{ 100, 0 }, .{ 200, 40 }, .{ 300, 50 }, .{ 400, 80 }, .{ 500, 100 }, .{ 600, 180 }, .{ 700, 200 }, .{ 800, 205 }, .{ 900, 210 } };
        for (known[0 .. known.len - 1], known[1..]) |x, y| if (css <= y[0]) {
            return x[1] + @divTrunc((@max(css, x[0]) - x[0]) * (y[1] - x[1]) + 50, y[0] - x[0]);
        };
        return known[known.len - 1][1];
    }

    test fcWeight {
        const t = std.testing;
        try t.expectEqual(0, fcWeight(100));
        try t.expectEqual(80, fcWeight(400));
        try t.expectEqual(90, fcWeight(450));
        try t.expectEqual(200, fcWeight(700));
        try t.expectEqual(210, fcWeight(900));
    }

    fn findFont(gpa: Allocator, io: Io, family: []const u8, style: []const u8) ![]u8 {
        // These characters mean something in a font pattern.
        var name: std.ArrayList(u8) = .empty;
        defer name.deinit(gpa);
        for (family) |c| {
            if (std.mem.findScalar(u8, "\\-:,", c) != null) try name.append(gpa, '\\');
            try name.append(gpa, c);
        }
        try name.appendSlice(gpa, style);
        try name.appendSlice(gpa, ":fontformat=TrueType");
        const r = try std.process.run(gpa, io, .{ .argv = &.{ "fc-match", "-f", "%{file}", "--", name.items }, .stdout_limit = .limited(4096), .stderr_limit = .limited(4096) });
        defer gpa.free(r.stderr);
        errdefer gpa.free(r.stdout);
        if (!r.term.success() or r.stdout.len == 0) return error.NoFont;
        return r.stdout;
    }

    /// Every installed font family, for the font menus.
    pub fn allFamilies(g: *Gui, a: *App) []const []const u8 {
        if (g.families.len > 0) return g.families;
        const alloc = g.arena.allocator();
        const r = std.process.run(alloc, a.io, .{ .argv = &.{ "fc-list", ":fontformat=TrueType", "-f", "%{family[0]}\n" }, .stdout_limit = .limited(4 << 20), .stderr_limit = .limited(4096) }) catch return &.{};
        var out: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, r.stdout, '\n');
        while (it.next()) |s| if (s[0] != '.') out.append(alloc, s) catch return &.{};
        std.mem.sort([]const u8, out.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.ascii.lessThanIgnoreCase(x, y);
            }
        }.less);
        var n: usize = 0;
        for (out.items) |s| if (n == 0 or !std.mem.eql(u8, out.items[n - 1], s)) {
            out.items[n] = s;
            n += 1;
        };
        g.families = out.items[0..n];
        return g.families;
    }

    // ---- icon themes -----------------------------------------------------

    pub fn iconThemes(g: *Gui, a: *App) []const icons.Theme {
        if (!g.listed) {
            g.listed = true;
            icons.list(g.arena.allocator(), a.io, a.env.get("HOME"), if (a.store.path) |p| std.fs.path.dirname(p) else null, &g.themes) catch {};
        }
        return g.themes.items;
    }

    pub fn iconTheme(g: *const Gui, a: *const App) []const u8 {
        const own = a.store.texts.get(.icon_theme);
        return if (own.len > 0) own else g.zed.icons;
    }

    /// Follow the chosen icon theme.
    pub fn pickIcons(g: *Gui, a: *App) void {
        g.forgetImages();
        g.stale();
        g.theme = null;
        const name = g.iconTheme(a);
        if (name.len == 0 or !a.t.graphics or std.mem.eql(u8, name, plain_icons)) return;
        for (g.iconThemes(a), 0..) |t, i| if (std.mem.eql(u8, t.name, name)) {
            g.theme = i;
        };
    }
    pub const plain_icons = "Simple outlines";

    /// A picture for a file or folder, `size` pixels square.
    pub fn fileIcon(g: *Gui, a: *App, name: []const u8, dir: ?bool, size: usize) ?*const Canvas {
        return g.iconFrom(a, g.theme orelse return null, name, dir, size);
    }
    pub fn iconFrom(g: *Gui, a: *App, theme: usize, name: []const u8, dir: ?bool, size: usize) ?*const Canvas {
        const t = &g.themes.items[theme];
        const rel = (if (dir) |open| t.folder(name, open) else t.file(name)) orelse return null;
        var h: std.hash.Wyhash = .init(theme);
        h.update(rel);
        h.update(std.mem.asBytes(&size));
        const e = g.images.getOrPut(g.gpa, h.final()) catch return null;
        if (!e.found_existing) {
            e.value_ptr.* = null;
            const path = std.fs.path.join(g.gpa, &.{ t.dir, rel }) catch return null;
            defer g.gpa.free(path);
            const src = Io.Dir.cwd().readFileAlloc(a.io, path, g.gpa, .limited(1 << 20)) catch return null;
            defer g.gpa.free(src);
            e.value_ptr.* = gfx.svg(g.gpa, src, size, a.th.dim) catch null;
        }
        // Pointers into the map move when it grows; the pixels stay.
        const c = e.value_ptr.* orelse return null;
        const own = a.frame.allocator().create(Canvas) catch return null;
        own.* = c;
        return own;
    }

    // ---- drawing ---------------------------------------------------------

    pub fn shape(g: *Gui, r: Rect, radius: f32, color: Color) void {
        g.add(.{ .clip = g.clip, .what = .{ .shape = .{ .rect = r, .radii = @splat(radius), .color = color } } });
    }
    pub fn corners(g: *Gui, r: Rect, radii: [4]f32, color: Color) void {
        g.add(.{ .clip = g.clip, .what = .{ .shape = .{ .rect = r, .radii = radii, .color = color } } });
    }
    /// A filled box with a thin edge.
    pub fn box(g: *Gui, r: Rect, radius: f32, edge: Color, fill: Color) void {
        g.shape(r, radius, edge);
        g.shape(r.inset(1), @max(radius - 1, 0), fill);
    }
    /// A floating surface: shadow, edge, fill.
    pub fn surface(g: *Gui, a: *App, r: Rect, radius: f32) void {
        g.surfaceOf(a, r, radius, a.th.pop);
    }
    pub fn surfaceOf(g: *Gui, a: *App, r: Rect, radius: f32, fill: Color) void {
        const drop: Rect = .{ .x = r.x, .y = r.y + radius * 0.6, .w = r.w, .h = r.h };
        g.add(.{ .clip = g.clip, .what = .{ .shape = .{ .rect = drop, .radii = @splat(radius), .color = Color.hex(0).alpha(if (a.th.dark) 0.5 else 0.2), .blur = radius * 2.5 } } });
        g.box(r, radius, a.th.border, fill);
    }
    pub fn hit(g: *Gui, r: Rect, act: ui.Act) void {
        // Only what can be seen can be clicked.
        const x = @max(r.x, g.clip.x);
        const y = @max(r.y, g.clip.y);
        const c: Rect = .{ .x = x, .y = y, .w = @min(r.right(), g.clip.right()) - x, .h = @min(r.bottom(), g.clip.bottom()) - y };
        if (c.w > 0 and c.h > 0) g.hits.append(g.gpa, .{ .r = c, .act = act }) catch {};
    }
    pub fn hitAt(g: *const Gui, x: f32, y: f32) ?ui.Act {
        var i = g.hits.items.len;
        while (i > 0) {
            i -= 1;
            if (g.hits.items[i].r.contains(x, y)) return g.hits.items[i].act;
        }
        return null;
    }

    pub fn width(g: *const Gui, face: FaceName, size: f32, s: []const u8) f32 {
        return g.faces.getPtrConst(face).width(size, s);
    }
    /// One line of text, centred in the height of `r` and cut to its width.
    /// `s` has to live until the frame is drawn. Returns the width used.
    pub fn text(g: *Gui, a: *App, face: FaceName, size: f32, r: Rect, al: Align, color: Color, s: []const u8) f32 {
        if (r.w <= 0) return 0;
        const f = g.faces.getPtr(face);
        var str = s;
        var w = f.width(size, s);
        if (w > r.w + 0.5) {
            const n = f.fit(size, s, r.w - f.width(size, "…"));
            str = std.mem.concat(a.frame.allocator(), u8, &.{ std.mem.trimEnd(u8, s[0..n], " "), "…" }) catch return 0;
            w = f.width(size, str);
        }
        const x = switch (al) {
            .left => r.x,
            .center => r.x + (r.w - w) / 2,
            .right => r.right() - w,
        };
        g.add(.{ .clip = g.clip, .what = .{ .text = .{ .face = face, .size = size, .x = x, .y = @round(r.y) + f.baseline(size, r.h), .color = color, .s = str } } });
        return w;
    }

    pub fn picture(g: *Gui, c: *const Canvas, x: f32, y: f32) void {
        g.add(.{ .clip = g.clip, .what = .{ .image = .{ .at = c, .x = @round(x), .y = @round(y) } } });
    }

    /// A symbol centred in `r`.
    pub fn sym(g: *Gui, a: *App, s: Sym, r: Rect, size: f32, color: Color) void {
        const n: usize = @intFromFloat(@max(@round(size), 4));
        const c = g.symImage(a, s, n, color) orelse return;
        g.picture(c, r.x + (r.w - @round(size)) / 2, r.y + (r.h - @round(size)) / 2);
    }
    pub fn symImage(g: *Gui, a: *App, s: Sym, n: usize, color: Color) ?*const Canvas {
        var h: std.hash.Wyhash = .init(777);
        h.update(std.mem.asBytes(&n));
        h.update(std.mem.asBytes(&color));
        h.update(@tagName(s));
        const e = g.images.getOrPut(g.gpa, h.final()) catch return null;
        if (!e.found_existing) {
            e.value_ptr.* = null;
            const src = std.fmt.allocPrint(g.gpa, "<svg viewBox='0 0 24 24'><g fill='none' stroke='currentColor' stroke-width='{s}'>{s}</g></svg>", .{ if (n < 14) "2.3" else "2", lucide.shapes(s) }) catch return null;
            defer g.gpa.free(src);
            e.value_ptr.* = gfx.svg(g.gpa, src, n, color) catch null;
        }
        const own = a.frame.allocator().create(Canvas) catch return null;
        own.* = e.value_ptr.* orelse return null;
        return own;
    }

    /// A line of text as a picture, for beside the code.
    pub fn textImage(g: *Gui, a: *App, face: FaceName, size: f32, color: Color, s: []const u8) ?*const Canvas {
        var h: std.hash.Wyhash = .init(778);
        h.update(std.mem.asBytes(&size));
        h.update(&.{ @backingInt(face), color.r, color.g, color.b });
        h.update(std.mem.asBytes(&g.version));
        h.update(s);
        const e = g.images.getOrPut(g.gpa, h.final()) catch return null;
        if (!e.found_existing) {
            e.value_ptr.* = null;
            const f = g.faces.getPtr(face);
            const high = @ceil(size * 1.3);
            var c: Canvas = .{ .gpa = g.gpa };
            c.reset(@intFromFloat(@ceil(f.width(size, s)) + 2), @intFromFloat(high)) catch return null;
            _ = f.draw(&c, size, 0, f.baseline(size, high), color, s, everywhere);
            e.value_ptr.* = c;
        }
        const own = a.frame.allocator().create(Canvas) catch return null;
        own.* = e.value_ptr.* orelse return null;
        return own;
    }

    // ---- output ----------------------------------------------------------

    pub fn flush(g: *Gui, a: *App) !void {
        if (!a.t.graphics) return;
        try g.flushSheet(a, &g.below);
        try g.flushSheet(a, &g.above);
    }
    fn flushSheet(g: *Gui, a: *App, sheet: *Sheet) !void {
        if (sheet.ops.items.len == 0) {
            if (sheet.shown) try a.t.removeImage(sheet.id);
            sheet.shown = false;
            sheet.hash = 0;
            return;
        }
        const W = @as(f32, @floatFromInt(a.t.cols)) * a.t.cw;
        const H = @as(f32, @floatFromInt(a.t.rows)) * a.t.ch;
        var h: std.hash.Wyhash = .init(2);
        var x0 = W;
        var y0 = H;
        var x1: f32 = 0;
        var y1: f32 = 0;
        for (sheet.ops.items) |op| {
            h.update(std.mem.asBytes(&op.clip));
            var r: Rect = undefined;
            switch (op.what) {
                .shape => |s| {
                    h.update(std.mem.asBytes(&s));
                    r = s.rect.inset(-s.blur);
                },
                .text => |t| {
                    h.update(std.mem.asBytes(&[_]f32{ t.size, t.x, t.y }));
                    h.update(&.{ @backingInt(t.face), t.color.r, t.color.g, t.color.b, t.color.a });
                    h.update(t.s);
                    h.update(&.{0});
                    r = .{ .x = t.x - t.size, .y = t.y - 1.5 * t.size, .w = g.width(t.face, t.size, t.s) + 2 * t.size, .h = 2.5 * t.size };
                },
                .image => |i| {
                    h.update(std.mem.asBytes(&[_]f32{ i.x, i.y }));
                    h.update(std.mem.asBytes(&@intFromPtr(i.at.px.ptr)));
                    r = .{ .x = i.x, .y = i.y, .w = @floatFromInt(i.at.w), .h = @floatFromInt(i.at.h) };
                },
            }
            x0 = @min(x0, @max(r.x, op.clip.x));
            y0 = @min(y0, @max(r.y, op.clip.y));
            x1 = @max(x1, @min(r.right(), op.clip.right()));
            y1 = @max(y1, @min(r.bottom(), op.clip.bottom()));
        }
        const now = h.final();
        if (now == sheet.hash and sheet.shown and !a.force) return;
        sheet.hash = now;
        x0 = @floor(@max(x0, 0));
        y0 = @floor(@max(y0, 0));
        x1 = @ceil(@min(x1, W));
        y1 = @ceil(@min(y1, H));
        if (x1 <= x0 or y1 <= y0) return;
        const c = &a.paint;
        try c.reset(@intFromFloat(x1 - x0), @intFromFloat(y1 - y0));
        for (sheet.ops.items) |op| {
            const clip: Rect = .{ .x = op.clip.x - x0, .y = op.clip.y - y0, .w = op.clip.w, .h = op.clip.h };
            switch (op.what) {
                .shape => |s| {
                    c.limit = clip;
                    c.shape(s, x0, y0);
                    c.limit = null;
                },
                .text => |t| _ = g.faces.getPtr(t.face).draw(c, t.size, t.x - x0, t.y - y0, t.color, t.s, clip),
                .image => |i| c.paste(i.at, i.x - x0, i.y - y0, clip),
            }
        }
        try a.t.image(sheet.id, sheet.z, x0, y0, c);
        sheet.shown = true;
    }
};
