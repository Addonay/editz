//! What the settings window does: pages and their settings, a search, and
//! menus to choose from. Everything takes effect at once behind it. How it
//! looks is in `window.zig`.
const std = @import("std");
const term = @import("../screen/term.zig");
const theme = @import("../screen/theme.zig");
const settings = @import("settings.zig");
const json = @import("json.zig");
const completion = @import("../lsp/completion.zig");
const differ = @import("../lsp/sync.zig").differ;
const ui = @import("../ui/ui.zig");
const gui = @import("../screen/gui.zig");
const canvas = @import("../screen/canvas.zig");
const App = ui.App;
const Color = canvas.Color;
const Rect = canvas.Rect;
const Page = settings.Page;
const key = term.key;

/// `keys` leads to the keymap editor.
pub const Entry = union(enum) { setting: usize, color: theme.Role, text: settings.Text, keys, file: settings.File };
/// What a menu is open for.
pub const Menu = union(enum) { setting: usize, text: settings.Text };

pub const Act = union(enum) {
    page: Page,
    /// Show or hide the sections of a page in the list.
    unfold: Page,
    section: usize,
    row: usize,
    toggle: usize,
    /// The button that opens the menu of a row.
    choose: usize,
    step: struct { row: usize, up: bool },
    /// Type the number of a row.
    number: usize,
    reset: usize,
    slider: usize,
    hex,
    search,
    file,
    /// One setting in the file.
    in_file: usize,
    keymap,
    menu: usize,
    menu_close,
    close,
    nothing,
};

/// A line of the list on the left.
pub const Nav = struct { page: Page, section: ?usize = null };

pub const State = struct {
    page: Page = .general,
    row: usize = 0,
    /// The keyboard chose the row, so it is marked.
    keyed: bool = false,
    /// Scroll to the row on the next draw.
    follow: bool = true,
    /// Put the heading of the selected row at the top.
    to_heading: bool = false,
    query: ui.Input = .{},
    entries: std.ArrayList(Entry) = .empty,
    /// The section each entry is in.
    section: std.ArrayList(u8) = .empty,
    /// Pages with something that fits the search.
    fits: std.EnumSet(Page) = .full,
    unfolded: std.EnumSet(Page) = .empty,
    /// Pixels scrolled.
    scroll: f32 = 0,
    /// The section at the top of the view; null at the start of the page.
    at: ?u8 = null,
    /// The keyboard is in the list on the left.
    in_nav: bool = false,
    nav_scroll: f32 = 0,
    nav_box: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    nav_follow: bool = true,

    menu: ?Menu = null,
    menu_in: ui.Input = .{},
    menu_items: std.ArrayList([]const u8) = .empty,
    menu_row: usize = 0,
    menu_scroll: f32 = 0,
    menu_follow: bool = true,
    /// The button that the menu belongs to.
    button: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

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

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        for ([_]*ui.Input{ &s.query, &s.hex, &s.number, &s.menu_in }) |x| x.buf.deinit(gpa);
        s.entries.deinit(gpa);
        s.section.deinit(gpa);
        s.menu_items.deinit(gpa);
    }
};

// ---- state -----------------------------------------------------------------

pub fn open(a: *App, page: Page) !void {
    try a.loadThemes();
    const p = &a.panel;
    clear(&p.query);
    p.in_nav = false;
    a.focus = .settings;
    a.hover = null;
    try show(a, page);
}

pub fn close(a: *App) !void {
    try enterNumber(a);
    a.panel.editing = false;
    try closeMenu(a);
    a.focus = .code;
}

fn clear(in: *ui.Input) void {
    in.buf.clearRetainingCapacity();
    in.cur = 0;
    in.all = false;
}

fn show(a: *App, page: Page) !void {
    const p = &a.panel;
    p.page = page;
    p.row = 0;
    p.keyed = false;
    p.editing = false;
    p.typing = false;
    p.hsl_of = null;
    p.scroll = 0;
    p.at = null;
    p.nav_follow = true;
    try closeMenu(a);
    try list(a);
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

/// Some settings only matter with others.
fn matters(a: *const App, e: Entry) bool {
    return switch (e) {
        .setting => |i| settings.infos[i].needs.len == 0 or settings.get(&a.set, settings.infos[i].needs) == settings.infos[i].value,
        .text => |t| switch (t) {
            .theme => a.set.theme_mode == .static,
            .light_theme, .dark_theme => a.set.theme_mode == .dynamic,
            else => true,
        },
        else => true,
    };
}
/// Drawn inside of the setting that it belongs to.
pub fn inside(e: Entry) bool {
    return switch (e) {
        .setting => |i| settings.infos[i].needs.len > 0,
        .text => |t| settings.textAfter(t).len > 0,
        else => false,
    };
}

fn list(a: *App) !void {
    const p = &a.panel;
    const q = p.query.buf.items;
    p.fits = .empty;
    for (std.enums.values(Page)) |x| {
        try listPage(a, x, q);
        if (p.entries.items.len > 0) p.fits.insert(x);
    }
    // The search goes to the first page with something.
    if (!p.fits.contains(p.page)) for (std.enums.values(Page)) |x| if (p.fits.contains(x)) {
        p.page = x;
        break;
    };
    try listPage(a, p.page, q);
    p.row = @min(p.row, p.entries.items.len -| 1);
}
fn listPage(a: *App, which: Page, q: []const u8) !void {
    const p = &a.panel;
    p.entries.clearRetainingCapacity();
    p.section.clearRetainingCapacity();
    for (settings.sections, 0..) |x, n| {
        if (x.page != which) continue;
        const from = p.entries.items.len;
        const Adder = struct {
            a: *App,
            q: []const u8,
            page: []const u8,
            section: []const u8,
            fn add(s: @This(), e: Entry, words: [2][]const u8) !void {
                if (matters(s.a, e) and matches(s.q, &.{ words[0], words[1], s.page, s.section })) try s.a.panel.entries.append(s.a.gpa, e);
            }
        };
        const add: Adder = .{ .a = a, .q = q, .page = settings.pageTitle(x.page), .section = x.title };
        for (x.texts) |t| if (settings.textAfter(t).len == 0) try add.add(.{ .text = t }, settings.textTitle(t));
        for (settings.infos, 0..) |s, i| if (s.page == x.page and std.mem.eql(u8, s.section, x.title)) {
            try add.add(.{ .setting = i }, .{ s.title, s.about });
            for (x.texts) |t| if (std.mem.eql(u8, settings.textAfter(t), s.field)) try add.add(.{ .text = t }, settings.textTitle(t));
        };
        for (x.files) |f| try add.add(.{ .file = f }, settings.fileTitle(f));
        switch (x.list) {
            .none => {},
            .colors => for (std.enums.values(theme.Role)) |r| try add.add(.{ .color = r }, .{ theme.roleTitle(r), "colour color" }),
            .keys => try add.add(.keys, keys_title),
        }
        try p.section.appendNTimes(a.gpa, @intCast(n), p.entries.items.len - from);
    }
}
pub const keys_title = [2][]const u8{ "Edit Keybindings", "Customize keybindings in the keymap editor." };

/// The list on the left as it is now.
pub fn navRows(a: *App) []const Nav {
    const p = &a.panel;
    const al = a.frame.allocator();
    var out: std.ArrayList(Nav) = .empty;
    for (std.enums.values(Page)) |x| if (p.fits.contains(x)) {
        out.append(al, .{ .page = x }) catch return out.items;
        if (p.unfolded.contains(x)) for (settings.sections, 0..) |s, i| if (s.page == x) out.append(al, .{ .page = x, .section = i }) catch return out.items;
    };
    return out.items;
}
/// The row of that list that stands for what is on the right.
pub fn navAt(a: *App, rows: []const Nav) usize {
    const p = &a.panel;
    var at: usize = 0;
    for (rows, 0..) |r, i| if (r.page == p.page) {
        if (r.section == null) at = i else if (p.at != null and p.at.? == r.section.?) return i;
    };
    return at;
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
}

fn toSection(a: *App, n: usize) !void {
    const p = &a.panel;
    if (settings.sections[n].page != p.page) try show(a, settings.sections[n].page);
    for (p.section.items, 0..) |x, i| if (x == n) {
        try select(a, i);
        p.to_heading = true;
        break;
    };
}

// ---- changing things -------------------------------------------------------

fn isNumber(e: Entry) bool {
    return e == .setting and !settings.isToggle(settings.infos[e.setting]) and settings.infos[e.setting].labels.len == 0;
}

fn change(a: *App, by: i32) !void {
    const e = current(a) orelse return;
    switch (e) {
        .setting => |i| {
            const s = settings.infos[i];
            const v = settings.get(&a.set, s.field);
            if (settings.isToggle(s)) settings.put(&a.set, s, if (by == 0) 1 - v else @intFromBool(by > 0)) //
            else if (s.labels.len > 0) settings.put(&a.set, s, std.math.clamp(v + by, 0, @as(i32, @intCast(s.labels.len)) - 1)) //
            else {
                settings.put(&a.set, s, v + by * s.step);
                if (a.panel.typing) try startNumber(a);
            }
            try changed(a);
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

/// Another value can bring other settings with it.
fn changed(a: *App) !void {
    const e = current(a) orelse return;
    try list(a);
    for (a.panel.entries.items, 0..) |x, i| if (std.meta.eql(x, e)) {
        a.panel.row = i;
    };
}

/// Take the keyboard for the number of the selected row.
fn startNumber(a: *App) !void {
    const e = current(a) orelse return;
    if (!isNumber(e)) return;
    const s = settings.infos[e.setting];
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
    try a.store.setColor(a.themeName(), e.color, theme.fromHsl(a.panel.hsl));
    try a.retheme();
    try syncHex(a);
}

fn applyHex(a: *App) !void {
    const e = current(a) orelse return;
    if (e != .color or a.panel.hex.buf.items.len < 6) return;
    const c = theme.parse(a.panel.hex.buf.items) orelse return;
    try a.store.setColor(a.themeName(), e.color, c.alpha(1));
    a.panel.hsl_of = null;
    try a.retheme();
}

pub fn isChanged(a: *App, e: Entry) bool {
    return switch (e) {
        .setting => |i| settings.get(&a.set, settings.infos[i].field) != settings.get(&a.store.base, settings.infos[i].field),
        .text => |t| if (t == .theme) !std.mem.eql(u8, a.store.theme, theme.default_name) else a.store.texts.get(t).len > 0,
        .color => |r| a.store.colorsOf(a.themeName()).get(r) != null,
        .keys, .file => false,
    };
}

fn reset(a: *App) !void {
    const e = current(a) orelse return;
    switch (e) {
        .setting => |i| {
            settings.put(&a.set, settings.infos[i], settings.get(&a.store.base, settings.infos[i].field));
            try changed(a);
        },
        .text => |t| try setText(a, t, if (t == .theme) theme.default_name else ""),
        .color => |r| {
            if (!isChanged(a, e)) return;
            try a.store.setColor(a.themeName(), r, null);
            a.panel.hsl_of = null;
            try a.retheme();
        },
        .keys, .file => {},
    }
}

/// What Enter and a click on the control do.
fn activate(a: *App) !void {
    const e = current(a) orelse return;
    switch (e) {
        .setting => |i| if (settings.isToggle(settings.infos[i])) try change(a, 0) else if (settings.infos[i].labels.len > 0) try openMenu(a, .{ .setting = i }) else try startNumber(a),
        .color => try edit(a),
        .text => |t| try openMenu(a, .{ .text = t }),
        .file => |f| try openFile(a, f),
        .keys => {
            try close(a);
            try a.command(.keymap);
        },
    }
}

/// Go to a setting in the file, and write its beginning if it is not there.
fn openFile(a: *App, f: settings.File) !void {
    const language = if (a.doc()) |d| (if (d.path != null and !d.lang.bare() and !completion.isSettings(a, d)) d.lang.name else "Python") else "Python";
    try close(a);
    try a.command(.settings_file);
    const d = a.doc() orelse return;
    if (!completion.isSettings(a, d)) return;
    const al = a.frame.allocator();
    const name = @tagName(f);
    var text = try completion.textOf(a, d);
    const held, _, _ = json.members(al, text) catch return a.say(true, "The settings file has a mistake", .{});
    const known = for (held) |m| {
        if (std.mem.eql(u8, m.name, name)) break true;
    } else false;
    if (!known) {
        const first = switch (f) {
            .formatter => "\"auto\"",
            .languages => try std.fmt.allocPrint(al, "{{\n        \"{s}\": {{\n            \n        }}\n    }}", .{language}),
            .terminal_env => "{}",
            else => "[]",
        };
        const new = try json.set(al, text, name, first);
        const q = differ(text, new);
        try d.change(&.{.{ .lo = q.lo, .hi = q.old, .text = new[q.lo..q.new] }});
        text = new;
    }
    const now, _, _ = try json.members(al, text);
    for (now) |m| if (std.mem.eql(u8, m.name, name)) {
        const v = text[m.lo..m.hi];
        const inner = if (known) null else std.mem.find(u8, v, "            \n");
        d.select(if (inner) |i| .at(m.lo + i + 12) else if (v[0] == '"') .{ .anchor = m.lo + 1, .head = m.hi - 1 } else .at(m.lo + 1));
    };
    d.reveal = .center;
}

/// What the menu calls the shell of the account.
const system = "System";
/// And the font, when it is not set.
const as_code = "Same as Code";
const shells = [_][]const u8{ "/usr/bin/fish", "/usr/bin/bash", "/usr/bin/zsh", "/usr/bin/nu", "/usr/local/bin/nu", "/usr/bin/pwsh", "/usr/bin/elvish", "/usr/bin/xonsh", "/usr/bin/ksh", "/usr/bin/tcsh", "/usr/bin/dash", "/bin/sh" };

pub fn setText(a: *App, t: settings.Text, given: []const u8) !void {
    const v = if (t == .terminal_shell and std.mem.eql(u8, given, system) or t == .terminal_font and std.mem.eql(u8, given, as_code)) "" else given;
    if (t == .theme) try a.store.setTheme(v) else try a.store.setText(t, v);
    switch (t) {
        .ui_font, .code_font, .terminal_font => a.g.loadFonts(a),
        .icon_theme => a.g.pickIcons(a),
        .terminal_shell => return,
        .theme, .light_theme, .dark_theme => {
            a.panel.hsl_of = null;
            try a.retheme();
        },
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
        .terminal_font => if (a.store.texts.get(t).len > 0) a.store.texts.get(t) else as_code,
        .terminal_shell => if (a.store.texts.get(t).len > 0) a.store.texts.get(t) else system,
        .theme, .light_theme, .dark_theme => a.store.themeOf(t),
    };
    return if (v.len > 0) v else gui.Gui.plain_icons;
}

// ---- menus -----------------------------------------------------------------

fn openMenu(a: *App, m: Menu) !void {
    const p = &a.panel;
    p.menu = m;
    clear(&p.menu_in);
    try listMenu(a);
    const now = switch (m) {
        .text => |t| textValue(a, t),
        .setting => |i| settings.infos[i].labels[@intCast(settings.get(&a.set, settings.infos[i].field))],
    };
    for (p.menu_items.items, 0..) |s, i| if (std.mem.eql(u8, s, now)) {
        p.menu_row = i;
    };
}
/// It goes away, and a theme that was only looked at with it.
fn closeMenu(a: *App) !void {
    a.panel.menu = null;
    if (a.preview == null) return;
    a.preview = null;
    try a.retheme();
}

fn listMenu(a: *App) !void {
    const p = &a.panel;
    const q = p.menu_in.buf.items;
    p.menu_items.clearRetainingCapacity();
    p.menu_row = 0;
    p.menu_scroll = 0;
    p.menu_follow = true;
    switch (p.menu orelse return) {
        .setting => |i| try p.menu_items.appendSlice(a.gpa, settings.infos[i].labels),
        .text => |t| switch (t) {
            .ui_font, .code_font, .terminal_font => {
                if (t == .terminal_font and matches(q, &.{as_code})) try p.menu_items.append(a.gpa, as_code);
                for (a.g.allFamilies(a)) |s| if (matches(q, &.{s})) try p.menu_items.append(a.gpa, s);
            },
            .terminal_shell => {
                if (matches(q, &.{system})) try p.menu_items.append(a.gpa, system);
                for (shells) |s| if (matches(q, &.{s})) {
                    std.Io.Dir.cwd().access(a.io, s, .{}) catch continue;
                    try p.menu_items.append(a.gpa, s);
                };
            },
            .icon_theme => {
                for (a.g.iconThemes(a)) |x| if (matches(q, &.{x.name})) try p.menu_items.append(a.gpa, x.name);
                if (matches(q, &.{gui.Gui.plain_icons})) try p.menu_items.append(a.gpa, gui.Gui.plain_icons);
            },
            .theme, .light_theme, .dark_theme => {
                for (a.themes.items) |x| if (matches(q, &.{x.name})) try p.menu_items.append(a.gpa, x.name);
                std.mem.sort([]const u8, p.menu_items.items, {}, struct {
                    fn less(_: void, x: []const u8, y: []const u8) bool {
                        return std.ascii.lessThanIgnoreCase(x, y);
                    }
                }.less);
            },
        },
    }
}

/// Another row was chosen; a theme can be seen before it is taken.
fn overMenu(a: *App, row: usize) !void {
    const p = &a.panel;
    p.menu_row = row;
    const m = p.menu orelse return;
    if (m != .text or m.text != settings.Store.slot(&a.set, a.desk_dark) or row >= p.menu_items.items.len) return;
    for (a.themes.items, 0..) |t, i| if (std.mem.eql(u8, t.name, p.menu_items.items[row]) and a.preview != i) {
        a.preview = i;
        return a.retheme();
    };
}

fn chooseMenu(a: *App, i: usize) !void {
    const p = &a.panel;
    const m = p.menu orelse return;
    const v = if (i < p.menu_items.items.len) p.menu_items.items[i] else null;
    try closeMenu(a);
    switch (m) {
        .text => |t| try setText(a, t, v orelse return),
        .setting => |n| {
            settings.put(&a.set, settings.infos[n], @intCast(i));
            try changed(a);
            if (a.set.theme_mode == .dynamic or std.mem.eql(u8, settings.infos[n].field, "theme_mode")) try a.retheme();
        },
    }
}

// ---- keyboard --------------------------------------------------------------

pub fn typed(a: *App, s: []const u8) !void {
    const p = &a.panel;
    if (p.menu) |m| {
        if (m == .setting) return;
        try p.menu_in.insert(a.gpa, s);
        try listMenu(a);
        return;
    }
    if (p.typing) {
        for (s) |c| if (std.ascii.isDigit(c) or c == '.' or c == '-') try p.number.insert(a.gpa, &.{c});
        return;
    }
    if (p.editing) {
        for (s) |c| if (std.ascii.isHex(c) or c == '#') try p.hex.insert(a.gpa, &.{c});
        return applyHex(a);
    }
    if (p.keyed and std.mem.eql(u8, s, " ")) return activate(a);
    try p.query.insert(a.gpa, s);
    try search(a);
}

fn search(a: *App) !void {
    const p = &a.panel;
    p.row = 0;
    p.scroll = 0;
    p.at = null;
    p.keyed = false;
    p.in_nav = false;
    p.editing = false;
    p.nav_follow = true;
    try list(a);
}

pub fn press(a: *App, code: u21, mods: term.Mods) !void {
    const p = &a.panel;
    if (p.menu != null) {
        const n = p.menu_items.items.len;
        p.menu_follow = true;
        switch (code) {
            key.escape => try closeMenu(a),
            key.enter => try chooseMenu(a, p.menu_row),
            key.up => try overMenu(a, if (p.menu_row == 0) n -| 1 else p.menu_row - 1),
            key.down => try overMenu(a, if (p.menu_row + 1 >= n) 0 else p.menu_row + 1),
            key.page_up => try overMenu(a, p.menu_row -| 8),
            key.page_down => try overMenu(a, @min(p.menu_row + 8, n -| 1)),
            else => if (p.menu.? == .text and p.menu_in.press(code, mods)) try listMenu(a),
        }
        return;
    }
    if (code == 'e' and mods.ctrl and mods.shift) {
        try enterNumber(a);
        p.editing = false;
        p.in_nav = !p.in_nav;
        p.keyed = !p.in_nav;
        p.nav_follow = true;
        return;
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
            const n = p.entries.items.len;
            for (1..n) |k| {
                const i = (p.row + (if (mods.shift) n - k else k)) % n;
                if (!isNumber(p.entries.items[i])) continue;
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
    if (p.in_nav and try pressNav(a, code)) return;
    const n = p.entries.items.len;
    switch (code) {
        key.escape => if (p.query.buf.items.len > 0) {
            clear(&p.query);
            try search(a);
        } else try close(a),
        key.up => if (p.keyed and p.row == 0) {
            p.keyed = false;
        } else if (p.keyed) try to(a, p.row - 1),
        key.down => try to(a, if (!p.keyed) p.row else @min(p.row + 1, n -| 1)),
        key.page_up => try to(a, p.row -| 6),
        key.page_down => try to(a, @min(p.row + 6, n -| 1)),
        key.home => if (p.keyed) try to(a, 0) else {
            _ = p.query.press(code, mods);
        },
        key.end => if (p.keyed) try to(a, n -| 1) else {
            _ = p.query.press(code, mods);
        },
        key.left, key.right => if (!p.keyed) {
            _ = p.query.press(code, mods);
        } else if (current(a)) |e| if (e == .setting or e == .color) try change(a, if (code == key.left) -1 else 1),
        key.enter => if (p.keyed) try activate(a) else try to(a, 0),
        key.tab => {
            // Through the pages.
            const all = std.enums.values(Page);
            var at: usize = @backingInt(p.page);
            for (all) |_| {
                at = (at + (if (mods.shift) all.len - 1 else 1)) % all.len;
                if (p.fits.contains(all[at])) break;
            }
            try show(a, all[at]);
        },
        key.delete => if (p.keyed) try reset(a),
        key.backspace => if (p.keyed and p.query.buf.items.len == 0) try reset(a) else if (p.query.press(code, mods)) try search(a),
        else => {
            if (code == 'a' and mods.ctrl) {
                _ = p.query.press(code, mods);
                return;
            }
            const c = a.lookup(code, mods) orelse return;
            switch (c) {
                .settings => try close(a),
                .open, .commands, .projects, .grep, .goto, .quit, .settings_file, .themes, .icon_themes, .language, .keymap => {
                    try close(a);
                    try a.command(c);
                },
                .paste, .sidebar, .side_flip, .minimap => try a.command(c),
                else => {},
            }
        },
    }
}

/// Keys in the list on the left. True when used.
fn pressNav(a: *App, code: u21) !bool {
    const p = &a.panel;
    const rows = navRows(a);
    if (rows.len == 0) return false;
    const at = navAt(a, rows);
    p.nav_follow = true;
    switch (code) {
        key.up => try visit(a, rows[at -| 1]),
        key.down => try visit(a, rows[@min(at + 1, rows.len - 1)]),
        key.home => try visit(a, rows[0]),
        key.end => try visit(a, rows[rows.len - 1]),
        key.right => p.unfolded.insert(p.page),
        key.left => {
            p.unfolded.remove(p.page);
            try visit(a, .{ .page = p.page });
        },
        key.enter => {
            p.in_nav = false;
            p.keyed = true;
        },
        else => return false,
    }
    return true;
}
fn visit(a: *App, r: Nav) !void {
    if (r.section) |n| {
        try toSection(a, n);
        a.panel.at = @intCast(n);
    } else try show(a, r.page);
}

fn to(a: *App, row: usize) !void {
    try select(a, row);
    a.panel.follow = true;
    a.panel.keyed = true;
}

// ---- mouse -----------------------------------------------------------------

pub fn click(a: *App, act: Act) !void {
    const p = &a.panel;
    if (act == .nothing) return;
    if (act != .slider and act != .hex) p.editing = false;
    if (act != .number and act != .step) try enterNumber(a);
    // The same button puts its menu away again.
    const was = p.menu;
    if (act != .menu) try closeMenu(a);
    p.in_nav = false;
    p.keyed = false;
    switch (act) {
        .nothing, .menu_close => {},
        .page => |x| if (x == p.page) {
            if (p.scroll > 0) try show(a, x) else p.unfolded.toggle(x);
        } else {
            p.unfolded.insert(x);
            try show(a, x);
        },
        .unfold => |x| p.unfolded.toggle(x),
        .section => |n| {
            try toSection(a, n);
            p.at = @intCast(n);
        },
        .row => |i| try select(a, i),
        .choose => |i| {
            if (was != null and p.row == i) return;
            try select(a, i);
            try activate(a);
        },
        .toggle => |i| {
            try select(a, i);
            try change(a, 0);
        },
        .step => |o| {
            try select(a, o.row);
            try change(a, if (o.up) 1 else -1);
        },
        .number => |i| {
            const again = p.typing and p.row == i;
            try select(a, i);
            if (again) p.number.all = false else try startNumber(a);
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
        .search => p.query.all = p.query.buf.items.len > 0 and a.click.n == 2,
        .close => try close(a),
        .file => {
            try close(a);
            try a.command(.settings_file);
        },
        .in_file => |i| {
            try select(a, i);
            try activate(a);
        },
        .keymap => {
            try close(a);
            try a.command(.keymap);
        },
        .menu => |i| try chooseMenu(a, i),
    }
}

/// The mouse pointer over a part of this window.
pub fn pointer(act: Act) []const u8 {
    return switch (act) {
        .number, .search, .hex => "text",
        .nothing, .row, .menu_close => "default",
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
