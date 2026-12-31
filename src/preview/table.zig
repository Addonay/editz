//! CSV and TSV files shown as a table. Only the rows on screen are read, so
//! the size of the file does not matter. The current cell is simply where the
//! file's cursor is: searching, going to a line and undo work as in text.
const std = @import("std");
const Allocator = std.mem.Allocator;
const ui = @import("../ui/ui.zig");
const doc_mod = @import("../text/doc.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const bars = @import("../ui/bars.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const Box = ui.Box;
const key = term.key;

pub const Act = union(enum) { cell: [2]usize, head: usize };

/// Longer lines are cut; nobody reads those in a table.
const line_limit = 32 * 1024;
pub const widest = 48;

pub const State = struct {
    comma: u8 = 0,
    header: bool = false,
    /// Room for each column, growing as wider cells come into view.
    widths: std.ArrayList(u8) = .empty,
    numeric: std.ArrayList(bool) = .empty,
    left: usize = 0,
    /// Typing into the current cell.
    editing: bool = false,
    input: ui.Input = .{},
    version: u64 = std.math.maxInt(u64),

    pub fn deinit(s: *State, gpa: Allocator) void {
        s.widths.deinit(gpa);
        s.numeric.deinit(gpa);
        s.input.buf.deinit(gpa);
    }
};

pub fn wanted(name: []const u8) bool {
    for ([_][]const u8{ ".csv", ".tsv", ".tab", ".psv" }) |e| if (std.ascii.endsWithIgnoreCase(name, e)) return true;
    return false;
}

pub const Field = struct { lo: usize, hi: usize };

/// Split a line into fields; quotes stay part of them.
pub fn fields(line: []const u8, comma: u8, out: []Field) []Field {
    var n: usize = 0;
    var i: usize = 0;
    while (n < out.len) {
        const lo = i;
        if (i < line.len and line[i] == '"') {
            i += 1;
            while (i < line.len) : (i += 1) if (line[i] == '"') {
                if (i + 1 < line.len and line[i + 1] == '"') i += 1 else break;
            };
        }
        while (i < line.len and line[i] != comma) i += 1;
        out[n] = .{ .lo = lo, .hi = i };
        n += 1;
        if (i >= line.len) break;
        i += 1;
    }
    return out[0..n];
}

/// The text of a field without its quotes.
pub fn plain(al: Allocator, raw: []const u8) []const u8 {
    if (raw.len < 2 or raw[0] != '"') return raw;
    const body = raw[1..if (raw[raw.len - 1] == '"') raw.len - 1 else raw.len];
    if (std.mem.find(u8, body, "\"\"") == null) return body;
    return std.mem.replaceOwned(u8, al, body, "\"\"", "\"") catch body;
}
pub fn quoted(al: Allocator, s: []const u8, comma: u8) ![]const u8 {
    if (std.mem.findAny(u8, s, "\"\r\n") == null and std.mem.findScalar(u8, s, comma) == null) return s;
    var out: std.ArrayList(u8) = .empty;
    try out.append(al, '"');
    for (s) |c| {
        if (c == '"') try out.append(al, '"');
        try out.append(al, c);
    }
    try out.append(al, '"');
    return out.items;
}

fn isNumber(s: []const u8) bool {
    var t = std.mem.trim(u8, s, " %$€£");
    if (t.len == 0 or t.len > 40) return false;
    if (t[0] == '-' or t[0] == '+') t = t[1..];
    var digits: usize = 0;
    for (t, 0..) |c, i| switch (c) {
        '0'...'9' => digits += 1,
        '.', ',' => {},
        'e', 'E' => if (digits == 0) return false,
        '-', '+' => if (i == 0 or t[i - 1] != 'e' and t[i - 1] != 'E') return false,
        else => return false,
    };
    return digits > 0;
}

/// The character that splits the first lines most evenly.
fn guess(d: *const Doc) u8 {
    if (std.ascii.endsWithIgnoreCase(d.name(), ".tsv") or std.ascii.endsWithIgnoreCase(d.name(), ".tab")) return '\t';
    var best: u8 = ',';
    var top: usize = 0;
    var tmp: [4096]u8 = undefined;
    var split: [256]Field = undefined;
    for (",;\t|") |c| {
        var least: usize = std.math.maxInt(usize);
        for (0..@min(d.buf.lineCount(), 12)) |l| {
            const s = d.lineHead(l, &tmp);
            if (s.len > 0) least = @min(least, fields(s, c, &split).len);
        }
        if (least != std.math.maxInt(usize) and least > top) {
            top = least;
            best = c;
        }
    }
    return best;
}

fn prepare(a: *App, d: *Doc) !void {
    const s = &d.table;
    if (s.comma != 0) return;
    s.comma = guess(d);
    var tmp: [line_limit]u8 = undefined;
    var split: [1024]Field = undefined;
    // Names above numbers make a header.
    const first = d.lineHead(0, &tmp);
    var names = true;
    var n: usize = 0;
    for (fields(first, s.comma, &split)) |f| {
        if (isNumber(first[f.lo..f.hi])) names = false;
        n += 1;
    }
    s.header = names and n > 0 and d.buf.lineCount() > 1;
    for (0..@min(d.buf.lineCount(), 100)) |l| try measure(a, d, d.lineHead(l, &tmp), l == 0 and s.header);
}

fn measure(a: *App, d: *Doc, line: []const u8, head: bool) !void {
    const s = &d.table;
    var split: [1024]Field = undefined;
    if (line.len == 0) return;
    for (fields(line, s.comma, &split), 0..) |f, i| {
        const w: u8 = @intCast(std.math.clamp(term.width(line[f.lo..f.hi]), 3, widest));
        if (i >= s.widths.items.len) {
            try s.widths.append(a.gpa, w);
            try s.numeric.append(a.gpa, true);
        } else s.widths.items[i] = @max(s.widths.items[i], w);
        if (!head and f.hi > f.lo and !isNumber(line[f.lo..f.hi])) s.numeric.items[i] = false;
    }
}

const Spot = struct { row: usize, col: usize, lo: usize, hi: usize };
/// The cell that holds the cursor.
fn spot(d: *const Doc) Spot {
    const pos = @min(d.main().head, d.buf.len());
    const row = d.buf.lineOf(pos);
    const start = d.buf.lineStart(row);
    var tmp: [line_limit]u8 = undefined;
    var split: [1024]Field = undefined;
    const list = fields(d.lineHead(row, &tmp), if (d.table.comma == 0) ',' else d.table.comma, &split);
    for (list, 0..) |f, i| if (pos <= start + f.hi or i + 1 == list.len) return .{ .row = row, .col = i, .lo = start + f.lo, .hi = start + f.hi };
    return .{ .row = row, .col = 0, .lo = start, .hi = start };
}

fn go(d: *Doc, row: usize, col: usize) void {
    const l = @min(row, d.buf.lineCount() - 1);
    const start = d.buf.lineStart(l);
    var tmp: [line_limit]u8 = undefined;
    var split: [1024]Field = undefined;
    const list = fields(d.lineHead(l, &tmp), d.table.comma, &split);
    d.select(.at(start + list[@min(col, list.len - 1)].lo));
}

/// The number of rows, without the empty line after the last line break.
fn rowCount(d: *const Doc) usize {
    const n = d.buf.lineCount();
    return if (n > 1 and d.buf.lineStart(n - 1) == d.buf.len()) n - 1 else n;
}

/// One row up or down; `keep` of them always show something.
pub fn scroll(d: *Doc, up: bool, keep: usize) void {
    const most = rowCount(d) -| @intFromBool(d.table.header) -| keep;
    if (up) d.top -|= 1 else if (d.top < most) d.top += 1;
}

/// Cells before a column.
fn cellsBefore(s: *const State, col: usize) usize {
    var n: usize = 0;
    for (s.widths.items[0..@min(col, s.widths.items.len)]) |w| n += @as(usize, w) + 3;
    return n;
}
/// The first column from which on all the others fit.
fn lastLeft(s: *const State, place: usize) usize {
    var past = s.widths.items.len -| 1;
    var room: usize = if (past < s.widths.items.len) @as(usize, s.widths.items[past]) + 3 else 0;
    while (past > 0) : (past -= 1) {
        room += @as(usize, s.widths.items[past - 1]) + 3;
        if (room > place) break;
    }
    return past;
}
/// How many pixels are left of the view, and putting that many there. False at
/// the ends.
pub fn crossed(a: *const App, d: *const Doc) f64 {
    return @as(f64, @floatFromInt(cellsBefore(&d.table, d.table.left))) * a.p.text.cw + if (bars.level(a, d)) a.p.slip_x else 0;
}
pub fn crossTo(a: *App, d: *Doc, px: f64) bool {
    const s = &d.table;
    const cw: f64 = a.p.text.cw;
    const most = lastLeft(s, a.p.wide);
    const to = std.math.clamp(px, 0, @as(f64, @floatFromInt(cellsBefore(s, most))) * cw);
    s.left = 0;
    var from: f64 = 0;
    while (s.left < most) {
        const next = from + @as(f64, @floatFromInt(@as(usize, s.widths.items[s.left]) + 3)) * cw;
        if (next > to) break;
        from = next;
        s.left += 1;
    }
    a.p.slip_x = @floatCast(to - from);
    a.p.slipped_x = .{ .doc = d.uid, .left = s.left };
    return to == px;
}

pub fn draw(a: *App, d: *Doc, b: Box) void {
    prepare(a, d) catch return;
    const s = &d.table;
    const f = a.th;
    const k = a.u();
    const al = a.frame.allocator();
    a.hit(b, .code);
    const total = rowCount(d);
    const digits: i32 = @intCast(@max(std.fmt.count("{d}", .{total}), 2));
    a.p.gutter = digits + 3;
    const head: i32 = 1;
    const place = @max(b.w - a.p.gutter - 2, 1);
    a.p.wide = @intCast(place);
    const past = lastLeft(s, a.p.wide);
    const all: i32 = @intCast(cellsBefore(s, s.widths.items.len));
    const seeking = d.reveal != .no;
    // Without images the bar at the bottom needs a row of its own.
    const h: usize = @intCast(@max(b.h - head - @intFromBool(past > 0 and a.set.scrollbar and !a.t.graphics), 1));
    // Those that are in view from top to bottom.
    const whole = @max(h -| @as(usize, @intCast(a.p.extra)), 1);
    const now = spot(d);
    const first_row: usize = @intFromBool(s.header);
    if (d.reveal != .no) {
        if (now.row < d.top + first_row) d.top = now.row -| first_row;
        if (now.row >= d.top + first_row + whole) d.top = now.row + 1 - whole - first_row;
        if (d.reveal == .center and (now.row < d.top or now.row >= d.top + whole)) d.top = now.row -| whole / 2;
        if (now.col < s.left) s.left = now.col;
        d.reveal = .no;
        // Bring the column in from the right.
        var need: i32 = 0;
        var i = now.col + 1;
        while (i > s.left) {
            i -= 1;
            if (i < s.widths.items.len) need += @as(i32, s.widths.items[i]) + 3;
            if (need > b.w - a.p.gutter - 2) {
                s.left = @min(i + 1, now.col);
                break;
            }
        }
    }
    d.top = @min(d.top, total -| 1);
    var tmp: [line_limit]u8 = undefined;
    for (0..@min(h, total -| d.top)) |i| measure(a, d, d.lineHead(d.top + first_row + i, &tmp), false) catch return;
    s.left = @min(s.left, if (all > 0) past else s.widths.items.len -| 1);

    if (seeking or s.left >= past or !bars.level(a, d)) a.p.slip_x = 0;
    const end = b.x + b.w - 1;
    if (a.in_grid and (s.left > 0 or a.p.slip_x > 0)) {
        // The line beside the numbers stays with them.
        a.p.grid.split = b.x + a.p.gutter - 1;
        a.p.text.from = a.p.grid.split;
        a.p.text.edge = a.p.text.x + @as(f32, @floatFromInt(end)) * a.p.text.cw;
        a.p.text.slide = @round(a.p.slip_x);
    }
    const slide = a.p.text.slide;
    const far = end + @as(i32, @intFromFloat(@ceil(slide / a.p.text.cw)));

    // Columns that fit.
    const Col = struct { i: usize, x: i32, w: i32 };
    var cols: std.ArrayList(Col) = .empty;
    var x = b.x + a.p.gutter;
    for (s.widths.items[s.left..], s.left..) |w, i| {
        if (x + 4 > far) break;
        cols.append(al, .{ .i = i, .x = x, .w = @min(@as(i32, w), far - 2 - x) }) catch return;
        x += @as(i32, w) + 3;
    }
    const right = a.px(.{ .x = @min(x, far), .y = b.y, .w = 0, .h = 1 }).x;
    var strip = a.px(.{ .x = b.x, .y = b.y, .w = 1, .h = 1 });
    strip.w = right - strip.x;
    a.shape(.under, .{ .x = strip.x + k, .y = strip.y, .w = strip.w - k, .h = strip.h }, @splat(3 * k), f.bg.mix(f.fg, 0.07));
    const top_line: []const u8 = if (s.header) al.dupe(u8, d.lineHead(0, &tmp)) catch "" else "";
    var split: [1024]Field = undefined;
    const titles = if (s.header) fields(top_line, s.comma, &split) else split[0..0];
    for (cols.items) |c| {
        var name: [4]u8 = undefined;
        const t = if (c.i < titles.len) plain(al, top_line[titles[c.i].lo..titles[c.i].hi]) else letters(&name, c.i);
        const w = @min(term.width(t), c.w);
        const over = a.hovered(.{ .table = .{ .head = c.i } });
        const on = now.col == c.i;
        const own = al.dupe(u8, t) catch t;
        _ = a.write(if (s.numeric.items[c.i]) c.x + c.w - w else c.x, b.y, c.w, .{ .fg = if (on or over) f.fg else f.dim, .bold = true }, own);
        a.hit(.{ .x = c.x - 1, .y = b.y, .w = c.w + 2, .h = 1 }, .{ .table = .{ .head = c.i } });
        if (s.header and now.row == 0 and on) outline(a, .{ .x = c.x - 1, .y = b.y, .w = c.w + 2, .h = 1 });
    }
    const last = @min(h, total -| (d.top + first_row));
    for (0..last) |n| {
        const row = d.top + first_row + n;
        const y = b.y + head + @as(i32, @intCast(n));
        const num = a.print("{d}", .{row + 1});
        _ = a.put(b.x + 1 + digits - @as(i32, @intCast(num.len)), y, digits, if (row == now.row) f.fg else f.number, num);
        const line = al.dupe(u8, d.lineHead(row, &tmp)) catch return;
        const list = fields(line, s.comma, &split);
        for (cols.items) |c| {
            const at: Box = .{ .x = c.x - 1, .y = y, .w = c.w + 2, .h = 1 };
            const on = row == now.row and c.i == now.col;
            if (on) outline(a, at) else if (a.hovered(.{ .table = .{ .cell = .{ row, c.i } } })) a.shape(.under, a.px(at), @splat(2 * k), f.hover);
            a.hit(at, .{ .table = .{ .cell = .{ row, c.i } } });
            if (c.i >= list.len) continue;
            if (on and s.editing) {
                editor(a, at);
                continue;
            }
            const t = plain(al, line[list[c.i].lo..list[c.i].hi]);
            const w = @min(term.width(t), c.w);
            const number = isNumber(t);
            const ink = if (number) f.kinds[@backingInt(@import("../syntax/syntax.zig").Kind.number)] else f.fg;
            _ = a.put(if (number and s.numeric.items[c.i]) c.x + c.w - w else c.x, y, c.w, ink, t);
        }
    }
    // Thin lines between the cells.
    if (a.t.graphics) {
        const line = f.bg.mix(f.fg, 0.09);
        for (cols.items) |c| {
            const r = a.px(.{ .x = c.x - 2, .y = b.y + head, .w = 1, .h = @intCast(last) });
            if (r.w < a.p.text.cw / 2) continue;
            a.shape(.guides, .{ .x = @round(r.x + a.p.text.cw / 2), .y = r.y, .w = 1, .h = r.h }, @splat(0), line);
        }
        for (1..last + 1) |n| {
            var r = a.px(.{ .x = b.x, .y = b.y + head + @as(i32, @intCast(n)), .w = 1, .h = 1 });
            r.w = right - r.x;
            a.shape(.guides, .{ .x = r.x + k, .y = r.y - 1, .w = r.w - k, .h = 1 }, @splat(0), line.mix(f.bg, 0.4));
        }
    }
    // The bars stay where they are.
    const drop = a.p.text.drop;
    a.p.text.slide = 0;
    a.p.text.drop = 0;
    defer a.p.text.slide = slide;
    defer a.p.text.drop = drop;
    if (total > whole) a.addBarAt(.{ .of = .table }, a.column(b), false, @as(f32, @floatFromInt(d.top)) + drop / a.p.text.ch, total -| (whole + first_row), @as(f32, @floatFromInt(whole)) / @as(f32, @floatFromInt(total)));
    a.addBarAt(.{ .of = .table_x }, a.lane(.{ .x = b.x + a.p.gutter, .y = b.y + b.h - 1, .w = b.w - a.p.gutter - 1, .h = 1 }), true, @as(f32, @floatFromInt(cellsBefore(s, s.left))) + slide / a.p.text.cw, cellsBefore(s, past), @as(f32, @floatFromInt(place)) / @as(f32, @floatFromInt(@max(all, place + 1))));
}

fn outline(a: *App, b: Box) void {
    const r = a.px(b);
    const k = a.u();
    const on = a.focus == .code;
    if (!a.t.graphics) return a.shape(.under, r, @splat(0), a.th.bg.mix(a.th.accent, 0.35));
    a.shape(.under, r, @splat(2 * k), if (on) a.th.accent else a.th.faint);
    a.shape(.under, r.inset(@max(k, 1.5)), @splat(1.5 * k), a.th.bg.mix(a.th.accent, 0.12));
}

fn editor(a: *App, b: Box) void {
    const d = a.file() orelse return;
    const in = &d.table.input;
    const s = in.buf.items;
    const room = b.w - 2;
    var from: usize = 0;
    while (from < in.cur and term.width(s[from..in.cur]) >= room) from += term.decodeChar(s[from..]).len;
    var end = s.len;
    while (end > from and term.width(s[from..end]) > room) end -= 1;
    if (in.all) a.shape(.under, a.px(.{ .x = b.x + 1, .y = b.y, .w = @min(term.width(s), room), .h = 1 }), @splat(0), a.th.selection);
    _ = a.put(b.x + 1, b.y, room, a.th.fg, s[from..end]);
    if (a.focus == .code) a.cursor = .{ b.x + 1 + term.width(s[from..in.cur]), b.y };
}

/// A, B … Z, AA, AB …
fn letters(buf: *[4]u8, i: usize) []const u8 {
    var n = i + 1;
    var at: usize = buf.len;
    while (n > 0 and at > 0) {
        at -= 1;
        buf[at] = 'A' + @as(u8, @intCast((n - 1) % 26));
        n = (n - 1) / 26;
    }
    return buf[at..];
}

/// Why the cells of a row cannot be edited here. A row is a line; what goes on
/// over several lines, or is not read to its end, would be torn apart.
fn stuck(d: *const Doc, row: usize) ?[]const u8 {
    if (!d.buf.settled(row)) return "Still counting the lines of this file, try again in a moment";
    const start = d.buf.lineStart(row);
    const end = d.lineEnd(row);
    var tmp: [line_limit]u8 = undefined;
    var split: [1024]Field = undefined;
    if (end - start >= tmp.len or fields(d.buf.read(start, tmp[0 .. end - start]), d.table.comma, &split).len == split.len) return "This row is too long to edit here; use the text view";
    if (end > 256 << 20) return "This far into a big file rows can only be edited in the text view";
    // Quotes count at the start of a cell, up to the next single one.
    var inside = false;
    var fresh = true;
    var p: usize = 0;
    while (p < end) {
        if (p == start and inside) break;
        const all = d.buf.chunk(p);
        if (all.len == 0) break;
        const s = all[0..@min(all.len, if (p < start) start - p else end - p)];
        var i: usize = 0;
        while (i < s.len) {
            if (inside) {
                i = (std.mem.findScalarPos(u8, s, i, '"') orelse break) + 1;
                // Of two in a row the second one opens it again.
                inside = false;
                fresh = true;
                continue;
            }
            const c = s[i];
            if (c == '"' and fresh) inside = true;
            fresh = c == d.table.comma or c == '\n';
            i += 1;
        }
        p += s.len;
    }
    return if (inside) "A cell here goes on over several lines; use the text view" else null;
}

fn edit(a: *App, d: *Doc, with: ?[]const u8) !void {
    const p = spot(d);
    if (stuck(d, p.row)) |why| return a.say(true, "{s}", .{why});
    var tmp: [line_limit]u8 = undefined;
    const raw = d.buf.read(p.lo, tmp[0..@min(p.hi - p.lo, tmp.len)]);
    try d.table.input.set(a.gpa, with orelse plain(a.frame.allocator(), raw));
    d.table.input.all = false;
    d.table.editing = true;
}

fn accept(a: *App, d: *Doc) !void {
    if (!d.table.editing) return;
    d.table.editing = false;
    const p = spot(d);
    const new = try quoted(a.frame.allocator(), d.table.input.buf.items, d.table.comma);
    var tmp: [line_limit]u8 = undefined;
    const old = d.buf.read(p.lo, tmp[0..@min(p.hi - p.lo, tmp.len)]);
    if (std.mem.eql(u8, old, new)) return;
    d.select(.at(p.lo));
    try d.change(&.{.{ .lo = p.lo, .hi = p.hi, .text = new }});
    d.select(.at(p.lo));
}

pub fn click(a: *App, x: Act, times: u32) !void {
    const d = a.file() orelse return;
    a.focus = .code;
    try accept(a, d);
    switch (x) {
        .head => |c| go(d, if (d.table.header) 0 else spot(d).row, c),
        .cell => |c| {
            go(d, c[0], c[1]);
            if (times >= 2) try edit(a, d, null);
        },
    }
    d.reveal = .no;
}

pub fn typed(a: *App, d: *Doc, s: []const u8) !void {
    if (d.table.editing) return d.table.input.insert(a.gpa, s);
    // Like any spreadsheet: typing replaces the cell.
    try edit(a, d, "");
    if (d.table.editing) try d.table.input.insert(a.gpa, s);
}

pub fn press(a: *App, d: *Doc, code: u21, mods: term.Mods) !bool {
    const s = &d.table;
    if (s.comma == 0) return false;
    if (s.editing) {
        const p = spot(d);
        switch (code) {
            key.escape => s.editing = false,
            key.enter, key.down, key.up => {
                try accept(a, d);
                if (code == key.up) go(d, p.row -| 1, p.col) else go(d, @min(p.row + 1, rowCount(d) - 1), p.col);
            },
            key.tab => {
                try accept(a, d);
                go(d, p.row, if (mods.shift) p.col -| 1 else p.col + 1);
            },
            else => {
                const ours = code == key.left or code == key.right or code == key.home or code == key.end or code == key.backspace or (code == 'a' and mods.ctrl);
                if (!ours) {
                    try accept(a, d);
                    return false;
                }
                _ = s.input.press(code, mods);
            },
        }
        return true;
    }
    if (mods.alt or (mods.ctrl and code != key.home and code != key.end)) return false;
    const p = spot(d);
    const page: usize = @intCast(@max(a.p.code.h - 3, 1));
    const last = rowCount(d) - 1;
    switch (code) {
        key.up => go(d, p.row -| 1, p.col),
        key.down => go(d, @min(p.row + 1, last), p.col),
        key.left => go(d, p.row, p.col -| 1),
        key.right => go(d, p.row, p.col + 1),
        key.tab => go(d, p.row, if (mods.shift) p.col -| 1 else p.col + 1),
        key.home => go(d, if (mods.ctrl) 0 else p.row, 0),
        key.end => go(d, if (mods.ctrl) last else p.row, std.math.maxInt(u32)),
        key.page_up => go(d, p.row -| page, p.col),
        key.page_down => go(d, @min(p.row + page, last), p.col),
        key.enter, key.f1 + 1 => try edit(a, d, null),
        key.delete, key.backspace => {
            try edit(a, d, "");
            try accept(a, d);
        },
        key.escape => {},
        else => return false,
    }
    return true;
}

pub fn pasted(a: *App, d: *Doc, raw: []const u8) !void {
    const text = std.mem.trimEnd(u8, raw, "\r\n");
    if (d.table.editing) return d.table.input.insert(a.gpa, text);
    try edit(a, d, "");
    if (!d.table.editing) return;
    try d.table.input.insert(a.gpa, text);
    try accept(a, d);
}

/// The text of the current cell, for copying.
pub fn current(a: *App, d: *Doc) []const u8 {
    const p = spot(d);
    const raw = d.buf.read(p.lo, a.frame.allocator().alloc(u8, @min(p.hi - p.lo, line_limit)) catch return "");
    return plain(a.frame.allocator(), raw);
}

/// Where the cursor is, for the status bar.
pub fn where(a: *App, d: *Doc) []const u8 {
    const p = spot(d);
    var name: [4]u8 = undefined;
    return a.print("{s}{d}", .{ letters(&name, p.col), p.row + 1 });
}

test "cells over several lines are left alone" {
    const t = std.testing;
    const d = try @import("../text/doc.zig").testDoc("a,b\n1,\"x\ny,\"\"z\",5\n2,\"q\"\"r\"\n3,5\" pipe\n4,ok\n", "a.csv");
    defer d.destroy();
    d.table.comma = ',';
    for ([_]bool{ false, true, true, false, false, false }, 0..) |want, row| try t.expectEqual(want, stuck(d, row) != null);
}

test "fields and quotes" {
    const t = std.testing;
    for ([_][]const u8{ "1", "-2.5", "1,200.00", "3e-4", "$5", "12%" }) |s| try t.expect(isNumber(s));
    for ([_][]const u8{ "2026-01-02", "", "e5", "1.2.3a", "-" }) |s| try t.expect(!isNumber(s));
    var out: [8]Field = undefined;
    const line = "a,\"b,\"\"c\"\"\",,d";
    const f = fields(line, ',', &out);
    try t.expectEqual(4, f.len);
    try t.expectEqualStrings("\"b,\"\"c\"\"\"", line[f[1].lo..f[1].hi]);
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    try t.expectEqualStrings("b,\"c\"", plain(al, line[f[1].lo..f[1].hi]));
    try t.expectEqual(f[2].lo, f[2].hi);
    for ([_][]const u8{ "x", "a,b", "say \"hi\"", "" }) |s| try t.expectEqualStrings(s, plain(al, try quoted(al, s, ',')));
    try t.expectEqual(1, fields("", ',', &out).len);
    try t.expectEqual(2, fields("a,", ',', &out).len);
    try t.expectEqual(1, fields("\"open, never closed", ',', &out).len);
    var name: [4]u8 = undefined;
    try t.expectEqualStrings("A", letters(&name, 0));
    try t.expectEqualStrings("Z", letters(&name, 25));
    try t.expectEqualStrings("AA", letters(&name, 26));
}
