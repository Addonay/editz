//! What the settings and the theme change in the window.
const std = @import("std");
const term = @import("../screen/term.zig");
const syntax = @import("../syntax/syntax.zig");
const doc_mod = @import("../text/doc.zig");
const theme = @import("../screen/theme.zig");
const settings = @import("../settings/settings.zig");
const Bind = settings.Bind;
const Style = term.Style;

const Cmd = @import("commands.zig").Cmd;
const commands = @import("commands.zig").commands;
const App = @import("ui.zig").App;
const explain = @import("ui.zig").App.explain;

pub fn base(a: *const App) theme.Base {
    return .{ .background = a.t.background, .foreground = a.t.foreground, .cursor = a.t.cursor_color };
}

pub fn loadThemes(a: *App) !void {
    if (a.all_themes) return;
    a.all_themes = true;
    const alloc = a.theme_arena.allocator();
    if (a.store.path) |p| if (std.fs.path.dirname(p)) |d| try theme.addFolder(alloc, a.io, try std.fs.path.join(alloc, &.{ d, "themes" }), "Your theme", &a.themes);
    if (a.env.get("HOME")) |h| {
        try theme.addFolder(alloc, a.io, try std.fs.path.join(alloc, &.{ h, ".config/zed/themes" }), "From Zed", &a.themes);
        try theme.addZedExtensions(alloc, a.io, h, &a.themes);
    }
}

pub fn themeIndex(a: *App) !usize {
    for (0..2) |_| {
        for (a.themes.items, 0..) |t, i| if (std.mem.eql(u8, t.name, a.store.theme)) return i;
        try a.loadThemes();
    }
    return 0;
}

/// Work out every colour again.
pub fn retheme(a: *App) !void {
    const spec = a.themes.items[a.preview orelse try a.themeIndex()];
    a.th = .init(a.base(), spec, a.set.own_background, a.store.colorsOf(spec.name), a.set.rainbow, a.set.side_card);
    const plain = spec.colors.get(.background) == null and a.store.colorsOf(spec.name).get(.background) == null;
    try a.t.setColors(if (a.set.own_background and !plain) a.th.bg else null, if (plain) null else a.th.cursor);
    a.p.map_hash = 0;
    a.g.pickIcons(a);
}

/// Put changed settings to work.
pub fn apply(a: *App) !void {
    const s = a.set;
    const before = a.applied;
    a.applied = s;
    doc_mod.prefs = .{
        .detect_indent = s.detect_indent,
        .indent = @intCast(s.tab_size),
        .tabs = s.tab_kind == .tabs,
        .crlf = s.line_endings == .crlf,
        .auto_indent = s.auto_indent,
        .close_brackets = s.close_brackets,
        .close_quotes = s.close_quotes,
        .close_tags = s.close_tags,
        .tables = s.tables,
        .notebooks = s.notebooks,
    };
    if (before == null or before.?.detect_indent != s.detect_indent or before.?.tab_size != s.tab_size or before.?.tab_kind != s.tab_kind) {
        for (a.docs.items) |d| d.findIndent();
    }
    a.finder.case = s.search_case;
    if (before != null and before.?.ligatures != s.ligatures) a.g.setLigatures(s.ligatures);
    if (before != null and a.g.state != .unread and (before.?.ui_weight != s.ui_weight or before.?.code_weight != s.code_weight)) a.g.loadFonts(a);
    if (before != null and before.?.search_case != s.search_case and a.p.find_open) try a.research(false);
    try a.t.setCursor(@as(u8, switch (s.cursor) {
        .block => 1,
        .underline => 3,
        .bar => 5,
    }) + @intFromBool(!s.blink));
    if (a.tree.hidden != s.hidden) {
        a.tree.hidden = s.hidden;
        _ = try a.refreshTree();
    }
    try a.retheme();
}

pub fn saveSettings(a: *App) void {
    a.store.save(a.set) catch |e| {
        a.store.saved = a.set; // do not try again until the next change
        a.store.touched = false;
        if (e == error.SettingsBroken) return a.say(true, "Settings not kept: fix the mistake in the settings file first", .{});
        a.say(true, "Cannot save settings: {s}", .{explain(e)});
    };
}

pub fn showIcons(a: *const App) bool {
    return a.t.graphics and a.set.icons;
}

pub fn keysOf(a: *const App, c: Cmd) []const Bind {
    if (a.store.keysOf(@tagName(c))) |k| return k;
    for (commands) |e| if (e.cmd == c) return e.keys;
    return &.{};
}

pub fn codeStyle(a: *const App, kind: syntax.Kind) Style {
    return .{
        .fg = a.th.kinds[@backingInt(kind)],
        .bold = kind == .heading,
        .italic = (kind == .comment and a.set.italic_comments) or (kind == .keyword and a.set.italic_keywords),
    };
}
