//! File icons from icon themes in Zed's format, and what else is worth
//! knowing from Zed's own settings.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// JSON as Zed and VS Code write it: with comments and trailing commas.
/// Returns plain JSON of the same length.
pub fn plainJson(gpa: Allocator, src: []const u8) ![]u8 {
    const out = try gpa.dupe(u8, src);
    var i: usize = 0;
    var comma: ?usize = null;
    while (i < out.len) switch (out[i]) {
        '"' => {
            comma = null;
            i += 1;
            while (i < out.len and out[i] != '"') i += if (out[i] == '\\') 2 else 1;
            i += 1;
        },
        '/' => if (i + 1 < out.len and out[i + 1] == '/') {
            while (i < out.len and out[i] != '\n') : (i += 1) out[i] = ' ';
        } else if (i + 1 < out.len and out[i + 1] == '*') {
            const end = if (std.mem.findPos(u8, out, i + 2, "*/")) |e| e + 2 else out.len;
            for (out[i..end]) |*c| if (c.* != '\n') {
                c.* = ' ';
            };
            i = end;
        } else {
            i += 1;
        },
        ',' => {
            comma = i;
            i += 1;
        },
        ']', '}' => {
            if (comma) |c| out[c] = ' ';
            comma = null;
            i += 1;
        },
        ' ', '\t', '\r', '\n' => i += 1,
        else => {
            comma = null;
            i += 1;
        },
    };
    return out;
}

/// The names in Zed's settings that make good defaults here.
pub const Zed = struct {
    ui_font: []const u8 = "",
    code_font: []const u8 = "",
    icons: []const u8 = "",
    ui_weight: ?f64 = null,
    code_weight: ?f64 = null,
    /// Times the font size.
    line_height: ?f64 = null,

    /// Strings live in `a`.
    pub fn load(a: Allocator, io: Io, home: []const u8) Zed {
        return read(a, io, home) catch .{};
    }
    fn read(a: Allocator, io: Io, home: []const u8) !Zed {
        const path = try std.fs.path.join(a, &.{ home, ".config/zed/settings.json" });
        const src = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 << 20));
        const v = try std.json.parseFromSliceLeaky(Value, a, try plainJson(a, src), .{ .duplicate_field_behavior = .use_last });
        if (v != .object) return .{};
        var z: Zed = .{};
        if (v.object.get("ui_font_family")) |x| if (x == .string) {
            z.ui_font = x.string;
        };
        if (v.object.get("buffer_font_family")) |x| if (x == .string) {
            z.code_font = x.string;
        };
        z.ui_weight = number(v.object.get("ui_font_weight"));
        z.code_weight = number(v.object.get("buffer_font_weight"));
        if (v.object.get("buffer_line_height")) |x| z.line_height = switch (x) {
            .string => |s| if (std.mem.eql(u8, s, "standard")) 1.3 else if (std.mem.eql(u8, s, "comfortable")) 1.618 else null,
            .object => |o| number(o.get("custom")),
            else => null,
        };
        if (v.object.get("icon_theme")) |x| switch (x) {
            .string => |s| z.icons = s,
            .object => |o| {
                const mode = if (o.get("mode")) |m| (if (m == .string) m.string else "dark") else "dark";
                if (o.get(if (std.mem.eql(u8, mode, "light")) "light" else "dark")) |s| if (s == .string) {
                    z.icons = s.string;
                };
            },
            else => {},
        };
        return z;
    }
    fn number(v: ?Value) ?f64 {
        return switch (v orelse return null) {
            .integer => |n| @floatFromInt(n),
            .float => |f| if (std.math.isFinite(f)) f else null,
            else => null,
        };
    }
};

pub const Theme = struct {
    name: []const u8,
    dir: []const u8,
    json: Value,

    fn lookup(t: *const Theme, map: []const u8, k: []const u8) ?Value {
        const m = t.json.object.get(map) orelse return null;
        return if (m == .object) m.object.get(k) else null;
    }
    fn string(v: ?Value) ?[]const u8 {
        const x = v orelse return null;
        return if (x == .string) x.string else null;
    }

    /// The icon file for a file name, relative to the theme's folder.
    pub fn file(t: *const Theme, name: []const u8) ?[]const u8 {
        const kind = t.kindOf(name) orelse "default";
        const v = t.lookup("file_icons", kind) orelse t.lookup("file_icons", "default") orelse return null;
        return if (v == .object) string(v.object.get("path")) else null;
    }
    fn kindOf(t: *const Theme, name: []const u8) ?[]const u8 {
        if (string(t.lookup("file_stems", name))) |k| return k;
        // The longest ending first: `d.ts` before `ts`.
        var rest = name;
        while (std.mem.findScalar(u8, rest, '.')) |i| {
            rest = rest[i + 1 ..];
            if (string(t.lookup("file_suffixes", rest))) |k| return k;
        }
        return string(t.lookup("file_suffixes", name));
    }
    pub fn folder(t: *const Theme, name: []const u8, open: bool) ?[]const u8 {
        const state = if (open) "expanded" else "collapsed";
        if (t.lookup("named_directory_icons", name)) |v| if (v == .object) if (string(v.object.get(state))) |s| return s;
        return string(t.lookup("directory_icons", state));
    }
};

/// Icon themes of Zed's installed extensions, and of `extra`.
pub fn list(a: Allocator, io: Io, home: ?[]const u8, extra: ?[]const u8, out: *std.ArrayList(Theme)) !void {
    if (home) |h| {
        const root = try std.fs.path.join(a, &.{ h, ".local/share/zed/extensions/installed" });
        if (Io.Dir.cwd().openDir(io, root, .{ .iterate = true })) |dir_| {
            var dir = dir_;
            defer dir.close(io);
            var it = dir.iterate();
            while (it.next(io) catch null) |e| try addExtension(a, io, try std.fs.path.join(a, &.{ root, e.name }), out);
        } else |_| {}
    }
    if (extra) |x| try addExtension(a, io, x, out);
    std.mem.sort(Theme, out.items, {}, struct {
        fn less(_: void, x: Theme, y: Theme) bool {
            return std.ascii.lessThanIgnoreCase(x.name, y.name);
        }
    }.less);
}

fn addExtension(a: Allocator, io: Io, root: []const u8, out: *std.ArrayList(Theme)) !void {
    const path = try std.fs.path.join(a, &.{ root, "icon_themes" });
    var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.endsWith(u8, e.name, ".json")) continue;
        const src = dir.readFileAlloc(io, e.name, a, .limited(8 << 20)) catch continue;
        const v = std.json.parseFromSliceLeaky(Value, a, try plainJson(a, src), .{ .duplicate_field_behavior = .use_last }) catch continue;
        if (v != .object) continue;
        const themes = v.object.get("themes") orelse continue;
        if (themes != .array) continue;
        for (themes.array.items) |t| {
            if (t != .object) continue;
            const name = Theme.string(t.object.get("name")) orelse continue;
            try out.append(a, .{ .name = name, .dir = root, .json = t });
        }
    }
}

test "comments and commas" {
    const t = std.testing;
    const s = try plainJson(t.allocator, "{ // a \"b\"\n \"x\": [1, 2, /* , */ ], \"u\": \"//,}\", }");
    defer t.allocator.free(s);
    const v = try std.json.parseFromSlice(Value, t.allocator, s, .{});
    defer v.deinit();
    try t.expectEqual(2, v.value.object.get("x").?.array.items.len);
    try t.expectEqualStrings("//,}", v.value.object.get("u").?.string);
    for ([_][]const u8{ "\"", "\"\\", "/", "/*", "//" }) |bad| t.allocator.free(try plainJson(t.allocator, bad));
}

test "icon lookup" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const v = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"directory_icons":{"collapsed":"c","expanded":"e"},"named_directory_icons":{"src":{"collapsed":"sc","expanded":"se"}},
        \\"file_stems":{"build.zig":"zb"},"file_suffixes":{"ts":"ts","d.ts":"dts","zig":"zig"},
        \\"file_icons":{"zb":{"path":"1"},"ts":{"path":"2"},"dts":{"path":"3"},"zig":{"path":"4"},"default":{"path":"0"}}}
    , .{});
    const t: Theme = .{ .name = "", .dir = "", .json = v };
    const eq = std.testing.expectEqualStrings;
    try eq("1", t.file("build.zig").?);
    try eq("3", t.file("a.b.d.ts").?);
    try eq("4", t.file("main.zig").?);
    try eq("0", t.file("what").?);
    try eq("se", t.folder("src", true).?);
    try eq("c", t.folder("lib", false).?);
}
