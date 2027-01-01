//! Shapes, words, icons and fields that everything on screen is made of.
const std = @import("std");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const gui = @import("../screen/gui.zig");
const Color = canvas.Color;
const Rect = canvas.Rect;
const Style = term.Style;

const Input = @import("input.zig").Input;
const Act = @import("ui.zig").Act;
const App = @import("ui.zig").App;
const Box = @import("ui.zig").Box;
const Layer = @import("ui.zig").Layer;
const LayerName = @import("ui.zig").LayerName;
const Metrics = @import("ui.zig").Metrics;

pub fn layer(a: *App, l: LayerName) *Layer {
    return a.layers.getPtr(l);
}

pub fn shape(a: *App, l: LayerName, r: Rect, radii: [4]f32, color: Color) void {
    a.layer(l).shapes.append(a.gpa, .{ .rect = r, .radii = radii, .color = color, .clip = a.bounds }) catch {};
}

pub fn px(a: *const App, b: Box) Rect {
    const m: Metrics = if (a.in_grid) a.p.text else .{ .x = if (a.t.list.open and a.t.list.across) -a.t.list.slide else 0, .y = if (a.t.list.open) -a.t.list.slip else 0, .cw = a.t.cw, .ch = a.t.ch };
    var r: Rect = .{
        .x = m.x + @as(f32, @floatFromInt(b.x)) * m.cw,
        .y = m.y + @as(f32, @floatFromInt(b.y)) * m.ch,
        .w = @as(f32, @floatFromInt(b.w)) * m.cw,
        .h = @as(f32, @floatFromInt(b.h)) * m.ch,
    };
    if (m.slide > 0 and b.x >= m.from) {
        const left = m.x + @as(f32, @floatFromInt(m.from)) * m.cw;
        const right = @min(r.right() - m.slide, m.edge);
        r.x = @min(@max(r.x - m.slide, left), m.edge);
        r.w = @max(right - r.x, 0);
    }
    if (m.drop > 0 and b.y > 0) {
        const bottom = r.bottom() - m.drop;
        r.y = @max(r.y - m.drop, m.y + m.ch);
        r.h = @max(bottom - r.y, 0);
    }
    return r;
}
pub fn cell(a: *App, x: i32, y: i32) ?*term.Cell {
    return if (a.in_grid) a.p.grid.cell(x, y) else a.t.cell(x, y);
}
pub fn write(a: *App, x: i32, y: i32, max: i32, style: Style, s: []const u8) i32 {
    return if (a.in_grid) term.write(&a.p.grid, x, y, max, style, s) else a.t.put(x, y, max, style, s);
}
/// Smallest comfortable distance, about 2 px on a normal screen.
pub fn u(a: *const App) f32 {
    return @max(@round(a.t.ch / 12), 1);
}

pub fn put(a: *App, x: i32, y: i32, max: i32, color: Color, s: []const u8) i32 {
    return a.write(x, y, max, .{ .fg = color }, s);
}
pub fn hit(a: *App, b: Box, act: Act) void {
    a.hitRect(a.px(b), act);
}
/// Like `px`, but on to the window's edge if the box ends at the last column.
pub fn toEdge(a: *const App, b: Box) Rect {
    var r = a.px(b);
    if (b.x + b.w >= a.t.cols and a.t.graphics) r.w += 2 * a.t.cw;
    return r;
}
pub fn hitRect(a: *App, whole: Rect, act: Act) void {
    var r = whole;
    // The first row of a scrolled view is partly behind the tabs, which are
    // what a click there is for.
    if (a.in_grid or a.t.list.open) {
        r.y = @max(r.y, a.bounds.y);
        r.h = (if (a.t.list.open) @min(whole.bottom(), a.bounds.bottom()) else whole.bottom()) - r.y;
        if (r.h <= 0) return;
    }
    a.hits.append(a.gpa, .{ .r = r, .act = act, .pane = a.drawing }) catch {};
}
pub fn hovered(a: *const App, act: Act) bool {
    if (a.drawing != null and a.drawing != a.hover_in) return false;
    var h = a.hover orelse return false;
    if (h == .bar and act == .bar) h.bar.pane = act.bar.pane;
    return std.meta.eql(h, act);
}
pub fn print(a: *App, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(a.frame.allocator(), fmt, args) catch "";
}

pub fn flush(a: *App, l: *Layer) !void {
    defer l.shapes.clearRetainingCapacity();
    defer l.pics.clearRetainingCapacity();
    const out = try a.frame.allocator().alloc(term.Term.Op, l.shapes.items.len + l.pics.items.len);
    const n = l.shapes.items.len;
    for (l.shapes.items, out[0..n]) |x, *o| o.* = .{ .clip = x.clip, .what = .{ .shape = x } };
    for (l.pics.items, out[n..]) |x, *o| o.* = .{ .clip = x.clip, .what = .{ .picture = .{ .id = try a.t.stamp(x.at), .x = x.x, .y = x.y } } };
    try a.t.sheet(l.id, l.z, out);
}

pub fn popup(a: *App, b: Box) void {
    var y = b.y;
    while (y < b.y + b.h) : (y += 1) {
        var x = b.x;
        while (x < b.x + b.w) : (x += 1) if (a.cell(x, y)) |c| {
            c.* = .{};
        };
    }
    // Half a wide character may stick out on the left.
    y = b.y;
    while (y < b.y + b.h) : (y += 1) if (a.cell(b.x + b.w, y)) |c| if (c.cp == 0) {
        c.* = .{};
    };
    const r = a.px(b);
    const k = a.u();
    a.layer(.pop).shapes.append(a.gpa, .{ .rect = .{ .x = r.x, .y = r.y + 3 * k, .w = r.w, .h = r.h }, .radii = @splat(6 * k), .color = Color.hex(0).alpha(if (a.th.dark) 0.55 else 0.22), .blur = 12 * k }) catch {};
    a.shape(.pop, r, @splat(6 * k), a.th.border);
    a.shape(.pop, r.inset(@max(@round(k / 2), 1)), @splat(5.5 * k), a.th.pop);
    a.hit(b, .block);
}

pub fn field(a: *App, l: LayerName, b: Box, in: *const Input, focused: bool, hint: []const u8) void {
    const r = a.px(b);
    const k = a.u();
    a.shape(l, .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 2 }, @splat(3 * k), a.th.pop.mix(a.th.fg, if (focused) 0.12 else 0.06));
    const s = in.buf.items;
    const room = b.w - 2;
    if (s.len == 0) _ = a.put(b.x + 1, b.y, room, a.th.faint, hint);
    a.fieldText(l, .{ .x = b.x + 1, .y = b.y, .w = room, .h = 1 }, in, focused);
}
/// What is typed in a field, without anything around it.
pub fn fieldText(a: *App, l: LayerName, b: Box, in: *const Input, focused: bool) void {
    const r = a.px(b);
    const s = in.buf.items;
    const room = b.w;
    // Keep the end in view while typing.
    var from: usize = 0;
    while (from < in.cur and term.width(s[from..in.cur]) >= room) from += term.decodeChar(s[from..]).len;
    if (in.all and focused) a.shape(l, .{ .x = r.x, .y = r.y + 1, .w = @as(f32, @floatFromInt(@min(term.width(s), room))) * a.t.cw, .h = r.h - 2 }, @splat(2 * a.u()), a.th.selection);
    var end = s.len;
    while (end > from and term.width(s[from..end]) > room) end -= 1;
    _ = a.put(b.x, b.y, room, a.th.fg, s[from..end]);
    if (focused) a.cursor = .{ b.x + term.width(s[from..in.cur]), b.y };
}

/// A drawing and colour for a file that the icon theme does not have.
pub fn symbolOf(name: []const u8) struct { gui.Sym, u24 } {
    const Kind = struct { []const u8, gui.Sym, u24 };
    const looks = [_]Kind{
        .{ ".zig .zon", .code, 0xf7a41d },     .{ ".rs", .code, 0xde7a4f },                         .{ ".ts .tsx .mts", .code, 0x4b8fe2 },                       .{ ".js .jsx .mjs .cjs", .code, 0xe8c94a },
        .{ ".py .pyi", .python, 0x5b9bd5 },    .{ ".json .jsonc .jsonl", .code, 0xd0b04c },         .{ ".md .mdx .markdown .txt", .file_text, 0x7fa8d9 },        .{ ".html .htm .xml", .code, 0xe5734a },
        .{ ".css .scss", .palette, 0x6a8cf0 }, .{ ".c .h", .code, 0x6fa0dc },                       .{ ".cpp .cc .hpp .cu", .code, 0x6fa0dc },                   .{ ".go", .code, 0x5cc8e0 },
        .{ ".lua", .code, 0x6a7cf0 },          .{ ".sh .fish .bash .zsh", .command, 0x8fc270 },     .{ ".toml .yaml .yml .ini .conf .env", .sliders, 0x9aa3b5 }, .{ ".png .jpg .jpeg .gif .webp .ico .svg", .image, 0xb98ae0 },
        .{ ".pdf", .file_text, 0xe06060 },     .{ ".gitignore .gitattributes", .branch, 0xe5734a }, .{ ".csv .tsv .sql .db .sqlite", .table, 0xc9a26b },         .{ ".zip .gz .xz .zst .tar", .package, 0xc9a26b },
        .{ ".ipynb", .notebook, 0xe5a04a },    .{ ".lock", .lock, 0x9aa3b5 },
    };
    for (looks) |t| {
        var it = std.mem.splitScalar(u8, t[0], ' ');
        while (it.next()) |x| if (std.mem.endsWith(u8, name, x)) return .{ t[1], t[2] };
    }
    return .{ .file, 0x8a93a6 };
}

/// The icon of a file, or of a folder that is open or not, in the three
/// cells from (x, y): a picture from the icon theme, else a font symbol.
pub fn icon(a: *App, l: LayerName, x: i32, y: i32, name: []const u8, dir: ?bool, quiet: bool) void {
    const size = @min(a.t.ch * 0.82, a.t.cw * 2.3);
    if (a.g.fileIcon(a, name, dir, @intFromFloat(@round(size)))) |c| {
        const r = a.px(.{ .x = x, .y = y, .w = 2, .h = 1 });
        a.layer(l).pics.append(a.gpa, .{ .at = c, .x = @round(r.x + (r.w - size) / 2), .y = @round(r.y + (r.h - size) / 2), .clip = a.bounds }) catch {};
        return;
    }
    if (dir) |open| {
        a.sym(l, x, y, if (open) .folder_open else .folder, if (quiet) a.th.faint else a.th.dim, "");
    } else {
        const s = symbolOf(name);
        a.sym(l, x, y, s[0], .hex(s[1]), "");
    }
}

/// A symbol in the two cells from (x, y), or `plain` without graphics.
pub fn sym(a: *App, l: LayerName, x: i32, y: i32, s: gui.Sym, color: Color, plain: []const u8) void {
    if (!a.t.graphics) {
        _ = a.put(x, y, 2, color, plain);
        return;
    }
    const r = a.px(.{ .x = x, .y = y, .w = 2, .h = 1 });
    const size = @round(@min(r.h * 0.74, r.w * 1.05));
    const c = a.g.symImage(a, s, @intFromFloat(@max(size, 4)), color) orelse return;
    a.layer(l).pics.append(a.gpa, .{ .at = c, .x = @round(r.x + (r.w - size) / 2), .y = @round(r.y + (r.h - size) / 2), .clip = a.bounds }) catch {};
}
/// A symbol to press, four cells wide.
pub fn symButton(a: *App, l: LayerName, x: i32, y: i32, s: gui.Sym, on: bool, act: Act, plain: []const u8) void {
    const at: Box = .{ .x = x, .y = y, .w = 4, .h = 1 };
    const over = a.hovered(act);
    if (over) a.shape(l, a.px(at).inset(1), @splat(3 * a.u()), a.th.bg.mix(a.th.fg, 0.12));
    a.sym(l, x + 1, y, s, if (on) a.th.accent else if (over) a.th.fg else a.th.dim, plain);
    a.hit(at, act);
}
