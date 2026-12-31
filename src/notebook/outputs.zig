//! What cells printed and showed.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ui = @import("../ui/ui.zig");
const pages = @import("../preview/page.zig");
const pictures = @import("../preview/pictures.zig");
const App = ui.App;

const get = @import("format.zig").get;
const joined = @import("format.zig").joined;
const str = @import("format.zig").str;
const Cell = @import("notebook.zig").Cell;
const Item = @import("notebook.zig").Item;

/// Without colour codes and other terminal commands.
pub fn clean(al: Allocator, s: []const u8) ![]const u8 {
    if (std.mem.findScalar(u8, s, 0x1b) == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1b) {
            i += 1;
            if (i < s.len and s[i] == '[') {
                i += 1;
                while (i < s.len and (s[i] < 0x40 or s[i] > 0x7e)) i += 1;
            }
            i += 1;
            continue;
        }
        try out.append(al, s[i]);
        i += 1;
    }
    return out.items;
}

pub fn itemsFor(a: *App, c: *Cell, cols: i32) []const Item {
    if (c.items != null and c.cols != 0 and c.cols != cols) c.forgetItems();
    if (c.items) |x| return x;
    c.cols = 0;
    c.items = buildItems(a, c, cols) catch &.{};
    return c.items.?;
}

/// Data that may be in base64 and split into lines.
fn unpack(al: Allocator, v: Value) !?[]const u8 {
    const b64 = try joined(al, v);
    const bare = try al.alloc(u8, b64.len);
    var n: usize = 0;
    for (b64) |ch| if (!std.ascii.isWhitespace(ch)) {
        bare[n] = ch;
        n += 1;
    };
    const dec = std.base64.standard.Decoder;
    const out = try al.alloc(u8, dec.calcSizeForSlice(bare[0..n]) catch return null);
    dec.decode(out, bare[0..n]) catch return null;
    return out;
}

/// A picture in what a cell gave back.
fn pictureOf(a: *App, al: Allocator, data: ?Value) !?pictures.Source {
    if (!a.t.files) return null;
    if (get(data, "image/png")) |x| if (try unpack(al, x)) |png| if (pictures.pngSize(png) != null) return .of(.png, png);
    if (get(data, "image/svg+xml")) |x| return .of(.svg, try joined(al, x));
    const more = [_]struct { []const u8, pictures.Kind }{ .{ "image/jpeg", .jpeg }, .{ "image/gif", .gif }, .{ "image/webp", .webp } };
    for (more) |m| if (get(data, m[0])) |x| if (try unpack(al, x)) |bytes| return .of(m[1], bytes);
    return null;
}

fn buildItems(a: *App, c: *Cell, cols: i32) ![]const Item {
    const al = c.arena.allocator();
    var out: std.ArrayList(Item) = .empty;
    for (c.outputs.items) |o| {
        const kind = str(get(o, "output_type")) orelse "";
        var text: []const u8 = "";
        var ink: @FieldType(@FieldType(Item, "line"), "ink") = .plain;
        if (std.mem.eql(u8, kind, "stream")) {
            text = try joined(al, get(o, "text"));
            if (std.mem.eql(u8, str(get(o, "name")) orelse "", "stderr")) ink = .quiet;
        } else if (std.mem.eql(u8, kind, "error")) {
            ink = .failure;
            var all: std.ArrayList(u8) = .empty;
            if (get(o, "traceback")) |t| if (t == .array) for (t.array.items) |l| if (l == .string) try all.print(al, "{s}\n", .{l.string});
            if (all.items.len == 0) try all.print(al, "{s}: {s}", .{ str(get(o, "ename")) orelse "", str(get(o, "evalue")) orelse "" });
            text = all.items;
        } else {
            const data = get(o, "data");
            if (try pictureOf(a, al, data)) |p| {
                try c.pictures.append(a.gpa, p);
                try out.append(al, .{ .picture = c.pictures.items.len - 1 });
                continue;
            }
            const blocks: []const pages.Block = if (get(data, "text/html")) |x| try pages.html(al, try joined(al, x)) else if (get(data, "text/markdown")) |x| try pages.markdown(al, try joined(al, x)) else &.{};
            if (blocks.len > 0) {
                c.cols = cols;
                // Pictures inside HTML go between its other parts.
                var from: usize = 0;
                for (blocks, 0..) |b, i| {
                    const inside = b.kind == .image and a.t.files and std.mem.startsWith(u8, b.text, "data:image/");
                    if (!inside and i + 1 < blocks.len) continue;
                    for (try pages.lay(al, blocks[from .. i + @intFromBool(!inside)], cols)) |row| try out.append(al, .{ .row = row });
                    from = i + 1;
                    if (inside) if (pages.embedded(al, b.text)) |e| {
                        try c.pictures.append(a.gpa, e);
                        try out.append(al, .{ .picture = c.pictures.items.len - 1 });
                    };
                }
                continue;
            }
            text = try joined(al, get(data, "text/plain") orelse get(data, "text/latex"));
        }
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, try clean(al, text), "\n"), '\n');
        var n: usize = 0;
        const most = 400;
        while (it.next()) |l| : (n += 1) {
            if (n < most) try out.append(al, .{ .line = .{ .text = l, .ink = ink } });
        }
        if (n > most) try out.append(al, .{ .line = .{ .text = try std.fmt.allocPrint(al, "… and {d} more lines", .{n - most}), .ink = .quiet } });
    }
    return out.items;
}

/// How large a picture is shown; nothing while it is being made.
pub fn pictureSize(a: *App, p: pictures.Source, room: f32) [2]f32 {
    const s = a.pics.get(p) orelse return .{ 0, 0 };
    if (!s.ready()) return .{ 0, 0 };
    const k = @min(@min(room / s.wide, 1), 24 * a.t.ch / s.tall);
    return .{ @max(@round(s.wide * k), 1), @max(@round(s.tall * k), 1) };
}
pub fn itemRows(a: *App, c: *const Cell, x: Item, room: f32) usize {
    return switch (x) {
        .line, .row => 1,
        .picture => |i| @intFromFloat(@max(@ceil((pictureSize(a, c.pictures.items[i], room)[1] + 4) / a.p.text.ch), 1)),
    };
}
