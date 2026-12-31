//! Colours: the built-in themes, themes read from Zed's theme files, and the
//! full palette the window is drawn with.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const canvas = @import("canvas.zig");
const syntax = @import("../syntax/syntax.zig");
const Color = canvas.Color;

/// What a theme decides, and what can be changed one by one.
pub const Role = enum { background, foreground, accent, cursor, selection, match, panel, current_line, line_number, variable, comment, string, escape, number, keyword, type, function, constant, property, punctuation, heading, hint };
pub const role_count = @typeInfo(Role).@"enum".field_names.len;
pub const Colors = std.EnumArray(Role, ?Color);

pub fn roleTitle(r: Role) []const u8 {
    return switch (r) {
        .background => "Background",
        .foreground => "Text",
        .accent => "Accent",
        .cursor => "Cursor",
        .selection => "Selection",
        .match => "Search match",
        .panel => "Sidebar",
        .current_line => "Current line",
        .line_number => "Line numbers",
        .variable => "Variables",
        .comment => "Comments",
        .string => "Strings",
        .escape => "Escapes",
        .number => "Numbers",
        .keyword => "Keywords",
        .type => "Types",
        .function => "Functions",
        .constant => "Constants",
        .property => "Properties",
        .punctuation => "Punctuation",
        .heading => "Headings",
        .hint => "Inlay hints",
    };
}

pub const Spec = struct {
    name: []const u8,
    from: []const u8 = "",
    dark: bool = true,
    /// Below 1, what is behind the window shines through, blurred.
    opacity: f32 = 1,
    /// Unset colours are worked out from the others. With no background at
    /// all, the terminal's own colours are used.
    colors: Colors = .initFill(null),
    /// Of brackets, from the outermost inwards, when the theme names any.
    brackets: []const Color = &.{},
    tree: Tree = .{},
    /// Menus and pop-ups, and the lines around them.
    pop: ?Color = null,
    border: ?Color = null,
    picked: ?Color = null,
    /// Of errors, warnings, information and hints.
    marks: [4]Mark = @splat(.{}),
};

/// What a kind of problem looks like: its text, and the card that tells of it.
const Mark = struct { ink: ?Color = null, back: ?Color = null, edge: ?Color = null };

/// Colours of the names in the sidebar, when the theme has its own.
const Tree = struct { name: ?Color = null, ring: ?Color = null, created: ?Color = null, modified: ?Color = null, deleted: ?Color = null, ignored: ?Color = null };

/// The colours that Zed gives to brackets when a theme names none: the same
/// thirteen, made to stand out from the background and from their neighbours.
const dark_brackets = [syntax.levels]u24{ 0x0090ff, 0xbdee63, 0x9757d0, 0xffc53d, 0x466ce7, 0xf76b15, 0x6567e3, 0xe54d2e, 0x00a2c7, 0xd6409f, 0x46a758, 0x978365, 0x29a383 };
const light_brackets = [syntax.levels]u24{ 0x0090ff, 0xf76b15, 0x3e63dd, 0xe8af17, 0x5b5bd6, 0x99c737, 0x8e4ec6, 0x46a758, 0xd6409f, 0x29a383, 0xe54d2e, 0x00a2c7, 0x978365 };

pub const terminal_name = "Plain";
pub const default_name = "One Dark Pro Glass";
pub const light_name = "One Light";
/// Zed has 0.87 here, of which little can be seen on a dark desktop.
const glassy = 0.78;

/// In the order of `Role`, without the hints.
const Built = struct { []const u8, bool, [role_count - 1]u24 };
const built = [_]Built{
    // Values from github.com/kussumma/one-dark-pro-max, translucent ones flattened.
    .{ default_name, true, .{ 0x080909, 0xabb2bf, 0x61afef, 0x74ade8, 0x20242c, 0x3e3022, 0x080909, 0x080909, 0x495162, 0xe15687, 0x7f838c, 0x98c379, 0x56b6c2, 0xd19a66, 0xc678dd, 0xe5c07b, 0x61afef, 0xd19a66, 0xe15687, 0xabb2bf, 0xd07277 } },
    .{ "One Dark", true, .{ 0x282c34, 0xabb2bf, 0x61afef, 0x528bff, 0x3e4451, 0x5a4b35, 0x21252b, 0x2c313c, 0x4b5263, 0xe06c75, 0x7f848e, 0x98c379, 0x56b6c2, 0xd19a66, 0xc678dd, 0xe5c07b, 0x61afef, 0xd19a66, 0xe06c75, 0xabb2bf, 0xe06c75 } },
    .{ "Catppuccin Mocha", true, .{ 0x1e1e2e, 0xcdd6f4, 0xcba6f7, 0xf5e0dc, 0x45475a, 0x5a5040, 0x181825, 0x2a2b3c, 0x6c7086, 0xcdd6f4, 0x9399b2, 0xa6e3a1, 0xf5c2e7, 0xfab387, 0xcba6f7, 0xf9e2af, 0x89b4fa, 0xfab387, 0xb4befe, 0x9399b2, 0xf38ba8 } },
    .{ "Tokyo Night", true, .{ 0x1a1b26, 0xc0caf5, 0x7aa2f7, 0xc0caf5, 0x283457, 0x3d4b7a, 0x16161e, 0x1f2231, 0x4a5178, 0xc0caf5, 0x6b75a3, 0x9ece6a, 0x89ddff, 0xff9e64, 0xbb9af7, 0x2ac3de, 0x7aa2f7, 0xff9e64, 0x73daca, 0x89ddff, 0x7aa2f7 } },
    .{ "Gruvbox Dark", true, .{ 0x282828, 0xebdbb2, 0xfe8019, 0xebdbb2, 0x504945, 0x6b5320, 0x1d2021, 0x32302f, 0x7c6f64, 0xebdbb2, 0x928374, 0xb8bb26, 0xfe8019, 0xd3869b, 0xfb4934, 0xfabd2f, 0x8ec07c, 0xd3869b, 0x83a598, 0xa89984, 0xb8bb26 } },
    .{ "Nord", true, .{ 0x2e3440, 0xd8dee9, 0x88c0d0, 0xd8dee9, 0x434c5e, 0x5c5a4c, 0x292e39, 0x353c4a, 0x616e88, 0xd8dee9, 0x7b88a1, 0xa3be8c, 0xebcb8b, 0xb48ead, 0x81a1c1, 0x8fbcbb, 0x88c0d0, 0xb48ead, 0xd8dee9, 0xaab4c5, 0x88c0d0 } },
    .{ "Dracula", true, .{ 0x282a36, 0xf8f8f2, 0xbd93f9, 0xf8f8f2, 0x44475a, 0x5f5a3a, 0x21222c, 0x2f313e, 0x6272a4, 0xf8f8f2, 0x7484b8, 0xf1fa8c, 0xff79c6, 0xbd93f9, 0xff79c6, 0x8be9fd, 0x50fa7b, 0xbd93f9, 0xf8f8f2, 0xc8c8c4, 0xbd93f9 } },
    .{ "Rosé Pine", true, .{ 0x191724, 0xe0def4, 0xc4a7e7, 0xe0def4, 0x403d52, 0x54443c, 0x1f1d2e, 0x21202e, 0x6e6a86, 0xe0def4, 0x7f7a99, 0xf6c177, 0x9ccfd8, 0xebbcba, 0x3e8fb0, 0x9ccfd8, 0xebbcba, 0xeb6f92, 0xc4a7e7, 0x908caa, 0xc4a7e7 } },
    .{ "GitHub Light", false, .{ 0xffffff, 0x1f2328, 0x0969da, 0x1f2328, 0xcfe3ff, 0xffe48f, 0xf6f8fa, 0xf3f5f8, 0x8c959f, 0x1f2328, 0x6e7781, 0x0a3069, 0x0550ae, 0x0550ae, 0xcf222e, 0x953800, 0x8250df, 0x0550ae, 0x0550ae, 0x1f2328, 0x0550ae } },
    .{ "One Light", false, .{ 0xfafafa, 0x383a42, 0x4078f2, 0x526fff, 0xdbe2f4, 0xf3e2b5, 0xf0f0f1, 0xf2f2f3, 0x9d9d9f, 0xe45649, 0x8e9097, 0x50a14f, 0x0184bc, 0x986801, 0xa626a4, 0xc18401, 0x4078f2, 0x986801, 0xe45649, 0x383a42, 0xe45649 } },
    .{ "Catppuccin Latte", false, .{ 0xeff1f5, 0x4c4f69, 0x8839ef, 0xdc8a78, 0xccd0da, 0xecd9ad, 0xe6e9ef, 0xe6e9ef, 0x9ca0b0, 0x4c4f69, 0x7c7f93, 0x40a02b, 0xea76cb, 0xfe640b, 0x8839ef, 0xdf8e1d, 0x1e66f5, 0xfe640b, 0x7287fd, 0x7c7f93, 0xd20f39 } },
};

/// How much is left of a theme's colour for inlay hints. Most are as strong as
/// comments, but hints are not part of the text. A colour from the settings is
/// used as it is.
const hint_strength = 0.5;

pub fn addBuiltin(a: Allocator, out: *std.ArrayList(Spec)) !void {
    for (built) |b| {
        var s: Spec = .{ .name = b[0], .dark = b[1] };
        for (b[2], 0..) |c, i| s.colors.set(@fromBackingInt(@intCast(i)), .hex(c));
        if (std.mem.eql(u8, s.name, default_name)) {
            s.colors.set(.hint, s.colors.get(.background).?.mix(.hex(0x788ca6), hint_strength));
            s.opacity = glassy;
            s.pop = .hex(0x080909);
            s.border = .hex(0x212121);
            s.picked = .hex(0x2c313a);
            s.marks = .{
                .{ .ink = .hex(0xc24038), .back = .hex(0x250f0e), .edge = .hex(0xa03237) },
                .{ .ink = .hex(0xd19a66), .back = .hex(0x332d00), .edge = .hex(0x89734d) },
                .{},
                .{ .ink = .hex(0x788ca6), .back = .hex(0x001d33), .edge = .hex(0x013b64) },
            };
            s.tree = .{ .name = .hex(0xb5b3ad), .ring = .hex(0x2870bd), .created = .hex(0xa5e075), .modified = .hex(0xe5c07b), .deleted = .hex(0xff616e), .ignored = .hex(0x636b78) };
        }
        try out.append(a, s);
    }
    try out.append(a, .{ .name = terminal_name });
}

/// Every theme in the JSON files of `dir`, in Zed's format. Files that cannot
/// be read are left out.
pub fn addFolder(a: Allocator, io: Io, dir_path: []const u8, from: []const u8, out: *std.ArrayList(Spec)) !void {
    var dir = Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    // Parsed files take many times the room of what is kept of them.
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.endsWith(u8, e.name, ".json")) continue;
        defer _ = scratch.reset(.{ .retain_with_limit = 1 << 20 });
        const s = dir.readFileAlloc(io, e.name, scratch.allocator(), .limited(4 << 20)) catch continue;
        addZed(a, scratch.allocator(), s, from, out) catch |err| if (err == error.OutOfMemory) return err;
    }
}

/// Themes from installed Zed extensions.
pub fn addZedExtensions(a: Allocator, io: Io, home: []const u8, out: *std.ArrayList(Spec)) !void {
    const base = try std.fs.path.join(a, &.{ home, ".local/share/zed/extensions/installed" });
    var dir = Io.Dir.openDirAbsolute(io, base, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| try addFolder(a, io, try std.fs.path.join(a, &.{ base, e.name, "themes" }), "From Zed", out);
}

const Value = std.json.Value;

fn text(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

/// What stays is made in `a`, everything else in `scratch`.
fn addZed(a: Allocator, scratch: Allocator, json: []const u8, from: []const u8, out: *std.ArrayList(Spec)) !void {
    const root = try std.json.parseFromSliceLeaky(Value, scratch, json, .{});
    if (root != .object) return;
    const list = root.object.get("themes") orelse return;
    if (list != .array) return;
    next: for (list.array.items) |t| {
        if (t != .object) continue;
        const name = text(t.object.get("name")) orelse continue;
        for (out.items) |x| if (std.mem.eql(u8, x.name, name)) continue :next;
        const style = t.object.get("style") orelse continue;
        if (style != .object) continue;
        const st = style.object;
        var s: Spec = .{ .name = try a.dupe(u8, name), .from = from, .dark = !std.mem.eql(u8, text(t.object.get("appearance")) orelse "dark", "light") };
        const bg = (first(st, &.{ "editor.background", "background" }, null) orelse continue).alpha(1);
        s.colors.set(.background, bg);
        if (!std.mem.eql(u8, text(st.get("background.appearance")) orelse "opaque", "opaque")) if (first(st, &.{"background"}, null)) |c| {
            s.opacity = @as(f32, @floatFromInt(c.a)) / 255;
        };
        s.colors.set(.foreground, first(st, &.{ "editor.foreground", "text" }, bg));
        s.colors.set(.match, first(st, &.{"search.match_background"}, bg));
        s.colors.set(.panel, first(st, &.{ "panel.background", "surface.background" }, bg));
        s.colors.set(.current_line, first(st, &.{"editor.active_line.background"}, bg));
        s.colors.set(.line_number, first(st, &.{"editor.line_number"}, bg));
        s.colors.set(.accent, first(st, &.{ "text.accent", "icon.accent" }, bg));
        if (first(st, &.{"hint"}, bg)) |x| s.colors.set(.hint, bg.mix(x, hint_strength));
        s.tree = .{
            .name = first(st, &.{"text.muted"}, bg),
            .ring = first(st, &.{"panel.focused_border"}, bg),
            .created = first(st, &.{"created"}, bg),
            .modified = first(st, &.{"modified"}, bg),
            .deleted = first(st, &.{"deleted"}, bg),
            .ignored = first(st, &.{"ignored"}, bg),
        };
        s.pop = first(st, &.{ "elevated_surface.background", "surface.background" }, bg);
        s.border = first(st, &.{"border"}, bg);
        s.picked = first(st, &.{ "ghost_element.selected", "element.selected" }, s.pop orelse bg);
        inline for ([_][]const u8{ "error", "warning", "info", "hint" }, &s.marks) |k, *m| m.* = .{
            .ink = first(st, &.{k}, bg),
            .back = first(st, &.{k ++ ".background"}, bg),
            .edge = first(st, &.{k ++ ".border"}, bg),
        };
        if (st.get("accents")) |list_of| if (list_of == .array) {
            var own: std.ArrayList(Color) = .empty;
            for (list_of.array.items) |x| if (text(x)) |q| if (parse(q)) |c| try own.append(a, bg.over(c));
            s.brackets = own.items;
        };
        if (st.get("players")) |p| if (p == .array and p.array.items.len > 0 and p.array.items[0] == .object) {
            const you = p.array.items[0].object;
            s.colors.set(.cursor, first(you, &.{"cursor"}, bg));
            s.colors.set(.selection, first(you, &.{"selection"}, bg));
            if (s.colors.get(.accent) == null) s.colors.set(.accent, s.colors.get(.cursor));
        };
        if (st.get("syntax")) |x| if (x == .object) {
            const names = .{ .variable = "variable", .comment = "comment", .string = "string", .escape = "string.escape", .number = "number", .keyword = "keyword", .type = "type", .function = "function", .constant = "constant", .property = "property", .punctuation = "punctuation", .heading = "title" };
            inline for (@typeInfo(@TypeOf(names)).@"struct".field_names) |f| if (x.object.get(@field(names, f))) |v| if (v == .object) {
                s.colors.set(@field(Role, f), first(v.object, &.{"color"}, bg));
            };
        };
        try out.append(a, s);
    }
}

/// The first of these keys that holds a colour, laid over `bg`.
fn first(o: std.json.ObjectMap, keys: []const []const u8, bg: ?Color) ?Color {
    for (keys) |k| if (text(o.get(k))) |s| if (parse(s)) |c| return if (bg) |b| b.over(c) else c;
    return null;
}

/// `#rgb`, `#rrggbb` or `#rrggbbaa`; the # may be missing.
pub fn parse(s: []const u8) ?Color {
    const h = if (s.len > 0 and s[0] == '#') s[1..] else s;
    for (h) |c| if (!std.ascii.isHex(c)) return null;
    const v = std.fmt.parseInt(u32, h, 16) catch return null;
    return switch (h.len) {
        3 => .hex(@intCast((v >> 8) * 0x110000 + ((v >> 4) & 15) * 0x1100 + (v & 15) * 0x11)),
        6 => .hex(@intCast(v)),
        8 => blk: {
            var c: Color = .hex(@intCast(v >> 8));
            c.a = @truncate(v);
            break :blk c;
        },
        else => null,
    };
}

pub fn toHsl(c: Color) [3]f32 {
    const r = @as(f32, @floatFromInt(c.r)) / 255;
    const g = @as(f32, @floatFromInt(c.g)) / 255;
    const b = @as(f32, @floatFromInt(c.b)) / 255;
    const hi = @max(r, g, b);
    const lo = @min(r, g, b);
    const d = hi - lo;
    const l = (hi + lo) / 2;
    if (d == 0) return .{ 0, 0, l };
    const h = if (hi == r) @mod((g - b) / d, 6) else if (hi == g) (b - r) / d + 2 else (r - g) / d + 4;
    return .{ h / 6, d / (1 - @abs(2 * l - 1)), l };
}

pub fn fromHsl(v: [3]f32) Color {
    const c = (1 - @abs(2 * v[2] - 1)) * v[1];
    var out: [3]u8 = undefined;
    for (&out, [_]f32{ 0, 4, 2 }) |*o, shift| {
        const k = @abs(@mod(v[0] * 6 + shift, 6) - 3) - 1;
        const x = (std.math.clamp(k, 0, 1) - 0.5) * c + v[2];
        o.* = @intFromFloat(std.math.clamp(x, 0, 1) * 255 + 0.5);
    }
    return .{ .r = out[0], .g = out[1], .b = out[2] };
}

/// WCAG contrast ratio, 1 to 21.
pub fn contrast(a: Color, b: Color) f32 {
    const x = light(a);
    const y = light(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}
fn light(c: Color) f32 {
    var sum: f32 = 0;
    for ([_]u8{ c.r, c.g, c.b }, [_]f32{ 0.2126, 0.7152, 0.0722 }) |v, w| {
        const x = @as(f32, @floatFromInt(v)) / 255;
        sum += w * (if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4));
    }
    return sum;
}

/// What the terminal said about its own colours.
pub const Base = struct { background: Color, foreground: ?Color, cursor: ?Color };

pub const Theme = struct {
    dark: bool,
    /// What is drawn right on the window must let the light through.
    glass: bool,
    bg: Color,
    fg: Color,
    dim: Color,
    faint: Color,
    ghost: Color,
    card: Color,
    hover: Color,
    active: Color,
    line: Color,
    number: Color,
    selection: Color,
    match: Color,
    pop: Color,
    border: Color,
    /// Behind the chosen row of a list that pops up.
    picked: Color,
    accent: Color,
    cursor: Color,
    warn: Color,
    failure: Color,
    good: Color,
    /// The cards of errors, warnings, information and hints.
    marks: [4]struct { ink: Color, back: Color, edge: Color },
    /// Names in the sidebar, and the ring around the chosen one.
    tree: struct { name: Color, ring: Color, created: Color, modified: Color, deleted: Color, ignored: Color },
    kinds: [@typeInfo(syntax.Kind).@"enum".field_names.len]Color,
    /// The colour each role ended up with.
    roles: std.EnumArray(Role, Color),

    pub fn init(base: Base, spec: Spec, own_background: bool, changed: Colors, rainbow: bool, lift: bool, glass: bool) Theme {
        var c = spec.colors;
        for (std.enums.values(Role)) |r| if (changed.get(r)) |x| c.set(r, x);
        const plain = spec.colors.get(.background) == null;
        const bg = if (own_background) c.get(.background) orelse base.background else base.background;
        const dark = bg.luminance() < 0.5;
        const own_fg: ?Color = if (plain) base.foreground else null;
        const fg = c.get(.foreground) orelse own_fg orelse if (dark) Color.hex(0xe6e6ec) else Color.hex(0x24242a);
        const own_accent: ?Color = if (plain) (if (base.cursor) |x| (if (x.saturation() > 0.35) x else null) else null) else null;
        const accent = c.get(.accent) orelse own_accent orelse if (dark) Color.hex(0x5b9dff) else Color.hex(0x2563eb);
        const raised = bg.mix(fg, if (dark) 0.075 else 0.035);
        const chosen = c.get(.panel) orelse raised;
        // Some themes give the sidebar the colour of the editor.
        const card = if (lift and std.meta.eql(chosen, bg)) raised else chosen;
        const black = bg.luminance() < 0.06;
        var th: Theme = .{
            .dark = dark,
            .glass = glass,
            .bg = bg,
            .fg = fg,
            .dim = bg.mix(fg, 0.76),
            .faint = bg.mix(fg, 0.54),
            .ghost = bg.mix(fg, 0.2),
            .card = card,
            .hover = if (glass and !lift) fg.alpha(0.06) else card.mix(fg, 0.07),
            .active = if (glass and !lift) fg.alpha(0.12) else card.mix(fg, if (dark) 0.15 else 0.1),
            .line = c.get(.current_line) orelse bg.mix(fg, if (dark) 0.09 else 0.05),
            .number = c.get(.line_number) orelse bg.mix(fg, 0.38),
            .selection = c.get(.selection) orelse bg.mix(accent, if (dark) 0.42 else 0.22),
            .match = c.get(.match) orelse bg.mix(.hex(0xf5c542), if (dark) 0.34 else 0.45),
            .pop = spec.pop orelse bg.mix(fg, if (black) 0.085 else if (dark) 0.05 else 0.02),
            .border = spec.border orelse bg.mix(fg, if (dark) 0.14 else 0.16),
            .picked = undefined,
            .accent = accent,
            .cursor = c.get(.cursor) orelse accent,
            .warn = spec.marks[1].ink orelse if (dark) .hex(0xe5c07b) else .hex(0xa66a00),
            .failure = spec.marks[0].ink orelse if (dark) .hex(0xf0616d) else .hex(0xcf222e),
            .good = if (dark) .hex(0x4fb866) else .hex(0x1a7f37),
            .marks = undefined,
            .tree = undefined,
            .kinds = undefined,
            .roles = undefined,
        };
        const picked = spec.picked orelse th.pop;
        // Some themes leave this out as well, or can hardly be told apart.
        th.picked = if (contrast(picked, th.pop) < 1.08) th.pop.mix(fg, if (dark) 0.16 else 0.1) else picked;
        for (&th.marks, spec.marks, [_]Color{ th.failure, th.warn, accent, bg.mix(fg, 0.5) }) |*m, own, usual| {
            const ink = own.ink orelse usual;
            const back = own.back orelse bg.mix(ink, 0.12);
            m.* = .{
                .ink = ink,
                // Some themes leave the colour out by making it that of the editor.
                .back = if (std.meta.eql(back, bg)) bg.mix(ink, 0.12) else back,
                .edge = own.edge orelse bg.mix(ink, 0.5),
            };
        }
        th.tree = .{
            .name = spec.tree.name orelse th.dim,
            .ring = spec.tree.ring orelse accent,
            .created = spec.tree.created orelse th.good,
            .modified = spec.tree.modified orelse th.warn,
            .deleted = spec.tree.deleted orelse th.failure,
            .ignored = spec.tree.ignored orelse th.faint,
        };
        const fallback: [12]u24 = if (dark)
            .{ 0, 0x6b7285, 0xa5cf7f, 0x62cbdc, 0xf0a870, 0xbf95f9, 0x62cbdc, 0x74aeff, 0xf0a870, 0xa9bfe0, 0x8c93a8, 0x74aeff }
        else
            .{ 0, 0x858b98, 0x3d7a1e, 0x08758a, 0xb0551a, 0x8432c4, 0x08758a, 0x2050c0, 0xb0551a, 0x3a5680, 0x6a7080, 0x2050c0 };
        for (std.enums.values(Role)) |r| th.roles.set(r, switch (r) {
            .background => bg,
            .foreground => fg,
            .accent => accent,
            .cursor => th.cursor,
            .selection => th.selection,
            .match => th.match,
            .panel => card,
            .current_line => th.line,
            .line_number => th.number,
            .variable => c.get(r) orelse fg,
            .hint => c.get(r) orelse bg.mix(fg, 0.5 * hint_strength),
            else => c.get(r) orelse Color.hex(fallback[@backingInt(r) - @backingInt(Role.variable)]),
        });
        for (&th.kinds, 0..) |*out, i| out.* = switch (@as(syntax.Kind, @fromBackingInt(@intCast(i)))) {
            .text => fg,
            .comment => th.roles.get(.comment),
            .string => th.roles.get(.string),
            .escape => th.roles.get(.escape),
            .number => th.roles.get(.number),
            .keyword => th.roles.get(.keyword),
            .type => th.roles.get(.type),
            .func => th.roles.get(.function),
            .constant => th.roles.get(.constant),
            .property => th.roles.get(.property),
            .punct => th.roles.get(.punctuation),
            .heading => th.roles.get(.heading),
            .variable => th.roles.get(.variable),
            else => |k| blk: {
                if (!rainbow) break :blk th.roles.get(.punctuation);
                const n = @backingInt(k) - @backingInt(syntax.Kind.bracket1);
                if (spec.brackets.len > 0) break :blk spec.brackets[n % spec.brackets.len];
                break :blk .hex((if (dark) dark_brackets else light_brackets)[n]);
            },
        };
        return th;
    }
};

test "colours survive a round trip" {
    const eq = std.testing.expectEqual;
    for ([_]u24{ 0x000000, 0xffffff, 0xe15687, 0x61afef, 0x98c379, 0x7f7f7f, 0xff0078 }) |h| {
        const c = fromHsl(toHsl(.hex(h)));
        const want: Color = .hex(h);
        for ([_]u8{ c.r, c.g, c.b }, [_]u8{ want.r, want.g, want.b }) |x, y| try std.testing.expect(@abs(@as(i32, x) - y) <= 1);
    }
    try eq(Color.hex(0xaabbcc), parse("#abc").?);
    try eq(@as(u8, 0x44), parse("#d19a6644").?.a);
    try eq(null, parse("#zzzzzz"));
    try eq(null, parse("+12345"));
    try std.testing.expect(contrast(.hex(0), .hex(0xffffff)) > 20.9);
}

test "a Zed theme" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var out: std.ArrayList(Spec) = .empty;
    try addZed(arena.allocator(), arena.allocator(),
        \\{"themes":[{"name":"T","appearance":"dark","style":{"background.appearance":"blurred","background":"#08090980","editor.background":"#08090900","editor.foreground":"#abb2bf",
        \\"elevated_surface.background":"#101010","error":"#ff0000","error.background":"#ff000080","players":[{"cursor":"#74ade8ff","selection":"#ffffff80"}],"syntax":{"keyword":{"color":"#c678dd"},"type":{"color":null}}}},{"name":3}]}
    , "x", &out);
    try std.testing.expectEqual(1, out.items.len);
    const c = out.items[0].colors;
    try std.testing.expectEqual(@as(f32, 128) / 255, out.items[0].opacity);
    try std.testing.expectEqual(Color.hex(0x080909), c.get(.background).?);
    try std.testing.expectEqual(Color.hex(0xc678dd), c.get(.keyword).?);
    try std.testing.expectEqual(null, c.get(.type));
    try std.testing.expectEqual(Color.hex(0x101010), out.items[0].pop.?);
    try std.testing.expectEqual(Color.hex(0xff0000), out.items[0].marks[0].ink.?);
    try std.testing.expect(out.items[0].marks[0].back.?.r > 120 and out.items[0].marks[1].ink == null);
    try std.testing.expect(c.get(.selection).?.a == 255 and c.get(.selection).?.r > 120);
}
