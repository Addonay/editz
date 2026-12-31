//! Documentation as text in the fonts of the window.
const std = @import("std");
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Color = canvas.Color;
const Rect = canvas.Rect;

/// Text with a little Markdown, laid out in pixels.
pub const Flow = struct {
    /// How far to the right anything goes.
    far: f32 = 0,
    a: *App,
    r: Rect,
    y: f32,
    size: f32,
    dry: bool,
    fg: Color,
    dim: Color,

    /// Heights of lines, and the room between blocks, in font sizes. They are
    /// those of Zed's pop-ups.
    pub const line = 1.46;
    const code_line = 1.6;
    const between = 0.29;
    const around_code = 0.8;
    const above_heading = 1.15;

    fn text(f: *Flow, face: gui.FaceName, x: f32, w: f32, h: f32, color: Color, s: []const u8) void {
        if (!f.dry) _ = f.a.g.text(f.a, face, f.size, .{ .x = x, .y = f.y, .w = w + f.size, .h = h }, .left, color, s);
    }

    pub fn code(f: *Flow, lang: *const syntax.Lang, src: []const u8) void {
        const a = f.a;
        const h = @round(f.size * code_line);
        const cw = a.g.width(.code, f.size, "0");
        const cols: usize = @intFromFloat(@max(@floor(f.r.w / cw), 8));
        var state: syntax.State = .{};
        const kinds = a.frame.allocator().alloc(syntax.Kind, doc_mod.lex_limit) catch return;
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, src, "\n "), '\n');
        while (it.next()) |l0| {
            const l = l0[0..@min(l0.len, doc_mod.lex_limit)];
            state = syntax.line(lang, state, l, kinds);
            var col: usize = 0;
            var i: usize = 0;
            while (i < l.len) {
                // One colour at a time.
                var j = i;
                var n: usize = 0;
                while (j < l.len and (j == i or kinds[j] == kinds[i]) and col + n < cols) {
                    j += term.decodeChar(l[j..]).len;
                    n += 1;
                }
                if (n == 0) {
                    f.y += h;
                    col = 2;
                    continue;
                }
                const style = a.codeStyle(kinds[i]);
                f.far = @max(f.far, f.r.x + cw * @as(f32, @floatFromInt(col + n)));
                f.text(if (style.italic) .italic else .code, f.r.x + cw * @as(f32, @floatFromInt(col)), cw * @as(f32, @floatFromInt(n)), h, style.fg, l[i..j]);
                col += n;
                i = j;
            }
            f.y += h;
        }
    }

    pub fn prose(f: *Flow, s: []const u8, indent: f32, face0: gui.FaceName) void {
        const a = f.a;
        const h = @round(f.size * line);
        var x = f.r.x + indent;
        var face = face0;
        var i: usize = 0;
        var mono = false;
        var link = false;
        while (i < s.len) {
            if (s[i] == '`') {
                mono = !mono;
                i += 1;
                continue;
            }
            if (!mono) {
                if (std.mem.startsWith(u8, s[i..], "**")) {
                    face = if (face == .bold) .ui else .bold;
                    i += 2;
                    continue;
                }
                if (s[i] == '\\' and i + 1 < s.len and std.ascii.isPrint(s[i + 1]) and !std.ascii.isAlphanumeric(s[i + 1])) i += 1 //
                else if (s[i] == '[' and std.mem.find(u8, s[i..], "](") != null) {
                    link = true;
                    i += 1;
                    continue;
                } else if (link and std.mem.startsWith(u8, s[i..], "](")) {
                    link = false;
                    i = (std.mem.findScalarPos(u8, s, i, ')') orelse s.len - 1) + 1;
                    continue;
                }
            }
            // A word, with the space after it.
            var j = i + term.decodeChar(s[i..]).len;
            while (j < s.len and s[j - 1] != ' ' and s[j] != '`' and !(!mono and (std.mem.startsWith(u8, s[j..], "**") or s[j] == '[' or (link and s[j] == ']') or s[j] == '\\'))) j += term.decodeChar(s[j..]).len;
            var word = s[i..j];
            const fc: gui.FaceName = if (mono) .code else face;
            var w = a.g.width(fc, f.size, word);
            const bare = a.g.width(fc, f.size, std.mem.trimEnd(u8, word, " "));
            if (x + bare > f.r.right() and x > f.r.x + indent) {
                f.y += h;
                x = f.r.x + indent;
            }
            if (bare > f.r.w - indent) {
                // Longer than a whole line.
                const n = @max(a.g.faces.getPtrConst(fc).fit(f.size, word, f.r.w - indent), term.decodeChar(word).len);
                word = word[0..n];
                j = i + n;
                w = a.g.width(fc, f.size, word);
            }
            f.text(fc, x, w, h, f.fg, word);
            if (link and !f.dry) a.g.shape(.{ .x = x, .y = @round(f.y + h * 0.86), .w = if (j < s.len and s[j] == ']') bare else w, .h = 1 }, 0, f.fg);
            f.far = @max(f.far, x + bare);
            x += w;
            i = j;
        }
        f.y += h;
    }

    pub const most_columns = 12;
    /// The cells of a row such as `| a | b |`.
    pub fn cells(l: []const u8, out: *[most_columns][]const u8) usize {
        const t = std.mem.trim(u8, l, " \r");
        var n: usize = 0;
        var i: usize = 1;
        var from: usize = 1;
        while (i <= t.len and n < out.len) : (i += 1) {
            if (i < t.len and (t[i] != '|' or t[i - 1] == '\\')) continue;
            if (i < t.len or std.mem.trim(u8, t[@min(from, t.len)..], " ").len > 0) {
                out[n] = std.mem.trim(u8, t[@min(from, t.len)..i], " ");
                n += 1;
            }
            from = i + 1;
        }
        return n;
    }
    /// `s` begins with the line below the names of the columns.
    pub fn ruled(s: []const u8) bool {
        const l = std.mem.trim(u8, s[0 .. std.mem.findScalar(u8, s, '\n') orelse s.len], " \r");
        return l.len > 2 and l[0] == '|' and std.mem.findScalar(u8, l, '-') != null and std.mem.findNone(u8, l, "|-: ") == null;
    }
    /// A table with lines around its cells.
    fn table(f: *Flow, src: []const u8) void {
        const a = f.a;
        const al = a.frame.allocator();
        const u = window.unit(a);
        const px = @round(6 * u);
        const py = @round(f.size * 0.13);
        const Row = struct { c: [most_columns][]const u8, n: usize };
        var list: std.ArrayList(Row) = .empty;
        var it = std.mem.splitScalar(u8, src, '\n');
        var i: usize = 0;
        while (it.next()) |l| : (i += 1) {
            if (i == 1) continue;
            var r: Row = .{ .c = undefined, .n = 0 };
            r.n = cells(l, &r.c);
            if (r.n > 0) list.append(al, r) catch return;
        }
        if (list.items.len == 0) return;
        const n = list.items[0].n;
        var wide: [most_columns]f32 = @splat(2 * px);
        var sum: f32 = 1;
        for (0..n) |k| {
            for (list.items, 0..) |r, j| if (k < r.n) {
                var probe: Flow = .{ .a = a, .r = .{ .x = 0, .y = 0, .w = 1e6, .h = 0 }, .y = 0, .size = f.size, .dry = true, .fg = f.fg, .dim = f.dim };
                probe.prose(r.c[k], 0, if (j == 0) .bold else .ui);
                wide[k] = @max(wide[k], @ceil(probe.far) + 2 * px + 2);
            };
            sum += wide[k];
        }
        // Too wide: the wide columns give, and their text goes on below.
        if (sum > f.r.w) {
            const fair = f.r.w / @as(f32, @floatFromInt(n));
            var fixed: f32 = 0;
            var loose: f32 = 0;
            for (wide[0..n]) |w| if (w <= fair) {
                fixed += w;
            } else {
                loose += w;
            };
            for (wide[0..n]) |*w| if (w.* > fair) {
                w.* = @floor(w.* * @max(f.r.w - 1 - fixed, fair) / loose);
            };
            sum = 1;
            for (wide[0..n]) |w| sum += w;
        }
        f.far = @max(f.far, f.r.x + sum);
        const keep = f.r;
        const far = f.far;
        const dry = f.dry;
        defer {
            f.r = keep;
            f.far = far;
            f.dry = dry;
        }
        var tall = al.alloc(f32, list.items.len) catch return;
        var total: f32 = 1;
        const top = f.y;
        f.dry = true;
        for (list.items, 0..) |r, j| {
            tall[j] = 0;
            var x = keep.x;
            for (0..@min(n, r.n)) |k| {
                f.y = 0;
                f.r = .{ .x = x + px, .y = 0, .w = wide[k] - 2 * px, .h = 0 };
                f.prose(r.c[k], 0, if (j == 0) .bold else .ui);
                tall[j] = @max(tall[j], f.y);
                x += wide[k];
            }
            tall[j] += 2 * py;
            total += tall[j];
        }
        if (!dry) {
            a.g.box(.{ .x = keep.x, .y = top, .w = sum, .h = total }, 6 * u, a.th.border, a.th.pop);
            var x = keep.x;
            for (wide[0..n -| 1]) |w| {
                x += w;
                a.g.shape(.{ .x = x, .y = top, .w = 1, .h = total }, 0, a.th.border);
            }
            f.dry = false;
            var y = top;
            for (list.items, 0..) |r, j| {
                if (j > 0) a.g.shape(.{ .x = keep.x, .y = y, .w = sum, .h = 1 }, 0, a.th.border);
                x = keep.x;
                for (0..@min(n, r.n)) |k| {
                    f.y = y + py;
                    f.r = .{ .x = x + px, .y = 0, .w = wide[k] - 2 * px, .h = 0 };
                    f.prose(r.c[k], 0, if (j == 0) .bold else .ui);
                    x += wide[k];
                }
                y += tall[j];
            }
        }
        f.y = top + total;
    }

    pub fn markdown(f: *Flow, s: []const u8, lang0: *const syntax.Lang) void {
        var it = std.mem.splitScalar(u8, s, '\n');
        // What the last block wants below it; the larger of two rooms counts.
        var below: ?f32 = null;
        var para: std.ArrayList(u8) = .empty;
        const al = f.a.frame.allocator();
        while (true) {
            const l0 = it.next();
            const l = std.mem.trimEnd(u8, l0 orelse "", " \r");
            const t = std.mem.trimStart(u8, l, " ");
            const fence = std.mem.startsWith(u8, t, "```");
            const head = std.mem.startsWith(u8, t, "#") and std.mem.findScalar(u8, t[0..@min(t.len, 7)], ' ') != null;
            const item = std.mem.startsWith(u8, t, "- ") or std.mem.startsWith(u8, t, "* ");
            const rule = t.len >= 3 and std.mem.findNone(u8, t, "-") == null;
            const grid = t.len > 1 and t[0] == '|' and ruled(it.rest());
            if (para.items.len > 0 and (t.len == 0 or fence or head or item or rule or grid)) {
                if (below) |b| f.y += f.size * @max(b, between);
                f.prose(para.items, 0, .ui);
                para = .empty;
                below = between;
            }
            if (l0 == null) return;
            if (t.len == 0) continue;
            if (!fence and !head and !item and !rule and !grid) {
                if (para.items.len > 0) para.append(al, ' ') catch return;
                para.appendSlice(al, t) catch return;
                continue;
            }
            if (below) |b| f.y += @round(f.size * @max(b, @as(f32, if (fence) around_code else if (head) above_heading else between)));
            below = if (fence) around_code else between;
            if (grid) {
                const from = @intFromPtr(l0.?.ptr) - @intFromPtr(s.ptr);
                var end = from + l0.?.len;
                while (it.peek()) |q| {
                    if (!std.mem.startsWith(u8, std.mem.trimStart(u8, q, " "), "|")) break;
                    end = @intFromPtr(q.ptr) - @intFromPtr(s.ptr) + q.len;
                    _ = it.next();
                }
                f.table(s[from..end]);
            } else if (fence) {
                const start = it.index orelse return;
                var end = start;
                while (it.next()) |q| {
                    if (std.mem.startsWith(u8, std.mem.trimStart(u8, q, " "), "```")) break;
                    end = it.index orelse s.len;
                }
                f.code(langOf(t[3..]) orelse lang0, s[start..end]);
            } else if (head) {
                f.prose(std.mem.trimStart(u8, t, "# "), 0, .bold);
            } else if (item) {
                if (!f.dry) _ = f.a.g.text(f.a, .ui, f.size, .{ .x = f.r.x + f.size * 0.75, .y = f.y, .w = f.size, .h = @round(f.size * line) }, .left, f.fg, "•");
                f.prose(t[2..], f.size * 1.6, .ui);
            } else {
                if (!f.dry) f.a.g.shape(.{ .x = f.r.x, .y = f.y + f.size * 0.3, .w = f.r.w, .h = 1 }, 0, f.a.th.border);
                f.y += f.size * 0.7;
            }
        }
    }
};

fn langOf(name: []const u8) ?*const syntax.Lang {
    for (&syntax.langs) |*l| {
        if (name.len > 0 and (std.ascii.eqlIgnoreCase(l.name, name) or std.mem.eql(u8, lsp.languageId(l.name, ""), name))) return l;
        for (l.files) |e| if (e.len > 1 and e[0] == '.' and std.mem.eql(u8, e[1..], name)) return l;
    }
    return null;
}
