//! Markdown and HTML as a page: read into blocks, then laid out with real
//! fonts for the preview, or in rows of cells for notebooks.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const canvas = @import("../screen/canvas.zig");
const files = @import("../project/files.zig");
const gui = @import("../screen/gui.zig");
const notebook = @import("../notebook/notebook.zig");
const pdf = @import("pdf.zig");
const pictures = @import("pictures.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const ui = @import("../ui/ui.zig");
const window = @import("../settings/window.zig");
const App = ui.App;
const Box = ui.Box;
const Color = canvas.Color;
const Doc = @import("../text/doc.zig").Doc;
const Rect = canvas.Rect;
const key = term.key;
const local = @import("markdown.zig").local;
const unescape = @import("markdown.zig").unescape;

pub const Alert = @import("blocks.zig").Alert;
const Align = @import("blocks.zig").Align;
pub const Block = @import("blocks.zig").Block;
pub const Mark = @import("blocks.zig").Mark;
pub const Span = @import("blocks.zig").Span;
pub const TableRow = @import("blocks.zig").TableRow;
pub const plain = @import("blocks.zig").plain;
pub const Row = @import("cells.zig").Row;
pub const drawRow = @import("cells.zig").drawRow;
pub const lay = @import("cells.zig").lay;
pub const rowWidth = @import("cells.zig").rowWidth;
pub const skipCols = @import("cells.zig").skipCols;
pub const attrOf = @import("html.zig").attrOf;
pub const sourceOf = @import("html.zig").sourceOf;
pub const entity = @import("html.zig").entity;
pub const html = @import("html.zig").html;
pub const htmlWith = @import("html.zig").htmlWith;
pub const nameOf = @import("html.zig").nameOf;
pub const widthOf = @import("html.zig").widthOf;
const Anchor = @import("layout.zig").Anchor;
const Layout = @import("layout.zig").Layout;
const Piece = @import("layout.zig").Piece;
const Code = @import("layout.zig").Code;
const Place = @import("layout.zig").Place;
const view = @import("view.zig");
const Match = view.Match;
const Sel = @import("../text/doc.zig").Sel;
const board = @import("layout.zig").board;

/// Read Markdown.
pub const markdown = @import("markdown.zig").read;
const markdownWith = @import("markdown.zig").readWith;

// ---- the preview -----------------------------------------------------------

pub const State = struct {
    arena: std.heap.ArenaAllocator,
    /// What the layout was made from.
    made: u64 = 0,
    pieces: []const Piece = &.{},
    links: []const []const u8 = &.{},
    anchors: []const Anchor = &.{},
    codes: []const Code = &.{},
    places: []const Place = &.{},
    /// Everything on the page as one text, which `sel` and `hits` are of.
    text: []const u8 = "",
    sel: Sel = .at(0),
    /// What a drag began with: a letter, a word or a paragraph.
    from: Sel = .at(0),
    grain: enum { letter, word, paragraph } = .letter,
    pressed: ?Act = null,
    hits: []const Match = &.{},
    hit: usize = 0,
    hits_of: u64 = 0,
    hits_arena: std.heap.ArenaAllocator,
    /// How far each piece of code was moved sideways.
    slides: std.AutoHashMapUnmanaged(usize, f32) = .empty,
    copied: ?usize = null,
    copied_until: i64 = 0,
    /// The file and version that this is of.
    uid: usize = 0,
    version: u64 = 0,
    /// Show this line of the source, so far below the top.
    goal: ?struct { line: f32, y: f32 } = null,
    /// Where the page was when it was opened from the text.
    came: ?usize = null,
    /// The line at the top of a view of the text beside this one, and where
    /// this was then.
    mate_line: f32 = -1,
    mate_top: usize = 0,
    height: f32 = 0,
    seen: f32 = 1,
    /// The PDF file that was drawn here last, and how large.
    of: u64 = 0,
    scale: f32 = 0,

    pub fn deinit(s: *State) void {
        s.slides.deinit(s.arena.child_allocator);
        s.hits_arena.deinit();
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
    const st = &a.p.page;
    const f = a.th;
    const size = @round(window.textSize(a) * 1.12);
    var h: std.hash.Wyhash = .init(d.uid);
    h.update(std.mem.asBytes(&d.version));
    h.update(std.mem.asBytes(&[_]f32{ body.x, body.w, body.h, size }));
    h.update(std.mem.asBytes(&[_]u32{ a.pics.done.load(.acquire), a.g.version, @intFromBool(a.set.web_images) }));
    h.update(std.mem.sliceAsBytes(&[_]Color{ f.bg, f.fg, f.accent }));
    const now = h.final();
    if (st.made == now) return;
    st.made = now;
    // Pictures that arrive and other sizes leave the same text at the top.
    const same = st.uid == d.uid;
    const keep: ?f32 = if (same and d.view_top > 0 and st.places.len > 2) view.lineAt(st, @floatFromInt(d.view_top)) else null;
    const unmoved = same and st.came == d.view_top;
    if (!same or st.version != d.version) st.sel = .at(0);
    if (!same) {
        st.slides.clearRetainingCapacity();
        st.copied = null;
        st.came = null;
        st.mate_line = -1;
    }
    st.uid = d.uid;
    st.version = d.version;
    _ = st.arena.reset(.retain_capacity);
    const al = st.arena.allocator();
    const kind = previewOf(d.name()) orelse .markdown;
    const text = d.buf.read(0, try al.alloc(u8, @min(d.buf.len(), 8 << 20)));
    const col = @min(body.w - 4 * size, size * 54);
    var l: Layout = .{ .a = a, .al = al, .dir = std.fs.path.dirname(d.path orelse a.root) orelse a.root, .size = size, .w = col, .x = @round(body.x + (body.w - col) / 2), .y = size * 1.6 };
    if (kind == .picture) {
        const k = pictures.kindOf(d.name()).?;
        const bytes = if (d.buf.len() > text.len) d.buf.read(0, try al.alloc(u8, @min(d.buf.len(), 48 << 20))) else text;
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
        const look: @import("blocks.zig").Look = .{ .web = a.set.web_images, .dark = a.th.dark };
        const blocks = if (kind == .html) try htmlWith(al, text, look) else try markdownWith(al, text, look);
        try l.places.append(al, .{ .line = 0, .y = 0 });
        var i: usize = 0;
        while (i < blocks.len) i += try l.block(blocks[i..], i == 0);
        if (blocks.len == 0) try l.add(.{ .r = .{ .x = l.x, .y = l.y, .w = l.w, .h = size * 1.6 }, .what = .{ .text = .{ .face = .slant, .size = size, .color = f.faint, .s = "Nothing to show yet" } } });
        l.y += size * 3;
    }
    st.pieces = l.out.items;
    st.anchors = l.anchors.items;
    st.height = l.y;
    if (kind != .picture) try l.places.append(al, .{ .line = @floatFromInt(@max(d.buf.lineCount(), 1)), .y = l.y });
    st.places = l.places.items;
    st.codes = l.codes.items;
    st.text = l.text.items;
    if (st.goal) |q| {
        d.view_top = @intFromFloat(@max(view.yOf(st, q.line) - q.y, 0));
        st.came = @min(d.view_top, @as(usize, @intFromFloat(@max(l.y - body.h, 0))));
        st.goal = null;
    } else if (keep) |q| {
        d.view_top = @intFromFloat(@max(@round(view.yOf(st, q)), 0));
        if (unmoved) st.came = d.view_top;
        st.mate_top = d.view_top;
    }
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

pub fn draw(a: *App, d: *Doc, b: Box) void {
    a.hit(b, .{ .page = .nothing });
    a.p.page.of = if (d.is_pdf) a.p.page.of else 0;
    if (!a.g.ready(a)) {
        _ = a.put(b.x + 2, b.y + 1, b.w - 4, a.th.dim, "This preview needs a font that Fontconfig can find. Escape shows the text.");
        return;
    }
    if (d.is_pdf) return pdf.draw(a, d, b);
    const body = a.px(b);
    build(a, d, body) catch return;
    const st = &a.p.page;
    st.seen = body.h;
    const most = @max(st.height - body.h, 0);
    d.view_top = @min(d.view_top, @as(usize, @intFromFloat(most)));
    const dy = body.y - @as(f32, @floatFromInt(d.view_top));
    a.g.lower(true);
    defer a.g.lower(false);
    a.g.clip = body;
    view.find(a, st);
    // Below the links, which are drawn later.
    for (st.codes, 0..) |c, i| {
        const y0 = @max(c.box.y + dy, body.y);
        const y1 = @min(c.box.bottom() + dy, body.bottom());
        if (y1 > y0) a.hitRect(.{ .x = c.box.x, .y = y0, .w = c.box.w, .h = y1 - y0 }, .{ .page = .{ .code = i } });
    }
    var link: usize = 0;
    for (st.pieces) |p| {
        var r = p.r;
        r.y += dy;
        const i = link;
        if (p.what == .link) link += 1;
        if (r.bottom() < body.y or r.y > body.bottom()) continue;
        a.g.clip = body;
        if (p.code) |c| {
            const q = &st.codes[c];
            const pad = (q.box.w - q.room) / 2;
            r.x -= view.slideOf(st, c);
            const inner: Rect = .{ .x = q.box.x + pad / 2, .y = body.y, .w = q.box.w - pad, .h = body.h };
            if (r.right() < inner.x or r.x > inner.right()) continue;
            a.g.clip = inner;
        }
        switch (p.what) {
            .shape => |s| a.g.shape(r, s.radius, s.color),
            .text => |t| {
                view.marks(a, st, p, r);
                if (t.s[0] == '\t') continue;
                const w = a.g.text(a, t.face, t.size, r, .left, t.color, t.s);
                if (t.strike) a.g.shape(.{ .x = r.x, .y = @round(r.y + r.h * 0.52), .w = w, .h = 1 }, 0, t.color);
            },
            .sym => |s| a.g.sym(a, s.s, r, r.w, s.color),
            .link => {
                const act: ui.Act = .{ .page = .{ .link = i } };
                if (a.hovered(act)) a.g.shape(.{ .x = r.x, .y = @round(if (r.h > a.p.page.seen / 4) r.bottom() - 2 else r.y + r.h * 0.82), .w = r.w, .h = 1 }, 0, a.th.accent);
                const y0 = @max(r.y, body.y);
                a.hitRect(.{ .x = r.x, .y = y0, .w = r.w, .h = @min(r.bottom(), body.bottom()) - y0 }, act);
            },
            .shot => |s| _ = notebook.show(a, s, r, body),
        }
    }
    a.g.clip = body;
    for (0..st.codes.len) |i| view.drawCode(a, st, i, dy, body);
    const cw = a.t.cw;
    a.addBar(.{ .of = .page }, .{ .x = body.right() - cw, .y = body.y, .w = cw, .h = body.h }, false, d.view_top, @intFromFloat(most), body.h / @max(st.height, 1));
    a.g.clip = gui.everywhere;
}

pub const Act = union(enum) { link: usize, code: usize, copy: usize, zoom_in, zoom_out, zoom_reset, fit, nothing };

pub fn wheel(a: *App, d: *Doc, up: bool, m: term.Mods) void {
    if (d.is_pdf) return pdf.wheel(a, d, up, m);
    slide(a, d, up, m.alt);
}
pub fn slide(a: *App, d: *Doc, up: bool, fast: bool) void {
    const n: usize = @intFromFloat(window.textSize(a) * @as(f32, if (fast) 30 else 4));
    if (up) d.view_top -|= n else d.view_top += n;
}

pub fn press(a: *App, d: *Doc, code: u21, mods: term.Mods) bool {
    if (d.is_pdf) return pdf.press(a, d, code, mods);
    if (!mods.none()) return false;
    // What was found stays marked, but is nothing to put away.
    if (code == key.escape and !a.p.page.sel.empty() and !a.p.find_open and view.rank(&a.p.page) == 0) {
        a.p.page.sel = .at(0);
        return true;
    }
    if (code == key.escape and a.p.find_open) return false;
    const line: usize = @intFromFloat(window.textSize(a) * 3);
    const page: usize = @intFromFloat(a.p.page.seen * 0.9);
    switch (code) {
        key.up => d.view_top -|= line,
        key.down => d.view_top += line,
        key.page_up => d.view_top -|= page,
        key.page_down => d.view_top += page,
        key.home => d.view_top = 0,
        key.end => d.view_top = @intFromFloat(@max(a.p.page.height, 0)),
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
        else => if (d.is_pdf) {
            if (s[0] == '+' or s[0] == '=') pdf.click(a, d, .zoom_in) else if (s[0] == '-') pdf.click(a, d, .zoom_out);
        } else a.say(false, "Press Escape to edit", .{}),
    }
}

/// Back to the text.
pub fn leave(a: *App, d: *Doc) void {
    if (d.is_pdf) return;
    if (d.binary) return a.say(false, "This picture has no text to show", .{});
    if (view.mate(a, d)) |v| return a.enter(v) catch {};
    view.back(a, d);
    d.view = .text;
    d.view_top = 0;
    if (a.p.find_open) a.research(false) catch {};
}

/// Show or hide the preview of the file in front.
pub fn toggle(a: *App) void {
    const d = a.file() orelse return;
    if (d.view == .preview) {
        // Beside its text it is not needed any more.
        if (view.mate(a, d) != null and !d.is_pdf) return a.closeTab(a.p, d);
        return leave(a, d);
    }
    if (d.image != null) return a.say(false, "This is the picture already", .{});
    if (previewOf(d.name()) == null and !std.mem.eql(u8, d.lang.name, "Markdown")) return a.say(false, "Markdown, HTML and pictures have a preview; {s} does not", .{d.name()});
    if (d.buf.len() > 8 << 20 and !d.binary) return a.say(true, "Too large for a preview", .{});
    view.come(a, d);
    d.view = .preview;
    a.focus = .code;
    if (a.p.find_open) a.research(false) catch {};
}

pub fn click(a: *App, x: Act) !void {
    a.focus = .code;
    if (a.file()) |d| if (d.is_pdf) return pdf.click(a, d, x);
    if (x != .link or x.link >= a.p.page.links.len) return;
    const href = a.p.page.links[x.link];
    const d = a.file() orelse return;
    if (std.mem.startsWith(u8, href, "#")) {
        for (a.p.page.anchors) |q| if (std.ascii.eqlIgnoreCase(q.name, href[1..])) {
            d.view_top = @intFromFloat(@max(q.y - 12, 0));
            break;
        };
        return;
    }
    if (std.mem.startsWith(u8, href, "https://") or std.mem.startsWith(u8, href, "http://")) {
        return openWeb(a, href);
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

/// Show an address in the browser.
pub fn openWeb(a: *App, url: []const u8) !void {
    const s = try a.frame.allocator().dupe(u8, url);
    const t = std.Thread.spawn(.{}, browse, .{ a.gpa, a.io, try a.gpa.dupe(u8, s) }) catch return a.say(true, "Cannot open the browser", .{});
    t.detach();
    return a.say(false, "Opening {s}", .{s});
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
