const std = @import("std");
const Io = std.Io;
const term = @import("screen/term.zig");
const ui = @import("ui/ui.zig");
const window = @import("ui/window.zig");

pub const panic = std.debug.FullPanic(onPanic);

fn onPanic(msg: []const u8, addr: ?usize) noreturn {
    term.restore();
    std.debug.defaultPanic(msg, addr);
}

pub const debug = struct {
    pub fn handleSegfault(addr: ?usize, name: []const u8, ctx: ?std.debug.CpuContextPtr) noreturn {
        term.restore();
        std.debug.defaultHandleSegfault(addr, name, ctx);
    }
};

const help =
    \\editz [options] [folder] [file[:line]]...
    \\
    \\A text editor for the terminal. Without a folder it works in the current one.
    \\
    \\  -w, --window        Open a window of its own instead (needs Ghostty)
    \\      --install       Copy editz to ~/.local/bin and add it to your apps
    \\      --no-graphics   Draw with characters only, as on terminals without
    \\                      kitty graphics
    \\  -h, --help          Show this
    \\
    \\Ctrl+P lists every command with its shortcut, Alt+, opens the settings.
    \\
;

const Target = struct { path: []const u8, line: usize, col: usize = 0 };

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
    const io = init.io;
    const arena = init.arena.allocator();
    const env = init.environ_map;
    const args = (try init.minimal.args.toSlice(arena))[1..];
    if (args.len == 1 and std.mem.eql(u8, args[0], "--zeta-worker")) return @import("zeta/cloud.zig").main(io);
    const cwd = Io.Dir.cwd();

    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const here = try arena.dupe(u8, buf[0..try cwd.realPath(io, &buf)]);
    var root: ?[]const u8 = null;
    var targets: std.ArrayList(Target) = .empty;
    var graphics = true;
    var options = true;
    var own_window = false;
    var rest: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        if (options and std.mem.startsWith(u8, arg, "-") and arg.len > 1) {
            if (std.mem.eql(u8, arg, "--")) options = false //
            else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) return Io.File.stdout().writeStreamingAll(io, help) //
            else if (std.mem.eql(u8, arg, "--no-graphics")) graphics = false //
            else if (std.mem.eql(u8, arg, "-w") or std.mem.eql(u8, arg, "--window")) own_window = true //
            else if (std.mem.eql(u8, arg, "--install")) {
                const to = window.install(io, arena, env) catch |e| std.process.fatal("cannot install: {s}", .{@errorName(e)});
                return Io.File.stdout().writeStreamingAll(io, try std.fmt.allocPrint(arena, "Wrote:\n  {s}\n  {s}\n  {s}\n", .{ to[0], to[1], to[2] }));
            } else std.process.fatal("unknown option {s} (try --help)", .{arg});
            continue;
        }
        try rest.append(arena, arg);
        const t = target(io, arg);
        const full = if (cwd.realPathFile(io, t.path, &buf)) |n| try arena.dupe(u8, buf[0..n]) else |_| try std.fs.path.resolve(arena, &.{ here, t.path });
        const dir = if (cwd.statFile(io, full, .{})) |st| st.kind == .directory else |_| false;
        if (dir) root = full else try targets.append(arena, .{ .path = full, .line = t.line, .col = t.col });
    }
    const files = @import("project/files.zig");
    // A file from elsewhere brings its own folder along.
    if (root == null and targets.items.len > 0 and files.relative(here, targets.items[0].path) == null) root = std.fs.path.dirname(targets.items[0].path);

    const state: ?[]const u8 = if (env.get("XDG_STATE_HOME")) |d|
        try std.fs.path.join(arena, &.{ d, "editz" })
    else if (env.get("HOME")) |h|
        try std.fs.path.join(arena, &.{ h, ".local/state/editz" })
    else
        null;
    if (own_window) {
        if (!window.possible(io, arena, env)) std.process.fatal("a window of its own needs Ghostty, which is not installed", .{});
        const at_home = std.mem.eql(u8, here, "/") or std.mem.eql(u8, here, env.get("HOME") orelse "");
        if (rest.items.len == 0 and at_home) if (state) |d| if (window.latest(io, arena, d)) |p| try rest.append(arena, p);
        if (rest.items.len > 0) try rest.insert(arena, 0, "--");
        if (!graphics) try rest.insert(arena, 0, "--no-graphics");
        return window.open(io, arena, env, rest.items) catch |e| std.process.fatal("cannot open a window: {s}", .{@errorName(e)});
    }

    if (!try Io.File.stdout().isTty(io) or !try Io.File.stdin().isTty(io)) std.process.fatal("editz needs a terminal", .{});

    var t: term.Term = try .init(io, init.gpa);
    defer t.deinit();
    try t.probe();
    if (!graphics or !t.graphics) t.useText();
    const color = env.get("COLORTERM") orelse "";
    t.truecolor = std.mem.eql(u8, color, "truecolor") or std.mem.eql(u8, color, "24bit") or t.graphics;
    try t.enter();

    const config: ?[]const u8 = if (env.get("XDG_CONFIG_HOME")) |d|
        try std.fs.path.join(arena, &.{ d, "editz/settings.json" })
    else if (env.get("HOME")) |h|
        try std.fs.path.join(arena, &.{ h, ".config/editz/settings.json" })
    else
        null;

    var app: ui.App = try .init(io, init.gpa, &t, env, root orelse here, state, config);
    defer app.deinit();
    for (targets.items) |x| {
        try app.openAt(x.path, x.line);
        if (x.col > 1 and app.goto_line == null) if (app.doc()) |d| if (d.view == .text) d.select(.at(d.posAt(d.buf.lineOf(d.main().head), x.col - 1)));
    }
    if (targets.items.len > 1) app.p.front = 0;
    if (targets.items.len == 0) try app.restore();
    try app.loop();
}

test {
    _ = @import("tests.zig");
}
