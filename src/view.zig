//! Tabs and the tree are one compact row high. Code uses its own size and
//! pitch. The same pixel rectangles drive painting, clipping and picking.
const std = @import("std");
const z = @import("zer0");
const ed = @import("editor.zig");
const App = ed.App;
const gfx = @import("graphics.zig");
const Canvas = gfx.Canvas;
const f = gfx.f;
const Icon = @import("icons.zig").Icon;
const layout = @import("layout.zig");
const Box = layout.Box;
const bar = layout.bar;
const doc = @import("document.zig");
const Document = doc.Document;
const t = @import("syntax.zig");
const whole = @import("input.zig").whole;

fn box(x: f32, y: f32, w: f32, h: f32) Box {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn fmt(a: *App, comptime pattern: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(a.frame.allocator(), pattern, args) catch "";
}

pub fn paint(a: *App, c: *Canvas, width: f32, height: f32, w: *z.os.Window) !void {
    _ = a.frame.reset(.retain_capacity);
    a.hits.clearRetainingCapacity();
    a.bounds = try .compute(a.frame.allocator(), width, height, if (a.side) a.side_width else 0, a.right);
    a.cw = c.mono * a.size;
    a.lh = @round(a.size * 1.3);
    try tree(a, c);
    const title = if (a.active()) |d| fmt(a, "editz — {s}{s}", .{ d.name(), if (d.dirty) " •" else "" }) else "editz";
    if (!std.mem.eql(u8, w.title(), title)) w.setTitle(title);
    if (a.active()) |d| {
        try tabs(a, c);
        if (a.mode == .find) try searchBar(a, c);
        try code(a, c, d);
    } else {
        try welcome(a, c);
    }
    try status(a, c);
    a.reveal = false;
    if (a.mode != .edit and a.mode != .find) try popup(a, c, width, height);
}

fn welcome(a: *App, c: *Canvas) !void {
    const b = a.bounds.body;
    const x = b.x + b.w / 2;
    const y = b.y + b.h / 2 - 105;
    const size = @min(100, b.w / 4);
    try c.draw(x - 2.5 * c.mono * size, y, t.fg, "editz", size, 115, true, false);
    try c.text(x - 9.5 * c.ui, y + 124, t.dim, "Type to find a file");
    var at = x - 17 * c.ui;
    for ([_]struct { ed.Cmd, []const u8 }{ .{ .new, "Ctrl-N new" }, .{ .open, "Ctrl-E open" }, .{ .commands, "Ctrl-P all" } }) |item| {
        const b1 = box(at, y + 170, c.ui * f(item[1].len), bar);
        try a.hit(b1, .{ .cmd = item[0] });
        try c.text(at, b1.y, if (b1.contains(a.mx, a.my)) t.accent else t.dim, item[1]);
        at += b1.w + 2 * c.ui;
    }
}

fn tree(a: *App, c: *Canvas) !void {
    const b = a.bounds.side;
    if (b.w <= 0) return;
    try c.crop(b);
    defer c.resetClip();
    try c.box(box(if (a.right) b.x else b.x - 24, b.y, b.w + 24, b.h), 24, t.tree);
    const rows = a.tree.rows.items;
    const visible = @max(1, whole(b.h / bar));
    const path = if (a.active()) |d| d.path orelse "" else "";
    if (a.reveal) for (rows, 0..) |row, i| {
        if (!std.mem.eql(u8, row.path, path)) continue;
        a.tree.first = std.math.clamp(a.tree.first, i + 1 -| visible, i);
        break;
    };
    a.tree.first = @min(a.tree.first, rows.len -| visible);
    for (rows[a.tree.first..][0..@min(visible, rows.len - a.tree.first)], 0..) |row, j| {
        const y = f(j) * bar;
        const r = box(b.x, y, b.w, bar);
        const on = std.mem.eql(u8, row.path, path);
        try a.hit(r, .{ .tree = a.tree.first + j });
        if (on or r.contains(a.mx, a.my)) try c.box(r, 0, if (on) t.active else t.hover);
        const x = b.x + c.ui * (1 + 2 * f(@min(row.depth, 12)));
        const ic = Icon.of(row.name(), row.dir, a.tree.expanded.contains(row.path));
        try c.icon(ic, x - 1, y + 4, 18);
        const dirty = for (a.tabs.items) |d| {
            if (d.dirty and std.mem.eql(u8, d.path orelse "", row.path)) break true;
        } else false;
        const room = whole((b.x + b.w - x) / c.ui) -| 4;
        const end = doc.byteAt(row.name(), room);
        try c.text(x + 3 * c.ui, y, if (dirty) t.gold else if (on) t.fg else 0xb5b3ad, row.name()[0..end]);
    }
    if (rows.len > visible) try c.box(box(b.x + b.w - 5, f(a.tree.first) / f(rows.len) * b.h, 4, b.h * f(visible) / f(rows.len)), 2, 0x393d42);
    const edge = box(if (a.right) b.x else b.x + b.w - 6, 0, 6, b.h);
    try a.hit(edge, .resize);
    if (a.drag == .resize or edge.contains(a.mx, a.my)) try c.rect(edge.x + 2, 12, 2, b.h - 24, t.accent);
}

fn tabWidth(c: *Canvas, d: *const Document) f32 {
    return c.ui * f(@min(30, doc.columns(d.name())) + 8);
}

fn tabs(a: *App, c: *Canvas) !void {
    const b = a.bounds.tabs;
    try c.crop(b);
    defer c.resetClip();
    var total: f32 = c.ui;
    for (a.tabs.items, 0..) |*d, i| {
        const width = tabWidth(c, d);
        if (i == a.current) a.tab_left = @max(@min(total, a.tab_left), total + width - b.w);
        total += width;
    }
    a.tab_left = std.math.clamp(a.tab_left, 0, @max(0, total - b.w));
    var x = b.x + c.ui - a.tab_left;
    for (a.tabs.items, 0..) |*d, i| {
        const width = tabWidth(c, d);
        defer x += width;
        if (x + width < b.x or x >= b.x + b.w) continue;
        const r = box(x, 1, width - 2, bar - 1);
        const over = r.contains(a.mx, a.my);
        const on = a.current == i;
        // Hit regions follow the same clip as partially visible tabs.
        const visible = @max(x, b.x);
        try a.hit(box(visible, 1, @min(x + width, b.x + b.w) - visible, bar - 1), .{ .tab = i });
        if (on or over) try c.box(r, 8, if (on) t.active else t.hover);
        try c.icon(.of(d.name(), false, false), x + c.ui - 1, 5, 18);
        const start = x + 4 * c.ui;
        try c.text(start, 0, if (on) t.fg else t.dim, d.name()[0..doc.byteAt(d.name(), 30)]);
        const close = box(x + width - 3 * c.ui, 0, 3 * c.ui, bar);
        if (close.x >= b.x and close.x + close.w <= b.x + b.w) try a.hit(close, .{ .close = i });
        if (d.dirty and !close.contains(a.mx, a.my)) try c.icon(.dot, close.x + 4, 6, 16) else if (on or over) try c.icon(.close, close.x + 4, 6, 16);
    }
}

fn code(a: *App, c: *Canvas, d: *Document) !void {
    const b = a.bounds.body;
    try a.hit(b, .body);
    const count = d.lines.items.len;
    const digits = fmt(a, "{d}", .{count}).len;
    const gutter = if (a.numbers) (4 + f(digits)) * a.cw else a.cw * 2;
    a.x0 = b.x + @min(gutter, b.w / 2);
    a.rows = @max(1, whole((b.h - 6) / a.lh));
    a.cols = @max(1, whole((b.x + b.w - a.x0 - 12) / a.cw));
    const row = d.row();
    const col = d.column();
    if (a.reveal) {
        d.top = std.math.clamp(d.top, row + 1 -| a.rows, row);
        d.left = std.math.clamp(d.left, col + 1 -| a.cols, col);
    }
    d.top = @min(d.top, count -| a.rows);
    d.left = @min(d.left, d.longest + 1 -| a.cols);
    const sel = d.field.selectionRange();
    const lang = t.language(d.name());
    try c.crop(b);
    if (a.numbers) for (d.top..@min(count, d.top + a.rows)) |i| {
        const num = fmt(a, "{d}", .{i + 1});
        const y = b.y + f(i - d.top) * a.lh;
        try c.draw(a.x0 - (3 + f(num.len)) * a.cw, y, if (i == row) t.fg else 0x495162, num, a.size, a.lh, true, false);
    };
    const viewport = box(a.x0, b.y, b.x + b.w - a.x0 - 10, b.h - 5);
    try c.crop(viewport);
    const x = a.x0 - f(d.left) * a.cw;
    for (d.top..@min(count, d.top + a.rows)) |i| {
        const y = b.y + f(i - d.top) * a.lh;
        const line = d.line(i);
        const from = d.lines.items[i];
        if (a.mode == .find and a.query.text().len > 0) {
            const q = a.query.text();
            const start = doc.byteAt(line, d.left);
            const end = doc.byteAt(line, d.left + a.cols + 1);
            var offset = start;
            while (std.mem.findPos(u8, line[0..end], offset, q)) |found| {
                const at = doc.columns(line[0..found]);
                try c.rect(x + f(at) * a.cw, y, f(doc.columns(q)) * a.cw, a.lh, 0x3e3022);
                offset = found + q.len;
            }
        }
        if (sel.end > from and sel.start <= from + line.len) {
            const lo = doc.columns(line[0..sel.start -| from]);
            const hi = doc.columns(line[0..@min(line.len, sel.end - from)]) + @as(usize, @intFromBool(sel.end > from + line.len));
            try c.rect(x + f(lo) * a.cw, y, f(hi - lo) * a.cw, a.lh, t.selection);
        }
        if (a.guides) {
            const spaces = doc.columns(line[0 .. line.len - std.mem.trimStart(u8, line, " \t").len]);
            var guide: usize = d.left - d.left % 4;
            while (guide < @min(spaces, d.left + a.cols)) : (guide += 4)
                try c.rect(x + f(guide) * a.cw, y, 1, a.lh, 0x232529);
        }
        try drawLine(a, c, line, lang, y, d.left);
        if (i == row and a.mode == .edit and a.caret_on) {
            const cx = x + f(col) * a.cw;
            try c.rect(cx, y + 1, 2, a.lh - 2, 0x74ade8);
            if (d.field.composing) try c.draw(cx, y, t.gold, d.field.preeditText(), a.size, a.lh, true, false);
        }
    }
    c.resetClip();
    if (count > a.rows) {
        const h = @max(20, b.h * f(a.rows) / f(count));
        const y = b.y + (b.h - h) * f(d.top) / f(count - a.rows);
        const track = box(b.x + b.w - 12, b.y, 12, b.h);
        try a.hit(track, .scroll);
        try c.box(box(track.x + 2, y, 5, h), 2, if (track.contains(a.mx, a.my)) t.muted else 0x393d40);
    }
    if (d.longest + 1 > a.cols) {
        const width = @max(18, viewport.w * f(a.cols) / f(d.longest + 1));
        const left = viewport.x + (viewport.w - width) * f(d.left) / f(d.longest + 1 - a.cols);
        try a.hit(box(viewport.x, b.y + b.h - 9, viewport.w, 9), .across);
        try c.box(box(left, b.y + b.h - 8, width, 5), 2, 0x393d40);
    }
}

fn drawLine(a: *App, c: *Canvas, s: []const u8, lang: []const u8, y: f32, left: usize) !void {
    // Clip before shaping so a one-line data file doesn't fill the glyph atlas.
    const first = doc.byteAt(s, left);
    const start = doc.columns(s[0..first]);
    const visible = s[first..];
    const cutoff = doc.byteAt(visible, a.cols + 2);
    var lex: t.Lexer = .{ .text = visible[0..cutoff], .lang = lang };
    var column = start;
    while (lex.next()) |tok| {
        var it = std.mem.splitScalar(u8, lex.text[tok.start..tok.end], '\t');
        while (it.next()) |run| {
            const x = a.x0 + (f(column) - f(left)) * a.cw;
            try c.draw(x, y, tok.color, run, a.size, a.lh, true, tok.italic);
            column += doc.columns(run);
            if (it.index != null) column = doc.advance(column, '\t');
        }
    }
}

fn button(a: *App, c: *Canvas, x: f32, y: f32, ic: Icon, cmd: ed.Cmd) !void {
    const r = box(x, y, 32, bar);
    try a.hit(r, .{ .cmd = cmd });
    if (r.contains(a.mx, a.my)) try c.box(r, 5, t.active);
    try c.icon(ic, x + 7, y + 5, 18);
}

fn status(a: *App, c: *Canvas) !void {
    const b = a.bounds.status;
    try c.rect(0, b.y, b.w, 1, t.border);
    const panels: f32 = if (a.right) b.w - 96 else 0;
    try button(a, c, panels, b.y, .tree, .sidebar);
    try button(a, c, panels + 32, b.y, .panel, .flip);
    try button(a, c, panels + 64, b.y, .gear, .settings);
    const sx: f32 = if (a.right) 0 else 96;
    try button(a, c, sx, b.y, .search, .open);
    var right = b.w - (if (a.right) @as(f32, 112) else 16);
    const start = sx + 40;
    var message = a.message;
    if (a.active()) |d| {
        if (message.len == 0) message = if (d.path) |p| a.tree.relative(p) else d.name();
        const parts = [_][]const u8{
            t.language(d.name()),                                 "4 spaces",                                if (d.crlf) "CRLF" else "",
            fmt(a, "{d:.1} KB", .{f(d.field.text().len) / 1024}), fmt(a, "{d} lines", .{d.lines.items.len}), fmt(a, "{d}:{d}", .{ d.row() + 1, d.column() + 1 }),
        };
        for (parts, 0..) |s, i| {
            if (s.len == 0) continue;
            const len = f(s.len) * c.ui;
            if (right - len < start + @min(180, b.w / 3)) break;
            right -= len;
            try c.text(right, b.y, t.dim, s);
            if (i == 5 or i == 1) try a.hit(box(right, b.y, len, bar), .{ .cmd = if (i == 5) .goto else .settings });
            right -= 3 * c.ui;
        }
    }
    try c.crop(box(start, b.y, right - start, bar));
    defer c.resetClip();
    try c.text(start, b.y, if (a.message.len > 0) t.gold else t.dim, message);
}

fn searchBar(a: *App, c: *Canvas) !void {
    const b = a.bounds.body;
    const height: f32 = if (a.replace_open) 86 else 48;
    a.bounds.body.y += height;
    a.bounds.body.h -= height;
    try c.rect(b.x, b.y + height - 1, b.w, 1, t.border);
    const width = b.w - 206;
    const n: usize = if (a.replace_open) 2 else 1;
    for (0..n) |i| {
        const y = b.y + 6 + 38 * f(i);
        const editing = a.editing_replacement == (i == 1);
        const field = if (i == 0) &a.query else &a.replacement;
        const r = box(b.x + 10, y, width, 34);
        try c.box(r, 6, if (editing) t.active else t.tree);
        try c.crop(r);
        const text = field.text();
        const caret = f(doc.columns(text[0..field.caret])) * c.ui;
        const x = r.x + 9 - @max(0, caret - width + 22);
        try a.hit(r, .{ .field = .{ .origin = x, .pitch = c.ui, .replacement = i == 1 } });
        if (editing and field.hasSelection()) {
            const start = field.selectionRange().start;
            try c.rect(x + f(doc.columns(text[0..start])) * c.ui, y + 4, f(doc.columns(field.selectedText())) * c.ui, 26, t.selection);
        }
        const hint = if (i == 0) "Search…" else "Replace with…";
        try c.text(x, y + 3, if (text.len > 0) t.fg else t.muted, if (text.len > 0) text else hint);
        if (editing) try c.rect(x + caret, y + 5, 2, 24, t.accent);
        c.resetClip();
    }
    const tools = [_]struct { ed.SearchAction, []const u8, f32, f32 }{
        .{ .previous, "Prev", 0, 52 }, .{ .next, "Next", 54, 52 }, .{ .close, "Close", 108, 66 },
        .{ .one, "Replace", 0, 83 },   .{ .all, "All", 86, 56 },
    };
    for (tools[0..if (a.replace_open) @as(usize, 5) else 3], 0..) |tool, i| {
        const r = box(b.x + width + 18 + tool[2], b.y + 6 + 38 * f(i / 3), tool[3], 34);
        try a.hit(r, .{ .search = tool[0] });
        if (r.contains(a.mx, a.my)) try c.box(r, 5, t.active);
        try c.text(r.x + 8, r.y + 3, t.fg, tool[1]);
    }
}

fn popup(a: *App, c: *Canvas, width: f32, height: f32) !void {
    const w = @min(684, width - 32);
    const x = @round((width - w) / 2);
    const y = @min(80, @round(height / 10));
    const count = a.matches.items.len;
    const cap = @max(1, @min(12, whole((height - y - 98) / 36)));
    const n = @min(cap, count);
    const confirm = a.mode == .confirm;
    const list = a.mode == .commands or a.mode == .files or a.mode == .settings;
    const h: f32 = if (confirm) 100 else 82 + f(n) * 36;
    try c.box(box(x - 1, y - 1, w + 2, h + 2), 9, t.border);
    try c.box(box(x, y, w, h), 8, 0x0b0c0d);
    try c.crop(box(x + 4, y, w - 8, h));
    defer c.resetClip();
    if (confirm) {
        try c.text(x + 14, y + 10, t.fg, fmt(a, "Save changes to {s}?", .{a.active().?.name()}));
        var at = x + 12;
        for ([_]struct { []const u8, z.os.Key }{ .{ "Save", .key_s }, .{ "Discard", .key_d }, .{ "Cancel", .escape } }) |item| {
            const r = box(at, y + 50, f(item[0].len) * c.ui + 24, 34);
            try a.hit(r, .{ .answer = item[1] });
            try c.box(r, 5, if (r.contains(a.mx, a.my)) t.hover else t.active);
            try c.text(at + 12, y + 53, if (item[1] == .key_s) t.accent else t.fg, item[0]);
            at += r.w + 8;
        }
        return;
    }
    const hint: []const u8 = switch (a.mode) {
        .commands => "Execute a command…",
        .files => "Find a file or enter a path…",
        .settings => "Settings…",
        .goto => "Go to line…",
        .save_as => "Save as…",
        else => "",
    };
    const q = a.query.text();
    const sel = a.query.selectionRange();
    const cursor = f(doc.columns(q[0..a.query.caret])) * c.ui;
    const start = x + 12 - @max(0, cursor - w + 32);
    try a.hit(box(x, y, w, 41), .{ .field = .{ .origin = start, .pitch = c.ui } });
    if (a.query.hasSelection()) try c.rect(start + f(doc.columns(q[0..sel.start])) * c.ui, y + 7, f(doc.columns(a.query.selectedText())) * c.ui, 26, t.selection);
    try c.text(start, y + 7, if (q.len == 0) t.muted else t.fg, if (q.len == 0) hint else q);
    try c.rect(start + cursor, y + 9, 2, 23, t.accent);
    try c.rect(x, y + 41, w, 1, t.border);
    if (list and n > 0) {
        a.first = std.math.clamp(a.first, a.selected + 1 -| n, @min(a.selected, count - n));
        for (a.matches.items[a.first..][0..n], 0..) |item, j| {
            const i = j + a.first;
            const r = box(x + 4, y + 46 + f(j) * 36, w - 8, 36);
            try a.hit(r, .{ .item = i });
            if (i == a.selected) try c.box(r, 4, 0x282c33);
            const room = whole((w - 34) / c.ui) -| item.keys.len;
            try c.text(x + 11, r.y + 4, t.fg, item.text[0..doc.byteAt(item.text, room)]);
            try c.text(x + w - 14 - c.ui * f(item.keys.len), r.y + 4, t.dim, item.keys);
        }
    }
    const help: []const u8 = if (a.message.len > 0) a.message else switch (a.mode) {
        .goto, .save_as => "Confirm  Enter    Cancel  Esc",
        else => if (count == 0) "No matches" else "Run  Enter    Cancel  Esc",
    };
    try c.rect(x, y + h - 38, w, 1, t.border);
    try c.text(@max(x + 12, x + w - 14 - c.ui * f(help.len)), y + h - 32, t.dim, help);
}
