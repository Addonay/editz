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
    fn read(keep: Allocator, io: Io, home: []const u8) !Zed {
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();
        const a = scratch.allocator();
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
        for ([_]*[]const u8{ &z.ui_font, &z.code_font, &z.icons }) |s| s.* = try keep.dupe(u8, s.*);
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
    /// Where it is described, and as which one there.
    source: []const u8 = "",
    index: usize = 0,
    /// Icon files by what they are for; read when the theme is first used.
    maps: ?*Maps = null,

    const Maps = struct {
        /// Whole names, endings, and folders by name.
        stems: Map = .empty,
        suffixes: Map = .empty,
        folders: std.StringHashMapUnmanaged([2]?[]const u8) = .empty,
        file: ?[]const u8 = null,
        folder: [2]?[]const u8 = .{ null, null },
    };
    const Map = std.StringHashMapUnmanaged([]const u8);

    fn string(v: ?Value) ?[]const u8 {
        const x = v orelse return null;
        return if (x == .string) x.string else null;
    }
    fn get(v: ?Value, k: []const u8) ?Value {
        const x = v orelse return null;
        return if (x == .object) x.object.get(k) else null;
    }

    /// Read the icons, if that was not done yet. They live in `a`.
    pub fn load(t: *Theme, a: Allocator, io: Io) void {
        if (t.maps != null) return;
        const m = a.create(Maps) catch return;
        m.* = .{};
        t.maps = m;
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();
        const list_of = themesIn(scratch.allocator(), io, t.source) orelse return;
        if (t.index < list_of.len) t.fill(a, list_of[t.index]) catch {};
    }
    fn fill(t: *const Theme, a: Allocator, json: Value) !void {
        const m = t.maps.?;
        const icon = struct {
            /// Many names have the same icon, and share its path.
            paths: Map = .empty,
            fn of(own: *@This(), al: Allocator, v: ?Value) !?[]const u8 {
                const s = string(v) orelse return null;
                const e = try own.paths.getOrPut(al, s);
                if (!e.found_existing) {
                    e.key_ptr.* = try al.dupe(u8, s);
                    e.value_ptr.* = e.key_ptr.*;
                }
                return e.value_ptr.*;
            }
        };
        var icons: icon = .{};
        const files = get(json, "file_icons");
        m.file = try icons.of(a, get(get(files, "default"), "path"));
        for ([_][]const u8{ "file_stems", "file_suffixes" }, [_]*Map{ &m.stems, &m.suffixes }) |k, out| {
            const from = get(json, k) orelse continue;
            if (from != .object) continue;
            var it = from.object.iterator();
            while (it.next()) |e| {
                const kind = string(e.value_ptr.*) orelse continue;
                const path = try icons.of(a, get(get(files, kind), "path")) orelse m.file orelse continue;
                try out.put(a, try a.dupe(u8, e.key_ptr.*), path);
            }
        }
        const states = [_][]const u8{ "collapsed", "expanded" };
        for (states, &m.folder) |k, *out| out.* = try icons.of(a, get(get(json, "directory_icons"), k));
        const named = get(json, "named_directory_icons") orelse return;
        if (named != .object) return;
        var it = named.object.iterator();
        while (it.next()) |e| {
            var two = m.folder;
            for (states, &two) |k, *out| if (try icons.of(a, get(e.value_ptr.*, k))) |p| {
                out.* = p;
            };
            try m.folders.put(a, try a.dupe(u8, e.key_ptr.*), two);
        }
    }

    /// The icon file for a file name, relative to the theme's folder.
    pub fn file(t: *const Theme, name: []const u8) ?[]const u8 {
        const m = t.maps orelse return null;
        if (m.stems.get(name)) |p| return p;
        // Whole names are among the endings: `package.json` before `json`.
        if (m.suffixes.get(name)) |p| return p;
        // The longest ending first: `d.ts` before `ts`.
        var rest = name;
        while (std.mem.findScalar(u8, rest, '.')) |i| {
            rest = rest[i + 1 ..];
            if (m.suffixes.get(rest)) |p| return p;
        }
        return m.file;
    }
    pub fn folder(t: *const Theme, name: []const u8, open: bool) ?[]const u8 {
        const m = t.maps orelse return null;
        return (m.folders.get(name) orelse m.folder)[@intFromBool(open)];
    }
};

fn themesIn(a: Allocator, io: Io, path: []const u8) ?[]const Value {
    const src = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(8 << 20)) catch return null;
    const v = std.json.parseFromSliceLeaky(Value, a, plainJson(a, src) catch return null, .{ .duplicate_field_behavior = .use_last }) catch return null;
    const themes = Theme.get(v, "themes") orelse return null;
    return if (themes == .array) themes.array.items else null;
}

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
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.endsWith(u8, e.name, ".json")) continue;
        defer _ = scratch.reset(.free_all);
        const source = try std.fs.path.join(a, &.{ path, e.name });
        for (themesIn(scratch.allocator(), io, source) orelse continue, 0..) |t, i| {
            const name = Theme.string(Theme.get(t, "name")) orelse continue;
            try out.append(a, .{ .name = try a.dupe(u8, name), .dir = root, .source = source, .index = i });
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
        \\"file_stems":{"build.zig":"zb"},"file_suffixes":{"ts":"ts","d.ts":"dts","zig":"zig","turbo.zig":"dts"},
        \\"file_icons":{"zb":{"path":"1"},"ts":{"path":"2"},"dts":{"path":"3"},"zig":{"path":"4"},"default":{"path":"0"}}}
    , .{});
    var maps: Theme.Maps = .{};
    const t: Theme = .{ .name = "", .dir = "", .maps = &maps };
    try t.fill(arena.allocator(), v);
    const eq = std.testing.expectEqualStrings;
    try eq("1", t.file("build.zig").?);
    try eq("3", t.file("a.b.d.ts").?);
    try eq("4", t.file("main.zig").?);
    try eq("3", t.file("turbo.zig").?);
    try eq("0", t.file("what").?);
    try eq("se", t.folder("src", true).?);
    try eq("c", t.folder("lib", false).?);
}
