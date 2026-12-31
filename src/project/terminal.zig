//! A shell in a panel below the code. libghostty keeps the screen and turns
//! keys into what programs expect; this draws it and starts the shell. There is
//! one shell for each window, which goes on while the panel is hidden.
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

pub const Act = enum { screen, head, close };

/// Milliseconds between two pictures of what arrives.
const frame = 8;

pub const State = struct {
    open: bool = false,
    /// Its cells are drawn as those of code are. It is in no view.
    pane: ?*panes.Pane = null,
    shell: ?*Shell = null,
    /// There is output that is not on the screen yet.
    unseen: bool = false,
    /// Where the mouse went down, until it moves.
    from: ?[2]u16 = null,
    /// The program is told of the mouse, until the button is let go.
    held: ?vt.input.MouseButton = null,

    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.shell) |x| x.destroy();
        if (s.pane) |p| panes.destroy(gpa, p);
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

    fn create(a: *App, cols: u16, rows: u16) !*Shell {
        const s = try a.gpa.create(Shell);
        errdefer a.gpa.destroy(s);
        s.* = .{ .gpa = a.gpa, .t = undefined, .stream = undefined, .job = undefined, .tty = undefined };
        s.t = try .init(a.io, a.gpa, .{ .cols = cols, .rows = rows, .max_scrollback_bytes = 16 << 20 });
        errdefer s.t.deinit(a.gpa);
        s.stream = s.t.vtStream();
        errdefer s.stream.deinit();
        s.stream.handler.effects.write_pty = answer;
        s.stream.handler.effects.device_attributes = attributes;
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

        var env = try a.env.clone(a.gpa);
        defer env.deinit();
        for ([_][2][]const u8{ .{ "TERM", "xterm-256color" }, .{ "COLORTERM", "truecolor" }, .{ "TERM_PROGRAM", "editz" }, .{ "PWD", a.root } }) |x| try env.put(x[0], x[1]);
        const name = env.get("SHELL") orelse "/bin/sh";
        s.job = try runner.Job.start(a, .{
            // A session of its own, with this as its terminal.
            .argv = &.{ "setsid", "--ctty", if (name.len > 0) name else "/bin/sh" },
            .cwd = .{ .path = a.root },
            .environ_map = &env,
            .stdin = .{ .file = end },
            .stdout = .{ .file = end },
            .stderr = .{ .file = end },
        }, s.tty);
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

    fn mouse(s: *const Shell) bool {
        return s.t.flags.mouse_event != .none;
    }
    fn pin(s: *Shell, at: [2]u16) ?vt.Pin {
        return s.t.screens.active.pages.pin(.{ .viewport = .{ .x = at[0], .y = at[1] } });
    }
};

fn rgb(c: Color) vt.color.RGB {
    return .{ .r = c.r, .g = c.g, .b = c.b };
}
fn colorOf(c: vt.color.RGB) Color {
    return .{ .r = c.r, .g = c.g, .b = c.b };
}

// ---- showing and hiding ----------------------------------------------------

pub fn toggle(a: *App) !void {
    const s = &a.shell;
    if (s.open) return hide(a);
    s.open = true;
    a.run.open = false;
    a.focus = .terminal;
}
pub fn hide(a: *App) void {
    a.shell.open = false;
    a.shell.from = null;
    if (a.focus == .terminal) a.focus = .code;
}
/// Another project was opened.
pub fn forget(a: *App) void {
    hide(a);
    if (a.shell.shell) |x| x.destroy();
    a.shell.shell = null;
}

pub fn patience(a: *App) i32 {
    const s = a.shell.shell orelse return 1000;
    if (s.late.items.len > 0) return 10;
    if (a.shell.unseen or s.job.waiting()) return @intCast(std.math.clamp(frame - (a.t.now() - a.last_draw), 1, frame));
    return 1000;
}

pub fn tick(a: *App) !bool {
    const x = &a.shell;
    const s = x.shell orelse return false;
    if (s.late.items.len > 0) s.push();
    // First, so that nothing is missed that came before the end.
    const done = s.job.done.load(.acquire);
    while (s.job.next()) |c| {
        defer s.job.free(c);
        s.stream.nextSlice(c.bytes);
        x.unseen = true;
    }
    if (done) {
        // As when a terminal's window closes. The next one is a new shell.
        s.destroy();
        x.shell = null;
        x.unseen = false;
        hide(a);
        a.git.stale = true;
        return true;
    }
    if (!x.unseen or a.t.now() - a.last_draw < frame) return false;
    x.unseen = false;
    return x.open;
}

// ---- keys ------------------------------------------------------------------

pub fn typed(a: *App, s: []const u8) void {
    const x = a.shell.shell orelse return;
    x.t.screens.active.clearSelection();
    x.t.scrollViewport(.bottom);
    x.write(s);
}
pub fn pasted(a: *App, s: []const u8) !void {
    const x = a.shell.shell orelse return;
    var out: std.Io.Writer.Allocating = .init(a.frame.allocator());
    try vt.input.encodePasteWriter(&out.writer, s, .fromTerminal(&x.t));
    typed(a, out.written());
}

/// The editor's own keys. All others are for the programs.
fn command(a: *App, code: u21, mods: term.Mods) ?@import("../ui/commands.zig").Cmd {
    const c = a.lookup(code, mods) orelse return null;
    return switch (c) {
        .terminal, .quit, .bigger, .smaller, .normal_size => if (mods.ctrl or c == .terminal) c else null,
        else => if (mods.ctrl and mods.shift) c else null,
    };
}

pub fn press(a: *App, code: u21, mods: term.Mods) !void {
    const s = a.shell.shell orelse return;
    if (mods.ctrl and mods.shift and !mods.alt) {
        if (code == 'c') return copy(a);
        if (code == 'v') return a.paste();
    }
    if (mods.shift and !mods.ctrl and (code == key.page_up or code == key.page_down)) {
        const by: isize = @max(@as(isize, s.t.rows) - 1, 1);
        return s.t.scrollViewport(.{ .delta = if (code == key.page_up) -by else by });
    }
    if (command(a, code, mods)) |c| return a.command(c);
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
    const s = a.shell.shell orelse return;
    const screen = s.t.screens.active;
    const sel = screen.selection orelse return;
    const text = try screen.selectionString(a.gpa, .{ .sel = sel });
    defer a.gpa.free(text);
    if (text.len > 0) try a.setClip(text);
}

// ---- mouse -----------------------------------------------------------------

/// The cell under the mouse, and how many rows it is above or below them all.
fn spot(a: *const App, s: *const Shell) struct { at: [2]u16, beyond: isize } {
    const m = a.shell.pane.?.text;
    const x: i32 = @intFromFloat(@floor((a.mouse.x - m.x) / m.cw));
    const y: i32 = @intFromFloat(@floor((a.mouse.y - m.y) / m.ch));
    const last = @as(i32, s.t.rows) - 1;
    return .{
        .at = .{ @intCast(std.math.clamp(x, 0, @as(i32, s.t.cols) - 1)), @intCast(std.math.clamp(y, 0, last)) },
        .beyond = if (y < 0) y else @max(y - last, 0),
    };
}

/// Tell the program of the mouse.
fn report(a: *App, s: *Shell, action: vt.input.MouseAction, button: ?vt.input.MouseButton, mods: term.Mods) void {
    const m = a.shell.pane.?.text;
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
        .pos = .{ .x = a.mouse.x - m.x, .y = a.mouse.y - m.y },
    }, o) catch return;
    s.write(w.buffered());
}

pub fn click(a: *App, act: Act, m: term.Mouse, times: usize) !void {
    const x = &a.shell;
    if (act == .close) return hide(a);
    a.focus = .terminal;
    const s = x.shell orelse return;
    if (act != .screen or x.pane == null) return;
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
}
pub fn drag(a: *App) !void {
    const x = &a.shell;
    const s = x.shell orelse return;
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
    x.from = null;
    const b = x.held orelse return;
    if (x.shell) |s| report(a, s, .release, b, mods);
    x.held = null;
}
pub fn wheel(a: *App, up: bool, mods: term.Mods) void {
    const s = a.shell.shell orelse return;
    const n: usize = @intCast(a.set.wheel);
    if (s.mouse() and !mods.shift) return report(a, s, .press, if (up) .four else .five, mods);
    if (s.t.screens.active_key == .alternate) {
        // Pagers have nothing to scroll back to, but know the arrows.
        var buf: [32]u8 = undefined;
        const k = encode(&buf, if (up) key.up else key.down, .{}, .fromTerminal(&s.t));
        for (0..n) |_| s.write(k);
        return;
    }
    const by: isize = @intCast(n);
    s.t.scrollViewport(.{ .delta = if (up) -by else by });
}
pub fn scrollTo(a: *App, row: usize) void {
    if (a.shell.shell) |s| s.t.scrollViewport(.{ .row = row });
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
    // The edge above is that of the other panel, and so is the height.
    a.run.box = b;
    const edge: ui.Act = .{ .run = .{ .do = .edge } };
    a.shape(.under, .{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, @splat(0), if (a.hovered(edge) or a.drag == .run_edge) f.accent else f.border);
    a.hit(b, .{ .terminal = .screen });
    a.hit(.{ .x = b.x, .y = b.y, .w = b.w, .h = 1 }, .{ .terminal = .head });
    a.sym(.under, b.x + 1, b.y, .terminal, if (a.focus == .terminal) f.accent else f.dim, ">_");
    a.symButton(.under, b.x + b.w - 5, b.y, .close, false, .{ .terminal = .close }, "×");
    defer a.hitRect(.{ .x = r.x, .y = r.y - 3 * k, .w = r.w, .h = 6 * k }, edge);
    body(a, b) catch |e| {
        _ = a.put(b.x + 2, b.y + 1, b.w - 4, f.failure, a.print("The terminal does not work: {s}", .{@errorName(e)}));
        return;
    };
    const title = if (s.shell.?.t.getTitle()) |x| (if (x.len > 0) x else "Terminal") else "Terminal";
    _ = a.put(b.x + 4, b.y, @max(b.w - 12, 0), if (a.focus == .terminal) f.fg else f.dim, a.print("{s}", .{title}));
}

fn body(a: *App, b: Box) !void {
    const x = &a.shell;
    const f = a.th;
    if (x.pane == null) x.pane = try panes.create(a.gpa, 0);
    const p = x.pane.?;
    const size = a.codeSize() orelse return error.NoFont;
    const all = a.toEdge(.{ .x = b.x, .y = b.y + 1, .w = b.w, .h = b.h - 1 });
    const cw = @max(@round(a.g.width(.code, size, "0")), 3);
    const ch = @max(@round(size * 1.3), 6);
    const pad = @round(a.t.cw);
    const cols: u16 = @intFromFloat(std.math.clamp(@floor((all.w - 2 * pad - a.t.cw) / cw), 2, 1000));
    const rows: u16 = @intFromFloat(std.math.clamp(@floor(all.h / ch), 1, 1000));
    const cell: [2]u32 = .{ @intFromFloat(cw), @intFromFloat(ch) };
    if (x.shell == null) x.shell = try .create(a, cols, rows);
    const s = x.shell.?;
    try s.resize(cols, rows, cell);
    s.colors(a);
    try s.render.update(a.gpa, &s.t);

    p.text = .{ .x = all.x + pad, .y = all.y, .cw = cw, .ch = ch };
    p.seen = all;
    const g = &p.grid;
    g.open = true;
    g.frame += 1;
    g.size = size;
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
    for (data.items(.cells), data.items(.selection), 0..) |cells, marked, y| {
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
                if (raw.content_tag == .codepoint_grapheme and line.items(.grapheme)[i].len > 0) to.mark = line.items(.grapheme)[i][0];
                to.style = .{ .fg = ink, .bold = style.flags.bold, .italic = style.flags.italic, .underline = style.flags.underline != .none, .strike = style.flags.strikethrough };
            }
            if (i < n and std.meta.eql(bg, run.ink)) continue;
            if (run.ink) |c| a.shape(.under, .{ .x = p.text.x + @as(f32, @floatFromInt(run.from)) * cw, .y = p.text.y + @as(f32, @floatFromInt(y)) * ch, .w = @as(f32, @floatFromInt(i - run.from)) * cw, .h = ch }, @splat(0), c);
            run = .{ .from = i, .ink = bg };
        }
        if (marked) |m| a.shape(.under, .{ .x = p.text.x + @as(f32, @floatFromInt(m[0])) * cw, .y = p.text.y + @as(f32, @floatFromInt(y)) * ch, .w = @as(f32, @floatFromInt(m[1] - m[0] + 1)) * cw, .h = ch }, @splat(0), f.selection);
    }

    const cursor = s.render.cursor;
    if (cursor.visible) if (cursor.viewport) |v| {
        const wide = v.wide_tail or v.x + 1 < cols and g.cells.items[@as(usize, v.y) * cols + v.x + 1].cp == 0;
        const at: canvas.Rect = .{
            .x = p.text.x + @as(f32, @floatFromInt(v.x - @intFromBool(v.wide_tail))) * cw,
            .y = p.text.y + @as(f32, @floatFromInt(v.y)) * ch,
            .w = if (wide) 2 * cw else cw,
            .h = ch,
        };
        const thin = @max(a.u(), 1);
        const ink = f.cursor;
        if (a.focus != .terminal or !a.changes.focused) {
            for ([_]canvas.Rect{
                .{ .x = at.x, .y = at.y, .w = at.w, .h = thin },
                .{ .x = at.x, .y = at.bottom() - thin, .w = at.w, .h = thin },
                .{ .x = at.x, .y = at.y, .w = thin, .h = at.h },
                .{ .x = at.right() - thin, .y = at.y, .w = thin, .h = at.h },
            }) |q| a.shape(.under, q, @splat(0), ink);
        } else switch (cursor.visual_style) {
            .bar => a.shape(.under, .{ .x = at.x, .y = at.y, .w = @max(thin, 2), .h = at.h }, @splat(0), ink),
            .underline => a.shape(.under, .{ .x = at.x, .y = at.bottom() - @max(thin, 2), .w = at.w, .h = @max(thin, 2) }, @splat(0), ink),
            else => {
                a.shape(.under, at, @splat(1), ink);
                g.cells.items[@as(usize, v.y) * cols + v.x - @intFromBool(v.wide_tail)].style.fg = f.bg;
            },
        }
    };

    const bar = s.t.screens.active.pages.scrollbar();
    if (bar.total > bar.len) a.addBar(.{ .of = .terminal }, .{ .x = all.right() - a.t.cw, .y = all.y, .w = a.t.cw, .h = all.h }, false, bar.offset, bar.total - bar.len, @as(f32, @floatFromInt(bar.len)) / @as(f32, @floatFromInt(bar.total)));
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
