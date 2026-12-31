//! More windows of this program, and an entry for it among the desktop's apps.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Env = std.process.Environ.Map;
const projects = @import("../project/projects.zig");

/// The desktop finds the entry and the icon of a window by this name.
pub const app_id = "dev.editz.Editz";

/// From assets/icons, by build.zig.
pub const Icon = struct { side: u16, png: []const u8 };
pub const icons = icons: {
    const sides = [_]u16{ 16, 32, 48, 64, 128, 256, 512 };
    var out: [sides.len]Icon = undefined;
    for (sides, &out) |side, *x| x.* = .{ .side = side, .png = @embedFile(std.fmt.comptimePrint("icon-{d}", .{side})) };
    break :icons out;
};

/// Windows open maximized. This is how large one is when that is undone, in
/// points; after the first time, as large as the last one was; see `load`.
pub const default_size: Size = .{ .width = 1360, .height = 796 };
pub const smallest: Size = .{ .width = 360, .height = 240 };

pub const Size = struct { width: f32, height: f32, maximized: bool = true };

/// The size of the window that was closed last.
pub fn load(io: Io, al: Allocator, state: []const u8) Size {
    const path = std.fs.path.join(al, &.{ state, "window.json" }) catch return default_size;
    const s = Io.Dir.cwd().readFileAlloc(io, path, al, .limited(4096)) catch return default_size;
    const got = std.json.parseFromSliceLeaky(Size, al, s, .{ .ignore_unknown_fields = true }) catch return default_size;
    return .{
        .width = std.math.clamp(got.width, smallest.width, 16384),
        .height = std.math.clamp(got.height, smallest.height, 16384),
        .maximized = got.maximized,
    };
}
pub fn save(io: Io, gpa: Allocator, state: []const u8, size: Size) !void {
    const path = try std.fs.path.join(gpa, &.{ state, "window.json" });
    defer gpa.free(path);
    const s = try std.json.Stringify.valueAlloc(gpa, size, .{});
    defer gpa.free(s);
    try @import("../settings/settings.zig").replaceFile(gpa, io, path, s);
}

/// This program, also after a newer one took its place on disk.
pub fn self(io: Io, al: Allocator) ![]const u8 {
    const path = try std.process.executablePathAlloc(io, al);
    const gone = " (deleted)";
    return if (std.mem.endsWith(u8, path, gone)) path[0 .. path.len - gone.len] else path;
}

/// Open a window that stays when this program ends.
pub fn open(io: Io, al: Allocator, args: []const []const u8) !void {
    const argv = try std.mem.concat(al, []const u8, &.{ &.{ "setsid", "-f" }, &.{try self(io, al)}, args });
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    const end = try child.wait(io);
    if (end != .exited or end.exited != 0) return error.NotStarted;
}

/// The project that was open last. An app that is started from the desktop
/// is in the home folder, which is no project.
pub fn latest(io: Io, al: Allocator, state: []const u8) ?[]const u8 {
    const path = std.fs.path.join(al, &.{ state, "projects.json" }) catch return null;
    for (projects.load(al, io, path)) |p| {
        const st = Io.Dir.cwd().statFile(io, p.path, .{}) catch continue;
        if (st.kind == .directory) return p.path;
    }
    return null;
}

/// Quoted for the Exec line of a desktop entry.
fn quoted(al: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.append(al, '"');
    for (s) |c| switch (c) {
        // The file's own escapes are undone first, then those of the line.
        '\\' => try out.appendSlice(al, "\\\\\\\\"),
        '"', '`', '$' => try out.appendSlice(al, &.{ '\\', '\\', c }),
        '%' => try out.appendSlice(al, "%%"),
        else => try out.append(al, c),
    };
    try out.append(al, '"');
    return out.items;
}

/// The files of an installed copy.
const Places = struct {
    exe: []const u8,
    entry: []const u8,
    theme: []const u8,
    icons: [icons.len][]const u8,

    fn init(al: Allocator, env: *const Env) !Places {
        const home = env.get("HOME") orelse return error.NoHomeFolder;
        // One that is not a whole path does not count, as the desktops have it.
        const data = if (env.get("XDG_DATA_HOME")) |d| if (std.fs.path.isAbsolute(d)) d else null else null;
        const share = data orelse try std.fs.path.join(al, &.{ home, ".local/share" });
        var p: Places = .{
            .exe = try std.fs.path.join(al, &.{ home, ".local/bin/editz" }),
            .entry = try std.fs.path.join(al, &.{ share, "applications", app_id ++ ".desktop" }),
            .theme = try std.fs.path.join(al, &.{ share, "icons/hicolor" }),
            .icons = undefined,
        };
        for (icons, &p.icons) |x, *to| to.* = try std.fmt.allocPrint(al, "{s}/icons/hicolor/{d}x{d}/apps/" ++ app_id ++ ".png", .{ share, x.side, x.side });
        return p;
    }
    /// Desktops that keep lists of these files look again. For icons they only
    /// notice a change of the outermost folder.
    fn tell(p: *const Places, io: Io) void {
        Io.Dir.cwd().setTimestampsNow(io, p.theme, .{}) catch {};
        const dir = std.fs.path.dirname(p.entry) orelse return;
        var child = std.process.spawn(io, .{ .argv = &.{ "update-desktop-database", "-q", dir }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch return;
        _ = child.wait(io) catch {};
    }
};

/// Copy the program to ~/.local/bin and add it to the desktop's apps. Returns
/// where the program and its entry are.
pub fn install(io: Io, al: Allocator, env: *const Env) ![2][]const u8 {
    const to: Places = try .init(al, env);
    const own = try self(io, al);
    if (!std.mem.eql(u8, own, to.exe)) {
        const cwd = Io.Dir.cwd();
        try cwd.createDirPath(io, std.fs.path.dirname(to.exe).?);
        try cwd.copyFile(own, cwd, to.exe, io, .{});
    }
    try show(io, al, &to);
    return .{ to.exe, to.entry };
}
fn show(io: Io, al: Allocator, to: *const Places) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(io, std.fs.path.dirname(to.entry).?);
    for (icons, to.icons) |x, path| {
        try cwd.createDirPath(io, std.fs.path.dirname(path).?);
        try cwd.writeFile(io, .{ .sub_path = path, .data = x.png });
    }
    try cwd.writeFile(io, .{ .sub_path = to.entry, .data = try entryFor(al, to.exe, to.icons[icons.len - 2]) });
    to.tell(io);
}
/// The folder of programs may not be where the desktop looks for them, and it
/// may not know of a new icon until the next login. So both are whole paths.
fn entryFor(al: Allocator, exe: []const u8, picture: []const u8) ![]const u8 {
    const named = try std.mem.replaceOwned(u8, al, @embedFile("editz.desktop"), "\nIcon=" ++ app_id ++ "\n", try std.fmt.allocPrint(al, "\nIcon={s}\n", .{picture}));
    const whole = try std.mem.replaceOwned(u8, al, named, "\nExec=editz ", try std.fmt.allocPrint(al, "\nExec={s} ", .{try quoted(al, exe)}));
    return std.mem.replaceOwned(u8, al, whole, "\nTryExec=editz\n", try std.fmt.allocPrint(al, "\nTryExec={s}\n", .{exe}));
}

/// After an update: the entry and the icon may be newer as well.
pub fn refresh(io: Io, al: Allocator, env: *const Env) !void {
    const to: Places = try .init(al, env);
    if (!std.mem.eql(u8, try self(io, al), to.exe)) return;
    Io.Dir.cwd().access(io, to.entry, .{}) catch return;
    try show(io, al, &to);
}

/// Take away what `install` wrote. Settings and the like stay.
pub fn uninstall(io: Io, al: Allocator, env: *const Env) !void {
    const p: Places = try .init(al, env);
    for ([_][]const u8{ p.exe, p.entry } ++ p.icons) |path| Io.Dir.cwd().deleteFile(io, path) catch |e| if (e != error.FileNotFound) return e;
    p.tell(io);
}

test "desktop entry" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    try t.expectEqualStrings("\"/home/a b/x\"", try quoted(al, "/home/a b/x"));
    const s = try entryFor(al, "/home/a b/editz", "/icons/x.png");
    try t.expect(std.mem.find(u8, s, "\nExec=\"/home/a b/editz\" -- %F\n") != null);
    try t.expect(std.mem.find(u8, s, "\nTryExec=/home/a b/editz\n") != null);
    try t.expect(std.mem.find(u8, s, "\nIcon=/icons/x.png\n") != null);
    try t.expectEqualStrings("\"/100%%/\\\\$x\"", try quoted(al, "/100%/$x"));
}
