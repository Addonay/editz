//! HTML as a page of blocks.
const std = @import("std");
const Allocator = std.mem.Allocator;
const pictures = @import("pictures.zig");
const shows = @import("markdown.zig").shows;
const unescape = @import("markdown.zig").unescape;

const Align = @import("blocks.zig").Align;
const Block = @import("blocks.zig").Block;
const Look = @import("blocks.zig").Look;
const Blocks = @import("blocks.zig").Blocks;
const Mark = @import("blocks.zig").Mark;
const Span = @import("blocks.zig").Span;
const Spans = @import("blocks.zig").Spans;
const TableRow = @import("blocks.zig").TableRow;
const plain = @import("blocks.zig").plain;
const lay = @import("cells.zig").lay;

fn eq(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}
pub fn nameOf(tag: []const u8) []const u8 {
    const t = std.mem.trimStart(u8, tag, "/");
    return t[0 .. std.mem.findAny(u8, t, " \t\r\n/>") orelse t.len];
}
pub fn attrOf(tag: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.ascii.findIgnoreCasePos(tag, i, name)) |at| {
        i = at + name.len;
        if (at == 0 or !std.ascii.isWhitespace(tag[at - 1])) continue;
        const eqs = std.mem.findNonePos(u8, tag, i, " \n\t") orelse return null;
        if (tag[eqs] != '=') continue;
        const from = std.mem.findNonePos(u8, tag, eqs + 1, " \n\t") orelse return null;
        if (tag[from] == '"' or tag[from] == '\'') {
            const end = std.mem.findScalarPos(u8, tag, from + 1, tag[from]) orelse return null;
            return tag[from + 1 .. end];
        }
        return tag[from .. std.mem.findAnyPos(u8, tag, from, " \n\t/") orelse tag.len];
    }
    return null;
}
pub fn widthOf(tag: []const u8) f32 {
    const w = attrOf(tag, "width") orelse return 0;
    if (std.mem.endsWith(u8, w, "%")) return 0;
    const digits = w[0 .. std.mem.findNone(u8, w, "0123456789.") orelse w.len];
    const n = std.fmt.parseFloat(f32, digits) catch return 0;
    return std.math.clamp(n, 0, 10_000);
}

/// The character an entity stands for, and its length.
pub fn entity(s: []const u8) ?struct { u21, usize } {
    const end = std.mem.findScalar(u8, s[0..@min(s.len, 12)], ';') orelse return null;
    const n = s[1..end];
    if (n.len > 1 and n[0] == '#') {
        const cp = if (n[1] == 'x' or n[1] == 'X') std.fmt.parseInt(u21, n[2..], 16) catch return null else std.fmt.parseInt(u21, n[1..], 10) catch return null;
        return .{ if (!std.unicode.utf8ValidCodepoint(cp) or cp == 0) 0xfffd else if (cp < ' ') ' ' else cp, end + 1 };
    }
    const known = [_]struct { []const u8, u21 }{
        .{ "amp", '&' }, .{ "lt", '<' }, .{ "gt", '>' }, .{ "quot", '"' }, .{ "apos", '\'' }, .{ "nbsp", ' ' },
        .{ "times", '×' },
        .{ "hellip", '…' },
        .{ "mdash", '—' },
        .{ "ndash", '–' },
        .{ "middot", '·' },
        .{ "bull", '•' },
        .{ "rarr", '→' },
        .{ "larr", '←' },
        .{ "plusmn", '±' },
        .{ "copy", '©' },
        .{ "reg", '®' },
        .{ "trade", '™' },
        .{ "deg", '°' },
        .{ "le", '≤' },
        .{ "ge", '≥' },
        .{ "ne", '≠' },
        .{ "infin", '∞' },
        .{ "check", '✓' },
        .{ "lsquo", '‘' },
        .{ "rsquo", '’' },
        .{ "ldquo", '“' },
        .{ "rdquo", '”' },
        .{ "laquo", '«' },
        .{ "raquo", '»' },
    };
    for (known) |k| if (std.mem.eql(u8, k[0], n)) return .{ k[1], end + 1 };
    // The letters and signs of western Europe have their names in order.
    const latin = "nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml";
    var it = std.mem.splitScalar(u8, latin, ' ');
    var cp: u21 = 0xa0;
    while (it.next()) |x| : (cp += 1) if (std.mem.eql(u8, x, n)) return .{ cp, end + 1 };
    return null;
}

const Reader = struct {
    al: Allocator,
    out: Blocks = .empty,
    spans: Spans = .empty,
    word: std.ArrayList(u8) = .empty,
    bold: u16 = 0,
    italic: u16 = 0,
    code: u16 = 0,
    strike: u16 = 0,
    center: u16 = 0,
    in_p: bool = false,
    p_middle: bool = false,
    boxes: std.ArrayList(bool) = .empty,
    quote: u8 = 0,
    pre: u16 = 0,
    pre_text: std.ArrayList(u8) = .empty,
    heading: u8 = 0,
    /// The heading or paragraph itself is in the middle.
    side: bool = false,
    href: []const u8 = "",
    /// A number to go on from for each list, or null for dots.
    lists: std.ArrayList(?usize) = .empty,
    marker: []const u8 = "",
    // The table being read.
    table: u16 = 0,
    rows: std.ArrayList(TableRow) = .empty,
    cells: std.ArrayList([]const Span) = .empty,
    in_cell: bool = false,
    heads: usize = 0,
    datas: usize = 0,
    lead: usize = 0,
    in_head: bool = false,
    small: u16 = 0,
    marked: u16 = 0,
    raised: u16 = 0,
    lowered: u16 = 0,
    /// Rows that a cell above still covers, for each column.
    covered: [64]u16 = @splat(0),
    /// Columns that the open cell covers besides its own.
    wider: usize = 0,
    any_cell: bool = false,
    how: Look = .{},
    /// What stands in for the next picture, on this background.
    instead: []const u8 = "",
    /// Nothing has ended since the last picture.
    row: bool = false,

    fn mark(r: *const Reader) Mark {
        return .{ .bold = r.bold > 0, .italic = r.italic > 0, .code = r.code > 0, .strike = r.strike > 0, .small = r.small > 0, .marked = r.marked > 0, .raised = r.raised > 0, .lowered = r.lowered > 0 };
    }
    fn endRun(r: *Reader) !void {
        if (r.word.items.len == 0) return;
        try r.spans.append(r.al, .{ .text = try r.word.toOwnedSlice(r.al), .mark = r.mark(), .href = r.href });
    }
    fn blank(r: *const Reader) bool {
        for (r.spans.items) |s| if (std.mem.trim(u8, s.text, " \n").len > 0) return false;
        return true;
    }
    /// End the paragraph.
    fn end(r: *Reader) !void {
        r.row = false;
        try r.endRun();
        if (r.in_cell) {
            // Lines in a cell stay together.
            if (r.spans.items.len > 0) try r.spans.append(r.al, .{ .text = " " });
            return;
        }
        if (r.blank()) {
            r.spans.clearRetainingCapacity();
            return;
        }
        try r.out.append(r.al, .{
            .kind = if (r.heading > 0) .heading else .text,
            .level = r.heading,
            .indent = @intCast(@min(r.lists.items.len, 8)),
            .marker = r.marker,
            .tight = r.marker.len > 0 and r.out.items.len > 0 and r.out.items[r.out.items.len - 1].marker.len > 0,
            .quote = r.quote,
            .center = r.center > 0 or r.side,
            .spans = try r.spans.toOwnedSlice(r.al),
        });
        r.marker = "";
        r.side = false;
    }
    fn endCell(r: *Reader) !void {
        if (!r.in_cell) return;
        try r.endRun();
        while (r.spans.items.len > 0 and std.mem.trim(u8, r.spans.items[r.spans.items.len - 1].text, " \n").len == 0) r.spans.items.len -= 1;
        try r.cells.append(r.al, try r.spans.toOwnedSlice(r.al));
        try r.cells.appendNTimes(r.al, &.{}, r.wider);
        r.wider = 0;
        r.in_cell = false;
    }
    /// Leave places empty that a cell of a row above covers.
    fn skipCovered(r: *Reader) !void {
        while (r.cells.items.len < r.covered.len and r.covered[r.cells.items.len] > 0) {
            r.covered[r.cells.items.len] -= 1;
            try r.cells.append(r.al, &.{});
        }
    }
    fn beginCell(r: *Reader, tag: []const u8, head: bool) !void {
        try r.skipCovered();
        const at = r.cells.items.len;
        r.in_cell = true;
        if (head) r.heads += 1 else {
            if (r.datas == 0) r.lead = at;
            r.datas += 1;
        }
        r.wider = countOf(tag, "colspan") - 1;
        const rows = countOf(tag, "rowspan") - 1;
        if (rows > 0) for (at..@min(at + r.wider + 1, r.covered.len)) |c| {
            r.covered[c] = rows;
        };
    }
    fn countOf(tag: []const u8, name: []const u8) u16 {
        const s = attrOf(tag, name) orelse return 1;
        return std.math.clamp(std.fmt.parseInt(u16, std.mem.trim(u8, s, " "), 10) catch 1, 1, 200);
    }
    fn endRow(r: *Reader) !void {
        try r.endCell();
        if (r.heads + r.datas == 0) return;
        try r.skipCovered();
        const head = r.datas == 0;
        const sub = !head and r.in_head;
        try r.rows.append(r.al, .{ .cells = try r.cells.toOwnedSlice(r.al), .head = head, .sub = sub, .lead = if (head or sub or r.heads == 0) 0 else r.lead });
        r.heads = 0;
        r.datas = 0;
        r.lead = 0;
    }
    fn endTable(r: *Reader) !void {
        try r.endRow();
        if (r.rows.items.len == 0) return;
        var n: usize = 0;
        for (r.rows.items) |x| n = @max(n, x.cells.len);
        const aligns = try r.al.alloc(Align, n);
        // Columns of numbers line up on the right.
        for (aligns, 0..) |*q, c| {
            var numbers: usize = 0;
            var other = false;
            for (r.rows.items) |x| if (!x.head and !x.sub and c < x.cells.len) {
                const s = plain(r.al, x.cells[c]) catch "";
                if (s.len == 0 or eq(s, "nan") or eq(s, "none")) continue;
                if (isNumber(s)) numbers += 1 else other = true;
            };
            q.* = if (numbers > 0 and !other) .right else .left;
        }
        for (r.rows.items) |*x| if (x.cells.len < n) {
            const more = try r.al.alloc([]const Span, n);
            @memset(more, &.{});
            @memcpy(more[0..x.cells.len], x.cells);
            x.cells = more;
        };
        try r.out.append(r.al, .{ .kind = .table, .rows = try r.rows.toOwnedSlice(r.al), .aligns = aligns, .center = r.center > 0 });
    }

    fn put(r: *Reader, s: []const u8) !void {
        if (r.table > 0 and !r.in_cell) return;
        var i: usize = 0;
        while (i < s.len) {
            if (s[i] == '&') if (entity(s[i..])) |e| {
                var tmp: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(e[0], &tmp) catch 0;
                try (if (r.pre > 0 and !r.in_cell) &r.pre_text else &r.word).appendSlice(r.al, tmp[0..n]);
                i += e[1];
                continue;
            };
            if (r.pre > 0 and !r.in_cell) {
                try r.pre_text.append(r.al, s[i]);
            } else if (std.ascii.isWhitespace(s[i])) {
                const last: u8 = if (r.word.items.len > 0) r.word.items[r.word.items.len - 1] else if (r.spans.items.len > 0) blk: {
                    const t = r.spans.items[r.spans.items.len - 1].text;
                    break :blk t[t.len - 1];
                } else ' ';
                if (last != ' ' and last != '\n') try r.word.append(r.al, ' ');
            } else try r.word.append(r.al, s[i]);
            i += 1;
        }
    }

    fn tagged(r: *Reader, tag: []const u8) !void {
        const name = nameOf(tag);
        const on = tag[0] != '/';
        const count: ?*u16 = if (eq(name, "b") or eq(name, "strong") or eq(name, "summary") or eq(name, "dt")) &r.bold else if (eq(name, "i") or eq(name, "em") or eq(name, "cite")) &r.italic else if (eq(name, "code") or eq(name, "kbd") or eq(name, "samp") or eq(name, "tt")) &r.code else if (eq(name, "small")) &r.small else if (eq(name, "s") or eq(name, "del") or eq(name, "strike")) &r.strike else if (eq(name, "mark")) &r.marked else if (eq(name, "sup")) &r.raised else if (eq(name, "sub")) &r.lowered else null;
        if (count) |c| {
            try r.endRun();
            c.* = if (on) c.* + 1 else c.* -| 1;
            if (eq(name, "summary") or eq(name, "dt")) try r.end();
            return;
        }
        if (eq(name, "a")) {
            try r.endRun();
            r.href = if (on) try unescape(r.al, attrOf(tag, "href") orelse "") else "";
        } else if (eq(name, "br")) {
            if (r.pre > 0) try r.pre_text.append(r.al, '\n') else if (r.in_cell) try r.word.append(r.al, ' ') else {
                r.row = false;
                try r.word.append(r.al, '\n');
            }
        } else if (eq(name, "source")) {
            r.instead = sourceOf(tag, r.how.dark) orelse r.instead;
        } else if (eq(name, "picture")) {
            r.instead = "";
            // Pictures that follow each other stay beside each other.
            if (!r.row) try r.end();
        } else if (eq(name, "img")) {
            const src = if (r.instead.len > 0) r.instead else attrOf(tag, "src") orelse "";
            r.instead = "";
            const alt = attrOf(tag, "alt") orelse "";
            const data = std.mem.startsWith(u8, src, "data:image/");
            if (!r.in_cell and (data or shows(src, r.how.web))) {
                const row = r.row;
                const before = r.out.items.len;
                try r.end();
                try r.out.append(r.al, .{ .kind = .image, .text = src, .lang = alt, .width = widthOf(tag), .center = r.center > 0 or r.side, .href = r.href, .beside = row and before == r.out.items.len });
                r.row = true;
            } else {
                try r.endRun();
                const s = if (alt.len > 0) alt else if (data) "picture" else std.fs.path.basename(src);
                if (s.len > 0) try r.spans.append(r.al, .{ .text = s, .mark = .{ .code = true }, .href = if (r.href.len > 0) r.href else if (data) "" else src });
                try r.word.append(r.al, ' ');
            }
        } else if (eq(name, "table")) {
            if (on) {
                try r.end();
                r.table += 1;
            } else if (r.table > 0) {
                r.table -= 1;
                if (r.table == 0) {
                    try r.endTable();
                    r.covered = @splat(0);
                    r.in_head = false;
                }
            }
        } else if (eq(name, "thead") and r.table == 1) {
            try r.endRow();
            r.in_head = on;
        } else if (eq(name, "tr") and r.table == 1) {
            try r.endRow();
        } else if ((eq(name, "td") or eq(name, "th")) and r.table == 1) {
            try r.endCell();
            if (on) try r.beginCell(tag, eq(name, "th"));
        } else if (name.len == 2 and (name[0] == 'h' or name[0] == 'H') and name[1] >= '1' and name[1] <= '6') {
            try r.end();
            r.heading = if (on) name[1] - '0' else 0;
            if (on) r.side = if (attrOf(tag, "align")) |x| eq(x, "center") else false;
        } else if (eq(name, "hr")) {
            try r.end();
            if (!r.in_cell) try r.out.append(r.al, .{ .kind = .rule });
        } else if (eq(name, "ul") or eq(name, "ol")) {
            try r.end();
            if (on) try r.lists.append(r.al, if (eq(name, "ol")) std.fmt.parseInt(usize, attrOf(tag, "start") orelse "1", 10) catch 1 else null) else _ = r.lists.pop();
        } else if (eq(name, "li")) {
            try r.end();
            if (on) {
                r.marker = "•";
                if (r.lists.items.len == 0) try r.lists.append(r.al, null);
                if (r.lists.items[r.lists.items.len - 1]) |*n| {
                    r.marker = try std.fmt.allocPrint(r.al, "{d}.", .{n.*});
                    n.* +|= 1;
                }
            }
        } else if (eq(name, "blockquote")) {
            try r.end();
            r.quote = if (on) r.quote +| 1 else r.quote -| 1;
        } else if (eq(name, "pre") and !r.in_cell) {
            try r.end();
            if (on) r.pre += 1 else if (r.pre > 0) {
                r.pre -= 1;
                const s = std.mem.trim(u8, r.pre_text.items, "\n");
                if (s.len > 0) try r.out.append(r.al, .{ .kind = .code, .text = try r.al.dupe(u8, s) });
                r.pre_text.clearRetainingCapacity();
            }
        } else if (eq(name, "center")) {
            try r.end();
            r.center = if (on) r.center + 1 else r.center -| 1;
        } else if (eq(name, "p") or eq(name, "div") or eq(name, "section") or eq(name, "article") or eq(name, "header") or eq(name, "footer") or eq(name, "main") or eq(name, "nav") or eq(name, "details") or eq(name, "figure") or eq(name, "figcaption") or eq(name, "dd") or eq(name, "body") or eq(name, "form") or eq(name, "aside")) {
            try r.end();
            // Which of the open boxes put their content in the middle.
            const middle = if (attrOf(tag, "align")) |x| eq(x, "center") else false;
            if (eq(name, "p")) {
                if (r.in_p and r.p_middle) r.center -|= 1;
                r.in_p = on;
                r.p_middle = on and middle;
                if (r.p_middle) r.center += 1;
            } else if (eq(name, "div")) {
                if (on) {
                    try r.boxes.append(r.al, middle);
                    r.center += @intFromBool(middle);
                } else if (r.boxes.pop()) |m| r.center -|= @intFromBool(m);
            }
        }
    }
};

/// What a browser would show of some HTML, without styles and scripts.
pub fn html(al: Allocator, src: []const u8) Allocator.Error![]const Block {
    return htmlWith(al, src, .{});
}
/// The picture that a `<source>` names for this background.
pub fn sourceOf(tag: []const u8, dark: bool) ?[]const u8 {
    const for_dark = pictures.schemeOf(attrOf(tag, "media") orelse return null) orelse return null;
    const set = std.mem.trim(u8, attrOf(tag, "srcset") orelse return null, " \n");
    const first = set[0 .. std.mem.findAny(u8, set, " ,\n") orelse set.len];
    return if (for_dark == dark and !std.mem.startsWith(u8, first, "data:")) first else null;
}

pub fn htmlWith(al: Allocator, src: []const u8, how: Look) Allocator.Error![]const Block {
    var r: Reader = .{ .al = al, .how = how };
    var i: usize = 0;
    while (i < src.len) {
        const open = std.mem.findScalarPos(u8, src, i, '<') orelse src.len;
        try r.put(src[i..open]);
        if (open == src.len) break;
        if (std.mem.startsWith(u8, src[open..], "<!--")) {
            i = if (std.mem.findPos(u8, src, open, "-->")) |e| e + 3 else src.len;
            continue;
        }
        const next = if (open + 1 < src.len) src[open + 1] else ' ';
        if (!std.ascii.isAlphabetic(next) and next != '/' and next != '!' and next != '?') {
            try r.put("<");
            i = open + 1;
            continue;
        }
        const close = tagEnd(src, open);
        const tag = src[open + 1 .. close];
        i = @min(close + 1, src.len);
        const name = nameOf(tag);
        if (tag.len == 0 or tag[0] == '!' or tag[0] == '?') continue;
        const mute = for ([_][]const u8{ "script", "style", "head", "title", "template", "svg", "noscript" }) |x| {
            if (eq(name, x)) break true;
        } else false;
        if (mute and tag[0] != '/' and tag[tag.len - 1] != '/') {
            var at = i;
            i = src.len;
            while (std.mem.findPos(u8, src, at, "</")) |e| {
                at = e + 2;
                if (std.ascii.startsWithIgnoreCase(src[at..], name)) {
                    i = if (std.mem.findScalarPos(u8, src, at, '>')) |q| q + 1 else src.len;
                    break;
                }
            }
            continue;
        }
        try r.tagged(tag);
    }
    try r.endTable();
    r.in_cell = false;
    try r.end();
    return r.out.items;
}

/// Where a tag ends; a `>` in quotes does not count.
fn tagEnd(s: []const u8, from: usize) usize {
    var quote: u8 = 0;
    for (s[from..], from..) |c, i| {
        if (quote != 0) {
            if (c == quote) quote = 0;
        } else if (c == '"' or c == '\'') quote = c else if (c == '>') return i;
    }
    return std.mem.findScalarPos(u8, s, from, '>') orelse s.len;
}
fn isNumber(s: []const u8) bool {
    var digits = false;
    for (s) |c| {
        if (std.ascii.isDigit(c)) digits = true else if (std.mem.findScalar(u8, "+-.,eE% ", c) == null) return false;
    }
    return digits;
}

test "HTML blocks" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const b = try html(al,
        \\<style>.x > y {color: red}</style><div><!-- no --><p>Hello&nbsp;<b>big</b> &lt;world&gt;</p>
        \\<table border="1"><thead><tr><th></th><th>name</th><th>n</th></tr></thead>
        \\<tbody><tr><th>0</th><td>Ann</td><td>1.5</td></tr><tr><th>1</th><td>Bo</td><td>NaN</td></tr></tbody></table>
        \\<ol><li>a</li><li>b</ol><pre>x
        \\  y</pre><script>if (a < b) {}</script></div>
    );
    try t.expectEqual(5, b.len);
    try t.expectEqualStrings("Hello big <world>", try plain(al, b[0].spans));
    try t.expectEqual(3, b[1].rows.len);
    try t.expect(b[1].rows[0].head and !b[1].rows[1].head);
    try t.expectEqual(Align.right, b[1].aligns[2]);
    try t.expectEqual(Align.left, b[1].aligns[1]);
    try t.expectEqualStrings("2.", b[3].marker);
    try t.expectEqualStrings("x\n  y", b[4].text);
    const rows = try lay(al, b, 60);
    try t.expect(rows.len > 8);
}

test "tables of data frames" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    // Types under the names, and the size next to the table.
    const p = try html(al,
        \\<div><small>shape: (1, 2)</small><table border="1" class="dataframe"><thead><tr><th>id</th><th>name</th></tr><tr><td>i64</td><td>str</td></tr></thead><tbody><tr><td>7</td><td>&quot;x&quot;</td></tr></tbody></table></div>
    );
    try t.expectEqual(2, p.len);
    try t.expect(p[1].rows[0].head and p[1].rows[1].sub and !p[1].rows[2].sub);
    try t.expectEqual(Align.right, p[1].aligns[0]);
    var rows = try lay(al, p, 80);
    try t.expectEqual(4, rows.len);
    try t.expect(rows[1].first and rows[3].last);
    // Cells that cover others.
    const g = try html(al,
        \\<table><thead><tr><th></th><th></th><th colspan="2">v</th></tr></thead><tbody>
        \\<tr><th rowspan="2" valign="top">a</th><th>x</th><td>1</td><td>2</td></tr><tr><th>y</th><td>3</td><td>4</td></tr>
        \\<tr><th>b</th><th>z</th><td>5</td><td>6</td></tr></tbody></table><p>3 rows × 2 columns</p>
    );
    const m = g[0].rows;
    try t.expectEqual(4, m[0].cells.len);
    try t.expectEqual(2, m[1].lead);
    try t.expectEqualStrings("", try plain(al, m[2].cells[0]));
    try t.expectEqualStrings("y", try plain(al, m[2].cells[1]));
    try t.expectEqual(2, m[2].lead);
    try t.expectEqualStrings("b", try plain(al, m[3].cells[0]));
    rows = try lay(al, g, 80);
    try t.expectEqual(5, rows.len);
    // A long column takes the room there is.
    const w = try html(al, "<table><tr><th>" ++ "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" ++ "</th></tr></table>");
    try t.expectEqual(90, (try lay(al, w, 120))[0].widths[0]);
    try t.expectEqual(57, (try lay(al, w, 60))[0].widths[0]);
}
