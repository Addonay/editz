//! A window of its own: Ghostty, set up so that all keys arrive here, and an
//! entry for it among the desktop's apps.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Env = std.process.Environ.Map;
const projects = @import("../project/projects.zig");

/// The desktop finds the icon of a window by this name.
pub const app_id = "dev.editz.Editz";
const icon = @embedFile("icon.svg");

/// Colours and fonts stay those of the user's Ghostty.
const options = [_][]const u8{
    "--class=" ++ app_id,
    "--gtk-single-instance=false",
    "--keybind=clear",
    "--shell-integration=none",
    "--confirm-close-surface=false",
    "--wait-after-command=false",
    "--window-show-tab-bar=never",
    "--window-width=150",
    "--window-height=42",
    "-e",
};

/// This program, also after a newer one took its place on disk.
pub fn self(io: Io, al: Allocator) ![]const u8 {
    const path = try std.process.executablePathAlloc(io, al);
    const gone = " (deleted)";
    return if (std.mem.endsWith(u8, path, gone)) path[0 .. path.len - gone.len] else path;
}

pub fn command(io: Io, al: Allocator, env: *const Env, args: []const []const u8) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(al, if (env.get("GHOSTTY_BIN_DIR")) |d| try std.fs.path.join(al, &.{ d, "ghostty" }) else "ghostty");
    try argv.appendSlice(al, &options);
    try argv.append(al, try self(io, al));
    try argv.appendSlice(al, args);
    return argv.items;
}

/// Open a window that stays when this program ends.
pub fn open(io: Io, al: Allocator, env: *const Env, args: []const []const u8) !void {
    const argv = try std.mem.concat(al, []const u8, &.{ &.{ "setsid", "-f" }, try command(io, al, env, args) });
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    const end = try child.wait(io);
    if (end != .exited or end.exited != 0) return error.NotStarted;
}

/// Whether Ghostty can be found.
pub fn possible(io: Io, al: Allocator, env: *const Env) bool {
    if (env.get("GHOSTTY_BIN_DIR") != null) return true;
    var it = std.mem.tokenizeScalar(u8, env.get("PATH") orelse "", ':');
    while (it.next()) |d| {
        const path = std.fs.path.join(al, &.{ d, "ghostty" }) catch return false;
        if (Io.Dir.cwd().access(io, path, .{ .execute = true })) |_| return true else |_| {}
    }
    return false;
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

/// Copy the program to ~/.local/bin and add it to the desktop's apps.
/// Returns the files that were written.
pub fn install(io: Io, al: Allocator, env: *const Env) ![3][]const u8 {
    const home = env.get("HOME") orelse return error.NoHomeFolder;
    const data = env.get("XDG_DATA_HOME") orelse try std.fs.path.join(al, &.{ home, ".local/share" });
    const to: [3][]const u8 = .{
        try std.fs.path.join(al, &.{ home, ".local/bin/editz" }),
        try std.fs.path.join(al, &.{ data, "applications", app_id ++ ".desktop" }),
        try std.fs.path.join(al, &.{ data, "icons/hicolor/scalable/apps", app_id ++ ".svg" }),
    };
    const cwd = Io.Dir.cwd();
    for (to) |p| try cwd.createDirPath(io, std.fs.path.dirname(p).?);
    const own = try self(io, al);
    if (!std.mem.eql(u8, own, to[0])) try cwd.copyFile(own, cwd, to[0], io, .{});
    try cwd.writeFile(io, .{ .sub_path = to[2], .data = icon });
    try cwd.writeFile(io, .{ .sub_path = to[1], .data = try std.fmt.allocPrint(al,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=editz
        \\GenericName=Text Editor
        \\Comment=Edit code and text
        \\Exec={s} --window %F
        \\Icon={s}
        \\Terminal=false
        \\Categories=Utility;TextEditor;
        \\Keywords=code;text;editor;
        \\MimeType=text/plain;
        \\StartupWMClass={s}
        \\
    , .{ try quoted(al, to[0]), app_id, app_id }) });
    return to;
}

test "desktop entry" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    try t.expectEqualStrings("\"/home/a b/x\"", try quoted(al, "/home/a b/x"));
    try t.expectEqualStrings("\"/100%%/\\\\$x\"", try quoted(al, "/100%/$x"));
}
