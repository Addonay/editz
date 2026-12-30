//! Everything that can be set, how it is described in the settings window, and
//! the file it is kept in. The file holds only what differs from the defaults.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const term = @import("../screen/term.zig");
const theme = @import("../screen/theme.zig");
const Color = @import("../screen/canvas.zig").Color;
const key = term.key;

pub const Settings = struct {
    own_background: bool = true,
    italic_comments: bool = true,
    italic_keywords: bool = true,
    rainbow: bool = true,
    icons: bool = true,
    ui_size: i32 = 0,
    code_size: i32 = 0,
    ui_weight: i32 = 400,
    code_weight: i32 = 400,
    ligatures: bool = true,
    line_height: enum { comfortable, standard, custom } = .comfortable,
    line_height_custom: i32 = 150,

    numbers: enum { off, on, relative } = .on,
    current_line: bool = true,
    guides: bool = true,
    brackets: bool = true,
    occurrences: bool = true,
    whitespace: enum { never, selection, always } = .selection,
    ruler: i32 = 0,
    cursor: enum { bar, block, underline } = .bar,
    blink: bool = false,
    margin: i32 = 3,
    wheel: i32 = 3,
    preview_tabs: bool = true,
    wrap: enum { never, markdown, always } = .markdown,

    detect_indent: bool = true,
    tab_size: i32 = 4,
    tab_kind: enum { spaces, tabs } = .spaces,
    auto_indent: bool = true,
    close_brackets: bool = true,
    close_quotes: bool = true,
    close_tags: bool = true,
    update_imports: bool = true,

    autosave: enum { off, delay, focus } = .off,
    tables: bool = true,
    notebooks: bool = true,
    web_images: bool = true,
    autosave_delay: i32 = 1000,
    trim: bool = false,
    final_newline: bool = false,
    line_endings: enum { lf, crlf } = .lf,
    reload: bool = true,
    reopen: bool = true,
    search_case: enum { smart, ignore, match } = .smart,

    edit_prediction_provider: enum { none, zed } = .none,
    show_edit_predictions: bool = true,
    prediction_mode: enum { eager, subtle } = .eager,
    prediction_debounce: i32 = 0,
    prediction_context: bool = true,
    prediction_button: bool = true,
    disable_ai: bool = false,
    rename_jumps: bool = true,

    lsp: bool = true,
    completion: bool = true,
    call_brackets: bool = true,
    parameters: bool = false,
    format_on_save: bool = false,
    inline_errors: enum { off, errors, all } = .all,
    inlay_hints: bool = true,
    hover: bool = true,
    hover_delay: i32 = 300,

    git: bool = true,
    git_status: bool = true,
    git_marks: bool = true,
    inline_blame: bool = true,

    side_open: bool = true,
    side_right: bool = false,
    side_width: i32 = 30,
    side_card: bool = true,
    hidden: bool = true,
    tabs: bool = true,
    minimap: bool = true,
    scrollbar: bool = true,
    status: bool = true,

    /// The height of a line of code, compared to the font size.
    pub fn lineHeight(s: *const Settings) f32 {
        return switch (s.line_height) {
            .comfortable => 1.618,
            .standard => 1.3,
            .custom => @as(f32, @floatFromInt(s.line_height_custom)) / 100,
        };
    }
};

pub const Page = enum { general, appearance, keymap, editor, languages, files, window, panels, git };

pub fn pageTitle(p: Page) []const u8 {
    return switch (p) {
        .general => "General",
        .appearance => "Appearance",
        .keymap => "Keymap",
        .editor => "Editor",
        .git => "Version Control",
        .languages => "Languages & Tools",
        .files => "Search & Files",
        .window => "Window & Layout",
        .panels => "Panels",
    };
}

/// The headings of each page, in order. Besides the settings filed under it,
/// a section can hold names to choose, or a list of its own.
pub const Section = struct {
    page: Page,
    title: []const u8,
    texts: []const Text = &.{},
    list: enum { none, themes, colors, keys } = .none,
};
pub const sections = [_]Section{
    .{ .page = .general, .title = "Files on disk" },
    .{ .page = .general, .title = "Workspace restoration" },
    .{ .page = .appearance, .title = "Theme", .list = .themes },
    .{ .page = .appearance, .title = "File icons", .texts = &.{.icon_theme} },
    .{ .page = .appearance, .title = "UI font", .texts = &.{.ui_font} },
    .{ .page = .appearance, .title = "Code font", .texts = &.{.code_font} },
    .{ .page = .appearance, .title = "Cursor" },
    .{ .page = .appearance, .title = "Highlighting" },
    .{ .page = .appearance, .title = "Guides" },
    .{ .page = .appearance, .title = "Colours", .list = .colors },
    .{ .page = .keymap, .title = "Key bindings", .list = .keys },
    .{ .page = .editor, .title = "Opening files" },
    .{ .page = .editor, .title = "Previews" },
    .{ .page = .editor, .title = "Auto save" },
    .{ .page = .editor, .title = "On save" },
    .{ .page = .editor, .title = "Indentation" },
    .{ .page = .editor, .title = "Auto close" },
    .{ .page = .editor, .title = "Scrolling" },
    .{ .page = .editor, .title = "Gutter" },
    .{ .page = .editor, .title = "Whitespace" },
    .{ .page = .editor, .title = "Minimap and scrollbar" },
    .{ .page = .git, .title = "Git" },
    .{ .page = .git, .title = "Beside the text" },
    .{ .page = .languages, .title = "Language servers" },
    .{ .page = .languages, .title = "Edit predictions" },
    .{ .page = .languages, .title = "Diagnostics" },
    .{ .page = .languages, .title = "Inlay hints" },
    .{ .page = .languages, .title = "Documentation" },
    .{ .page = .files, .title = "Search" },
    .{ .page = .window, .title = "Tab bar" },
    .{ .page = .window, .title = "Status bar" },
    .{ .page = .panels, .title = "Project panel" },
};

pub fn textTitle(t: Text) [2][]const u8 {
    return switch (t) {
        .ui_font => .{ "Font family", "For this window, menus and pop-ups" },
        .code_font => .{ "Font family", "Your own choice also applies to files, in place of the terminal's font" },
        .icon_theme => .{ "Icon theme", "Pictures for files and folders, from Zed's icon themes" },
    };
}

pub const Info = struct {
    field: []const u8,
    page: Page,
    section: []const u8,
    title: []const u8,
    about: []const u8,
    /// Names of an enum's values.
    labels: []const []const u8 = &.{},
    min: i32 = 0,
    max: i32 = 0,
    step: i32 = 1,
    unit: []const u8 = "",
    /// Shown in place of 0.
    zero: []const u8 = "",
    /// The number is this many times what people see and type.
    scale: i32 = 1,

    /// The value as shown, without its unit.
    pub fn show(i: Info, a: Allocator, v: i32) []const u8 {
        if (v == 0 and i.zero.len > 0) return i.zero;
        return (if (i.scale == 1) std.fmt.allocPrint(a, "{d}", .{v}) else std.fmt.allocPrint(a, "{d}", .{@as(f64, @floatFromInt(v)) / @as(f64, @floatFromInt(i.scale))})) catch "";
    }
    /// A value as typed; null when it is not a number.
    pub fn parse(i: Info, s: []const u8) ?i32 {
        const t = std.mem.trim(u8, s, " ");
        if (i.zero.len > 0 and (t.len == 0 or std.ascii.eqlIgnoreCase(t, i.zero))) return 0;
        const f = std.fmt.parseFloat(f64, t) catch return null;
        return i.from(f);
    }
    fn from(i: Info, f: f64) ?i32 {
        if (!std.math.isFinite(f)) return null;
        return @round(std.math.clamp(f * @as(f64, @floatFromInt(i.scale)), @as(f64, @floatFromInt(i.min)), @as(f64, @floatFromInt(i.max))));
    }
};

pub const infos = [_]Info{
    .{ .field = "reload", .page = .general, .section = "Files on disk", .title = "Follow changes on disk", .about = "Reload files that other programs change" },
    .{ .field = "reopen", .page = .general, .section = "Workspace restoration", .title = "Reopen files", .about = "Bring back a project's open files" },

    .{ .field = "own_background", .page = .appearance, .section = "Theme", .title = "Theme background", .about = "Off keeps your terminal's own background colour" },
    .{ .field = "icons", .page = .appearance, .section = "File icons", .title = "File icons", .about = "Needs a Nerd Font, as Ghostty and kitty include" },
    .{ .field = "ui_size", .page = .appearance, .section = "UI font", .title = "Font size", .about = "In pixels; independent of the terminal's own size", .max = 48, .zero = "Auto" },
    .{ .field = "ui_weight", .page = .appearance, .section = "UI font", .title = "Font weight", .about = "From 100 for thin to 900 for black; 400 is regular", .min = 100, .max = 900, .step = 50 },
    .{ .field = "code_size", .page = .appearance, .section = "Code font", .title = "Font size", .about = "In pixels; automatic follows the terminal", .max = 72, .zero = "Auto" },
    .{ .field = "ligatures", .page = .appearance, .section = "Code font", .title = "Ligatures", .about = "Draw -> and != as one sign, if the font can; in the terminal's own font, the terminal decides" },
    .{ .field = "code_weight", .page = .appearance, .section = "Code font", .title = "Font weight", .about = "From 100 for thin to 900 for black; 400 is regular", .min = 100, .max = 900, .step = 50 },
    .{ .field = "line_height", .page = .appearance, .section = "Code font", .title = "Line height", .about = "1.618, 1.3, or your own number; needs a font size", .labels = &.{ "Comfortable", "Standard", "Custom" } },
    .{ .field = "line_height_custom", .page = .appearance, .section = "Code font", .title = "Custom line height", .about = "Times the font size, at least 1.0", .min = 100, .max = 400, .step = 10, .scale = 100 },
    .{ .field = "cursor", .page = .appearance, .section = "Cursor", .title = "Cursor shape", .about = "While typing in the code", .labels = &.{ "Bar", "Block", "Underline" } },
    .{ .field = "blink", .page = .appearance, .section = "Cursor", .title = "Blinking cursor", .about = "At the speed your terminal uses" },
    .{ .field = "current_line", .page = .appearance, .section = "Highlighting", .title = "Highlight current line", .about = "If the theme has a colour for it" },
    .{ .field = "brackets", .page = .appearance, .section = "Highlighting", .title = "Matching brackets", .about = "Mark the partner of the bracket at the cursor" },
    .{ .field = "occurrences", .page = .appearance, .section = "Highlighting", .title = "Mark same text", .about = "Show where else the selected text appears" },
    .{ .field = "rainbow", .page = .appearance, .section = "Highlighting", .title = "Coloured brackets", .about = "Each nesting level gets its own colour" },
    .{ .field = "italic_comments", .page = .appearance, .section = "Highlighting", .title = "Italic comments", .about = "Needs a font with italics" },
    .{ .field = "italic_keywords", .page = .appearance, .section = "Highlighting", .title = "Italic keywords", .about = "Needs a font with italics" },
    .{ .field = "guides", .page = .appearance, .section = "Guides", .title = "Indent guides", .about = "Thin lines that mark each level" },
    .{ .field = "ruler", .page = .appearance, .section = "Guides", .title = "Ruler", .about = "A line at this column", .max = 200, .step = 10, .zero = "Off" },

    .{ .field = "tables", .page = .editor, .section = "Opening files", .title = "CSV files as tables", .about = "“Show as text” in the command list switches one file" },
    .{ .field = "notebooks", .page = .editor, .section = "Opening files", .title = "Notebooks as cells", .about = "Jupyter files, with Python cells that run" },
    .{ .field = "autosave", .page = .editor, .section = "Auto save", .title = "Save automatically", .about = "Files up to 32 MB", .labels = &.{ "Off", "After a pause", "On leaving" } },
    .{ .field = "autosave_delay", .page = .editor, .section = "Auto save", .title = "Pause before saving", .about = "When saving after a pause", .min = 250, .max = 10_000, .step = 250, .unit = " ms" },
    .{ .field = "trim", .page = .editor, .section = "On save", .title = "Trim line ends on save", .about = "Remove spaces and tabs after the text" },
    .{ .field = "web_images", .page = .editor, .section = "Previews", .title = "Load pictures from the web", .about = "Their servers then see that somebody looks at them" },
    .{ .field = "final_newline", .page = .editor, .section = "On save", .title = "End files with a line break", .about = "Add one on save if it is missing" },
    .{ .field = "line_endings", .page = .editor, .section = "On save", .title = "Line endings of new files", .about = "Existing files keep theirs", .labels = &.{ "LF", "CRLF" } },
    .{ .field = "detect_indent", .page = .editor, .section = "Indentation", .title = "Detect indentation", .about = "Follow what a file already uses" },
    .{ .field = "tab_size", .page = .editor, .section = "Indentation", .title = "Indent size", .about = "For new files, and how wide tabs look", .min = 1, .max = 8 },
    .{ .field = "tab_kind", .page = .editor, .section = "Indentation", .title = "Indent with", .about = "For new files, or all when not detecting", .labels = &.{ "Spaces", "Tabs" } },
    .{ .field = "auto_indent", .page = .editor, .section = "Indentation", .title = "Indent new lines", .about = "Start at the depth of the line above" },
    .{ .field = "close_brackets", .page = .editor, .section = "Auto close", .title = "Close brackets", .about = "Typing ( adds ), and wraps selected text" },
    .{ .field = "close_quotes", .page = .editor, .section = "Auto close", .title = "Close quotes", .about = "The same for quotation marks" },
    .{ .field = "close_tags", .page = .editor, .section = "Auto close", .title = "Close tags", .about = "Typing <p> adds </p>, in HTML, JSX, Svelte and Vue" },
    .{ .field = "margin", .page = .editor, .section = "Scrolling", .title = "Lines kept around the cursor", .about = "Scrolling starts this far from the edge", .max = 15 },
    .{ .field = "wheel", .page = .editor, .section = "Scrolling", .title = "Scroll speed", .about = "Lines for each step of the wheel", .min = 1, .max = 20 },
    .{ .field = "wrap", .page = .editor, .section = "Scrolling", .title = "Wrap long lines", .about = "Go on below instead of past the edge; one key changes it for a file", .labels = &.{ "Never", "Markdown", "Always" } },
    .{ .field = "numbers", .page = .editor, .section = "Gutter", .title = "Line numbers", .about = "Relative counts from the cursor", .labels = &.{ "Off", "On", "Relative" } },
    .{ .field = "whitespace", .page = .editor, .section = "Whitespace", .title = "Show spaces and tabs", .about = "As faint dots and arrows", .labels = &.{ "Never", "Selected", "Always" } },
    .{ .field = "minimap", .page = .editor, .section = "Minimap and scrollbar", .title = "Minimap", .about = "Only in terminals that show images" },
    .{ .field = "scrollbar", .page = .editor, .section = "Minimap and scrollbar", .title = "Scrollbar", .about = "Drag it to move through the file" },

    .{ .field = "git", .page = .git, .section = "Git", .title = "Git integration", .about = "Off means editz never runs git" },
    .{ .field = "git_status", .page = .git, .section = "Git", .title = "Colour file names", .about = "Changed, new and ignored files in the sidebar and tabs" },
    .{ .field = "git_marks", .page = .git, .section = "Beside the text", .title = "Change marks", .about = "Bars beside lines that differ from the last commit" },
    .{ .field = "inline_blame", .page = .git, .section = "Beside the text", .title = "Inline blame", .about = "Who last changed the current line, and in which commit" },

    .{ .field = "lsp", .page = .languages, .section = "Language servers", .title = "Language servers", .about = "Start on opening a file; some run the project's build script" },
    .{ .field = "completion", .page = .languages, .section = "Language servers", .title = "Suggest while typing", .about = "Enter or Tab takes a suggestion" },
    .{ .field = "call_brackets", .page = .languages, .section = "Language servers", .title = "Brackets after functions", .about = "A suggested function is followed by ( ), with the cursor inside" },
    .{ .field = "parameters", .page = .languages, .section = "Language servers", .title = "Show parameters while typing", .about = "A box above the call; its key shows it at any time" },
    .{ .field = "format_on_save", .page = .languages, .section = "Language servers", .title = "Format on save", .about = "With the language server's own formatter" },
    .{ .field = "rename_jumps", .page = .languages, .section = "Edit predictions", .title = "Follow a changed name", .about = "Tab goes to its other places in the file and changes them; works without Zed" },
    .{ .field = "edit_prediction_provider", .page = .languages, .section = "Edit predictions", .title = "Zeta provider", .about = "Sends code to Zed when signed in", .labels = &.{ "None", "Zed" } },
    .{ .field = "show_edit_predictions", .page = .languages, .section = "Edit predictions", .title = "Predict automatically", .about = "When off, use Predict edit at cursor" },
    .{ .field = "prediction_mode", .page = .languages, .section = "Edit predictions", .title = "Preview", .about = "Subtle previews appear while you hold Alt", .labels = &.{ "Eager", "Subtle" } },
    .{ .field = "prediction_debounce", .page = .languages, .section = "Edit predictions", .title = "Delay after typing", .about = "Wait before asking Zed", .max = 2000, .step = 50, .unit = " ms" },
    .{ .field = "prediction_context", .page = .languages, .section = "Edit predictions", .title = "Read files that are not open", .about = "Sends definitions of names near the cursor from anywhere in the project" },
    .{ .field = "prediction_button", .page = .languages, .section = "Edit predictions", .title = "Zeta status button", .about = "Account, usage and predictions menu" },
    .{ .field = "disable_ai", .page = .languages, .section = "Edit predictions", .title = "Disable AI", .about = "Stop the Zed client and clear prediction history" },
    .{ .field = "inline_errors", .page = .languages, .section = "Diagnostics", .title = "Messages in the text", .about = "At the end of the line they are about", .labels = &.{ "Off", "Errors", "All" } },
    .{ .field = "inlay_hints", .page = .languages, .section = "Inlay hints", .title = "Inlay hints", .about = "Types and parameter names between the text" },
    .{ .field = "hover", .page = .languages, .section = "Documentation", .title = "Show on hover", .about = "Rest the mouse on a name" },
    .{ .field = "hover_delay", .page = .languages, .section = "Documentation", .title = "Delay", .about = "How long the mouse has to rest", .min = 100, .max = 2000, .step = 100, .unit = " ms" },

    .{ .field = "search_case", .page = .files, .section = "Search", .title = "Upper and lower case in search", .about = "Smart cares once you type a capital", .labels = &.{ "Smart", "Ignore", "Match" } },

    .{ .field = "tabs", .page = .window, .section = "Tab bar", .title = "Tabs", .about = "Open files along the top" },
    .{ .field = "preview_tabs", .page = .window, .section = "Tab bar", .title = "Preview tabs", .about = "One click only shows a file; its tab goes to the next one until you edit it" },
    .{ .field = "status", .page = .window, .section = "Status bar", .title = "Status bar", .about = "Position, size and language along the bottom" },

    .{ .field = "side_open", .page = .panels, .section = "Project panel", .title = "Sidebar", .about = "The project's files" },
    .{ .field = "side_right", .page = .panels, .section = "Project panel", .title = "Sidebar on the right", .about = "Or drag its title across" },
    .{ .field = "side_width", .page = .panels, .section = "Project panel", .title = "Sidebar width", .about = "Or drag its edge", .min = 14, .max = 100, .step = 2 },
    .{ .field = "update_imports", .page = .panels, .section = "Project panel", .title = "Update imports", .about = "When a file is renamed or moved in the sidebar" },
    .{ .field = "side_card", .page = .panels, .section = "Project panel", .title = "Sidebar as a card", .about = "Rounded and in a colour of its own; otherwise only a line sets it apart" },
    .{ .field = "hidden", .page = .panels, .section = "Project panel", .title = "Hidden files", .about = "List names that start with a dot" },
};

const S = @typeInfo(Settings).@"struct";

comptime {
    @setEvalBranchQuota(1_000_000);
    // Every setting is described exactly once.
    std.debug.assert(infos.len == S.field_names.len);
    for (infos) |i| {
        std.debug.assert(@hasField(Settings, i.field));
        // And its section exists.
        for (sections) |x| {
            if (x.page == i.page and std.mem.eql(u8, x.title, i.section)) break;
        } else @compileError(i.section);
    }
}

pub fn isToggle(i: Info) bool {
    return i.labels.len == 0 and i.max == 0;
}

/// Any setting as a number: 0 and 1, the position in `labels`, or itself.
pub fn get(s: *const Settings, field: []const u8) i32 {
    inline for (S.field_names, S.field_types) |n, T| if (std.mem.eql(u8, n, field)) {
        const v = @field(s, n);
        return switch (@typeInfo(T)) {
            .bool => @intFromBool(v),
            .@"enum" => @backingInt(v),
            else => v,
        };
    };
    unreachable;
}

pub fn put(s: *Settings, i: Info, v: i32) void {
    inline for (S.field_names, S.field_types) |n, T| if (std.mem.eql(u8, n, i.field)) {
        @field(s, n) = switch (@typeInfo(T)) {
            .bool => v != 0,
            .@"enum" => @fromBackingInt(@intCast(std.math.clamp(v, 0, @as(i32, @intCast(i.labels.len)) - 1))),
            else => std.math.clamp(v, i.min, i.max),
        };
    };
}

// ---- keys ------------------------------------------------------------------

pub const Bind = struct { code: u21, mods: term.Mods = .{} };

const names = [_]struct { u21, []const u8 }{
    .{ key.up, "Up" },               .{ key.down, "Down" },     .{ key.left, "Left" },      .{ key.right, "Right" },
    .{ key.home, "Home" },           .{ key.end, "End" },       .{ key.page_up, "PageUp" }, .{ key.page_down, "PageDown" },
    .{ key.insert, "Insert" },       .{ key.delete, "Delete" }, .{ key.enter, "Enter" },    .{ key.tab, "Tab" },
    .{ key.backspace, "Backspace" }, .{ key.escape, "Esc" },    .{ ' ', "Space" },
};

/// `Ctrl+Shift+P`
pub fn bindName(a: Allocator, b: Bind) []const u8 {
    var tmp: [8]u8 = undefined;
    const last = for (names) |n| {
        if (n[0] == b.code) break n[1];
    } else if (b.code >= key.f1 and b.code < key.f1 + 12)
        std.fmt.bufPrint(&tmp, "F{d}", .{b.code - key.f1 + 1}) catch ""
    else if (b.code < 0x80) blk: {
        tmp[0] = std.ascii.toUpper(@intCast(b.code));
        break :blk tmp[0..1];
    } else tmp[0 .. std.unicode.utf8Encode(b.code, &tmp) catch 0];
    return std.mem.concat(a, u8, &.{ if (b.mods.ctrl) "Ctrl+" else "", if (b.mods.alt) "Alt+" else "", if (b.mods.shift) "Shift+" else "", last }) catch "";
}

pub fn parseBind(s: []const u8) ?Bind {
    var b: Bind = .{ .code = 0 };
    var rest = s;
    while (std.mem.findScalar(u8, rest, '+')) |i| {
        if (i == 0) break; // the + key itself
        const m = rest[0..i];
        if (std.ascii.eqlIgnoreCase(m, "ctrl")) b.mods.ctrl = true //
        else if (std.ascii.eqlIgnoreCase(m, "alt")) b.mods.alt = true //
        else if (std.ascii.eqlIgnoreCase(m, "shift")) b.mods.shift = true //
        else return null;
        rest = rest[i + 1 ..];
    }
    for (names) |n| if (std.ascii.eqlIgnoreCase(rest, n[1])) {
        b.code = n[0];
        return b;
    };
    if (rest.len > 1 and (rest[0] == 'f' or rest[0] == 'F')) if (std.fmt.parseInt(u21, rest[1..], 10)) |n| {
        if (n < 1 or n > 12) return null;
        b.code = key.f1 + n - 1;
        return b;
    } else |_| {};
    if (rest.len == 0 or rest.len > 4) return null;
    const c = std.unicode.utf8Decode(rest) catch return null;
    b.code = if (c < 0x80) std.ascii.toLower(@intCast(c)) else c;
    return b;
}

// ---- file ------------------------------------------------------------------

/// Settings that are names.
pub const Text = enum { ui_font, code_font, icon_theme };

const Changed = struct { theme: []const u8, colors: theme.Colors };
const Keys = struct { cmd: []const u8, binds: []const Bind };

pub const Store = struct {
    gpa: Allocator,
    io: Io,
    /// Null when there is no home folder; nothing is kept then.
    path: ?[]const u8,
    /// Owns every string and list below; small, so nothing is freed early.
    arena: std.heap.ArenaAllocator,
    theme: []const u8 = theme.default_name,
    colors: std.ArrayList(Changed) = .empty,
    keys: std.ArrayList(Keys) = .empty,
    prediction_globs: []const []const u8 = &.{},
    prediction_scopes: []const []const u8 = &.{},
    prediction_languages: std.StringHashMapUnmanaged(bool) = .empty,
    prediction_revision: usize = 0,
    /// Empty means the default.
    texts: std.EnumArray(Text, []const u8) = .initFill(""),
    /// What applies when the file says nothing.
    base: Settings = .{},
    /// What the file holds.
    saved: Settings = .{},
    stamp: ?i96 = null,
    /// Something besides `Settings` changed.
    touched: bool = false,
    /// The file is not valid, so it must not be overwritten.
    broken: bool = false,

    pub fn init(gpa: Allocator, io: Io, path: ?[]const u8) Store {
        return .{ .gpa = gpa, .io = io, .path = path, .arena = .init(gpa) };
    }
    pub fn deinit(s: *Store) void {
        s.arena.deinit();
    }

    fn mtime(s: *Store) ?i96 {
        return if (Io.Dir.cwd().statFile(s.io, s.path orelse return null, .{})) |st| st.mtime.nanoseconds else |_| null;
    }
    pub fn outdated(s: *Store) bool {
        const now = s.mtime() orelse return false;
        return s.stamp == null or s.stamp.? != now;
    }

    /// Read the file. False when there is none, an error when it is not JSON.
    pub fn load(s: *Store, set: *Settings) !bool {
        s.stamp = s.mtime() orelse return false;
        const json = try Io.Dir.cwd().readFileAlloc(s.io, s.path.?, s.gpa, .limited(1 << 20));
        defer s.gpa.free(json);
        s.broken = true;
        try s.read(json, set);
        s.broken = false;
        s.saved = set.*;
        s.touched = false;
        return true;
    }

    /// Values that make no sense are skipped, not fatal.
    pub fn read(s: *Store, json: []const u8, set: *Settings) !void {
        const p = try std.json.parseFromSlice(std.json.Value, s.gpa, json, .{});
        defer p.deinit();
        if (p.value != .object) return error.SyntaxError;
        const o = p.value.object;
        const a = s.arena.allocator();
        set.* = s.base;
        s.colors = .empty;
        s.keys = .empty;
        s.prediction_revision +%= 1;
        s.prediction_languages = .empty;
        if (o.get("prediction_languages")) |v| if (v == .object) {
            var it = v.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* == .bool) {
                try s.prediction_languages.put(a, try a.dupe(u8, e.key_ptr.*), e.value_ptr.bool);
            };
        };
        for ([_][]const u8{ "prediction_disabled_globs", "edit_predictions_disabled_in" }, [_]*[]const []const u8{ &s.prediction_globs, &s.prediction_scopes }) |name, dst| {
            var list: std.ArrayList([]const u8) = .empty;
            if (o.get(name)) |v| if (v == .array) {
                for (v.array.items) |x| if (x == .string and x.string.len > 0) try list.append(a, try a.dupe(u8, x.string));
            };
            dst.* = list.items;
        }
        s.theme = theme.default_name;
        for (std.enums.values(Text)) |t| s.texts.set(t, if (o.get(@tagName(t))) |v| (if (v == .string) try a.dupe(u8, v.string) else "") else "");
        for (infos) |i| if (o.get(i.field)) |v| switch (v) {
            .bool => |b| if (isToggle(i)) put(set, i, @intFromBool(b)),
            .integer => |n| if (i.max > 0) {
                if (i.from(@floatFromInt(n))) |x| put(set, i, x);
            } else if (std.mem.eql(u8, i.field, "line_height") and n >= 100) {
                // Once this was a percentage.
                set.line_height = .custom;
                set.line_height_custom = @intCast(@min(n, 400));
            },
            .float => |f| if (i.max > 0) if (i.from(f)) |x| put(set, i, x),
            .string => |t| inline for (S.field_names, S.field_types) |n, T| if (@typeInfo(T) == .@"enum") {
                if (std.mem.eql(u8, n, i.field)) if (std.meta.stringToEnum(T, t)) |e| {
                    @field(set, n) = e;
                };
            },
            else => {},
        };
        if (o.get("theme")) |v| if (v == .string) {
            s.theme = try a.dupe(u8, v.string);
        };
        if (o.get("theme_colors")) |v| if (v == .object) {
            var it = v.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* == .object) {
                for (std.enums.values(theme.Role)) |r| if (e.value_ptr.object.get(@tagName(r))) |c| if (c == .string) if (theme.parse(c.string)) |x| {
                    try s.setColor(e.key_ptr.*, r, x.alpha(1));
                };
            };
        };
        if (o.get("keys")) |v| if (v == .object) {
            var it = v.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* == .array) {
                var list: std.ArrayList(Bind) = .empty;
                for (e.value_ptr.array.items) |x| if (x == .string) if (parseBind(x.string)) |b| try list.append(a, b);
                try s.setKeys(e.key_ptr.*, list.items);
            };
        };
    }

    pub fn write(s: *Store, set: Settings, w: *Io.Writer) !void {
        var j: std.json.Stringify = .{ .writer = w, .options = .{ .whitespace = .indent_4 } };
        try j.beginObject();
        try j.objectField("theme");
        try j.write(s.theme);
        for (std.enums.values(Text)) |t| if (s.texts.get(t).len > 0) {
            try j.objectField(@tagName(t));
            try j.write(s.texts.get(t));
        };
        if (s.prediction_languages.count() != 0) {
            try j.objectField("prediction_languages");
            try j.beginObject();
            var it = s.prediction_languages.iterator();
            while (it.next()) |e| {
                try j.objectField(e.key_ptr.*);
                try j.write(e.value_ptr.*);
            }
            try j.endObject();
        }
        if (s.prediction_globs.len != 0) {
            try j.objectField("prediction_disabled_globs");
            try j.write(s.prediction_globs);
        }
        if (s.prediction_scopes.len != 0) {
            try j.objectField("edit_predictions_disabled_in");
            try j.write(s.prediction_scopes);
        }
        const plain = s.base;
        inline for (S.field_names, S.field_types) |n, T| if (@field(set, n) != @field(plain, n)) {
            try j.objectField(n);
            const scale = comptime blk: {
                @setEvalBranchQuota(100_000);
                break :blk for (infos) |i| {
                    if (std.mem.eql(u8, i.field, n)) break i.scale;
                } else 1;
            };
            if (scale != 1) try j.write(@as(f64, @floatFromInt(@field(set, n))) / scale) else try j.write(if (@typeInfo(T) == .@"enum") @tagName(@field(set, n)) else @field(set, n));
        };
        var any = false;
        for (s.colors.items) |c| {
            const n = for (c.colors.values) |x| {
                if (x != null) break true;
            } else false;
            if (!n) continue;
            if (!any) {
                try j.objectField("theme_colors");
                try j.beginObject();
                any = true;
            }
            try j.objectField(c.theme);
            try j.beginObject();
            for (std.enums.values(theme.Role)) |r| if (c.colors.get(r)) |x| {
                try j.objectField(@tagName(r));
                var tmp: [7]u8 = undefined;
                try j.write(std.fmt.bufPrint(&tmp, "#{x:0>2}{x:0>2}{x:0>2}", .{ x.r, x.g, x.b }) catch unreachable);
            };
            try j.endObject();
        }
        if (any) try j.endObject();
        if (s.keys.items.len > 0) {
            try j.objectField("keys");
            try j.beginObject();
            for (s.keys.items) |k| {
                try j.objectField(k.cmd);
                try j.beginArray();
                for (k.binds) |b| {
                    const n = bindName(s.gpa, b);
                    defer s.gpa.free(n);
                    try j.write(n);
                }
                try j.endArray();
            }
            try j.endObject();
        }
        try j.endObject();
        try w.writeByte('\n');
    }

    pub fn unsaved(s: *const Store, set: Settings) bool {
        return s.touched or !std.meta.eql(set, s.saved);
    }

    pub fn save(s: *Store, set: Settings) !void {
        if (s.broken) return error.SettingsBroken;
        const path = s.path orelse return;
        var out: Io.Writer.Allocating = .init(s.gpa);
        defer out.deinit();
        try s.write(set, &out.writer);
        try replaceFile(s.gpa, s.io, path, out.written());
        s.saved = set;
        s.touched = false;
        s.stamp = s.mtime();
    }

    // ---- colours and keys ----

    pub fn colorsOf(s: *const Store, name: []const u8) theme.Colors {
        for (s.colors.items) |c| if (std.mem.eql(u8, c.theme, name)) return c.colors;
        return .initFill(null);
    }
    pub fn setColor(s: *Store, name: []const u8, r: theme.Role, c: ?Color) !void {
        s.touched = true;
        for (s.colors.items) |*x| if (std.mem.eql(u8, x.theme, name)) return x.colors.set(r, c);
        const a = s.arena.allocator();
        try s.colors.append(a, .{ .theme = try a.dupe(u8, name), .colors = .initFill(null) });
        s.colors.items[s.colors.items.len - 1].colors.set(r, c);
    }
    pub fn setText(s: *Store, t: Text, v: []const u8) !void {
        if (std.mem.eql(u8, s.texts.get(t), v)) return;
        s.texts.set(t, try s.arena.allocator().dupe(u8, v));
        s.touched = true;
    }
    pub fn setTheme(s: *Store, name: []const u8) !void {
        if (std.mem.eql(u8, s.theme, name)) return;
        s.theme = try s.arena.allocator().dupe(u8, name);
        s.touched = true;
    }

    pub fn keysOf(s: *const Store, cmd: []const u8) ?[]const Bind {
        for (s.keys.items) |k| if (std.mem.eql(u8, k.cmd, cmd)) return k.binds;
        return null;
    }
    pub fn setKeys(s: *Store, cmd: []const u8, binds: []const Bind) !void {
        s.touched = true;
        const a = s.arena.allocator();
        const own = try a.dupe(Bind, binds);
        for (s.keys.items) |*k| if (std.mem.eql(u8, k.cmd, cmd)) {
            k.binds = own;
            return;
        };
        try s.keys.append(a, .{ .cmd = try a.dupe(u8, cmd), .binds = own });
    }
    pub fn resetKeys(s: *Store, cmd: []const u8) void {
        for (s.keys.items, 0..) |k, i| if (std.mem.eql(u8, k.cmd, cmd)) {
            _ = s.keys.orderedRemove(i);
            s.touched = true;
            return;
        };
    }
};

/// Write next to the target, then rename, following a link to its target.
pub fn replaceFile(gpa: Allocator, io: Io, path: []const u8, data: []const u8) !void {
    const cwd = Io.Dir.cwd();
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const real = if (cwd.realPathFile(io, path, &buf)) |n| buf[0..n] else |_| path;
    if (std.fs.path.dirname(real)) |d| try cwd.createDirPath(io, d);
    const tmp = try std.fmt.allocPrint(gpa, "{s}.{d}.tmp", .{ real, std.os.linux.getpid() });
    defer gpa.free(tmp);
    errdefer cwd.deleteFile(io, tmp) catch {};
    try cwd.writeFile(io, .{ .sub_path = tmp, .data = data });
    try cwd.rename(tmp, cwd, real, io);
}

test "key names" {
    const a = std.testing.allocator;
    for ([_][]const u8{ "Ctrl+P", "Ctrl+Alt+Shift+Left", "F12", "Alt+,", "Ctrl++", "Shift+Space", "Ctrl+É" }) |s| {
        const n = bindName(a, parseBind(s).?);
        defer a.free(n);
        try std.testing.expectEqualStrings(s, n);
    }
    try std.testing.expectEqual(null, parseBind("hyper+x"));
    try std.testing.expectEqual(null, parseBind("ctrl+"));
}

test "typed numbers" {
    const t = std.testing;
    const i = for (infos) |x| {
        if (std.mem.eql(u8, x.field, "line_height_custom")) break x;
    } else unreachable;
    try t.expectEqual(145, i.parse(" 1.45").?);
    try t.expectEqual(100, i.parse("0.2").?);
    try t.expectEqual(null, i.parse("tall"));
    try t.expectEqual(null, i.parse("nan"));
    const s = i.show(t.allocator, 145);
    defer t.allocator.free(s);
    try t.expectEqualStrings("1.45", s);
}

test "settings survive a round trip and nonsense is skipped" {
    const t = std.testing;
    var s: Store = .init(t.allocator, t.io, null);
    defer s.deinit();
    var set: Settings = .{};
    try s.read(
        \\{"theme":"Nord","tab_size":99,"minimap":"no","numbers":"relative","side_right":true,"future":1,
        \\"theme_colors":{"Nord":{"keyword":"#ff0000","type":7}},"keys":{"open":["ctrl+o","bogus+x"]}}
    , &set);
    try t.expectEqual(8, set.tab_size);
    set.line_height = .custom;
    set.line_height_custom = 145;
    try t.expect(set.minimap and set.side_right and set.numbers == .relative);
    var out: Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try s.write(set, &out.writer);
    var again: Store = .init(t.allocator, t.io, null);
    defer again.deinit();
    var set2: Settings = .{};
    try again.read(out.written(), &set2);
    try t.expectEqual(set, set2);
    try t.expectEqualStrings("Nord", again.theme);
    try t.expectEqual(Color.hex(0xff0000), again.colorsOf("Nord").get(.keyword).?);
    try t.expectEqual(null, again.colorsOf("Nord").get(.type));
    try t.expectEqual(1, again.keysOf("open").?.len);
    try t.expectError(error.SyntaxError, again.read("[1]", &set2));
}

test "Zeta needs opt-in and its language, path and scope rules survive a round trip" {
    const t = std.testing;
    var s: Store = .init(t.allocator, t.io, null);
    defer s.deinit();
    var set: Settings = .{};
    try t.expect(set.edit_prediction_provider == .none);
    try s.read(
        \\{"edit_prediction_provider":"zed","prediction_mode":"subtle","prediction_debounce":250,
        \\"prediction_disabled_globs":["test/**"],"edit_predictions_disabled_in":["string"],
        \\"prediction_languages":{"Zig":false,"Rust":true},"show_edit_predictions":false}
    , &set);
    var out: Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try s.write(set, &out.writer);
    var again: Store = .init(t.allocator, t.io, null);
    defer again.deinit();
    var copy: Settings = .{};
    try again.read(out.written(), &copy);
    try t.expectEqual(set, copy);
    try t.expect(copy.edit_prediction_provider == .zed and copy.prediction_mode == .subtle);
    try t.expectEqual(250, copy.prediction_debounce);
    try t.expect(!again.prediction_languages.get("Zig").?);
    try t.expect(again.prediction_languages.get("Rust").?);
    try t.expectEqualStrings("test/**", again.prediction_globs[0]);
    try t.expectEqualStrings("string", again.prediction_scopes[0]);
}
