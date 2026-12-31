//! Everything that can be set, how it is described in the settings window, and
//! the file it is kept in. The file holds only what differs from the defaults.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const term = @import("../screen/term.zig");
const theme = @import("../screen/theme.zig");
const json_file = @import("json.zig");
const Value = std.json.Value;
const Color = @import("../screen/canvas.zig").Color;
const key = term.key;

pub const Settings = struct {
    theme_mode: enum { static, dynamic } = .static,
    appearance: enum { light, dark, system } = .system,
    own_background: bool = true,
    opacity: i32 = 0,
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
    auto_update: bool = true,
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
    side_card: bool = false,
    hidden: bool = true,
    tabs: bool = true,
    minimap: bool = true,
    scrollbar: bool = true,
    status: bool = true,

    terminal_folder: enum { project, file, home } = .project,
    terminal_venv: bool = true,
    terminal_greeting: bool = false,
    terminal_font_size: i32 = 0,
    terminal_font_weight: i32 = 0,
    terminal_line_height: enum { comfortable, standard, custom } = .standard,
    terminal_line_height_custom: i32 = 130,
    terminal_cursor: enum { bar, block, underline, hollow } = .bar,
    terminal_blinking: enum { off, terminal, on } = .terminal,
    terminal_alternate_scroll: bool = true,
    terminal_copy_on_select: bool = false,
    terminal_keep_selection: bool = true,
    terminal_dock: enum { left, bottom, right } = .bottom,
    terminal_width: i32 = 640,
    terminal_height: i32 = 320,
    terminal_open: bool = false,
    terminal_button: bool = true,
    terminal_history: i32 = 10_000,
    terminal_scrollbar: bool = true,

    /// The height of a line of code, compared to the font size.
    pub fn lineHeight(s: *const Settings) f32 {
        return switch (s.line_height) {
            .comfortable => 1.618,
            .standard => 1.3,
            .custom => @as(f32, @floatFromInt(s.line_height_custom)) / 100,
        };
    }
};

/// In the order of Zed.
pub const Page = enum { general, appearance, keymap, editor, languages, files, window, panels, terminal, git, ai };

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
        .terminal => "Terminal",
        .ai => "AI",
    };
}

/// The headings of each page, in order. Besides the settings filed under it,
/// a section can hold names to choose, or a list of its own.
pub const Section = struct {
    page: Page,
    title: []const u8,
    texts: []const Text = &.{},
    files: []const File = &.{},
    list: enum { none, colors, keys } = .none,
};
pub const sections = [_]Section{
    .{ .page = .general, .title = "Files on Disk" },
    .{ .page = .general, .title = "Workspace Restoration" },
    .{ .page = .general, .title = "Auto Update" },
    .{ .page = .appearance, .title = "Theme", .texts = &.{ .theme, .light_theme, .dark_theme } },
    .{ .page = .appearance, .title = "File Icons", .texts = &.{.icon_theme} },
    .{ .page = .appearance, .title = "UI Font", .texts = &.{.ui_font} },
    .{ .page = .appearance, .title = "Buffer Font", .texts = &.{.code_font} },
    .{ .page = .appearance, .title = "Cursor" },
    .{ .page = .appearance, .title = "Highlighting" },
    .{ .page = .appearance, .title = "Guides" },
    .{ .page = .appearance, .title = "Colours", .list = .colors },
    .{ .page = .keymap, .title = "Keybindings", .list = .keys },
    .{ .page = .editor, .title = "Opening Files" },
    .{ .page = .editor, .title = "Previews" },
    .{ .page = .editor, .title = "Auto Save" },
    .{ .page = .editor, .title = "On Save" },
    .{ .page = .editor, .title = "Indentation" },
    .{ .page = .editor, .title = "Auto Close" },
    .{ .page = .editor, .title = "Scrolling" },
    .{ .page = .editor, .title = "Gutter" },
    .{ .page = .editor, .title = "Whitespace" },
    .{ .page = .editor, .title = "Minimap and Scrollbar" },
    .{ .page = .git, .title = "Git" },
    .{ .page = .git, .title = "Beside the Text" },
    .{ .page = .languages, .title = "Language Servers" },
    .{ .page = .languages, .title = "Formatting", .files = &.{ .formatter, .languages } },
    .{ .page = .languages, .title = "Diagnostics" },
    .{ .page = .languages, .title = "Inlay Hints" },
    .{ .page = .languages, .title = "Documentation" },
    .{ .page = .files, .title = "Search" },
    .{ .page = .window, .title = "Tab Bar" },
    .{ .page = .window, .title = "Status Bar" },
    .{ .page = .panels, .title = "Project Panel" },
    .{ .page = .terminal, .title = "Environment", .texts = &.{.terminal_shell}, .files = &.{.terminal_env} },
    .{ .page = .terminal, .title = "Font", .texts = &.{.terminal_font} },
    .{ .page = .terminal, .title = "Display Settings" },
    .{ .page = .terminal, .title = "Behavior Settings" },
    .{ .page = .terminal, .title = "Layout Settings" },
    .{ .page = .terminal, .title = "Advanced Settings" },
    .{ .page = .terminal, .title = "Scrollbar" },
    .{ .page = .ai, .title = "Edit Predictions", .files = &.{ .prediction_disabled_globs, .edit_predictions_disabled_in } },
};

/// Settings that are only written in the file.
pub const File = enum { formatter, languages, prediction_disabled_globs, edit_predictions_disabled_in, terminal_env };
pub fn fileTitle(f: File) [2][]const u8 {
    return switch (f) {
        .formatter => .{ "Formatter", "What formats files: the language server, Prettier, a program of your own, or several in turn." },
        .languages => .{ "Languages", "Formatters, indentation and saving for one language, in place of what is set for all." },
        .terminal_env => .{ "Environment Variables", "Names and values that new terminals get, such as \"EDITOR\": \"vim\"." },
        .prediction_disabled_globs => .{ "Disabled Globs", "Files that no predictions are asked for, such as **/.env*." },
        .edit_predictions_disabled_in => .{ "Disabled in Scopes", "Parts of the code without predictions, such as string or comment." },
    };
}

pub fn textTitle(t: Text) [2][]const u8 {
    return switch (t) {
        .ui_font => .{ "Font Family", "The font for everything but code: the sidebar, tabs, menus and pop-ups." },
        .code_font => .{ "Font Family", "The font for code in the editor." },
        .terminal_font => .{ "Font Family", "The font for terminals, if not that of code." },
        .terminal_shell => .{ "Shell", "What new terminals run. Any other program can be named in the settings file." },
        .icon_theme => .{ "Icon Theme", "The set of icons for files and directories, from Zed's icon themes." },
        .theme => .{ "Theme Name", "The name of your selected theme." },
        .light_theme => .{ "Light Theme", "The theme to use when mode is set to light, or when mode is set to system and it is in light mode." },
        .dark_theme => .{ "Dark Theme", "The theme to use when mode is set to dark, or when mode is set to system and it is in dark mode." },
    };
}
/// The setting that a name comes after; others come first in their section.
pub fn textAfter(t: Text) []const u8 {
    return switch (t) {
        .theme => "theme_mode",
        .light_theme, .dark_theme => "appearance",
        else => "",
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
    /// Only matters while that other setting has this value; it is shown
    /// inside of it.
    needs: []const u8 = "",
    value: i32 = 0,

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
    .{ .field = "theme_mode", .page = .appearance, .section = "Theme", .title = "Theme Mode", .about = "Choose a static, fixed theme or dynamically select themes based on appearance and light/dark modes.", .labels = &.{ "Static", "Dynamic" } },
    .{ .field = "appearance", .page = .appearance, .section = "Theme", .title = "Mode", .about = "Choose whether to use the selected light or dark theme or to follow your OS appearance configuration.", .labels = &.{ "Light", "Dark", "System" }, .needs = "theme_mode", .value = 1 },
    .{ .field = "reload", .page = .general, .section = "Files on Disk", .title = "Follow Changes on Disk", .about = "Reload files that other programs change." },
    .{ .field = "reopen", .page = .general, .section = "Workspace Restoration", .title = "Reopen Files", .about = "Bring back a project's open files." },
    .{ .field = "auto_update", .page = .general, .section = "Auto Update", .title = "Auto Update", .about = "Look on GitHub every hour and install what is newer. A copy that you built yourself is left alone." },

    .{ .field = "own_background", .page = .appearance, .section = "Theme", .title = "Theme Background", .about = "Off keeps a plain dark background." },
    .{ .field = "opacity", .page = .appearance, .section = "Theme", .title = "Window Opacity", .about = "Below 100% what is behind it shines through, blurred where the desktop can; Auto is what the theme wants.", .max = 100, .step = 5, .unit = "%", .zero = "Auto" },
    .{ .field = "icons", .page = .appearance, .section = "File Icons", .title = "File Icons", .about = "Beside names in the sidebar, tabs and lists." },
    .{ .field = "ui_size", .page = .appearance, .section = "UI Font", .title = "Font Size", .about = "For everything but code: the sidebar, tabs, menus, settings and documentation.", .max = 48, .zero = "Auto" },
    .{ .field = "ui_weight", .page = .appearance, .section = "UI Font", .title = "Font Weight", .about = "From 100 for thin to 900 for black; 400 is regular.", .min = 100, .max = 900, .step = 50 },
    .{ .field = "code_size", .page = .appearance, .section = "Buffer Font", .title = "Font Size", .about = "Automatic is 18.", .max = 72, .zero = "Auto" },
    .{ .field = "ligatures", .page = .appearance, .section = "Buffer Font", .title = "Ligatures", .about = "Draw -> and != as one sign, if the font can." },
    .{ .field = "code_weight", .page = .appearance, .section = "Buffer Font", .title = "Font Weight", .about = "From 100 for thin to 900 for black; 400 is regular.", .min = 100, .max = 900, .step = 50 },
    .{ .field = "line_height", .page = .appearance, .section = "Buffer Font", .title = "Line Height", .about = "1.618, 1.3, or your own number.", .labels = &.{ "Comfortable", "Standard", "Custom" } },
    .{ .field = "line_height_custom", .page = .appearance, .section = "Buffer Font", .title = "Custom Line Height", .about = "Times the font size, at least 1.0.", .min = 100, .max = 400, .step = 10, .scale = 100, .needs = "line_height", .value = 2 },
    .{ .field = "cursor", .page = .appearance, .section = "Cursor", .title = "Cursor Shape", .about = "While typing in the code.", .labels = &.{ "Bar", "Block", "Underline" } },
    .{ .field = "blink", .page = .appearance, .section = "Cursor", .title = "Blinking Cursor", .about = "Off keeps it lit." },
    .{ .field = "current_line", .page = .appearance, .section = "Highlighting", .title = "Highlight Current Line", .about = "If the theme has a colour for it." },
    .{ .field = "brackets", .page = .appearance, .section = "Highlighting", .title = "Matching Brackets", .about = "Mark the partner of the bracket at the cursor." },
    .{ .field = "occurrences", .page = .appearance, .section = "Highlighting", .title = "Mark Same Text", .about = "Show where else the selected text appears." },
    .{ .field = "rainbow", .page = .appearance, .section = "Highlighting", .title = "Coloured Brackets", .about = "Each nesting level gets its own colour." },
    .{ .field = "italic_comments", .page = .appearance, .section = "Highlighting", .title = "Italic Comments", .about = "Needs a font with italics." },
    .{ .field = "italic_keywords", .page = .appearance, .section = "Highlighting", .title = "Italic Keywords", .about = "Needs a font with italics." },
    .{ .field = "guides", .page = .appearance, .section = "Guides", .title = "Indent Guides", .about = "Thin lines that mark each level." },
    .{ .field = "ruler", .page = .appearance, .section = "Guides", .title = "Ruler", .about = "A line at this column.", .max = 200, .step = 10, .zero = "Off" },

    .{ .field = "tables", .page = .editor, .section = "Opening Files", .title = "CSV Files as Tables", .about = "“Show as text” in the command list switches one file." },
    .{ .field = "notebooks", .page = .editor, .section = "Opening Files", .title = "Notebooks as Cells", .about = "Jupyter files, with Python cells that run." },
    .{ .field = "autosave", .page = .editor, .section = "Auto Save", .title = "Save Automatically", .about = "Files up to 32 MB.", .labels = &.{ "Off", "After a Pause", "On Leaving" } },
    .{ .field = "autosave_delay", .page = .editor, .section = "Auto Save", .title = "Pause Before Saving", .about = "When saving after a pause.", .min = 250, .max = 10_000, .step = 250, .unit = " ms", .needs = "autosave", .value = 1 },
    .{ .field = "trim", .page = .editor, .section = "On Save", .title = "Trim Line Ends on Save", .about = "Remove spaces and tabs after the text." },
    .{ .field = "web_images", .page = .editor, .section = "Previews", .title = "Load Pictures from the Web", .about = "Their servers then see that somebody looks at them." },
    .{ .field = "final_newline", .page = .editor, .section = "On Save", .title = "End Files with a Line Break", .about = "Add one on save if it is missing." },
    .{ .field = "line_endings", .page = .editor, .section = "On Save", .title = "Line Endings of New Files", .about = "Existing files keep theirs.", .labels = &.{ "LF", "CRLF" } },
    .{ .field = "detect_indent", .page = .editor, .section = "Indentation", .title = "Detect Indentation", .about = "Follow what a file already uses." },
    .{ .field = "tab_size", .page = .editor, .section = "Indentation", .title = "Indent Size", .about = "For new files, and how wide tabs look.", .min = 1, .max = 8 },
    .{ .field = "tab_kind", .page = .editor, .section = "Indentation", .title = "Indent With", .about = "For new files, or all when not detecting.", .labels = &.{ "Spaces", "Tabs" } },
    .{ .field = "auto_indent", .page = .editor, .section = "Indentation", .title = "Indent New Lines", .about = "Start at the depth of the line above." },
    .{ .field = "close_brackets", .page = .editor, .section = "Auto Close", .title = "Close Brackets", .about = "Typing ( adds ), and wraps selected text." },
    .{ .field = "close_quotes", .page = .editor, .section = "Auto Close", .title = "Close Quotes", .about = "The same for quotation marks." },
    .{ .field = "close_tags", .page = .editor, .section = "Auto Close", .title = "Close Tags", .about = "Typing <p> adds </p>, in HTML, JSX, Svelte and Vue." },
    .{ .field = "margin", .page = .editor, .section = "Scrolling", .title = "Lines Kept around the Cursor", .about = "Scrolling starts this far from the edge.", .max = 15 },
    .{ .field = "wheel", .page = .editor, .section = "Scrolling", .title = "Scroll Speed", .about = "Lines for each step of the wheel.", .min = 1, .max = 20 },
    .{ .field = "wrap", .page = .editor, .section = "Scrolling", .title = "Wrap Long Lines", .about = "Go on below instead of past the edge; one key changes it for a file.", .labels = &.{ "Never", "Markdown", "Always" } },
    .{ .field = "numbers", .page = .editor, .section = "Gutter", .title = "Line Numbers", .about = "Relative counts from the cursor.", .labels = &.{ "Off", "On", "Relative" } },
    .{ .field = "whitespace", .page = .editor, .section = "Whitespace", .title = "Show Spaces and Tabs", .about = "As faint dots and arrows.", .labels = &.{ "Never", "Selected", "Always" } },
    .{ .field = "minimap", .page = .editor, .section = "Minimap and Scrollbar", .title = "Minimap", .about = "The whole file, small, beside the code." },
    .{ .field = "scrollbar", .page = .editor, .section = "Minimap and Scrollbar", .title = "Scrollbar", .about = "Drag it to move through the file." },

    .{ .field = "git", .page = .git, .section = "Git", .title = "Git Integration", .about = "Off means editz never runs git." },
    .{ .field = "git_status", .page = .git, .section = "Git", .title = "Colour File Names", .about = "Changed, new and ignored files in the sidebar and tabs." },
    .{ .field = "git_marks", .page = .git, .section = "Beside the Text", .title = "Change Marks", .about = "Bars beside lines that differ from the last commit." },
    .{ .field = "inline_blame", .page = .git, .section = "Beside the Text", .title = "Inline Blame", .about = "Who last changed the current line, and in which commit." },

    .{ .field = "lsp", .page = .languages, .section = "Language Servers", .title = "Language Servers", .about = "Start on opening a file; some run the project's build script." },
    .{ .field = "completion", .page = .languages, .section = "Language Servers", .title = "Suggest While Typing", .about = "Enter or Tab takes a suggestion." },
    .{ .field = "call_brackets", .page = .languages, .section = "Language Servers", .title = "Brackets after Functions", .about = "A suggested function is followed by ( ), with the cursor inside." },
    .{ .field = "parameters", .page = .languages, .section = "Language Servers", .title = "Show Parameters While Typing", .about = "A box above the call; its key shows it at any time." },
    .{ .field = "format_on_save", .page = .languages, .section = "Formatting", .title = "Format on Save", .about = "Files that are saved by hand are formatted first." },
    .{ .field = "rename_jumps", .page = .ai, .section = "Edit Predictions", .title = "Follow a Changed Name", .about = "Tab goes to its other places in the file and changes them; works without Zed." },
    .{ .field = "edit_prediction_provider", .page = .ai, .section = "Edit Predictions", .title = "Zeta Provider", .about = "Sends code to Zed when signed in.", .labels = &.{ "None", "Zed" } },
    .{ .field = "show_edit_predictions", .page = .ai, .section = "Edit Predictions", .title = "Predict Automatically", .about = "When off, use Predict edit at cursor." },
    .{ .field = "prediction_mode", .page = .ai, .section = "Edit Predictions", .title = "Preview", .about = "Subtle previews appear while you hold Alt.", .labels = &.{ "Eager", "Subtle" } },
    .{ .field = "prediction_debounce", .page = .ai, .section = "Edit Predictions", .title = "Delay after Typing", .about = "Wait before asking Zed.", .max = 2000, .step = 50, .unit = " ms" },
    .{ .field = "prediction_context", .page = .ai, .section = "Edit Predictions", .title = "Read Files That Are Not Open", .about = "Sends definitions of names near the cursor from anywhere in the project." },
    .{ .field = "prediction_button", .page = .ai, .section = "Edit Predictions", .title = "Zeta Status Button", .about = "Account, usage and predictions menu." },
    .{ .field = "disable_ai", .page = .ai, .section = "Edit Predictions", .title = "Disable AI", .about = "Stop the Zed client and clear prediction history." },
    .{ .field = "inline_errors", .page = .languages, .section = "Diagnostics", .title = "Messages in the Text", .about = "At the end of the line they are about.", .labels = &.{ "Off", "Errors", "All" } },
    .{ .field = "inlay_hints", .page = .languages, .section = "Inlay Hints", .title = "Inlay Hints", .about = "Types and parameter names between the text." },
    .{ .field = "hover", .page = .languages, .section = "Documentation", .title = "Show on Hover", .about = "Rest the mouse on a name." },
    .{ .field = "hover_delay", .page = .languages, .section = "Documentation", .title = "Delay", .about = "How long the mouse has to rest.", .min = 100, .max = 2000, .step = 100, .unit = " ms" },

    .{ .field = "search_case", .page = .files, .section = "Search", .title = "Upper and Lower Case in Search", .about = "Smart cares once you type a capital.", .labels = &.{ "Smart", "Ignore", "Match" } },

    .{ .field = "tabs", .page = .window, .section = "Tab Bar", .title = "Tabs", .about = "Open files along the top." },
    .{ .field = "preview_tabs", .page = .window, .section = "Tab Bar", .title = "Preview Tabs", .about = "One click only shows a file; its tab goes to the next one until you edit it." },
    .{ .field = "status", .page = .window, .section = "Status Bar", .title = "Status Bar", .about = "Problems, position and language along the bottom." },

    .{ .field = "side_open", .page = .panels, .section = "Project Panel", .title = "Sidebar", .about = "The project's files." },
    .{ .field = "side_right", .page = .panels, .section = "Project Panel", .title = "Sidebar on the Right", .about = "Or drag its title across." },
    .{ .field = "side_width", .page = .panels, .section = "Project Panel", .title = "Sidebar Width", .about = "Or drag its edge.", .min = 14, .max = 100, .step = 2 },
    .{ .field = "update_imports", .page = .panels, .section = "Project Panel", .title = "Update Imports", .about = "When a file is renamed or moved in the sidebar." },
    .{ .field = "side_card", .page = .panels, .section = "Project Panel", .title = "Sidebar as a Card", .about = "Rounded and in a colour of its own; otherwise only a line sets it apart." },
    .{ .field = "hidden", .page = .panels, .section = "Project Panel", .title = "Hidden Files", .about = "List names that start with a dot." },

    .{ .field = "terminal_folder", .page = .terminal, .section = "Environment", .title = "Working Directory", .about = "Where a new terminal starts.", .labels = &.{ "Project", "Current File", "Home" } },
    .{ .field = "terminal_venv", .page = .terminal, .section = "Environment", .title = "Detect Virtual Environment", .about = "Activate the Python environment in .venv, venv, .env or env, by running its script." },
    .{ .field = "terminal_greeting", .page = .terminal, .section = "Environment", .title = "Fish Greeting", .about = "The welcome that fish prints when it starts." },
    .{ .field = "terminal_font_size", .page = .terminal, .section = "Font", .title = "Font Size", .about = "Automatic is the size of code.", .max = 72, .zero = "Auto" },
    .{ .field = "terminal_font_weight", .page = .terminal, .section = "Font", .title = "Font Weight", .about = "From 100 for thin to 900 for black; Automatic is that of code.", .max = 900, .step = 100, .zero = "Auto" },
    .{ .field = "terminal_line_height", .page = .terminal, .section = "Display Settings", .title = "Line Height", .about = "1.618, 1.3, or your own number. Boxes and lines fit best at 1.3.", .labels = &.{ "Comfortable", "Standard", "Custom" } },
    .{ .field = "terminal_line_height_custom", .page = .terminal, .section = "Display Settings", .title = "Custom Line Height", .about = "Times the font size, at least 1.0.", .min = 100, .max = 300, .step = 10, .scale = 100, .needs = "terminal_line_height", .value = 2 },
    .{ .field = "terminal_cursor", .page = .terminal, .section = "Display Settings", .title = "Cursor Shape", .about = "Programs such as Vim can still choose their own.", .labels = &.{ "Bar", "Block", "Underline", "Hollow" } },
    .{ .field = "terminal_blinking", .page = .terminal, .section = "Display Settings", .title = "Cursor Blinking", .about = "Never, when a program asks for it, or always.", .labels = &.{ "Off", "Terminal Controlled", "On" } },
    .{ .field = "terminal_alternate_scroll", .page = .terminal, .section = "Display Settings", .title = "Alternate Scroll", .about = "The wheel sends arrow keys to programs such as less. For new terminals." },
    .{ .field = "terminal_copy_on_select", .page = .terminal, .section = "Behavior Settings", .title = "Copy on Select", .about = "Selected text goes to the clipboard at once." },
    .{ .field = "terminal_keep_selection", .page = .terminal, .section = "Behavior Settings", .title = "Keep Selection on Copy", .about = "Text stays selected after it was copied." },
    .{ .field = "terminal_dock", .page = .terminal, .section = "Layout Settings", .title = "Dock", .about = "Where the terminal is. A right click on its button in the status bar changes it too.", .labels = &.{ "Left", "Bottom", "Right" } },
    .{ .field = "terminal_width", .page = .terminal, .section = "Layout Settings", .title = "Default Width", .about = "On the left or right. Or drag its edge.", .min = 160, .max = 4000, .step = 20, .unit = " px" },
    .{ .field = "terminal_height", .page = .terminal, .section = "Layout Settings", .title = "Default Height", .about = "At the bottom. Or drag its top edge.", .min = 60, .max = 2000, .step = 20, .unit = " px" },
    .{ .field = "terminal_open", .page = .terminal, .section = "Layout Settings", .title = "Open at Start", .about = "Show the terminal in every new window." },
    .{ .field = "terminal_button", .page = .terminal, .section = "Layout Settings", .title = "Terminal Button", .about = "In the status bar." },
    .{ .field = "terminal_history", .page = .terminal, .section = "Advanced Settings", .title = "Max Scroll History Lines", .about = "What new terminals keep to scroll back to; 0 keeps nothing.", .max = 100_000, .step = 1000 },
    .{ .field = "terminal_scrollbar", .page = .terminal, .section = "Scrollbar", .title = "Show Scrollbar", .about = "When there is something to scroll back to." },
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
pub const Text = enum { ui_font, code_font, icon_theme, theme, light_theme, dark_theme, terminal_shell, terminal_font };

/// One thing that is done to format a file.
pub const Step = union(enum) {
    /// The language server with this name, or any that can.
    server: []const u8,
    /// Something a server offers for the whole file, such as `source.organizeImports`.
    action: []const u8,
    external: struct { command: []const u8, arguments: []const []const u8 = &.{} },
    prettier,
};
const by_server = [_]Step{.{ .server = "" }};

/// What differs for one language.
pub const Own = struct {
    formatter: ?[]const Step = null,
    format_on_save: ?bool = null,
    trim: ?bool = null,
    final_newline: ?bool = null,
    tab_size: ?i32 = null,
    tabs: ?bool = null,
};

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
    formatter: []const Step = &by_server,
    languages: std.StringArrayHashMapUnmanaged(Own) = .empty,
    prediction_globs: []const []const u8 = &.{},
    prediction_scopes: []const []const u8 = &.{},
    prediction_languages: std.StringHashMapUnmanaged(bool) = .empty,
    prediction_revision: usize = 0,
    /// Names and values for the programs in terminals.
    terminal_env: []const [2][]const u8 = &.{},
    /// Empty means the default.
    texts: std.EnumArray(Text, []const u8) = .initFill(""),
    /// What applies when the file says nothing.
    base: Settings = .{},
    /// What the file holds.
    saved: Settings = .{},
    stamp: ?i96 = null,
    /// The sidebar of this window goes its own way: this is what the file has.
    side_kept: ?bool = null,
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
        const side = set.side_open;
        try s.read(json, set);
        s.broken = false;
        if (s.side_kept != null) {
            s.side_kept = set.side_open;
            set.side_open = side;
        }
        s.saved = set.*;
        s.touched = false;
        return true;
    }

    /// Values that make no sense are skipped, not fatal.
    pub fn read(s: *Store, json: []const u8, set: *Settings) !void {
        // People leave comments in it.
        const strict = try @import("../screen/icons.zig").plainJson(s.gpa, json);
        defer s.gpa.free(strict);
        const p = try std.json.parseFromSlice(Value, s.gpa, strict, .{ .duplicate_field_behavior = .use_last });
        defer p.deinit();
        if (p.value != .object) return error.SyntaxError;
        const o = p.value.object;
        const a = s.arena.allocator();
        set.* = s.base;
        s.colors = .empty;
        s.keys = .empty;
        s.formatter = if (o.get("formatter")) |v| (try readSteps(a, v)) orelse &by_server else &by_server;
        s.languages = .empty;
        if (o.get("languages")) |v| if (v == .object) {
            var it = v.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* == .object) {
                const l = e.value_ptr.object;
                const size = if (l.get("tab_size")) |x| (if (x == .integer) @as(?i32, @intCast(std.math.clamp(x.integer, 1, 8))) else null) else null;
                const kind = if (l.get("tab_kind")) |x| (if (x == .string) (if (std.mem.eql(u8, x.string, "tabs")) true else if (std.mem.eql(u8, x.string, "spaces")) @as(?bool, false) else null) else null) else null;
                try s.languages.put(a, try a.dupe(u8, e.key_ptr.*), .{
                    .formatter = if (l.get("formatter")) |x| try readSteps(a, x) else null,
                    .format_on_save = onOff(l.get("format_on_save")),
                    .trim = onOff(l.get("trim")),
                    .final_newline = onOff(l.get("final_newline")),
                    .tab_size = size,
                    // The second name is Zed's.
                    .tabs = kind orelse onOff(l.get("hard_tabs")),
                });
            };
        };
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
        var vars: std.ArrayList([2][]const u8) = .empty;
        if (o.get("terminal_env")) |v| if (v == .object) {
            var it = v.object.iterator();
            while (it.next()) |e| {
                const name = e.key_ptr.*;
                if (name.len == 0 or std.mem.findAny(u8, name, "=\x00") != null) continue;
                const value = switch (e.value_ptr.*) {
                    .string => |x| try a.dupe(u8, x),
                    .integer => |x| try std.fmt.allocPrint(a, "{d}", .{x}),
                    else => continue,
                };
                if (std.mem.findScalar(u8, value, 0) == null) try vars.append(a, .{ try a.dupe(u8, name), value });
            }
        };
        s.terminal_env = vars.items;
        s.theme = theme.default_name;
        for (std.enums.values(Text)) |t| if (t != .theme) s.texts.set(t, if (o.get(@tagName(t))) |v| (if (v == .string) try a.dupe(u8, v.string) else "") else "");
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
        for (std.enums.values(Text)) |t| if (t != .theme and s.texts.get(t).len > 0) {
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
        if (s.terminal_env.len != 0) {
            try j.objectField("terminal_env");
            try j.beginObject();
            for (s.terminal_env) |x| {
                try j.objectField(x[0]);
                try j.write(x[1]);
            }
            try j.endObject();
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

    fn forFile(s: *const Store, set: Settings) Settings {
        var out = set;
        if (s.side_kept) |x| out.side_open = x;
        return out;
    }
    /// Hide the sidebar in this window only, whatever the settings say.
    pub fn hideSide(s: *Store, set: *Settings) void {
        if (s.side_kept == null) s.side_kept = set.side_open;
        set.side_open = false;
        s.saved.side_open = false;
    }
    /// The settings count again.
    pub fn showSide(s: *Store, set: *Settings) void {
        const x = s.side_kept orelse return;
        s.side_kept = null;
        set.side_open = x;
        s.saved.side_open = x;
    }

    pub fn unsaved(s: *const Store, set: Settings) bool {
        return s.touched or !std.meta.eql(set, s.saved);
    }

    pub fn save(s: *Store, set: Settings) !void {
        if (s.broken) return error.SettingsBroken;
        const path = s.path orelse return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        try replaceFile(s.gpa, s.io, path, try s.renewed(a, s.forFile(set)));
        s.saved = set;
        s.touched = false;
        s.stamp = s.mtime();
    }

    /// The text of the file with these settings. Comments, the order and
    /// names that mean nothing here stay as they are.
    fn renewed(s: *Store, a: Allocator, set: Settings) ![]const u8 {
        var out: Io.Writer.Allocating = .init(a);
        try s.write(set, &out.writer);
        const old = Io.Dir.cwd().readFileAlloc(s.io, s.path.?, a, .limited(1 << 20)) catch return out.written();
        return s.merged(a, old, out.written()) catch out.written();
    }
    fn merged(s: *Store, a: Allocator, old: []const u8, new: []const u8) ![]const u8 {
        var was: Store = .init(a, s.io, null);
        was.base = s.base;
        var set: Settings = .{};
        try was.read(old, &set);
        var out: Io.Writer.Allocating = .init(a);
        try was.write(set, &out.writer);
        return json_file.update(a, old, try std.json.parseFromSliceLeaky(Value, a, out.written(), .{}), try std.json.parseFromSliceLeaky(Value, a, new, .{}));
    }

    pub fn ownOf(s: *const Store, language: []const u8) Own {
        return s.languages.get(language) orelse .{};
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
    /// The setting that decides on the theme now.
    pub fn slot(set: *const Settings, dark: bool) Text {
        if (set.theme_mode == .static) return .theme;
        return switch (set.appearance) {
            .light => .light_theme,
            .dark => .dark_theme,
            .system => if (dark) .dark_theme else .light_theme,
        };
    }
    pub fn themeOf(s: *const Store, t: Text) []const u8 {
        const own = if (t == .theme) s.theme else s.texts.get(t);
        return if (own.len > 0) own else if (t == .light_theme) theme.light_name else theme.default_name;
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

fn onOff(v: ?Value) ?bool {
    const x = v orelse return null;
    if (x == .bool) return x.bool;
    if (x != .string) return null;
    return if (std.mem.eql(u8, x.string, "on")) true else if (std.mem.eql(u8, x.string, "off")) false else null;
}
/// How to format, in the ways Zed writes it: a name, an object, or several
/// of them one after another. What makes no sense is left out.
fn readSteps(a: Allocator, v: Value) !?[]const Step {
    var out: std.ArrayList(Step) = .empty;
    const one = [_]Value{v};
    for (if (v == .array) v.array.items else &one) |x| switch (x) {
        .string => |t| if (std.mem.eql(u8, t, "auto") or std.mem.eql(u8, t, "language_server")) try out.append(a, .{ .server = "" }) //
        else if (std.mem.eql(u8, t, "prettier")) try out.append(a, .prettier) //
        else if (!std.mem.eql(u8, t, "none")) return null,
        .object => |o| {
            const name = struct {
                fn of(q: ?Value) ?[]const u8 {
                    const y = q orelse return null;
                    return if (y == .string and y.string.len > 0) y.string else null;
                }
            }.of;
            if (o.get("language_server")) |q| if (q == .object) try out.append(a, .{ .server = try a.dupe(u8, name(q.object.get("name")) orelse "") });
            if (name(o.get("code_action"))) |q| try out.append(a, .{ .action = try a.dupe(u8, q) });
            if (o.get("external")) |q| if (q == .object) if (name(q.object.get("command"))) |c| {
                var args: std.ArrayList([]const u8) = .empty;
                if (q.object.get("arguments")) |l| if (l == .array) for (l.array.items) |y| if (y == .string) try args.append(a, try a.dupe(u8, y.string));
                try out.append(a, .{ .external = .{ .command = try a.dupe(u8, c), .arguments = args.items } });
            };
        },
        else => {},
    };
    return out.items;
}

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

test "formatters for all files and for one language" {
    const t = std.testing;
    var s: Store = .init(t.allocator, t.io, null);
    defer s.deinit();
    var set: Settings = .{};
    try s.read(
        \\{
        \\    // Comments are fine, and so is a comma at the end.
        \\    "formatter": [{"code_action": "source.organizeImports"}, "prettier"],
        \\    "languages": {
        \\        "Rust": {"formatter": {"external": {"command": "rustfmt", "arguments": ["--edition", "2024"]}}, "format_on_save": "on", "tab_size": 3},
        \\        "Go": {"formatter": "none", "tab_kind": "tabs", "trim": false},
        \\        "Zig": {"formatter": 7},
        \\    },
        \\}
    , &set);
    try t.expectEqual(2, s.formatter.len);
    try t.expectEqualStrings("source.organizeImports", s.formatter[0].action);
    try t.expect(s.formatter[1] == .prettier);
    const rust = s.ownOf("Rust");
    try t.expectEqualStrings("rustfmt", rust.formatter.?[0].external.command);
    try t.expectEqualStrings("2024", rust.formatter.?[0].external.arguments[1]);
    try t.expect(rust.format_on_save.? and rust.tab_size.? == 3 and rust.tabs == null);
    const go = s.ownOf("Go");
    try t.expect(go.formatter.?.len == 0 and go.tabs.? and !go.trim.?);
    try t.expectEqual(null, s.ownOf("C").formatter);
}

test "saving keeps what people wrote" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const old = "{\n    // Mine\n    \"minimap\": true,\n    \"tab_size\": 2,\n    \"languages\": {\"Go\": {}} // later\n}\n";
    var s: Store = .init(t.allocator, t.io, null);
    defer s.deinit();
    var set: Settings = .{};
    try s.read(old, &set);
    set.tab_size = 3;
    set.blink = !set.blink;
    var out: Io.Writer.Allocating = .init(a);
    try s.write(set, &out.writer);
    const new = try s.merged(a, old, out.written());
    for ([_][]const u8{ "// Mine", "\"minimap\": true", "\"tab_size\": 3", "{\"Go\": {}}, // later", "\"blink\": " }) |x| try t.expect(std.mem.find(u8, new, x) != null);
    var again: Settings = .{};
    try s.read(new, &again);
    try t.expectEqual(set, again);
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
        \\"terminal_env":{"EDITOR":"vim","LEVEL":3,"A=B":"no"},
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
    try t.expectEqual(2, again.terminal_env.len);
    try t.expectEqualStrings("3", again.terminal_env[1][1]);
}
