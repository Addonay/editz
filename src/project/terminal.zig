//! A shell in a panel below the code. libghostty keeps the screen and turns
//! keys into what programs expect; this draws it and starts the shells. Each has
//! a tab in one of the groups that share the panel, and goes on while that is
//! hidden.
const std = @import("std");
const linux = std.os.linux;
const vt = @import("ghostty-vt");
const ui = @import("../ui/ui.zig");
const panes = @import("../ui/panes.zig");
const runner = @import("run.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Box = ui.Box;
const Color = canvas.Color;
const Allocator = std.mem.Allocator;
const key = term.key;

/// `on` is the number of the group's pane.
pub const Act = struct { on: u32 = 0, do: Do };
const Do = union(enum) { screen, head, edge, hide, new, split, full, tab: usize, tab_close: usize };

/// Milliseconds between two pictures of what arrives.
const frame = 8;

/// Shells that share a place, with a tab for each.
const Group = struct {
    pane: *panes.Pane,
    shells: std.ArrayList(*Shell) = .empty,
    front: usize = 0,
    /// Rows at the top that are not shown, as they are empty.
    lead: u16 = 0,

    fn now(g: *const Group) ?*Shell {
        return if (g.front < g.shells.items.len) g.shells.items[g.front] else null;
    }
};

pub const State = struct {
    open: bool = false,
    /// How the groups share the panel.
    top: ?panes.Node = null,
    /// The panes in it. They are drawn as those of code are.
    views: std.ArrayList(*panes.Pane) = .empty,
    groups: std.ArrayList(*Group) = .empty,
    /// The group in use.
    at: ?*Group = null,
    /// Where the panel is.
    box: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// The cursor comes and goes.
    blinks: bool = false,
    /// There is output that is not on the screen yet.
    unseen: bool = false,
    /// Where the mouse went down, until it moves.
    from: ?[2]u16 = null,
    /// The program is told of the mouse, until the button is let go.
    held: ?vt.input.MouseButton = null,

    pub fn deinit(s: *State, gpa: Allocator) void {
        for (s.groups.items) |g| {
            for (g.shells.items) |x| x.destroy();
            g.shells.deinit(gpa);
            gpa.destroy(g);
        }
        s.groups.deinit(gpa);
        s.views.deinit(gpa);
        if (s.top) |n| panes.destroyTree(gpa, n);
    }
    fn now(s: *const State) ?*Shell {
        return if (s.at) |g| g.now() else null;
    }
    fn group(s: *const State, slot: u32) ?*Group {
        for (s.groups.items) |g| if (g.pane.slot == slot) return g;
        return null;
    }
};

const Shell = struct {
    gpa: Allocator,
    t: vt.Terminal,
    stream: vt.TerminalStream,
    render: vt.RenderState = .empty,
    job: *runner.Job,
    tty: i32,
    /// What the shell did not take yet.
    late: std.ArrayList(u8) = .empty,
    cell: [2]u32 = .{ 1, 1 },
    name: []const u8 = "",
    name_buf: [32]u8 = undefined,

    fn create(a: *App, cols: u16, rows: u16) !*Shell {
        const s = try a.gpa.create(Shell);
        errdefer a.gpa.destroy(s);
        s.* = .{ .gpa = a.gpa, .t = undefined, .stream = undefined, .job = undefined, .tty = undefined };
        s.t = try .init(a.io, a.gpa, .{ .cols = cols, .rows = rows, .max_scrollback_bytes = if (a.set.terminal_history == 0) 0 else null, .max_scrollback_lines = @intCast(a.set.terminal_history), .default_cursor_style = shape(a), .default_modes = .{ .grapheme_cluster = true } });
        errdefer s.t.deinit(a.gpa);
        s.stream = s.t.vtStream();
        errdefer s.stream.deinit();
        s.stream.handler.effects.write_pty = answer;
        s.stream.handler.effects.device_attributes = attributes;
        if (!a.set.terminal_alternate_scroll) s.t.modes.set(.mouse_alternate_scroll, false);
        s.colors(a);
        try s.start(a);
        return s;
    }

    fn start(s: *Shell, a: *App) !void {
        const main = linux.open("/dev/ptmx", .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true, .NONBLOCK = true }, 0);
        if (linux.errno(main) != .SUCCESS) return error.NoTerminals;
        s.tty = @intCast(main);
        errdefer _ = linux.close(s.tty);
        var unlock: i32 = 0;
        if (linux.errno(linux.ioctl(s.tty, linux.T.IOCSPTLCK, @intFromPtr(&unlock))) != .SUCCESS) return error.NoTerminals;
        const flags: linux.O = .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true };
        const other = linux.ioctl(s.tty, linux.T.IOCGPTPEER, @as(u32, @bitCast(flags)));
        if (linux.errno(other) != .SUCCESS) return error.NoTerminals;
        const end: std.Io.File = .{ .handle = @intCast(other), .flags = .{ .nonblocking = false } };
        defer end.close(a.io);
        s.tell();

        const cwd = folder(a);
        var env = try a.env.clone(a.gpa);
        defer env.deinit();
        for ([_][2][]const u8{ .{ "TERM", "xterm-256color" }, .{ "COLORTERM", "truecolor" }, .{ "TERM_PROGRAM", "editz" }, .{ "PWD", cwd } }) |x| try env.put(x[0], x[1]);
        const own = a.store.texts.get(.terminal_shell);
        const usual = env.get("SHELL") orelse "";
        const name = if (own.len > 0) own else if (usual.len > 0) usual else "/bin/sh";
        if (own.len > 0) try env.put("SHELL", own);
        for (a.store.terminal_env) |x| try env.put(x[0], x[1]);
        const first = try beginning(a, std.fs.path.basename(name), cwd);
        s.name = shells: {
            const base = std.fs.path.basename(name);
            const n = @min(base.len, s.name_buf.len);
            @memcpy(s.name_buf[0..n], base[0..n]);
            break :shells s.name_buf[0..n];
        };
        s.job = try runner.Job.start(a, .{
            // A session of its own, with this as its terminal.
            .argv = if (first.option.len > 0) &.{ "setsid", "--ctty", name, first.option, first.run } else &.{ "setsid", "--ctty", name },
            .cwd = .{ .path = cwd },
            .environ_map = &env,
            .stdin = .{ .file = end },
            .stdout = .{ .file = end },
            .stderr = .{ .file = end },
        }, s.tty);
        if (first.option.len == 0) s.write(first.run);
    }

    fn destroy(s: *Shell) void {
        // Most shells save what was typed when their terminal goes.
        s.job.signal(.HUP);
        s.job.wait(200);
        s.job.destroy(); // closes the terminal as well
        s.late.deinit(s.gpa);
        s.render.deinit(s.gpa);
        s.stream.deinit();
        s.t.deinit(s.gpa);
        s.gpa.destroy(s);
    }

    /// Programs ask for these, to tell dark from light.
    fn colors(s: *Shell, a: *App) void {
        s.t.colors.foreground.default = rgb(a.th.fg);
        s.t.colors.background.default = rgb(a.th.bg);
        s.t.colors.cursor.default = rgb(a.th.cursor);
    }

    fn tell(s: *Shell) void {
        const size: std.posix.winsize = .{
            .row = s.t.rows,
            .col = s.t.cols,
            .xpixel = @truncate(s.t.cols * s.cell[0]),
            .ypixel = @truncate(s.t.rows * s.cell[1]),
        };
        _ = linux.ioctl(s.tty, linux.T.IOCSWINSZ, @intFromPtr(&size));
    }
    fn resize(s: *Shell, cols: u16, rows: u16, cell: [2]u32) !void {
        if (cols == s.t.cols and rows == s.t.rows and std.meta.eql(cell, s.cell)) return;
        s.cell = cell;
        try s.t.resize(s.gpa, .{ .cols = cols, .rows = rows, .cell_size_px = .{ .width = cell[0], .height = cell[1] } });
        s.tell();
    }

    fn write(s: *Shell, bytes: []const u8) void {
        s.late.appendSlice(s.gpa, bytes) catch return;
        s.push();
    }
    fn push(s: *Shell) void {
        var n: usize = 0;
        while (n < s.late.items.len) {
            const r = linux.write(s.tty, s.late.items[n..].ptr, s.late.items.len - n);
            switch (linux.errno(r)) {
                .SUCCESS => n += r,
                .INTR => {},
                .AGAIN => break,
                else => n = s.late.items.len, // it ended
            }
        }
        s.late.replaceRangeAssumeCapacity(0, n, "");
    }
    fn answer(h: *vt.TerminalStream.Handler, bytes: []const u8) void {
        const stream: *vt.TerminalStream = @alignCast(@fieldParentPtr("handler", h));
        const s: *Shell = @alignCast(@fieldParentPtr("stream", stream));
        s.write(bytes);
    }
    fn attributes(_: *vt.TerminalStream.Handler) vt.device_attributes.Attributes {
        return .{};
    }

    fn title(s: *Shell) []const u8 {
        const t = s.t.getTitle() orelse "";
        return if (t.len > 0) t else s.name;
    }
    fn mouse(s: *const Shell) bool {
        return s.t.flags.mouse_event != .none;
    }
    fn pin(s: *Shell, at: [2]u16) ?vt.Pin {
        return s.t.screens.active.pages.pin(.{ .viewport = .{ .x = at[0], .y = at[1] } });
    }
};

/// What a shell does before anything else: with an option, or else as if it
/// was typed.
const Beginning = struct { option: []const u8 = "", run: []const u8 = "" };
fn beginning(a: *App, name: []const u8, cwd: []const u8) !Beginning {
    const al = a.frame.allocator();
    const Kind = enum { fish, nu, csh, tcsh, sh, bash, zsh, dash, ksh };
    const kind = std.meta.stringToEnum(Kind, name) orelse return .{};
    const script = switch (kind) {
        .fish => "activate.fish",
        .nu => "activate.nu",
        .csh, .tcsh => "activate.csh",
        else => "activate",
    };
    const venv = if (a.set.terminal_venv) try environment(a, cwd, script) else null;
    switch (kind) {
        .fish => {
            const quiet = if (a.set.terminal_greeting) "" else "function fish_greeting; end; ";
            const run = if (venv) |p| try std.fmt.allocPrint(al, "{s}source '{s}'", .{ quiet, p }) else quiet;
            return .{ .option = if (run.len > 0) "-C" else "", .run = run };
        },
        .nu => return if (venv) |p| .{ .option = "-e", .run = try std.fmt.allocPrint(al, "overlay use '{s}'", .{p}) } else .{},
        .csh, .tcsh => return if (venv) |p| .{ .run = try std.fmt.allocPrint(al, "source '{s}' && clear\r", .{p}) } else .{},
        else => return if (venv) |p| .{ .run = try std.fmt.allocPrint(al, ". '{s}' && clear\r", .{p}) } else .{},
    }
}
/// The script that turns on a Python environment in this folder or in the project.
fn environment(a: *App, cwd: []const u8, script: []const u8) !?[]const u8 {
    for ([_][]const u8{ cwd, a.root }) |dir| for ([_][]const u8{ ".venv", "venv", ".env", "env" }) |name| {
        const p = try std.fs.path.join(a.frame.allocator(), &.{ dir, name, "bin", script });
        // These would end the quotes around it.
        if (std.mem.findAny(u8, p, "'\\\r\n") != null) continue;
        std.Io.Dir.cwd().access(a.io, p, .{}) catch continue;
        return p;
    };
    return null;
}

/// Where a new shell starts.
fn folder(a: *App) []const u8 {
    return switch (a.set.terminal_folder) {
        .project => a.root,
        .file => if (a.file()) |d| (if (d.path) |p| std.fs.path.dirname(p) orelse a.root else a.root) else a.root,
        .home => a.env.get("HOME") orelse a.root,
    };
}
fn shape(a: *const App) vt.CursorStyle {
    return switch (a.set.terminal_cursor) {
        .bar => .bar,
        .block => .block,
        .underline => .underline,
        .hollow => .block_hollow,
    };
}
/// The size of its text, in points; null for that of code.
fn textSize(a: *App) ?f32 {
    const code = a.codeSize() orelse return null;
    return if (a.set.terminal_font_size > 0) @as(f32, @floatFromInt(a.set.terminal_font_size)) * a.t.scale else code;
}

fn rgb(c: Color) vt.color.RGB {
    return .{ .r = c.r, .g = c.g, .b = c.b };
}
fn colorOf(c: vt.color.RGB) Color {
    return .{ .r = c.r, .g = c.g, .b = c.b };
}

// ---- showing and hiding ----------------------------------------------------

/// The place that is set, but at the bottom where there is no room beside.
fn dock(a: *const App, main: Box) @FieldType(@TypeOf(a.set), "terminal_dock") {
    return if (a.filled == .terminal or main.w < 70) .bottom else a.set.terminal_dock;
}
/// The columns it takes from `main` when it is beside the code.
pub fn beside(a: *App, main: Box) ?Box {
    if (!a.shell.open or main.h < 6) return null;
    const side = dock(a, main);
    if (side == .bottom) return null;
    const w = std.math.clamp(@as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(a.set.terminal_width)) * a.t.scale / a.t.cw))), 20, main.w - 30);
    return .{ .x = if (side == .left) main.x else main.x + main.w - w, .y = main.y, .w = w, .h = main.h };
}
pub fn dragEdge(a: *App) void {
    const b = a.shell.box;
    const right = a.set.terminal_dock == .right;
    const x: i32 = @intFromFloat(@round(a.mouse.x / a.t.cw));
    const w = if (right) b.x + b.w - x else x - b.x;
    if (w == b.w) return;
    a.set.terminal_width = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(w)) * a.t.cw / a.t.scale), 160, 4000));
}
pub fn move(a: *App, to: @FieldType(@TypeOf(a.set), "terminal_dock")) !void {
    a.set.terminal_dock = to;
    if (a.filled == .terminal) a.filled = .none;
    if (!a.shell.open) try toggle(a);
    if (to == .bottom) a.run.open = false;
    a.focus = .terminal;
}

pub fn toggle(a: *App) !void {
    const s = &a.shell;
    // Behind a file that fills the window it is as good as hidden.
    const covered = a.filled == .view;
    if (covered) a.filled = .none;
    if (s.open and !covered) return hide(a);
    s.open = true;
    if (a.set.terminal_dock == .bottom) a.run.open = false;
    a.focus = .terminal;
}
pub fn hide(a: *App) void {
    a.shell.open = false;
    a.shell.from = null;
    if (a.focus == .terminal) a.focus = .code;
}
/// Another project was opened.
pub fn forget(a: *App) void {
    const s = &a.shell;
    hide(a);
    for (s.groups.items) |g| {
        for (g.shells.items) |x| x.destroy();
        g.shells.clearRetainingCapacity();
        g.front = 0;
    }
    while (s.groups.items.len > 1) drop(a, s.groups.items[s.groups.items.len - 1]);
}
fn make(a: *App, p: *panes.Pane) !*Group {
    const g = try a.gpa.create(Group);
    errdefer a.gpa.destroy(g);
    g.* = .{ .pane = p };
    try a.shell.groups.append(a.gpa, g);
    return g;
}
/// The group in use; the first one is made when it is needed.
fn here(a: *App) !*Group {
    const s = &a.shell;
    if (s.at) |g| return g;
    try s.views.ensureUnusedCapacity(a.gpa, 1);
    const p = try panes.create(a.gpa, panes.shells);
    errdefer panes.destroy(a.gpa, p);
    const g = try make(a, p);
    s.top = .{ .pane = p };
    s.views.appendAssumeCapacity(p);
    s.at = g;
    return g;
}
/// Another tab. Its shell starts once it is known how large it is.
pub fn new(a: *App) !void {
    if (!a.shell.open or a.filled == .view) try toggle(a);
    a.focus = .terminal;
    const g = try here(a);
    go(a, g, g.shells.items.len);
}
/// Another group beside the one in use, with a shell of its own.
pub fn split(a: *App, side: panes.Side) !void {
    if (!a.shell.open or a.filled == .view) try toggle(a);
    a.focus = .terminal;
    const g = try here(a);
    if (g.shells.items.len == 0) return;
    const p = try panes.split(a, g.pane, side) orelse return panes.tooMany(a);
    errdefer panes.remove(a, p);
    go(a, try make(a, p), 0);
}
/// Take out a group without shells.
fn drop(a: *App, g: *Group) void {
    const s = &a.shell;
    const i = std.mem.findScalar(*Group, s.groups.items, g) orelse return;
    _ = s.groups.orderedRemove(i);
    if (s.at == g) go(a, s.groups.items[i -| 1], s.groups.items[i -| 1].front);
    panes.remove(a, g.pane);
    g.shells.deinit(a.gpa);
    a.gpa.destroy(g);
}
pub fn full(a: *App) !void {
    if (!a.shell.open) {
        a.filled = .terminal;
        try toggle(a);
    } else a.filled = if (a.filled == .terminal) .none else .terminal;
    a.focus = .terminal;
}
fn go(a: *App, g: *Group, i: usize) void {
    a.shell.at = g;
    g.front = i;
    a.shell.from = null;
    a.shell.held = null;
}
/// A group goes with its last shell, and the panel with the last group.
fn close(a: *App, g: *Group, i: usize) void {
    const s = &a.shell;
    if (i >= g.shells.items.len) return;
    const x = g.shells.orderedRemove(i);
    if (g.front > i or g.front == g.shells.items.len) g.front -|= 1;
    s.from = null;
    s.held = null;
    x.destroy();
    a.git.stale = true;
    if (g.shells.items.len > 0) return;
    if (s.groups.items.len > 1) drop(a, g) else hide(a);
}
pub fn closeFront(a: *App) void {
    if (!a.shell.open) return;
    if (a.shell.at) |g| close(a, g, g.front);
}
/// Commands that mean something else in here. False for all others.
pub fn does(a: *App, c: @import("../ui/commands.zig").Cmd) !bool {
    switch (c) {
        .copy => try copy(a),
        .paste => try a.paste(),
        .view_left => return step(a, .left),
        .view_right => return step(a, .right),
        .view_up => return step(a, .up),
        .view_down => return step(a, .down),
        else => return false,
    }
    return true;
}
/// Go to the group on that side.
fn step(a: *App, side: panes.Side) bool {
    const g = a.shell.at orelse return false;
    const p = panes.beside(a, g.pane, side) orelse return false;
    const to = a.shell.group(p.slot) orelse return false;
    go(a, to, to.front);
    return true;
}

pub fn patience(a: *App) i32 {
    var wait: i32 = 1000;
    for (a.shell.groups.items) |g| for (g.shells.items) |s| {
        if (s.late.items.len > 0) wait = @min(wait, 10);
        if (a.shell.unseen or s.job.waiting()) wait = @min(wait, @as(i32, @intCast(std.math.clamp(frame - (a.t.now() - a.last_draw), 1, frame))));
    };
    return wait;
}

pub fn tick(a: *App) !bool {
    const x = &a.shell;
    var changed = false;
    again: while (true) {
        for (x.groups.items) |g| for (g.shells.items, 0..) |s, i| {
            if (s.late.items.len > 0) s.push();
            // First, so that nothing is missed that came before the end.
            const done = s.job.done.load(.acquire);
            while (s.job.next()) |c| {
                defer s.job.free(c);
                s.stream.nextSlice(c.bytes);
                x.unseen = true;
            }
            if (!done) continue;
            // As when a terminal's window closes.
            close(a, g, i);
            changed = true;
            continue :again;
        };
        break;
    }
    if (!x.unseen or a.t.now() - a.last_draw < frame) return changed;
    x.unseen = false;
    return changed or x.open;
}

// ---- keys ------------------------------------------------------------------

pub fn typed(a: *App, s: []const u8) void {
    const x = a.shell.now() orelse return;
    x.t.screens.active.clearSelection();
    x.t.scrollViewport(.bottom);
    x.write(s);
}
pub fn pasted(a: *App, s: []const u8) !void {
    const x = a.shell.now() orelse return;
    var out: std.Io.Writer.Allocating = .init(a.frame.allocator());
    try vt.input.encodePasteWriter(&out.writer, s, .fromTerminal(&x.t));
    typed(a, out.written());
}

/// The editor's own keys. All others are for the programs.
fn command(a: *App, code: u21, mods: term.Mods) ?@import("../ui/commands.zig").Cmd {
    const c = a.lookup(code, mods) orelse return null;
    return switch (c) {
        .quit, .bigger, .smaller, .normal_size => if (mods.ctrl) c else null,
        .terminal, .terminal_new, .fill, .terminal_close, .terminal_right, .terminal_down, .terminal_left, .terminal_up => c,
        else => if (mods.ctrl and mods.shift) c else null,
    };
}

pub fn press(a: *App, code: u21, mods: term.Mods) !void {
    const s = a.shell.now() orelse return;
    if (mods.ctrl and mods.shift and !mods.alt) {
        if (code == 'c') return copy(a);
        if (code == 'v') return a.paste();
        if (code == 't') return new(a);
        if (code == 'w') return closeFront(a);
    }
    if (mods.ctrl and mods.alt and !mods.shift) switch (code) {
        key.left, key.right, key.up, key.down => {
            _ = step(a, switch (code) {
                key.left => .left,
                key.right => .right,
                key.up => .up,
                else => .down,
            });
            return;
        },
        else => {},
    };
    const g = a.shell.at.?;
    const count = g.shells.items.len;
    if (count > 1 and mods.ctrl and !mods.shift and !mods.alt and (code == key.page_up or code == key.page_down))
        return go(a, g, (g.front + if (code == key.page_up) count - 1 else 1) % count);
    if (mods.shift and !mods.ctrl and (code == key.page_up or code == key.page_down)) {
        const by: isize = @max(@as(isize, s.t.rows) - 1, 1);
        return s.t.scrollViewport(.{ .delta = if (code == key.page_up) -by else by });
    }
    if (command(a, code, mods)) |c| {
        const size = &a.set.terminal_font_size;
        if (size.* > 0) switch (c) {
            .bigger, .smaller => {
                size.* = std.math.clamp(size.* + if (c == .bigger) @as(i32, 1) else -1, 6, 72);
                return;
            },
            .normal_size => {
                size.* = 0;
                return;
            },
            else => {},
        };
        return a.command(c);
    }
    var buf: [128]u8 = undefined;
    const out = encode(&buf, code, mods, .fromTerminal(&s.t));
    if (out.len > 0) typed(a, out);
}

fn encode(buf: []u8, code: u21, mods: term.Mods, opts: vt.input.KeyEncodeOptions) []const u8 {
    const Key = vt.input.Key;
    var e: vt.input.KeyEvent = .{ .mods = .{ .shift = mods.shift, .ctrl = mods.ctrl, .alt = mods.alt } };
    var own: [4]u8 = undefined;
    e.key = switch (code) {
        key.up => .arrow_up,
        key.down => .arrow_down,
        key.left => .arrow_left,
        key.right => .arrow_right,
        key.home => .home,
        key.end => .end,
        key.page_up => .page_up,
        key.page_down => .page_down,
        key.insert => .insert,
        key.delete => .delete,
        key.enter => .enter,
        key.tab => .tab,
        key.escape => .escape,
        key.backspace => .backspace,
        key.f1...key.f1 + 11 => @fromBackingInt(@intCast(@backingInt(Key.f1) + @as(c_int, code - key.f1))),
        else => other: {
            e.unshifted_codepoint = code;
            const upper = if (mods.shift and code < 128) std.ascii.toUpper(@intCast(code)) else code;
            // With Ctrl, the key itself tells what is meant.
            if (!mods.ctrl) e.utf8 = own[0 .. std.unicode.utf8Encode(upper, &own) catch return ""];
            break :other if (code < 128) Key.fromASCII(@intCast(code)) orelse .unidentified else .unidentified;
        },
    };
    // Older than any protocol, and what most programs still wait for.
    if (opts.kitty_flags.int() == 0 and !opts.modify_other_keys_state_2 and mods.ctrl and !mods.alt and !mods.shift) switch (code) {
        '[' => return "\x1b",
        'i' => return "\t",
        'm' => return "\r",
        else => {},
    };
    // The window took Alt for a shortcut; here it is a part of the key.
    var o = opts;
    o.alt_esc_prefix = true;
    var w: std.Io.Writer = .fixed(buf);
    vt.input.encodeKey(&w, e, o) catch return "";
    return w.buffered();
}

pub fn copy(a: *App) !void {
    const s = a.shell.now() orelse return;
    const screen = s.t.screens.active;
    const sel = screen.selection orelse return;
    const text = try screen.selectionString(a.gpa, .{ .sel = sel });
    defer a.gpa.free(text);
    if (text.len > 0) try a.setClip(text);
    if (!a.set.terminal_keep_selection) screen.clearSelection();
}

// ---- mouse -----------------------------------------------------------------

/// The cell under the mouse, and how many rows it is above or below them all.
fn spot(a: *const App, s: *const Shell) struct { at: [2]u16, beyond: isize } {
    const m = a.shell.at.?.pane.text;
    const x: i32 = @intFromFloat(@floor((a.mouse.x - m.x) / m.cw));
    const y: i32 = @intFromFloat(@floor((a.mouse.y - m.y) / m.ch) + @as(f32, @floatFromInt(a.shell.at.?.lead)));
    const last = @as(i32, s.t.rows) - 1;
    return .{
        .at = .{ @intCast(std.math.clamp(x, 0, @as(i32, s.t.cols) - 1)), @intCast(std.math.clamp(y, 0, last)) },
        .beyond = if (y < 0) y else @max(y - last, 0),
    };
}

/// Tell the program of the mouse.
fn report(a: *App, s: *Shell, action: vt.input.MouseAction, button: ?vt.input.MouseButton, mods: term.Mods) void {
    const m = a.shell.at.?.pane.text;
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var o: vt.input.MouseEncodeOptions = .fromTerminal(&s.t, .{
        .screen = .{ .width = s.t.cols * s.cell[0], .height = s.t.rows * s.cell[1] },
        .cell = .{ .width = s.cell[0], .height = s.cell[1] },
        .padding = .{},
    });
    o.any_button_pressed = a.shell.held != null;
    vt.input.encodeMouse(&w, .{
        .action = action,
        .button = button,
        .mods = .{ .shift = mods.shift, .ctrl = mods.ctrl, .alt = mods.alt },
        .pos = .{ .x = a.mouse.x - m.x, .y = a.mouse.y - m.y + @as(f32, @floatFromInt(a.shell.at.?.lead)) * m.ch },
    }, o) catch return;
    s.write(w.buffered());
}

pub fn click(a: *App, act: Act, m: term.Mouse, times: usize) !void {
    const x = &a.shell;
    if (act.do == .edge) {
        a.drag = .terminal_edge;
        return;
    }
    a.focus = .terminal;
    const g = x.group(act.on) orelse return;
    if (x.at != g) go(a, g, g.front);
    switch (act.do) {
        .edge => unreachable,
        .hide => return hide(a),
        .new => return new(a),
        .split => return @import("../ui/menu.zig").splits(a),
        .full => return full(a),
        .tab => |i| if (m.button == .middle) return close(a, g, i) else go(a, g, i),
        .tab_close => |i| return close(a, g, i),
        .screen, .head => {},
    }
    const s = g.now() orelse return;
    if (act.do != .screen) return;
    const screen = s.t.screens.active;
    // Shift is for marking text where a program has the mouse.
    if (s.mouse() and !m.mods.shift) {
        x.held = switch (m.button) {
            .left => .left,
            .right => .right,
            .middle => .middle,
            .none => return,
        };
        a.drag = .terminal;
        return report(a, s, .press, x.held, m.mods);
    }
    if (m.button != .left) return;
    screen.clearSelection();
    const at = spot(a, s).at;
    const p = s.pin(at) orelse return;
    switch (times) {
        2 => if (screen.selectWord(p, &.{ 0, ' ', '\t', '\'', '"', '│', '`', '|', ':', ';', ',', '(', ')', '[', ']', '{', '}', '<', '>', '$' })) |sel| try screen.select(sel),
        3 => if (screen.selectLine(.{ .pin = p })) |sel| try screen.select(sel),
        else => {
            x.from = at;
            a.drag = .terminal;
        },
    }
    if (times > 1 and a.set.terminal_copy_on_select) try copy(a);
}
pub fn drag(a: *App) !void {
    const x = &a.shell;
    const s = x.now() orelse return;
    if (x.held) |b| return report(a, s, .motion, b, .{});
    const to = spot(a, s);
    const screen = s.t.screens.active;
    const first = if (x.from) |f| first: {
        if (std.meta.eql(f, to.at) and to.beyond == 0) return;
        break :first s.pin(f) orelse return;
    } else (screen.selection orelse return).start();
    x.from = null;
    // The screen follows once it knows where this began.
    try screen.select(.init(first, s.pin(to.at) orelse return, false));
    if (to.beyond == 0) return;
    s.t.scrollViewport(.{ .delta = to.beyond });
    try screen.select(.init(screen.selection.?.start(), s.pin(to.at) orelse return, false));
}
pub fn release(a: *App, mods: term.Mods) void {
    const x = &a.shell;
    const marked = x.from == null and x.held == null;
    x.from = null;
    if (marked and a.set.terminal_copy_on_select) copy(a) catch {};
    const b = x.held orelse return;
    if (x.now()) |s| report(a, s, .release, b, mods);
    x.held = null;
}
/// Whether a click with the right button is for the program.
pub fn takes(a: *App, on: u32, mods: term.Mods) bool {
    const g = a.shell.group(on) orelse return false;
    const s = g.now() orelse return false;
    return s.mouse() and !mods.shift;
}
/// The one under the menu is in use from then on.
pub fn aim(a: *App, act: Act) void {
    const g = a.shell.group(act.on) orelse return;
    go(a, g, if (act.do == .tab) act.do.tab else g.front);
    a.focus = .terminal;
}
pub fn wheel(a: *App, on: u32, up: bool, mods: term.Mods) void {
    const kept = a.shell.at;
    defer a.shell.at = kept;
    a.shell.at = a.shell.group(on) orelse return;
    const s = a.shell.now() orelse return;
    const n: usize = @intCast(a.set.wheel);
    if (s.mouse() and !mods.shift) return report(a, s, .press, if (up) .four else .five, mods);
    if (s.t.screens.active_key == .alternate) {
        if (!s.t.modes.get(.mouse_alternate_scroll)) return;
        // Pagers have nothing to scroll back to, but know the arrows.
        var buf: [32]u8 = undefined;
        const k = encode(&buf, if (up) key.up else key.down, .{}, .fromTerminal(&s.t));
        for (0..n) |_| s.write(k);
        return;
    }
    const by: isize = @intCast(n);
    s.t.scrollViewport(.{ .delta = if (up) -by else by });
}
pub fn scrollTo(a: *App, on: u32, row: usize) void {
    const g = a.shell.group(on) orelse return;
    if (g.now()) |s| s.t.scrollViewport(.{ .row = row });
}

// ---- drawing ---------------------------------------------------------------

/// The usual sixteen colors, from those of the theme.
fn sixteen(a: *const App) [16]Color {
    const f = a.th;
    var c: [16]Color = undefined;
    c[0..8].* = .{ f.bg.mix(f.fg, 0.18), f.failure, f.good, f.warn, f.accent, a.codeStyle(.keyword).fg, a.codeStyle(.escape).fg, f.fg.mix(f.bg, 0.15) };
    c[8] = f.faint;
    for (c[1..7], c[9..15]) |from, *to| to.* = from.mix(f.fg, 0.25);
    c[15] = f.fg;
    return c;
}

pub fn draw(a: *App, b: Box) void {
    const s = &a.shell;
    const f = a.th;
    const k = a.u();
    const r = a.toEdge(b);
    const side = dock(a, .{ .x = 0, .y = 0, .w = 1000, .h = 0 });
    s.box = b;
    s.blinks = false;
    _ = here(a) catch return;
    panes.arrange(s.top.?, b);
    for (s.groups.items) |g| drawGroup(a, g);
    if (s.groups.items.len > 1) panes.drawEdges(a, s.top.?);
    if (side == .bottom) {
        // The edge above is that of the other panel, and so is the height.
        a.run.box = b;
        const edge: ui.Act = .{ .run = .{ .do = .edge } };
        a.shape(.under, .{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, @splat(0), if (a.hovered(edge) or a.drag == .run_edge) f.accent else f.border);
        a.hitRect(.{ .x = r.x, .y = r.y - 3 * k, .w = r.w, .h = 6 * k }, edge);
    } else {
        const edge: ui.Act = .{ .terminal = .{ .do = .edge } };
        const x = if (side == .left) r.right() - 1 else r.x;
        a.shape(.under, .{ .x = x, .y = r.y, .w = 1, .h = r.h }, @splat(0), if (a.hovered(edge) or a.drag == .terminal_edge) f.accent else f.border);
        a.hitRect(.{ .x = x - 3 * k, .y = r.y, .w = 6 * k, .h = r.h }, edge);
    }
}
fn drawGroup(a: *App, g: *Group) void {
    const b = g.pane.box;
    if (b.w < 4 or b.h < 2) return;
    const on = g.pane.slot;
    a.hit(.{ .x = b.x, .y = b.y + 1, .w = b.w, .h = b.h - 1 }, .{ .terminal = .{ .on = on, .do = .screen } });
    // In the first row of the window, what is empty moves it.
    if (b.y > 0) a.hit(.{ .x = b.x, .y = b.y, .w = b.w, .h = 1 }, .{ .terminal = .{ .on = on, .do = .head } });
    body(a, g, b) catch |e| {
        _ = a.put(b.x + 2, b.y + 1, b.w - 4, a.th.failure, a.print("The terminal does not work: {s}", .{@errorName(e)}));
    };
    var head: Box = .{ .x = b.x, .y = b.y, .w = b.w, .h = 1 };
    if (b.y == 0) head.w -= @max(b.x + b.w - (@as(i32, @intCast(a.t.cols)) - a.t.taken()), 0);
    drawTabs(a, g, head, b.y == a.shell.box.y and b.x + b.w == a.shell.box.x + a.shell.box.w);
}

/// A tab for each shell, and the buttons beside them. Those for the whole
/// panel are in its corner.
fn drawTabs(a: *App, g: *Group, b: Box, corner: bool) void {
    const s = &a.shell;
    const on_group = g.pane.slot;
    const f = a.th;
    const k = a.u();
    var end = b.x + b.w - 1;
    if (corner and b.w >= 24) {
        a.symButton(.under, end - 4, b.y, .close, false, .{ .terminal = .{ .on = on_group, .do = .hide } }, "×");
        a.symButton(.under, end - 8, b.y, .maximize, a.filled == .terminal, .{ .terminal = .{ .on = on_group, .do = .full } }, "^");
        end -= 8;
    }
    end -= 4;
    a.symButton(.under, end, b.y, .split, false, .{ .terminal = .{ .on = on_group, .do = .split } }, "|");
    end -= 4;
    const count: i32 = @intCast(g.shells.items.len);
    const room = @divFloor(end - b.x - 1, @max(count, 1));
    var x = b.x + 1;
    for (g.shells.items, 0..) |t, i| {
        const title = a.print("{s}", .{t.title()});
        const w = @min(@min(term.width(title), 28) + 8, @max(room, 7));
        if (x + w > end) break;
        const at: Box = .{ .x = x, .y = b.y, .w = w, .h = 1 };
        const on = i == g.front;
        const tab: ui.Act = .{ .terminal = .{ .on = on_group, .do = .{ .tab = i } } };
        const shut: ui.Act = .{ .terminal = .{ .on = on_group, .do = .{ .tab_close = i } } };
        const over = a.hovered(tab) or a.hovered(shut);
        const r = a.px(at);
        if (over or on and count > 1) a.shape(.under, .{ .x = r.x, .y = r.y + 2, .w = r.w - k, .h = r.h - 3 }, @splat(4 * k), if (on and count > 1) f.active else f.hover);
        a.sym(.under, x + 1, b.y, .terminal, if (on and a.focus == .terminal and s.at == g) f.accent else f.dim, ">_");
        _ = a.put(x + 4, b.y, w - 7, if (on) f.fg else f.dim, title);
        a.hit(at, tab);
        if (over) {
            a.sym(.under, x + w - 3, b.y, .close, if (a.hovered(shut)) f.fg else f.faint, "×");
            a.hit(.{ .x = x + w - 4, .y = b.y, .w = 4, .h = 1 }, shut);
        }
        x += w;
    }
    a.symButton(.under, x, b.y, .plus, false, .{ .terminal = .{ .on = on_group, .do = .new } }, "+");
}

fn body(a: *App, group: *Group, b: Box) !void {
    const x = &a.shell;
    const f = a.th;
    const p = group.pane;
    const face = a.g.terminalFace();
    const size = textSize(a) orelse return error.NoFont;
    const all = a.toEdge(.{ .x = b.x, .y = b.y + 1, .w = b.w, .h = b.h - 1 });
    const cw = @max(@round(a.g.width(face, size, "0")), 3);
    const ch = @max(@round(size * switch (a.set.terminal_line_height) {
        .comfortable => 1.618,
        .standard => 1.3,
        .custom => @as(f32, @floatFromInt(a.set.terminal_line_height_custom)) / 100,
    }), 6);
    const pad = @round(a.t.cw);
    const cols: u16 = @intFromFloat(std.math.clamp(@floor((all.w - 2 * pad - a.t.cw) / cw), 2, 1000));
    const rows: u16 = @intFromFloat(std.math.clamp(@floor(all.h / ch), 1, 1000));
    const cell: [2]u32 = .{ @intFromFloat(cw), @intFromFloat(ch) };
    if (group.now() == null) {
        try group.shells.ensureUnusedCapacity(a.gpa, 1);
        group.front = group.shells.items.len;
        group.shells.appendAssumeCapacity(try .create(a, cols, rows));
    }
    const s = group.now().?;
    if (s.t.cursor.default_style != shape(a)) s.t.setDefaultCursorStyle(shape(a));
    try s.resize(cols, rows, cell);
    s.colors(a);
    try s.render.update(a.gpa, &s.t);

    p.text = .{ .x = all.x + pad, .y = all.y, .cw = cw, .ch = ch };
    p.seen = all;
    const g = &p.grid;
    g.open = true;
    g.frame += 1;
    g.size = size;
    g.faces = .{ face, if (face == .code) .italic else .terminal_italic };
    g.cols = cols;
    g.rows = rows;
    g.cells.clearRetainingCapacity();
    try g.cells.appendNTimes(a.gpa, .{}, @as(usize, cols) * rows);

    var palette = s.render.colors.palette;
    for (sixteen(a), palette[0..16]) |c, *to| to.* = rgb(c);
    const flipped = s.t.modes.get(.reverse_colors);
    const fore = colorOf(s.render.colors.foreground);
    const back = colorOf(s.render.colors.background);
    if (flipped) a.shape(.under, all, @splat(0), back);
    const data = s.render.row_data.slice();
    const bar = s.t.screens.active.pages.scrollbar();
    // Prompts often begin with an empty line, which is of no use at the top.
    // Once there is more than fits, everything is where it belongs.
    group.lead = @intFromBool(bar.total <= bar.len and s.t.screens.active_key == .primary and data.len > 1 and
        (if (s.render.cursor.viewport) |v| v.y > 0 else false) and data.items(.selection)[0] == null and
        for (data.items(.cells)[0].slice().items(.raw)) |c| {
            if (c.content_tag != .codepoint or c.style_id != 0 or c.codepoint() != 0 and c.codepoint() != ' ') break false;
        } else true);
    for (data.items(.cells)[group.lead..], data.items(.selection)[group.lead..], 0..) |cells, marked, y| {
        if (y >= rows) break;
        const line = cells.slice();
        var run: struct { from: usize = 0, ink: ?Color = null } = .{};
        const n = @min(line.len, cols);
        for (0..n + 1) |i| {
            var bg: ?Color = null;
            if (i < n) {
                const raw = line.items(.raw)[i];
                const style: vt.Style = if (raw.style_id != 0) line.items(.style)[i] else .{};
                var ink = colorOf(style.fg(.{ .default = rgb(fore), .palette = &palette }));
                if (style.bg(&raw, &palette)) |c| bg = colorOf(c);
                if (style.flags.inverse) {
                    const was = bg orelse back;
                    bg = ink;
                    ink = was;
                }
                if (style.flags.faint) ink = ink.mix(bg orelse back, 0.45);
                const to = &g.cells.items[y * cols + i];
                const wide = raw.wide;
                to.cp = if (wide == .spacer_tail) 0 else raw.codepoint();
                if (to.cp == 0 and wide != .spacer_tail or style.flags.invisible) to.cp = ' ';
                if (raw.content_tag == .codepoint_grapheme and line.items(.grapheme)[i].len > 0) for (line.items(.grapheme)[i]) |cp| term.addMark(to, @intCast(cp));
                to.style = .{ .fg = ink, .bold = style.flags.bold, .italic = style.flags.italic, .underline = style.flags.underline != .none, .strike = style.flags.strikethrough };
            }
            if (i < n and std.meta.eql(bg, run.ink)) continue;
            if (run.ink) |c| a.shape(.under, .{ .x = p.text.x + @as(f32, @floatFromInt(run.from)) * cw, .y = p.text.y + @as(f32, @floatFromInt(y)) * ch, .w = @as(f32, @floatFromInt(i - run.from)) * cw, .h = ch }, @splat(0), c);
            run = .{ .from = i, .ink = bg };
        }
        if (marked) |m| a.shape(.under, .{ .x = p.text.x + @as(f32, @floatFromInt(m[0])) * cw, .y = p.text.y + @as(f32, @floatFromInt(y)) * ch, .w = @as(f32, @floatFromInt(m[1] - m[0] + 1)) * cw, .h = ch }, @splat(0), f.selection);
    }

    const cursor = s.render.cursor;
    const active = a.focus == .terminal and a.changes.focused and x.at == group;
    const blinks = active and cursor.visible and switch (a.set.terminal_blinking) {
        .off => false,
        .terminal => cursor.blinking,
        .on => true,
    };
    if (blinks) x.blinks = true;
    const lit = !blinks or @mod(@divFloor(a.t.now() - a.last_input, 530), 2) == 0;
    if (cursor.visible and lit) if (cursor.viewport) |seen| if (seen.y >= group.lead) {
        var v = seen;
        v.y -= group.lead;
        const wide = v.wide_tail or v.x + 1 < cols and g.cells.items[@as(usize, v.y) * cols + v.x + 1].cp == 0;
        const style = cursor.visual_style;
        const at: canvas.Rect = .{
            .x = p.text.x + @as(f32, @floatFromInt(g.across(@intCast(v.x - @intFromBool(v.wide_tail)), @intCast(v.y), style == .bar))) * cw,
            .y = p.text.y + @as(f32, @floatFromInt(v.y)) * ch,
            .w = if (wide) 2 * cw else cw,
            .h = ch,
        };
        const thin = @max(a.u(), 1);
        // Without the keyboard it is there, but fainter or empty.
        const ink = if (active) f.cursor else f.cursor.mix(f.bg, 0.5);
        if (style == .block_hollow or style == .block and !active) {
            for ([_]canvas.Rect{
                .{ .x = at.x, .y = at.y, .w = at.w, .h = thin },
                .{ .x = at.x, .y = at.bottom() - thin, .w = at.w, .h = thin },
                .{ .x = at.x, .y = at.y, .w = thin, .h = at.h },
                .{ .x = at.right() - thin, .y = at.y, .w = thin, .h = at.h },
            }) |q| a.shape(.under, q, @splat(0), ink);
        } else switch (style) {
            .bar => a.shape(.under, .{ .x = at.x, .y = at.y, .w = @max(thin, 2), .h = at.h }, @splat(0), ink),
            .underline => a.shape(.under, .{ .x = at.x, .y = at.bottom() - @max(thin, 2), .w = at.w, .h = @max(thin, 2) }, @splat(0), ink),
            else => {
                a.shape(.under, at, @splat(1), ink);
                g.cells.items[@as(usize, v.y) * cols + v.x - @intFromBool(v.wide_tail)].style.fg = f.bg;
            },
        }
    };

    if (bar.total > bar.len and a.set.terminal_scrollbar) a.addBar(.{ .of = .terminal, .pane = p.slot }, .{ .x = all.right() - a.t.cw, .y = all.y, .w = a.t.cw, .h = all.h }, false, bar.offset, bar.total - bar.len, @as(f32, @floatFromInt(bar.len)) / @as(f32, @floatFromInt(bar.total)));
}

test "keys for programs" {
    const t = std.testing;
    var buf: [64]u8 = undefined;
    const o: vt.input.KeyEncodeOptions = .default;
    for ([_]struct { u21, term.Mods, []const u8 }{
        .{ 'c', .{ .ctrl = true }, "\x03" },
        .{ 'd', .{ .ctrl = true }, "\x04" },
        .{ '[', .{ .ctrl = true }, "\x1b" },
        .{ ' ', .{ .ctrl = true }, "\x00" },
        .{ 'b', .{ .alt = true }, "\x1bb" },
        .{ 'b', .{ .alt = true, .shift = true }, "\x1bB" },
        .{ key.enter, .{}, "\r" },
        .{ key.tab, .{}, "\t" },
        .{ key.tab, .{ .shift = true }, "\x1b[Z" },
        .{ key.backspace, .{}, "\x7f" },
        .{ key.escape, .{}, "\x1b" },
        .{ key.up, .{}, "\x1b[A" },
        .{ key.left, .{ .ctrl = true }, "\x1b[1;5D" },
        .{ key.delete, .{}, "\x1b[3~" },
        .{ key.f1, .{}, "\x1bOP" },
        .{ key.f1 + 4, .{}, "\x1b[15~" },
    }) |x| try t.expectEqualStrings(x[2], encode(&buf, x[0], x[1], o));
    var app = o;
    app.cursor_key_application = true;
    try t.expectEqualStrings("\x1bOA", encode(&buf, key.up, .{}, app));
}
