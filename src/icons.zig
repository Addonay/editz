//! A single texture for the small file and status icons. Use the user's
//! Catppuccin Zig theme when installed, with self-contained SVG fallbacks.
const std = @import("std");
const z = @import("zer0");
const gpu = @import("gpu");
const eql = std.mem.eql;
const path = std.fs.path;
const side = 40;
const count = std.enums.values(Icon).len;
pub const texture_id = 1;

pub const Icon = enum {
    file,
    folder,
    open,
    src,
    src_open,
    tests,
    settings,
    zig,
    build,
    zon,
    git,
    readme,
    markdown,
    python,
    json,
    rust,
    js,
    ts,
    c,
    close,
    search,
    tree,
    panel,
    gear,
    dot,

    pub fn of(name: []const u8, directory: bool, expanded: bool) Icon {
        if (directory) {
            if (eql(u8, name, "src")) return if (expanded) .src_open else .src;
            if (expanded) return .open;
            if (eql(u8, name, "tests")) return .tests;
            if (eql(u8, name, "settings")) return .settings;
            return .folder;
        }
        if (eql(u8, name, "build.zig")) return .build;
        if (eql(u8, name, "README.md")) return .readme;
        if (std.mem.startsWith(u8, name, ".git")) return .git;
        const ext = path.extension(name);
        for ([_]struct { []const u8, Icon }{
            .{ ".zig", .zig },   .{ ".zon", .zon }, .{ ".py", .python }, .{ ".md", .markdown },
            .{ ".json", .json }, .{ ".rs", .rust }, .{ ".js", .js },     .{ ".ts", .ts },
            .{ ".c", .c },
        }) |pair| if (eql(u8, ext, pair[0])) return pair[1];
        return .file;
    }

    fn themeName(i: Icon) ?[]const u8 {
        return switch (i) {
            .file => "_file",
            .folder => "_folder",
            .open => "_folder_open",
            .src => "folder_src",
            .src_open => "folder_src_open",
            .tests => "folder_tests",
            .settings => "folder_config",
            .build => "zig-build",
            .zon => "zig-package",
            .js => "javascript",
            .ts => "typescript",
            .close, .search, .tree, .panel, .gear, .dot => null,
            else => @tagName(i),
        };
    }

    fn shape(i: Icon) []const u8 {
        return switch (i) {
            .folder, .src, .tests, .settings => "M2 5H10L12 8H22V20H2Z",
            .open, .src_open => "M2 19V5H10L12 8H20V11M2 19L5 11H23L20 19Z",
            .zig, .build, .zon => "M4 3H20L8 19H19M6 6H14L2 22L9 18M22 2L16 6M15 16H20",
            .close => "M6 6L18 18M6 18L18 6",
            .tree => "M5 2V19H10M5 7H10M10 4H19V10H10ZM10 16H19V22H10Z",
            .search => "M17 17L22 22M18 10A8 8 0 1 1 2 10A8 8 0 0 1 18 10Z",
            .panel => "M3 3H21V21H3ZM15 3V21",
            .gear => "M9 5L10 2H14L15 5L18 6L21 6L22 10L20 12L22 15L20 19L17 18L15 20L14 22H10L9 19L6 18L3 19L1 15L4 12L2 9L4 5L7 6ZM16 12A4 4 0 1 1 8 12A4 4 0 0 1 16 12Z",
            .dot => "M12 12h.1",
            .readme => "M12 11V17M12 7V8M22 12A10 10 0 1 1 2 12A10 10 0 0 1 22 12Z",
            .git => "M12 2L22 12L12 22L2 12ZM8 6L16 14M12 10V17",
            else => "M5 2H14L19 7V22H5ZM14 2V8H19M8 13H16M8 17H14",
        };
    }

    fn draw(i: Icon, a: std.mem.Allocator, io: std.Io, home: ?[]const u8) !z.svg.Pixmap {
        if (home) |h| if (i.themeName()) |name| {
            const p = try std.fmt.allocPrint(a, "{s}/.local/share/zed/extensions/installed/catppuccin-zig-icons/icons/latte/{s}.svg", .{ h, name });
            defer a.free(p);
            if (std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(128 << 10))) |svg| {
                defer a.free(svg);
                if (render(a, svg)) |pix| return pix else |_| {}
            } else |_| {}
        };
        const color: []const u8 = switch (i) {
            .zig, .build, .dot => "efa001",
            .tree => "61afef",
            .zon => "98c379",
            .readme, .markdown => "56b6c2",
            .git, .rust => "e5734a",
            .close => "60656c",
            else => "858a96",
        };
        var buf: [512]u8 = undefined;
        const svg = try std.fmt.bufPrint(&buf,
            \\<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><path fill="none" stroke="#{s}" stroke-width="{d}" stroke-linecap="round" stroke-linejoin="round" d="{s}"/></svg>
        , .{ color, @as(u8, if (i == .dot) 10 else 2), i.shape() });
        return render(a, svg);
    }

    fn render(a: std.mem.Allocator, bytes: []const u8) !z.svg.Pixmap {
        const svg = try z.svg.parse(a, bytes, &.{});
        defer svg.deinit();
        return z.svg.renderAlloc(a, svg, .{ .width = side });
    }

    pub fn uv(i: Icon) z.Rect {
        return .init(@as(f32, @floatFromInt(@backingInt(i))) / @as(f32, count), 0, 1.0 / @as(f32, count), 1);
    }
};

pub const Atlas = struct {
    image: gpu.Image,
    view: gpu.View,

    pub fn init(dev: *gpu.Device, init_data: std.process.Init) !Atlas {
        const a = init_data.gpa;
        const pixels = try a.alloc(u8, count * side * side * 4);
        defer a.free(pixels);
        @memset(pixels, 0);
        for (std.enums.values(Icon), 0..) |ic, n| {
            var pix = try ic.draw(a, init_data.io, init_data.environ_map.get("HOME"));
            defer pix.deinit(a);
            for (0..@min(pix.height, side)) |y| {
                const offset = (y * count + n) * side * 4;
                @memcpy(pixels[offset..][0 .. side * 4], pix.data[y * side * 4 ..][0 .. side * 4]);
            }
        }
        const image = try dev.createImage(.{ .width = side * count, .height = side, .format = .rgba8, .data = &.{pixels} });
        errdefer dev.destroy(image);
        return .{ .image = image, .view = try dev.createView(.{ .texture = .{ .image = image } }) };
    }

    pub fn deinit(atlas: Atlas, dev: *gpu.Device) void {
        dev.destroy(atlas.view);
        dev.destroy(atlas.image);
    }
};
