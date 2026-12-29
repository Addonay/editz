//! PDF files: all pages below each other, drawn by poppler's `pdftoppm` in the
//! background. Only what shows, and the page after it, is ever drawn.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const ui = @import("../ui/ui.zig");
const gui = @import("../screen/gui.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const window = @import("../settings/window.zig");
const notebook = @import("../notebook/notebook.zig");
const pictures = @import("pictures.zig");
const pages = @import("page.zig");
const Doc = @import("../text/doc.zig").Doc;
const App = ui.App;
const Box = ui.Box;
const Rect = canvas.Rect;
const Color = canvas.Color;
const key = term.key;

/// Larger pages are stretched instead.
const most_side = 6000;

pub fn wanted(name: []const u8, start: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".pdf") and std.mem.startsWith(u8, start, "%PDF-");
}

/// What is known about the PDF of a document.
pub const File = struct {
    gpa: Allocator,
    job: ?*Job = null,
    /// The version of the document that was asked about.
    asked: ?u64 = null,
    /// Changes when the pages do.
    edition: u64 = 0,
    /// In points.
    sizes: []const [2]f32 = &.{},
    why: []const u8 = "",
    /// Which picture of a page was ready last.
    last: std.AutoHashMapUnmanaged(usize, u64) = .empty,
    /// Pixels for a point of 1/72 inch; 0 fits the width.
    zoom: f32 = 0,

    pub fn destroy(f: *File) void {
        if (f.job) |j| j.destroy();
        f.gpa.free(f.sizes);
        f.last.deinit(f.gpa);
        f.gpa.destroy(f);
    }
    fn widest(f: *const File) f32 {
        var w: f32 = 1;
        for (f.sizes) |s| w = @max(w, s[0]);
        return w;
    }
};

const Job = struct {
    gpa: Allocator,
    io: Io,
    path: []const u8,
    wake: i32,
    news: *std.atomic.Value(u32),
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    sizes: []const [2]f32 = &.{},
    why: []const u8 = "",

    fn destroy(j: *Job) void {
        if (j.thread) |t| t.join();
        j.gpa.free(j.path);
        j.gpa.free(j.sizes);
        j.gpa.destroy(j);
    }
    fn run(j: *Job) void {
        j.why = if (j.ask()) |_| "" else |e| switch (e) {
            error.FileNotFound => "PDF files need pdfinfo and pdftoppm, from poppler-utils",
            error.Locked => "This PDF file needs a password",
            else => "This PDF file cannot be read",
        };
        j.done.store(true, .release);
        _ = j.news.fetchAdd(1, .release);
        _ = linux.write(j.wake, std.mem.asBytes(&@as(u64, 1)), 8);
    }
    fn ask(j: *Job) !void {
        const r = try std.process.run(j.gpa, j.io, .{ .argv = &.{ "pdfinfo", "-f", "1", "-l", "1000000", j.path }, .stdout_limit = .limited(128 << 20), .stderr_limit = .limited(1 << 20) });
        defer j.gpa.free(r.stdout);
        defer j.gpa.free(r.stderr);
        if (std.mem.find(u8, r.stderr, "password") != null) return error.Locked;
        j.sizes = try sizesOf(j.gpa, r.stdout);
        if (j.sizes.len == 0) return error.NoPages;
    }
};

/// Read lines like `Page  3 size: 612 x 792 pts (letter)` and `Page 3 rot: 90`.
fn sizesOf(gpa: Allocator, s: []const u8) ![]const [2]f32 {
    var out: std.ArrayList([2]f32) = .empty;
    errdefer out.deinit(gpa);
    var lines = std.mem.splitScalar(u8, s, '\n');
    while (lines.next()) |l| {
        if (!std.mem.startsWith(u8, l, "Page ")) continue;
        var it = std.mem.tokenizeAny(u8, l[5..], " \r");
        const n = std.fmt.parseInt(usize, it.next() orelse continue, 10) catch continue;
        const what = it.next() orelse continue;
        if (std.mem.eql(u8, what, "size:") and n == out.items.len + 1) {
            const w = std.fmt.parseFloat(f32, it.next() orelse "") catch 612;
            _ = it.next();
            const h = std.fmt.parseFloat(f32, it.next() orelse "") catch 792;
            try out.append(gpa, .{ std.math.clamp(w, 1, 20_000), std.math.clamp(h, 1, 20_000) });
        } else if (std.mem.eql(u8, what, "rot:") and n >= 1 and n <= out.items.len) {
            const turn = std.fmt.parseInt(u32, it.next() orelse "0", 10) catch 0;
            if (turn % 180 == 90) std.mem.swap(f32, &out.items[n - 1][0], &out.items[n - 1][1]);
        }
    }
    return out.toOwnedSlice(gpa);
}

/// Up to date, or on its way there.
fn of(a: *App, d: *Doc) !*File {
    const f = d.pdf orelse blk: {
        const f = try a.gpa.create(File);
        f.* = .{ .gpa = a.gpa };
        d.pdf = f;
        break :blk f;
    };
    if (f.job) |j| if (j.done.load(.acquire)) {
        f.job = null;
        defer j.destroy();
        // While it is being written again, the old pages stay.
        if (j.sizes.len > 0 or f.sizes.len == 0) {
            std.mem.swap([]const [2]f32, &f.sizes, &j.sizes);
            f.why = j.why;
            f.edition += 1;
        }
    };
    if (f.job == null and f.asked != d.version) if (d.path) |p| {
        f.asked = d.version;
        const j = try a.gpa.create(Job);
        errdefer a.gpa.destroy(j);
        j.* = .{ .gpa = a.gpa, .io = a.io, .path = try a.gpa.dupe(u8, p), .wake = a.pics.wake, .news = &a.pics.done };
        errdefer a.gpa.free(j.path);
        j.thread = try std.Thread.spawn(.{}, Job.run, .{j});
        f.job = j;
    };
    return f;
}

// ---- where pages are -------------------------------------------------------

const Plan = struct {
    f: *const File,
    /// Pixels for a point.
    k: f32,
    gap: f32,

    fn top(p: Plan, page: usize) f32 {
        var y = p.gap;
        for (p.f.sizes[0..@min(page, p.f.sizes.len)]) |s| y += @round(s[1] * p.k) + p.gap;
        return y;
    }
    fn height(p: Plan) f32 {
        return p.top(p.f.sizes.len);
    }
    /// The page at `y`, or the one above when it is between two.
    fn at(p: Plan, y: f32) usize {
        var bottom = p.gap;
        for (p.f.sizes, 0..) |s, i| {
            bottom += @round(s[1] * p.k) + p.gap;
            if (y < bottom) return i;
        }
        return p.f.sizes.len -| 1;
    }
};
fn plan(a: *App, f: *const File, w: f32) Plan {
    const gap = @round(12 * a.u());
    return .{ .f = f, .gap = gap, .k = if (f.zoom > 0) f.zoom else @max((w - 2 * gap) / f.widest(), 0.05) };
}
/// Pixels for a point at 100%.
fn natural(a: *App) f32 {
    return 96.0 / 72.0 * a.u();
}
fn now(a: *App, f: *const File) Plan {
    return plan(a, f, a.px(a.p.code).w);
}

/// The page in the middle of the view.
fn current(a: *App, d: *const Doc, f: *const File) usize {
    return now(a, f).at(@as(f32, @floatFromInt(d.view_top)) + a.p.page.seen / 2);
}
/// For the status bar.
pub fn describe(a: *App, d: *const Doc) []const u8 {
    const f = d.pdf orelse return "";
    if (f.sizes.len == 0) return "";
    return a.print("{d:.0}%   page {d} of {d}", .{ 100 * now(a, f).k / natural(a), current(a, d, f) + 1, f.sizes.len });
}

// ---- drawing ---------------------------------------------------------------

pub fn draw(a: *App, d: *Doc, b: Box) void {
    const st = &a.p.page;
    const body = a.px(b);
    const u = a.u();
    // The layout of another file is not kept.
    st.made = 0;
    st.links = &.{};
    const f = of(a, d) catch return;
    if (f.sizes.len == 0) {
        _ = a.put(b.x + 2, b.y + 1, b.w - 4, if (f.why.len > 0) a.th.warn else a.th.dim, if (f.why.len > 0) f.why else "Opening…");
        return;
    }
    const p = plan(a, f, body.w);
    st.seen = body.h;
    st.height = p.height();
    // Another zoom or width keeps what is in the middle there.
    if (st.of == d.uid and st.scale != p.k and st.scale > 0) {
        const old: Plan = .{ .f = f, .k = st.scale, .gap = p.gap };
        const mid = @as(f32, @floatFromInt(d.view_top)) + body.h / 2;
        const i = old.at(mid);
        const y = p.top(i) + (mid - old.top(i)) * p.k / st.scale - body.h / 2;
        if (d.view_top > 0) d.view_top = @intFromFloat(@max(y, 0));
        const mx = @as(f32, @floatFromInt(d.view_left)) + body.w / 2;
        d.view_left = @intFromFloat(@max(mx * p.k / st.scale - body.w / 2, 0));
    }
    st.of = d.uid;
    st.scale = p.k;
    const most = @max(st.height - body.h, 0);
    const wide = f.widest() * p.k + 2 * p.gap;
    const most_x = @max(wide - body.w, 0);
    d.view_top = @min(d.view_top, @as(usize, @intFromFloat(most)));
    d.view_left = @min(d.view_left, @as(usize, @intFromFloat(most_x)));

    a.g.lower(true);
    a.g.clip = body;
    const first = p.at(@floatFromInt(d.view_top));
    var y = body.y + p.top(first) - @as(f32, @floatFromInt(d.view_top));
    for (first..f.sizes.len) |i| {
        const s = f.sizes[i];
        const w = @round(s[0] * p.k);
        const h = @round(s[1] * p.k);
        const x = if (most_x > 0) body.x + (wide - w) / 2 - @as(f32, @floatFromInt(d.view_left)) else body.x + (body.w - w) / 2;
        const r: Rect = .{ .x = @round(x), .y = @round(y), .w = w, .h = h };
        y += h + p.gap;
        const cut = @min(most_side / @max(w, h), 1);
        const id = Id{ .doc = d.uid, .edition = f.edition, .page = i, .w = @intFromFloat(@max(@round(w * cut), 1)), .h = @intFromFloat(@max(@round(h * cut), 1)) };
        const shot = a.pics.page(id.hash(), d.path orelse "", i + 1, .{ id.w, id.h });
        if (r.y >= body.bottom()) break; // the one after, to have it ready
        a.g.shape(.{ .x = r.x - 1, .y = r.y - 1, .w = r.w + 2, .h = r.h + 2 }, 0, a.th.border);
        a.g.shape(r, 0, .hex(0xffffff));
        if (shot) |x1| if (x1.ready()) {
            f.last.put(f.gpa, i, id.hash()) catch {};
            _ = notebook.putShot(a, x1, cut == 1, r, body);
            continue;
        };
        // The old one stands in while a new one is made.
        if (f.last.get(i)) |old| if (a.pics.kept(old)) |x1| if (x1.ready()) {
            _ = notebook.putShot(a, x1, false, r, body);
            continue;
        };
        const label = if (shot != null and shot.?.failed()) "This page cannot be shown" else a.print("{d}", .{i + 1});
        _ = a.g.text(a, .ui, 13 * u, .{ .x = r.x, .y = @max(r.y, body.y), .w = r.w, .h = @min(r.bottom(), body.bottom()) - @max(r.y, body.y) }, .center, .hex(0x9a9a9a), label);
    }
    a.g.lower(false);
    a.g.clip = gui.everywhere;
    controls(a, d, f, p, body);
    const cw = a.t.cw;
    const n = a.bars.items.len;
    a.addBar(.{ .of = .page }, .{ .x = body.right() - cw, .y = body.y, .w = cw, .h = body.h }, false, d.view_top, @intFromFloat(most), body.h / @max(st.height, 1));
    if (most_x > 0) a.addBar(.{ .of = .changes_x }, a.below(.{ .x = b.x, .y = b.y + b.h - 1, .w = b.w, .h = 1 }), true, d.view_left, @intFromFloat(most_x), body.w / wide);
    // Again above the pages, which would hide them.
    for (a.bars.items[n..]) |x| a.g.shape(x.thumb, 3 * u, Color.hex(0x808080).alpha(0.75));
}
const Id = struct {
    doc: u64,
    edition: u64,
    page: u64,
    w: u32,
    h: u32,
    fn hash(x: Id) u64 {
        return std.hash.Wyhash.hash(0x9df, std.mem.asBytes(&[_]u64{ x.doc, x.edition, x.page, x.w, x.h }));
    }
};

/// The page number and the zoom, over the pages.
fn controls(a: *App, d: *Doc, f: *const File, p: Plan, body: Rect) void {
    const th = a.th;
    const u = a.u();
    const size = 12.5 * u;
    const place_ = a.print("{d} / {d}", .{ current(a, d, f) + 1, f.sizes.len });
    const zoom = a.print("{d:.0}%", .{100 * p.k / natural(a)});
    const cell = 28 * u;
    const pw = @round(a.g.width(.ui, size, place_) + 22 * u);
    const zw = @round(@max(a.g.width(.ui, size, zoom) + 12 * u, 48 * u));
    const w = pw + zw + 3 * cell + 6 * u;
    const h = @round(32 * u);
    if (body.w < w + 40 * u or body.h < 3 * h) return;
    const r: Rect = .{ .x = @round(body.right() - w - 18 * u), .y = @round(body.y + 12 * u), .w = w, .h = h };
    // Without a shadow, which would not look right on paper.
    a.g.box(r, 8 * u, th.bg.mix(th.fg, 0.25), th.pop);
    a.hitRect(r, .{ .page = .nothing });
    _ = a.g.text(a, .ui, size, .{ .x = r.x + 11 * u, .y = r.y, .w = pw, .h = h }, .left, th.dim, place_);
    var x = r.x + pw;
    for ([_]pages.Act{ .zoom_out, .zoom_reset, .zoom_in, .fit }, [_]gui.Sym{ .minus, .minus, .plus, .maximize }) |act, icon| {
        const q: Rect = .{ .x = x, .y = r.y + 3 * u, .w = if (act == .zoom_reset) zw else cell, .h = h - 6 * u };
        x += q.w;
        const over = a.hovered(.{ .page = act });
        if (over) a.g.shape(q, 5 * u, th.pop.mix(th.fg, 0.13));
        const ink = if (over or act == .fit and f.zoom == 0) th.fg else th.dim;
        if (act == .zoom_reset) _ = a.g.text(a, .ui, size, q, .center, ink, zoom) else a.g.sym(a, icon, q, 15 * u, ink);
        a.hitRect(q, .{ .page = act });
    }
}

// ---- input -----------------------------------------------------------------

pub fn click(a: *App, d: *Doc, x: pages.Act) void {
    const f = d.pdf orelse return;
    const k = now(a, f).k;
    const one = natural(a);
    switch (x) {
        .zoom_in => f.zoom = @min(k * 1.2, 8 * one),
        .zoom_out => f.zoom = @max(k / 1.2, 0.1 * one),
        .zoom_reset => f.zoom = one,
        .fit => f.zoom = 0,
        else => {},
    }
}

fn show(a: *App, d: *Doc, f: *const File, page: usize) void {
    const p = now(a, f);
    d.view_top = @intFromFloat(@max(p.top(@min(page, f.sizes.len -| 1)) - p.gap, 0));
}

pub fn wheel(a: *App, d: *Doc, up: bool, m: term.Mods) void {
    if (m.ctrl) return click(a, d, if (up) .zoom_in else .zoom_out);
    pages.slide(a, d, up, m.alt);
}
pub fn sideways(a: *App, d: *Doc, left: bool) void {
    const n: usize = @intFromFloat(40 * a.u());
    if (left) d.view_left -|= n else d.view_left += n;
}

pub fn press(a: *App, d: *Doc, code: u21, mods: term.Mods) bool {
    const f = d.pdf orelse return false;
    if ((mods.ctrl != mods.alt)) {
        click(a, d, switch (code) {
            '=', '+' => .zoom_in,
            '-', '_' => .zoom_out,
            '0' => if (mods.shift) .fit else .zoom_reset,
            ')' => .fit,
            else => return false,
        });
        return true;
    }
    if (!mods.none()) return false;
    const line: usize = @intFromFloat(@round(60 * a.u()));
    const screen: usize = @intFromFloat(@max(a.p.page.seen * 0.9, 1));
    // Counted from the page at the top, so that each press goes somewhere.
    const p = now(a, f);
    const y: f32 = @floatFromInt(d.view_top);
    const here = p.at(y + p.gap + 1);
    switch (code) {
        key.up => d.view_top -|= line,
        key.down => d.view_top += line,
        key.page_up => d.view_top -|= screen,
        key.page_down => d.view_top += screen,
        key.left => show(a, d, f, if (y > p.top(here) - p.gap + 1) here else here -| 1),
        key.right => if (here + 1 < f.sizes.len) show(a, d, f, here + 1),
        key.home => d.view_top = 0,
        key.end => show(a, d, f, f.sizes.len -| 1),
        else => return false,
    }
    return true;
}

test "page sizes" {
    const t = std.testing;
    const s = try sizesOf(t.allocator, "Title: x\nPages:  3\nPage    1 size:  612 x 792 pts (letter)\nPage    1 rot:   0\nPage    2 size:  595.276 x 841.89 pts (A4)\nPage    2 rot:   90\nPage size: 1 x 1\nPage    3 size:  nonsense\n");
    defer t.allocator.free(s);
    try t.expectEqual(3, s.len);
    try t.expectEqual([2]f32{ 612, 792 }, s[0]);
    try t.expectEqual([2]f32{ 841.89, 595.276 }, s[1]);
    const f: File = .{ .gpa = t.allocator, .sizes = s };
    const p: Plan = .{ .f = &f, .k = 1, .gap = 10 };
    try t.expectEqual(812, p.top(1));
    try t.expectEqual(0, p.at(0));
    try t.expectEqual(0, p.at(811));
    try t.expectEqual(1, p.at(812));
    try t.expectEqual(2, p.at(1e9));
}
