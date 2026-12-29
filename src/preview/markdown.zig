//! Markdown as a page of blocks, by the rules of CommonMark with the tables,
//! task lists, alerts and footnotes of GitHub. First lines become blocks, with
//! a stack of the quotes and lists around them; then the text in each block is
//! read, when all names of links are known.
const std = @import("std");
const Allocator = std.mem.Allocator;
const gui = @import("../screen/gui.zig");
const pages = @import("page.zig");
const pictures = @import("pictures.zig");
const Align = gui.Align;
const Block = pages.Block;
const Look = @import("blocks.zig").Look;
const Mark = pages.Mark;
const Span = pages.Span;
const TableRow = pages.TableRow;
const eq = std.ascii.eqlIgnoreCase;

const Error = Allocator.Error;
const Link = struct { to: []const u8 };
const Raw = struct {
    b: Block,
    /// Text that is still to be read.
    src: []const u8 = "",
    /// The list whose item begins here.
    list: ?usize = null,
    /// Tables: the text of each cell.
    cells: []const []const []const u8 = &.{},
};
const List = struct { mark: u8, loose: bool = false };
const Note = struct { name: []const u8, out: std.ArrayList(Raw) = .empty, number: usize = 0 };
const Holder = struct {
    kind: enum { quote, item, note },
    /// Columns that belong to it, of an item or a note.
    pad: usize = 0,
    marker: []const u8 = "",
    list: usize = 0,
    note: usize = 0,
    alert: pages.Alert = .none,
    id: usize = 0,
    /// Nothing has been in it so far.
    empty: bool = true,
    /// Its marker was shown.
    shown: bool = false,
};

pub fn read(al: Allocator, src: []const u8) Error![]const Block {
    return readWith(al, src, .{});
}
pub fn readWith(al: Allocator, src: []const u8, how: Look) Error![]const Block {
    var r: Reader = .{ .al = al, .how = how };
    return r.page(src);
}

const Reader = struct {
    al: Allocator,
    how: Look = .{},
    /// The line that is read, before its tabs became spaces.
    raw: []const u8 = "",
    /// The line that is read, and where the open block began.
    now: usize = 0,
    from: usize = 0,
    out: std.ArrayList(Raw) = .empty,
    stack: std.ArrayList(Holder) = .empty,
    lists: std.ArrayList(List) = .empty,
    notes: std.ArrayList(Note) = .empty,
    links: std.StringHashMapUnmanaged(Link) = .empty,
    names: std.StringHashMapUnmanaged(usize) = .empty,
    leaf: enum { none, para, fence, code, html, table } = .none,
    text: std.ArrayList(u8) = .empty,
    rows: std.ArrayList([]const []const u8) = .empty,
    aligns: []const Align = &.{},
    // An open fence.
    tick: u8 = 0,
    ticks: usize = 0,
    inset: usize = 0,
    info: []const u8 = "",
    /// What ends a piece of HTML; nothing is an empty line.
    until: []const u8 = "",
    /// There was an empty line just before.
    gap: bool = false,
    center: bool = false,
    refs: usize = 0,
    /// Quotes so far, and those around the last block.
    quotes: usize = 0,
    around: [32]usize = @splat(0),

    fn page(r: *Reader, src: []const u8) Error![]const Block {
        const top = settings(src);
        r.now = std.mem.countScalar(u8, src[0..top], '\n');
        var it = std.mem.splitScalar(u8, src[top..], '\n');
        while (it.next()) |l| : (r.now += 1) {
            if (it.peek() == null and l.len == 0) break;
            r.raw = std.mem.trimEnd(u8, l, "\r");
            try r.line(try untab(r.al, r.raw));
        }
        try r.closeTo(0);

        var out: std.ArrayList(Block) = .empty;
        try r.finish(&out, r.out.items);
        // Notes in the order in which they are named.
        var n: usize = 1;
        while (n <= r.refs) : (n += 1) for (r.notes.items) |*x| if (x.number == n) {
            if (n == 1) try out.append(r.al, .{ .kind = .rule });
            const from = out.items.len;
            try r.finish(&out, x.out.items);
            for (out.items[from..], 0..) |*b, i| {
                b.small = true;
                if (i > 0) continue;
                b.tight = n > 1;
                b.marker = try std.fmt.allocPrint(r.al, "{d}.", .{n});
                b.anchor = try std.fmt.allocPrint(r.al, "note-{d}", .{n});
            }
            break;
        };
        return out.items;
    }

    // ---- blocks ------------------------------------------------------------

    /// The rest of the line after what `s` lacks of it, with its own tabs.
    fn rest(r: *Reader, s0: []const u8, s: []const u8) ![]const u8 {
        const gone = s0.len - s.len;
        if (s0.len == r.raw.len) return s;
        var at: usize = 0;
        var col: usize = 0;
        while (col < gone and at < r.raw.len) : (at += 1) col = if (r.raw[at] == '\t') (col / 4 + 1) * 4 else col + 1;
        if (col <= gone) return r.raw[at..];
        const out = try r.al.alloc(u8, col - gone + r.raw.len - at);
        @memset(out[0 .. col - gone], ' ');
        @memcpy(out[col - gone ..], r.raw[at..]);
        return out;
    }

    fn line(r: *Reader, s0: []const u8) Error!void {
        var s = s0;
        // Which of the open quotes and lists go on here.
        var n: usize = 0;
        while (n < r.stack.items.len) : (n += 1) {
            const h = &r.stack.items[n];
            const pad = spaces(s);
            if (h.kind == .quote) {
                if (pad > 3 or pad == s.len or s[pad] != '>') break;
                s = s[pad + 1 ..];
                if (s.len > 0 and s[0] == ' ') s = s[1..];
            } else if (pad == s.len) {
                if (h.empty and r.leaf == .none) break;
                s = s[@min(h.pad, s.len)..];
            } else if (pad >= h.pad) s = s[h.pad..] else break;
        }
        const all = n == r.stack.items.len;
        if (all) switch (r.leaf) {
            .fence => {
                const pad = spaces(s);
                const t = std.mem.trimEnd(u8, s[pad..], " \t");
                if (pad < 4 and t.len >= r.ticks and std.mem.allEqual(u8, t, r.tick)) return r.closeLeaf();
                return r.add(try r.rest(s0, s[@min(pad, r.inset)..]));
            },
            .html => {
                if (r.until.len == 0 and spaces(s) == s.len) {
                    try r.closeLeaf();
                } else {
                    try r.add(s);
                    if (r.until.len > 0 and std.ascii.findIgnoreCase(s, r.until) != null) try r.closeLeaf();
                    return;
                }
            },
            .code => {
                const pad = spaces(s);
                if (pad >= 4 or pad == s.len) return r.add(try r.rest(s0, s[@min(4, s.len)..]));
                try r.closeLeaf();
            },
            else => {},
        };
        if (std.mem.findNone(u8, s, " \t") == null) {
            if (!all) try r.closeTo(n) else if (r.leaf == .para or r.leaf == .table) try r.closeLeaf();
            r.gap = true;
            return;
        }
        // What begins here?
        var sibling: ?usize = null;
        while (true) {
            const here = n == r.stack.items.len;
            const para = r.leaf == .para;
            const pad = spaces(s);
            if (pad >= 4) {
                if (para) break;
                try r.closeTo(n);
                try r.begins();
                r.leaf = .code;
                return r.add(try r.rest(s0, s[4..]));
            }
            const t = s[pad..];
            if (t[0] == '>' and r.stack.items.len < 24) {
                try r.closeTo(n);
                try r.begins();
                s = t[1..];
                if (s.len > 0 and s[0] == ' ') s = s[1..];
                r.quotes += 1;
                try r.stack.append(r.al, .{ .kind = .quote, .id = r.quotes });
                n += 1;
                if (if (spaces(s) < 4) alertOf(s) else null) |x| {
                    r.stack.items[n - 1].alert = x;
                    return r.emit(.{ .b = .{ .title = true, .spans = try r.al.dupe(Span, &.{.{ .text = x.name(), .mark = .{ .bold = true } }}) } });
                }
                if (std.mem.findNone(u8, s, " ") == null) return;
                continue;
            }
            if (headingOf(t)) |x| {
                try r.closeTo(n);
                try r.begins();
                return r.emit(.{ .b = .{ .kind = .heading, .level = x[0] }, .src = x[1] });
            }
            if (t[0] == '`' or t[0] == '~') {
                const k = std.mem.findNone(u8, t, t[0..1]) orelse t.len;
                if (k >= 3 and (t[0] == '~' or std.mem.findScalar(u8, t[k..], '`') == null)) {
                    try r.closeTo(n);
                    try r.begins();
                    r.leaf = .fence;
                    r.tick = t[0];
                    r.ticks = k;
                    r.inset = pad;
                    r.info = std.mem.trim(u8, t[k..], " \t{.");
                    return;
                }
            }
            if (htmlStart(t, para)) |end| {
                try r.closeTo(n);
                try r.begins();
                r.leaf = .html;
                r.until = end;
                try r.add(s);
                if (end.len > 0 and std.ascii.findIgnoreCase(t, end) != null) try r.closeLeaf();
                return;
            }
            if (para and here and (t[0] == '=' or t[0] == '-')) {
                const u = std.mem.trimEnd(u8, t, " \t");
                if (std.mem.allEqual(u8, u, t[0])) {
                    try r.definitions();
                    if (r.text.items.len > 0) {
                        r.leaf = .none;
                        return r.emit(.{ .b = .{ .kind = .heading, .level = if (t[0] == '=') 1 else 2 }, .src = try r.take() });
                    }
                    r.leaf = .none;
                }
            }
            if (isRule(t)) {
                try r.closeTo(n);
                try r.begins();
                return r.emit(.{ .b = .{ .kind = .rule } });
            }
            if (itemOf(t)) |m| if (r.stack.items.len < 24 and !(para and here and (m.rest.len == 0 or m.number > 1))) {
                if (!here and r.stack.items[n].kind == .item) sibling = r.stack.items[n].list;
                try r.closeTo(n);
                const same = if (sibling) |x| r.lists.items[x].mark == m.mark else false;
                if (same) {
                    if (r.gap) r.lists.items[sibling.?].loose = true;
                } else {
                    try r.begins();
                    try r.lists.append(r.al, .{ .mark = m.mark });
                }
                // How far the text is in; code in an item starts after one space.
                const after = spaces(m.rest);
                const blank = after == m.rest.len;
                const inner = if (blank or after > 4) @min(m.rest.len, 1) else after;
                try r.stack.append(r.al, .{ .kind = .item, .pad = pad + m.marker.len + @max(inner, 1), .marker = if (m.number < 0) "•" else m.marker, .list = if (same) sibling.? else r.lists.items.len - 1 });
                sibling = null;
                n += 1;
                s = m.rest[inner..];
                r.gap = false;
                if (blank) return;
                continue;
            };
            if (noteOf(t)) |x| {
                try r.closeTo(n);
                try r.notes.append(r.al, .{ .name = try folded(r.al, x[0]) });
                try r.stack.append(r.al, .{ .kind = .note, .pad = 4, .note = r.notes.items.len - 1 });
                n += 1;
                r.gap = false;
                s = x[1];
                if (std.mem.findNone(u8, s, " ") == null) return;
                continue;
            }
            break;
        }
        const t = std.mem.trimStart(u8, s, " ");
        if (r.leaf == .table) {
            if (n == r.stack.items.len) return r.rows.append(r.al, try columns(r.al, t));
            try r.closeLeaf();
        }
        if (r.leaf == .para) {
            // A line without its `>` or indentation can still go on with one.
            if (n == r.stack.items.len and isDivider(t)) {
                const last = if (std.mem.findScalarLast(u8, r.text.items, '\n')) |x| x + 1 else 0;
                const names = try columns(r.al, try r.al.dupe(u8, r.text.items[last..]));
                const marks = try columns(r.al, t);
                if (names.len == marks.len) {
                    r.text.items.len = last -| 1;
                    if (r.text.items.len > 0) try r.closeLeaf();
                    r.text.clearRetainingCapacity();
                    const aligns = try r.al.alloc(Align, marks.len);
                    for (marks, aligns) |m, *q| q.* = if (m.len == 0 or m[m.len - 1] != ':') .left else if (m[0] == ':') .center else .right;
                    r.aligns = aligns;
                    r.rows = .empty;
                    try r.rows.append(r.al, names);
                    r.leaf = .table;
                    return;
                }
            }
            return r.add(t);
        }
        try r.closeTo(n);
        try r.begins();
        r.leaf = .para;
        return r.add(t);
    }

    /// One more line of what is open.
    fn add(r: *Reader, s: []const u8) !void {
        if (r.text.items.len > 0 or r.leaf == .fence or r.leaf == .code or r.leaf == .html) try r.text.append(r.al, '\n');
        try r.text.appendSlice(r.al, s);
    }
    fn take(r: *Reader) ![]const u8 {
        const s = std.mem.trimEnd(u8, try r.text.toOwnedSlice(r.al), " \t\n");
        return s;
    }

    /// Something new begins in the innermost quote or list.
    fn begins(r: *Reader) !void {
        r.from = r.now;
        if (r.stack.items.len > 0) {
            const h = &r.stack.items[r.stack.items.len - 1];
            if (h.kind == .item and !h.empty and r.gap) r.lists.items[h.list].loose = true;
            h.empty = false;
        }
    }

    fn closeTo(r: *Reader, n: usize) !void {
        try r.closeLeaf();
        while (r.stack.items.len > n) {
            const h = r.stack.items[r.stack.items.len - 1];
            if (h.kind == .item and h.empty) try r.emit(.{ .b = .{} });
            r.stack.items.len -= 1;
        }
    }

    fn closeLeaf(r: *Reader) Error!void {
        const was = r.leaf;
        r.leaf = .none;
        switch (was) {
            .none => {},
            .para => {
                try r.definitions();
                if (r.text.items.len > 0) try r.emit(.{ .b = .{}, .src = try r.take() });
            },
            .fence, .code => {
                const s = try r.text.toOwnedSlice(r.al);
                const all = if (s.len > 0) s[1..] else s;
                const name = r.info[0 .. std.mem.findAny(u8, r.info, " ,{}:") orelse r.info.len];
                try r.emit(.{ .b = .{ .kind = .code, .text = if (was == .code) std.mem.trimEnd(u8, all, "\n ") else all, .lang = if (was == .code) "" else name } });
            },
            .table => {
                const n = r.aligns.len;
                const cells = try r.rows.toOwnedSlice(r.al);
                try r.emit(.{ .b = .{ .kind = .table, .aligns = r.aligns }, .cells = cells[0..if (n == 0) 0 else cells.len] });
            },
            .html => {
                const s = try r.text.toOwnedSlice(r.al);
                const blocks = try pages.htmlWith(r.al, s, r.how);
                for (blocks) |b| try r.emit(.{ .b = b });
                // What is in the middle often has empty lines around it.
                for ([_][]const u8{ "div", "p", "center" }) |name| {
                    const opened = std.mem.countScalar(u8, s, '<') > 0 and openTag(s, name);
                    if (opened) r.center = true;
                    var buf: [12]u8 = undefined;
                    const end = std.fmt.bufPrint(&buf, "</{s}", .{name}) catch continue;
                    if (std.ascii.findIgnoreCase(s, end) != null) r.center = false;
                }
            },
        }
    }

    fn emit(r: *Reader, raw: Raw) Error!void {
        var x = raw;
        x.b.line = r.from;
        const html = x.b.quote > 0 or x.b.indent > 0 or x.b.marker.len > 0;
        var quote: usize = 0;
        var indent: usize = 0;
        var out = &r.out;
        for (r.stack.items) |*h| switch (h.kind) {
            .quote => {
                if (quote == 0) x.b.outer = @intCast(indent);
                if (r.around[quote] == h.id and x.b.joined == quote) x.b.joined += 1;
                r.around[quote] = h.id;
                quote += 1;
                x.b.alert = h.alert;
            },
            .note => {
                out = &r.notes.items[h.note].out;
                indent = 1;
                quote = 0;
            },
            .item => {
                indent += 1;
                if (h.shown) continue;
                h.shown = true;
                const list = r.lists.items[h.list];
                _ = list;
                const inner = h == &r.stack.items[r.stack.items.len - 1] or for (r.stack.items[(@intFromPtr(h) - @intFromPtr(r.stack.items.ptr)) / @sizeOf(Holder) + 1 ..]) |*y| {
                    if (y.kind == .item and !y.shown) break false;
                } else true;
                if (inner and x.b.kind == .text and !html) {
                    x.b.marker = h.marker;
                    x.list = h.list;
                } else {
                    // Alone, before what does not have room for it.
                    try out.append(r.al, .{ .b = .{ .marker = h.marker, .indent = @intCast(@min(indent, 200)), .quote = @intCast(quote), .joined = x.b.joined, .outer = x.b.outer, .line = x.b.line }, .list = h.list });
                    x.b.joined = @intCast(quote);
                    r.gap = false;
                }
            },
        };
        r.around[quote] = 0;
        if (x.b.marker.len > 0 and !html) {
            const s = x.src;
            const box = s.len >= 3 and s[0] == '[' and s[2] == ']' and (s.len == 3 or s[3] == ' ' or s[3] == '\n');
            if (box and (s[1] == ' ' or s[1] == 'x' or s[1] == 'X')) {
                x.b.marker = if (s[1] == ' ') "☐" else "☑";
                x.src = std.mem.trimStart(u8, s[3..], " \n");
            }
        }
        x.b.indent = @intCast(@min(x.b.indent + indent, 200));
        x.b.quote = @intCast(@min(x.b.quote + quote, 200));
        if (r.center) x.b.center = true;
        if (x.list == null and !r.gap and indent > 0) x.b.tight = true;
        if (x.list != null and !r.gap and indent > 1) x.b.tight = true;
        // A title and the first thing below it.
        if (out.items.len > 0 and out.items[out.items.len - 1].b.title and !r.gap) x.b.tight = true;
        r.gap = false;
        try out.append(r.al, x);
    }

    /// Take the names of links off the start of a paragraph.
    fn definitions(r: *Reader) !void {
        if (r.text.items.len == 0 or r.text.items[0] != '[') return;
        // The names stay, the text that is open does not.
        const s = try r.al.dupe(u8, r.text.items);
        var i: usize = 0;
        while (i < s.len and s[i] == '[') {
            const end = labelEnd(s, i) orelse break;
            if (end + 1 >= s.len or s[end + 1] != ':' or std.mem.trim(u8, s[i + 1 .. end], " \n").len == 0) break;
            var j = past(s, end + 2, 1) orelse break;
            if (j >= s.len) break;
            const to = destination(s, j) orelse break;
            j = to.end;
            // A title that is not alone on its line is none.
            var stop: ?usize = null;
            if (std.mem.findNonePos(u8, s, j, " ")) |e| {
                if (s[e] == '\n') stop = e;
            } else stop = s.len;
            if (past(s, j, 1)) |q| if (q > j and q < s.len) if (titleEnd(s, q)) |e| {
                const after = std.mem.findNonePos(u8, s, e, " ") orelse s.len;
                if (after == s.len or s[after] == '\n') stop = after;
            };
            const e = stop orelse break;
            const name = try folded(r.al, s[i + 1 .. end]);
            const got = try r.links.getOrPut(r.al, name);
            if (!got.found_existing) got.value_ptr.* = .{ .to = try unescape(r.al, to.text) };
            i = @min(e + 1, s.len);
        }
        if (i > 0) {
            r.text.clearRetainingCapacity();
            try r.text.appendSlice(r.al, s[i..]);
        }
    }

    // ---- the text of blocks -----------------------------------------------

    fn finish(r: *Reader, out: *std.ArrayList(Block), raws: []const Raw) Error!void {
        var begun: std.ArrayList(usize) = .empty;
        for (raws) |x| {
            var b = x.b;
            if (x.list) |l| {
                if (std.mem.findScalar(usize, begun.items, l) != null) b.tight = !r.lists.items[l].loose else try begun.append(r.al, l);
            }
            if (b.kind == .table and x.cells.len > 0) {
                const rows = try r.al.alloc(TableRow, x.cells.len);
                for (rows, x.cells, 0..) |*row, texts, n| {
                    const cells = try r.al.alloc([]const Span, b.aligns.len);
                    for (cells, 0..) |*c, i| {
                        if (i >= texts.len) {
                            c.* = &.{};
                            continue;
                        }
                        const s = if (std.mem.find(u8, texts[i], "\\|") != null) try std.mem.replaceOwned(u8, r.al, texts[i], "\\|", "|") else texts[i];
                        var t: Inline = .{ .r = r, .s = s, .cell = true };
                        try t.run();
                        c.* = t.spans.items;
                    }
                    row.* = .{ .cells = cells, .head = n == 0 };
                }
                b.rows = rows;
            }
            if (x.src.len > 0) {
                var t: Inline = .{ .r = r, .s = x.src };
                try t.run();
                b.spans = t.spans.items;
                if (b.spans.len > 0 or b.marker.len > 0 or t.images.items.len == 0) try out.append(r.al, b);
                for (t.images.items) |*q| {
                    q.indent = b.indent;
                    q.quote = b.quote;
                    q.center = b.center;
                    q.line = b.line;
                }
                try out.appendSlice(r.al, t.images.items);
            } else try out.append(r.al, b);
        }
    }
};

/// Settings at the top of a page, which are not part of it.
fn settings(src: []const u8) usize {
    if (!std.mem.startsWith(u8, src, "---\n") and !std.mem.startsWith(u8, src, "---\r\n")) return 0;
    var i = std.mem.findScalar(u8, src, '\n').? + 1;
    var n: usize = 0;
    while (i < src.len) : (n += 1) {
        const e = std.mem.findScalarPos(u8, src, i, '\n') orelse src.len;
        const l = src[i..e];
        const t = std.mem.trim(u8, l, " \t\r");
        if (std.mem.eql(u8, t, "---")) return if (n == 0) 0 else @min(e + 1, src.len);
        if (n > 200 or t.len == 0 and n == 0) return 0;
        if (t.len > 0 and std.mem.findScalar(u8, t, ':') == null and l[0] != ' ' and l[0] != '-' and l[0] != '#' and l[0] != '\t') return 0;
        i = e + 1;
    }
    return 0;
}

/// Tabs before the text as spaces.
fn untab(al: Allocator, s: []const u8) ![]const u8 {
    const end = std.mem.findNone(u8, s, " \t>-*+0123456789.)") orelse s.len;
    if (std.mem.findScalar(u8, s[0..end], '\t') == null) return s;
    var out: std.ArrayList(u8) = .empty;
    for (s[0..end]) |c| {
        if (c == '\t') try out.appendNTimes(al, ' ', 4 - out.items.len % 4) else try out.append(al, c);
    }
    try out.appendSlice(al, s[end..]);
    return out.items;
}
fn spaces(s: []const u8) usize {
    return std.mem.findNone(u8, s, " ") orelse s.len;
}

fn headingOf(t: []const u8) ?struct { u8, []const u8 } {
    const n = std.mem.findNone(u8, t, "#") orelse t.len;
    if (n == 0 or n > 6 or n < t.len and t[n] != ' ' and t[n] != '\t') return null;
    var s = std.mem.trim(u8, t[n..], " \t");
    const bare = std.mem.trimEnd(u8, s, "#");
    if (bare.len == 0) s = "" else if (bare.len < s.len and (bare[bare.len - 1] == ' ' or bare[bare.len - 1] == '\t')) s = std.mem.trimEnd(u8, bare, " \t");
    return .{ @intCast(n), s };
}

const Item = struct { mark: u8, marker: []const u8, rest: []const u8, number: i64 };
fn itemOf(t: []const u8) ?Item {
    if (std.mem.findScalar(u8, "-*+", t[0]) != null) {
        if (t.len > 1 and t[1] != ' ') return null;
        return .{ .mark = t[0], .marker = t[0..1], .rest = t[1..], .number = -1 };
    }
    const n = std.mem.findNone(u8, t, "0123456789") orelse return null;
    if (n == 0 or n > 9 or t[n] != '.' and t[n] != ')') return null;
    if (n + 1 < t.len and t[n + 1] != ' ') return null;
    return .{ .mark = t[n], .marker = t[0 .. n + 1], .rest = t[n + 1 ..], .number = std.fmt.parseInt(i64, t[0..n], 10) catch 0 };
}

fn isRule(t: []const u8) bool {
    if (std.mem.findScalar(u8, "-*_", t[0]) == null) return false;
    var n: usize = 0;
    for (t) |c| if (c == t[0]) {
        n += 1;
    } else if (c != ' ' and c != '\t') return false;
    return n >= 3;
}

/// `| --- | :---: |`
fn isDivider(t: []const u8) bool {
    if (std.mem.findNone(u8, t, "|-: \t") != null) return false;
    if (std.mem.findScalar(u8, t, '-') == null or std.mem.findScalar(u8, t, '|') == null and std.mem.findScalar(u8, t, ':') == null) return false;
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, t, " \t|"), '|');
    while (it.next()) |c0| {
        const c = std.mem.trim(u8, c0, " \t");
        const c1 = if (c.len > 0 and c[0] == ':') c[1..] else c;
        const c2 = if (c1.len > 0 and c1[c1.len - 1] == ':') c1[0 .. c1.len - 1] else c1;
        if (c2.len == 0 or !std.mem.allEqual(u8, c2, '-')) return false;
    }
    return true;
}

fn columns(al: Allocator, line: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var t = std.mem.trim(u8, line, " \t\r");
    if (t.len > 0 and t[0] == '|') t = t[1..];
    if (t.len > 0 and t[t.len - 1] == '|' and (t.len < 2 or t[t.len - 2] != '\\')) t = t[0 .. t.len - 1];
    var from: usize = 0;
    var i: usize = 0;
    while (i < t.len) : (i += 1) switch (t[i]) {
        '\\' => i += 1,
        // A bar in code is not the end of a cell, if the code ends.
        '`' => {
            const n = (std.mem.findNonePos(u8, t, i, "`") orelse t.len) - i;
            i = (std.mem.findPos(u8, t, i + n, t[i..][0..n]) orelse i) + n - 1;
        },
        '|' => {
            try out.append(al, std.mem.trim(u8, t[from..i], " \t"));
            from = i + 1;
        },
        else => {},
    };
    try out.append(al, std.mem.trim(u8, t[@min(from, t.len)..], " \t"));
    return out.items;
}

fn alertOf(s: []const u8) ?pages.Alert {
    const t = std.mem.trim(u8, s, " \t");
    if (t.len < 5 or !std.mem.startsWith(u8, t, "[!") or t[t.len - 1] != ']') return null;
    var buf: [16]u8 = undefined;
    if (t.len - 3 > buf.len) return null;
    const x = std.meta.stringToEnum(pages.Alert, std.ascii.lowerString(&buf, t[2 .. t.len - 1])) orelse return null;
    return if (x == .none) null else x;
}

/// `[^name]: text`
fn noteOf(t: []const u8) ?struct { []const u8, []const u8 } {
    if (!std.mem.startsWith(u8, t, "[^")) return null;
    const e = std.mem.findScalar(u8, t, ']') orelse return null;
    if (e < 3 or e + 1 >= t.len or t[e + 1] != ':' or std.mem.findAny(u8, t[0..e], " \t") != null) return null;
    return .{ t[2..e], std.mem.trimStart(u8, t[e + 2 ..], " ") };
}

/// What ends the HTML that begins here, if any does.
fn htmlStart(t: []const u8, para: bool) ?[]const u8 {
    if (t.len < 2 or t[0] != '<') return null;
    if (std.mem.startsWith(u8, t, "<!--")) return "-->";
    if (std.mem.startsWith(u8, t, "<?")) return "?>";
    if (std.mem.startsWith(u8, t, "<![CDATA[")) return "]]>";
    if (t[1] == '!' and t.len > 2 and std.ascii.isAlphabetic(t[2])) return ">";
    const name = pages.nameOf(t[1..]);
    const after = 1 + @as(usize, @intFromBool(t[1] == '/')) + name.len;
    for ([_][]const u8{ "script", "pre", "style", "textarea" }, [_][]const u8{ "</script>", "</pre>", "</style>", "</textarea>" }) |x, e| {
        if (eq(name, x) and t[1] != '/') return e;
    }
    const known = "address article aside base basefont blockquote body caption center col colgroup dd details dialog dir div dl dt fieldset figcaption figure footer form frame frameset h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link main menu menuitem nav noframes ol optgroup option p param search section summary table tbody td tfoot th thead title tr track ul";
    var it = std.mem.splitScalar(u8, known, ' ');
    while (it.next()) |x| if (eq(name, x)) {
        if (after >= t.len or std.mem.findScalar(u8, " \t>/", t[after]) != null) return "";
    };
    if (para) return null;
    // Any other tag, alone on its line.
    const e = tagEnd(t, 0) orelse return null;
    return if (std.mem.findNonePos(u8, t, e, " \t") == null) "" else null;
}

/// Whether `s` has a tag that puts what follows in the middle.
fn openTag(s: []const u8, name: []const u8) bool {
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, s, i, '<')) |at| {
        i = at + 1;
        const e = std.mem.findScalarPos(u8, s, i, '>') orelse return false;
        const tag = s[i..e];
        if (!eq(pages.nameOf(tag), name) or tag.len == 0 or tag[0] == '/') continue;
        if (eq(name, "center") or eq(pages.attrOf(tag, "align") orelse "", "center")) return true;
    }
    return false;
}

/// The end of a tag that begins at `at`, when it is written as one should be.
fn tagEnd(s: []const u8, at: usize) ?usize {
    var i = at + 1;
    if (i >= s.len) return null;
    if (s[i] == '!') {
        if (std.mem.startsWith(u8, s[i..], "!--")) {
            if (std.mem.startsWith(u8, s[i..], "!-->")) return i + 4;
            if (std.mem.startsWith(u8, s[i..], "!--->")) return i + 5;
            return if (std.mem.findPos(u8, s, i + 3, "-->")) |e| e + 3 else null;
        }
        if (std.mem.startsWith(u8, s[i..], "![CDATA[")) return if (std.mem.findPos(u8, s, i, "]]>")) |e| e + 3 else null;
        if (i + 1 >= s.len or !std.ascii.isAlphabetic(s[i + 1])) return null;
        return if (std.mem.findScalarPos(u8, s, i, '>')) |e| e + 1 else null;
    }
    if (s[i] == '?') return if (std.mem.findPos(u8, s, i + 1, "?>")) |e| e + 2 else null;
    const closes = s[i] == '/';
    if (closes) i += 1;
    if (i >= s.len or !std.ascii.isAlphabetic(s[i])) return null;
    while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or s[i] == '-')) i += 1;
    while (true) {
        const b = i;
        while (i < s.len and std.ascii.isWhitespace(s[i])) i += 1;
        if (i >= s.len) return null;
        if (s[i] == '>') return i + 1;
        if (closes) return null;
        if (s[i] == '/') return if (i + 1 < s.len and s[i + 1] == '>') i + 2 else null;
        if (i == b or !std.ascii.isAlphabetic(s[i]) and s[i] != '_' and s[i] != ':') return null;
        while (i < s.len and (std.ascii.isAlphanumeric(s[i]) or std.mem.findScalar(u8, "_.:-", s[i]) != null)) i += 1;
        var j = i;
        while (j < s.len and std.ascii.isWhitespace(s[j])) j += 1;
        if (j >= s.len or s[j] != '=') continue;
        j += 1;
        while (j < s.len and std.ascii.isWhitespace(s[j])) j += 1;
        if (j >= s.len) return null;
        if (s[j] == '"' or s[j] == '\'') {
            i = (std.mem.findScalarPos(u8, s, j + 1, s[j]) orelse return null) + 1;
        } else {
            i = std.mem.findAnyPos(u8, s, j, " \t\n\"'=<>`") orelse return null;
            if (i == j) return null;
        }
    }
}

// ---- links -----------------------------------------------------------------

/// The `]` of a name that begins at `at`.
fn labelEnd(s: []const u8, at: usize) ?usize {
    var i = at + 1;
    while (i < s.len and i - at < 1000) : (i += 1) switch (s[i]) {
        '\\' => i += 1,
        '[' => return null,
        ']' => return i,
        else => {},
    };
    return null;
}
/// Past spaces and at most `lines` ends of lines.
fn past(s: []const u8, from: usize, lines: usize) ?usize {
    var n: usize = 0;
    var i = from;
    while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n')) : (i += 1) if (s[i] == '\n') {
        n += 1;
        if (n > lines) return null;
    };
    return i;
}
fn destination(s: []const u8, at: usize) ?struct { text: []const u8, end: usize } {
    if (at >= s.len) return null;
    if (s[at] == '<') {
        var i = at + 1;
        while (i < s.len) : (i += 1) switch (s[i]) {
            '\\' => i += 1,
            '\n', '<' => return null,
            '>' => return .{ .text = s[at + 1 .. i], .end = i + 1 },
            else => {},
        };
        return null;
    }
    var depth: usize = 0;
    var i = at;
    while (i < s.len) : (i += 1) switch (s[i]) {
        '\\' => if (i + 1 < s.len and isPunct(s[i + 1])) {
            i += 1;
        },
        '(' => depth += 1,
        ')' => {
            if (depth == 0) break;
            depth -= 1;
        },
        0...' ', 0x7f => break,
        else => {},
    };
    if (i == at or depth != 0) return null;
    return .{ .text = s[at..i], .end = i };
}
fn titleEnd(s: []const u8, at: usize) ?usize {
    const close: u8 = switch (s[at]) {
        '"', '\'' => s[at],
        '(' => ')',
        else => return null,
    };
    var i = at + 1;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\\') {
            i += 1;
        } else if (s[i] == close) {
            return i + 1;
        } else if (close == ')' and s[i] == '(') return null;
    }
    return null;
}

/// A name in the way that two of them are compared.
fn folded(al: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeAny(u8, s, " \t\n\r");
    while (it.next()) |w| {
        if (out.items.len > 0) try out.append(al, ' ');
        for (w) |c| try out.append(al, std.ascii.toLower(c));
    }
    return out.items;
}
/// Without backslashes and entities.
pub fn unescape(al: Allocator, s: []const u8) ![]const u8 {
    if (std.mem.findAny(u8, s, "\\&") == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '\\' and i + 1 < s.len and isPunct(s[i + 1])) {
            try out.append(al, s[i + 1]);
            i += 2;
            continue;
        }
        if (s[i] == '&') if (pages.entity(s[i..])) |e| {
            var tmp: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(e[0], &tmp) catch 0;
            try out.appendSlice(al, tmp[0..n]);
            i += e[1];
            continue;
        };
        try out.append(al, s[i]);
        i += 1;
    }
    return out.items;
}
fn isPunct(c: u8) bool {
    return c > ' ' and c < 0x7f and !std.ascii.isAlphanumeric(c);
}

/// Whether a picture can be part of the page.
pub fn shows(src: []const u8, web: bool) bool {
    if (remote(src)) return web;
    return src.len > 0 and local(src) and pictures.kindOf(src[0 .. std.mem.findAny(u8, src, "?#") orelse src.len]) != null;
}
pub fn remote(src: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(src, "https://") or std.ascii.startsWithIgnoreCase(src, "http://");
}
pub fn local(src: []const u8) bool {
    return std.mem.find(u8, src, "://") == null and !std.mem.startsWith(u8, src, "data:") and !std.mem.startsWith(u8, src, "//");
}

// ---- inside of a line ------------------------------------------------------

const Piece = struct {
    text: []const u8 = "",
    mark: Mark = .{},
    href: []const u8 = "",
    /// Marks that could begin or end something: * _ ~ =, or a bracket.
    c: u8 = 0,
    n: usize = 0,
    opens: bool = false,
    closes: bool = false,
    /// Brackets: where the text after it begins, and if it can be a link.
    at: usize = 0,
    live: bool = false,
    picture: []const u8 = "",
    width: f32 = 0,
};

const Inline = struct {
    r: *Reader,
    s: []const u8,
    list: std.ArrayList(Piece) = .empty,
    /// What tags of HTML have turned on.
    mark: Mark = .{},
    href: []const u8 = "",
    /// What stands in for the next picture, on this background.
    instead: []const u8 = "",
    spans: std.ArrayList(Span) = .empty,
    images: std.ArrayList(Block) = .empty,
    /// Strange texts give up rather than take forever.
    work: usize = 0,
    /// Cells of tables have no room for pictures.
    cell: bool = false,

    fn put(t: *Inline, s: []const u8) !void {
        if (s.len > 0) try t.list.append(t.r.al, .{ .text = s, .mark = t.mark, .href = t.href });
    }

    fn run(t: *Inline) Error!void {
        const s = t.s;
        var from: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const at = i;
            const done: bool = switch (s[i]) {
                '\\' => blk: {
                    if (i + 1 >= s.len) break :blk false;
                    if (s[i + 1] == '\n') {
                        try t.put(s[from..i]);
                        try t.put("\n");
                        i = skipSpaces(s, i + 2);
                        break :blk true;
                    }
                    if (!isPunct(s[i + 1])) break :blk false;
                    try t.put(s[from..i]);
                    try t.put(s[i + 1 ..][0..1]);
                    i += 2;
                    break :blk true;
                },
                '\n' => blk: {
                    const line = std.mem.trimEnd(u8, s[from..i], " ");
                    try t.put(line);
                    try t.put(if (s[from..i].len - line.len >= 2) "\n" else " ");
                    i = skipSpaces(s, i + 1);
                    break :blk true;
                },
                '`' => blk: {
                    const n = (std.mem.findNonePos(u8, s, i, "`") orelse s.len) - i;
                    var j = i + n;
                    const end = while (std.mem.findScalarPos(u8, s, j, '`')) |b| {
                        const e = std.mem.findNonePos(u8, s, b, "`") orelse s.len;
                        if (e - b == n) break b;
                        j = e;
                    } else {
                        i += n;
                        continue;
                    };
                    try t.put(s[from..i]);
                    var code: []const u8 = s[i + n .. end];
                    if (std.mem.findScalar(u8, code, '\n') != null) {
                        const own = try t.r.al.dupe(u8, code);
                        std.mem.replaceScalar(u8, own, '\n', ' ');
                        code = own;
                    }
                    if (code.len > 2 and code[0] == ' ' and code[code.len - 1] == ' ' and spaces(code) < code.len) code = code[1 .. code.len - 1];
                    const was = t.mark;
                    t.mark.code = true;
                    try t.put(code);
                    t.mark = was;
                    i = end + n;
                    break :blk true;
                },
                '*', '_', '~', '=' => blk: {
                    const c = s[i];
                    const e = std.mem.findNonePos(u8, s, i, s[i..][0..1]) orelse s.len;
                    const n = e - i;
                    if (c == '=' and n != 2 or c == '~' and n > 2) {
                        i = e;
                        continue;
                    }
                    const before = classBefore(s, i);
                    const after = classAt(s, e);
                    const left = after != .space and (after != .punct or before != .word);
                    const right = before != .space and (before != .punct or after != .word);
                    try t.put(s[from..i]);
                    try t.list.append(t.r.al, .{
                        .text = s[i..e],
                        .mark = t.mark,
                        .href = t.href,
                        .c = c,
                        .n = n,
                        .opens = left and (c != '_' or !right or before == .punct),
                        .closes = right and (c != '_' or !left or after == .punct),
                    });
                    i = e;
                    break :blk true;
                },
                '!', '[' => blk: {
                    const image = s[i] == '!';
                    if (image and (i + 1 >= s.len or s[i + 1] != '[')) break :blk false;
                    if (!image) if (t.noteAt(i)) |x| {
                        try t.put(s[from..i]);
                        const was = t.mark;
                        t.mark = .{ .raised = true };
                        try t.list.append(t.r.al, .{ .text = x[0], .mark = t.mark, .href = x[1] });
                        t.mark = was;
                        i = std.mem.findScalarPos(u8, s, i, ']').? + 1;
                        break :blk true;
                    };
                    const n = 1 + @as(usize, @intFromBool(image));
                    try t.put(s[from..i]);
                    try t.list.append(t.r.al, .{ .text = s[i..][0..n], .mark = t.mark, .href = t.href, .c = s[i], .at = i + n, .live = true });
                    i += n;
                    break :blk true;
                },
                ']' => blk: {
                    try t.put(s[from..i]);
                    from = i;
                    const e = try t.close(i) orelse break :blk false;
                    i = e;
                    break :blk true;
                },
                '<' => blk: {
                    if (addressIn(s, i)) |e| {
                        const to = s[i + 1 .. e - 1];
                        try t.put(s[from..i]);
                        const was = t.href;
                        t.href = if (std.mem.findScalar(u8, to, ':') != null) to else try std.fmt.allocPrint(t.r.al, "mailto:{s}", .{to});
                        try t.put(to);
                        t.href = was;
                        i = e;
                        break :blk true;
                    }
                    const e = tagEnd(s, i) orelse break :blk false;
                    try t.put(s[from..i]);
                    try t.tag(s[i + 1 .. e - 1]);
                    i = e;
                    break :blk true;
                },
                '&' => blk: {
                    const e = pages.entity(s[i..]) orelse break :blk false;
                    try t.put(s[from..i]);
                    var tmp: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(e[0], &tmp) catch 0;
                    try t.put(try t.r.al.dupe(u8, tmp[0..n]));
                    i += e[1];
                    break :blk true;
                },
                'h', 'w' => blk: {
                    const e = webEnd(s, i) orelse break :blk false;
                    try t.put(s[from..i]);
                    const was = t.href;
                    if (was.len == 0) t.href = if (s[i] == 'w') try std.fmt.allocPrint(t.r.al, "http://{s}", .{s[i..e]}) else s[i..e];
                    try t.put(s[i..e]);
                    t.href = was;
                    i = e;
                    break :blk true;
                },
                '@' => blk: {
                    // An address of mail that is only written down.
                    var b = i;
                    while (b > from and (std.ascii.isAlphanumeric(s[b - 1]) or std.mem.findScalar(u8, "._+-", s[b - 1]) != null)) b -= 1;
                    var e = i + 1;
                    while (e < s.len and (std.ascii.isAlphanumeric(s[e]) or std.mem.findScalar(u8, "._-", s[e]) != null)) e += 1;
                    while (e > i + 1 and !std.ascii.isAlphanumeric(s[e - 1])) e -= 1;
                    if (b == i or t.href.len > 0 or std.mem.findScalar(u8, s[i + 1 .. e], '.') == null) break :blk false;
                    try t.put(s[from..b]);
                    t.href = try std.fmt.allocPrint(t.r.al, "mailto:{s}", .{s[b..e]});
                    try t.put(s[b..e]);
                    t.href = "";
                    i = e;
                    break :blk true;
                },
                else => false,
            };
            if (done) from = i else if (i == at) i += 1;
        }
        try t.put(s[from..]);
        t.emphasis(0);
        // Neighbours that look the same become one.
        for (t.list.items) |p| {
            if (p.picture.len > 0) {
                try t.images.append(t.r.al, .{ .kind = .image, .text = p.picture, .lang = p.text, .width = p.width, .href = p.href, .beside = t.images.items.len > 0 });
                continue;
            }
            if (p.text.len == 0) continue;
            if (t.spans.items.len > 0) {
                const last = &t.spans.items[t.spans.items.len - 1];
                if (std.meta.eql(last.mark, p.mark) and std.mem.eql(u8, last.href, p.href)) {
                    if (last.text.ptr + last.text.len == p.text.ptr) {
                        last.text = last.text.ptr[0 .. last.text.len + p.text.len];
                    } else last.text = try std.mem.concat(t.r.al, u8, &.{ last.text, p.text });
                    continue;
                }
            }
            try t.spans.append(t.r.al, .{ .text = p.text, .mark = p.mark, .href = p.href });
        }
        // Pictures leave a space behind.
        while (t.images.items.len > 0 and t.spans.items.len > 0 and std.mem.trim(u8, t.spans.items[t.spans.items.len - 1].text, " \n").len == 0) t.spans.items.len -= 1;
    }

    /// `[^name]`, when there is such a note.
    fn noteAt(t: *Inline, i: usize) ?struct { []const u8, []const u8 } {
        const s = t.s;
        if (i + 2 >= s.len or s[i + 1] != '^') return null;
        const e = std.mem.findScalarPos(u8, s, i, ']') orelse return null;
        const name = folded(t.r.al, s[i + 2 .. e]) catch return null;
        for (t.r.notes.items) |*x| if (std.mem.eql(u8, x.name, name)) {
            if (x.number == 0) {
                t.r.refs += 1;
                x.number = t.r.refs;
            }
            const al = t.r.al;
            return .{ std.fmt.allocPrint(al, "{d}", .{x.number}) catch return null, std.fmt.allocPrint(al, "#note-{d}", .{x.number}) catch return null };
        };
        return null;
    }

    /// The end of a link whose text ends at `i`, if this is one.
    fn close(t: *Inline, i: usize) Error!?usize {
        const s = t.s;
        var k = t.list.items.len;
        const o = while (k > 0) {
            k -= 1;
            const p = &t.list.items[k];
            if (p.c == '[' or p.c == '!') break k;
        } else return null;
        const open = t.list.items[o];
        t.list.items[o].c = 0;
        if (!open.live) return null;
        var end = i + 1;
        const to: []const u8 = blk: {
            if (end < s.len and s[end] == '(') if (inlineLink(s, end)) |x| {
                end = x.end;
                break :blk try unescape(t.r.al, x.text);
            };
            var name = s[open.at..i];
            if (end < s.len and s[end] == '[') if (labelEnd(s, end)) |e| {
                if (e > end + 1) {
                    name = s[end + 1 .. e];
                    end = e + 1;
                } else {
                    const l = t.r.links.get(try folded(t.r.al, name)) orelse return null;
                    end = e + 1;
                    break :blk l.to;
                }
            };
            if (name.len > 999 or name.ptr == s[open.at..i].ptr and hasBracket(name)) return null;
            const l = t.r.links.get(try folded(t.r.al, name)) orelse return null;
            break :blk l.to;
        };
        t.emphasis(o + 1);
        const inner = t.list.items[o + 1 ..];
        if (open.c == '!') {
            var alt: std.ArrayList(u8) = .empty;
            for (inner) |p| try alt.appendSlice(t.r.al, p.text);
            t.list.items.len = o;
            try t.picture(to, alt.items, open.mark, open.href, 0);
            return end;
        }
        t.list.items[o].text = "";
        for (inner) |*p| if (p.href.len == 0) {
            p.href = if (to.len > 0) to else "#";
        };
        // There are no links in links.
        for (t.list.items[0..o]) |*p| if (p.c == '[') {
            p.live = false;
        };
        return end;
    }

    fn picture(t: *Inline, src: []const u8, alt: []const u8, m: Mark, href: []const u8, width: f32) !void {
        if (!t.cell and shows(src, t.r.how.web)) return t.list.append(t.r.al, .{ .picture = src, .text = alt, .width = width, .href = href });
        // Its description stands in for what is not fetched.
        var q = m;
        q.code = true;
        const text = if (alt.len > 0) alt else std.fs.path.basename(src);
        if (text.len > 0) try t.list.append(t.r.al, .{ .text = text, .mark = q, .href = if (href.len > 0) href else src });
    }

    fn tag(t: *Inline, x: []const u8) !void {
        const name = pages.nameOf(x);
        const on = x.len > 0 and x[0] != '/';
        const Names = enum { br, img, source, b, strong, i, em, code, kbd, samp, tt, del, s, strike, sup, sub, mark, a, none };
        var buf: [8]u8 = undefined;
        const which = if (name.len > buf.len) Names.none else std.meta.stringToEnum(Names, std.ascii.lowerString(&buf, name)) orelse .none;
        switch (which) {
            .br => try t.put("\n"),
            .source => t.instead = pages.sourceOf(x, t.r.how.dark) orelse t.instead,
            .img => {
                const src = if (t.instead.len > 0) t.instead else pages.attrOf(x, "src") orelse "";
                t.instead = "";
                try t.picture(src, pages.attrOf(x, "alt") orelse "", t.mark, t.href, pages.widthOf(x));
            },
            .b, .strong => t.mark.bold = on,
            .i, .em => t.mark.italic = on,
            .code, .kbd, .samp, .tt => t.mark.code = on,
            .del, .s, .strike => t.mark.strike = on,
            .sup => t.mark.raised = on,
            .sub => t.mark.lowered = on,
            .mark => t.mark.marked = on,
            .a => t.href = if (on) pages.attrOf(x, "href") orelse "" else "",
            .none => {},
        }
    }

    /// Pair the marks after `from`.
    fn emphasis(t: *Inline, from: usize) void {
        const l = t.list.items;
        var j = from;
        while (j < l.len) {
            const z = &l[j];
            if (!z.closes or z.n == 0 or z.c == 0 or z.c == '[' or z.c == '!') {
                j += 1;
                continue;
            }
            var k = j;
            const found = while (k > from) {
                k -= 1;
                t.work += 1;
                if (t.work > 400_000) return;
                const o = &l[k];
                if (o.c != z.c or !o.opens or o.n == 0) continue;
                if (z.c == '~' or z.c == '=') {
                    if (o.n == z.n) break true;
                    continue;
                }
                // The rule of three.
                if ((o.closes or z.opens) and (o.n + z.n) % 3 == 0 and !(o.n % 3 == 0 and z.n % 3 == 0)) continue;
                break true;
            } else false;
            if (!found) {
                if (!z.opens) z.c = 0;
                j += 1;
                continue;
            }
            const o = &l[k];
            const n: usize = if (z.c == '~' or z.c == '=') z.n else if (o.n >= 2 and z.n >= 2) 2 else 1;
            for (l[k + 1 .. j]) |*p| {
                switch (z.c) {
                    '~' => p.mark.strike = true,
                    '=' => p.mark.marked = true,
                    else => if (n == 2) {
                        p.mark.bold = true;
                    } else {
                        p.mark.italic = true;
                    },
                }
                if (p.c != '[' and p.c != '!') p.c = 0;
            }
            t.work += j - k;
            o.n -= n;
            z.n -= n;
            o.text = o.text[0..o.n];
            z.text = z.text[0..z.n];
            if (z.n == 0) j += 1;
        }
        for (l[from..]) |*p| if (p.c != '[' and p.c != '!') {
            p.c = 0;
        };
    }
};

fn skipSpaces(s: []const u8, from: usize) usize {
    return std.mem.findNonePos(u8, s, from, " \t") orelse s.len;
}
fn hasBracket(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len) : (i += 1) switch (s[i]) {
        '\\' => i += 1,
        '[', ']' => return true,
        else => {},
    };
    return false;
}

const Class = enum { space, punct, word };
fn classAt(s: []const u8, i: usize) Class {
    if (i >= s.len) return .space;
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return .word;
    if (i + n > s.len) return .word;
    return classOf(std.unicode.utf8Decode(s[i..][0..n]) catch return .word);
}
fn classBefore(s: []const u8, i: usize) Class {
    if (i == 0) return .space;
    var b = i - 1;
    while (b > 0 and i - b < 4 and s[b] & 0xc0 == 0x80) b -= 1;
    return if (b + (std.unicode.utf8ByteSequenceLength(s[b]) catch return .word) == i) classAt(s, b) else .word;
}
fn classOf(cp: u21) Class {
    return switch (cp) {
        0...' ', 0xa0, 0x1680, 0x2000...0x200a, 0x202f, 0x205f, 0x3000 => .space,
        '0'...'9', 'A'...'Z', 'a'...'z' => .word,
        0x21...0x2f, 0x3a...0x40, 0x5b...0x60, 0x7b...0x7e => .punct,
        0xa1...0xa9, 0xab, 0xac, 0xae...0xb1, 0xb4, 0xb6...0xb8, 0xbb, 0xbf, 0xd7, 0xf7 => .punct,
        0x2010...0x2027, 0x2030...0x205e, 0x20a0...0x20bf, 0x2190...0x2bff, 0x3001...0x3003, 0x3008...0x3011 => .punct,
        else => .word,
    };
}

/// `(to "title")` after the text of a link.
fn inlineLink(s: []const u8, at: usize) ?struct { text: []const u8, end: usize } {
    var i = skipWhite(s, at + 1);
    if (i < s.len and s[i] == ')') return .{ .text = "", .end = i + 1 };
    const to = destination(s, i) orelse return null;
    i = skipWhite(s, to.end);
    if (i > to.end and i < s.len) if (titleEnd(s, i)) |e| {
        i = skipWhite(s, e);
    };
    return if (i < s.len and s[i] == ')') .{ .text = to.text, .end = i + 1 } else null;
}
fn skipWhite(s: []const u8, from: usize) usize {
    return std.mem.findNonePos(u8, s, from, " \t\n") orelse s.len;
}

/// `<https://x.y>` or `<a@b.c>`.
fn addressIn(s: []const u8, at: usize) ?usize {
    const e = std.mem.findAnyPos(u8, s, at + 1, " \t\n<>") orelse return null;
    if (s[e] != '>') return null;
    const x = s[at + 1 .. e];
    const colon = std.mem.findScalar(u8, x, ':') orelse {
        const q = std.mem.findScalar(u8, x, '@') orelse return null;
        if (q == 0 or q + 1 == x.len or std.mem.findScalar(u8, x, '\\') != null or std.mem.findScalar(u8, x, '"') != null) return null;
        return e + 1;
    };
    if (colon < 2 or colon > 32 or !std.ascii.isAlphabetic(x[0])) return null;
    for (x[0..colon]) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "+.-", c) == null) return null;
    return e + 1;
}

/// The end of an address that is only written down.
fn webEnd(s: []const u8, at: usize) ?usize {
    if (at > 0 and std.mem.findScalar(u8, " \t\n*_~=([{\"'", s[at - 1]) == null) return null;
    const head: usize = for ([_][]const u8{ "https://", "http://", "www." }) |p| {
        if (std.mem.startsWith(u8, s[at..], p)) break p.len;
    } else return null;
    var end = std.mem.findAnyPos(u8, s, at, " \t\n<") orelse s.len;
    if (end <= at + head or !std.ascii.isAlphanumeric(s[at + head]) and s[at + head] < 0x80 and s[at + head] != '[') return null;
    // Marks at the end belong to the sentence around it.
    while (end > at + head) {
        const c = s[end - 1];
        if (std.mem.findScalar(u8, "?!.,:*_~'\"`]", c) != null) {
            end -= 1;
        } else if (c == ')' and std.mem.countScalar(u8, s[at..end], ')') > std.mem.countScalar(u8, s[at..end], '(')) {
            end -= 1;
        } else if (c == ';') {
            const b = std.mem.findScalarLast(u8, s[at..end], '&') orelse break;
            const name = s[at + b + 1 .. end - 1];
            end = if (name.len > 0 and for (name) |x| {
                if (!std.ascii.isAlphanumeric(x)) break false;
            } else true) at + b else break;
        } else break;
    }
    return end;
}

test "quotes, lists and names of links" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const b = try read(al,
        \\1. one
        \\   - inner
        \\
        \\     more
        \\2. two
        \\
        \\   ```zig
        \\   const x = 1;
        \\   ```
        \\> [!WARNING]
        \\> Careful\
        \\with *a **b** c* ==d== [r] and[^1]
        \\
        \\[r]: https://a.b "t"
        \\[^1]: The note.
    );
    const Want = struct { @FieldType(Block, "kind"), u8, u8, []const u8, []const u8 };
    const want = [_]Want{
        .{ .text, 1, 0, "1.", "one" },
        .{ .text, 2, 0, "•", "inner" },
        .{ .text, 2, 0, "", "more" },
        .{ .text, 1, 0, "2.", "two" },
        .{ .code, 1, 0, "", "" },
        .{ .text, 0, 1, "", "Warning" },
        .{ .text, 0, 1, "", "Careful\nwith a b c d r and1" },
        .{ .rule, 0, 0, "", "" },
        .{ .text, 1, 0, "1.", "The note." },
    };
    try t.expectEqual(want.len, b.len);
    for (want, b) |w, x| {
        try t.expectEqual(w[0], x.kind);
        try t.expectEqual(w[1], x.indent);
        try t.expectEqual(w[2], x.quote);
        try t.expectEqualStrings(w[3], x.marker);
        try t.expectEqualStrings(w[4], try pages.plain(al, x.spans));
    }
    try t.expectEqualStrings("const x = 1;", b[4].text);
    try t.expectEqual(pages.Alert.warning, b[6].alert);
    try t.expect(b[5].joined == 0 and b[6].joined == 1);
    const s = b[6].spans;
    try t.expect(s[2].mark.bold and s[2].mark.italic and s[5].mark.marked);
    try t.expectEqualStrings("https://a.b", s[7].href);
    try t.expectEqualStrings("#note-1", s[9].href);
}

test "Markdown survives anything" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var prng: std.Random.DefaultPrng = .init(5);
    for (0..3000) |_| {
        var buf: [90]u8 = undefined;
        for (&buf) |*c| c.* = "*_~=`[]()!<>#-+1. \n\n\t\\&;:|a^x\"h/\xc3\xa9$'"[prng.random().uintLessThan(usize, 36)];
        _ = try read(arena.allocator(), buf[0..prng.random().uintAtMost(usize, 90)]);
        _ = arena.reset(.retain_capacity);
    }
    for ([_][]const u8{ "*a **a ", "[a](", "> ", "- ", "![[", "`a``b", "<a ", "[a]: b\n" }) |x| {
        var s: std.ArrayList(u8) = .empty;
        for (0..5000) |_| try s.appendSlice(arena.allocator(), x);
        _ = try read(arena.allocator(), s.items);
        _ = arena.reset(.retain_capacity);
    }
}
