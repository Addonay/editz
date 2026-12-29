//! Markdown and HTML as a page: read into blocks, then laid out with real
//! fonts for the preview, or in rows of cells for notebooks.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const canvas = @import("canvas.zig");
const files = @import("files.zig");
const gui = @import("gui.zig");
const notebook = @import("notebook.zig");
const pictures = @import("pictures.zig");
const syntax = @import("syntax.zig");
const term = @import("term.zig");
const ui = @import("ui.zig");
const window = @import("window.zig");
const App = ui.App;
const Box = ui.Box;
const Color = canvas.Color;
const Doc = @import("doc.zig").Doc;
const Rect = canvas.Rect;
const key = term.key;

pub const Mark = struct { bold: bool = false, italic: bool = false, code: bool = false, strike: bool = false, small: bool = false };
pub const Span = struct { text: []const u8, mark: Mark = .{}, href: []const u8 = "" };
pub const Align = gui.Align;
pub const TableRow = struct {
    cells: []const []const Span,
    head: bool = false,
    /// Under the names of the columns, like their types.
    sub: bool = false,
    /// How many cells at the start name the row.
    lead: usize = 0,
};

pub const Block = struct {
    kind: enum { text, heading, code, rule, table, image } = .text,
    level: u8 = 0,
    /// Depth of lists and of quotes.
    indent: u8 = 0,
    quote: u8 = 0,
    marker: []const u8 = "",
    center: bool = false,
    /// Belongs to the block before, without a gap.
    tight: bool = false,
    spans: []const Span = &.{},
    /// Code, or where a picture is.
    text: []const u8 = "",
    lang: []const u8 = "",
    rows: []const TableRow = &.{},
    aligns: []const Align = &.{},
    width: f32 = 0,
};
const Blocks = std.ArrayList(Block);
const Spans = std.ArrayList(Span);

// ---- Markdown --------------------------------------------------------------

fn trimmed(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r");
}

/// The marker at the start of a list item, and what follows it.
fn itemOf(t: []const u8) ?struct { []const u8, []const u8 } {
    if (t.len >= 1 and std.mem.findScalar(u8, "-*+", t[0]) != null and (t.len == 1 or t[1] == ' ' or t[1] == '\t')) return .{ "•", if (t.len > 2) t[2..] else "" };
    var n: usize = 0;
    while (n < t.len and n < 9 and std.ascii.isDigit(t[n])) n += 1;
    if (n > 0 and n + 1 < t.len and (t[n] == '.' or t[n] == ')') and t[n + 1] == ' ') return .{ t[0 .. n + 1], t[n + 2 ..] };
    return null;
}

fn isRule(t: []const u8) bool {
    if (t.len < 3 or std.mem.findScalar(u8, "-*_", t[0]) == null) return false;
    var n: usize = 0;
    for (t) |c| if (c == t[0]) {
        n += 1;
    } else if (c != ' ') return false;
    return n >= 3;
}

/// `| --- | :---: |`
fn isDivider(t: []const u8) bool {
    if (std.mem.findScalar(u8, t, '-') == null or std.mem.findScalar(u8, t, '|') == null) return false;
    return std.mem.findNone(u8, t, "|-: \t") == null;
}

fn columns(al: Allocator, line: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var t = trimmed(line);
    if (t.len > 0 and t[0] == '|') t = t[1..];
    if (t.len > 0 and t[t.len - 1] == '|' and (t.len < 2 or t[t.len - 2] != '\\')) t = t[0 .. t.len - 1];
    var from: usize = 0;
    var code = false;
    for (t, 0..) |c, i| {
        if (c == '`') code = !code;
        if (c == '|' and !code and (i == 0 or t[i - 1] != '\\')) {
            try out.append(al, trimmed(t[from..i]));
            from = i + 1;
        }
    }
    try out.append(al, trimmed(t[from..]));
    return out.items;
}

pub fn markdown(al: Allocator, src: []const u8) Allocator.Error![]const Block {
    var out: Blocks = .empty;
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |l| try lines.append(al, std.mem.trimEnd(u8, l, "\r"));
    // The paragraph being collected, and how it will be shown.
    var para: std.ArrayList(u8) = .empty;
    var shape: Block = .{};
    var gap = true;
    var i: usize = 0;
    const flush = struct {
        fn flush(a: Allocator, o: *Blocks, p: *std.ArrayList(u8), b: *Block) !void {
            defer b.* = .{ .indent = b.indent };
            if (p.items.len == 0) return;
            try inlineInto(a, o, b.*, try p.toOwnedSlice(a));
        }
    }.flush;
    // Settings at the top of a page are not part of it.
    if (lines.items.len > 2 and std.mem.eql(u8, trimmed(lines.items[0]), "---")) for (lines.items[1..], 1..) |l, n| {
        if (std.mem.eql(u8, trimmed(l), "---")) {
            i = n + 1;
            break;
        }
        if (n > 60 or std.mem.findScalar(u8, l, ':') == null and trimmed(l).len > 0 and l[0] != ' ' and l[0] != '-') break;
    };
    while (i < lines.items.len) : (i += 1) {
        var l = lines.items[i];
        var t = trimmed(l);
        var quote: u8 = 0;
        while (t.len > 0 and t[0] == '>') {
            quote += 1;
            t = trimmed(t[1..]);
            l = t;
        }
        if (quote != shape.quote and (quote > 0 or t.len == 0)) try flush(al, &out, &para, &shape);
        if (t.len == 0) {
            try flush(al, &out, &para, &shape);
            gap = true;
            continue;
        }
        const pad = std.mem.findNone(u8, l, " \t") orelse 0;
        if (std.mem.startsWith(u8, t, "```") or std.mem.startsWith(u8, t, "~~~")) {
            try flush(al, &out, &para, &shape);
            const fence = t[0..3];
            const lang = trimmed(std.mem.trimStart(u8, t, fence[0..1]));
            var code: std.ArrayList(u8) = .empty;
            i += 1;
            while (i < lines.items.len and !std.mem.startsWith(u8, trimmed(lines.items[i]), fence)) : (i += 1) {
                const c = lines.items[i];
                const own = std.mem.findNone(u8, c, " \t") orelse c.len;
                if (code.items.len > 0) try code.append(al, '\n');
                try code.appendSlice(al, c[@min(own, pad)..]);
            }
            try out.append(al, .{ .kind = .code, .text = code.items, .lang = lang[0 .. std.mem.findAny(u8, lang, " ,{") orelse lang.len], .indent = if (pad >= 2) shape.indent else 0, .quote = quote });
            gap = false;
            continue;
        }
        if (t[0] == '#') {
            const n = std.mem.findNone(u8, t, "#") orelse t.len;
            if (n <= 6 and n < t.len and t[n] == ' ') {
                try flush(al, &out, &para, &shape);
                shape.indent = 0;
                try inlineInto(al, &out, .{ .kind = .heading, .level = @intCast(n), .quote = quote }, trimmed(std.mem.trimEnd(u8, t[n..], "# ")));
                continue;
            }
        }
        if (para.items.len > 0 and shape.marker.len == 0 and quote == 0 and (std.mem.findNone(u8, t, "=") == null or (t.len >= 2 and std.mem.findNone(u8, t, "-") == null))) {
            // The line under a heading.
            shape = .{ .kind = .heading, .level = if (t[0] == '=') 1 else 2 };
            try flush(al, &out, &para, &shape);
            continue;
        }
        if (isRule(t)) {
            try flush(al, &out, &para, &shape);
            shape.indent = 0;
            try out.append(al, .{ .kind = .rule });
            continue;
        }
        if (std.mem.findScalar(u8, t, '|') != null and i + 1 < lines.items.len and isDivider(trimmed(std.mem.trimStart(u8, trimmed(lines.items[i + 1]), ">")))) {
            try flush(al, &out, &para, &shape);
            const marks = try columns(al, std.mem.trimStart(u8, trimmed(lines.items[i + 1]), "> "));
            const aligns = try al.alloc(Align, marks.len);
            for (marks, aligns) |m, *q| q.* = if (m.len == 0) .left else if (m[m.len - 1] != ':') .left else if (m[0] == ':') .center else .right;
            var rows: std.ArrayList(TableRow) = .empty;
            var head = true;
            while (i < lines.items.len) : (i += 1) {
                const r = std.mem.trimStart(u8, trimmed(lines.items[i]), "> ");
                if (r.len == 0 or std.mem.findScalar(u8, r, '|') == null) break;
                const texts = try columns(al, r);
                const cells = try al.alloc([]const Span, marks.len);
                for (cells, 0..) |*c, n| c.* = if (n < texts.len) try inlineOf(al, texts[n]) else &.{};
                try rows.append(al, .{ .cells = cells, .head = head });
                if (head) i += 1;
                head = false;
            }
            i -= 1;
            try out.append(al, .{ .kind = .table, .rows = rows.items, .aligns = aligns, .quote = quote });
            gap = false;
            continue;
        }
        if (para.items.len == 0 and t[0] == '<' and t.len > 1 and (std.ascii.isAlphabetic(t[1]) or t[1] == '/' or t[1] == '!') and !std.mem.startsWith(u8, t, "<http") and !std.mem.startsWith(u8, t, "<mailto:")) {
            // HTML goes on to the next empty line.
            var code: std.ArrayList(u8) = .empty;
            const comment = std.mem.startsWith(u8, t, "<!--");
            while (i < lines.items.len) : (i += 1) {
                const h = lines.items[i];
                if (!comment and trimmed(h).len == 0) break;
                try code.appendSlice(al, h);
                try code.append(al, '\n');
                if (comment and std.mem.find(u8, h, "-->") != null) break;
            }
            try out.appendSlice(al, try html(al, code.items));
            gap = true;
            continue;
        }
        if (itemOf(t)) |m| if (para.items.len == 0 or shape.marker.len > 0 or gap) {
            try flush(al, &out, &para, &shape);
            // Two or four spaces for each level; follow what the list does.
            var level: u8 = @intCast(@min(1 + (pad + 1) / 2, 8));
            if (out.items.len > 0) {
                const last = out.items[out.items.len - 1];
                if (last.indent > 0) level = @min(level, last.indent + 1) else level = 1;
            } else level = 1;
            shape = .{ .indent = level, .marker = m[0], .tight = !gap or (out.items.len > 0 and out.items[out.items.len - 1].marker.len > 0), .quote = quote };
            var rest = m[1];
            if (std.mem.startsWith(u8, rest, "[ ] ")) {
                shape.marker = "☐";
                rest = rest[4..];
            } else if (std.ascii.startsWithIgnoreCase(rest, "[x] ")) {
                shape.marker = "☑";
                rest = rest[4..];
            }
            try para.appendSlice(al, trimmed(rest));
            gap = false;
            continue;
        };
        if (para.items.len == 0 and pad >= 4 and gap and shape.indent == 0) {
            var code: std.ArrayList(u8) = .empty;
            while (i < lines.items.len) : (i += 1) {
                const c = lines.items[i];
                if (trimmed(c).len > 0 and !std.mem.startsWith(u8, c, "    ") and c[0] != '\t') break;
                if (code.items.len > 0) try code.append(al, '\n');
                try code.appendSlice(al, if (std.mem.startsWith(u8, c, "    ")) c[4..] else std.mem.trimStart(u8, c, "\t"));
            }
            i -= 1;
            try out.append(al, .{ .kind = .code, .text = std.mem.trimEnd(u8, code.items, "\n "), .quote = quote });
            gap = true;
            continue;
        }
        if (para.items.len > 0) {
            try para.append(al, if (std.mem.endsWith(u8, lines.items[i - 1], "  ") or std.mem.endsWith(u8, para.items, "\\")) '\n' else ' ');
        } else if (gap and pad < 2) shape.indent = 0;
        shape.quote = quote;
        gap = false;
        try para.appendSlice(al, t);
    }
    try flush(al, &out, &para, &shape);
    return out.items;
}

/// Add a paragraph; pictures in it become blocks of their own.
fn inlineInto(al: Allocator, out: *Blocks, b: Block, s: []const u8) !void {
    var r: Inline = .{ .al = al };
    try r.read(s, .{}, "");
    if (r.spans.items.len > 0 or b.marker.len > 0) {
        var x = b;
        x.spans = r.spans.items;
        try out.append(al, x);
    }
    try out.appendSlice(al, r.images.items);
}
fn inlineOf(al: Allocator, s: []const u8) ![]const Span {
    var r: Inline = .{ .al = al };
    try r.read(s, .{}, "");
    return r.spans.items;
}

fn local(src: []const u8) bool {
    return std.mem.find(u8, src, "://") == null and !std.mem.startsWith(u8, src, "data:") and !std.mem.startsWith(u8, src, "//");
}

const Inline = struct {
    al: Allocator,
    spans: Spans = .empty,
    images: Blocks = .empty,
    depth: u8 = 0,

    fn add(r: *Inline, s: []const u8, m: Mark, href: []const u8) !void {
        if (s.len == 0) return;
        try r.spans.append(r.al, .{ .text = s, .mark = m, .href = href });
    }

    fn read(r: *Inline, s: []const u8, mark0: Mark, href: []const u8) Allocator.Error!void {
        var m = mark0;
        r.depth += 1;
        defer r.depth -= 1;
        if (r.depth > 8) return r.add(s, m, href);
        var from: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const c = s[i];
            switch (c) {
                '\\' => if (i + 1 < s.len and std.ascii.isPrint(s[i + 1]) and !std.ascii.isAlphanumeric(s[i + 1]) and s[i + 1] != ' ') {
                    try r.add(s[from..i], m, href);
                    from = i + 1;
                    i += 2;
                    continue;
                },
                '`' => {
                    const n = (std.mem.findNonePos(u8, s, i, "`") orelse s.len) - i;
                    if (std.mem.findPos(u8, s, i + n, s[i .. i + n])) |end| {
                        try r.add(s[from..i], m, href);
                        var q = m;
                        q.code = true;
                        const code = s[i + n .. end];
                        try r.add(if (code.len > 2 and n > 1) std.mem.trim(u8, code, " ") else code, q, href);
                        i = end + n;
                        from = i;
                        continue;
                    }
                },
                '*', '_', '~' => {
                    const two = i + 1 < s.len and s[i + 1] == c;
                    const before = i > 0 and std.ascii.isAlphanumeric(s[i - 1]);
                    const n: usize = if (two) 2 else 1;
                    const after = i + n < s.len and s[i + n] != ' ';
                    const inside = c == '_' and before and i + n < s.len and std.ascii.isAlphanumeric(s[i + n]);
                    const on = if (c == '~') m.strike else if (two) m.bold else m.italic;
                    // A closing mark has to exist, or it is only a character.
                    const closes = on or (after and std.mem.findPos(u8, s, i + n, s[i .. i + n]) != null);
                    if (!inside and closes and (c != '~' or two)) {
                        try r.add(s[from..i], m, href);
                        if (c == '~') m.strike = !m.strike else if (two) m.bold = !m.bold else m.italic = !m.italic;
                        i += n;
                        from = i;
                        continue;
                    }
                },
                '!', '[' => {
                    const image = c == '!';
                    if (!image or (i + 1 < s.len and s[i + 1] == '[')) {
                        const start = i + 1 + @as(usize, @intFromBool(image));
                        if (matching(s, start)) |mid| {
                            var end = mid + 1;
                            var to: []const u8 = "";
                            if (end < s.len and s[end] == '(') {
                                if (std.mem.findScalarPos(u8, s, end, ')')) |e| {
                                    to = std.mem.trim(u8, s[end + 1 .. e], " <>");
                                    if (std.mem.findAny(u8, to, " \t")) |sp| to = to[0..sp];
                                    end = e + 1;
                                }
                            } else if (end < s.len and s[end] == '[') {
                                if (std.mem.findScalarPos(u8, s, end, ']')) |e| end = e + 1;
                            }
                            if (end > mid + 1) {
                                try r.add(s[from..i], m, href);
                                if (image) try r.picture(to, s[start..mid], m, href, 0) else try r.read(s[start..mid], m, if (to.len > 0) to else href);
                                i = end;
                                from = i;
                                continue;
                            }
                        }
                    }
                },
                '<' => if (std.mem.findScalarPos(u8, s, i, '>')) |end| {
                    const tag = s[i + 1 .. end];
                    if (tag.len > 0 and (std.ascii.isAlphabetic(tag[0]) or tag[0] == '/' or tag[0] == '!')) {
                        try r.add(s[from..i], m, href);
                        const name = nameOf(tag);
                        const on = tag[0] != '/';
                        if (std.mem.startsWith(u8, tag, "http") or std.mem.startsWith(u8, tag, "mailto:")) {
                            try r.add(tag, m, tag);
                        } else if (eq(name, "br")) {
                            try r.add("\n", m, href);
                        } else if (eq(name, "img")) {
                            try r.picture(attrOf(tag, "src") orelse "", attrOf(tag, "alt") orelse "", m, href, widthOf(tag));
                        } else if (eq(name, "b") or eq(name, "strong")) {
                            m.bold = on;
                        } else if (eq(name, "i") or eq(name, "em")) {
                            m.italic = on;
                        } else if (eq(name, "code") or eq(name, "kbd") or eq(name, "samp")) {
                            m.code = on;
                        } else if (eq(name, "del") or eq(name, "s")) {
                            m.strike = on;
                        }
                        i = end + 1;
                        from = i;
                        continue;
                    }
                },
                '&' => if (entity(s[i..])) |e| {
                    try r.add(s[from..i], m, href);
                    var tmp: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(e[0], &tmp) catch 0;
                    try r.add(try r.al.dupe(u8, tmp[0..n]), m, href);
                    i += e[1];
                    from = i;
                    continue;
                },
                'h' => if (href.len == 0 and !m.code and (i == 0 or !std.ascii.isAlphanumeric(s[i - 1])) and (std.mem.startsWith(u8, s[i..], "https://") or std.mem.startsWith(u8, s[i..], "http://"))) {
                    var end = std.mem.findAnyPos(u8, s, i, " \n\t<>)\"") orelse s.len;
                    while (end > i and std.mem.findScalar(u8, ".,;:!?*_", s[end - 1]) != null) end -= 1;
                    try r.add(s[from..i], m, href);
                    try r.add(s[i..end], m, s[i..end]);
                    i = end;
                    from = i;
                    continue;
                },
                else => {},
            }
            i += 1;
        }
        try r.add(s[from..], m, href);
    }

    fn picture(r: *Inline, src: []const u8, alt: []const u8, m: Mark, href: []const u8, width: f32) !void {
        if (src.len > 0 and local(src) and pictures.kindOf(src[0 .. std.mem.findAny(u8, src, "?#") orelse src.len]) != null)
            return r.images.append(r.al, .{ .kind = .image, .text = src, .lang = alt, .width = width });
        // Nothing is fetched from the network; its description stands in.
        var q = m;
        q.code = true;
        try r.add(if (alt.len > 0) alt else std.fs.path.basename(src), q, if (href.len > 0) href else src);
        try r.add(" ", m, "");
    }

    /// The bracket that closes what was opened before `from`.
    fn matching(s: []const u8, from: usize) ?usize {
        var depth: usize = 0;
        for (s[from..], from..) |c, i| switch (c) {
            '[' => depth += 1,
            ']' => {
                if (depth == 0) return i;
                depth -= 1;
            },
            else => {},
        };
        return null;
    }
};

// ---- HTML ------------------------------------------------------------------

fn eq(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}
fn nameOf(tag: []const u8) []const u8 {
    const t = std.mem.trimStart(u8, tag, "/");
    return t[0 .. std.mem.findAny(u8, t, " \t\r\n/>") orelse t.len];
}
fn attrOf(tag: []const u8, name: []const u8) ?[]const u8 {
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
fn widthOf(tag: []const u8) f32 {
    const w = attrOf(tag, "width") orelse return 0;
    if (std.mem.endsWith(u8, w, "%")) return 0;
    const digits = w[0 .. std.mem.findNone(u8, w, "0123456789.") orelse w.len];
    const n = std.fmt.parseFloat(f32, digits) catch return 0;
    return std.math.clamp(n, 0, 10_000);
}

/// The character an entity stands for, and its length.
fn entity(s: []const u8) ?struct { u21, usize } {
    const end = std.mem.findScalar(u8, s[0..@min(s.len, 12)], ';') orelse return null;
    const n = s[1..end];
    if (n.len > 1 and n[0] == '#') {
        const cp = if (n[1] == 'x' or n[1] == 'X') std.fmt.parseInt(u21, n[2..], 16) catch return null else std.fmt.parseInt(u21, n[1..], 10) catch return null;
        return if (std.unicode.utf8ValidCodepoint(cp) and cp >= ' ') .{ cp, end + 1 } else null;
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
    /// Rows that a cell above still covers, for each column.
    covered: [64]u16 = @splat(0),
    /// Columns that the open cell covers besides its own.
    wider: usize = 0,
    any_cell: bool = false,

    fn mark(r: *const Reader) Mark {
        return .{ .bold = r.bold > 0, .italic = r.italic > 0, .code = r.code > 0, .strike = r.strike > 0, .small = r.small > 0 };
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
        const count: ?*u16 = if (eq(name, "b") or eq(name, "strong") or eq(name, "summary") or eq(name, "dt")) &r.bold else if (eq(name, "i") or eq(name, "em") or eq(name, "cite")) &r.italic else if (eq(name, "code") or eq(name, "kbd") or eq(name, "samp") or eq(name, "tt")) &r.code else if (eq(name, "small")) &r.small else if (eq(name, "s") or eq(name, "del") or eq(name, "strike")) &r.strike else null;
        if (count) |c| {
            try r.endRun();
            c.* = if (on) c.* + 1 else c.* -| 1;
            if (eq(name, "summary") or eq(name, "dt")) try r.end();
            return;
        }
        if (eq(name, "a")) {
            try r.endRun();
            r.href = if (on) attrOf(tag, "href") orelse "" else "";
        } else if (eq(name, "br")) {
            if (r.pre > 0) try r.pre_text.append(r.al, '\n') else if (r.in_cell) try r.word.append(r.al, ' ') else try r.word.append(r.al, '\n');
        } else if (eq(name, "img")) {
            const src = attrOf(tag, "src") orelse "";
            const alt = attrOf(tag, "alt") orelse "";
            const data = std.mem.startsWith(u8, src, "data:image/");
            if (!r.in_cell and (data or (local(src) and pictures.kindOf(src[0 .. std.mem.findAny(u8, src, "?#") orelse src.len]) != null))) {
                try r.end();
                try r.out.append(r.al, .{ .kind = .image, .text = src, .lang = alt, .width = widthOf(tag), .center = r.center > 0 });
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
            if (on) try r.lists.append(r.al, if (eq(name, "ol")) 1 else null) else _ = r.lists.pop();
        } else if (eq(name, "li")) {
            try r.end();
            if (on) {
                r.marker = "•";
                if (r.lists.items.len == 0) try r.lists.append(r.al, null);
                if (r.lists.items[r.lists.items.len - 1]) |*n| {
                    r.marker = try std.fmt.allocPrint(r.al, "{d}.", .{n.*});
                    n.* += 1;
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
        } else if (eq(name, "p") or eq(name, "div") or eq(name, "section") or eq(name, "article") or eq(name, "header") or eq(name, "footer") or eq(name, "main") or eq(name, "nav") or eq(name, "details") or eq(name, "figure") or eq(name, "figcaption") or eq(name, "dd") or eq(name, "picture") or eq(name, "body") or eq(name, "form") or eq(name, "aside")) {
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
    var r: Reader = .{ .al = al };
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

pub fn plain(al: Allocator, spans: []const Span) ![]const u8 {
    if (spans.len == 0) return "";
    if (spans.len == 1) return std.mem.trim(u8, spans[0].text, " \n");
    var out: std.ArrayList(u8) = .empty;
    for (spans) |s| try out.appendSlice(al, s.text);
    return std.mem.trim(u8, out.items, " \n");
}
fn isNumber(s: []const u8) bool {
    var digits = false;
    for (s) |c| {
        if (std.ascii.isDigit(c)) digits = true else if (std.mem.findScalar(u8, "+-.,eE% ", c) == null) return false;
    }
    return digits;
}

/// The language that a fence names.
fn langOf(name: []const u8) *const syntax.Lang {
    const Short = struct { []const u8, []const u8 };
    const short = [_]Short{ .{ "python", "py" }, .{ "javascript", "js" }, .{ "typescript", "ts" }, .{ "rust", "rs" }, .{ "bash", "sh" }, .{ "shell", "sh" }, .{ "console", "sh" }, .{ "fish", "sh" }, .{ "c++", "cpp" }, .{ "golang", "go" }, .{ "markdown", "md" }, .{ "yml", "yaml" } };
    var ending = name;
    for (short) |x| if (eq(x[0], name)) {
        ending = x[1];
    };
    var tmp: [40]u8 = undefined;
    const s = std.fmt.bufPrint(&tmp, "x.{s}", .{ending}) catch return &syntax.Lang.plain;
    return syntax.detect(s, "");
}

// ---- in cells, for notebooks -----------------------------------------------

/// One row of cells.
pub const Row = struct {
    kind: enum { text, heading, code, rule, cells } = .text,
    spans: []const Span = &.{},
    indent: i32 = 0,
    marker: []const u8 = "",
    quote: u8 = 0,
    // A line of code.
    text: []const u8 = "",
    lang: *const syntax.Lang = &syntax.Lang.plain,
    state: syntax.State = .{},
    // A row of a table.
    cells: []const []const u8 = &.{},
    widths: []const u16 = &.{},
    aligns: []const Align = &.{},
    head: bool = false,
    /// Columns that did not fit.
    left_out: usize = 0,
    odd: bool = false,
    sub: bool = false,
    lead: usize = 0,
    first: bool = false,
    last: bool = false,
};

/// Wrap blocks to a number of columns.
pub fn lay(al: Allocator, blocks: []const Block, cols: i32) Allocator.Error![]const Row {
    var out: std.ArrayList(Row) = .empty;
    for (blocks, 0..) |b, n| {
        if (n > 0 and !b.tight and !sizeOf(al, blocks[n - 1], b)) try out.append(al, .{});
        const indent = @as(i32, b.quote) * 2 + @max(@as(i32, b.indent) - 1, 0) * 2 + if (b.indent > 0) @max(term.width(b.marker), 1) + 1 else @as(i32, 0);
        switch (b.kind) {
            .rule => try out.append(al, .{ .kind = .rule }),
            .image => try out.append(al, .{ .spans = try al.dupe(Span, &.{.{ .text = if (b.lang.len > 0) b.lang else std.fs.path.basename(b.text), .mark = .{ .italic = true } }}) }),
            .code => {
                const lang = langOf(b.lang);
                var state: syntax.State = .{};
                var it = std.mem.splitScalar(u8, b.text, '\n');
                while (it.next()) |l| {
                    try out.append(al, .{ .kind = .code, .text = l, .lang = lang, .state = state, .indent = indent });
                    if (l.len < 4096) {
                        const kinds = try al.alloc(syntax.Kind, l.len);
                        state = syntax.line(lang, state, l, kinds);
                    }
                }
            },
            .table => try layTable(al, &out, b, cols),
            .text, .heading => {
                var row: Row = .{ .kind = if (b.kind == .heading) .heading else .text, .indent = indent, .marker = b.marker, .quote = b.quote };
                var line: Spans = .empty;
                var used: i32 = 0;
                const room = @max(cols - indent, 8);
                const quiet = n > 0 and sizeOf(al, blocks[n - 1], b);
                for (b.spans) |s| {
                    var i: usize = 0;
                    while (i < s.text.len) {
                        if (s.text[i] == '\n') {
                            row.spans = try line.toOwnedSlice(al);
                            try out.append(al, row);
                            row.marker = "";
                            used = 0;
                            i += 1;
                            continue;
                        }
                        const j = nextWord(s.text, i);
                        const word = s.text[i..j];
                        i = j;
                        const w = term.width(word);
                        if (used > 0 and used + term.width(std.mem.trimEnd(u8, word, " ")) > room) {
                            row.spans = try line.toOwnedSlice(al);
                            try out.append(al, row);
                            row.marker = "";
                            used = 0;
                        }
                        if (used == 0 and std.mem.trim(u8, word, " ").len == 0) continue;
                        used += w;
                        var mark = s.mark;
                        mark.small = mark.small or quiet;
                        try line.append(al, .{ .text = word, .mark = mark, .href = s.href });
                    }
                }
                row.spans = line.items;
                if (row.spans.len > 0 or row.marker.len > 0) try out.append(al, row);
            },
        }
    }
    return out.items;
}

/// The size of a table, written next to it, belongs to it.
fn sizeOf(al: Allocator, one: Block, two: Block) bool {
    const words = if (one.kind == .table and two.kind == .text) two else if (one.kind == .text and two.kind == .table) one else return false;
    const s = plain(al, words.spans) catch return false;
    return s.len < 60 and (std.mem.startsWith(u8, s, "shape: (") or std.mem.endsWith(u8, s, " columns") and std.ascii.isDigit(s[0]));
}

/// The end of the word at `i`, with the spaces after it.
fn nextWord(s: []const u8, i: usize) usize {
    var j = i;
    while (j < s.len and s[j] != ' ' and s[j] != '\n') j += 1;
    while (j < s.len and s[j] == ' ') j += 1;
    return @max(j, i + 1);
}

fn layTable(al: Allocator, out: *std.ArrayList(Row), b: Block, cols: i32) !void {
    if (b.rows.len == 0) return;
    const most = 120;
    const shown = b.rows[0..@min(b.rows.len, most + 1)];
    // A table wider than its place can be moved sideways.
    const n = b.rows[0].cells.len;
    const fit = @min(n, 200);
    const texts = try al.alloc([]const []const u8, shown.len);
    const widths = try al.alloc(u16, fit);
    @memset(widths, 1);
    for (shown, texts) |r, *t| {
        const cells = try al.alloc([]const u8, fit);
        for (cells, 0..) |*c, i| {
            c.* = if (i < r.cells.len) try plain(al, r.cells[i]) else "";
            widths[i] = @intCast(std.math.clamp(term.width(c.*), widths[i], 1000));
        }
        t.* = cells;
    }
    // Long columns get what the others leave, and never less than this.
    const least = 48;
    var rest = cols;
    var long: i32 = 0;
    for (widths) |w| {
        rest -= between + if (w > least) 0 else @as(i32, w);
        long += @intFromBool(w > least);
    }
    if (long > 0) for (widths) |*w| if (w.* > least) {
        const share = @max(@divFloor(rest, long), least);
        w.* = @intCast(@min(@as(i32, w.*), share));
        rest -= w.*;
        long -= 1;
    };
    var odd = false;
    for (shown, texts, 0..) |r, t, i| {
        const top = r.head or r.sub;
        try out.append(al, .{
            .kind = .cells,
            .cells = t,
            .widths = widths,
            .aligns = b.aligns[0..@min(fit, b.aligns.len)],
            .head = r.head,
            .sub = r.sub,
            .lead = r.lead,
            .left_out = n - fit,
            .odd = odd,
            .first = i == 0,
            .last = i + 1 == shown.len,
        });
        odd = !odd and !top;
    }
    if (b.rows.len > shown.len) try out.append(al, .{ .spans = try al.dupe(Span, &.{.{ .text = try std.fmt.allocPrint(al, "… and {d} more rows", .{b.rows.len - shown.len}), .mark = .{ .small = true } }}) });
}
/// Cells between the texts of two columns.
const between = 3;

/// What is left of `s` without its first columns.
pub fn skipCols(s: []const u8, n: usize) []const u8 {
    var i: usize = 0;
    var col: usize = 0;
    while (i < s.len and col < n) {
        const c = term.decodeChar(s[i..]);
        col += @intCast(term.charWidth(c.cp));
        i += c.len;
    }
    return s[i..];
}

/// The columns that a row of a table needs; others always fit.
pub fn rowWidth(r: Row) i32 {
    if (r.kind != .cells) return 0;
    var total = r.indent;
    for (r.widths) |w| total += w + between;
    return total;
}

/// Tables start at column `left`; the rest is wrapped and stays.
pub fn drawRow(a: *App, r: Row, b: Box, left: usize) void {
    const f = a.th;
    var x = b.x + r.indent;
    const end = b.x + b.w;
    for (0..r.quote) |q| _ = a.put(b.x + @as(i32, @intCast(q)) * 2, b.y, 1, f.faint, "│");
    if (r.marker.len > 0) _ = a.put(x - term.width(r.marker) - 1, b.y, 4, f.accent, r.marker);
    switch (r.kind) {
        .rule => {
            const q = a.px(b);
            a.shape(.guides, .{ .x = q.x, .y = q.y + q.h / 2, .w = q.w, .h = 1 }, @splat(0), f.border);
        },
        .code => {
            const at: Box = .{ .x = x, .y = b.y, .w = end - x, .h = 1 };
            a.shape(.card, a.px(at), @splat(0), f.bg.mix(f.fg, 0.05));
            _ = @import("changes.zig").drawSource(a, .{ .x = x + 1, .y = b.y, .w = at.w - 1, .h = 1 }, r.lang, r.state, r.text, 4, 0, 0, 0);
        },
        .cells => {
            const from = x;
            x -= @intCast(left);
            const total = rowWidth(r) - r.indent;
            const right = @min(x + total, end);
            const top = r.head or r.sub;
            const line = f.bg.mix(f.fg, 0.14);
            const fill = f.bg.mix(f.fg, if (top) 0.085 else if (r.odd and !a.t.graphics) 0.05 else 0.025);
            const row = a.px(.{ .x = from, .y = b.y, .w = @max(right - from, 0), .h = 1 });
            if (a.t.graphics) {
                // A frame around all rows; the lines are half a cell beside the text.
                const half = @round(a.px(.{ .x = 0, .y = 0, .w = 1, .h = 1 }).w / 2);
                const open_left = left > 0;
                const open_right = x + total > end;
                const q: Rect = .{ .x = row.x - half, .y = row.y, .w = row.w + if (open_right) half else 0, .h = row.h };
                const k = 5 * a.u();
                var round: [4]f32 = @splat(0);
                if (r.first and !open_left) round[0] = k;
                if (r.first and !open_right) round[1] = k;
                if (r.last and !open_right) round[2] = k;
                if (r.last and !open_left) round[3] = k;
                a.shape(.card, q, round, line);
                const x0: f32 = if (open_left) 0 else 1;
                const x1: f32 = if (open_right) 0 else 1;
                const y0: f32 = @floatFromInt(@intFromBool(r.first));
                for (&round) |*c| c.* = @max(c.* - 1, 0);
                // What is left of the lower edge divides the rows.
                a.shape(.card, .{ .x = q.x + x0, .y = q.y + y0, .w = q.w - x0 - x1, .h = q.h - y0 - 1 }, round, f.bg);
                a.shape(.card, .{ .x = q.x + x0, .y = q.y + y0, .w = q.w - x0 - x1, .h = q.h - y0 - 1 }, round, fill);
                var at = x;
                for (r.widths[0 .. r.widths.len - 1]) |w| {
                    at += w + between;
                    if (at <= from) continue;
                    if (at >= end) break;
                    a.shape(.card, .{ .x = a.px(.{ .x = at, .y = b.y, .w = 1, .h = 1 }).x - half, .y = q.y, .w = 1, .h = q.h }, @splat(0), f.bg.mix(f.fg, 0.08));
                }
            } else a.shape(.card, row, @splat(0), fill);
            for (r.cells, r.widths, 0..) |c, w, i| {
                if (x >= end) break;
                defer x += w + between;
                if (!a.t.graphics and i > 0 and x - 1 >= from) _ = a.put(x - 1, b.y, 1, f.bg.mix(f.fg, 0.25), "│");
                if (x + w + between <= from) continue;
                var s = std.mem.trim(u8, c, " ");
                const n = @min(term.width(s), w);
                const al: Align = if (i < r.aligns.len) r.aligns[i] else .left;
                var at = x + 1 + switch (al) {
                    .left => 0,
                    .center => @divFloor(w - n, 2),
                    .right => w - n,
                };
                var most = @as(i32, w);
                if (at < from) {
                    // Its start is out of view.
                    s = skipCols(s, @intCast(from - at));
                    most -= from - at;
                    at = from;
                }
                const empty = std.ascii.eqlIgnoreCase(s, "nan") or std.mem.eql(u8, s, "null") or std.mem.eql(u8, s, "None") or std.mem.eql(u8, s, "NaT") or std.mem.eql(u8, s, "<NA>");
                const ink = if (r.head) f.fg else if (r.sub or i < r.lead) f.dim else if (empty) f.faint else f.fg.mix(f.bg, 0.12);
                if (most > 0) _ = a.write(at, b.y, @min(most, end - at), .{ .fg = ink, .bold = r.head, .italic = empty and !top }, s);
            }
            if (r.head and r.left_out > 0) _ = a.put(x + 1, b.y, end - x, f.faint, a.print("+{d}", .{r.left_out}));
        },
        .text, .heading => for (r.spans) |s| {
            if (x >= end) break;
            const ink = if (s.href.len > 0) f.accent else if (s.mark.code) f.kinds[@backingInt(syntax.Kind.string)] else if (r.kind == .heading) f.kinds[@backingInt(syntax.Kind.heading)] else if (r.quote > 0 or s.mark.small) f.dim else f.fg;
            x += a.write(x, b.y, end - x, .{ .fg = ink, .bold = s.mark.bold or r.kind == .heading, .italic = s.mark.italic, .strike = s.mark.strike, .underline = s.href.len > 0 }, s.text);
        },
    }
}

// ---- the preview -----------------------------------------------------------

const Piece = struct {
    r: Rect,
    what: union(enum) {
        text: struct { face: gui.FaceName, size: f32, color: Color, s: []const u8, strike: bool = false },
        shape: struct { color: Color, radius: f32 = 0 },
        shot: pictures.Source,
        sym: struct { s: gui.Sym, color: Color },
        link: []const u8,
    },
};
const Anchor = struct { name: []const u8, y: f32 };

pub const State = struct {
    arena: std.heap.ArenaAllocator,
    /// What the layout was made from.
    made: u64 = 0,
    pieces: []const Piece = &.{},
    links: []const []const u8 = &.{},
    anchors: []const Anchor = &.{},
    height: f32 = 0,
    seen: f32 = 1,

    pub fn deinit(s: *State) void {
        s.arena.deinit();
    }
};

pub const Kind = enum { markdown, html, picture };

/// How a file can be previewed.
pub fn previewOf(name: []const u8) ?Kind {
    for ([_][]const u8{ ".md", ".markdown", ".mdx", ".mdown", ".mkd" }) |x| if (std.ascii.endsWithIgnoreCase(name, x)) return .markdown;
    for ([_][]const u8{ ".html", ".htm", ".xhtml" }) |x| if (std.ascii.endsWithIgnoreCase(name, x)) return .html;
    const k = pictures.kindOf(name) orelse return null;
    return if (k == .png) null else .picture;
}

const Layout = struct {
    a: *App,
    al: Allocator,
    out: std.ArrayList(Piece) = .empty,
    links: std.ArrayList([]const u8) = .empty,
    anchors: std.ArrayList(Anchor) = .empty,
    dir: []const u8,
    size: f32,
    x: f32,
    w: f32,
    y: f32,

    fn add(l: *Layout, p: Piece) !void {
        try l.out.append(l.al, p);
    }
    fn shape(l: *Layout, r: Rect, radius: f32, color: Color) !void {
        try l.add(.{ .r = r, .what = .{ .shape = .{ .color = color, .radius = radius } } });
    }

    fn faceOf(m: Mark, strong: bool) gui.FaceName {
        return if (m.code) .code else if (m.bold or strong) .bold else if (m.italic) .slant else .ui;
    }

    /// Wrap spans into `r`'s width from its top. Returns the height used.
    fn flow(l: *Layout, spans: []const Span, r: Rect, size: f32, lh: f32, al: Align, strong: bool, color: Color, draw_it: bool) !f32 {
        const g = &l.a.g;
        const Bit = struct { s: []const u8, span: usize, x: f32, w: f32 };
        var bits: std.ArrayList(Bit) = .empty;
        var x: f32 = 0;
        var y: f32 = 0;
        const Done = struct {
            fn line(q: *Layout, sp: []const Span, bs: []const Bit, at: Rect, y0: f32, sz: f32, h: f32, side: Align, st: bool, c: Color) !void {
                if (bs.len == 0) return;
                const last = bs[bs.len - 1];
                const used = last.x + last.w;
                const dx = switch (side) {
                    .left => 0,
                    .center => @max((at.w - used) / 2, 0),
                    .right => @max(at.w - used, 0),
                };
                // Neighbours with one style are drawn together.
                var i: usize = 0;
                while (i < bs.len) {
                    var j = i + 1;
                    while (j < bs.len and bs[j].span == bs[i].span) j += 1;
                    const s = sp[bs[i].span];
                    const text = s.text[@intFromPtr(bs[i].s.ptr) - @intFromPtr(s.text.ptr) .. @intFromPtr(bs[j - 1].s.ptr) - @intFromPtr(s.text.ptr) + bs[j - 1].s.len];
                    const w = bs[j - 1].x + bs[j - 1].w - bs[i].x;
                    const box: Rect = .{ .x = at.x + dx + bs[i].x, .y = at.y + y0, .w = w, .h = h };
                    const th = q.a.th;
                    const link = s.href.len > 0;
                    if (s.mark.code) try q.shape(.{ .x = box.x, .y = box.y + h * 0.13, .w = w, .h = h * 0.74 }, sz * 0.25, th.bg.mix(th.fg, 0.1));
                    const inset: f32 = if (s.mark.code) sz * 0.28 else 0;
                    const ink = if (link) th.accent else if (s.mark.code) th.fg.mix(th.kinds[@backingInt(syntax.Kind.string)], 0.6) else c;
                    try q.add(.{ .r = .{ .x = box.x + inset, .y = box.y, .w = w + 4, .h = h }, .what = .{ .text = .{ .face = faceOf(s.mark, st), .size = if (s.mark.code) sz * 0.9 else sz, .color = ink, .s = text, .strike = s.mark.strike } } });
                    if (link) {
                        try q.add(.{ .r = box, .what = .{ .link = s.href } });
                    }
                    i = j;
                }
            }
        };
        for (spans, 0..) |s, n| {
            const face = faceOf(s.mark, strong);
            const sz = if (s.mark.code) size * 0.9 else size;
            const pad: f32 = if (s.mark.code) size * 0.56 else 0;
            var i: usize = 0;
            while (i < s.text.len) {
                if (s.text[i] == '\n') {
                    if (draw_it) try Done.line(l, spans, bits.items, r, y, size, lh, al, strong, color);
                    bits.clearRetainingCapacity();
                    x = 0;
                    y += lh;
                    i += 1;
                    continue;
                }
                const j = nextWord(s.text, i);
                var word = s.text[i..j];
                const bare = std.mem.trimEnd(u8, word, " ");
                const edge: f32 = if (i == 0 or j == s.text.len) pad else 0;
                if (x > 0 and x + g.width(face, sz, bare) + edge > r.w) {
                    if (draw_it) try Done.line(l, spans, bits.items, r, y, size, lh, al, strong, color);
                    bits.clearRetainingCapacity();
                    x = 0;
                    y += lh;
                }
                i = j;
                if (x == 0) {
                    if (bare.len == 0) continue;
                    // Longer than a whole line: break it anywhere.
                    if (g.width(face, sz, bare) > r.w) {
                        const fits = @max(g.faces.getPtr(face).fit(sz, bare, r.w), term.decodeChar(bare).len);
                        if (fits < bare.len) {
                            i = i - word.len + fits;
                            word = word[0..fits];
                        }
                    }
                }
                const start = bits.items.len == 0 or bits.items[bits.items.len - 1].span != n;
                const w = g.width(face, sz, word) + (if (start) pad / 2 else 0) + (if (i == s.text.len) pad / 2 else 0);
                try bits.append(l.al, .{ .s = word, .span = n, .x = x, .w = w });
                x += w;
            }
        }
        if (bits.items.len > 0) {
            if (draw_it) try Done.line(l, spans, bits.items, r, y, size, lh, al, strong, color);
            y += lh;
        }
        return y;
    }

    fn code(l: *Layout, b: Block, x: f32, w: f32) !void {
        const f = l.a.th;
        const size = l.size * 0.92;
        const lh = @round(size * 1.5);
        const pad = l.size * 0.8;
        const lang = langOf(b.lang);
        var n: f32 = 0;
        var it = std.mem.splitScalar(u8, b.text, '\n');
        while (it.next()) |_| n += 1;
        const box: Rect = .{ .x = x, .y = l.y, .w = w, .h = @round(n * lh + 2 * pad * 0.8) };
        try l.shape(box, l.size * 0.4, f.bg.mix(f.fg, 0.055));
        var y = l.y + pad * 0.8;
        var state: syntax.State = .{};
        it.reset();
        while (it.next()) |raw| : (y += lh) {
            // Tabs as four spaces; what does not fit is cut.
            var text: []const u8 = std.mem.trimEnd(u8, raw, "\r");
            if (std.mem.findScalar(u8, text, '\t') != null) text = try std.mem.replaceOwned(u8, l.al, text, "\t", "    ");
            if (text.len > 4000) text = text[0..4000];
            const kinds = try l.al.alloc(syntax.Kind, text.len);
            state = syntax.line(lang, state, text, kinds);
            const g = &l.a.g;
            const most = g.faces.getPtr(.code).fit(size, text, w - 2 * pad);
            var i: usize = 0;
            var px = x + pad;
            while (i < most) {
                var j = i + 1;
                while (j < most and kinds[j] == kinds[i]) j += 1;
                const tw = g.width(.code, size, text[i..j]);
                if (std.mem.trim(u8, text[i..j], " ").len > 0) {
                    const st = l.a.codeStyle(kinds[i]);
                    try l.add(.{ .r = .{ .x = px, .y = y, .w = tw + 4, .h = lh }, .what = .{ .text = .{ .face = if (st.italic) .italic else .code, .size = size, .color = st.fg, .s = text[i..j] } } });
                }
                px += tw;
                i = j;
            }
        }
        l.y = box.bottom();
    }

    fn table(l: *Layout, b: Block, x0: f32, room: f32) !void {
        const f = l.a.th;
        const n = b.rows[0].cells.len;
        if (n == 0) return;
        const pad = l.size * 0.7;
        const lh = @round(l.size * 1.5);
        const wide = try l.al.alloc(f32, n);
        @memset(wide, l.size);
        for (b.rows) |r| for (r.cells, wide) |c, *w| {
            var sum: f32 = 0;
            for (c) |s| sum += l.a.g.width(faceOf(s.mark, r.head), l.size, s.text) + @as(f32, if (s.mark.code) l.size * 0.56 else 0);
            w.* = @max(w.*, @ceil(sum + 1));
        };
        var total: f32 = 0;
        for (wide) |w| total += w + 2 * pad;
        if (total > room) {
            // Narrow columns keep what they need; the others share the rest.
            const share = (room - 2 * pad * @as(f32, @floatFromInt(n))) / @as(f32, @floatFromInt(n));
            var spare: f32 = 0;
            var want: f32 = 0;
            for (wide) |w| if (w <= share) {
                spare += share - w;
            } else {
                want += w - share;
            };
            for (wide) |*w| if (w.* > share) {
                w.* = @max(share + spare * (w.* - share) / want, l.size * 2);
            };
            total = 0;
            for (wide) |w| total += w + 2 * pad;
        }
        const x = if (b.center) x0 + @max((room - total) / 2, 0) else x0;
        const top = l.y;
        const line = f.bg.mix(f.fg, 0.16);
        try l.shape(.{ .x = x, .y = top, .w = total, .h = 1 }, 0, line);
        for (b.rows, 0..) |r, i| {
            var h: f32 = lh;
            for (r.cells, wide) |c, w| h = @max(h, try l.flow(c, .{ .x = 0, .y = 0, .w = w, .h = 0 }, l.size, lh, .left, r.head, f.fg, false));
            h += pad * 0.7;
            if (r.head) try l.shape(.{ .x = x + 1, .y = l.y, .w = total - 2, .h = h }, 0, f.bg.mix(f.fg, 0.07));
            if (i > 0) try l.shape(.{ .x = x, .y = l.y, .w = total, .h = 1 }, 0, line);
            var cx = x;
            for (r.cells, wide, 0..) |c, w, k| {
                _ = try l.flow(c, .{ .x = cx + pad, .y = l.y + pad * 0.35, .w = w, .h = h }, l.size, lh, if (k < b.aligns.len) b.aligns[k] else .left, r.head, f.fg, true);
                cx += w + 2 * pad;
            }
            l.y += h;
        }
        // A thin frame made of four lines.
        const h = l.y - top;
        try l.shape(.{ .x = x, .y = l.y, .w = total, .h = 1 }, 0, line);
        try l.shape(.{ .x = x, .y = top, .w = 1, .h = h }, 0, line);
        try l.shape(.{ .x = x + total - 1, .y = top, .w = 1, .h = h }, 0, line);
        l.y += 1;
    }

    fn image(l: *Layout, b: Block, x: f32, room: f32) !void {
        const f = l.a.th;
        const src = source(l.a, l.al, l.dir, b.text) orelse {
            const s = try std.fmt.allocPrint(l.al, "{s} is not there", .{if (b.lang.len > 0) b.lang else std.fs.path.basename(b.text)});
            try l.add(.{ .r = .{ .x = x, .y = l.y, .w = room, .h = l.size * 1.6 }, .what = .{ .text = .{ .face = .slant, .size = l.size, .color = f.faint, .s = s } } });
            l.y += l.size * 1.6;
            return;
        };
        const shot = l.a.pics.get(src);
        if (shot == null or !shot.?.ready()) {
            const s = if (shot == null or shot.?.failed()) try std.fmt.allocPrint(l.al, "Cannot show {s}", .{std.fs.path.basename(b.text)}) else "Loading the picture…";
            try l.add(.{ .r = .{ .x = x, .y = l.y, .w = room, .h = l.size * 1.6 }, .what = .{ .text = .{ .face = .slant, .size = l.size, .color = f.faint, .s = s } } });
            l.y += l.size * 1.6;
            return;
        }
        const s = shot.?;
        const w = @round(@min(if (b.width > 0) b.width else s.wide, room));
        const h = @round(w * s.h / s.w);
        try l.add(.{ .r = .{ .x = if (b.center) x + (room - w) / 2 else x, .y = l.y, .w = w, .h = h }, .what = .{ .shot = src } });
        l.y += h;
    }

    fn block(l: *Layout, b: Block, first: bool) !void {
        const f = l.a.th;
        const s = l.size;
        const quote = @as(f32, @floatFromInt(b.quote)) * s * 1.3;
        const dent = @as(f32, @floatFromInt(b.indent)) * s * 1.7;
        const x = l.x + quote + dent;
        const w = @max(l.w - quote - dent, s * 6);
        if (!first) l.y += if (b.tight) s * 0.2 else if (b.kind == .heading) s * 1.5 else s * 0.9;
        l.y = @round(l.y);
        const top = l.y;
        switch (b.kind) {
            .rule => {
                l.y += s * 0.4;
                try l.shape(.{ .x = l.x, .y = @round(l.y), .w = l.w, .h = 1 }, 0, f.bg.mix(f.fg, 0.2));
                l.y += s * 0.4;
            },
            .heading => {
                const k: f32 = switch (b.level) {
                    1 => 1.95,
                    2 => 1.5,
                    3 => 1.25,
                    4 => 1.1,
                    else => 1,
                };
                try l.anchors.append(l.al, .{ .name = try slug(l.al, try plain(l.al, b.spans)), .y = l.y });
                l.y += try l.flow(b.spans, .{ .x = x, .y = l.y, .w = w, .h = 0 }, @round(s * k), @round(s * k * 1.35), if (b.center) .center else .left, true, if (b.level > 4) f.dim else f.fg, true);
                if (b.level <= 2 and !b.center) {
                    l.y += s * 0.3;
                    try l.shape(.{ .x = l.x, .y = @round(l.y), .w = l.w, .h = 1 }, 0, f.bg.mix(f.fg, 0.14));
                }
            },
            .code => try l.code(b, x, w),
            .table => if (b.rows.len > 0) try l.table(b, x, w),
            .image => try l.image(b, x, w),
            .text => {
                const lh = @round(s * 1.62);
                if (std.mem.eql(u8, b.marker, "•")) {
                    const d = @round(s * 0.32);
                    try l.shape(.{ .x = @round(x - s * 1.0), .y = @round(l.y + (lh - d) / 2), .w = d, .h = d }, d / 2, f.fg.mix(f.bg, 0.35));
                } else if (std.mem.eql(u8, b.marker, "☐") or std.mem.eql(u8, b.marker, "☑")) {
                    const d = @round(s * 0.95);
                    const done = std.mem.eql(u8, b.marker, "☑");
                    const q: Rect = .{ .x = @round(x - s * 1.4), .y = @round(l.y + (lh - d) / 2), .w = d, .h = d };
                    try l.shape(q, d * 0.22, if (done) f.accent else f.bg.mix(f.fg, 0.4));
                    if (done) try l.add(.{ .r = q.inset(d * 0.12), .what = .{ .sym = .{ .s = .check, .color = f.bg } } }) else try l.shape(q.inset(@max(d * 0.08, 1)), d * 0.18, f.bg);
                } else if (b.marker.len > 0) {
                    const mw = l.a.g.width(.ui, s, b.marker);
                    try l.add(.{ .r = .{ .x = x - mw - s * 0.45, .y = l.y, .w = mw + 4, .h = lh }, .what = .{ .text = .{ .face = .ui, .size = s, .color = f.fg.mix(f.bg, 0.35), .s = b.marker } } });
                }
                l.y += @max(try l.flow(b.spans, .{ .x = x, .y = l.y, .w = w, .h = 0 }, s, lh, if (b.center) .center else .left, false, if (b.quote > 0) f.dim else f.fg, true), if (b.marker.len > 0) lh else 0);
            },
        }
        for (0..b.quote) |q| try l.shape(.{ .x = l.x + @as(f32, @floatFromInt(q)) * s * 1.3, .y = top, .w = @max(@round(s * 0.18), 2), .h = l.y - top }, 1, f.bg.mix(f.fg, 0.25));
    }
};

/// What a heading is called in links.
fn slug(al: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80) try out.append(al, std.ascii.toLower(c)) else if (c == ' ' or c == '-') try out.append(al, '-');
    }
    return out.items;
}

/// The bytes of a picture that a page names.
fn source(a: *App, al: Allocator, dir: []const u8, name: []const u8) ?pictures.Source {
    if (std.mem.startsWith(u8, name, "data:image/")) {
        return embedded(al, name);
    }
    var path = name[0 .. std.mem.findAny(u8, name, "?#") orelse name.len];
    const kind = pictures.kindOf(path) orelse return null;
    if (std.mem.findScalar(u8, path, '%') != null) path = std.Uri.percentDecodeInPlace(al.dupe(u8, path) catch return null);
    const full = if (path.len > 0 and path[0] == '/') std.fs.path.join(al, &.{ a.root, path }) catch return null else std.fs.path.resolve(al, &.{ dir, path }) catch return null;
    const bytes = Io.Dir.cwd().readFileAlloc(a.io, full, al, .limited(48 << 20)) catch return null;
    return .of(kind, bytes);
}

/// A picture that is written into the page itself.
pub fn embedded(al: Allocator, name: []const u8) ?pictures.Source {
    const comma = std.mem.findScalar(u8, name, ',') orelse return null;
    const kinds = [_]struct { []const u8, pictures.Kind }{ .{ "png", .png }, .{ "svg", .svg }, .{ "jp", .jpeg }, .{ "gif", .gif }, .{ "webp", .webp } };
    const kind = for (kinds) |k| {
        if (std.mem.startsWith(u8, name["data:image/".len..], k[0])) break k[1];
    } else return null;
    const s = al.dupe(u8, name[comma + 1 ..]) catch return null;
    if (std.mem.find(u8, name[0..comma], "base64") == null) return .of(kind, std.Uri.percentDecodeInPlace(s));
    const dec = std.base64.standard.Decoder;
    const out = al.alloc(u8, dec.calcSizeForSlice(s) catch return null) catch return null;
    dec.decode(out, s) catch return null;
    return .of(kind, out);
}

fn build(a: *App, d: *Doc, body: Rect) !void {
    const st = &a.page;
    const f = a.th;
    const size = @round(window.textSize(a) * 1.12);
    var h: std.hash.Wyhash = .init(d.uid);
    h.update(std.mem.asBytes(&d.version));
    h.update(std.mem.asBytes(&[_]f32{ body.x, body.w, body.h, size }));
    h.update(std.mem.asBytes(&[_]u32{ a.pics.done.load(.acquire), a.g.version }));
    h.update(std.mem.sliceAsBytes(&[_]Color{ f.bg, f.fg, f.accent }));
    const now = h.final();
    if (st.made == now) return;
    st.made = now;
    _ = st.arena.reset(.retain_capacity);
    const al = st.arena.allocator();
    const kind = previewOf(d.name()) orelse .markdown;
    const text = d.buf.read(0, try al.alloc(u8, @min(d.buf.len(), 8 << 20)));
    const col = @min(body.w - 4 * size, size * 54);
    var l: Layout = .{ .a = a, .al = al, .dir = std.fs.path.dirname(d.path orelse a.root) orelse a.root, .size = size, .w = col, .x = @round(body.x + (body.w - col) / 2), .y = size * 1.6 };
    if (kind == .picture) {
        const k = pictures.kindOf(d.name()).?;
        const bytes = if (d.binary) d.data else text;
        l.y = 0;
        const src: pictures.Source = .of(k, bytes);
        if (a.pics.get(src)) |s| {
            const area: Rect = .{ .x = body.x + 2 * size, .y = 2 * size, .w = body.w - 4 * size, .h = body.h - 5 * size };
            if (s.ready()) {
                // Small drawings get larger, since they can.
                const most: f32 = if (k == .svg) 1e6 else 1;
                const z = @min(@min(area.w / s.wide, area.h / s.tall), most);
                const w = @round(s.wide * z);
                const tall = @round(s.tall * z);
                const r: Rect = .{ .x = @round(body.x + (body.w - w) / 2), .y = @round(area.y + (area.h - tall) / 2), .w = w, .h = tall };
                try board(&l, r);
                try l.add(.{ .r = r, .what = .{ .shot = src } });
                const label = try std.fmt.allocPrint(al, "{d:.0} × {d:.0}", .{ s.wide, s.tall });
                const lw = a.g.width(.ui, size * 0.9, label);
                try l.add(.{ .r = .{ .x = body.x + (body.w - lw) / 2, .y = r.bottom() + size * 0.6, .w = lw + 4, .h = size * 1.5 }, .what = .{ .text = .{ .face = .ui, .size = size * 0.9, .color = f.dim, .s = label } } });
            } else {
                const label = if (s.failed()) "This picture cannot be shown; that needs ImageMagick" else "Loading the picture…";
                const lw = a.g.width(.ui, size, label);
                try l.add(.{ .r = .{ .x = body.x + (body.w - lw) / 2, .y = body.h / 2 - size, .w = lw + 4, .h = size * 1.6 }, .what = .{ .text = .{ .face = .ui, .size = size, .color = f.dim, .s = label } } });
            }
        }
        l.y = body.h - 1;
    } else {
        const blocks = if (kind == .html) try html(al, text) else try markdown(al, text);
        for (blocks, 0..) |b, i| try l.block(b, i == 0);
        if (blocks.len == 0) try l.add(.{ .r = .{ .x = l.x, .y = l.y, .w = l.w, .h = size * 1.6 }, .what = .{ .text = .{ .face = .slant, .size = size, .color = f.faint, .s = "Nothing to show yet" } } });
        l.y += size * 3;
    }
    st.pieces = l.out.items;
    st.anchors = l.anchors.items;
    st.height = l.y;
    const links = try al.alloc([]const u8, countLinks(l.out.items));
    var n: usize = 0;
    for (l.out.items) |p| if (p.what == .link) {
        links[n] = p.what.link;
        n += 1;
    };
    st.links = links;
}
fn countLinks(p: []const Piece) usize {
    var n: usize = 0;
    for (p) |x| n += @intFromBool(x.what == .link);
    return n;
}

/// Squares that show where a picture is see-through.
fn board(l: *Layout, r: Rect) !void {
    const f = l.a.th;
    try l.shape(r, 0, f.bg.mix(f.fg, 0.05));
    const n = @round(l.size * 1.2);
    var y: f32 = 0;
    var odd = false;
    while (y < r.h) : (y += n) {
        var x: f32 = if (odd) n else 0;
        odd = !odd;
        while (x < r.w) : (x += 2 * n) try l.shape(.{ .x = r.x + x, .y = r.y + y, .w = @min(n, r.w - x), .h = @min(n, r.h - y) }, 0, f.bg.mix(f.fg, 0.09));
    }
}

pub fn draw(a: *App, d: *Doc, b: Box) void {
    a.hit(b, .{ .page = .nothing });
    if (!a.g.ready(a)) {
        _ = a.put(b.x + 2, b.y + 1, b.w - 4, a.th.dim, "Previews need a terminal that shows images. Escape shows the text.");
        return;
    }
    const body = a.px(b);
    build(a, d, body) catch return;
    const st = &a.page;
    st.seen = body.h;
    const most = @max(st.height - body.h, 0);
    d.view_top = @min(d.view_top, @as(usize, @intFromFloat(most)));
    const dy = body.y - @as(f32, @floatFromInt(d.view_top));
    a.g.lower(true);
    defer a.g.lower(false);
    a.g.clip = body;
    var link: usize = 0;
    for (st.pieces) |p| {
        var r = p.r;
        r.y += dy;
        const i = link;
        if (p.what == .link) link += 1;
        if (r.bottom() < body.y or r.y > body.bottom()) continue;
        switch (p.what) {
            .shape => |s| a.g.shape(r, s.radius, s.color),
            .text => |t| {
                const w = a.g.text(a, t.face, t.size, r, .left, t.color, t.s);
                if (t.strike) a.g.shape(.{ .x = r.x, .y = @round(r.y + r.h * 0.52), .w = w, .h = 1 }, 0, t.color);
            },
            .sym => |s| a.g.sym(a, s.s, r, r.w, s.color),
            .link => {
                const act: ui.Act = .{ .page = .{ .link = i } };
                if (a.hovered(act)) a.g.shape(.{ .x = r.x, .y = @round(r.y + r.h * 0.82), .w = r.w, .h = 1 }, 0, a.th.accent);
                const y0 = @max(r.y, body.y);
                a.hitRect(.{ .x = r.x, .y = y0, .w = r.w, .h = @min(r.bottom(), body.bottom()) - y0 }, act);
            },
            .shot => |s| _ = notebook.show(a, s, r, body),
        }
    }
    const cw = a.t.cw;
    a.addBar(.{ .of = .page }, .{ .x = body.right() - cw, .y = body.y, .w = cw, .h = body.h }, false, d.view_top, @intFromFloat(most), body.h / @max(st.height, 1));
    a.g.clip = gui.everywhere;
}

pub const Act = union(enum) { link: usize, nothing };

pub fn wheel(a: *App, d: *Doc, up: bool, fast: bool) void {
    const n: usize = @intFromFloat(window.textSize(a) * @as(f32, if (fast) 30 else 4));
    if (up) d.view_top -|= n else d.view_top += n;
}

pub fn press(a: *App, d: *Doc, code: u21, mods: term.Mods) bool {
    if (!mods.none()) return false;
    const line: usize = @intFromFloat(window.textSize(a) * 3);
    const page: usize = @intFromFloat(a.page.seen * 0.9);
    switch (code) {
        key.up => d.view_top -|= line,
        key.down => d.view_top += line,
        key.page_up => d.view_top -|= page,
        key.page_down => d.view_top += page,
        key.home => d.view_top = 0,
        key.end => d.view_top = @intFromFloat(@max(a.page.height, 0)),
        key.enter, key.escape => leave(a, d),
        else => return false,
    }
    return true;
}

pub fn typed(a: *App, d: *Doc, s: []const u8) void {
    switch (s[0]) {
        ' ' => _ = press(a, d, key.page_down, .{}),
        'j' => _ = press(a, d, key.down, .{}),
        'k' => _ = press(a, d, key.up, .{}),
        else => a.say(false, "Press Escape to edit", .{}),
    }
}

/// Back to the text.
pub fn leave(a: *App, d: *Doc) void {
    if (d.binary) return a.say(false, "This picture has no text to show", .{});
    d.view = .text;
    d.view_top = 0;
}

/// Show or hide the preview of the file in front.
pub fn toggle(a: *App) void {
    const d = a.file() orelse return;
    if (d.view == .preview) return leave(a, d);
    if (d.image != null) return a.say(false, "This is the picture already", .{});
    if (previewOf(d.name()) == null and !std.mem.eql(u8, d.lang.name, "Markdown")) return a.say(false, "Markdown, HTML and pictures have a preview; {s} does not", .{d.name()});
    if (d.buf.len() > 8 << 20 and !d.binary) return a.say(true, "Too large for a preview", .{});
    d.view = .preview;
    d.view_top = 0;
    a.focus = .code;
}

pub fn click(a: *App, x: Act) !void {
    a.focus = .code;
    if (x != .link or x.link >= a.page.links.len) return;
    const href = a.page.links[x.link];
    const d = a.file() orelse return;
    if (std.mem.startsWith(u8, href, "#")) {
        for (a.page.anchors) |q| if (std.ascii.eqlIgnoreCase(q.name, href[1..])) {
            d.view_top = @intFromFloat(@max(q.y - 12, 0));
        };
        return;
    }
    if (std.mem.startsWith(u8, href, "https://") or std.mem.startsWith(u8, href, "http://")) {
        const s = try a.frame.allocator().dupe(u8, href);
        const t = std.Thread.spawn(.{}, browse, .{ a.gpa, a.io, try a.gpa.dupe(u8, s) }) catch return a.say(true, "Cannot open the browser", .{});
        t.detach();
        return a.say(false, "Opening {s}", .{s});
    }
    if (std.mem.findScalar(u8, href, ':') != null) return a.say(false, "{s}", .{href});
    const al = a.frame.allocator();
    const bare = std.Uri.percentDecodeInPlace(try al.dupe(u8, href[0 .. std.mem.findAny(u8, href, "?#") orelse href.len]));
    const full = if (bare.len > 0 and bare[0] == '/') try std.fs.path.join(al, &.{ a.root, bare }) else try std.fs.path.resolve(al, &.{ std.fs.path.dirname(d.path orelse a.root) orelse a.root, bare });
    const st = Io.Dir.cwd().statFile(a.io, full, .{}) catch return a.say(true, "{s} is not there", .{bare});
    if (st.kind == .directory) {
        try a.tree.reveal(full);
        try a.tree.setOpen(full, true);
        _ = try a.refreshTree();
        a.set.side_open = true;
        a.side = .files;
        return;
    }
    try a.openPath(full);
}

fn browse(gpa: Allocator, io: Io, url: []u8) void {
    defer gpa.free(url);
    const r = std.process.run(gpa, io, .{ .argv = &.{ "xdg-open", url }, .stdout_limit = .limited(1 << 16), .stderr_limit = .limited(1 << 16) }) catch return;
    gpa.free(r.stdout);
    gpa.free(r.stderr);
}

test "Markdown blocks" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const b = try markdown(al,
        \\# Title *x*
        \\
        \\Some **bold** text, `code`
        \\and a [link](a.md "t"). snake_case_name
        \\
        \\- one
        \\  - two
        \\- [x] three
        \\
        \\1. first
        \\2. second
        \\
        \\| a | b |
        \\|---|--:|
        \\| 1 | `x|y` |
        \\
        \\```py
        \\def f(): pass
        \\```
        \\> quoted
        \\
        \\![alt](pic.svg) ![badge](https://x.y/z.svg)
        \\
        \\Under
        \\-----
    );
    const kinds = [_]@FieldType(Block, "kind"){ .heading, .text, .text, .text, .text, .text, .text, .table, .code, .text, .text, .image, .heading };
    try t.expectEqual(kinds.len, b.len);
    for (kinds, b) |k, x| try t.expectEqual(k, x.kind);
    try t.expectEqualStrings("Title x", try plain(al, b[0].spans));
    try t.expect(b[0].spans[1].mark.italic);
    try t.expectEqualStrings("Some bold text, code and a link. snake_case_name", try plain(al, b[1].spans));
    try t.expectEqualStrings("a.md", b[1].spans[5].href);
    try t.expectEqual(2, b[3].indent);
    try t.expectEqualStrings("☑", b[4].marker);
    try t.expectEqualStrings("2.", b[6].marker);
    try t.expectEqual(Align.right, b[7].aligns[1]);
    try t.expectEqualStrings("x|y", b[7].rows[1].cells[1][0].text);
    try t.expectEqualStrings("def f(): pass", b[8].text);
    try t.expectEqual(1, b[9].quote);
    try t.expectEqualStrings("pic.svg", b[11].text);
    try t.expectEqual(2, b[12].level);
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

test "odd pages do no harm" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    for ([_][]const u8{ "", "<", "</", "<table><tr><td>", "<li>", "</ul></ol></b>", "<a href=", "&#x110000; &#0; &;", "|\n|-|", "```", "> > >", "[a](b", "![", "**", "`", "- ", "<!--", "---", "---\na: b\n---\n", "|a|\n|-|-|-|\n|1|2|3|4|", "\\", "* * *", "<h1>x" }) |s| {
        _ = try lay(al, try markdown(al, s), 20);
        _ = try lay(al, try html(al, s), 20);
    }
    // Anything at all, cut from these pieces.
    var r: std.Random.DefaultPrng = .init(7);
    const bits = [_][]const u8{ "<table>", "</table>", "<tr>", "<td>", "<th>", "</td>", "<b>", "</p>", "<p align=center>", "<pre>", "</pre>", "|", "-", "\n", "```", "> ", "- ", "1. ", "**", "_", "[", "](", ")", "`", "&amp;", "<img src='a.png'>", "word ", "é", "#", " ", "<svg>", "    ", "~~", "\\", "![" };
    for (0..3000) |_| {
        var s: std.ArrayList(u8) = .empty;
        for (0..r.random().uintLessThan(usize, 30)) |_| try s.appendSlice(al, bits[r.random().uintLessThan(usize, bits.len)]);
        _ = try lay(al, try markdown(al, s.items), 24);
        _ = try lay(al, try html(al, s.items), 24);
        _ = arena.reset(.retain_capacity);
    }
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
