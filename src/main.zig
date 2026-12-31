const std = @import("std");
const Io = std.Io;
const term = @import("screen/term.zig");
const ui = @import("ui/ui.zig");
const window = @import("ui/window.zig");
const log = @import("log.zig");
const update = @import("update.zig");
const calls = @import("ui/calls.zig");
const files = @import("project/files.zig");

pub const std_options: std.Options = .{ .logFn = log.write, .log_level = .debug };
pub const panic = std.debug.FullPanic(log.panic);

const help =
    \\editz [options] [folder] [file[:line[:column]]]...
    \\
    \\A code editor in a window of its own. Without a folder it works in the
    \\current one.
    \\
    \\Files open in the window that is there already, and its project stays. When
    \\there is none they get one of their own, with the sidebar hidden.
    \\
    \\Started in a terminal it opens its window and gives the terminal back.
    \\
    \\  -e, --existing  Open a folder in the window that is there, too
    \\  -n, --new       Open a new window in any case
    \\  -w, --wait      Come back once the window is closed, as git wants it
    \\  -f, --foreground
    \\                  The same, and show the log here
    \\      --install   Copy editz to ~/.local/bin and add it to your apps
    \\      --uninstall Take that away again; your settings stay
    \\      --smoke     Draw three frames and quit, to check the graphics
    \\      --version   Show which version this is
    \\  -h, --help      Show this
    \\
    \\Ctrl+P lists every command with its shortcut, Alt+, opens the settings.
    \\
;

const Target = calls.Target;

/// `name:12` and `name:12:5`, unless a file is really called that.
fn target(io: Io, arg: []const u8) Target {
    if (Io.Dir.cwd().access(io, arg, .{})) |_| return .{ .path = arg, .line = 0 } else |_| {}
    var path = arg;
    var line: usize = 0;
    var col: usize = 0;
    for (0..2) |_| {
        const i = std.mem.findScalarLast(u8, path, ':') orelse break;
        const n = std.fmt.parseInt(usize, path[i + 1 ..], 10) catch break;
        col = line;
        line = n;
        path = path[0..i];
    }
    return .{ .path = path, .line = line, .col = col };
}

pub fn main(init: std.process.Init) !void {
    const again = try run(init) orelse return;
    // Everything is closed by now, and the new program takes this one's place.
    const e = std.process.replace(init.io, .{ .argv = again });
    return broken("starting again", e);
}

/// Returns the program to go on with, if there is one.
fn run(init: std.process.Init) !?[]const []const u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const env = init.environ_map;
    const args = (try init.minimal.args.toSlice(arena))[1..];
    if (args.len == 1 and std.mem.eql(u8, args[0], "--zeta-worker")) {
        try @import("zeta/cloud.zig").main(io);
        return null;
    }
    const cwd = Io.Dir.cwd();

    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const here = try arena.dupe(u8, buf[0..try cwd.realPath(io, &buf)]);
    var root: ?[]const u8 = null;
    var targets: std.ArrayList(Target) = .empty;
    var options = true;
    var smoke = false;
    var lone = false;
    var where: enum { usual, existing, new } = .usual;
    var stay: enum { no, wait, foreground } = .no;
    // What was open in the one that this takes the place of.
    var session: ?struct { path: []const u8, whole: bool } = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (options and std.mem.startsWith(u8, arg, "-") and arg.len > 1) {
            if (std.mem.eql(u8, arg, "--")) options = false //
            else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) return say(io, help) //
            else if (std.mem.eql(u8, arg, "--smoke")) smoke = true //
            else if (std.mem.eql(u8, arg, "--version")) return say(io, "editz " ++ update.version ++ "\n") //
            else if (std.mem.eql(u8, arg, "-e") or std.mem.eql(u8, arg, "--existing")) where = .existing //
            else if (std.mem.eql(u8, arg, "-n") or std.mem.eql(u8, arg, "--new")) where = .new //
            else if (std.mem.eql(u8, arg, "--lone")) lone = true //
            else if (std.mem.eql(u8, arg, "-w") or std.mem.eql(u8, arg, "--wait")) stay = .wait //
            else if (std.mem.eql(u8, arg, "-f") or std.mem.eql(u8, arg, "--foreground")) stay = .foreground //
            else if ((std.mem.eql(u8, arg, "--reload") or std.mem.eql(u8, arg, "--reload-files")) and i + 1 < args.len) {
                i += 1;
                session = .{ .path = args[i], .whole = std.mem.eql(u8, arg, "--reload") };
            } else if (std.mem.eql(u8, arg, "--install")) {
                const to = window.install(io, arena, env) catch |e| std.process.fatal("cannot install: {s}", .{@errorName(e)});
                const dir = std.fs.path.dirname(to[0]).?;
                var parts = std.mem.splitScalar(u8, env.get("PATH") orelse "", ':');
                const known = while (parts.next()) |p| {
                    if (std.mem.eql(u8, std.mem.trimEnd(u8, p, "/"), dir)) break true;
                } else false;
                return say(io, try std.fmt.allocPrint(arena, "Editz " ++ update.version ++ " is installed:\n  {s}\n  {s}\n{s}", .{ to[0], to[1], if (known) "Start it with editz, or from your apps.\n" else "Start it from your apps. For the terminal, add ~/.local/bin to your PATH.\n" }));
            } else if (std.mem.eql(u8, arg, "--uninstall")) {
                window.uninstall(io, arena, env) catch |e| std.process.fatal("cannot uninstall: {s}", .{@errorName(e)});
                return say(io, "Editz is no longer installed. Your settings are still there.\n");
            } else std.process.fatal("unknown option {s} (try --help)", .{arg});
            continue;
        }
        const t = target(io, arg);
        const full = if (cwd.realPathFile(io, t.path, &buf)) |n| try arena.dupe(u8, buf[0..n]) else |_| try std.fs.path.resolve(arena, &.{ here, t.path });
        const dir = if (cwd.statFile(io, full, .{})) |st| st.kind == .directory else |_| false;
        if (dir) root = full else try targets.append(arena, .{ .path = full, .line = t.line, .col = t.col });
    }
    const home = env.get("HOME") orelse "";
    const state: ?[]const u8 = if (env.get("XDG_STATE_HOME")) |d|
        try std.fs.path.join(arena, &.{ d, "editz-gui" })
    else if (home.len > 0)
        try std.fs.path.join(arena, &.{ home, ".local/state/editz-gui" })
    else
        null;
    // One that is waited for has to be a window of its own.
    if (stay == .no and !smoke and where != .new and (where == .existing or root != null or targets.items.len > 0)) if (state) |d| {
        const token = env.get("XDG_ACTIVATION_TOKEN") orelse env.get("DESKTOP_STARTUP_ID") orelse "";
        if (calls.send(io, arena, d, .{ .root = root, .files = targets.items, .token = token }, if (where == .existing or root == null) .any else .same)) return null;
    };
    if (stay == .no and !smoke and inTerminal(io) and (env.get("WAYLAND_DISPLAY") orelse env.get("DISPLAY")) != null) {
        if (window.open(io, arena, try std.mem.concat(arena, []const u8, &.{ &.{"--wait"}, args }))) return null else |_| {} // then it stays
    }
    log.echo = stay == .foreground;
    if (root == null and targets.items.len > 0) {
        lone = true;
        root = folderOf(io, targets.items[0].path, here, home);
    }
    if (state) |d| log.open(io, d, env.get("EDITZ_LOG"));
    // An app that is started from the desktop is in the home folder.
    if (root == null and targets.items.len == 0 and nowhere(here, home))
        if (state) |d| {
            root = window.latest(io, arena, d);
        };

    const config: ?[]const u8 = if (env.get("XDG_CONFIG_HOME")) |d|
        try std.fs.path.join(arena, &.{ d, "editz-gui/settings.json" })
    else if (env.get("HOME")) |h|
        try std.fs.path.join(arena, &.{ h, ".config/editz-gui/settings.json" })
    else
        null;

    if (config) |to| firstTime(io, arena, to);

    std.log.info("Editz {s} starts in {s} ({s} build)", .{ update.version, root orelse here, @tagName(@import("builtin").mode) });

    // Large, and its parts point at each other.
    const t = try init.gpa.create(term.Term);
    defer init.gpa.destroy(t);
    var size = if (state) |d| window.load(io, arena, d) else window.default_size;
    // Only one that takes over stays as it was.
    if (session == null) size.maximized = true;
    t.init(io, init.gpa, .{ .app_id = window.app_id, .size = size }) catch |e| return broken("the window", e);
    defer t.deinit();

    var app = ui.App.init(io, init.gpa, t, env, root orelse here, state, config) catch |e| return broken("the editor", e);
    defer app.deinit();
    try t.attach(&app);
    if (lone) app.alone();
    if (!smoke) app.calls.begin(&app);
    try calls.openAll(&app, targets.items);
    if (targets.items.len > 1) app.p.front = 0;
    if (session) |s| try app.unpack(s.path, s.whole) //
    else if (targets.items.len == 0) try app.restore();
    if (smoke) {
        while (t.drew < 3) {
            try app.draw();
            try t.poll(4);
            while (t.next()) |_| {}
        }
        return say(io, "editz drew three frames\n");
    }
    app.loop() catch |e| return broken("the loop", e);
    if (state) |d| window.save(io, init.gpa, d, t.size) catch {}; // the next one has the usual size
    if (app.quit and app.reloading) {
        std.log.info("Editz starts again", .{});
        const open = app.pack(arena) catch |e| none: {
            std.log.warn("Open files are not taken along: {s}", .{@errorName(e)});
            break :none &.{};
        };
        const how: []const u8 = if (stay == .foreground) "--foreground" else "--wait";
        return try std.mem.concat(arena, []const u8, &.{ &.{ try window.self(io, arena), how }, open, &.{ "--", try arena.dupe(u8, app.root) } });
    }
    std.log.info("Editz ends", .{});
    return null;
}

fn say(io: Io, text: []const u8) !?[]const []const u8 {
    try Io.File.stdout().writeStreamingAll(io, text);
    return null;
}
/// Not a project, but where programs start that were not told where to.
fn nowhere(dir: []const u8, home: []const u8) bool {
    return std.mem.eql(u8, dir, "/") or std.mem.eql(u8, dir, home);
}
/// Where to look around for a file that was opened alone: the current folder,
/// the repository that it is in, or its own folder.
fn folderOf(io: Io, path: []const u8, here: []const u8, home: []const u8) ?[]const u8 {
    if (!nowhere(here, home) and files.relative(here, path) != null) return here;
    const own = std.fs.path.dirname(path) orelse return null;
    var dir = own;
    while (!nowhere(dir, home)) {
        var buf: [Io.Dir.max_path_bytes]u8 = undefined;
        const git = std.fmt.bufPrint(&buf, "{s}/.git", .{dir}) catch break;
        if (Io.Dir.cwd().access(io, git, .{})) |_| return dir else |_| {}
        dir = std.fs.path.dirname(dir) orelse break;
    }
    return own;
}
fn inTerminal(io: Io) bool {
    for ([_]Io.File{ .stdin(), .stdout(), .stderr() }) |f| if (f.isTty(io) catch false) return true;
    return false;
}

fn broken(what: []const u8, e: anyerror) anyerror {
    std.log.err("Editz ends, because of {s}: {s}", .{ what, @errorName(e) });
    return e;
}

/// Begin with the settings of the terminal's Editz, which stay as they are.
/// Sizes that were chosen for the cells of a terminal are left out.
fn firstTime(io: Io, arena: std.mem.Allocator, to: []const u8) void {
    const cwd = Io.Dir.cwd();
    if (cwd.access(io, to, .{})) |_| return else |_| {}
    const own = std.fs.path.dirname(to) orelse return;
    const from = std.fs.path.join(arena, &.{ std.fs.path.dirname(own) orelse return, "editz/settings.json" }) catch return;
    const s = cwd.readFileAlloc(io, from, arena, .limited(1 << 20)) catch return;
    var v = std.json.parseFromSliceLeaky(std.json.Value, arena, s, .{}) catch return;
    if (v != .object) return;
    for ([_][]const u8{ "ui_size", "text_size" }) |k| _ = v.object.orderedRemove(k);
    const data = std.json.Stringify.valueAlloc(arena, v, .{ .whitespace = .indent_4 }) catch return;
    cwd.createDirPath(io, own) catch return;
    cwd.writeFile(io, .{ .sub_path = to, .data = data }) catch return;
}

test {
    _ = @import("tests.zig");
}
