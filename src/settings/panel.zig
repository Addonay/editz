//! The settings window: pages on the left, search on top, and controls that
//! take effect at once behind it.
const std = @import("std");
const term = @import("../screen/term.zig");
const theme = @import("../screen/theme.zig");
const syntax = @import("../syntax/syntax.zig");
const settings = @import("settings.zig");
const ui = @import("../ui/ui.zig");
const files = @import("../project/files.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Box = ui.Box;
const Color = canvas.Color;
const Rect = canvas.Rect;
const Page = settings.Page;
const key = term.key;

pub const Entry = union(enum) { setting: usize, theme: usize, color: theme.Role, key: usize, text: settings.Text };
pub const Filter = enum { all, changed, unset };

pub const Act = union(enum) {
    page: Page,
    row: usize,
    /// Pick option `n` of a choice, or flip a toggle.
    option: struct { row: usize, n: usize },
    step: struct { row: usize, up: bool },
    /// Type the number of a row.
    number: usize,
    reset: usize,
    slider: usize,
    hex,
    search,
    close,
    // Only in the pixel window:
    section: usize,
    filter: Filter,
    file,
    menu: usize,
    menu_close,
    save_key,
    clear_key,
    cancel_key,
    nothing,
};

pub const State = struct {
    page: Page = .general,
    row: usize = 0,
    top: usize = 0,
    /// Scroll to the row on the next draw.
    follow: bool = true,
    query: ui.Input = .{},
    entries: std.ArrayList(Entry) = .empty,
    /// The section each entry is in.
    section: std.ArrayList(u8) = .empty,
    filter: Filter = .all,
    /// Pixels scrolled, in the pixel window.
    scroll: f32 = 0,
    /// Put the heading of the selected row at the top.
    to_heading: bool = false,
    /// The key pressed so far, before it is saved.
    draft: ?settings.Bind = null,
    menu: ?settings.Text = null,
    menu_in: ui.Input = .{},
    menu_items: std.ArrayList([]const u8) = .empty,
    menu_row: usize = 0,
    menu_scroll: f32 = 0,
    menu_follow: bool = true,
    /// The colour being changed, as hue, saturation, lightness. Kept apart
    /// from the colour itself, since greys have no hue to go back to.
    hsl: [3]f32 = .{ 0, 0, 0 },
    hsl_of: ?theme.Role = null,
    bar: usize = 0,
    editing: bool = false,
    /// The number of the selected row is being typed.
    typing: bool = false,
    number: ui.Input = .{},
    hex: ui.Input = .{},
    sliders: [3]Rect = @splat(.{ .x = 0, .y = 0, .w = 1, .h = 1 }),
    /// The command waiting for its new key.
    recording: ?usize = null,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.query.buf.deinit(gpa);
        s.hex.buf.deinit(gpa);
        s.number.buf.deinit(gpa);
        s.entries.deinit(gpa);
        s.section.deinit(gpa);
        s.menu_in.buf.deinit(gpa);
        s.menu_items.deinit(gpa);
    }
};

// ---- state -----------------------------------------------------------------

pub fn open(a: *App, page: Page) !void {
    try a.loadThemes();
    const p = &a.panel;
    p.query.buf.clearRetainingCapacity();
    p.query.cur = 0;
    p.query.all = false;
    a.focus = .settings;
    a.hover = null;
    try show(a, page);
}

/// Open at the keys of a command, ready for new ones.
pub fn changeKey(a: *App, c: ui.Cmd) !void {
    try open(a, .keymap);
    const p = &a.panel;
    for (p.entries.items, 0..) |e, i| if (e == .key and ui.commands[e.key].cmd == c) {
        p.row = i;
        p.follow = true;
        p.recording = e.key;
        p.draft = null;
    };
}

pub fn close(a: *App) !void {
    try enterNumber(a);
    a.panel.recording = null;
    a.panel.editing = false;
    a.panel.menu = null;
    a.panel.draft = null;
    a.focus = .code;
    try dropPreview(a);
}

fn show(a: *App, page: Page) !void {
    const p = &a.panel;
    p.page = page;
    p.row = 0;
    p.top = 0;
    p.follow = true;
    p.editing = false;
    p.typing = false;
    p.recording = null;
    p.draft = null;
    p.menu = null;
    p.hsl_of = null;
    p.scroll = 0;
    p.filter = .all;
    try dropPreview(a);
    try list(a);
    // Start on the theme in use.
    if (page == .appearance) for (p.entries.items, 0..) |e, i| if (e == .theme and std.mem.eql(u8, a.themes.items[e.theme].name, a.store.theme)) {
        p.row = i;
    };
}

/// Themes are shown while moving over them, and kept only when chosen.
fn dropPreview(a: *App) !void {
    if (a.preview == null) return;
    a.preview = null;
    try a.retheme();
}

fn matches(q: []const u8, texts: []const []const u8) bool {
    // Every word has to appear somewhere.
    var it = std.mem.tokenizeScalar(u8, q, ' ');
    while (it.next()) |w| {
        for (texts) |t| {
            if (@import("../text/text.zig").find(t, w, true) != null) break;
        } else return false;
    }
    return true;
}

fn list(a: *App) !void {
    const p = &a.panel;
    const q = p.query.buf.items;
    p.entries.clearRetainingCapacity();
    p.section.clearRetainingCapacity();
    const all = q.len > 0;
    const pixels = a.g.ready(a);
    // The keymap page searches only itself.
    const keys_only = all and p.page == .keymap;
    // Among everything, commands come after the settings.
    for (0..if (all and !keys_only) 2 else 1) |pass| for (settings.sections, 0..) |x, n| {
        if ((!all or keys_only) and x.page != p.page) continue;
        if (all and !keys_only and (x.list == .keys) != (pass == 1)) continue;
        const page = settings.pageTitle(x.page);
        const from = p.entries.items.len;
        if (x.list == .themes) for (a.themes.items, 0..) |t, i| if (matches(q, &.{ t.name, "theme" })) try p.entries.append(a.gpa, .{ .theme = i });
        // Fonts and pictures mean nothing without pixels.
        if (pixels) for (x.texts) |t| if (matches(q, &(settings.textTitle(t) ++ .{ page, x.title }))) try p.entries.append(a.gpa, .{ .text = t });
        for (settings.infos, 0..) |s, i| if (s.page == x.page and std.mem.eql(u8, s.section, x.title) and (pixels or !(std.mem.eql(u8, x.title, "UI font") or std.mem.eql(u8, x.title, "Code font"))) and (a.set.line_height == .custom or !std.mem.eql(u8, s.field, "line_height_custom")) and matches(q, &.{ s.title, s.about, page, x.title })) try p.entries.append(a.gpa, .{ .setting = i });
        if (x.list == .colors) for (std.enums.values(theme.Role)) |r| if (matches(q, &.{ theme.roleTitle(r), "colour color" })) try p.entries.append(a.gpa, .{ .color = r });
        if (x.list == .keys) for (ui.commands, 0..) |c, i| {
            const keys = a.keysOf(c.cmd);
            const own = a.store.keysOf(@tagName(c.cmd)) != null;
            if (p.page == .keymap) switch (p.filter) {
                .all => {},
                .changed => if (!own) continue,
                .unset => if (keys.len > 0) continue,
            };
            // Also found by the key itself.
            var names: [4][]const u8 = @splat("");
            for (names[0..@min(keys.len, 4)], keys[0..@min(keys.len, 4)]) |*s, k| s.* = settings.bindName(a.frame.allocator(), k);
            if (matches(q, &.{ c.title, "key", names[0], names[1], names[2], names[3] })) try p.entries.append(a.gpa, .{ .key = i });
        };
        try p.section.appendNTimes(a.gpa, @intCast(n), p.entries.items.len - from);
    };
    p.row = @min(p.row, p.entries.items.len -| 1);
}

pub fn current(a: *App) ?Entry {
    const p = &a.panel;
    return if (p.row < p.entries.items.len) p.entries.items[p.row] else null;
}

fn select(a: *App, row: usize) !void {
    const p = &a.panel;
    if (row >= p.entries.items.len) return;
    if (p.row != row) try enterNumber(a);
    p.row = row;
    p.editing = false;
    switch (p.entries.items[row]) {
        .theme => |i| if (a.preview != i) {
            a.preview = i;
            try a.retheme();
        },
        else => try dropPreview(a),
    }
}

// ---- changing things -------------------------------------------------------

fn change(a: *App, by: i32) !void {
    const e = current(a) orelse return;
    switch (e) {
        .setting => |i| {
            const s = settings.infos[i];
            const v = settings.get(&a.set, s.field);
            if (settings.isToggle(s)) settings.put(&a.set, s, if (by == 0) 1 - v else @intFromBool(by > 0)) //
            else if (s.labels.len > 0) {
                const n: i32 = @intCast(s.labels.len);
                settings.put(&a.set, s, if (by == 0) @mod(v + 1, n) else std.math.clamp(v + by, 0, n - 1));
            } else {
                settings.put(&a.set, s, v + by * s.step);
                if (a.panel.typing) try startNumber(a);
            }
            try relist(a);
        },
        .color => {
            const p = &a.panel;
            if (by == 0) return edit(a);
            const step: f32 = if (p.bar == 0) 1.0 / 72.0 else 0.02;
            const v = p.hsl[p.bar] + @as(f32, @floatFromInt(by)) * step;
            p.hsl[p.bar] = if (p.bar == 0) @mod(v, 1) else std.math.clamp(v, 0, 1);
            try applyColor(a);
        },
        else => {},
    }
}

/// Some settings only matter with others.
fn relist(a: *App) !void {
    const e = current(a) orelse return;
    try list(a);
    for (a.panel.entries.items, 0..) |x, i| if (std.meta.eql(x, e)) {
        a.panel.row = i;
    };
}

/// Take the keyboard for the number of the selected row.
fn startNumber(a: *App) !void {
    const e = current(a) orelse return;
    if (e != .setting) return;
    const s = settings.infos[e.setting];
    if (settings.isToggle(s) or s.labels.len > 0) return;
    a.panel.typing = true;
    try a.panel.number.set(a.gpa, s.show(a.frame.allocator(), settings.get(&a.set, s.field)));
}

/// Use the number that was typed.
fn enterNumber(a: *App) !void {
    const p = &a.panel;
    if (!p.typing) return;
    p.typing = false;
    const e = current(a) orelse return;
    if (e != .setting) return;
    const s = settings.infos[e.setting];
    const v = s.parse(p.number.buf.items) orelse {
        if (std.mem.trim(u8, p.number.buf.items, " ").len > 0) a.say(true, "“{s}” is not a number", .{p.number.buf.items});
        return;
    };
    settings.put(&a.set, s, v);
}

/// Take the keyboard for the colour's own fields.
fn edit(a: *App) !void {
    a.panel.editing = true;
    try syncHex(a);
}

fn syncHex(a: *App) !void {
    const e = current(a) orelse return;
    if (e != .color) return;
    var tmp: [7]u8 = undefined;
    try a.panel.hex.set(a.gpa, hexOf(a.th.roles.get(e.color), &tmp));
}

pub fn hexOf(c: Color, tmp: *[7]u8) []const u8 {
    return std.fmt.bufPrint(tmp, "#{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b }) catch unreachable;
}

fn applyColor(a: *App) !void {
    const e = current(a) orelse return;
    if (e != .color) return;
    try a.store.setColor(a.store.theme, e.color, theme.fromHsl(a.panel.hsl));
    try a.retheme();
    try syncHex(a);
}

fn applyHex(a: *App) !void {
    const e = current(a) orelse return;
    if (e != .color or a.panel.hex.buf.items.len < 6) return;
    const c = theme.parse(a.panel.hex.buf.items) orelse return;
    try a.store.setColor(a.store.theme, e.color, c.alpha(1));
    a.panel.hsl_of = null;
    try a.retheme();
}

pub fn isChanged(a: *App, e: Entry) bool {
    return switch (e) {
        .setting => |i| settings.get(&a.set, settings.infos[i].field) != settings.get(&a.store.base, settings.infos[i].field),
        .theme => false,
        .text => |t| a.store.texts.get(t).len > 0,
        .color => |r| a.store.colorsOf(a.store.theme).get(r) != null,
        .key => |i| a.store.keysOf(@tagName(ui.commands[i].cmd)) != null,
    };
}

fn reset(a: *App) !void {
    const e = current(a) orelse return;
    switch (e) {
        .setting => |i| {
            settings.put(&a.set, settings.infos[i], settings.get(&a.store.base, settings.infos[i].field));
            try relist(a);
        },
        .theme => {},
        .text => |t| try setText(a, t, ""),
        .color => |r| {
            if (!isChanged(a, e)) return;
            try a.store.setColor(a.store.theme, r, null);
            a.panel.hsl_of = null;
            try a.retheme();
        },
        .key => |i| a.store.resetKeys(@tagName(ui.commands[i].cmd)),
    }
}

/// What Enter and a click do.
fn activate(a: *App) !void {
    const e = current(a) orelse return;
    switch (e) {
        .setting => |i| if (settings.isToggle(settings.infos[i]) or settings.infos[i].labels.len > 0) try change(a, 0) else try startNumber(a),
        .theme => |i| {
            try a.store.setTheme(a.themes.items[i].name);
            a.preview = null;
            try a.retheme();
        },
        .color => try edit(a),
        .key => |i| {
            a.panel.recording = i;
            a.panel.draft = null;
        },
        .text => |t| try openMenu(a, t),
    }
}

fn setText(a: *App, t: settings.Text, v: []const u8) !void {
    try a.store.setText(t, v);
    switch (t) {
        .ui_font, .code_font => a.g.loadFonts(a),
        .icon_theme => a.g.pickIcons(a),
    }
    if (a.g.state != .ready) {
        // A font that cannot be read must not take this window away.
        try a.store.setText(t, "");
        a.g.loadFonts(a);
        a.say(true, "Cannot use the font {s}", .{v});
    }
}

pub fn textValue(a: *App, t: settings.Text) []const u8 {
    const v = switch (t) {
        .ui_font => a.g.uiFont(a),
        .code_font => a.g.codeFont(a),
        .icon_theme => a.g.iconTheme(a),
    };
    return if (v.len > 0) v else @import("../screen/gui.zig").Gui.plain_icons;
}

fn openMenu(a: *App, t: settings.Text) !void {
    const p = &a.panel;
    p.menu = t;
    p.menu_in.buf.clearRetainingCapacity();
    p.menu_in.cur = 0;
    p.menu_in.all = false;
    try listMenu(a);
    for (p.menu_items.items, 0..) |s, i| if (std.mem.eql(u8, s, textValue(a, t))) {
        p.menu_row = i;
    };
}

fn listMenu(a: *App) !void {
    const p = &a.panel;
    const q = p.menu_in.buf.items;
    p.menu_items.clearRetainingCapacity();
    p.menu_row = 0;
    p.menu_scroll = 0;
    p.menu_follow = true;
    switch (p.menu orelse return) {
        .ui_font, .code_font => for (a.g.allFamilies(a)) |s| if (matches(q, &.{s})) try p.menu_items.append(a.gpa, s),
        .icon_theme => {
            const plain = @import("../screen/gui.zig").Gui.plain_icons;
            for (a.g.iconThemes(a)) |x| if (matches(q, &.{x.name})) try p.menu_items.append(a.gpa, x.name);
            if (matches(q, &.{plain})) try p.menu_items.append(a.gpa, plain);
        },
    }
}

fn chooseMenu(a: *App, i: usize) !void {
    const p = &a.panel;
    const t = p.menu orelse return;
    p.menu = null;
    if (i < p.menu_items.items.len) try setText(a, t, p.menu_items.items[i]);
}

/// The other command that has this key now.
pub fn takenFrom(a: *App, i: usize, b: settings.Bind) ?ui.Cmd {
    const other = a.lookup(b.code, b.mods) orelse return null;
    return if (other == ui.commands[i].cmd) null else other;
}

fn saveDraft(a: *App) !void {
    const p = &a.panel;
    const i = p.recording orelse return;
    if (p.draft) |b| try record(a, i, b);
    p.recording = null;
    p.draft = null;
}

fn record(a: *App, i: usize, b: settings.Bind) !void {
    a.panel.recording = null;
    const cmd = ui.commands[i].cmd;
    if (a.lookup(b.code, b.mods)) |other| if (other != cmd) {
        // A key does one thing, so the other command gives it up.
        var left: std.ArrayList(settings.Bind) = .empty;
        defer left.deinit(a.gpa);
        for (a.keysOf(other)) |x| if (!std.meta.eql(x, b)) try left.append(a.gpa, x);
        try a.store.setKeys(@tagName(other), left.items);
        a.say(false, "Taken from {s}", .{ui.titleOf(other)});
    };
    try a.store.setKeys(@tagName(cmd), &.{b});
}

// ---- keyboard --------------------------------------------------------------

pub fn typed(a: *App, s: []const u8) !void {
    const p = &a.panel;
    if (p.menu != null) {
        try p.menu_in.insert(a.gpa, s);
        return listMenu(a);
    }
    if (p.recording != null) return a.say(true, "Use Ctrl, Alt or a function key", .{});
    if (p.typing) {
        for (s) |c| if (std.ascii.isDigit(c) or c == '.' or c == '-') try p.number.insert(a.gpa, &.{c});
        return;
    }
    if (p.editing) {
        for (s) |c| if (std.ascii.isHex(c) or c == '#') try p.hex.insert(a.gpa, &.{c});
        return applyHex(a);
    }
    if (p.query.buf.items.len == 0 and std.mem.eql(u8, s, " ")) return activate(a);
    try p.query.insert(a.gpa, s);
    try search(a);
}

fn search(a: *App) !void {
    const p = &a.panel;
    p.row = 0;
    p.top = 0;
    p.scroll = 0;
    p.follow = true;
    p.editing = false;
    try dropPreview(a);
    try list(a);
}

pub fn press(a: *App, code: u21, mods: term.Mods) !void {
    const p = &a.panel;
    if (p.menu != null) {
        const n = p.menu_items.items.len;
        p.menu_follow = true;
        switch (code) {
            key.escape => p.menu = null,
            key.enter => try chooseMenu(a, p.menu_row),
            key.up => p.menu_row = if (p.menu_row == 0) n -| 1 else p.menu_row - 1,
            key.down => p.menu_row = if (p.menu_row + 1 >= n) 0 else p.menu_row + 1,
            key.page_up => p.menu_row -|= 8,
            key.page_down => p.menu_row = @min(p.menu_row + 8, n -| 1),
            else => if (p.menu_in.press(code, mods)) try listMenu(a),
        }
        return;
    }
    if (p.recording) |i| {
        if (a.g.ready(a)) {
            if (code == key.enter and mods.none()) return saveDraft(a);
            if (code == key.escape and mods.none()) {
                p.draft = null;
                p.recording = null;
                return;
            }
        }
        if (code == key.escape and mods.none()) {
            p.recording = null;
            return;
        }
        const function = code >= key.f1 and code < key.f1 + 12;
        if (!mods.ctrl and !mods.alt and !function) return a.say(true, "Use Ctrl, Alt or a function key", .{});
        if (a.g.ready(a)) {
            a.msg_len = 0;
            p.draft = .{ .code = code, .mods = mods };
            return;
        }
        return record(a, i, .{ .code = code, .mods = mods });
    }
    if (p.typing) switch (code) {
        key.escape => {
            p.typing = false;
            return;
        },
        key.enter => return enterNumber(a),
        key.up => return change(a, 1),
        key.down => return change(a, -1),
        key.tab => {
            try enterNumber(a);
            // On to the next number.
            const from = p.row;
            const n = p.entries.items.len;
            for (1..n) |k| {
                const i = (from + (if (mods.shift) n - k else k)) % n;
                if (p.entries.items[i] != .setting) continue;
                const s = settings.infos[p.entries.items[i].setting];
                if (settings.isToggle(s) or s.labels.len > 0) continue;
                try to(a, i);
                return startNumber(a);
            }
            return;
        },
        else => {
            if (code == 'v' and mods.ctrl) return a.command(.paste);
            _ = p.number.press(code, mods);
            return;
        },
    };
    if (p.editing) switch (code) {
        key.escape, key.enter => {
            p.editing = false;
            return;
        },
        key.up => {
            p.bar = (p.bar + 2) % 3;
            return;
        },
        key.down, key.tab => {
            p.bar = (p.bar + 1) % 3;
            return;
        },
        key.left, key.right => return change(a, @as(i32, if (code == key.left) -1 else 1) * @as(i32, if (mods.shift or mods.ctrl) 5 else 1)),
        else => {
            if (code == key.backspace or (code == 'a' and mods.ctrl)) {
                if (p.hex.press(code, mods)) try applyHex(a);
                return;
            }
        },
    };
    const n = p.entries.items.len;
    switch (code) {
        key.escape => if (p.query.buf.items.len > 0) {
            p.query.buf.clearRetainingCapacity();
            p.query.cur = 0;
            try search(a);
        } else try close(a),
        key.up => try to(a, above(a) orelse if (p.row == 0) n -| 1 else p.row - 1),
        key.down => try to(a, below(a) orelse if (p.row + 1 >= n) 0 else p.row + 1),
        key.page_up => try to(a, p.row -| 8),
        key.page_down => try to(a, @min(p.row + 8, n -| 1)),
        key.home => try to(a, 0),
        key.end => try to(a, n -| 1),
        key.left, key.right => if (current(a)) |e| switch (e) {
            .setting, .color => try change(a, if (code == key.left) -1 else 1),
            // Theme cards lie side by side.
            .theme => if (a.g.ready(a)) try to(a, if (code == key.left) p.row -| 1 else @min(p.row + 1, n -| 1)),
            else => {},
        },
        key.enter => try activate(a),
        key.tab => {
            const count = std.enums.values(Page).len;
            const at = @backingInt(p.page);
            p.query.buf.clearRetainingCapacity();
            p.query.cur = 0;
            try show(a, @fromBackingInt(@intCast((at + (if (mods.shift) count - 1 else 1)) % count)));
        },
        key.delete => try reset(a),
        key.backspace => if (p.query.buf.items.len == 0) try reset(a) else {
            if (p.query.press(code, mods)) try search(a);
        },
        else => {
            if (code == 'a' and mods.ctrl) {
                _ = p.query.press(code, mods);
                return;
            }
            const c = a.lookup(code, mods) orelse return;
            switch (c) {
                .settings => try close(a),
                .open, .commands, .projects, .grep, .goto, .quit, .settings_file, .themes => {
                    try close(a);
                    try a.command(c);
                },
                .sidebar, .side_flip, .minimap => try a.command(c),
                else => {},
            }
        },
    }
}

/// Theme cards in one row of the pixel window.
pub const card_columns = 3;

/// The row above or below, where theme cards make that more than one step.
fn above(a: *App) ?usize {
    const p = &a.panel;
    if (!a.g.ready(a) or p.row >= p.entries.items.len) return null;
    if (p.entries.items[p.row] != .theme or p.row < card_columns or p.entries.items[p.row - card_columns] != .theme) return null;
    return p.row - card_columns;
}
fn below(a: *App) ?usize {
    const p = &a.panel;
    const e = p.entries.items;
    if (!a.g.ready(a) or p.row >= e.len or e[p.row] != .theme) return null;
    if (p.row + card_columns < e.len and e[p.row + card_columns] == .theme) return p.row + card_columns;
    // Past the last row of cards.
    for (p.row..e.len) |i| if (e[i] != .theme) return i;
    return null;
}

fn to(a: *App, row: usize) !void {
    try select(a, row);
    a.panel.follow = true;
}

// ---- mouse -----------------------------------------------------------------

pub fn click(a: *App, act: Act) !void {
    const p = &a.panel;
    if (act == .nothing) return;
    if (act != .slider and act != .hex) p.editing = false;
    if (act != .number and act != .step) try enterNumber(a);
    if (act != .save_key and act != .clear_key) p.recording = null;
    if (act != .menu) p.menu = null;
    switch (act) {
        .page => |x| {
            p.query.buf.clearRetainingCapacity();
            p.query.cur = 0;
            try show(a, x);
        },
        .row => |i| {
            if (i >= p.entries.items.len) return;
            const e = p.entries.items[i];
            try select(a, i);
            if (e == .theme or e == .key or e == .text) try activate(a);
        },
        .option => |o| {
            try select(a, o.row);
            const e = current(a) orelse return;
            if (e != .setting) return;
            const s = settings.infos[e.setting];
            if (settings.isToggle(s)) try change(a, 0) else {
                settings.put(&a.set, s, @intCast(o.n));
                try relist(a);
            }
        },
        .step => |o| {
            try select(a, o.row);
            try change(a, if (o.up) 1 else -1);
        },
        .number => |i| {
            const was = p.typing and p.row == i;
            try select(a, i);
            if (was) p.number.all = false else try startNumber(a);
        },
        .reset => |i| {
            try select(a, i);
            try reset(a);
        },
        .slider => |i| {
            p.bar = i;
            p.editing = true;
            a.drag = .slider;
            try slide(a);
        },
        .hex => try edit(a),
        .search, .menu_close, .cancel_key, .nothing => {},
        .close => try close(a),
        .section => |n| {
            if (p.query.buf.items.len > 0 or settings.sections[n].page != p.page) {
                p.query.buf.clearRetainingCapacity();
                p.query.cur = 0;
                try show(a, settings.sections[n].page);
            }
            for (p.section.items, 0..) |x, i| if (x == n) {
                try select(a, i);
                break;
            };
            try dropPreview(a);
            p.to_heading = true;
        },
        .filter => |x| {
            p.filter = x;
            p.row = 0;
            p.scroll = 0;
            try list(a);
        },
        .file => {
            try close(a);
            try a.command(.settings_file);
        },
        .menu => |i| try chooseMenu(a, i),
        .save_key => try saveDraft(a),
        .clear_key => if (p.recording) |i| {
            try a.store.setKeys(@tagName(ui.commands[i].cmd), &.{});
            p.recording = null;
            p.draft = null;
        },
    }
}

/// The mouse pointer over a part of this window.
pub fn pointer(act: Act) []const u8 {
    return switch (act) {
        .number, .search, .hex => "text",
        .nothing, .row => "default",
        .slider => "ew-resize",
        else => "pointer",
    };
}

pub fn slide(a: *App) !void {
    const p = &a.panel;
    const r = p.sliders[p.bar];
    p.hsl[p.bar] = std.math.clamp((a.mouse.x - r.x) / @max(r.w, 1), 0, @as(f32, if (p.bar == 0) 0.999 else 1));
    try applyColor(a);
}

pub fn wheel(a: *App, back: bool) void {
    const p = &a.panel;
    if (a.g.ready(a)) {
        const step = @import("window.zig").unit(a) * @as(f32, if (back) -56 else 56);
        // The window itself knows where the end is.
        if (p.menu != null) p.menu_scroll += step else p.scroll += step;
        return;
    }
    if (back) p.top -|= 2 else p.top = @min(p.top + 2, p.entries.items.len -| 1);
}

// ---- drawing ---------------------------------------------------------------

fn has(a: *App, act: Act) bool {
    return a.hovered(.{ .panel = act });
}
fn hit(a: *App, b: Box, act: Act) void {
    a.hit(b, .{ .panel = act });
}

pub fn draw(a: *App, cols: i32, rows: i32) void {
    const p = &a.panel;
    const f = a.th;
    const k = a.u();
    const w = @min(cols - 2, 118);
    const h = @min(rows - 2, 40);
    const b: Box = .{ .x = @divFloor(cols - w, 2), .y = @divFloor(rows - h, 2), .w = w, .h = h };
    a.popup(b);
    const nav: i32 = if (w >= 76) 24 else 0;
    if (nav > 0) {
        const strip = a.px(.{ .x = b.x, .y = b.y, .w = nav, .h = h }).inset(@max(@round(k / 2), 1));
        a.shape(.pop, strip, .{ 5.5 * k, 0, 0, 5.5 * k }, f.pop.mix(f.bg, 0.55));
        _ = a.t.put(b.x + 3, b.y + 1, nav - 4, .{ .fg = f.fg, .bold = true }, "Settings");
        const icons = [_][]const u8{ "\u{f013}", "\u{f1fc}", "\u{f11c}", "\u{f121}", "\u{f0e7}", "\u{f002}", "\u{f2d0}", "\u{f0db}", "\u{f126}" };
        const gap: i32 = if (h >= 22) 2 else 1;
        for (std.enums.values(Page), 0..) |x, i| {
            const at: Box = .{ .x = b.x + 1, .y = b.y + 4 + @as(i32, @intCast(i)) * gap, .w = nav - 2, .h = 1 };
            if (at.y >= b.y + h - 1) break;
            const on = x == p.page and p.query.buf.items.len == 0;
            var r = a.px(at);
            if (gap == 2) r = .{ .x = r.x, .y = r.y - 2 * k, .w = r.w, .h = r.h + 4 * k };
            if (on) {
                a.shape(.ctl, r, @splat(4 * k), f.pop.mix(f.accent, 0.24));
                a.shape(.ctl, .{ .x = r.x + 2 * k, .y = r.y + r.h * 0.25, .w = @max(1.5 * k, 2), .h = r.h * 0.5 }, @splat(k), f.accent);
            } else if (has(a, .{ .page = x })) a.shape(.ctl, r, @splat(4 * k), f.pop.mix(f.fg, 0.06));
            var tx = at.x + 2;
            if (a.showIcons()) {
                _ = a.put(tx, at.y, 1, if (on) f.accent else f.faint, icons[i]);
                tx += 3;
            }
            _ = a.t.put(tx, at.y, nav - 6, .{ .fg = if (on) f.fg else f.dim, .bold = on }, settings.pageTitle(x));
            hit(a, at, .{ .page = x });
        }
    }
    const main: Box = .{ .x = b.x + nav + 2, .y = b.y + 1, .w = w - nav - 4, .h = h - 2 };

    // Search, and a way out.
    const search_box: Box = .{ .x = main.x, .y = main.y, .w = main.w - 4, .h = 1 };
    a.field(.pop, search_box, &p.query, !p.editing and p.recording == null, "Search settings");
    hit(a, search_box, .search);
    const x: Box = .{ .x = main.x + main.w - 3, .y = main.y, .w = 3, .h = 1 };
    if (has(a, .close)) a.shape(.ctl, a.px(x), @splat(3 * k), f.pop.mix(f.fg, 0.14));
    _ = a.put(x.x + 1, x.y, 1, f.dim, "×");
    hit(a, x, .close);

    const foot = b.y + h - 2;
    const hint = if (p.recording != null)
        "Press the new key    Esc cancel"
    else if (p.editing)
        "↑↓ slider    ←→ adjust, Shift for more    type a hex value    Enter done"
    else if (nav == 0)
        a.print("{s}    Tab next page    Esc close", .{settings.pageTitle(p.page)})
    else
        "↑↓ move    ←→ change    Enter choose    Backspace reset    Tab next page    Esc close";
    if (a.msg_len > 0) {
        _ = a.put(main.x, foot, main.w, if (a.msg_bad) f.warn else f.fg, a.msg[0..a.msg_len]);
    } else _ = a.put(main.x, foot, main.w, f.faint, hint);

    // Colours and themes get a preview on the right.
    const now = current(a);
    const wants = (p.query.buf.items.len == 0 and p.page == .appearance) or (now != null and (now.? == .color or now.? == .theme));
    const side: i32 = if (wants and main.w >= 60) @divFloor(main.w * 9, 20) else 0;
    const body: Box = .{ .x = main.x, .y = main.y + 2, .w = main.w - side - @as(i32, if (side > 0) 2 else 0), .h = foot - main.y - 3 };
    if (body.h < 1) return;
    if (side > 0) {
        const s: Box = .{ .x = main.x + main.w - side, .y = body.y, .w = side, .h = body.h };
        if (now != null and now.? == .color) {
            drawColor(a, s, now.?.color);
            if (s.h >= 17) sample(a, .{ .x = s.x, .y = s.y + 10, .w = s.w, .h = s.h - 10 });
        } else sample(a, s);
    }
    drawList(a, body);
}

fn height(e: Entry) i32 {
    return switch (e) {
        .setting, .text => 3,
        .theme => 2,
        .color, .key => 1,
    };
}

fn drawList(a: *App, b: Box) void {
    const p = &a.panel;
    const f = a.th;
    const k = a.u();
    const items = p.entries.items;
    if (items.len == 0) {
        _ = a.put(b.x + 1, b.y, b.w, f.faint, "Nothing by that name");
        return;
    }
    if (p.follow) {
        p.follow = false;
        if (p.row < p.top) p.top = p.row;
        while (p.top < p.row) : (p.top += 1) {
            var sum: i32 = 0;
            for (items[p.top .. p.row + 1]) |e| sum += height(e);
            if (sum <= b.h) break;
        }
    }
    // Do not scroll past the end.
    var last = items.len;
    var room = b.h;
    while (last > 0 and room >= height(items[last - 1])) : (last -= 1) room -= height(items[last - 1]);
    p.top = @min(p.top, last);

    var y = b.y;
    for (items[p.top..], p.top..) |e, i| {
        const eh = height(e);
        if (y + @min(eh, 2) > b.y + b.h) break;
        const at: Box = .{ .x = b.x, .y = y, .w = b.w - 1, .h = @min(eh, 2) };
        const on = i == p.row;
        const r = a.px(at);
        const pill: Rect = if (eh == 3) .{ .x = r.x, .y = r.y - 3 * k, .w = r.w, .h = r.h + 6 * k } else r;
        if (on) {
            a.shape(.ctl, pill, @splat(4 * k), f.pop.mix(f.fg, 0.07));
            a.shape(.ctl, .{ .x = pill.x, .y = pill.y + pill.h * 0.2, .w = @max(1.5 * k, 2), .h = pill.h * 0.6 }, @splat(k), f.accent);
        } else if (has(a, .{ .row = i })) a.shape(.ctl, pill, @splat(4 * k), f.pop.mix(f.fg, 0.035));
        hit(a, at, .{ .row = i });
        switch (e) {
            .setting => |s| drawSetting(a, at, i, settings.infos[s], on),
            .text => {},
            .theme => |t| drawThemeRow(a, at, a.themes.items[t], on),
            .color => |c| {
                const own = a.th.roles.get(c);
                const sr = a.px(.{ .x = at.x + 2, .y = y, .w = 3, .h = 1 });
                a.shape(.ctl, .{ .x = sr.x, .y = sr.y + 2 * k, .w = sr.w, .h = sr.h - 4 * k }, @splat(2.5 * k), f.pop.mix(f.fg, 0.35));
                a.shape(.ctl, .{ .x = sr.x + 1, .y = sr.y + 2 * k + 1, .w = sr.w - 2, .h = sr.h - 4 * k - 2 }, @splat(2 * k), own);
                const n = a.put(at.x + 6, y, at.w - 16, if (on) f.fg else f.dim, theme.roleTitle(c));
                var tmp: [7]u8 = undefined;
                _ = a.put(at.x + at.w - 8, y, 7, f.faint, a.print("{s}", .{hexOf(own, &tmp)}));
                mark(a, at.x + 7 + n, y, i);
            },
            .key => |c| {
                const cmd = ui.commands[c];
                const n = a.put(at.x + 2, y, @divFloor(at.w, 2), if (on) f.fg else f.dim, cmd.title);
                mark(a, at.x + 3 + n, y, i);
                if (p.recording == c) {
                    const s = "Press a key…";
                    _ = a.t.put(at.x + at.w - 1 - term.width(s), y, 20, .{ .fg = f.accent, .bold = true }, s);
                } else {
                    var x = at.x + at.w - 1;
                    const keys = a.keysOf(cmd.cmd);
                    for (0..keys.len) |j| {
                        const s = settings.bindName(a.frame.allocator(), keys[keys.len - 1 - j]);
                        const n2 = term.width(s) + 2;
                        if (x - n2 < at.x + 6 + n) break;
                        x -= n2;
                        const c2 = a.px(.{ .x = x, .y = y, .w = n2, .h = 1 });
                        a.shape(.ctl, .{ .x = c2.x, .y = c2.y + k, .w = c2.w, .h = c2.h - k }, @splat(2.5 * k), f.pop.mix(f.bg, 0.8));
                        a.shape(.ctl, .{ .x = c2.x, .y = c2.y + k, .w = c2.w, .h = c2.h - 2.5 * k }, @splat(2.5 * k), f.pop.mix(f.fg, 0.14));
                        _ = a.put(x + 1, y, n2, if (on) f.fg else f.dim, s);
                        x -= 1;
                    }
                    if (keys.len == 0) _ = a.put(at.x + at.w - 5, y, 4, f.faint, "none");
                }
            },
        }
        y += eh;
    }
    if (last > 0) {
        const r = a.px(b);
        const part = @as(f32, @floatFromInt(items.len - last)) / @as(f32, @floatFromInt(items.len));
        const h = @max(r.h * part, 8 * k);
        a.shape(.ctl, .{ .x = r.right() - 1.5 * k, .y = r.y + (r.h - h) * @as(f32, @floatFromInt(p.top)) / @as(f32, @floatFromInt(last)), .w = 1.5 * k, .h = h }, @splat(k), f.pop.mix(f.fg, 0.25));
    }
}

/// A dot on what differs from the default; clicking it resets.
fn mark(a: *App, x: i32, y: i32, i: usize) void {
    if (!isChanged(a, a.panel.entries.items[i])) return;
    const over = has(a, .{ .reset = i });
    _ = a.put(x, y, 7, if (over) a.th.fg else a.th.accent, if (over) "↺ reset" else "•");
    hit(a, .{ .x = x - 1, .y = y, .w = 3, .h = 1 }, .{ .reset = i });
}

fn drawSetting(a: *App, at: Box, i: usize, s: settings.Info, on: bool) void {
    const f = a.th;
    const k = a.u();
    const v = settings.get(&a.set, s.field);
    const right = at.x + at.w - 1;
    var left = right;
    if (settings.isToggle(s)) {
        left -= 5;
        const box: Box = .{ .x = left, .y = at.y, .w = 5, .h = 1 };
        const r = a.px(box);
        const h = if (a.t.graphics) @round(r.h * 0.8) else r.h;
        const pill: Rect = .{ .x = r.right() - @max(h * 1.9, r.w * 0.75), .y = r.y + (r.h - h) / 2, .w = @max(h * 1.9, r.w * 0.75), .h = h };
        const over = has(a, .{ .option = .{ .row = i, .n = 0 } });
        a.shape(.ctl, pill, @splat(h / 2), if (v != 0) f.accent else f.pop.mix(f.fg, if (over) 0.32 else 0.22));
        const d = h - 2 * @max(k, 2);
        a.shape(.ctl, .{ .x = if (!a.t.graphics) (if (v != 0) r.right() - a.t.cw else pill.x) else if (v != 0) pill.right() - d - @max(k, 2) else pill.x + @max(k, 2), .y = pill.y + (h - d) / 2, .w = if (a.t.graphics) d else a.t.cw, .h = if (a.t.graphics) d else r.h }, @splat(d / 2), if (v != 0) f.pop.mix(.hex(0xffffff), 0.96) else f.pop.mix(f.fg, 0.75));
        hit(a, .{ .x = box.x - 1, .y = at.y, .w = 7, .h = 1 }, .{ .option = .{ .row = i, .n = 0 } });
    } else if (s.labels.len > 0) {
        for (s.labels) |l| left -= term.width(l) + 2;
        const r = a.px(.{ .x = left, .y = at.y, .w = right - left, .h = 1 });
        a.shape(.ctl, r, @splat(3.5 * k), f.pop.mix(f.bg, 0.7));
        var x = left;
        for (s.labels, 0..) |l, n| {
            const c: Box = .{ .x = x, .y = at.y, .w = term.width(l) + 2, .h = 1 };
            const chosen = v == n;
            const act: Act = .{ .option = .{ .row = i, .n = n } };
            const cr = a.px(c).inset(1);
            if (chosen) a.shape(.ctl, cr, @splat(3 * k), f.pop.mix(f.accent, 0.42)) else if (has(a, act)) a.shape(.ctl, cr, @splat(3 * k), f.pop.mix(f.fg, 0.1));
            _ = a.put(x + 1, at.y, c.w, if (chosen) f.fg else f.dim, l);
            hit(a, c, act);
            x += c.w;
        }
    } else {
        const p = &a.panel;
        const text = if (p.typing and p.row == i) a.print("{s}▏", .{p.number.buf.items}) else a.print("{s}{s}", .{ s.show(a.frame.allocator(), v), if (v == 0 and s.zero.len > 0) "" else s.unit });
        const inner = @max(term.width(text), 6);
        left -= inner + 6;
        const r = a.px(.{ .x = left, .y = at.y, .w = right - left, .h = 1 });
        a.shape(.ctl, r, @splat(3.5 * k), f.pop.mix(f.bg, 0.7));
        for ([_]bool{ false, true }) |up| {
            const c: Box = .{ .x = if (up) right - 3 else left, .y = at.y, .w = 3, .h = 1 };
            const act: Act = .{ .step = .{ .row = i, .up = up } };
            const over = has(a, act);
            a.shape(.ctl, a.px(c).inset(1), @splat(3 * k), f.pop.mix(f.fg, if (over) 0.22 else 0.11));
            const stuck = if (up) v >= s.max else v <= s.min;
            _ = a.put(c.x + 1, at.y, 1, if (stuck) f.faint else f.fg, if (up) "+" else "−");
            hit(a, c, act);
        }
        _ = a.put(left + 3 + @divFloor(inner - term.width(text), 2), at.y, inner, f.fg, text);
        hit(a, .{ .x = left + 3, .y = at.y, .w = inner, .h = 1 }, .{ .number = i });
    }
    const room = left - at.x - 4;
    const n = a.t.put(at.x + 2, at.y, room, .{ .fg = if (on) f.fg else f.fg.mix(f.pop, 0.15) }, s.title);
    if (n < room) mark(a, at.x + 3 + n, at.y, i);
    _ = a.put(at.x + 2, at.y + 1, at.w - 4, f.faint, s.about);
}

fn drawThemeRow(a: *App, at: Box, t: theme.Spec, on: bool) void {
    const f = a.th;
    const k = a.u();
    const chosen = std.mem.eql(u8, t.name, a.store.theme);
    const shown = theme.Theme.init(a.base(), t, true, a.store.colorsOf(t.name), false, a.set.side_card);
    // A small piece of the theme itself.
    const chip: Box = .{ .x = at.x + at.w - 16, .y = at.y, .w = 15, .h = 2 };
    const wide = at.w >= 38;
    if (wide) {
        const r = a.px(chip);
        const c: Rect = .{ .x = r.x, .y = r.y + r.h * 0.16, .w = r.w, .h = r.h * 0.68 };
        a.shape(.ctl, c, @splat(4 * k), f.pop.mix(f.fg, 0.28));
        a.shape(.ctl, c.inset(1), @splat(3.5 * k), shown.bg);
        const kinds = [_]theme.Role{ .keyword, .function, .string, .number, .type, .variable };
        const d = @min(a.t.cw * 1.15, c.h * 0.42);
        for (kinds, 0..) |role, i| {
            const x = c.x + c.w * (@as(f32, @floatFromInt(i)) + 0.75) / 6.5;
            a.shape(.ctl, .{ .x = @round(x - d / 2), .y = @round(c.y + (c.h - d) / 2), .w = d, .h = d }, @splat(d / 2), shown.roles.get(role));
        }
    }
    const room = at.w - 4 - @as(i32, if (wide) 16 else 0);
    const n = a.t.put(at.x + 2, at.y, room, .{ .fg = if (on or chosen) f.fg else f.dim, .bold = chosen }, t.name);
    if (chosen and n + 2 < room) _ = a.put(at.x + 3 + n, at.y, 1, f.accent, "✓");
    const kind = if (std.mem.eql(u8, t.name, theme.terminal_name)) "Follows your terminal" else if (t.from.len > 0) t.from else if (t.dark) "Dark" else "Light";
    _ = a.put(at.x + 2, at.y + 1, room, f.faint, kind);
}

pub const example =
    \\// Greets whoever is around.
    \\const std = @import("std");
    \\
    \\pub fn greet(w: *Writer, n: u32) !void {
    \\    const names = [_]Name{ .first, .last };
    \\    for (names, 0..) |name, i| {
    \\        if (i > n) return error.TooMany;
    \\        try w.print("Hi {s}\n", .{name.text});
    \\    }
    \\}
    \\
    \\test "greet" {
    \\    var out = buffer(1024 * 4);
    \\    try greet(&out.writer, 0xff);
    \\    try expect(out.len > 0 and true);
    \\}
;

/// Some code in the theme as it is now.
fn sample(a: *App, b: Box) void {
    const f = a.th;
    const k = a.u();
    const r = a.px(b);
    a.shape(.ctl, r, @splat(5 * k), f.border);
    a.shape(.ctl, r.inset(@max(@round(k / 2), 1)), @splat(4.5 * k), f.bg);
    const lang = syntax.detect("x.zig", "");
    var state: syntax.State = .{};
    var kinds: [128]syntax.Kind = undefined;
    var it = std.mem.splitScalar(u8, example, '\n');
    var y: i32 = 0;
    while (it.next()) |l| : (y += 1) {
        if (y + 2 >= b.h) break;
        state = syntax.line(lang, state, l, &kinds);
        const cy = b.y + 1 + y;
        const num = a.print("{d}", .{y + 1});
        _ = a.put(b.x + 4 - term.width(num), cy, 3, if (y == 4) f.fg else f.number, num);
        if (y == 4 and !std.meta.eql(f.line, f.bg)) a.shape(.ctl, a.px(.{ .x = b.x + 1, .y = cy, .w = b.w - 2, .h = 1 }), @splat(2 * k), f.line);
        if (y == 5) a.shape(.ctl, a.px(.{ .x = b.x + 6 + 9, .y = cy, .w = 5, .h = 1 }), @splat(2 * k), f.selection);
        if (y == 7) a.shape(.ctl, a.px(.{ .x = b.x + 6 + 12, .y = cy, .w = 7, .h = 1 }), @splat(2 * k), f.match);
        for (l, 0..) |c, i| {
            const x: i32 = @intCast(i);
            if (x + 8 > b.w) break;
            if (c == ' ') continue;
            if (a.cell(b.x + 6 + x, cy)) |q| q.* = .{ .cp = c, .style = a.codeStyle(kinds[i]) };
        }
    }
}

fn drawColor(a: *App, b: Box, role: theme.Role) void {
    const p = &a.panel;
    const f = a.th;
    const k = a.u();
    const c = f.roles.get(role);
    if (p.hsl_of != role) {
        p.hsl = theme.toHsl(c);
        p.hsl_of = role;
    }
    // The colour, large, with its name and value beside it.
    const big: Rect = a.px(.{ .x = b.x, .y = b.y, .w = 9, .h = 3 });
    a.shape(.ctl, big, @splat(5 * k), f.pop.mix(f.fg, 0.35));
    a.shape(.ctl, big.inset(@max(@round(k / 2), 1)), @splat(4.5 * k), c);
    _ = a.t.put(b.x + 11, b.y, b.w - 11, .{ .fg = f.fg, .bold = true }, theme.roleTitle(role));
    const hex: Box = .{ .x = b.x + 11, .y = b.y + 1, .w = @min(11, b.w - 11), .h = 1 };
    if (p.editing) a.field(.ctl, hex, &p.hex, true, "") else {
        var tmp: [7]u8 = undefined;
        a.shape(.ctl, .{ .x = a.px(hex).x, .y = a.px(hex).y + 1, .w = a.px(hex).w, .h = a.px(hex).h - 2 }, @splat(3 * k), f.pop.mix(f.fg, if (has(a, .hex)) 0.14 else 0.08));
        _ = a.put(hex.x + 1, hex.y, hex.w, f.dim, a.print("{s}", .{hexOf(c, &tmp)}));
    }
    hit(a, hex, .hex);
    const backdrop = role == .background or role == .panel or role == .current_line or role == .selection or role == .match;
    const ratio = theme.contrast(c, if (backdrop) f.fg else f.bg);
    _ = a.put(b.x + 11, b.y + 2, b.w - 11, if (ratio < 3) f.warn else f.faint, a.print("{d:.1}:1 on {s}{s}", .{ ratio, if (backdrop) "text" else "background", if (ratio < 3) ", hard to read" else "" }));

    const names = [_][]const u8{ "Hue", "Saturation", "Lightness" };
    for (names, 0..) |n, i| {
        const y = b.y + 4 + 2 * @as(i32, @intCast(i));
        const on = p.editing and p.bar == i;
        _ = a.put(b.x, y, 11, if (on) f.accent else f.dim, n);
        const value = if (i == 0) a.print("{d:.0}°", .{p.hsl[0] * 360}) else a.print("{d:.0}%", .{p.hsl[i] * 100});
        _ = a.put(b.x + b.w - term.width(value), y, 5, if (on) f.fg else f.faint, value);
        const track: Box = .{ .x = b.x + 11, .y = y, .w = b.w - 17, .h = 1 };
        if (track.w < 4) continue;
        const r = a.px(track);
        const h = if (a.t.graphics) @round(r.h * 0.5) else r.h;
        const parts: usize = if (a.t.graphics) 48 else @intCast(track.w);
        for (0..parts) |j| {
            const from = @round(r.x + r.w * @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(parts)));
            const end = @round(r.x + r.w * @as(f32, @floatFromInt(j + 1)) / @as(f32, @floatFromInt(parts)));
            var v = p.hsl;
            v[i] = (@as(f32, @floatFromInt(j)) + 0.5) / @as(f32, @floatFromInt(parts));
            if (i == 0) v = .{ v[0], 0.8, 0.6 };
            const q = h / 2;
            a.shape(.ctl, .{ .x = from, .y = r.y + (r.h - h) / 2, .w = end - from, .h = h }, .{ if (j == 0) q else 0, if (j + 1 == parts) q else 0, if (j + 1 == parts) q else 0, if (j == 0) q else 0 }, theme.fromHsl(v));
        }
        const x = r.x + r.w * p.hsl[i];
        const d = @round(r.h * 0.8);
        if (a.t.graphics) {
            const knob: Rect = .{ .x = @round(x - d / 2), .y = @round(r.y + (r.h - d) / 2), .w = d, .h = d };
            a.shape(.ctl, .{ .x = knob.x - 1, .y = knob.y - 1, .w = d + 2, .h = d + 2 }, @splat(d / 2 + 1), Color.hex(0).alpha(0.45));
            a.shape(.ctl, knob, @splat(d / 2), if (on) f.accent else .hex(0xffffff));
            var solid = p.hsl;
            if (i == 0) solid = .{ p.hsl[0], 0.8, 0.6 };
            a.shape(.ctl, knob.inset(@max(1.5 * k, 2)), @splat(d / 2), theme.fromHsl(solid));
        } else _ = a.put(@intFromFloat(@min(x / a.t.cw, @as(f32, @floatFromInt(track.x + track.w - 1)))), y, 1, if (theme.fromHsl(p.hsl).luminance() > 0.5) .hex(0) else .hex(0xffffff), "┃");
        p.sliders[i] = r;
        hit(a, .{ .x = track.x - 1, .y = y, .w = track.w + 2, .h = 1 }, .{ .slider = i });
    }
}
