//! The editor's window: layout, drawing, keys, mouse and commands. Code is
//! ordinary terminal text; everything around it is drawn as images below it.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const term = @import("term.zig");
const canvas = @import("canvas.zig");
const syntax = @import("syntax.zig");
const files = @import("files.zig");
const doc_mod = @import("doc.zig");
const Doc = doc_mod.Doc;
const Sel = doc_mod.Sel;
const Finder = @import("finder.zig").Finder;
const theme = @import("theme.zig");
const Theme = theme.Theme;
const settings = @import("settings.zig");
const Settings = settings.Settings;
const Bind = settings.Bind;
const bindName = settings.bindName;
const projects = @import("projects.zig");
const panel = @import("panel.zig");
const gui = @import("gui.zig");
const window = @import("window.zig");
const icons = @import("icons.zig");
const pages = @import("page.zig");
const pictures = @import("pictures.zig");
const intel = @import("intel.zig");
const git = @import("git.zig");
const changes = @import("changes.zig");
const notebook = @import("notebook.zig");
const table = @import("table.zig");
const menu = @import("menu.zig");
const Color = canvas.Color;
const Rect = canvas.Rect;
const Style = term.Style;
const key = term.key;

// ---- commands --------------------------------------------------------------

pub const Cmd = enum { projects, settings, themes, settings_file, reopen, open, commands, save, save_as, save_all, new, close, next_tab, prev_tab, find, replace, find_next, find_prev, grep, goto, sidebar, side_flip, focus_tree, minimap, undo, redo, cut, copy, paste, select_all, select_line, add_next, add_all, cursor_up, cursor_down, line_up, line_down, duplicate, duplicate_up, delete_line, line_below, line_above, bracket, grow, shrink, comment, indent, outdent, definition, references, documentation, rename_symbol, format, suggest, signature, actions, preview, go_back, problems, next_problem, prev_problem, servers, server_log, restart_servers, hints, bigger, smaller, normal_size, git_panel, changes, next_change, prev_change, undo_change, blame, commit, stage_all, unstage_all, branches, fetch, pull, push, new_here, folder_here, fold_all, as_text, note_run, note_run_next, note_run_all, note_interrupt, note_restart, note_add_code, note_add_text, note_kind, note_up, note_down, note_delete, note_clear, quit };

pub const Entry = struct { cmd: Cmd, title: []const u8, keys: []const Bind };

fn ctrl(c: u21) Bind {
    return .{ .code = c, .mods = .{ .ctrl = true } };
}
fn alt(c: u21) Bind {
    return .{ .code = c, .mods = .{ .alt = true } };
}
fn ctrlShift(c: u21) Bind {
    return .{ .code = c, .mods = .{ .ctrl = true, .shift = true } };
}
fn altShift(c: u21) Bind {
    return .{ .code = c, .mods = .{ .alt = true, .shift = true } };
}

// Ghostty keeps ctrl+shift+p/f/arrows, ctrl+tab and ctrl+comma for itself, so
// the first key listed is one that arrives everywhere.
pub const commands = [_]Entry{
    .{ .cmd = .open, .title = "Open file", .keys = &.{ctrl('e')} },
    .{ .cmd = .projects, .title = "Open project", .keys = &.{ctrl('r')} },
    .{ .cmd = .commands, .title = "All commands", .keys = &.{ ctrl('p'), .{ .code = key.f1 }, ctrlShift('p') } },
    .{ .cmd = .settings, .title = "Settings", .keys = &.{ alt(','), ctrl(',') } },
    .{ .cmd = .themes, .title = "Change theme", .keys = &.{alt('t')} },
    .{ .cmd = .settings_file, .title = "Open settings file", .keys = &.{} },
    .{ .cmd = .save, .title = "Save", .keys = &.{ctrl('s')} },
    .{ .cmd = .save_as, .title = "Save as", .keys = &.{altShift('s')} },
    .{ .cmd = .save_all, .title = "Save all", .keys = &.{} },
    .{ .cmd = .new, .title = "New file", .keys = &.{ctrl('n')} },
    .{ .cmd = .close, .title = "Close tab", .keys = &.{ctrl('w')} },
    .{ .cmd = .reopen, .title = "Reopen closed tab", .keys = &.{ altShift('t'), ctrlShift('t') } },
    .{ .cmd = .next_tab, .title = "Next tab", .keys = &.{ alt(key.right), ctrl(key.page_down) } },
    .{ .cmd = .prev_tab, .title = "Previous tab", .keys = &.{ alt(key.left), ctrl(key.page_up) } },
    .{ .cmd = .find, .title = "Find", .keys = &.{ctrl('f')} },
    .{ .cmd = .replace, .title = "Find and replace", .keys = &.{ctrl('h')} },
    .{ .cmd = .find_next, .title = "Next match", .keys = &.{.{ .code = key.f1 + 2 }} },
    .{ .cmd = .find_prev, .title = "Previous match", .keys = &.{.{ .code = key.f1 + 2, .mods = .{ .shift = true } }} },
    .{ .cmd = .grep, .title = "Search in all files", .keys = &.{ alt('f'), ctrlShift('f') } },
    .{ .cmd = .goto, .title = "Go to line", .keys = &.{ctrl('g')} },
    .{ .cmd = .sidebar, .title = "Show or hide sidebar", .keys = &.{ctrl('b')} },
    .{ .cmd = .side_flip, .title = "Move sidebar to the other side", .keys = &.{alt('b')} },
    .{ .cmd = .focus_tree, .title = "Go to sidebar", .keys = &.{ alt('e'), ctrlShift('e') } },
    .{ .cmd = .minimap, .title = "Show or hide minimap", .keys = &.{alt('m')} },
    .{ .cmd = .undo, .title = "Undo", .keys = &.{ctrl('z')} },
    .{ .cmd = .redo, .title = "Redo", .keys = &.{ ctrl('y'), ctrlShift('z') } },
    .{ .cmd = .cut, .title = "Cut", .keys = &.{ctrl('x')} },
    .{ .cmd = .copy, .title = "Copy", .keys = &.{ctrl('c')} },
    .{ .cmd = .paste, .title = "Paste", .keys = &.{ctrl('v')} },
    .{ .cmd = .select_all, .title = "Select all", .keys = &.{ctrl('a')} },
    .{ .cmd = .select_line, .title = "Select line", .keys = &.{ctrl('l')} },
    .{ .cmd = .add_next, .title = "Add cursor at next occurrence", .keys = &.{ctrl('d')} },
    .{ .cmd = .add_all, .title = "Select all occurrences", .keys = &.{ altShift('l'), ctrlShift('l'), .{ .code = key.f1 + 1, .mods = .{ .ctrl = true } } } },
    .{ .cmd = .cursor_up, .title = "Add cursor above", .keys = &.{ ctrlShift(key.up), ctrl(key.up) } },
    .{ .cmd = .cursor_down, .title = "Add cursor below", .keys = &.{ ctrlShift(key.down), ctrl(key.down) } },
    .{ .cmd = .line_up, .title = "Move line up", .keys = &.{ alt(key.up), .{ .code = key.up, .mods = .{ .ctrl = true, .alt = true, .shift = true } } } },
    .{ .cmd = .line_down, .title = "Move line down", .keys = &.{ alt(key.down), .{ .code = key.down, .mods = .{ .ctrl = true, .alt = true, .shift = true } } } },
    .{ .cmd = .duplicate, .title = "Duplicate line down", .keys = &.{ altShift(key.down), altShift('d'), ctrlShift('d') } },
    .{ .cmd = .duplicate_up, .title = "Duplicate line up", .keys = &.{altShift(key.up)} },
    .{ .cmd = .delete_line, .title = "Delete line", .keys = &.{ altShift('k'), ctrlShift('k') } },
    .{ .cmd = .line_below, .title = "New line below", .keys = &.{ctrl(key.enter)} },
    .{ .cmd = .line_above, .title = "New line above", .keys = &.{ctrlShift(key.enter)} },
    .{ .cmd = .bracket, .title = "Go to matching bracket", .keys = &.{ ctrlShift('\\'), alt('\\') } },
    .{ .cmd = .grow, .title = "Select more around the cursor", .keys = &.{altShift(key.right)} },
    .{ .cmd = .shrink, .title = "Select less again", .keys = &.{altShift(key.left)} },
    .{ .cmd = .comment, .title = "Toggle comment", .keys = &.{ctrl('/')} },
    .{ .cmd = .indent, .title = "Indent", .keys = &.{ctrl(']')} },
    .{ .cmd = .outdent, .title = "Outdent", .keys = &.{ctrl('[')} },
    .{ .cmd = .definition, .title = "Go to definition", .keys = &.{.{ .code = key.f1 + 11 }} },
    .{ .cmd = .references, .title = "Find all references", .keys = &.{ .{ .code = key.f1 + 11, .mods = .{ .shift = true } }, .{ .code = key.f1 + 11, .mods = .{ .alt = true } } } },
    .{ .cmd = .go_back, .title = "Go back", .keys = &.{ .{ .code = key.left, .mods = .{ .ctrl = true, .alt = true } }, ctrl('-') } },
    .{ .cmd = .documentation, .title = "Show documentation", .keys = &.{alt('k')} },
    .{ .cmd = .rename_symbol, .title = "Rename symbol", .keys = &.{.{ .code = key.f1 + 1 }} },
    .{ .cmd = .suggest, .title = "Show suggestions", .keys = &.{ctrl(' ')} },
    .{ .cmd = .signature, .title = "Show parameters", .keys = &.{ctrlShift(' ')} },
    .{ .cmd = .actions, .title = "Fixes and code actions", .keys = &.{ctrl('.')} },
    .{ .cmd = .format, .title = "Format file", .keys = &.{altShift('f')} },
    .{ .cmd = .next_problem, .title = "Go to next problem", .keys = &.{.{ .code = key.f1 + 7 }} },
    .{ .cmd = .prev_problem, .title = "Go to previous problem", .keys = &.{.{ .code = key.f1 + 7, .mods = .{ .shift = true } }} },
    .{ .cmd = .problems, .title = "List problems", .keys = &.{ alt('p'), ctrlShift('m') } },
    .{ .cmd = .hints, .title = "Show or hide inlay hints", .keys = &.{altShift('h')} },
    .{ .cmd = .servers, .title = "Language servers", .keys = &.{} },
    .{ .cmd = .server_log, .title = "Language server log", .keys = &.{} },
    .{ .cmd = .restart_servers, .title = "Restart language servers", .keys = &.{} },
    .{ .cmd = .bigger, .title = "Make code bigger", .keys = &.{ alt('='), ctrl('=') } },
    .{ .cmd = .smaller, .title = "Make code smaller", .keys = &.{alt('-')} },
    .{ .cmd = .normal_size, .title = "Code in the terminal's size", .keys = &.{ alt('0'), ctrl('0') } },
    .{ .cmd = .git_panel, .title = "Git panel", .keys = &.{ alt('g'), ctrlShift('g') } },
    .{ .cmd = .changes, .title = "Show or hide changes in this file", .keys = &.{alt('c')} },
    .{ .cmd = .next_change, .title = "Go to next change", .keys = &.{.{ .code = key.f1 + 6 }} },
    .{ .cmd = .prev_change, .title = "Go to previous change", .keys = &.{.{ .code = key.f1 + 6, .mods = .{ .shift = true } }} },
    .{ .cmd = .undo_change, .title = "Restore committed text here", .keys = &.{alt('z')} },
    .{ .cmd = .blame, .title = "Show or hide inline blame", .keys = &.{altShift('b')} },
    .{ .cmd = .commit, .title = "Commit", .keys = &.{altShift('g')} },
    .{ .cmd = .stage_all, .title = "Stage all changes", .keys = &.{} },
    .{ .cmd = .unstage_all, .title = "Unstage all changes", .keys = &.{} },
    .{ .cmd = .branches, .title = "Switch branch", .keys = &.{altShift('c')} },
    .{ .cmd = .fetch, .title = "Fetch", .keys = &.{} },
    .{ .cmd = .pull, .title = "Pull", .keys = &.{} },
    .{ .cmd = .push, .title = "Push", .keys = &.{} },
    .{ .cmd = .new_here, .title = "New file in this folder", .keys = &.{alt('n')} },
    .{ .cmd = .folder_here, .title = "New folder in this folder", .keys = &.{altShift('n')} },
    .{ .cmd = .fold_all, .title = "Close all folders in the sidebar", .keys = &.{} },
    .{ .cmd = .preview, .title = "Show or hide the preview", .keys = &.{ altShift('v'), ctrlShift('v') } },
    .{ .cmd = .as_text, .title = "Show as text, or as table or notebook", .keys = &.{alt('v')} },
    .{ .cmd = .note_run, .title = "Notebook: run cell", .keys = &.{.{ .code = key.enter, .mods = .{ .alt = true } }} },
    .{ .cmd = .note_run_next, .title = "Notebook: run cell and go to the next", .keys = &.{.{ .code = key.enter, .mods = .{ .shift = true } }} },
    .{ .cmd = .note_run_all, .title = "Notebook: run all cells", .keys = &.{} },
    .{ .cmd = .note_interrupt, .title = "Notebook: stop running", .keys = &.{} },
    .{ .cmd = .note_restart, .title = "Notebook: restart Python", .keys = &.{} },
    .{ .cmd = .note_add_code, .title = "Notebook: add code cell", .keys = &.{} },
    .{ .cmd = .note_add_text, .title = "Notebook: add text cell", .keys = &.{} },
    .{ .cmd = .note_kind, .title = "Notebook: change between code and text", .keys = &.{} },
    .{ .cmd = .note_up, .title = "Notebook: move cell up", .keys = &.{} },
    .{ .cmd = .note_down, .title = "Notebook: move cell down", .keys = &.{} },
    .{ .cmd = .note_delete, .title = "Notebook: delete cell", .keys = &.{} },
    .{ .cmd = .note_clear, .title = "Notebook: clear all outputs", .keys = &.{} },
    .{ .cmd = .quit, .title = "Quit", .keys = &.{ctrl('q')} },
};

pub fn titleOf(c: Cmd) []const u8 {
    for (commands) |e| if (e.cmd == c) return e.title;
    return "";
}

// ---- pieces ----------------------------------------------------------------

pub const Input = struct {
    buf: std.ArrayList(u8) = .empty,
    cur: usize = 0,
    /// Everything is selected; typing replaces it.
    all: bool = false,

    pub fn set(in: *Input, gpa: Allocator, s: []const u8) !void {
        in.buf.clearRetainingCapacity();
        for (s) |c| if (c >= ' ') try in.buf.append(gpa, c);
        in.cur = in.buf.items.len;
        in.all = in.cur > 0;
    }
    pub fn insert(in: *Input, gpa: Allocator, s: []const u8) !void {
        if (in.all) {
            in.buf.clearRetainingCapacity();
            in.cur = 0;
            in.all = false;
        }
        for (s) |c| if (c >= ' ' and in.buf.items.len < 4096) {
            try in.buf.insert(gpa, in.cur, c);
            in.cur += 1;
        };
    }
    fn back(in: *const Input, word: bool) usize {
        var i = in.cur;
        const s = in.buf.items;
        if (word) {
            while (i > 0 and !std.ascii.isAlphanumeric(s[i - 1])) i -= 1;
            while (i > 0 and std.ascii.isAlphanumeric(s[i - 1])) i -= 1;
            return i;
        }
        if (i > 0) i -= 1;
        while (i > 0 and s[i] & 0xc0 == 0x80) i -= 1;
        return i;
    }
    /// True when the text changed.
    pub fn press(in: *Input, code: u21, mods: term.Mods) bool {
        const s = in.buf.items;
        switch (code) {
            key.left => in.cur = in.back(mods.ctrl),
            key.right => if (in.cur < s.len) {
                in.cur += @min(term.decodeChar(s[in.cur..]).len, s.len - in.cur);
            },
            key.home => in.cur = 0,
            key.end => in.cur = s.len,
            'a' => if (mods.ctrl) {
                in.all = s.len > 0;
                return false;
            },
            key.backspace => {
                if (in.all) {
                    in.buf.clearRetainingCapacity();
                    in.cur = 0;
                } else {
                    const to = in.back(mods.ctrl or mods.alt);
                    in.buf.replaceRangeAssumeCapacity(to, in.cur - to, "");
                    in.cur = to;
                }
                in.all = false;
                return true;
            },
            else => return false,
        }
        in.all = false;
        return false;
    }
};

pub const Box = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
};

pub const Act = union(enum) { block, tab: usize, tab_close: usize, row: usize, side_head, side_edge, code, map, bar: BarId, item: usize, find_field, replace_field, cmd: Cmd, replace_one, replace_all, close_find, choice: u8, panel: panel.Act, intel: intel.Act, side: Side, name_field, git: changes.Act, table: table.Act, note: notebook.Act, page: pages.Act, menu: menu.Act };
const Hit = struct { r: Rect, act: Act };

const Layer = struct {
    id: u32,
    z: i32,
    shapes: std.ArrayList(canvas.Shape) = .empty,
    pics: std.ArrayList(Pic) = .empty,
    hash: u64 = 0,
    shown: bool = false,
};
const LayerName = enum { card, tree, tabs, guides, under, thumb, pop, ctl };
/// A picture beside the text; the pixels belong to the icon cache.
const Pic = struct { at: *const canvas.Canvas, x: f32, y: f32 };
/// Cells for code in a size or font of its own, drawn as one picture per line.
pub const Grid = struct {
    cols: i32 = 0,
    rows: i32 = 0,
    size: f32 = 0,
    cells: std.ArrayList(term.Cell) = .empty,
    /// Pictures by what is in them.
    strips: std.AutoHashMapUnmanaged(u64, Strip) = .empty,
    /// The picture that each row shows, 0 for none.
    shown: std.ArrayList(u32) = .empty,
    at: [2]f32 = .{ -1, -1 },
    last_id: u32 = 100,
    frame: u32 = 0,
    paint: canvas.Canvas,

    const Strip = struct { id: u32, frame: u32 };

    pub fn cell(g: *Grid, x: i32, y: i32) ?*term.Cell {
        if (x < 0 or y < 0 or x >= g.cols or y >= g.rows) return null;
        return &g.cells.items[@intCast(y * g.cols + x)];
    }
};
/// Where code is on screen, and the size of its cells.
pub const Metrics = struct { x: f32 = 0, y: f32 = 0, cw: f32 = 1, ch: f32 = 1 };

const map_image = 20;
const picture_image = 21;

const PickMode = enum { files, commands, grep, goto, projects, places, branches };
const Item = struct { index: usize, score: i32 };
const Side = enum { files, git };
/// A name being typed in the sidebar, for a new file or an old one.
const Naming = struct { kind: PromptKind, dir: bool, seen: bool = false };
const PromptKind = enum { close, quit, save_as, overwrite, replace, rename, discard, new_file, new_folder, move, trash };

/// What a scrollbar moves. `i` is the cell of a notebook.
pub const BarId = struct {
    of: enum { code, code_x, table, table_x, changes, changes_x, page, note, cell_x, out_x, tree, git, settings, choices },
    i: usize = 0,
};
const Bar = struct { id: BarId, track: Rect, thumb: Rect, max: f32, across: bool };

pub const App = struct {
    io: Io,
    gpa: Allocator,
    t: *term.Term,
    env: *const std.process.Environ.Map,
    th: Theme,
    set: Settings = .{},
    /// The settings that are in effect; a difference to `set` is put to work
    /// by the next draw.
    applied: ?Settings = null,
    store: settings.Store,
    set_changed: i64 = 0,
    /// Every known theme, once the settings window needs them.
    themes: std.ArrayList(theme.Spec) = .empty,
    theme_arena: std.heap.ArenaAllocator,
    all_themes: bool = false,
    /// A theme that is being tried out.
    preview: ?usize = null,
    panel: panel.State = .{},
    g: gui.Gui,
    grid: Grid,
    /// Drawing goes to `grid` instead of the terminal.
    /// The code being drawn is a cell that is not being edited.
    passive: bool = false,
    /// The cursor that was set before the code was drawn.
    outside: ?[2]i32 = null,
    in_grid: bool = false,
    text: Metrics = .{},
    note_view: notebook.View = .{},
    page: pages.State,
    pics: pictures.Store,
    menu: menu.State = .{},
    intel: intel.State,
    git: git.Repo,
    changes: changes.State = .{},
    state_dir: ?[]const u8,
    root: []const u8,
    root_own: ?[]u8 = null,
    /// Closing brings the whole project's tabs back next time.
    restored: bool = false,
    /// Folders offered by the project picker; the first few are recent ones.
    places: std.ArrayList([]const u8) = .empty,
    place_arena: std.heap.ArenaAllocator,
    recent: usize = 0,
    /// Paths of closed tabs.
    closed: std.ArrayList([]u8) = .empty,
    tree: files.Tree,
    row: usize = 0,
    row_top: usize = 0,
    /// False asks the sidebar to scroll to `row`.
    saw_row: bool = true,
    walker: ?*files.Walker = null,
    grep: ?*files.Grep = null,

    docs: std.ArrayList(*Doc) = .empty,
    active: usize = 0,
    side: Side = .files,
    naming: ?Naming = null,
    name_in: Input = .{},
    turn: u64 = 1,
    focus: enum { code, tree, name, git, message, find, replace, pick, prompt, settings } = .code,

    find_open: bool = false,
    replacing: bool = false,
    find_in: Input = .{},
    replace_in: Input = .{},
    finder: Finder,
    /// A jump that waits for the scan to get there.
    want: enum { none, first, next, prev } = .none,
    scan: []u8,

    mode: PickMode = .files,
    pick_in: Input = .{},
    items: std.ArrayList(Item) = .empty,
    item: usize = 0,
    item_top: usize = 0,
    seen: usize = 0,
    /// Where to go back to when "Go to line" is cancelled.
    before_goto: ?struct { sel: Sel, top: usize } = null,

    prompt: PromptKind = .close,
    /// The document the prompt is about; tabs can change behind it.
    prompt_doc: usize = 0,
    /// Where "Save as" goes once replacing that file is agreed to.
    prompt_path: []u8 = "",
    prompt_in: Input = .{},
    /// What to do once the running saves are done.
    then: enum { nothing, close, quit } = .nothing,
    then_doc: ?*Doc = null,
    /// Open this project instead of quitting.
    then_root: ?[]u8 = null,

    clip: []u8 = "",
    clip_lines: bool = false,

    msg: [200]u8 = undefined,
    msg_len: usize = 0,
    msg_until: i64 = 0,
    msg_bad: bool = false,

    frame: std.heap.ArenaAllocator,
    layers: std.EnumArray(LayerName, Layer) = .init(.{
        .card = .{ .id = 1, .z = -50 },
        .tree = .{ .id = 2, .z = -45 },
        .tabs = .{ .id = 3, .z = -45 },
        .guides = .{ .id = 4, .z = -38 },
        .under = .{ .id = 5, .z = -40 },
        .thumb = .{ .id = 6, .z = -46 },
        .pop = .{ .id = 7, .z = -10 },
        .ctl = .{ .id = 8, .z = -9 },
    }),
    paint: canvas.Canvas,
    map_hash: u64 = 0,
    map_shown: bool = false,
    map_late: bool = false,
    picture: ?*const Doc = null,
    picture_box: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// Forget what the terminal shows, after a resize.
    force: bool = true,

    hits: std.ArrayList(Hit) = .empty,
    hover: ?Act = null,
    drag: enum { none, select, words, lines, edge, side, map, bar, slider } = .none,
    drag_from: Sel = .at(0),
    grip: f32 = 0,
    mouse: struct { x: f32 = 0, y: f32 = 0 } = .{},
    /// The mouse was used, so its place is known.
    moused: bool = false,
    click: struct { at: i64 = 0, x: i32 = 0, y: i32 = 0, n: u32 = 0 } = .{},
    code: Box = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    gutter: i32 = 0,
    map: ?Rect = null,
    map_first: usize = 0,
    map_pitch: f32 = 3,
    bars: std.ArrayList(Bar) = .empty,
    /// Where the view ends, in pixels; its last whole line can end before that.
    floor: f32 = 0,
    /// The scrollbar being dragged.
    held: BarId = .{ .of = .code },
    tab_left: i32 = 0,
    cursor: ?[2]i32 = null,
    last_disk: i64 = 0,
    last_input: i64 = 0,
    last_draw: i64 = 0,
    /// Go here once enough lines are known.
    goto_line: ?struct { doc: *Doc, line: usize, col: usize } = null,
    quit: bool = false,

    pub fn init(io: Io, gpa: Allocator, t: *term.Term, env: *const std.process.Environ.Map, root: []const u8, state_dir: ?[]const u8, settings_path: ?[]const u8) !App {
        var a: App = .{
            .io = io,
            .gpa = gpa,
            .t = t,
            .env = env,
            .th = undefined,
            .store = .init(gpa, io, settings_path),
            .theme_arena = .init(gpa),
            .place_arena = .init(gpa),
            .root = root,
            .state_dir = state_dir,
            .tree = .init(gpa, io, root),
            .frame = .init(gpa),
            .paint = .{ .gpa = gpa },
            .page = .{ .arena = .init(gpa) },
            .pics = .{ .gpa = gpa, .io = io },
            .g = .init(gpa),
            .grid = .{ .paint = .{ .gpa = gpa } },
            .git = try .init(gpa, io, env, root, -1),
            .intel = .{ .client = .init(gpa, io, env, root), .place_arena = .init(gpa) },
            .finder = .{ .gpa = gpa },
            .scan = try gpa.alloc(u8, 256 * 1024),
        };
        a.git.wake = a.intel.client.wake;
        t.wake = a.intel.client.wake;
        a.pics.wake = a.intel.client.wake;
        try theme.addBuiltin(a.theme_arena.allocator(), &a.themes);
        if (t.graphics) if (env.get("HOME")) |h| {
            // Zed's own choices make good defaults.
            const z = icons.Zed.load(a.g.arena.allocator(), io, h);
            a.g.zed = z;
            const b = &a.store.base;
            if (z.ui_weight) |w| b.ui_weight = @round(std.math.clamp(w, 100, 900));
            if (z.code_weight) |w| b.code_weight = @round(std.math.clamp(w, 100, 900));
            if (z.line_height) |x| {
                b.line_height = if (x == 1.3) .standard else if (x == 1.618) .comfortable else .custom;
                if (b.line_height == .custom) b.line_height_custom = @round(std.math.clamp(x, 1, 4) * 100);
            }
            a.set = b.*;
        };
        const found = a.store.load(&a.set) catch |e| blk: {
            a.say(true, "Settings not used, the file has a mistake: {s}", .{@errorName(e)});
            break :blk true;
        };
        if (!found) a.oldLayout();
        a.tree.hidden = a.set.hidden;
        _ = try a.tree.refresh();
        a.row = a.tree.rows.len;
        try a.apply();
        return a;
    }

    pub fn deinit(a: *App) void {
        a.remember();
        if (a.store.unsaved(a.set)) a.store.save(a.set) catch {}; // nobody is left to tell
        a.store.deinit();
        a.theme_arena.deinit();
        a.place_arena.deinit();
        a.panel.deinit(a.gpa);
        a.g.deinit();
        a.page.deinit();
        a.pics.deinit();
        a.grid.cells.deinit(a.gpa);
        a.grid.strips.deinit(a.gpa);
        a.grid.shown.deinit(a.gpa);
        a.grid.paint.deinit();
        a.gpa.free(a.menu.path);
        a.gpa.free(a.prompt_path);
        a.note_view.shown.deinit(a.gpa);
        a.note_view.next.deinit(a.gpa);
        a.t.wake = -1;
        a.git.deinit();
        a.changes.deinit(a.gpa);
        a.intel.deinit(a.gpa);
        for (a.closed.items) |x| a.gpa.free(x);
        a.closed.deinit(a.gpa);
        defer if (a.root_own) |x| a.gpa.free(x);
        if (a.then_root) |x| a.gpa.free(x);
        for (a.docs.items) |d| d.destroy();
        a.docs.deinit(a.gpa);
        a.tree.deinit();
        if (a.grep) |g| g.destroy();
        if (a.walker) |w| w.destroy();
        a.finder.deinit();
        a.gpa.free(a.scan);
        for ([_]*Input{ &a.find_in, &a.replace_in, &a.pick_in, &a.prompt_in, &a.name_in }) |in| in.buf.deinit(a.gpa);
        a.items.deinit(a.gpa);
        a.gpa.free(a.clip);
        a.frame.deinit();
        a.paint.deinit();
        for (&a.layers.values) |*l| {
            l.shapes.deinit(a.gpa);
            l.pics.deinit(a.gpa);
        }
        a.hits.deinit(a.gpa);
        a.bars.deinit(a.gpa);
    }

    /// Earlier versions kept the layout elsewhere.
    fn oldLayout(a: *App) void {
        const dir = a.state_dir orelse return;
        const path = std.fs.path.join(a.gpa, &.{ dir, "layout.json" }) catch return;
        defer a.gpa.free(path);
        const s = Io.Dir.cwd().readFileAlloc(a.io, path, a.gpa, .limited(4096)) catch return;
        defer a.gpa.free(s);
        a.store.read(s, &a.set) catch {
            a.set = .{};
        };
    }

    // ---- settings ----------------------------------------------------------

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

    fn themeIndex(a: *App) !usize {
        for (0..2) |_| {
            for (a.themes.items, 0..) |t, i| if (std.mem.eql(u8, t.name, a.store.theme)) return i;
            try a.loadThemes();
        }
        return 0;
    }

    /// Work out every colour again.
    pub fn retheme(a: *App) !void {
        const spec = a.themes.items[a.preview orelse try a.themeIndex()];
        a.th = .init(a.base(), spec, a.set.own_background, a.store.colorsOf(spec.name), a.set.rainbow);
        const plain = spec.colors.get(.background) == null and a.store.colorsOf(spec.name).get(.background) == null;
        try a.t.setColors(if (a.set.own_background and !plain) a.th.bg else null, if (plain) null else a.th.cursor);
        a.map_hash = 0;
        a.g.pickIcons(a);
    }

    /// Put changed settings to work.
    fn apply(a: *App) !void {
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
            .tables = s.tables,
            .notebooks = s.notebooks,
        };
        if (before == null or before.?.detect_indent != s.detect_indent or before.?.tab_size != s.tab_size or before.?.tab_kind != s.tab_kind) {
            for (a.docs.items) |d| d.findIndent();
        }
        a.finder.case = s.search_case;
        if (before != null and a.g.state != .unread and (before.?.ui_weight != s.ui_weight or before.?.code_weight != s.code_weight)) a.g.loadFonts(a);
        if (before != null and before.?.search_case != s.search_case and a.find_open) try a.research(false);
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

    fn saveSettings(a: *App) void {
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

    // ---- projects ----------------------------------------------------------

    fn projectsPath(a: *App) ?[]u8 {
        return std.fs.path.join(a.gpa, &.{ a.state_dir orelse return null, "projects.json" }) catch null;
    }

    /// Note this project and its open files.
    fn remember(a: *App) void {
        const path = a.projectsPath() orelse return;
        defer a.gpa.free(path);
        var list: std.ArrayList(projects.File) = .empty;
        defer list.deinit(a.gpa);
        var active: usize = 0;
        for (a.docs.items, 0..) |d, i| if (d.path) |p| {
            if (i == a.active) active = list.items.len;
            list.append(a.gpa, .{ .path = p, .line = if (d.asleep) d.wake_line else d.buf.lineOf(d.main().head) }) catch return;
        };
        projects.remember(a.gpa, a.io, path, .{
            .path = a.root,
            .at = @intCast(@divFloor(Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s)),
            .active = active,
            .files = list.items,
        }, !a.restored) catch {}; // only the list of recent projects suffers
    }

    /// Open what was open in this project last time.
    pub fn restore(a: *App) !void {
        a.restored = true;
        if (!a.set.reopen) return;
        const path = a.projectsPath() orelse return;
        defer a.gpa.free(path);
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        for (projects.load(arena.allocator(), a.io, path)) |p| if (std.mem.eql(u8, p.path, a.root)) {
            const wanted = if (p.active < p.files.len) p.files[p.active].path else "";
            // Only the tab in front is read; the others when they are shown.
            for (p.files[0..@min(p.files.len, 100)]) |f| {
                _ = Io.Dir.cwd().statFile(a.io, f.path, .{}) catch continue; // gone by now
                const known = for (a.docs.items) |d| {
                    if (d.path != null and std.mem.eql(u8, d.path.?, f.path)) break true;
                } else false;
                if (known) continue;
                const d = try Doc.dozing(a.gpa, a.io, f.path, f.line);
                errdefer d.destroy();
                try a.docs.append(a.gpa, d);
            }
            var at = a.active;
            for (a.docs.items, 0..) |d, i| if (d.path != null and std.mem.eql(u8, d.path.?, wanted)) {
                at = i;
            };
            if (a.docs.items.len > 0) try a.show(@min(at, a.docs.items.len - 1));
        };
    }

    /// Quit, or go on to the next project.
    fn leave(a: *App) !void {
        const root = a.then_root orelse {
            a.quit = true;
            return;
        };
        a.then_root = null;
        a.remember();
        while (a.docs.items.len > 0) a.closeDoc(a.docs.items[a.docs.items.len - 1]);
        intel.close(a);
        a.intel.client.root = root;
        a.git.close();
        a.git.root = root;
        a.changes.message.buf.clearRetainingCapacity();
        a.changes.message.cur = 0;
        // The background threads read the old path.
        if (a.grep) |g| g.destroy();
        a.grep = null;
        if (a.walker) |w| w.destroy();
        a.walker = null;
        a.tree.deinit();
        if (a.root_own) |x| a.gpa.free(x);
        a.root_own = root;
        a.root = root;
        a.tree = .init(a.gpa, a.io, root);
        a.tree.hidden = a.set.hidden;
        a.row = 0;
        a.row_top = 0;
        a.active = 0;
        a.focus = .code;
        a.find_open = false;
        _ = try a.tree.refresh();
        a.row = a.tree.rows.len;
        try a.restore();
        a.remember();
        a.say(false, "Opened {s}", .{std.fs.path.basename(root)});
    }

    fn openProject(a: *App, path: []const u8) !void {
        if (std.mem.eql(u8, path, a.root)) return;
        const own = try a.gpa.dupe(u8, path);
        if (a.then_root) |x| a.gpa.free(x);
        a.then_root = own;
        for (a.docs.items) |d| if (d.dirty()) return a.ask(.quit);
        for (a.docs.items) |d| if (d.job != null) {
            a.then = .quit;
            return;
        };
        try a.leave();
    }

    /// `~/x` for a path in the home folder.
    fn short(a: *App, path: []const u8) []const u8 {
        const home = a.env.get("HOME") orelse return path;
        if (std.mem.eql(u8, home, path)) return "~";
        return if (files.relative(home, path)) |x| a.print("~/{s}", .{x}) else path;
    }

    fn addPlace(a: *App, path: []const u8) !void {
        if (std.mem.eql(u8, path, a.root)) return;
        for (a.places.items) |p| if (std.mem.eql(u8, p, path)) return;
        try a.places.append(a.place_arena.allocator(), path);
    }

    fn addFolders(a: *App, parent: []const u8, prefix: []const u8) !void {
        const alloc = a.place_arena.allocator();
        var dir = Io.Dir.openDirAbsolute(a.io, parent, .{ .iterate = true }) catch return;
        defer dir.close(a.io);
        const from = a.places.items.len;
        var it = dir.iterate();
        while (it.next(a.io) catch null) |e| {
            if (e.kind != .directory or files.skipped(e.name) or a.places.items.len > 3000) continue;
            if (e.name[0] == '.' and (prefix.len == 0 or prefix[0] != '.')) continue;
            if (!std.ascii.startsWithIgnoreCase(e.name, prefix)) continue;
            try a.addPlace(try std.fs.path.join(alloc, &.{ parent, e.name }));
        }
        if (from < a.places.items.len) std.mem.sort([]const u8, a.places.items[from..], {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.ascii.lessThanIgnoreCase(x, y);
            }
        }.less);
    }

    /// Recent projects, then their neighbours; or what a typed path leads to.
    fn findPlaces(a: *App) !void {
        _ = a.place_arena.reset(.retain_capacity);
        a.places = .empty;
        a.recent = 0;
        const alloc = a.place_arena.allocator();
        const q = a.pick_in.buf.items;
        if (q.len > 0 and (q[0] == '/' or q[0] == '~')) {
            const home = a.env.get("HOME") orelse "/";
            const full = if (q[0] == '~') try std.mem.concat(alloc, u8, &.{ home, q[1..] }) else try alloc.dupe(u8, q);
            const cut = std.mem.findScalarLast(u8, full, '/') orelse return;
            const parent = if (cut == 0) "/" else full[0..cut];
            const whole = std.mem.trimEnd(u8, full, "/");
            if (whole.len > 0) if (Io.Dir.cwd().statFile(a.io, whole, .{})) |st| {
                if (st.kind == .directory) try a.addPlace(try std.fs.path.resolve(alloc, &.{whole}));
            } else |_| {};
            return a.addFolders(try std.fs.path.resolve(alloc, &.{parent}), full[cut + 1 ..]);
        }
        const path = a.projectsPath() orelse return;
        defer a.gpa.free(path);
        for (projects.load(alloc, a.io, path)) |p| {
            const st = Io.Dir.cwd().statFile(a.io, p.path, .{}) catch continue;
            if (st.kind == .directory) try a.addPlace(p.path);
        }
        a.recent = a.places.items.len;
        if (std.fs.path.dirname(a.root)) |d| try a.addFolders(d, "");
        for (0..@min(a.recent, 5)) |i| if (std.fs.path.dirname(a.places.items[i])) |d| try a.addFolders(d, "");
    }

    // ---- saving by itself --------------------------------------------------

    fn canAutosave(d: *const Doc) bool {
        return d.dirty() and d.path != null and d.job == null and !d.conflict and !d.binary and !d.damaged() and d.auto_version != d.version and d.buf.len() <= 32 << 20;
    }

    fn autosave(a: *App, d: *Doc) !void {
        _ = try d.checkDisk();
        if (d.conflict) return a.say(true, "{s} was changed by another program", .{d.name()});
        d.auto_version = d.version;
        d.quiet = true;
        d.save() catch |e| {
            d.quiet = false;
            return a.say(true, "Cannot save {s}: {s}", .{ d.name(), explain(e) });
        };
        try a.finishSaves();
    }

    /// What typing goes to: the open file, or a cell of an open notebook.
    pub fn doc(a: *App) ?*Doc {
        const d = a.file() orelse return null;
        if (d.view == .notebook) if (notebook.edited(d)) |c| return c;
        return d;
    }
    /// The file in the current tab.
    pub fn file(a: *App) ?*Doc {
        return if (a.docs.items.len == 0) null else a.docs.items[a.active];
    }
    /// Before a document that is not a tab goes away.
    pub fn forgetDoc(a: *App, d: *Doc) void {
        if (a.finder.doc == d) {
            a.finder.doc = null;
            a.finder.phase = .done;
            a.want = .none;
        }
        if (a.goto_line) |g| if (g.doc == d) {
            a.goto_line = null;
        };
        if (a.drag == .select or a.drag == .words or a.drag == .lines) a.drag = .none;
        intel.forget(a, d);
    }

    /// Open a tab with text that is not a file.
    pub fn showText(a: *App, title: []const u8, s: []const u8) !void {
        const d = try Doc.create(a.gpa, a.io);
        errdefer d.destroy();
        d.title = title;
        try d.insert(.none, &.{s});
        d.saved_id = d.id;
        try a.docs.append(a.gpa, d);
        try a.show(a.docs.items.len - 1);
    }

    /// Move a file or folder to the desktop's trash.
    pub fn trash(a: *App, path: []const u8) !void {
        const r = std.process.run(a.frame.allocator(), a.io, .{ .argv = &.{ "gio", "trash", "--", path } }) catch |e| return a.say(true, "Cannot move it to the trash: {s}", .{explain(e)});
        if (!r.term.success()) return a.say(true, "Cannot move it to the trash: {s}", .{std.mem.trim(u8, r.stderr[0..@min(r.stderr.len, 120)], "\n")});
        a.say(false, "Moved {s} to the trash", .{std.fs.path.basename(path)});
        _ = try a.refreshTree();
        a.git.stale = true;
    }

    pub fn say(a: *App, bad: bool, comptime fmt: []const u8, args: anytype) void {
        const s = std.fmt.bufPrint(&a.msg, fmt, args) catch a.msg[0..];
        a.msg_len = s.len;
        a.msg_bad = bad;
        a.msg_until = a.t.now() + @as(i64, if (bad) 7000 else 3000);
    }

    fn explain(e: anyerror) []const u8 {
        return switch (e) {
            error.AccessDenied, error.PermissionDenied => "permission denied",
            error.IsDirectory, error.IsDir => "that is a folder",
            error.NotARegularFile => "not a regular file",
            error.NoSpaceLeft => "the disk is full",
            error.FileNotFound => "not found",
            error.ReadOnlyFileSystem => "the file system is read-only",
            error.TooManyLines => "too many lines selected for that",
            error.OneBlockAtATime => "select one block of lines to move",
            error.LineTooLong => "that line is too long to move",
            error.NoComments => "this language has no comments",
            error.TooMuchToCopy => "over 256 MB is too much to copy",
            error.StillSaving => "still saving",
            error.PathAlreadyExists => "a leftover temporary file is in the way",
            else => @errorName(e),
        };
    }

    // ---- main loop ---------------------------------------------------------

    pub fn run(a: *App) !void {
        errdefer a.rescue();
        while (!a.quit) {
            try a.draw();
            const now = a.t.now();
            var wait: i32 = 1000;
            if (a.msg_len > 0) wait = @intCast(std.math.clamp(a.msg_until - now, 1, 1000));
            if (a.busy()) wait = 60;
            if (a.map_late or a.drag == .select or a.drag == .words or a.drag == .lines) wait = 40;
            if (a.set.autosave == .delay) for (a.docs.items) |d| if (canAutosave(d)) {
                wait = @min(wait, 200);
            };
            if (a.store.unsaved(a.set)) wait = @min(wait, 200);
            wait = @min(wait, @min(notebook.patience(a), @min(intel.patience(a), changes.patience(a))));
            const blinks = a.set.blink and a.grid.shown.items.len > 0 and a.focus == .code;
            if (blinks) wait = @min(wait, @as(i32, @intCast(530 - @mod(now - a.last_input, 530))) + 1);
            if (a.finder.scanning()) wait = 0;
            // Work and events that change nothing visible do not redraw.
            while (true) {
                a.t.poll(wait) catch |e| {
                    if (e != error.TerminalClosed) return e;
                    return a.rescue();
                };
                if (term.asked_to_quit.load(.acquire)) return a.rescue();
                var changed = false;
                while (a.t.next()) |e| {
                    a.last_input = a.t.now();
                    // A click means what is drawn under it, so earlier events
                    // must be drawn first.
                    if (changed and e == .mouse and e.mouse.kind == .press) try a.draw();
                    if (a.event(e) catch |x| a.trouble(x)) changed = true;
                }
                if (try a.t.resize()) {
                    a.force = true;
                    if (a.t.wiped) {
                        a.t.wiped = false;
                        a.grid.strips.clearRetainingCapacity();
                        a.grid.shown.clearRetainingCapacity();
                        notebook.unsent(a);
                        a.pics.unsent();
                    }
                    changed = true;
                }
                if (a.tick() catch |x| a.trouble(x)) changed = true;
                if (blinks and @divFloor(a.t.now() - a.last_input, 530) != @divFloor(now - a.last_input, 530)) changed = true;
                if (changed or a.quit) break;
            }
        }
    }

    /// A command that fails says so; it must not take unsaved work with it.
    fn trouble(a: *App, e: anyerror) bool {
        a.say(true, "That did not work: {s}", .{@errorName(e)});
        return true;
    }

    fn busy(a: *App) bool {
        for (a.docs.items) |d| if (d.job != null or d.buf.indexing()) return true;
        if (a.focus == .pick) {
            if (a.mode == .files and a.walker != null and !a.walker.?.done.load(.acquire)) return true;
            if (a.mode == .grep and a.grep != null and a.seen != a.grep.?.found.slice().len) return true;
            if (a.mode == .grep and a.grep != null and !a.grep.?.done.load(.acquire)) return true;
        }
        return false;
    }

    /// Background progress. True when the screen may differ.
    fn tick(a: *App) !bool {
        var changed = false;
        const now = a.t.now();
        if (a.msg_len > 0 and now >= a.msg_until) {
            a.msg_len = 0;
            changed = true;
        }
        for (a.docs.items) |d| {
            if (d.tick()) changed = true;
            if (d.job != null) changed = true;
        }
        try a.finishSaves();
        for (a.docs.items) |d| {
            if (d.seen_version != d.version) {
                d.seen_version = d.version;
                d.touched = now;
            }
            if (a.set.autosave == .delay and a.focus != .prompt and now - d.touched >= a.set.autosave_delay and canAutosave(d)) {
                try a.autosave(d);
                changed = true;
            }
        }
        // Wait for a pause, so dragging a slider does not write a hundred times.
        if (a.store.unsaved(a.set) and now - a.last_input > 300 and a.drag == .none) {
            a.saveSettings();
            changed = true;
        }
        if (a.goto_line) |g| if (!g.doc.buf.indexing() or g.line < g.doc.buf.lineCount()) {
            a.goto_line = null;
            a.jump(g.doc, g.line, g.col, 0);
            changed = true;
        };
        if (a.finder.scanning()) {
            // Offsets found before an edit mean nothing after it.
            if (a.doc()) |d| if (!a.finder.fresh(d)) {
                const want = a.want;
                try a.research(false);
                a.want = want;
            };
            const until = now + 8;
            while (a.finder.scanning() and a.t.now() < until) try a.finder.step(a.scan);
            const waiting = a.want != .none;
            a.settle();
            // Drawing takes time from the search, so report now and then.
            if (!a.finder.scanning() or (waiting and a.want == .none) or now - a.last_draw > 60) changed = true;
        }
        if (a.focus == .pick) {
            const n = if (a.mode == .files and a.walker != null) a.walker.?.found.slice().len else if (a.mode == .grep and a.grep != null) a.grep.?.found.slice().len else a.seen;
            if (n != a.seen) {
                try a.filter();
                changed = true;
            }
        }
        if (try intel.tick(a)) changed = true;
        if (try notebook.tick(a)) changed = true;
        if (a.pics.news()) changed = true;
        if (try changes.tick(a)) changed = true;
        if (a.map_late and now - a.last_input > 35) changed = true;
        if (a.drag == .select or a.drag == .words or a.drag == .lines) if (a.doc()) |d| {
            const y = (a.mouse.y - a.text.y) / a.text.ch;
            const top: f32 = @floatFromInt(a.code.y);
            if (y < top) d.top -|= @intFromFloat(@ceil((top - y) / 2));
            const bottom: f32 = @floatFromInt(a.code.y + a.code.h);
            if (y >= bottom - 0.2) d.top = @min(d.top + @as(usize, @intFromFloat(@max(@ceil((y - bottom) / 2), 1))), d.buf.lineCount() - 1);
            if (y < top or y >= bottom - 0.2) {
                a.dragTo(d);
                changed = true;
            }
        };
        if (now - a.last_disk > 2000) {
            if (try a.checkDisk()) changed = true;
        }
        return changed;
    }

    fn checkDisk(a: *App) !bool {
        notebook.syncAll(a);
        a.last_disk = a.t.now();
        var changed = try a.refreshTree();
        if (a.store.outdated() and !a.store.unsaved(a.set)) {
            if (a.store.load(&a.set)) |_| a.say(false, "Settings reloaded", .{}) else |e| a.say(true, "Settings not used, the file has a mistake: {s}", .{@errorName(e)});
            a.applied = null;
            changed = true;
        }
        for (a.docs.items) |d| {
            if (!a.set.reload and !d.dirty()) continue;
            const before = d.conflict;
            if (try d.checkDisk()) {
                if (d == a.file()) a.say(false, "Reloaded {s}, it changed on disk", .{d.name()});
                changed = true;
            }
            if (d.conflict != before) {
                a.say(true, "{s} was changed by another program", .{d.name()});
                changed = true;
            }
        }
        return changed;
    }

    pub fn refreshTree(a: *App) !bool {
        const at = if (a.row < a.tree.rows.len) try a.gpa.dupe(u8, a.tree.rows[a.row].path) else null;
        defer if (at) |p| a.gpa.free(p);
        if (!try a.tree.refresh()) return false;
        a.git.stale = true;
        a.row = if (at == null) a.tree.rows.len else @min(a.row, a.tree.rows.len -| 1);
        if (at) |p| for (a.tree.rows, 0..) |r, i| if (std.mem.eql(u8, r.path, p)) {
            a.row = i;
        };
        return true;
    }

    /// The terminal is going away: keep copies of unsaved work.
    fn rescue(a: *App) void {
        notebook.syncAll(a);
        a.remember();
        a.restored = false; // the paths are about to change
        const dir = a.state_dir orelse return;
        for (a.docs.items, 0..) |d, i| {
            // A save that is under way may still fail.
            if (d.job) |j| {
                if (j.thread) |t| t.join();
                j.thread = null;
                if (d.pollSave()) |r| r catch {};
            }
            if (!d.dirty() or d.buf.len() == 0) continue;
            const stamp = @divFloor(Io.Clock.real.now(a.io).nanoseconds, std.time.ns_per_s);
            const path = std.fmt.allocPrint(a.gpa, "{s}/rescued/{d}-{d}-{s}", .{ dir, stamp, i, d.name() }) catch continue;
            defer a.gpa.free(path);
            d.setPath(path) catch continue;
            d.save() catch continue;
            if (d.job) |j| if (j.thread) |t| {
                t.join();
                j.thread = null;
            };
            if (d.pollSave()) |r| r catch {}; // nobody is left to tell
        }
    }

    // ---- documents ---------------------------------------------------------

    pub fn openPath(a: *App, path: []const u8) !void {
        for (a.docs.items, 0..) |d, i| if (d.path) |p| if (std.mem.eql(u8, p, path)) return a.show(i);
        const d = Doc.open(a.gpa, a.io, path) catch |e| {
            return a.say(true, "Cannot open {s}: {s}", .{ std.fs.path.basename(path), explain(e) });
        };
        errdefer d.destroy();
        try a.docs.append(a.gpa, d);
        d.view = d.home();
        try a.show(a.docs.items.len - 1);
    }

    /// Read the file of a tab that is only a name so far.
    pub fn wake(a: *App, d: *Doc) !void {
        if (!d.asleep) return;
        d.load() catch |e| {
            d.asleep = false;
            d.unread = true;
            d.binary = true;
            return a.say(true, "Cannot open {s}: {s}", .{ d.name(), explain(e) });
        };
        d.view = d.home();
        a.git.forget(d);
        a.jump(d, d.wake_line, 0, 0);
    }

    pub fn show(a: *App, i: usize) !void {
        a.active = i;
        a.focus = .code;
        try a.wake(a.docs.items[i]);
        if (a.docs.items[i].path) |p| {
            try a.tree.reveal(p);
            _ = try a.refreshTree();
            for (a.tree.rows, 0..) |r, k| if (std.mem.eql(u8, r.path, p)) {
                a.row = k;
            };
        }
        a.saw_row = false;
        if (a.find_open) try a.research(false);
    }

    pub fn closeDoc(a: *App, d: *Doc) void {
        const i = std.mem.findScalar(*Doc, a.docs.items, d) orelse return;
        _ = a.docs.orderedRemove(i);
        a.forgetDoc(d);
        if (d.note) |n| for (n.cells.items) |c| a.forgetDoc(c.doc);
        if (a.picture == d) a.force = true;
        a.git.forget(d);
        if (d.path) |p| if (a.gpa.dupe(u8, p)) |own| {
            a.closed.append(a.gpa, own) catch a.gpa.free(own);
        } else |_| {};
        d.destroy();
        const front = a.active == i;
        if (a.active > i or a.active == a.docs.items.len) a.active -|= 1;
        if (front) {
            // Back to where one was before.
            var last: u64 = 0;
            for (a.docs.items, 0..) |x, n| if (x.turn > last) {
                last = x.turn;
                a.active = n;
            };
        }
        if (a.docs.items.len == 0) {
            a.find_open = false;
            if (a.focus != .tree) a.focus = .code;
        }
    }

    pub fn save(a: *App, d: *Doc, sure: bool) !bool {
        if (d.path == null) {
            a.askAbout(d, .save_as);
            try a.prompt_in.set(a.gpa, "");
            return false;
        }
        if (d.unread) {
            a.say(true, "This file could not be read, so it is not saved", .{});
            return false;
        }
        if (d.damaged()) {
            a.say(true, "The file was cut short while open; saving would lose the rest. Use Save as.", .{});
            return false;
        }
        if (!sure) {
            _ = try d.checkDisk();
            if (d.conflict) {
                a.askAbout(d, .overwrite);
                return false;
            }
        }
        if (a.set.trim or a.set.final_newline) try d.tidy(a.set.trim, a.set.final_newline);
        d.save() catch |e| {
            a.say(true, "Cannot save: {s}", .{explain(e)});
            return false;
        };
        try a.finishSaves();
        return true;
    }

    fn finishSaves(a: *App) !void {
        var left = false;
        var i = a.docs.items.len;
        while (i > 0) {
            i -= 1;
            const d = a.docs.items[i];
            if (d.pollSave()) |r| {
                defer d.quiet = false;
                if (r) |_| {
                    if (!d.quiet) a.say(false, "Saved {s}", .{d.name()});
                    intel.saved(a, d);
                    a.git.stale = true;
                } else |e| {
                    a.say(true, "Could not save {s}: {s}", .{ d.name(), explain(e) });
                    a.then = .nothing;
                }
                _ = try a.refreshTree();
            }
            if (d.job != null) left = true;
        }
        if (left) return;
        switch (a.then) {
            .nothing => {},
            .close => if (a.then_doc) |d| if (std.mem.findScalar(*Doc, a.docs.items, d) != null and !d.dirty()) a.closeDoc(d),
            .quit => {
                a.then = .nothing;
                for (a.docs.items) |d| if (d.dirty()) return;
                return a.leave();
            },
        }
        a.then = .nothing;
    }

    pub fn ask(a: *App, kind: PromptKind) void {
        a.prompt = kind;
        a.focus = .prompt;
        a.prompt_doc = if (a.file()) |d| d.uid else 0;
    }
    /// Ask about one document, and show which one it is.
    fn askAbout(a: *App, d: *Doc, kind: PromptKind) void {
        if (std.mem.findScalar(*Doc, a.docs.items, d)) |i| a.active = i;
        a.ask(kind);
        a.prompt_doc = d.uid;
    }
    /// The document of the prompt, if it is still open.
    fn asked(a: *App) ?*Doc {
        for (a.docs.items) |d| if (d.uid == a.prompt_doc) return d;
        return null;
    }

    fn jump(a: *App, d: *Doc, line: usize, col: usize, size: usize) void {
        if (line >= d.buf.lineCount() and d.buf.indexing()) {
            a.goto_line = .{ .doc = d, .line = line, .col = col };
            if (line == std.math.maxInt(usize)) a.say(false, "Counting lines, then going to the end", .{}) else a.say(false, "Counting lines, then going to {d}", .{line + 1});
            return;
        }
        const l = @min(line, d.buf.lineCount() - 1);
        const p = @min(d.buf.lineStart(l) + col, d.lineEnd(l));
        d.select(.{ .anchor = p, .head = @min(p + size, d.buf.len()) });
        d.reveal = .center;
    }

    /// Open the file and go there; `line` counts from 1.
    pub fn openAt(a: *App, path: []const u8, line: usize) !void {
        try a.openPath(path);
        if (line > 0) if (a.doc()) |d| a.jump(d, line - 1, 0, 0);
    }

    // ---- find --------------------------------------------------------------

    fn research(a: *App, go: bool) !void {
        const d = a.doc() orelse return;
        try a.finder.start(d, a.find_in.buf.items, @min(if (go) a.drag_from.lo() else d.main().lo(), d.buf.len()));
        a.want = if (go and a.find_in.buf.items.len > 0) .first else .none;
    }

    /// Carry out a waiting jump if the scan has found its answer.
    fn settle(a: *App) void {
        const d = a.doc() orelse return;
        if (a.want == .none or !a.finder.fresh(d)) return;
        const s = d.main();
        const r = switch (a.want) {
            .none => return,
            .first => a.finder.next(a.finder.origin),
            .next => a.finder.next(if (s.empty()) s.head else s.lo() + 1),
            .prev => a.finder.prev(s.lo()),
        };
        switch (r) {
            .wait => return,
            .none => {},
            .at => |p| {
                d.select(.{ .anchor = p, .head = p + a.finder.needle.items.len });
                d.reveal = .center;
            },
        }
        a.want = .none;
    }

    fn step(a: *App, back: bool) !void {
        const d = a.doc() orelse return;
        if (a.find_in.buf.items.len == 0) return a.openFind(false);
        if (!a.finder.fresh(d) or !std.mem.eql(u8, a.finder.needle.items, a.find_in.buf.items)) try a.research(false);
        a.want = if (back) .prev else .next;
        a.settle();
    }

    fn openFind(a: *App, replacing: bool) !void {
        const d = a.doc() orelse return;
        a.find_open = true;
        a.replacing = replacing;
        a.focus = .find;
        a.drag_from = d.main();
        const s = d.main();
        if (!s.empty() and s.hi() - s.lo() < 200 and d.buf.lineOf(s.lo()) == d.buf.lineOf(s.hi())) {
            var tmp: [200]u8 = undefined;
            try a.find_in.set(a.gpa, d.buf.read(s.lo(), tmp[0 .. s.hi() - s.lo()]));
        } else a.find_in.all = a.find_in.buf.items.len > 0;
        try a.research(false);
    }

    /// Why this text cannot be changed, if so.
    fn locked(d: *const Doc) ?[]const u8 {
        if (d.binary) return "Binary files are read-only here";
        if (d.image != null) return "This is a picture";
        if (d.view != .text and d.view != .table) return "Show the text first; this view is read-only";
        return null;
    }

    fn replaceOne(a: *App) !void {
        const d = a.doc() orelse return;
        if (locked(d)) |why| return a.say(true, "{s}", .{why});
        const s = d.main();
        const n = a.find_in.buf.items.len;
        var tmp: [4096]u8 = undefined;
        if (n > 0 and s.hi() - s.lo() == n) {
            const got = d.buf.read(s.lo(), tmp[0..n]);
            const same = if (a.finder.nocase) std.ascii.eqlIgnoreCase(got, a.find_in.buf.items) else std.mem.eql(u8, got, a.find_in.buf.items);
            if (same) {
                d.select(s);
                try d.insert(.none, &.{a.replace_in.buf.items});
            }
        }
        try a.step(false);
    }

    fn replaceAll(a: *App) !void {
        const d = a.doc() orelse return;
        if (locked(d)) |why| return a.say(true, "{s}", .{why});
        if (!a.finder.fresh(d)) try a.research(false);
        // Finish the scan here: the result must cover the whole text.
        while (a.finder.scanning()) try a.finder.step(a.scan);
        const all = try a.finder.all(a.gpa);
        defer a.gpa.free(all);
        try d.replaceAll(all, a.finder.needle.items.len, a.replace_in.buf.items);
        if (a.finder.full) a.say(true, "Replaced the first {d} matches; there are more, so run it again", .{all.len}) else a.say(false, "Replaced {d} matches", .{all.len});
        try a.research(false);
    }

    // ---- picker ------------------------------------------------------------

    pub fn openPicker(a: *App, mode: PickMode) !void {
        if (mode == .goto and a.doc() == null) return;
        a.mode = mode;
        a.focus = .pick;
        a.before_goto = if (mode == .goto) .{ .sel = a.doc().?.main(), .top = a.doc().?.top } else null;
        a.item = 0;
        a.item_top = 0;
        a.hover = null;
        if (mode == .grep) a.pick_in.all = a.pick_in.buf.items.len > 0 else a.pick_in.buf.clearRetainingCapacity();
        a.pick_in.cur = a.pick_in.buf.items.len;
        if (mode == .files or mode == .grep) {
            // List again each time: files come and go.
            if (a.grep) |g| g.destroy();
            a.grep = null;
            if (a.walker) |w| w.destroy();
            a.walker = null;
            a.walker = try .start(a.gpa, a.io, a.root);
        }
        try a.query();
    }

    fn query(a: *App) !void {
        a.item = 0;
        a.item_top = 0;
        if (a.mode == .grep) {
            if (a.grep) |g| g.destroy();
            a.grep = null;
            if (a.pick_in.buf.items.len >= 2) a.grep = try .start(a.gpa, a.io, a.walker.?, a.pick_in.buf.items, a.finder.ignores(a.pick_in.buf.items));
        }
        if (a.mode == .projects) try a.findPlaces();
        if (a.mode == .goto) try a.peek();
        try a.filter();
    }

    /// Show the line while its number is typed.
    fn peek(a: *App) !void {
        const d = a.doc() orelse return;
        const q = a.pick_in.buf.items;
        const n = std.fmt.parseInt(usize, q[0 .. std.mem.findScalar(u8, q, ':') orelse q.len], 10) catch return a.unpeek();
        if (n > 0 and n <= d.buf.lineCount()) a.jump(d, n - 1, 0, 0);
    }
    fn unpeek(a: *App) void {
        const b = a.before_goto orelse return;
        const d = a.doc() orelse return;
        d.select(b.sel);
        d.top = @min(b.top, d.buf.lineCount() - 1);
        d.reveal = .no;
    }

    pub fn filter(a: *App) !void {
        a.items.clearRetainingCapacity();
        const q = a.pick_in.buf.items;
        switch (a.mode) {
            .goto => {},
            .grep => {
                a.seen = if (a.grep) |g| g.found.slice().len else 0;
                for (0..a.seen) |i| try a.items.append(a.gpa, .{ .index = i, .score = 0 });
                return;
            },
            .projects => for (a.places.items, 0..) |p, i| {
                const typed_path = q.len > 0 and (q[0] == '/' or q[0] == '~');
                // Later ones are only neighbours, so they come after equals.
                const s = if (typed_path) @as(i32, 0) else files.fuzzy(q, a.short(p)) orelse continue;
                try a.items.append(a.gpa, .{ .index = i, .score = s });
            },
            .branches => {
                var same = false;
                for (a.git.branches.items, 0..) |p, i| {
                    if (std.mem.eql(u8, p, q)) same = true;
                    if (files.fuzzy(q, p)) |s| try a.items.append(a.gpa, .{ .index = i, .score = s });
                }
                if (q.len > 0 and !same) try a.items.append(a.gpa, .{ .index = a.git.branches.items.len, .score = -1000 });
            },
            .places => for (a.intel.places.items, 0..) |p, i| {
                const s = files.fuzzy(q, a.print("{s} {s}", .{ p.text, p.path })) orelse continue;
                try a.items.append(a.gpa, .{ .index = i, .score = s });
            },
            .commands => for (commands, 0..) |c, i| if (files.fuzzy(q, c.title)) |s| try a.items.append(a.gpa, .{ .index = i, .score = s }),
            .files => {
                const list = a.walker.?.found.slice();
                a.seen = list.len;
                for (list, 0..) |p, i| {
                    if (q.len == 0 and i >= 500) break;
                    if (files.fuzzy(q, p)) |s| try a.items.append(a.gpa, .{ .index = i, .score = s });
                }
            },
        }
        if (q.len > 0) std.mem.sort(Item, a.items.items, {}, struct {
            fn less(_: void, x: Item, y: Item) bool {
                return if (x.score != y.score) x.score > y.score else x.index < y.index;
            }
        }.less);
        a.item = @min(a.item, a.items.items.len -| 1);
    }

    fn choose(a: *App) !void {
        const q = a.pick_in.buf.items;
        if (a.mode == .goto) {
            a.focus = .code;
            a.before_goto = null;
            var it = std.mem.splitScalar(u8, q, ':');
            const line = std.fmt.parseInt(usize, std.mem.trim(u8, it.next().?, " ,"), 10) catch return;
            const col = std.fmt.parseInt(usize, it.next() orelse "1", 10) catch 1;
            const d = a.doc() orelse return;
            a.jump(d, line -| 1, 0, 0);
            if (a.goto_line == null and col > 1) d.select(.at(d.posAt(@min(line -| 1, d.buf.lineCount() - 1), col - 1)));
            d.reveal = .center;
            return;
        }
        if (a.item >= a.items.items.len) return;
        const i = a.items.items[a.item].index;
        a.focus = .code;
        switch (a.mode) {
            .goto => {},
            .projects => try a.openProject(a.places.items[i]),
            .commands => try a.command(commands[i].cmd),
            .branches => if (i < a.git.branches.items.len) try changes.switchTo(a, a.git.branches.items[i], false) else try changes.switchTo(a, q, true),
            .places => try intel.visit(a, a.intel.places.items[i]),
            .files => {
                const p = try std.fs.path.join(a.gpa, &.{ a.root, a.walker.?.found.slice()[i] });
                defer a.gpa.free(p);
                try a.openPath(p);
            },
            .grep => {
                const m = a.grep.?.found.slice()[i];
                const p = try std.fs.path.join(a.gpa, &.{ a.root, m.path });
                defer a.gpa.free(p);
                try a.openPath(p);
                if (a.doc()) |d| a.jump(d, m.line, m.col, m.len);
            },
        }
    }

    // ---- clipboard ---------------------------------------------------------

    fn toClipboard(a: *App, s: []const u8) !void {
        const w = &a.t.out.writer;
        try w.writeAll("\x1b]52;c;");
        try w.printBase64(s);
        try w.writeAll("\x1b\\");
        try a.t.send();
    }
    pub fn setClip(a: *App, s: []const u8) !void {
        const own = try a.gpa.dupe(u8, s);
        a.gpa.free(a.clip);
        a.clip = own;
        a.clip_lines = false;
        try a.toClipboard(own);
    }

    fn copy(a: *App, cutting: bool) !void {
        const d = a.doc() orelse return;
        const cell_text = if (d.view == .table and d.main().empty()) table.current(a, d) else null;
        const c: @typeInfo(@typeInfo(@TypeOf(Doc.copy)).@"fn".return_type.?).error_union.payload = if (cell_text) |t| .{ .text = try a.gpa.dupe(u8, t), .lines = false } else d.copy(a.gpa) catch |e| return a.say(true, "Cannot copy: {s}", .{explain(e)});
        a.gpa.free(a.clip);
        a.clip = c.text;
        a.clip_lines = c.lines;
        if (c.text.len <= 8 << 20) try a.toClipboard(c.text) else a.say(false, "Copied {d} MB, for pasting inside editz only", .{c.text.len >> 20});
        if (cutting) if (cell_text != null) {
            _ = try table.press(a, d, key.delete, .{});
        } else if (c.lines) try d.deleteLines() else try d.insert(.none, &.{""});
    }

    fn paste(a: *App) !void {
        const argv: ?[]const []const u8 = if (a.env.get("SSH_CONNECTION") != null)
            null
        else if (a.env.get("WAYLAND_DISPLAY") != null)
            &.{ "wl-paste", "--no-newline", "--type", "text" }
        else if (a.env.get("DISPLAY") != null)
            &.{ "xclip", "-selection", "clipboard", "-o" }
        else
            null;
        if (argv) |v| if (std.process.run(a.gpa, a.io, .{
            .argv = v,
            .stdout_limit = .limited(256 << 20),
            .timeout = .{ .duration = .{ .raw = .fromMilliseconds(1500), .clock = .awake } },
        })) |r| {
            defer a.gpa.free(r.stdout);
            defer a.gpa.free(r.stderr);
            if (r.term == .exited and r.term.exited == 0 and r.stdout.len > 0) return a.pasteText(r.stdout);
        } else |_| {}; // no such tool, or it hangs: use our own copy
        try a.pasteText(a.clip);
    }

    fn pasteText(a: *App, raw: []const u8) !void {
        if (raw.len == 0) return;
        switch (a.focus) {
            .find => {
                try a.find_in.insert(a.gpa, raw);
                return a.research(true);
            },
            .replace => return a.replace_in.insert(a.gpa, raw),
            .name => return a.name_in.insert(a.gpa, raw),
            .pick => {
                try a.pick_in.insert(a.gpa, raw);
                return a.query();
            },
            .prompt => return a.prompt_in.insert(a.gpa, raw),
            .settings => return panel.typed(a, raw),
            .tree, .git => return,
            .message => return a.changes.message.insert(a.gpa, raw),
            .code => {},
        }
        const d = a.doc() orelse return;
        if (d.view == .table) return table.pasted(a, d, raw);
        if (d.view == .notebook) return a.say(false, "Press Enter to edit the cell", .{});
        if (d.view != .text) return a.say(false, "Press Escape to edit", .{});
        // Terminals send line breaks as \r; match the file's own.
        var s: std.ArrayList(u8) = .empty;
        defer s.deinit(a.gpa);
        try s.ensureTotalCapacity(a.gpa, raw.len);
        for (raw, 0..) |c, i| {
            if (c == '\n' and i > 0 and raw[i - 1] == '\r') continue;
            if (c == '\r' or c == '\n') {
                try s.appendSlice(a.gpa, if (d.crlf) "\r\n" else "\n");
            } else try s.append(a.gpa, c);
        }
        const n = d.sels.items.len;
        if (n > 1 and std.mem.countScalar(u8, s.items, '\n') + 1 == n) {
            const parts = try a.gpa.alloc([]const u8, n);
            defer a.gpa.free(parts);
            var it = std.mem.splitSequence(u8, s.items, if (d.crlf) "\r\n" else "\n");
            for (parts) |*p| p.* = it.next().?;
            return d.insert(.none, parts);
        }
        if (n == 1 and d.main().empty() and a.clip_lines and std.mem.eql(u8, raw, a.clip)) {
            // A copied line goes above the current one.
            const p = d.main().head;
            const at = d.buf.lineStart(d.buf.lineOf(p));
            d.select(.at(at));
            try d.insert(.none, &.{s.items});
            d.select(.at(p + s.items.len));
            return;
        }
        try d.insert(.none, &.{s.items});
    }

    // ---- commands ----------------------------------------------------------

    pub fn command(a: *App, c: Cmd) anyerror!void {
        // Keys pressed in the sidebar must not change a file beside it.
        switch (c) {
            .undo, .redo, .cut, .copy, .paste, .select_all, .select_line, .add_next, .add_all, .cursor_up, .cursor_down, .line_up, .line_down, .duplicate, .duplicate_up, .delete_line, .line_below, .line_above, .bracket, .grow, .shrink, .comment, .indent, .outdent, .undo_change, .rename_symbol, .format, .suggest, .signature, .actions => {
                if (a.focus == .tree or a.focus == .git) return a.say(false, "Click in the file first, or press Escape", .{});
                if (a.focus == .message and c != .paste) return;
            },
            else => {},
        }
        switch (c) {
            .save, .save_as, .save_all, .close, .quit, .undo, .redo, .as_text, .changes => notebook.syncAll(a),
            else => {},
        }
        if (try changes.command(a, c)) return;
        if (try notebook.command(a, c)) return;
        switch (c) {
            .open => return a.openPicker(.files),
            .commands => return a.openPicker(.commands),
            .grep => return a.openPicker(.grep),
            .goto => return a.openPicker(.goto),
            .projects => return a.openPicker(.projects),
            .settings => return panel.open(a, a.panel.page),
            .preview => return pages.toggle(a),
            .themes => return panel.open(a, .appearance),
            .settings_file => {
                const p = a.store.path orelse return a.say(true, "There is no home folder to keep settings in", .{});
                if (a.store.stamp == null) a.saveSettings();
                return a.openPath(p);
            },
            .reopen => {
                const p = a.closed.pop() orelse return a.say(false, "No closed tab", .{});
                defer a.gpa.free(p);
                return a.openPath(p);
            },
            .new => {
                // In the sidebar it gets a name and a place at once.
                if (a.focus == .tree and a.side == .files) {
                    try menu.atRow(a);
                    return menu.begin(a, .new_file);
                }
                try a.docs.append(a.gpa, try .create(a.gpa, a.io));
                return a.show(a.docs.items.len - 1);
            },
            .sidebar => {
                a.set.side_open = !a.set.side_open;
                if (a.focus == .tree) a.focus = .code;
                return;
            },
            .side_flip => {
                a.set.side_right = !a.set.side_right;
                a.set.side_open = true;
                return;
            },
            .focus_tree => {
                a.side = .files;
                a.focus = if (a.focus == .tree) .code else .tree;
                if (a.focus == .tree) a.set.side_open = true;
                return;
            },
            .minimap => {
                a.set.minimap = !a.set.minimap;
                return;
            },
            .new_here, .folder_here => {
                a.set.side_open = true;
                a.side = .files;
                try menu.atRow(a);
                return menu.begin(a, if (c == .new_here) .new_file else .new_folder);
            },
            .fold_all => {
                for (a.tree.rows) |row| if (row.dir and row.open) try a.tree.setOpen(row.path, false);
                _ = try a.refreshTree();
                return;
            },
            .save_all => {
                for (a.docs.items) |d| if (d.dirty() and d.path != null and d.job == null) {
                    if (!try a.save(d, false)) return;
                };
                return;
            },
            .quit => {
                if (a.then_root) |x| a.gpa.free(x);
                a.then_root = null;
                for (a.docs.items) |d| if (d.dirty()) return a.ask(.quit);
                for (a.docs.items) |d| if (d.job != null) {
                    a.then = .quit;
                    return;
                };
                a.quit = true;
                return;
            },
            .servers => return intel.click(a, .servers),
            .server_log => return intel.anyLog(a),
            .restart_servers => return intel.restartAll(a),
            .problems => return intel.problems(a),
            .go_back => return intel.back(a),
            .bigger => return a.zoom(1),
            .smaller => return a.zoom(-1),
            .normal_size => return a.zoom(0),
            .hints => {
                a.set.inlay_hints = !a.set.inlay_hints;
                return;
            },
            else => {},
        }
        const whole = a.file() orelse return;
        switch (c) {
            .as_text => {
                if (whole.view == .text) whole.view = whole.home() else whole.view = .text;
                if (whole.view == .text) whole.reveal = .center;
                return;
            },
            .save => {
                if (try intel.formatFirst(a, whole)) return;
                _ = try a.save(whole, false);
                return;
            },
            .save_as => {
                a.ask(.save_as);
                return a.prompt_in.set(a.gpa, if (whole.path) |p| files.relative(a.root, p) orelse p else "");
            },
            .close => {
                if (whole.dirty()) return a.ask(.close);
                if (whole.job != null) return a.say(true, "Still saving {s}", .{whole.name()});
                return a.closeDoc(whole);
            },
            .next_tab => return a.show((a.active + 1) % a.docs.items.len),
            .prev_tab => return a.show((a.active + a.docs.items.len - 1) % a.docs.items.len),
            else => {},
        }
        const d = a.doc() orelse return;
        if (d.image != null) return;
        switch (c) {
            .find, .replace, .find_next, .find_prev => if (d.view == .notebook) return a.say(false, "Press Enter first: finding works inside one cell", .{}),
            else => {},
        }
        switch (c) {
            .find => return a.openFind(false),
            .definition => return intel.ask(a, .definition, d.main().head),
            .suggest => return intel.suggest(a),
            .signature => return intel.ask(a, .signature, d.main().head),
            .actions => return intel.offers(a),
            .references => return intel.ask(a, .references, d.main().head),
            .documentation => return intel.atCursor(a),
            .next_problem => return intel.nextProblem(a),
            .prev_problem => return intel.prevProblem(a),
            .format => return intel.ask(a, .format, 0),
            .rename_symbol => {
                if (!intel.canRename(a)) return a.say(false, "No language server can rename in this file", .{});
                const w = d.wordAt(d.main().head);
                var tmp: [200]u8 = undefined;
                a.ask(.rename);
                try a.prompt_in.set(a.gpa, d.buf.read(w.lo(), tmp[0..@min(w.hi() - w.lo(), tmp.len)]));
                a.prompt_in.all = true;
                return;
            },
            .replace => return a.openFind(true),
            .find_next => return a.step(false),
            .find_prev => return a.step(true),
            .copy => return a.copy(false),
            .select_all => {
                d.select(.{ .anchor = 0, .head = d.buf.len() });
                d.reveal = .no;
                return;
            },
            .select_line => {
                const s = d.main();
                const lo = d.buf.lineStart(d.buf.lineOf(s.lo()));
                const l = d.buf.lineOf(s.hi());
                return d.select(.{ .anchor = lo, .head = if (l + 1 < d.buf.lineCount()) d.buf.lineStart(l + 1) else d.buf.len() });
            },
            .add_next, .add_all => {
                if (!try d.addNext(c == .add_all)) a.say(false, "No more occurrences", .{});
                return;
            },
            .bracket => return d.toBracket(),
            .grow => return d.grow(),
            .shrink => return d.shrink(),
            .cursor_up => return d.addAbove(false),
            .cursor_down => return d.addAbove(true),
            else => {},
        }
        if (d.binary) return a.say(true, "Binary files are read-only here", .{});
        if (d.view == .table) switch (c) {
            .undo, .redo => d.table.editing = false,
            .cut, .paste => {},
            else => return a.say(false, "Not in a table; alt+v shows the text", .{}),
        } else if (d.view == .notebook) {
            if (c != .undo and c != .redo) return a.say(false, "Press Enter to edit the cell", .{});
        } else if (d.view != .text and c != .undo and c != .redo) return a.say(false, "Press Escape to edit", .{});
        const r = switch (c) {
            .undo => if (d.undo()) |did| {
                if (!did) a.say(false, "Nothing to undo", .{});
            } else |e| e,
            .redo => if (d.redo()) |did| {
                if (!did) a.say(false, "Nothing to redo", .{});
            } else |e| e,
            .cut => a.copy(true),
            .paste => a.paste(),
            .line_up => d.moveLines(false),
            .line_down => d.moveLines(true),
            .duplicate => d.duplicate(false),
            .duplicate_up => d.duplicate(true),
            .line_below => d.openLine(false),
            .line_above => d.openLine(true),
            .delete_line => d.deleteLines(),
            .comment => d.toggleComment(),
            .indent => d.tab(false),
            .outdent => d.tab(true),
            else => {},
        };
        r catch |e| a.say(true, "Not done: {s}", .{explain(e)});
    }

    // ---- events ------------------------------------------------------------

    /// True when the screen may differ.
    fn event(a: *App, e: term.Event) !bool {
        switch (e) {
            .text => |s| try a.typed(s),
            .paste => |s| {
                if (a.focus == .code) if (a.doc()) |d| if (d.binary or d.image != null) return false;
                try a.pasteText(s);
            },
            .key => |k| try a.press(k.code, k.mods),
            .mouse => |m| return a.mouseEvent(m),
            .focus => |on| {
                a.changes.focused = on;
                a.git.stale = true;
                if (on) return a.checkDisk();
                if (a.set.autosave == .off or a.focus == .prompt) return false;
                for (a.docs.items) |d| if (canAutosave(d)) try a.autosave(d);
            },
            .cell_size => |s| {
                if (!a.t.graphics) return false;
                a.t.setCell(s.w, s.h);
                a.force = true;
            },
            else => return false,
        }
        return true;
    }

    fn typed(a: *App, s: []const u8) !void {
        menu.close(a);
        switch (a.focus) {
            .find => {
                try a.find_in.insert(a.gpa, s);
                try a.research(true);
            },
            .replace => try a.replace_in.insert(a.gpa, s),
            .name => try a.name_in.insert(a.gpa, s),
            .pick => {
                try a.pick_in.insert(a.gpa, s);
                try a.query();
            },
            .settings => try panel.typed(a, s),
            .prompt => if (a.hasField()) try a.prompt_in.insert(a.gpa, s) else try a.answer(std.ascii.toLower(s[0])),
            .git, .message => try changes.typed(a, s),
            .tree => {
                // Jump to the next name that starts with the letter.
                const n = a.tree.rows.len;
                for (1..n + 1) |i| {
                    const k = (@min(a.row, n - 1) + i) % n;
                    if (std.ascii.toLower(a.tree.rows[k].name[0]) == std.ascii.toLower(s[0])) {
                        a.row = k;
                        a.saw_row = false;
                        break;
                    }
                }
            },
            .code => {
                if (try intel.menuTyped(a, s)) return;
                const d = a.doc() orelse return;
                if (d.image != null) return;
                if (d.binary and d.view != .preview) return a.say(true, "Binary files are read-only here", .{});
                if (d.view == .table) return table.typed(a, d, s);
                if (d.view == .notebook) return notebook.typed(a, d, s);
                if (d.view == .preview) return pages.typed(a, d, s);
                if (d.view != .text) return a.say(false, "Press Escape to edit", .{});
                // Fast typing arrives several characters at a time, but pairs
                // and indentation look at each one.
                var i: usize = 0;
                while (i < s.len) {
                    const n = @min(std.unicode.utf8ByteSequenceLength(s[i]) catch 1, s.len - i);
                    try d.typed(s[i .. i + n]);
                    i += n;
                }
                try intel.typed(a, s);
            },
        }
    }

    fn hasField(a: *const App) bool {
        return switch (a.prompt) {
            .save_as, .rename, .new_file, .new_folder, .move => true,
            else => false,
        };
    }
    /// Enter in a prompt with a text field.
    fn entered(a: *App) !void {
        if (a.prompt == .save_as) return a.saveAs();
        if (a.prompt != .rename) {
            _ = try menu.finish(a, a.prompt, a.prompt_in.buf.items);
            return;
        }
        const name = std.mem.trim(u8, a.prompt_in.buf.items, " ");
        a.focus = .code;
        if (name.len > 0) try intel.rename(a, name);
    }

    fn answer(a: *App, c: u8) !void {
        if (a.prompt == .trash) {
            if (c == 'd') try menu.trashNow(a);
            return;
        }
        if (a.prompt == .discard) {
            if (c == 'd') try changes.discardNow(a);
            return;
        }
        const d = a.asked() orelse {
            if (a.prompt != .quit) a.focus = .code;
            return;
        };
        switch (a.prompt) {
            .save_as, .rename, .new_file, .new_folder, .move, .trash => return,
            .replace => if (c == 'o') {
                a.focus = .code;
                try a.saveTo(d, a.prompt_path);
            },
            .discard => if (c == 'd') try changes.discardNow(a),
            .overwrite => if (c == 'o') {
                a.focus = .code;
                _ = try a.save(d, true);
            } else if (c == 'r') {
                a.focus = .code;
                // Pretend to be clean so the disk version is taken; undo has ours.
                d.saved_id = d.id;
                d.stamp = null;
                d.conflict = false;
                _ = try d.checkDisk();
            },
            .close => if (c == 'd') {
                a.focus = .code;
                a.closeDoc(d);
            } else if (c == 's') {
                a.focus = .code;
                a.then = .close;
                a.then_doc = d;
                if (!try a.save(d, false)) a.then = if (a.focus == .prompt) .close else .nothing;
            },
            .quit => if (c == 'd') {
                try a.leave();
            } else if (c == 's') {
                a.focus = .code;
                a.then = .nothing; // leave only once every save has started
                for (a.docs.items, 0..) |x, i| if (x.dirty() and x.job == null) {
                    a.active = i;
                    if (!try a.save(x, false)) return;
                };
                a.then = .quit;
                try a.finishSaves();
            },
        }
    }

    fn press(a: *App, code: u21, mods: term.Mods) !void {
        if (a.menu.isOpen()) return menu.press(a, code);
        if (a.focus == .settings) return panel.press(a, code, mods);
        if (a.focus == .name) switch (code) {
            key.escape => return a.unname(),
            key.enter => {
                const n = a.naming orelse return a.unname();
                if (try menu.finish(a, n.kind, a.name_in.buf.items)) a.naming = null;
                return;
            },
            else => {
                if (code == 'v' and mods.ctrl) return a.paste();
                _ = a.name_in.press(code, mods);
                return;
            },
        };
        if (a.focus == .code) {
            if (try intel.press(a, code, mods)) return;
            a.intel.closeCard(a.gpa);
        }
        defer if (a.focus == .code) intel.moved(a);
        if (a.focus == .git or a.focus == .message) {
            if (try changes.press(a, code, mods)) return;
            if (a.focus == .message and code == 'v' and mods.ctrl) return a.paste();
        }
        if (a.focus == .code) if (a.doc()) |d| if (d.view == .changes and changes.pressView(a, d, code, mods)) return;
        if (a.focus == .code) if (a.file()) |d| if (d.view == .preview and pages.press(a, d, code, mods)) return;
        if (a.focus == .code) if (a.file()) |d| {
            if (d.view == .notebook and try notebook.press(a, d, code, mods)) return;
            if (d.view == .table and try table.press(a, d, code, mods)) return;
        };
        if (code == key.escape and mods.none()) return a.escape();
        if (a.focus == .prompt) {
            if (!a.hasField()) return;
            if (code == key.enter) return a.entered();
            _ = a.prompt_in.press(code, mods);
            return;
        }
        const input: ?*Input = switch (a.focus) {
            .find => &a.find_in,
            .replace => &a.replace_in,
            .pick => &a.pick_in,
            else => null,
        };
        if (input) |in| {
            const ours = code == key.left or code == key.right or code == key.home or code == key.end or code == key.backspace;
            if ((ours and !(mods.alt and code != key.backspace)) or (code == 'a' and mods.ctrl)) {
                if (in.press(code, mods)) {
                    if (a.focus == .find) try a.research(true);
                    if (a.focus == .pick) try a.query();
                }
                return;
            }
            if (code == 'v' and mods.ctrl) return a.paste();
        }
        switch (a.focus) {
            .pick => {
                const n = a.items.items.len;
                const page: usize = 10;
                switch (code) {
                    key.enter => return a.choose(),
                    key.up => if (n > 0) {
                        a.item = (a.item + n - 1) % n;
                    },
                    key.down => if (n > 0) {
                        a.item = (a.item + 1) % n;
                    },
                    // Go into the folder, to look for one inside it.
                    key.tab => if (a.mode == .projects and a.item < n) {
                        try a.pick_in.set(a.gpa, a.print("{s}/", .{a.short(a.places.items[a.items.items[a.item].index])}));
                        a.pick_in.all = false;
                        return a.query();
                    },
                    key.page_up => a.item -|= page,
                    key.page_down => a.item = @min(a.item + page, n -| 1),
                    else => if (a.lookup(code, mods)) |c| {
                        a.unpeek();
                        a.focus = .code;
                        try a.command(c);
                    },
                }
                return;
            },
            .find, .replace => switch (code) {
                key.enter => return if (a.focus == .replace) (if (mods.ctrl or mods.alt) a.replaceAll() else a.replaceOne()) else a.step(mods.shift),
                key.down => return a.step(false),
                key.up => return a.step(true),
                key.tab => {
                    a.replacing = true;
                    a.focus = if (a.focus == .find) .replace else .find;
                    return;
                },
                else => {},
            },
            .tree => if (mods.none()) switch (code) {
                key.up => a.row -|= 1,
                key.down => a.row = if (a.row < a.tree.rows.len) @min(a.row + 1, a.tree.rows.len - 1) else 0,
                key.home => a.row = 0,
                key.end => a.row = a.tree.rows.len -| 1,
                key.page_up => a.row -|= 20,
                key.page_down => a.row = @min(a.row + 20, a.tree.rows.len -| 1),
                key.left, key.right, key.enter => if (a.row < a.tree.rows.len) {
                    const r = a.tree.rows[a.row];
                    if (code == key.left and (!r.dir or !r.open)) {
                        while (a.row > 0 and a.tree.rows[a.row].depth >= r.depth and r.depth > 0) a.row -= 1;
                    } else if (code == key.right and r.dir and r.open) {
                        a.row = @min(a.row + 1, a.tree.rows.len - 1);
                    } else if (code == key.enter or r.dir) try a.activate(a.row);
                },
                key.tab => a.focus = .code,
                key.f1 + 1, key.delete => {
                    try menu.atRow(a);
                    return menu.begin(a, if (code == key.delete) .trash else .move);
                },
                else => {},
            },
            else => {},
        }
        if (a.focus == .tree) a.saw_row = false;
        if (a.lookup(code, mods)) |c| return a.command(c);
        if (a.focus != .code) return;
        const d = a.doc() orelse return;
        if (d.image != null or d.view != .text) return;
        const page: usize = @intCast(@max(a.code.h - 2, 1));
        const motion: ?doc_mod.Motion = switch (code) {
            key.left => if (mods.ctrl) .word_left else .left,
            key.right => if (mods.ctrl) .word_right else .right,
            key.up => .up,
            key.down => .down,
            key.home => if (mods.ctrl) .start else .home,
            key.end => if (mods.ctrl) .finish else .end,
            key.page_up => .page_up,
            key.page_down => .page_down,
            else => null,
        };
        if (motion) |m| {
            if (mods.alt) return;
            if (m == .page_up) d.top -|= page;
            if (m == .page_down) d.top = @min(d.top + page, d.buf.lineCount() - 1);
            d.move(m, mods.shift, page);
            if (m == .finish and d.buf.indexing()) a.jump(d, std.math.maxInt(usize), 0, 0);
            return;
        }
        const edits = code == key.enter or code == key.tab or code == key.backspace or code == key.delete;
        if (!edits) return;
        if (d.binary) return a.say(true, "Binary files are read-only here", .{});
        const word = mods.ctrl or mods.alt;
        const r = switch (code) {
            key.enter => d.newline(),
            key.tab => d.tab(mods.shift),
            key.backspace => d.erase(if (word) .word_left else .left),
            else => d.erase(if (word) .word_right else .right),
        };
        r catch |e| a.say(true, "Not done: {s}", .{explain(e)});
    }

    pub fn lookup(a: *const App, code: u21, mods: term.Mods) ?Cmd {
        for (commands) |c| for (a.keysOf(c.cmd)) |b| if (b.code == code and b.mods == mods) return c.cmd;
        return null;
    }

    fn unname(a: *App) void {
        a.naming = null;
        if (a.focus == .name) a.focus = .tree;
    }

    fn escape(a: *App) void {
        switch (a.focus) {
            .name => a.unname(),
            .prompt => {
                a.then = .nothing;
                a.focus = .code;
            },
            .pick => {
                if (a.mode == .goto) a.unpeek();
                a.focus = .code;
            },
            .tree, .git, .message => a.focus = .code,
            .settings => {},
            .find, .replace => {
                a.find_open = false;
                a.focus = .code;
            },
            .code => if (a.doc()) |d| {
                if (d.sels.items.len > 1) d.select(d.main()) else if (a.find_open) a.find_open = false else if (!d.main().empty()) d.select(.at(d.main().head));
            },
        }
    }

    fn saveAs(a: *App) !void {
        const d = a.asked() orelse return a.escape();
        const typed_path = std.mem.trim(u8, a.prompt_in.buf.items, " ");
        if (typed_path.len == 0) return;
        const p = if (std.mem.startsWith(u8, typed_path, "~/"))
            try std.fs.path.join(a.gpa, &.{ a.env.get("HOME") orelse "/", typed_path[2..] })
        else
            try std.fs.path.resolve(a.gpa, &.{ a.root, typed_path });
        defer a.gpa.free(p);
        const same = if (d.path) |old| std.mem.eql(u8, old, p) else false;
        for (a.docs.items) |x| if (x != d) if (x.path) |q| if (std.mem.eql(u8, p, q)) return a.say(true, "That file is open in another tab", .{});
        const taken = if (Io.Dir.cwd().statFile(a.io, p, .{})) |st| blk: {
            if (st.kind == .directory) return a.say(true, "That is a folder", .{});
            break :blk true;
        } else |_| false;
        a.focus = .code;
        if (same) {
            if (!try a.save(d, true)) a.then = .nothing;
            return;
        }
        if (!taken) return a.saveTo(d, p);
        const own = try a.gpa.dupe(u8, p);
        a.gpa.free(a.prompt_path);
        a.prompt_path = own;
        a.askAbout(d, .replace);
    }

    /// Give the document this path and save it there.
    fn saveTo(a: *App, d: *Doc, path: []const u8) !void {
        if (d.job != null) return a.say(true, "Still saving; try again", .{});
        intel.forget(a, d);
        a.git.forget(d);
        try d.setPath(path);
        d.saved_id = std.math.maxInt(u64); // not on disk under this name yet
        d.conflict = false;
        if (d.view != .changes) d.view = d.home();
        if (!try a.save(d, true)) a.then = .nothing;
    }

    pub fn activate(a: *App, i: usize) !void {
        const r = a.tree.rows[i];
        a.row = i;
        if (r.dir) {
            try a.tree.setOpen(r.path, !r.open);
            _ = try a.refreshTree();
        } else {
            const p = try a.gpa.dupe(u8, r.path);
            defer a.gpa.free(p);
            const top = a.row_top;
            try a.openPath(p);
            a.row_top = top;
            a.saw_row = true;
        }
    }

    // ---- mouse -------------------------------------------------------------

    fn cellAt(a: *const App) [2]i32 {
        return .{ @intFromFloat(@floor(a.mouse.x / a.t.cw)), @intFromFloat(@floor(a.mouse.y / a.t.ch)) };
    }

    fn hitAt(a: *const App) ?Act {
        if (a.g.hitAt(a.mouse.x, a.mouse.y)) |act| return act;
        var i = a.hits.items.len;
        while (i > 0) {
            i -= 1;
            if (a.hits.items[i].r.contains(a.mouse.x, a.mouse.y)) return a.hits.items[i].act;
        }
        return null;
    }

    /// Make the mouse pointer fit what is under it.
    fn pointer(a: *App) !void {
        if (!a.moused) return;
        try a.t.setPointer(switch (a.drag) {
            .edge => "ew-resize",
            .side => "grabbing",
            .select, .words, .lines => "text",
            .none => if (a.hitAt()) |act| switch (act) {
                .code => blk: {
                    const d = a.doc() orelse break :blk "default";
                    if (d.image != null) break :blk "default";
                    const from = a.text.x + @as(f32, @floatFromInt(a.code.x + a.gutter)) * a.text.cw;
                    break :blk if (d.view == .text and a.mouse.x < from) "default" else "text";
                },
                .find_field, .replace_field, .name_field => "text",
                .side_edge => "ew-resize",
                .cmd, .side, .tab_close, .choice, .replace_one, .replace_all, .close_find => "pointer",
                .git => |x| switch (x) {
                    .message => "text",
                    .commit, .branch, .sync, .check => "pointer",
                    else => "default",
                },
                .panel => |x| panel.pointer(x),
                .note => |x| notebook.pointer(a, x),
                .page => |x| if (x == .link) "pointer" else "default",
                .intel => |x| if (x == .card or x == .nothing) "default" else "pointer",
                .table, .tab, .row, .side_head, .block, .map, .bar, .item, .menu => "default",
            } else "default",
            else => "default",
        });
    }

    pub fn textAt(a: *const App, d: *Doc) usize {
        const y = @as(i32, @intFromFloat(@floor((a.mouse.y - a.text.y) / a.text.ch))) - a.code.y;
        const line = @min(d.top + @as(usize, @intCast(std.math.clamp(y, 0, a.code.h - 1))), d.buf.lineCount() - 1);
        // Round to the nearest gap between characters.
        const nudge: f32 = if (a.t.pixel_mouse) 0.4 else 0;
        const x = @floor((a.mouse.x - a.text.x) / a.text.cw + nudge) - @as(f32, @floatFromInt(a.code.x + a.gutter));
        var want = d.left + @as(usize, @intFromFloat(@max(x, 0)));
        // Take out the hints in front of it.
        if (d.hints.items.len > 0) {
            const end = d.lineEnd(line);
            var before: usize = 0;
            for (d.hintsFrom(d.buf.lineStart(line))) |h| {
                if (h.pos > end) break;
                const col = d.colOf(h.pos) + before;
                if (want <= col) break;
                if (want < col + h.width) return h.pos;
                before += h.width;
            }
            want -= before;
        }
        return d.posAt(line, want);
    }

    fn mouseEvent(a: *App, m: term.Mouse) !bool {
        const scale: f32 = if (a.t.pixel_mouse) 1 else 0;
        a.mouse = if (scale == 1) .{ .x = m.x, .y = m.y } else .{ .x = (m.x + 0.5) * a.t.cw, .y = (m.y + 0.5) * a.t.ch };
        const c = a.cellAt();
        const act = a.hitAt();
        a.moused = true;
        switch (m.kind) {
            .move => {
                if (a.drag != .none) {
                    try a.dragging();
                    return true;
                }
                const same = std.meta.eql(act, a.hover);
                a.hover = act;
                try a.pointer();
                return intel.mouseMoved(a) or !same;
            },
            .release => {
                const was = a.drag;
                a.drag = .none;
                try a.pointer();
                return was != .none;
            },
            .wheel_up, .wheel_down, .wheel_left, .wheel_right => return a.wheel(m, act),
            .press => {},
        }
        const now = a.t.now();
        const again = now - a.click.at < 400 and a.click.x == c[0] and a.click.y == c[1];
        a.click = .{ .at = now, .x = c[0], .y = c[1], .n = if (again) a.click.n % 3 + 1 else 1 };
        if (a.menu.isOpen()) {
            if (act != null and act.? == .menu) return if (menu.click(a, act.?.menu)) true else |e| e;
            menu.close(a);
            if (m.button != .right) return true;
        }
        if (act == null or act.? != .intel) {
            // A click elsewhere puts these away, and still does its work.
            const was = a.intel.menu;
            a.intel.menu = false;
            a.intel.closeComp(a.gpa);
            a.intel.closeCard(a.gpa);
            if (was) return true;
        } else return if (intel.click(a, act.?.intel)) true else |e| e;
        if (a.focus == .settings) {
            if (act) |x| if (x == .bar and (x.bar.of == .settings or x.bar.of == .choices)) {
                a.holdBar(x.bar);
                return true;
            };
            if (act) |x| if (x == .panel) return if (panel.click(a, x.panel)) true else |e| e;
            if (act == null or act.? != .block) try panel.close(a);
            return true;
        }
        const on = act orelse {
            if (a.focus == .pick) a.focus = .code;
            return true;
        };
        if (a.focus == .prompt and on != .choice and on != .block) return false;
        if (a.focus == .pick and on != .item and on != .block) {
            a.focus = .code;
            return true;
        }
        if (a.focus == .name and on != .name_field) a.unname();
        if (m.button == .right and a.focus != .prompt and try menu.open(a, on)) return true;
        switch (on) {
            .block, .panel, .intel, .menu => {},
            .git => |x| try changes.click(a, x, m.button == .right),
            .table => |x| try table.click(a, x, a.click.n),
            .note => |x| try notebook.click(a, x, a.click.n),
            .page => |x| try pages.click(a, x),
            .choice => |ch| if (ch == 27) a.escape() else if (ch == '\r') try a.entered() else try a.answer(ch),
            .tab => |i| if (m.button == .middle) {
                try a.show(i);
                try a.command(.close);
            } else try a.show(i),
            .tab_close => |i| {
                try a.show(i);
                try a.command(.close);
            },
            .row => |i| {
                a.focus = .tree;
                try a.activate(i);
                // One click only shows a file; two go into it.
                if (a.click.n == 1) a.focus = .tree;
            },
            .side_head => {
                // The empty part stands for the project's own folder.
                if (a.side == .files) {
                    a.focus = .tree;
                    a.row = a.tree.rows.len;
                }
                a.drag = .side;
            },
            .name_field => {},
            .side => |x| {
                const on_top = a.set.side_open and a.side == x;
                a.set.side_open = !on_top;
                if (on_top) {
                    if (a.focus != .settings) a.focus = .code;
                } else if (x == .files) {
                    a.side = .files;
                    a.focus = .tree;
                } else try changes.click(a, .git, false);
            },
            .side_edge => a.drag = .edge,
            .item => |i| {
                a.item = i;
                try a.choose();
            },
            .find_field => a.focus = .find,
            .replace_field => a.focus = .replace,
            .cmd => |k| try a.command(k),
            .replace_one => try a.replaceOne(),
            .replace_all => try a.replaceAll(),
            .close_find => {
                a.find_open = false;
                a.focus = .code;
            },
            .map => {
                a.drag = .map;
                try a.dragging();
            },
            .bar => |id| a.holdBar(id),
            .code => {
                const d = a.doc() orelse return true;
                a.focus = .code;
                if (d.image != null or d.view != .text) return true;
                const p = a.textAt(d);
                if (m.button == .right) return true;
                if (m.button == .middle) return true;
                if (m.mods.ctrl) {
                    d.select(.at(p));
                    d.reveal = .no;
                    return if (intel.ask(a, .definition, p)) true else |e| e;
                }
                if (m.mods.alt) {
                    try d.add(.at(p));
                    return true;
                }
                if (m.mods.shift) {
                    a.drag_from = .at(d.main().anchor);
                    d.select(.{ .anchor = d.main().anchor, .head = p });
                    a.drag = .select;
                    return true;
                }
                const in_gutter = a.mouse.x < a.text.x + @as(f32, @floatFromInt(a.code.x + a.gutter)) * a.text.cw;
                a.drag = if (in_gutter or a.click.n == 3) .lines else if (a.click.n == 2) .words else .select;
                a.drag_from = if (a.drag == .words) d.wordAt(p) else .at(p);
                a.dragTo(d);
            },
        }
        return true;
    }

    fn dragTo(a: *App, d: *Doc) void {
        const p = a.textAt(d);
        const f = a.drag_from;
        var s: Sel = switch (a.drag) {
            .words => .{ .anchor = @min(f.lo(), d.wordAt(p).lo()), .head = @max(f.hi(), d.wordAt(p).hi()) },
            .lines => blk: {
                const l0 = d.buf.lineOf(@min(f.lo(), p));
                const l1 = d.buf.lineOf(@max(f.hi(), p));
                break :blk .{ .anchor = d.buf.lineStart(l0), .head = if (l1 + 1 < d.buf.lineCount()) d.buf.lineStart(l1 + 1) else d.buf.len() };
            },
            else => .{ .anchor = f.anchor, .head = p },
        };
        if (a.drag != .select and p < f.lo()) std.mem.swap(usize, &s.anchor, &s.head);
        d.select(s);
        d.reveal = .no;
    }

    fn dragging(a: *App) !void {
        const w: f32 = @floatFromInt(a.t.cols);
        const x = a.mouse.x / a.t.cw;
        switch (a.drag) {
            .none => {},
            .slider => try panel.slide(a),
            .bar => a.pullBar(),
            .side => a.set.side_right = x > w / 2,
            .edge => {
                const n: i32 = @intFromFloat(@round(if (a.set.side_right) w - x else x));
                a.set.side_width = std.math.clamp(n, 14, @max(@as(i32, @intCast(a.t.cols)) - 30, 14));
            },
            else => {
                const d = a.doc() orelse return;
                switch (a.drag) {
                    .map => {
                        const r = a.map orelse return;
                        const lines = d.buf.lineCount();
                        const shown = r.h / a.map_pitch;
                        const half = @as(f32, @floatFromInt(a.code.h)) / 2;
                        if (@as(f32, @floatFromInt(lines)) <= shown) {
                            d.top = @intFromFloat(std.math.clamp((a.mouse.y - r.y) / a.map_pitch - half, 0, @as(f32, @floatFromInt(lines - 1))));
                        } else a.scrollTo(d, (a.mouse.y - r.y - half * a.map_pitch) / @max(r.h - 2 * half * a.map_pitch, 1));
                    },
                    else => a.dragTo(d),
                }
            },
        }
    }

    // ---- scrollbars --------------------------------------------------------

    /// Draw a scrollbar in `track` and let it be dragged. It stands for
    /// `value` of `max`, and `share` of everything can be seen.
    pub fn addBar(a: *App, id: BarId, track: Rect, across: bool, value: usize, max: usize, share: f32) void {
        const always = id.of == .tree or id.of == .git;
        if (max == 0 or (!a.set.scrollbar and !always)) return;
        const k = a.u();
        const top: f32 = @floatFromInt(max);
        const at = @min(@as(f32, @floatFromInt(value)) / top, 1);
        const long = if (across) track.w else track.h;
        const size = std.math.clamp(long * share, @min(a.text.ch, long), long);
        const thick = if (a.t.graphics) @max(2.5 * k, 3) else if (across) track.h else track.w;
        const thumb: Rect = if (across)
            .{ .x = track.x + (track.w - size) * at, .y = track.y + (track.h - thick) / 2, .w = size, .h = thick }
        else
            .{ .x = if (a.t.graphics) track.x + track.w * 0.3 else track.x, .y = track.y + (track.h - size) * at, .w = thick, .h = size };
        const on = a.hovered(.{ .bar = id }) or (a.drag == .bar and std.meta.eql(a.held, id));
        a.shape(if (always) .tree else .thumb, thumb, if (a.t.graphics) @splat(thick / 2) else @splat(0), a.th.bg.mix(a.th.fg, if (on) 0.55 else 0.3));
        a.noteBar(.{ .id = id, .track = track, .thumb = thumb, .max = top, .across = across });
        a.hitRect(track, .{ .bar = id });
    }
    /// For bars that are drawn elsewhere.
    pub fn noteBar(a: *App, b: Bar) void {
        a.bars.append(a.gpa, b) catch {};
    }
    /// Where a bar below `line` goes.
    pub fn below(a: *const App, line: Box) Rect {
        const r = a.px(line);
        if (!a.t.graphics) return r;
        const k = a.u();
        return .{ .x = r.x, .y = r.y - 2.5 * k, .w = r.w, .h = 8 * k };
    }

    /// Where a bar at the right of a view goes, down to the end of the view.
    pub fn column(a: *const App, b: Box) Rect {
        const r = a.px(b);
        return .{ .x = r.right() - a.text.cw, .y = r.y, .w = a.text.cw, .h = a.floor - r.y };
    }
    /// Where a bar at the bottom of a view goes, whose last row is `line`.
    pub fn lane(a: *const App, line: Box) Rect {
        const r = a.px(line);
        if (!a.t.graphics) return r;
        const h = 8 * a.u();
        return .{ .x = r.x, .y = a.floor - h, .w = r.w, .h = h };
    }

    fn barOf(a: *const App, id: BarId) ?Bar {
        for (a.bars.items) |b| if (std.meta.eql(b.id, id)) return b;
        return null;
    }
    fn holdBar(a: *App, id: BarId) void {
        const b = a.barOf(id) orelse return;
        a.drag = .bar;
        a.held = id;
        // Beside the thumb, its middle comes to the mouse.
        a.grip = if (b.across)
            (if (a.mouse.x >= b.thumb.x and a.mouse.x < b.thumb.right()) a.mouse.x - b.thumb.x else b.thumb.w / 2)
        else
            (if (a.mouse.y >= b.thumb.y and a.mouse.y < b.thumb.bottom()) a.mouse.y - b.thumb.y else b.thumb.h / 2);
        a.pullBar();
    }
    fn pullBar(a: *App) void {
        const b = a.barOf(a.held) orelse return;
        const f = if (b.across) (a.mouse.x - a.grip - b.track.x) / @max(b.track.w - b.thumb.w, 1) else (a.mouse.y - a.grip - b.track.y) / @max(b.track.h - b.thumb.h, 1);
        const v = @round(@as(f64, b.max) * std.math.clamp(@as(f64, f), 0, 1));
        const n: usize = @intFromFloat(v);
        switch (b.id.of) {
            .tree => a.row_top = n,
            .git => a.changes.top = n,
            .settings => {
                a.panel.scroll = @floatCast(v);
                a.panel.follow = false;
            },
            .choices => {
                a.panel.menu_scroll = @floatCast(v);
                a.panel.menu_follow = false;
            },
            else => {
                const d = a.file() orelse return;
                switch (b.id.of) {
                    .code, .table => d.top = n,
                    .code_x => d.left = n,
                    .table_x => d.table.left = n,
                    .changes, .page => d.view_top = n,
                    .changes_x => d.view_left = n,
                    .note, .cell_x, .out_x => if (d.note) |q| {
                        if (b.id.of == .note) {
                            q.top = n;
                            if (notebook.edited(d)) |c| c.reveal = .no;
                        } else if (b.id.i < q.cells.items.len) {
                            const c = q.cells.items[b.id.i];
                            if (b.id.of == .cell_x) c.doc.left = n else c.out_left = n;
                        }
                    },
                    else => {},
                }
            },
        }
    }

    pub fn maxTop(a: *const App, d: *const Doc) usize {
        const keep: usize = @intCast(@max(@divFloor(a.code.h, 2), 1));
        return d.buf.lineCount() -| keep;
    }
    fn scrollTo(a: *App, d: *Doc, f: f32) void {
        const max: f64 = @floatFromInt(a.maxTop(d));
        d.top = @intFromFloat(@round(max * std.math.clamp(@as(f64, f), 0, 1)));
    }

    fn wheel(a: *App, m: term.Mouse, act: ?Act) bool {
        const up = m.kind == .wheel_up or m.kind == .wheel_left;
        if (a.focus == .settings) {
            if (m.kind == .wheel_left or m.kind == .wheel_right) return false;
            panel.wheel(a, up);
            return true;
        }
        if (m.kind != .wheel_left and m.kind != .wheel_right and intel.wheel(a, up)) return true;
        if (m.mods.ctrl) {
            a.zoom(if (up) 1 else -1);
            return true;
        }
        // Sideways, where something can be wider than its place.
        const flat = m.kind == .wheel_left or m.kind == .wheel_right;
        if (flat and a.focus == .pick) return false;
        if (flat) if (act) |x| switch (x) {
            .row, .side_head, .git, .block, .tab, .item => if (x != .git or x.git != .view_row) return false,
            else => {},
        };
        if (a.side == .git) if (act) |x| if (x == .git and x.git != .view_row and x.git != .branch or x == .block) {
            changes.wheel(a, up);
            return true;
        };
        if (a.focus == .pick) {
            if (up) a.item -|= 3 else a.item = @min(a.item + 3, a.items.items.len -| 1);
            return true;
        }
        if (act) |x| if (x == .row or x == .side_head) {
            if (up) a.row_top -|= 3 else a.row_top += 3;
            return true;
        };
        const d = a.file() orelse return false;
        const across = flat or m.mods.shift;
        if (d.view == .changes and across) {
            if (up) d.view_left -|= 6 else d.view_left += 6;
            return true;
        }
        if (d.view == .changes) {
            if (up) d.view_top -|= 3 else d.view_top += 3;
            return true;
        }
        if (d.view == .preview) {
            if (flat) return false;
            pages.wheel(a, d, up, m.mods.alt);
            return true;
        }
        if (d.view == .notebook and across) return notebook.slide(a, d, up);
        if (d.view == .notebook) if (d.note) |n| {
            if (up) n.top -|= 3 else n.top += 3;
            if (notebook.edited(d)) |c| c.reveal = .no;
            return true;
        };
        if (d.view == .table and across) {
            if (up) d.table.left -|= 1 else d.table.left += 1;
            return true;
        }
        if (across) {
            if (up) d.left -|= 6 else d.left += 6;
            return true;
        }
        const n: usize = @intCast(if (m.mods.alt) a.set.wheel * 10 else a.set.wheel);
        if (up) d.top -|= n else d.top = @min(d.top + n, a.maxTop(d));
        return true;
    }

    // ---- drawing helpers ---------------------------------------------------

    fn layer(a: *App, l: LayerName) *Layer {
        return a.layers.getPtr(l);
    }

    pub fn shape(a: *App, l: LayerName, r: Rect, radii: [4]f32, color: Color) void {
        a.layer(l).shapes.append(a.gpa, .{ .rect = r, .radii = radii, .color = color }) catch {};
    }

    pub fn px(a: *const App, b: Box) Rect {
        const m: Metrics = if (a.in_grid) a.text else .{ .cw = a.t.cw, .ch = a.t.ch };
        return .{
            .x = m.x + @as(f32, @floatFromInt(b.x)) * m.cw,
            .y = m.y + @as(f32, @floatFromInt(b.y)) * m.ch,
            .w = @as(f32, @floatFromInt(b.w)) * m.cw,
            .h = @as(f32, @floatFromInt(b.h)) * m.ch,
        };
    }
    pub fn cell(a: *App, x: i32, y: i32) ?*term.Cell {
        return if (a.in_grid) a.grid.cell(x, y) else a.t.cell(x, y);
    }
    pub fn write(a: *App, x: i32, y: i32, max: i32, style: Style, s: []const u8) i32 {
        return if (a.in_grid) term.Term.write(&a.grid, x, y, max, style, s) else a.t.put(x, y, max, style, s);
    }
    /// Smallest comfortable distance, about 2 px on a normal screen.
    pub fn u(a: *const App) f32 {
        return @max(@round(a.t.ch / 12), 1);
    }

    pub fn put(a: *App, x: i32, y: i32, max: i32, color: Color, s: []const u8) i32 {
        return a.write(x, y, max, .{ .fg = color }, s);
    }
    pub fn hit(a: *App, b: Box, act: Act) void {
        a.hits.append(a.gpa, .{ .r = a.px(b), .act = act }) catch {};
    }
    /// Like `px`, but on to the window's edge if the box ends at the last column.
    pub fn toEdge(a: *const App, b: Box) Rect {
        var r = a.px(b);
        if (b.x + b.w >= a.t.cols and a.t.graphics) r.w += 2 * a.t.cw;
        return r;
    }
    pub fn hitRect(a: *App, r: Rect, act: Act) void {
        a.hits.append(a.gpa, .{ .r = r, .act = act }) catch {};
    }
    pub fn hovered(a: *const App, act: Act) bool {
        return if (a.hover) |h| std.meta.eql(h, act) else false;
    }
    pub fn print(a: *App, comptime fmt: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(a.frame.allocator(), fmt, args) catch "";
    }

    fn flush(a: *App, l: *Layer) !void {
        defer l.shapes.clearRetainingCapacity();
        defer l.pics.clearRetainingCapacity();
        if (!a.t.graphics) {
            for (l.shapes.items) |s| a.tint(s);
            return;
        }
        var hasher: std.hash.Wyhash = .init(1);
        hasher.update(std.mem.sliceAsBytes(l.shapes.items));
        for (l.pics.items) |p| {
            hasher.update(std.mem.asBytes(&[_]f32{ p.x, p.y }));
            hasher.update(std.mem.asBytes(&@intFromPtr(p.at.px.ptr)));
        }
        const h = hasher.final();
        if (h == l.hash and !a.force) return;
        l.hash = h;
        // The window is a little larger than its cells; what is drawn over
        // the last ones is cut off at the window's own edge.
        const W = @as(f32, @floatFromInt(a.t.cols + 2)) * a.t.cw;
        const H = @as(f32, @floatFromInt(a.t.rows + 1)) * a.t.ch;
        var x0 = W;
        var y0 = H;
        var x1: f32 = 0;
        var y1: f32 = 0;
        for (l.shapes.items) |s| {
            x0 = @min(x0, @floor(s.rect.x - s.blur));
            y0 = @min(y0, @floor(s.rect.y - s.blur));
            x1 = @max(x1, @ceil(s.rect.right() + s.blur));
            y1 = @max(y1, @ceil(s.rect.bottom() + s.blur));
        }
        for (l.pics.items) |p| {
            x0 = @min(x0, p.x);
            y0 = @min(y0, p.y);
            x1 = @max(x1, p.x + @as(f32, @floatFromInt(p.at.w)));
            y1 = @max(y1, p.y + @as(f32, @floatFromInt(p.at.h)));
        }
        x0 = @max(x0, 0);
        y0 = @max(y0, 0);
        x1 = @min(x1, W);
        y1 = @min(y1, H);
        if (x1 <= x0 or y1 <= y0) {
            if (l.shown) try a.t.removeImage(l.id);
            l.shown = false;
            return;
        }
        try a.paint.reset(@intFromFloat(x1 - x0), @intFromFloat(y1 - y0));
        for (l.shapes.items) |s| a.paint.shape(s, x0, y0);
        for (l.pics.items) |p| a.paint.paste(p.at, p.x - x0, p.y - y0, gui.everywhere);
        try a.t.image(l.id, l.z, x0, y0, &a.paint);
        l.shown = true;
    }

    // ---- code in its own size ----------------------------------------------

    /// The font size for code when it is not the terminal's text.
    fn codeSize(a: *App) ?f32 {
        const own = a.store.texts.get(.code_font).len > 0;
        if (!a.t.graphics or !a.t.files or (a.set.code_size == 0 and !own) or !a.g.ready(a)) return null;
        const wide = a.g.width(.code, 100, "0") / 100;
        if (wide <= 0) return null;
        return if (a.set.code_size > 0) @floatFromInt(std.math.clamp(a.set.code_size, 6, 72)) else a.t.cw / wide;
    }

    /// Send what is drawn next to the code's grid, if it has one.
    fn openGrid(a: *App, body: Box) void {
        const size = a.codeSize() orelse return;
        const area = a.px(body);
        const cw = @max(@round(a.g.width(.code, size, "0")), 3);
        const ch = if (a.set.code_size > 0) @max(@round(size * a.set.lineHeight()), 6) else a.t.ch;
        const g = &a.grid;
        g.cols = @intFromFloat(@max(@floor(area.w / cw), 1));
        g.rows = @intFromFloat(@max(@floor(area.h / ch), 1));
        g.size = size;
        g.cells.clearRetainingCapacity();
        g.cells.appendNTimes(a.gpa, .{}, @intCast(g.cols * g.rows)) catch return;
        a.text = .{ .x = area.x, .y = area.y, .cw = cw, .ch = ch };
        a.code = .{ .x = 0, .y = 0, .w = g.cols, .h = g.rows };
        a.in_grid = true;
        a.outside = a.cursor;
        a.cursor = null;
    }
    fn closeGrid(a: *App) void {
        if (!a.in_grid) return;
        // A field in the sidebar keeps the cursor.
        defer if (a.outside) |c| {
            a.cursor = c;
        };
        // The terminal's own cursor only fits its own cells.
        if (a.cursor) |c| {
            a.cursor = null;
            const r = a.px(.{ .x = c[0], .y = c[1], .w = 1, .h = 1 });
            const k = a.u();
            const on = !a.set.blink or @mod(@divFloor(a.t.now() - a.last_input, 530), 2) == 0;
            if (on) switch (a.set.cursor) {
                .bar => a.shape(.guides, .{ .x = r.x, .y = r.y + 1, .w = @max(k, 2), .h = r.h - 2 }, @splat(1), a.th.cursor),
                .underline => a.shape(.guides, .{ .x = r.x, .y = r.bottom() - @max(k, 2) - 1, .w = r.w, .h = @max(k, 2) }, @splat(1), a.th.cursor),
                .block => {
                    a.shape(.guides, r, @splat(1), a.th.cursor);
                    if (a.cell(c[0], c[1])) |q| q.style.fg = a.th.bg;
                },
            };
        }
        a.in_grid = false;
        a.grid.frame += 1;
    }

    fn flushGrid(a: *App) !void {
        const g = &a.grid;
        const on = a.text.x != 0 or a.text.y != 0 or a.text.cw != a.t.cw or a.text.ch != a.t.ch;
        const rows: usize = if (on and a.doc() != null) @intCast(g.rows) else 0;
        if (a.force or g.at[0] != a.text.x or g.at[1] != a.text.y) {
            for (g.shown.items, 0..) |id, y| if (id != 0) try a.t.unplace(id, @intCast(y + 1));
            g.shown.clearRetainingCapacity();
            g.at = .{ a.text.x, a.text.y };
        }
        while (g.shown.items.len > rows) {
            const id = g.shown.pop().?;
            if (id != 0) try a.t.unplace(id, @intCast(g.shown.items.len + 1));
        }
        while (g.shown.items.len < rows) try g.shown.append(a.gpa, 0);
        for (0..rows) |y| {
            const cells = g.cells.items[y * @as(usize, @intCast(g.cols)) ..][0..@intCast(g.cols)];
            var n = cells.len;
            while (n > 0 and cells[n - 1].cp == ' ' and cells[n - 1].style.curl == null) n -= 1;
            var id: u32 = 0;
            if (n > 0) {
                var h: std.hash.Wyhash = .init(3);
                h.update(std.mem.asBytes(&[_]f32{ g.size, a.text.cw, a.text.ch }));
                h.update(std.mem.asBytes(&a.g.version));
                for (cells[0..n]) |c| {
                    h.update(std.mem.asBytes(&[_]u32{ c.cp, c.mark }));
                    h.update(&.{ c.style.fg.r, c.style.fg.g, c.style.fg.b, @intFromBool(c.style.bold), @intFromBool(c.style.italic), @intFromBool(c.style.strike) });
                    if (c.style.curl) |q| h.update(&.{ 1, q.r, q.g, q.b }) else h.update(&.{0});
                }
                const e = try g.strips.getOrPut(a.gpa, h.final());
                if (!e.found_existing) {
                    errdefer _ = g.strips.removeByPtr(e.key_ptr);
                    g.last_id += 1;
                    e.value_ptr.* = .{ .id = g.last_id, .frame = g.frame };
                    try a.paintStrip(cells[0..n]);
                    try a.t.upload(g.last_id, &g.paint);
                }
                e.value_ptr.frame = g.frame;
                id = e.value_ptr.id;
            }
            if (g.shown.items[y] == id) continue;
            if (g.shown.items[y] != 0) try a.t.unplace(g.shown.items[y], @intCast(y + 1));
            if (id != 0) try a.t.place(id, @intCast(y + 1), -20, a.text.x, a.text.y + @as(f32, @floatFromInt(y)) * a.text.ch);
            g.shown.items[y] = id;
        }
        // Keep a few screens' worth, for scrolling back.
        if (g.strips.count() > @max(4 * rows, 8)) {
            var gone: std.ArrayList(u64) = .empty;
            var it = g.strips.iterator();
            while (it.next()) |e| if (e.value_ptr.frame + 60 < g.frame or rows == 0) try gone.append(a.frame.allocator(), e.key_ptr.*);
            for (gone.items) |k| {
                try a.t.removeImage(g.strips.get(k).?.id);
                _ = g.strips.remove(k);
            }
        }
    }

    fn paintStrip(a: *App, cells: []const term.Cell) !void {
        const g = &a.grid;
        const m = a.text;
        try g.paint.reset(@intFromFloat(@as(f32, @floatFromInt(cells.len)) * m.cw + m.cw / 2), @intFromFloat(m.ch));
        const face = a.g.faces.getPtr(.code);
        const slanted = a.g.faces.getPtr(.italic);
        const line = face.baseline(g.size, m.ch);
        const thick = @max(@round(g.size / 14), 1);
        for (cells, 0..) |c, i| {
            const x = @as(f32, @floatFromInt(i)) * m.cw;
            if (c.style.curl) |ink| {
                var p: f32 = 0;
                while (p < m.cw) : (p += 1) {
                    const y = @min(line + thick * 2 + @sin((x + p) * std.math.tau / @max(g.size * 0.42, 4)) * thick, m.ch - thick);
                    g.paint.shape(.{ .rect = .{ .x = x + p, .y = y, .w = 1, .h = thick }, .color = ink }, 0, 0);
                }
            }
            if (c.cp == 0 or c.cp == ' ') continue;
            const f = if (c.style.italic and slanted.fonts.items.len > 0) slanted else face;
            var buf: [8]u8 = undefined;
            var n: usize = std.unicode.utf8Encode(c.cp, &buf) catch continue;
            const cells_wide: f32 = @floatFromInt(@max(term.charWidth(c.cp), 1));
            const pad = (cells_wide * m.cw - f.width(g.size, buf[0..n])) / 2;
            if (c.mark != 0) n += std.unicode.utf8Encode(c.mark, buf[n..]) catch 0;
            _ = f.draw(&g.paint, g.size, x + pad, line, c.style.fg, buf[0..n], gui.everywhere);
            if (c.style.bold) _ = f.draw(&g.paint, g.size, x + pad + 0.5, line, c.style.fg, buf[0..n], gui.everywhere);
            if (c.style.strike) g.paint.shape(.{ .rect = .{ .x = x, .y = line - @round(g.size * 0.28), .w = m.cw, .h = thick }, .color = c.style.fg }, 0, 0);
        }
    }

    /// Change the size of code by a pixel, or back to automatic.
    fn zoom(a: *App, by: i32) void {
        if (!a.t.files) return a.say(false, "This terminal cannot show code in another size", .{});
        if (by == 0) a.set.code_size = 0 else {
            const wide = if (a.g.ready(a)) a.g.width(.code, 100, "0") / 100 else 0.5;
            const now: i32 = if (a.set.code_size > 0) a.set.code_size else @intFromFloat(@round(a.t.cw / @max(wide, 0.2)));
            a.set.code_size = std.math.clamp(now + by, 6, 72);
        }
    }

    /// Without graphics a shape becomes the background of the cells it covers.
    fn tint(a: *App, s: canvas.Shape) void {
        if (s.blur > 0 or s.rect.w < a.t.cw * 0.5 or s.rect.h < a.t.ch * 0.5) return;
        const x0: i32 = @intFromFloat(@round(s.rect.x / a.t.cw));
        const y0: i32 = @intFromFloat(@round(s.rect.y / a.t.ch));
        const x1: i32 = @max(@as(i32, @intFromFloat(@round(s.rect.right() / a.t.cw))), x0 + 1);
        const y1: i32 = @max(@as(i32, @intFromFloat(@round(s.rect.bottom() / a.t.ch))), y0 + 1);
        var y = y0;
        while (y < y1) : (y += 1) {
            var x = x0;
            while (x < x1) : (x += 1) if (a.cell(x, y)) |c| {
                c.style.bg = (c.style.bg orelse a.th.bg).over(s.color);
            };
        }
    }

    pub fn popup(a: *App, b: Box) void {
        var y = b.y;
        while (y < b.y + b.h) : (y += 1) {
            var x = b.x;
            while (x < b.x + b.w) : (x += 1) if (a.cell(x, y)) |c| {
                c.* = .{};
            };
        }
        // Half a wide character may stick out on the left.
        y = b.y;
        while (y < b.y + b.h) : (y += 1) if (a.cell(b.x + b.w, y)) |c| if (c.cp == 0) {
            c.* = .{};
        };
        const r = a.px(b);
        const k = a.u();
        a.layer(.pop).shapes.append(a.gpa, .{ .rect = .{ .x = r.x, .y = r.y + 3 * k, .w = r.w, .h = r.h }, .radii = @splat(6 * k), .color = Color.hex(0).alpha(if (a.th.dark) 0.55 else 0.22), .blur = 12 * k }) catch {};
        a.shape(.pop, r, @splat(6 * k), a.th.border);
        a.shape(.pop, r.inset(@max(@round(k / 2), 1)), @splat(5.5 * k), a.th.pop);
        a.hit(b, .block);
    }

    pub fn field(a: *App, l: LayerName, b: Box, in: *const Input, focused: bool, hint: []const u8) void {
        const r = a.px(b);
        const k = a.u();
        a.shape(l, .{ .x = r.x, .y = r.y + 1, .w = r.w, .h = r.h - 2 }, @splat(3 * k), a.th.pop.mix(a.th.fg, if (focused) 0.12 else 0.06));
        const s = in.buf.items;
        const room = b.w - 2;
        if (s.len == 0) _ = a.put(b.x + 1, b.y, room, a.th.faint, hint);
        a.fieldText(l, .{ .x = b.x + 1, .y = b.y, .w = room, .h = 1 }, in, focused);
    }
    /// What is typed in a field, without anything around it.
    fn fieldText(a: *App, l: LayerName, b: Box, in: *const Input, focused: bool) void {
        const r = a.px(b);
        const s = in.buf.items;
        const room = b.w;
        // Keep the end in view while typing.
        var from: usize = 0;
        while (from < in.cur and term.width(s[from..in.cur]) >= room) from += term.decodeChar(s[from..]).len;
        if (in.all and focused) a.shape(l, .{ .x = r.x, .y = r.y + 1, .w = @as(f32, @floatFromInt(@min(term.width(s), room))) * a.t.cw, .h = r.h - 2 }, @splat(2 * a.u()), a.th.selection);
        var end = s.len;
        while (end > from and term.width(s[from..end]) > room) end -= 1;
        _ = a.put(b.x, b.y, room, a.th.fg, s[from..end]);
        if (focused) a.cursor = .{ b.x + term.width(s[from..in.cur]), b.y };
    }

    /// A drawing and colour for a file that the icon theme does not have.
    fn symbolOf(name: []const u8) struct { gui.Sym, u24 } {
        const Kind = struct { []const u8, gui.Sym, u24 };
        const looks = [_]Kind{
            .{ ".zig .zon", .code, 0xf7a41d },     .{ ".rs", .code, 0xde7a4f },                         .{ ".ts .tsx .mts", .code, 0x4b8fe2 },                       .{ ".js .jsx .mjs .cjs", .code, 0xe8c94a },
            .{ ".py .pyi", .python, 0x5b9bd5 },    .{ ".json .jsonc .jsonl", .code, 0xd0b04c },         .{ ".md .mdx .markdown .txt", .file_text, 0x7fa8d9 },        .{ ".html .htm .xml", .code, 0xe5734a },
            .{ ".css .scss", .palette, 0x6a8cf0 }, .{ ".c .h", .code, 0x6fa0dc },                       .{ ".cpp .cc .hpp .cu", .code, 0x6fa0dc },                   .{ ".go", .code, 0x5cc8e0 },
            .{ ".lua", .code, 0x6a7cf0 },          .{ ".sh .fish .bash .zsh", .command, 0x8fc270 },     .{ ".toml .yaml .yml .ini .conf .env", .sliders, 0x9aa3b5 }, .{ ".png .jpg .jpeg .gif .webp .ico .svg", .image, 0xb98ae0 },
            .{ ".pdf", .file_text, 0xe06060 },     .{ ".gitignore .gitattributes", .branch, 0xe5734a }, .{ ".csv .tsv .sql .db .sqlite", .table, 0xc9a26b },         .{ ".zip .gz .xz .zst .tar", .package, 0xc9a26b },
            .{ ".ipynb", .notebook, 0xe5a04a },    .{ ".lock", .lock, 0x9aa3b5 },
        };
        for (looks) |t| {
            var it = std.mem.splitScalar(u8, t[0], ' ');
            while (it.next()) |x| if (std.mem.endsWith(u8, name, x)) return .{ t[1], t[2] };
        }
        return .{ .file, 0x8a93a6 };
    }

    /// The icon of a file, or of a folder that is open or not, in the three
    /// cells from (x, y): a picture from the icon theme, else a font symbol.
    pub fn icon(a: *App, l: LayerName, x: i32, y: i32, name: []const u8, dir: ?bool, quiet: bool) void {
        const size = @min(a.t.ch * 0.82, a.t.cw * 2.3);
        if (a.g.fileIcon(a, name, dir, @intFromFloat(@round(size)))) |c| {
            const r = a.px(.{ .x = x, .y = y, .w = 2, .h = 1 });
            a.layer(l).pics.append(a.gpa, .{ .at = c, .x = @round(r.x + (r.w - size) / 2), .y = @round(r.y + (r.h - size) / 2) }) catch {};
            return;
        }
        if (dir) |open| {
            a.sym(l, x, y, if (open) .folder_open else .folder, if (quiet) a.th.faint else a.th.dim, "");
        } else {
            const s = symbolOf(name);
            a.sym(l, x, y, s[0], .hex(s[1]), "");
        }
    }

    /// A symbol in the two cells from (x, y), or `plain` without graphics.
    pub fn sym(a: *App, l: LayerName, x: i32, y: i32, s: gui.Sym, color: Color, plain: []const u8) void {
        if (!a.t.graphics) {
            _ = a.put(x, y, 2, color, plain);
            return;
        }
        const r = a.px(.{ .x = x, .y = y, .w = 2, .h = 1 });
        const size = @round(@min(r.h * 0.74, r.w * 1.05));
        const c = a.g.symImage(a, s, @intFromFloat(@max(size, 4)), color) orelse return;
        a.layer(l).pics.append(a.gpa, .{ .at = c, .x = @round(r.x + (r.w - size) / 2), .y = @round(r.y + (r.h - size) / 2) }) catch {};
    }
    /// A symbol to press, four cells wide.
    pub fn symButton(a: *App, l: LayerName, x: i32, y: i32, s: gui.Sym, on: bool, act: Act, plain: []const u8) void {
        const at: Box = .{ .x = x, .y = y, .w = 4, .h = 1 };
        const over = a.hovered(act);
        if (over) a.shape(l, a.px(at).inset(1), @splat(3 * a.u()), a.th.bg.mix(a.th.fg, 0.12));
        a.sym(l, x + 1, y, s, if (on) a.th.accent else if (over) a.th.fg else a.th.dim, plain);
        a.hit(at, act);
    }

    // ---- drawing -----------------------------------------------------------

    fn draw(a: *App) !void {
        if (a.file()) |d| if (d.turn != a.turn) {
            a.turn += 1;
            d.turn = a.turn;
        };
        if (a.applied == null or !std.meta.eql(a.applied.?, a.set)) try a.apply();
        if (a.file()) |d| try a.wake(d);
        _ = a.frame.reset(.retain_capacity);
        a.hits.clearRetainingCapacity();
        a.bars.clearRetainingCapacity();
        a.g.clear();
        a.t.clear();
        a.cursor = null;
        const cols: i32 = @intCast(a.t.cols);
        const rows: i32 = @intCast(a.t.rows);
        if (a.focus != .name) a.naming = null;
        if (cols < 24 or rows < 6) {
            _ = a.put(0, 0, cols, a.th.dim, "Window too small");
            a.text = .{ .cw = a.t.cw, .ch = a.t.ch };
            try a.t.beginFrame();
            for (&a.layers.values) |*l| try a.flush(l);
            try a.g.flush(a);
            try a.flushGrid();
            try notebook.flush(a);
            a.map = null;
            try a.drawMap();
            return a.t.endFrame(null);
        }
        const side: i32 = if (a.set.side_open and cols >= 50) @min(a.set.side_width, cols - 30) else 0;
        const bottom: i32 = @intFromBool(a.set.status);
        const top: i32 = @intFromBool(a.set.tabs);
        const main: Box = .{ .x = if (a.set.side_right) 0 else side, .y = 0, .w = cols - side, .h = rows - bottom };
        if (side > 0) a.drawSide(.{ .x = if (a.set.side_right) cols - side else 0, .y = 0, .w = side, .h = rows - bottom });
        if (a.set.tabs) a.drawTabs(.{ .x = main.x, .y = 0, .w = main.w, .h = 1 });
        a.map = null;
        const body: Box = .{ .x = main.x, .y = top, .w = main.w, .h = rows - bottom - top };
        a.code = body;
        a.text = .{ .cw = a.t.cw, .ch = a.t.ch };
        var picture: ?*const Doc = null;
        if (rows >= 5) {
            if (a.file()) |d| {
                if (d.image) |size| {
                    a.hit(body, .code);
                    if (a.t.files) picture = d;
                    a.placePicture(body, size);
                } else if (d.view == .preview) {
                    pages.draw(a, d, body);
                } else {
                    a.floor = a.px(body).bottom();
                    a.openGrid(body);
                    switch (d.view) {
                        .text => a.drawCode(d, a.code),
                        .changes => changes.drawView(a, d, a.code),
                        .table => table.draw(a, d, a.code),
                        .notebook => notebook.draw(a, d, a.code),
                        .preview => {},
                    }
                    a.closeGrid();
                }
                if (a.find_open and d.image == null and d.view != .changes and d.view != .preview) a.drawFind(body);
            } else a.drawWelcome(body);
        }
        if (a.set.status) a.drawStatus(.{ .x = 0, .y = rows - 1, .w = cols, .h = 1 }) else if (a.msg_len > 0) {
            // Messages still have to be seen.
            const s = a.msg[0..a.msg_len];
            const mw = @min(term.width(s), main.w - 4);
            const at: Box = .{ .x = main.x + main.w - mw - 3, .y = rows - 1, .w = mw + 2, .h = 1 };
            a.shape(.under, a.px(at), @splat(3 * a.u()), a.th.pop);
            for (0..@intCast(at.w)) |i| if (a.cell(at.x + @as(i32, @intCast(i)), at.y)) |c| {
                c.* = .{};
            };
            _ = a.put(at.x + 1, at.y, mw, if (a.msg_bad) a.th.warn else a.th.fg, s);
        }
        intel.draw(a);
        if (a.focus == .pick) a.drawPicker(cols, rows);
        if (a.focus == .prompt) a.drawPrompt(cols, rows);
        if (a.focus == .settings) {
            if (a.g.ready(a)) window.draw(a) else panel.draw(a, cols, rows);
        }

        menu.draw(a);
        try a.t.beginFrame();
        for (&a.layers.values) |*l| try a.flush(l);
        try a.flushGrid();
        try notebook.flush(a);
        try a.g.flush(a);
        try a.pics.trim(a.t);
        try a.drawMap();
        if (picture != a.picture or (picture != null and a.force)) {
            if (picture) |d| {
                const b = a.picture_box;
                try a.t.png(picture_image, -30, b.x, b.y, b.w, b.h, d.path.?);
            } else try a.t.removeImage(picture_image);
            a.picture = picture;
        }
        a.force = false;
        try a.t.endFrame(a.cursor);
        try a.pointer();
        a.last_draw = a.t.now();
    }

    fn placePicture(a: *App, b: Box, size: [2]u32) void {
        const w: f32 = @floatFromInt(@max(size[0], 1));
        const h: f32 = @floatFromInt(@max(size[1], 1));
        const r = a.px(b);
        const k = @min(@min((r.w - 4 * a.t.cw) / w, (r.h - 3 * a.t.ch) / h), 1);
        const cw: i32 = @intFromFloat(@max(@round(w * k / a.t.cw), 1));
        const ch: i32 = @intFromFloat(@max(@round(h * k / a.t.ch), 1));
        const box: Box = .{ .x = b.x + @divFloor(b.w - cw, 2), .y = b.y + @divFloor(b.h - ch - 1, 2), .w = cw, .h = ch };
        if (!std.meta.eql(box, a.picture_box)) {
            a.picture_box = box;
            a.force = true;
        }
        const s = if (a.t.files) a.print("{d} × {d}", .{ size[0], size[1] }) else a.print("PNG image, {d} × {d}. This terminal cannot show it.", .{ size[0], size[1] });
        _ = a.put(b.x + @divFloor(b.w - term.width(s), 2), box.y + ch + 1, b.w, a.th.dim, s);
    }

    fn drawSide(a: *App, b: Box) void {
        const r = a.toEdge(b);
        if (!std.meta.eql(a.th.card, a.th.bg)) a.shape(.card, r, @splat(0), a.th.card);
        a.shape(.card, .{ .x = if (a.set.side_right) r.x else r.right() - 1, .y = r.y, .w = 1, .h = r.h }, @splat(0), a.th.border);
        a.hit(b, .side_head);
        if (!a.set.git or a.git.state != .ready) a.side = .files;
        const focused = a.focus == .tree;
        _ = a.t.put(b.x + 1, b.y, b.w - 2, .{ .fg = if (focused) a.th.accent else a.th.fg, .bold = true }, if (a.side == .git) "Changes" else std.fs.path.basename(a.root));

        const list: Box = .{ .x = b.x, .y = b.y + 1, .w = b.w, .h = b.h - 1 };
        if (a.side == .git) {
            changes.draw(a, list);
            a.sideEdge(b);
            const seen = a.changes.seen;
            a.sideBar(.git, .{ .x = list.x, .y = list.y, .w = list.w, .h = @min(@as(i32, @intCast(seen[1])), list.h) }, a.changes.top, seen[0], seen[1]);
            return;
        }
        const h: usize = @intCast(@max(list.h, 1));
        const rows = a.tree.rows.len;
        // Where a name is being typed: an extra row, or over the old name.
        var typing: ?usize = null;
        var depth: u16 = 0;
        var extra = false;
        if (a.naming) |q| {
            extra = q.kind != .move;
            typing = if (extra and std.mem.eql(u8, a.menu.path, a.root)) 0 else for (a.tree.rows, 0..) |x, i| {
                if (!std.mem.eql(u8, x.path, a.menu.path)) continue;
                depth = x.depth + @intFromBool(extra);
                break i + @intFromBool(extra);
            } else null;
            // A file comes after the folders, where it will be.
            if (typing) |*at| if (q.kind == .new_file) while (at.* < rows) : (at.* += 1) {
                const x = a.tree.rows[at.*];
                if (x.depth < depth or (x.depth == depth and !x.dir)) break;
            };
            if (typing == null) a.unname();
        }
        if (typing == null) extra = false;
        const n = rows + @intFromBool(extra);
        if (!a.saw_row or (typing != null and !a.naming.?.seen)) {
            // Nothing is selected when the row is past the end.
            const at = typing orelse if (a.row < rows) a.row else a.row_top;
            if (at < a.row_top) a.row_top = at;
            if (at >= a.row_top + h) a.row_top = at + 1 - h;
            a.saw_row = true;
            if (a.naming) |*q| q.seen = true;
        }
        a.row_top = @min(a.row_top, n -| h);
        const open: ?[]const u8 = if (a.file()) |d| d.path else null;
        for (a.row_top..@min(n, a.row_top + h), 0..) |v, y| {
            const line: Box = .{ .x = list.x, .y = list.y + @as(i32, @intCast(y)), .w = list.w, .h = 1 };
            const p = a.toEdge(line);
            if (typing == v) {
                a.drawName(line, depth);
                continue;
            }
            const i = if (extra and v > typing.?) v - 1 else v;
            var e = a.tree.rows[i];
            const mark = if (a.set.git and a.set.git_status) a.git.markOf(e.path, e.dir) else .none;
            if (mark == .ignored) e.quiet = true;
            const current = open != null and std.mem.eql(u8, open.?, e.path);
            if (current) a.shape(.tree, if (focused and i == a.row) a.px(line) else p, @splat(0), a.th.active) else if (a.hovered(.{ .row = i })) a.shape(.tree, p, @splat(0), a.th.hover);
            if (focused and i == a.row) a.ring(line);
            var x = a.indentRow(line, e.depth);
            const end = line.x + line.w - 3;
            if (a.showIcons()) {
                a.icon(.tree, x, line.y, e.name, if (e.dir) e.open else null, e.quiet);
                x += 3;
            } else if (e.dir) {
                // Without pictures only this tells a folder.
                x += a.put(x, line.y, 1, a.th.faint, if (e.open) "▾" else "▸") + 1;
            } else x += 2;
            const changed = for (a.docs.items) |d| {
                if (d.dirty() and d.path != null and std.mem.eql(u8, d.path.?, e.path)) break true;
            } else false;
            const bad = if (e.dir) 0 else intel.worst(a, e.path);
            _ = a.put(x, line.y, end - x, if (bad > 0) intel.levelColor(a, bad) else if (changed) a.th.warn else if (changes.color(a, mark)) |q| q else if (current) a.th.fg else if (e.quiet) a.th.faint else a.th.dim, e.name);
            if (mark != .none and mark != .ignored) _ = a.put(end + 1, line.y, 1, changes.color(a, mark) orelse a.th.dim, if (e.dir) "•" else changes.letter(mark));
            a.hit(line, .{ .row = i });
        }
        a.sideEdge(b);
        a.sideBar(.tree, list, a.row_top, n, h);
    }
    /// Over the edge that resizes the sidebar, only the inner half is the bar.
    fn sideBar(a: *App, of: @FieldType(BarId, "of"), list: Box, top: usize, n: usize, h: usize) void {
        if (n <= h or (!a.set.side_right and !a.t.graphics)) return;
        const area = a.px(list);
        const cw = a.t.cw;
        a.addBar(.{ .of = of }, .{ .x = area.right() - cw, .y = area.y, .w = if (a.set.side_right) cw else cw * 0.6, .h = area.h }, false, top, n - h, @as(f32, @floatFromInt(h)) / @as(f32, @floatFromInt(n)));
    }

    /// Guides for the depth of a row; returns where its contents start.
    fn indentRow(a: *App, line: Box, depth: u16) i32 {
        const x = line.x + 1 + @min(@as(i32, depth) * 2, @divFloor(line.w, 2));
        const p = a.px(line);
        if (a.t.graphics and a.set.guides) for (0..depth) |i| {
            const gx = line.x + 1 + @as(i32, @intCast(i)) * 2;
            if (gx < x) a.shape(.tree, .{ .x = @round((@as(f32, @floatFromInt(gx)) + 1) * a.t.cw), .y = p.y, .w = 1, .h = p.h }, @splat(0), a.th.card.mix(a.th.fg, 0.1));
        };
        return x;
    }

    /// Around the row in the sidebar that has the keyboard.
    pub fn ring(a: *App, line: Box) void {
        const r = a.px(line);
        if (!a.t.graphics) return a.shape(.tree, r, @splat(0), a.th.card.mix(a.th.accent, 0.3));
        const t = @max(@round(a.u()), 1);
        for ([_]Rect{
            .{ .x = r.x, .y = r.y, .w = r.w, .h = t },
            .{ .x = r.x, .y = r.bottom() - t, .w = r.w, .h = t },
            .{ .x = r.x, .y = r.y, .w = t, .h = r.h },
            .{ .x = r.right() - t, .y = r.y, .w = t, .h = r.h },
        }) |q| a.shape(.tree, q, @splat(0), a.th.accent);
    }

    /// The row where a file or folder gets its name.
    fn drawName(a: *App, line: Box, depth: u16) void {
        const s = std.mem.trim(u8, a.name_in.buf.items, " ");
        const dir = a.naming.?.dir or std.mem.endsWith(u8, s, "/");
        var x = a.indentRow(line, depth);
        a.ring(line);
        if (a.showIcons()) {
            a.icon(.tree, x, line.y, std.fs.path.basename(s), if (dir) false else null, false);
            x += 3;
        } else x += 2;
        a.fieldText(.tree, .{ .x = x, .y = line.y, .w = line.x + line.w - x - 1, .h = 1 }, &a.name_in, true);
        a.hit(line, .name_field);
    }

    fn sideEdge(a: *App, b: Box) void {
        const k = a.u();
        const edge: Box = .{ .x = if (a.set.side_right) b.x else b.x + b.w - 1, .y = b.y, .w = 1, .h = b.h };
        a.hit(edge, .side_edge);
        if (a.hovered(.side_edge) or a.drag == .edge) {
            const er = a.px(edge);
            a.shape(.tree, .{ .x = if (a.set.side_right) er.x else er.right() - k, .y = er.y + 6 * k, .w = k, .h = er.h - 12 * k }, @splat(k), a.th.accent);
        }
    }

    fn drawTabs(a: *App, b: Box) void {
        const k = a.u();
        // Measure first, so the active tab can be scrolled into view.
        const Tab = struct { x: i32, w: i32 };
        const tabs = a.frame.allocator().alloc(Tab, a.docs.items.len) catch return;
        const extra: i32 = if (a.showIcons()) 3 else 0;
        var x: i32 = 0;
        for (a.docs.items, tabs) |d, *t| {
            t.* = .{ .x = x, .w = @min(term.width(d.name()), 30) + 5 + extra };
            x += t.w;
        }
        if (tabs.len > 0) {
            const t = tabs[a.active];
            if (t.x + t.w - a.tab_left > b.w - 1) a.tab_left = t.x + t.w - b.w + 1;
            if (t.x < a.tab_left) a.tab_left = t.x;
            a.tab_left = @max(@min(a.tab_left, x - b.w + 1), 0);
        }
        for (a.docs.items, tabs, 0..) |d, t, i| {
            const at: Box = .{ .x = b.x + 1 + t.x - a.tab_left, .y = b.y, .w = t.w, .h = 1 };
            if (at.x < b.x or at.x + at.w > b.x + b.w) continue; // partly out of view
            const on = i == a.active;
            const hover = a.hovered(.{ .tab = i }) or a.hovered(.{ .tab_close = i });
            const r = a.px(at);
            if (on or hover) a.shape(.tabs, .{ .x = r.x, .y = r.y + 1, .w = r.w - k, .h = r.h - 1 }, @splat(4 * k), if (on) a.th.active else a.th.hover);
            var tx = at.x + 1;
            if (a.showIcons()) {
                a.icon(.tabs, tx, b.y, d.name(), null, false);
                tx += 3;
            }
            tx += a.t.put(tx, b.y, 30, .{ .fg = if (d.conflict or d.damaged()) a.th.warn else if (d.path != null and intel.worst(a, d.path.?) > 0) intel.levelColor(a, intel.worst(a, d.path.?)) else if (d.path != null and changes.nameColor(a, d.path.?, false) != null) changes.nameColor(a, d.path.?, false).? else if (on) a.th.fg else a.th.dim }, d.name());
            const close_hover = a.hovered(.{ .tab_close = i });
            if (d.dirty() and !close_hover) a.sym(.tabs, tx + 1, b.y, .dot, a.th.warn, "●") else if (on or hover) a.sym(.tabs, tx + 1, b.y, .close, if (close_hover) a.th.fg else a.th.faint, "×");
            a.hit(at, .{ .tab = i });
            a.hit(.{ .x = tx, .y = b.y, .w = 3, .h = 1 }, .{ .tab_close = i });
        }
    }

    pub fn keyName(a: *App, c: Cmd) []const u8 {
        const k = a.keysOf(c);
        return if (k.len > 0) bindName(a.frame.allocator(), k[0]) else "";
    }

    pub fn codeStyle(a: *const App, kind: syntax.Kind) Style {
        return .{
            .fg = a.th.kinds[@backingInt(kind)],
            .bold = kind == .heading,
            .italic = (kind == .comment and a.set.italic_comments) or (kind == .keyword and a.set.italic_keywords),
        };
    }

    fn drawWelcome(a: *App, b: Box) void {
        const lines = [_]Cmd{ .projects, .open, .grep, .new, .commands, .settings, .themes };
        const w: i32 = 42;
        const x = b.x + @divFloor(b.w - w, 2);
        var y = b.y + @max(@divFloor(b.h - @as(i32, lines.len) - 3, 2), 0);
        _ = a.t.put(x, y, w, .{ .fg = a.th.accent, .bold = true }, "editz");
        _ = a.put(x + 7, y, b.x + b.w - x - 8, a.th.faint, a.root);
        y += 2;
        for (lines) |c| for (commands) |e| if (e.cmd == c) {
            const at: Box = .{ .x = x - 1, .y = y, .w = w + 2, .h = 1 };
            if (a.hovered(.{ .cmd = c })) a.shape(.under, a.px(at), @splat(3 * a.u()), a.th.hover);
            _ = a.put(x, y, w, a.th.dim, e.title);
            const s = a.keyName(c);
            _ = a.put(x + w - term.width(s), y, w, a.th.fg, s);
            a.hit(at, .{ .cmd = c });
            y += 1;
        };
    }

    const Line = struct { start: usize, end: usize, text: []const u8, from: usize, base: usize, hints: []const doc_mod.Hint };

    /// Column of an offset within a line that has been read for drawing.
    fn colIn(d: *const Doc, l: Line, pos: usize) usize {
        var extra: usize = 0;
        for (l.hints) |h| {
            if (h.pos >= pos) break;
            extra += h.width;
        }
        return textCol(d, l, pos) + extra;
    }
    fn textCol(d: *const Doc, l: Line, pos: usize) usize {
        if (pos <= l.from) return l.base;
        var col = l.base;
        var i: usize = 0;
        const stop = @min(pos - l.from, l.text.len);
        const huge = l.end - l.start > doc_mod.huge_line;
        while (i < stop) {
            const c = term.decodeChar(l.text[i..]);
            col += if (huge) c.len else d.advance(c.cp, col);
            i += c.len;
        }
        return col;
    }

    pub fn drawCode(a: *App, d: *Doc, b: Box) void {
        const alloc = a.frame.allocator();
        const count = d.buf.lineCount();
        const digits: i32 = @intCast(@max(std.fmt.count("{d}", .{count}), 3));
        a.gutter = if (a.set.numbers == .off) 2 else digits + 4;
        const map_w: i32 = if (a.set.minimap and a.t.graphics and b.w >= 80) 13 else 0;
        const bar_w: i32 = @intFromBool(a.set.scrollbar);
        const w = b.w - a.gutter - map_w - bar_w;
        if (d.reveal != .no) d.saw(d.colOf(d.main().head) + d.hintsBefore(d.main().head));
        const beyond = d.maxLeft(@intCast(@max(w, 1)));
        // Without images the bar at the bottom needs a row of its own.
        const h = b.h - @intFromBool(beyond > 0 and a.set.scrollbar and !a.t.graphics);
        if (!a.passive) a.hit(b, .code);
        if (w < 4 or h < 1) return;
        const rows: usize = @intCast(h);
        const width: usize = @intCast(w);

        // Bring the cursor into view.
        d.top = @min(d.top, count - 1);
        if (d.reveal != .no) {
            const line = d.buf.lineOf(d.main().head);
            const margin: usize = @min(@as(usize, @intCast(a.set.margin)), (rows - 1) / 2);
            const far = line + rows < d.top or line > d.top + 2 * rows;
            const away = line < d.top or line >= d.top + rows;
            if ((d.reveal == .center and away) or far) {
                d.top = line -| rows / 2;
            } else {
                if (line < d.top + margin) d.top = line -| margin;
                if (line + margin >= d.top + rows) d.top = @min(line + margin + 1 - rows, count - 1);
            }
            const col = d.colOf(d.main().head) + d.hintsBefore(d.main().head);
            if (col < d.left) d.left = col -| 8;
            if (col + 2 > d.left + width) d.left = col + 10 - width;
            d.reveal = .no;
        }
        d.left = @min(d.left, beyond);

        const x0 = b.x + a.gutter;
        const shown = @min(rows, count - d.top);
        const lines = alloc.alloc(Line, shown) catch return;
        const current = d.buf.lineOf(d.main().head);
        var state = d.stateAt(d.top);
        const kinds = alloc.alloc(syntax.Kind, doc_mod.lex_limit) catch return;
        var guide_cols: usize = 0;
        for (lines, 0..) |*l, i| {
            const y = b.y + @as(i32, @intCast(i));
            const n = d.top + i;
            if (a.set.numbers != .off) {
                const num = a.print("{d}", .{if (a.set.numbers == .relative and n != current) @max(n, current) - @min(n, current) else n + 1});
                _ = a.put(b.x + 1 + digits - @as(i32, @intCast(num.len)), y, digits, if (n == current) a.th.fg else a.th.number, num);
            }
            l.start = d.buf.lineStart(n);
            l.end = d.lineEnd(n);
            const huge = l.end - l.start > doc_mod.huge_line;
            l.hints = if (huge) &.{} else d.hintsFrom(l.start);
            for (l.hints, 0..) |q, j| if (q.pos > l.end) {
                l.hints = l.hints[0..j];
                break;
            };
            l.from = if (huge) @min(l.start + d.left, l.end) else l.start;
            l.base = if (huge) d.left else 0;
            const size = @min(l.end - l.from, if (huge) width else doc_mod.huge_line);
            l.text = d.buf.read(l.from, alloc.alloc(u8, size) catch return);
            const colored = l.text.len < doc_mod.lex_limit and !huge;
            d.saw(if (colored) colIn(d, l.*, l.end) else l.end - l.start);
            if (colored) state = syntax.line(d.lang, state, l.text, kinds);

            var col = l.base;
            // Tabs are measured without the hints in between.
            var plain = l.base;
            var p: usize = 0;
            var next_hint: usize = 0;
            var last: ?*term.Cell = null;
            while (col < d.left + width) {
                while (next_hint < l.hints.len and l.hints[next_hint].pos <= l.from + p) : (next_hint += 1) {
                    a.drawHint(d, l.hints[next_hint], x0, y, col, width);
                    col += l.hints[next_hint].width;
                    last = null;
                }
                if (p >= l.text.len or col >= d.left + width) break;
                const c = term.decodeChar(l.text[p..]);
                const adv = if (huge) c.len else d.advance(c.cp, plain);
                defer {
                    p += c.len;
                    col += adv;
                    plain += adv;
                }
                if (adv == 0) {
                    if (last) |q| if (c.cp >= 0x300 and c.cp < 0x2000) {
                        q.mark = c.cp;
                    };
                    continue;
                }
                if (col < d.left) continue;
                if (c.cp == ' ' or c.cp == '\t') {
                    if (a.set.whitespace == .never) continue;
                    if (a.set.whitespace == .selection) {
                        const at = l.from + p;
                        for (d.sels.items) |s| {
                            if (at >= s.lo() and at < s.hi()) break;
                        } else continue;
                    }
                    if (a.cell(x0 + @as(i32, @intCast(col - d.left)), y)) |q| q.* = .{ .cp = if (c.cp == ' ') '·' else '→', .style = .{ .fg = a.th.bg.mix(a.th.fg, 0.3) } };
                    continue;
                }
                const odd = c.cp < ' ' or c.cp == 0x7f or c.cp == 0xfffd or (c.cp >= 0x80 and c.cp < 0xa0);
                const cx = x0 + @as(i32, @intCast(col - d.left));
                const kind = if (colored) kinds[p] else .text;
                const style: Style = if (odd) .{ .fg = a.th.faint } else a.codeStyle(kind);
                last = a.cell(cx, y);
                if (last) |q| q.* = .{ .cp = if (odd) '·' else c.cp, .style = style };
                if (term.charWidth(c.cp) == 2 and !odd) {
                    if (col + 1 < d.left + width) {
                        if (a.cell(cx + 1, y)) |q| q.* = .{ .cp = 0, .style = style };
                    } else if (last) |q| {
                        q.cp = ' ';
                    }
                }
            }
            const told = d.diags.items.len > 0 and !huge and a.drawDiags(d, l.*, x0, y, b.x + 1, digits, width);
            if (n == current and !told and !a.passive and !huge and l.end > l.start) {
                const end = colIn(d, l.*, l.end) + hintsAt(l.*, l.end) + 6;
                if (end >= d.left and end < d.left + width) changes.drawBlame(a, d, n, x0 + @as(i32, @intCast(end - d.left)), y, @intCast(d.left + width - end));
            }
            // Indent guides; blank lines continue the ones above.
            var lead: usize = 0;
            var blank = true;
            for (l.text) |c| {
                if (c != ' ' and c != '\t') {
                    blank = false;
                    break;
                }
                lead += d.advance(c, lead);
            }
            if (!blank) guide_cols = lead;
            var g: usize = 0;
            while (a.set.guides and g < guide_cols and !huge) : (g += d.indent) {
                if (g < d.left or g >= d.left + width) continue;
                const cx = x0 + @as(i32, @intCast(g - d.left));
                if (a.t.files) {
                    const r = a.px(.{ .x = cx, .y = y, .w = 1, .h = 1 });
                    const prev = a.layer(.guides).shapes.items;
                    // Join with the line above.
                    for (prev) |*s| {
                        if (s.rect.x == r.x and s.rect.bottom() == r.y) {
                            s.rect.h += r.h;
                            break;
                        }
                    } else a.shape(.guides, .{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, @splat(0), a.th.bg.mix(a.th.fg, 0.16));
                } else if (a.cell(cx, y)) |q| if (q.cp == ' ') {
                    q.* = .{ .cp = '│', .style = .{ .fg = a.th.ghost } };
                };
            }
        }
        if (a.set.ruler > 0 and a.set.ruler >= d.left and a.set.ruler < d.left + width) {
            const r = a.px(.{ .x = x0 + a.set.ruler - @as(i32, @intCast(d.left)), .y = b.y, .w = 1, .h = h });
            if (a.t.graphics) a.shape(.guides, .{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, @splat(0), a.th.bg.mix(a.th.fg, 0.16)) else a.shape(.guides, r, @splat(0), a.th.bg.mix(a.th.fg, 0.07));
        }
        changes.drawMarks(a, d, x0, b.y, shown);
        if (!a.passive) a.highlight(d, lines, x0, b.y, width, current);
        a.drawBar(d, .{ .x = b.x + b.w - map_w - bar_w, .y = b.y, .w = map_w + bar_w, .h = b.h }, map_w, count, rows);
        const past = d.maxLeft(width);
        a.addBar(.{ .of = .code_x }, a.lane(.{ .x = x0, .y = b.y + b.h - 1, .w = w, .h = 1 }), true, d.left, past, @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(width + past)));
    }

    fn drawHint(a: *App, d: *const Doc, h: doc_mod.Hint, x0: i32, y: i32, at: usize, width: usize) void {
        const color = a.th.bg.mix(a.th.fg, 0.4);
        var col = at;
        var i: usize = 0;
        while (i < h.text.len) {
            const c = term.decodeChar(h.text[i..]);
            const w: usize = @intCast(term.charWidth(c.cp));
            if (w > 0 and col >= d.left and col + w <= d.left + width) {
                const x = x0 + @as(i32, @intCast(col - d.left));
                if (a.cell(x, y)) |q| q.* = .{ .cp = c.cp, .style = .{ .fg = color } };
                if (w == 2) if (a.cell(x + 1, y)) |q| {
                    q.* = .{ .cp = 0, .style = .{ .fg = color } };
                };
            }
            col += w;
            i += c.len;
        }
    }

    /// Underline problems on a line and say what the worst one is after it.
    fn drawDiags(a: *App, d: *const Doc, l: Line, x0: i32, y: i32, number_x: i32, digits: i32, width: usize) bool {
        var bad: ?doc_mod.Diag = null;
        for (d.diags.items) |x| {
            if (x.lo > l.end) break;
            if (x.hi < l.start or (x.hi == l.start and x.lo < x.hi)) continue;
            const c0 = @max(textCol(d, l, x.lo), 0) + hintsUpTo(l, x.lo);
            const c1 = @max(colIn(d, l, @min(x.hi, l.end)), c0 + 1);
            for (@max(c0, d.left)..@max(@min(c1, d.left + width), @max(c0, d.left))) |c| if (a.cell(x0 + @as(i32, @intCast(c - d.left)), y)) |q| {
                // Unused code is only dimmed.
                if (x.level == 4) q.style.fg = a.th.bg.mix(q.style.fg, 0.55) else if (q.cp != 0) {
                    if (q.cp == ' ') q.style.fg = a.th.fg;
                    q.style.curl = intel.levelColor(a, x.level);
                }
            };
            // The message belongs to the line it starts on.
            if (x.lo >= l.start and x.level < 4 and (bad == null or x.level < bad.?.level)) bad = x;
        }
        const x = bad orelse return false;
        const color = intel.levelColor(a, x.level);
        if (a.set.numbers != .off and x.level < 3) for (0..@intCast(digits)) |i| if (a.cell(number_x + @as(i32, @intCast(i)), y)) |q| {
            q.style.fg = color;
        };
        if (a.set.inline_errors == .off or (a.set.inline_errors == .errors and x.level > 1)) return false;
        const end = colIn(d, l, l.end) + hintsAt(l, l.end) + 4;
        if (end < d.left or end + 8 > d.left + width) return true;
        const first = x.text[0 .. std.mem.findScalar(u8, x.text, '\n') orelse x.text.len];
        const room: i32 = @intCast(d.left + width - end);
        _ = a.put(x0 + @as(i32, @intCast(end - d.left)), y, room, a.th.bg.mix(color, 0.72), a.print("{s}  {s}", .{ if (x.level == 1) "●" else if (x.level == 2) "▲" else "■", first }));
        return true;
    }
    /// Columns of the hints up to and at `pos`.
    fn hintsUpTo(l: Line, pos: usize) usize {
        var n: usize = 0;
        for (l.hints) |h| {
            if (h.pos > pos) break;
            n += h.width;
        }
        return n;
    }
    fn hintsAt(l: Line, pos: usize) usize {
        var n: usize = 0;
        for (l.hints) |h| if (h.pos == pos) {
            n += h.width;
        };
        return n;
    }

    /// Everything that is painted behind the code.
    fn highlight(a: *App, d: *Doc, lines: []const Line, x0: i32, y0: i32, width: usize, current: usize) void {
        const k = a.u();
        const one = d.sels.items.len == 1 and d.main().empty();
        if (one and a.set.current_line and !std.meta.eql(a.th.line, a.th.bg) and current >= d.top and current < d.top + lines.len) {
            const r = a.px(.{ .x = a.code.x, .y = y0 + @as(i32, @intCast(current - d.top)), .w = a.gutter + @as(i32, @intCast(width)), .h = 1 });
            a.shape(.under, .{ .x = r.x + k, .y = r.y, .w = r.w - k, .h = r.h }, @splat(3 * k), a.th.line);
        }
        if (lines.len == 0) return;
        const lo = lines[0].from;
        const hi = lines[lines.len - 1].end;

        if (a.find_open and a.find_in.buf.items.len > 0) for (lines, 0..) |l, i| {
            var p: usize = 0;
            while (@import("text.zig").find(l.text[p..], a.find_in.buf.items, a.finder.nocase)) |m| {
                const s = l.from + p + m;
                const e = s + a.find_in.buf.items.len;
                p += m + a.find_in.buf.items.len;
                if (a.span(d, l, s, e, x0, y0 + @as(i32, @intCast(i)), width)) |r| a.shape(.under, r, @splat(2 * k), a.th.match);
            }
        };
        // Where else the selected text appears.
        const m0 = d.main();
        const size = m0.hi() - m0.lo();
        if (a.set.occurrences and !a.find_open and d.sels.items.len == 1 and size >= 2 and size <= 100) {
            var tmp: [100]u8 = undefined;
            const want = d.buf.read(m0.lo(), tmp[0..size]);
            if (std.mem.findNone(u8, want, " \t") != null and std.mem.findScalar(u8, want, '\n') == null) for (lines, 0..) |l, i| {
                var p: usize = 0;
                while (std.mem.findPos(u8, l.text, p, want)) |m| {
                    p = m + size;
                    if (l.from + m == m0.lo()) continue;
                    if (a.span(d, l, l.from + m, l.from + m + size, x0, y0 + @as(i32, @intCast(i)), width)) |r| a.shape(.under, r, @splat(2 * k), a.th.bg.mix(a.th.fg, 0.16));
                }
            };
        }
        if (one and a.set.brackets and a.focus == .code) if (d.brackets()) |pair| for (pair) |p| for (lines, 0..) |l, i| if (p >= l.from and p < l.end) {
            if (a.span(d, l, p, p + 1, x0, y0 + @as(i32, @intCast(i)), width)) |r| a.shape(.under, r, @splat(2 * k), a.th.bg.mix(a.th.fg, 0.32));
        };
        for (d.sels.items, 0..) |s, si| {
            if (!s.empty() and s.hi() >= lo and s.lo() <= hi) a.selection(d, s, lines, x0, y0, width);
            // Only where typing goes is there a cursor.
            if (a.focus != .code or s.head < lo or s.head > hi) continue;
            for (lines, 0..) |l, i| {
                if (s.head < l.from or s.head > l.end) continue;
                const col = colIn(d, l, s.head);
                if (col < d.left or col >= d.left + width) break;
                const c = [2]i32{ x0 + @as(i32, @intCast(col - d.left)), y0 + @as(i32, @intCast(i)) };
                if (si == d.primary) {
                    a.cursor = c;
                } else {
                    const r = a.px(.{ .x = c[0], .y = c[1], .w = 1, .h = 1 });
                    a.shape(.under, .{ .x = r.x, .y = r.y, .w = if (a.t.graphics) @max(k, 2) else r.w, .h = r.h }, @splat(0), a.th.cursor);
                }
                break;
            }
        }
    }

    /// Pixels covered by [s, e) on a line, if any are in view.
    fn span(a: *App, d: *const Doc, l: Line, s: usize, e: usize, x0: i32, y: i32, width: usize) ?Rect {
        const c0 = @max(textCol(d, l, s) + hintsUpTo(l, s), d.left);
        const c1 = @min(colIn(d, l, e), d.left + width);
        if (c1 <= c0) return null;
        return a.px(.{ .x = x0 + @as(i32, @intCast(c0 - d.left)), .y = y, .w = @intCast(c1 - c0), .h = 1 });
    }

    fn selection(a: *App, d: *const Doc, s: Sel, lines: []const Line, x0: i32, y0: i32, width: usize) void {
        const rects = a.frame.allocator().alloc(?Rect, lines.len + 2) catch return;
        @memset(rects, null);
        for (lines, 0..) |l, i| {
            if (s.hi() < l.from or s.lo() > l.end) continue;
            const y = y0 + @as(i32, @intCast(i));
            var r = a.span(d, l, @max(s.lo(), l.from), @min(s.hi(), l.end), x0, y, width);
            // Show that the line break is part of it.
            if (s.hi() > l.end) {
                const col = @max(colIn(d, l, l.end), d.left);
                if (col < d.left + width) {
                    const tail = a.px(.{ .x = x0 + @as(i32, @intCast(col - d.left)), .y = y, .w = 1, .h = 1 });
                    if (r) |*q| q.w = tail.x + tail.w * 0.6 - q.x else r = .{ .x = tail.x, .y = tail.y, .w = tail.w * 0.6, .h = tail.h };
                }
            }
            rects[i + 1] = r;
        }
        const q = 3 * a.u();
        for (rects[1 .. rects.len - 1], 1..) |m, i| {
            const r = m orelse continue;
            // Round only the corners that no neighbour covers.
            const up = rects[i - 1];
            const down = rects[i + 1];
            a.shape(.under, r, .{
                if (covers(up, r.x + 1)) 0 else q,
                if (covers(up, r.right() - 1)) 0 else q,
                if (covers(down, r.right() - 1)) 0 else q,
                if (covers(down, r.x + 1)) 0 else q,
            }, a.th.selection);
        }
    }
    fn covers(r: ?Rect, x: f32) bool {
        return if (r) |q| x >= q.x and x <= q.right() else false;
    }

    fn drawBar(a: *App, d: *Doc, b: Box, map_w: i32, count: usize, lines: usize) void {
        const k = a.u();
        const r = a.px(b);
        const rows: f32 = @floatFromInt(b.h);
        const total: f32 = @floatFromInt(count);
        const max: f32 = @floatFromInt(@max(a.maxTop(d), 1));
        const at = @min(@as(f32, @floatFromInt(d.top)) / max, 1);
        if (map_w > 0) {
            const m: Rect = .{ .x = r.x + a.text.cw * 0.5, .y = r.y, .w = @as(f32, @floatFromInt(map_w - 1)) * a.text.cw, .h = r.h };
            a.map = m;
            a.map_pitch = if (a.text.cw >= 14) 5 else 3;
            const fit = @floor(m.h / a.map_pitch);
            a.map_first = if (total <= fit) 0 else @intFromFloat(@round((total - fit + rows / 2) * at));
            const y = m.y + (@as(f32, @floatFromInt(d.top)) - @as(f32, @floatFromInt(a.map_first))) * a.map_pitch;
            const on = a.hovered(.map) or a.drag == .map;
            if (total > rows) a.shape(.thumb, .{ .x = m.x - k, .y = y, .w = m.w + 2 * k, .h = @min(rows * a.map_pitch, m.y + m.h - y) }, @splat(2 * k), a.th.bg.mix(a.th.fg, if (on) 0.2 else 0.12));
            a.hit(.{ .x = b.x, .y = b.y, .w = map_w, .h = b.h }, .map);
        }
        // At the bottom once the last line shows; going on past it needs no bar.
        a.addBar(.{ .of = .code }, a.column(b), false, d.top, count -| lines, @as(f32, @floatFromInt(lines)) / total);
    }

    /// The minimap is its own image, repainted when typing pauses.
    fn drawMap(a: *App) !void {
        a.map_late = false;
        const r = a.map orelse {
            if (a.map_shown) try a.t.removeImage(map_image);
            a.map_shown = false;
            a.map_hash = 0;
            return;
        };
        const d = a.doc().?;
        var h: std.hash.Wyhash = .init(0);
        for ([_]u64{ @intFromPtr(d), d.version, a.map_first, d.buf.lineCount(), @intFromFloat(r.x), @intFromFloat(r.w), @intFromFloat(r.h) }) |v| h.update(std.mem.asBytes(&v));
        const hash = h.final();
        if (hash == a.map_hash and !a.force) return;
        const typing = a.focus == .code and a.map_shown and a.drag == .none and a.t.now() - a.last_input < 35;
        if (typing and !a.force) {
            a.map_late = true;
            return;
        }
        a.map_hash = hash;
        a.map_shown = true;
        try a.paint.reset(@intFromFloat(r.w), @intFromFloat(r.h));
        const pitch: usize = @intFromFloat(a.map_pitch);
        const wide: usize = if (a.t.cw >= 14) 2 else 1;
        const cols = a.paint.w / wide;
        var state = d.stateAt(a.map_first);
        var buf: [doc_mod.lex_limit]u8 = undefined;
        var kinds: [doc_mod.lex_limit]syntax.Kind = undefined;
        const n = @min(a.paint.h / pitch, d.buf.lineCount() -| a.map_first);
        for (0..n) |i| {
            const s = d.lineHead(a.map_first + i, &buf);
            if (s.len < buf.len) state = syntax.line(d.lang, state, s, &kinds) else @memset(&kinds, .text);
            var col: usize = 0;
            for (s, 0..) |c, j| {
                if (col >= cols) break;
                if (c & 0xc0 == 0x80) continue;
                if (c > ' ') {
                    const color = a.th.kinds[@backingInt(kinds[j])].alpha(if (c == '.' or c == ',' or c == '-' or c == '_') 0.3 else 0.62);
                    for (0..pitch - 1 - (pitch - 1) / 3) |y| @memset(a.paint.px[(i * pitch + y) * a.paint.w + col * wide ..][0..wide], color);
                }
                col += if (c == '\t') d.indent - col % d.indent else 1;
            }
        }
        try a.t.image(map_image, -44, @round(r.x), r.y, &a.paint);
    }

    fn drawFind(a: *App, body: Box) void {
        const w = @min(body.w - 4, 58);
        if (w < 30) return;
        const b: Box = .{ .x = body.x + body.w - w - 2, .y = body.y, .w = w, .h = if (a.replacing) 4 else 3 };
        a.popup(b);
        const f = a.th;
        const info_w: i32 = 17;
        const in: Box = .{ .x = b.x + 2, .y = b.y + 1, .w = w - info_w - 13, .h = 1 };
        a.field(.pop, in, &a.find_in, a.focus == .find, "Find");
        a.hit(in, .find_field);
        const d = a.doc().?;
        const n = a.finder.count();
        const s = if (a.find_in.buf.items.len == 0)
            ""
        else if (!a.finder.fresh(d))
            "changed"
        else if (a.finder.scanning())
            a.print("{d}… {d}%", .{ n, 100 * (if (a.finder.phase == .after) a.finder.pos - a.finder.origin else d.buf.len() - a.finder.origin + a.finder.pos) / @max(d.buf.len(), 1) })
        else if (a.finder.full)
            "over 5 million"
        else if (n == 0)
            "no matches"
        else if (a.finder.rank(d.main().lo())) |i|
            a.print("{d} of {d}", .{ i, n })
        else
            a.print("{d} found", .{n});
        _ = a.put(in.x + in.w + 1, in.y, info_w, if (n == 0 and !a.finder.scanning()) f.warn else f.dim, s);
        const bx = b.x + b.w - 11;
        const buttons = [_]struct { gui.Sym, []const u8, Act }{ .{ .arrow_up, "↑", .{ .cmd = .find_prev } }, .{ .arrow_down, "↓", .{ .cmd = .find_next } }, .{ .close, "×", .close_find } };
        for (buttons, 0..) |x, i| {
            const at = bx + @as(i32, @intCast(i)) * 3;
            a.sym(.ctl, at, in.y, x[0], if (a.hovered(x[2])) f.fg else f.dim, x[1]);
            a.hit(.{ .x = at, .y = in.y, .w = 3, .h = 1 }, x[2]);
        }
        if (!a.replacing) return;
        const rep: Box = .{ .x = in.x, .y = in.y + 1, .w = in.w, .h = 1 };
        a.field(.pop, rep, &a.replace_in, a.focus == .replace, "Replace with");
        a.hit(rep, .replace_field);
        _ = a.put(rep.x + rep.w + 1, rep.y, 9, if (a.hovered(.replace_one)) f.fg else f.dim, "Replace");
        a.hit(.{ .x = rep.x + rep.w + 1, .y = rep.y, .w = 8, .h = 1 }, .replace_one);
        _ = a.put(rep.x + rep.w + 10, rep.y, 12, if (a.hovered(.replace_all)) f.fg else f.dim, "Replace all");
        a.hit(.{ .x = rep.x + rep.w + 10, .y = rep.y, .w = 11, .h = 1 }, .replace_all);
    }

    /// The buttons for the sidebar, on the side where that is. Returns the
    /// columns used.
    fn drawPanels(a: *App, b: Box) i32 {
        const right = a.set.side_right;
        const git_on = a.set.git and a.git.state == .ready;
        const w: i32 = if (git_on) 16 else 12;
        var x = if (right) b.x + b.w - w else b.x;
        a.symButton(.under, x, b.y, .tree, a.set.side_open and a.side == .files, .{ .side = .files }, "F");
        x += 4;
        if (git_on) {
            a.symButton(.under, x, b.y, .compare, a.set.side_open and a.side == .git, .{ .side = .git }, "G");
            x += 4;
        }
        a.symButton(.under, x, b.y, if (right) .panel_left else .panel_right, false, .{ .cmd = .side_flip }, "⇄");
        x += 4;
        a.symButton(.under, x, b.y, .gear, false, .{ .cmd = .settings }, "≡");
        return w;
    }

    /// The language servers' button and the problems in this file. Returns
    /// the columns used.
    fn drawServers(a: *App, x0: i32, y: i32) i32 {
        const f = a.th;
        if (!a.set.lsp or a.intel.client.servers.items.len == 0) return 0;
        const at: Box = .{ .x = x0, .y = y, .w = 4, .h = 1 };
        const over = a.hovered(.{ .intel = .servers }) or a.intel.menu;
        if (over) a.shape(.under, a.px(at).inset(1), @splat(3 * a.u()), f.bg.mix(f.fg, 0.12));
        a.hit(at, .{ .intel = .servers });
        a.sym(.under, x0 + 1, y, .bolt, intel.buttonColor(a), "LS");
        const d = a.file() orelse return 5;
        if (d.servers[0] == null and d.servers[1] == null and !notebook.served(d)) return 5;
        const n = intel.countOf(d);
        const from = x0 + 5;
        var x = from;
        const ink = if (a.hovered(.{ .intel = .problems })) f.fg else f.dim;
        if (n[0] + n[1] == 0) {
            a.sym(.under, x, y, .check, ink, "✓");
            x += 3;
        } else for (n, 0..) |count, i| if (count > 0) {
            a.sym(.under, x, y, if (i == 0) .failure else .warning, intel.levelColor(a, @intCast(i + 1)), if (i == 0) "●" else "▲");
            x += 3;
            x += a.put(x, y, 6, ink, a.print("{d}", .{count})) + 1;
        };
        a.hit(.{ .x = from, .y = y, .w = x - from, .h = 1 }, .{ .intel = .problems });
        return x - x0;
    }

    fn drawStatus(a: *App, b: Box) void {
        const f = a.th;
        a.shape(.under, .{ .x = 0, .y = a.px(b).y, .w = a.toEdge(b).w, .h = 1 }, @splat(0), f.border);
        var right = b.x + b.w - 2;
        var left = b.x;
        const used = a.drawPanels(b);
        if (a.set.side_right) right -= used else left += used;
        a.symButton(.under, left, b.y, .search, false, .{ .cmd = .grep }, "/");
        left += 4;
        left += a.drawServers(left, b.y) + 1;
        left += changes.drawBranch(a, left, b.y);
        const d = a.file() orelse {
            if (a.msg_len > 0) _ = a.put(left, b.y, b.w - left - 2, if (a.msg_bad) f.warn else f.fg, a.msg[0..a.msg_len]);
            return;
        };
        const size = d.buf.len();
        const parts = [_][]const u8{
            if (d.image != null) "PNG" else if (d.view == .preview) "Preview" else if (d.binary) "Binary" else if (d.view == .notebook) "Notebook" else if (d.view == .table) "Table" else d.lang.name,
            if (d.image != null or d.binary or d.view == .notebook or d.view == .table or d.view == .preview) "" else if (d.tabs) "Tabs" else a.print("{d} spaces", .{d.indent}),
            if (d.crlf and d.image == null and !d.binary) "CRLF" else "",
            if (size >= 1 << 30) a.print("{d:.1} GB", .{@as(f64, @floatFromInt(size)) / (1 << 30)}) else if (size >= 1 << 20) a.print("{d:.1} MB", .{@as(f64, @floatFromInt(size)) / (1 << 20)}) else a.print("{d:.1} KB", .{@as(f64, @floatFromInt(size)) / 1024}),
            if (d.image != null or d.view == .notebook or d.binary) "" else if (d.buf.indexing()) a.print("counting lines {d:.0}%", .{d.buf.indexed() * 100}) else a.print("{d} lines", .{d.buf.lineCount()}),
            if (d.sels.items.len > 1) a.print("{d} cursors", .{d.sels.items.len}) else if (!d.main().empty()) a.print("{d} selected", .{d.main().hi() - d.main().lo()}) else "",
            if (d.image != null or d.view == .preview) "" else if (d.view == .table) table.where(a, d) else if (d.view == .notebook) notebook.describe(a, d) else a.print("{d}:{d}", .{ d.buf.lineOf(d.main().head) + 1, d.colOf(d.main().head) + 1 }),
        };
        for (parts, 0..) |s, i| {
            if (s.len == 0) continue;
            const n = term.width(s);
            if (right - n < left + 22) break;
            const go: ?Cmd = if (d.image != null) null else if (i == 1) .settings else if (i == 6 and d.view != .notebook) .goto else null;
            const at: Box = .{ .x = right - n - 1, .y = b.y, .w = n + 2, .h = 1 };
            if (go) |c| a.hit(at, .{ .cmd = c });
            _ = a.put(right - n, b.y, n, if (go != null and a.hovered(.{ .cmd = go.? })) f.fg else f.dim, s);
            right -= n + 3;
        }
        const room = right - left;
        if (a.msg_len > 0) {
            _ = a.put(left, b.y, room, if (a.msg_bad) f.warn else f.fg, a.msg[0..a.msg_len]);
        } else if (d.job) |j| {
            _ = a.put(left, b.y, room, f.fg, a.print("Saving {s} {d}%", .{ d.name(), 100 * j.written.load(.monotonic) / @max(j.total, 1) }));
        } else {
            const p = if (d.path) |p| files.relative(a.root, p) orelse p else d.name();
            _ = a.put(left, b.y, room, f.dim, if (d.damaged()) "This file was cut short on disk; missing parts show as dots" else p);
        }
    }

    fn drawPicker(a: *App, cols: i32, rows: i32) void {
        const f = a.th;
        const k = a.u();
        const w = @min(cols - 4, @as(i32, if (a.mode == .grep or a.mode == .places) 110 else if (a.mode == .goto) 40 else 76));
        const total: i32 = @intCast(@min(a.items.items.len, 1000));
        const h = if (a.mode == .goto) 0 else @max(@min(total, @min(rows - 8, 16)), 1);
        const b: Box = .{ .x = @divFloor(cols - w, 2), .y = @min(@divFloor(rows, 7) + 1, 5), .w = w, .h = h + 3 + @as(i32, if (h > 0) 1 else 0) };
        a.popup(b);
        a.field(.pop, .{ .x = b.x + 2, .y = b.y + 1, .w = w - 4, .h = 1 }, &a.pick_in, true, switch (a.mode) {
            .files => "Open a file by name",
            .commands => "Run a command",
            .grep => "Search in all files",
            .goto => "Line, or line:column",
            .projects => "Open a project by name, or type a path like ~/dev",
            .places => a.intel.title,
            .branches => "Switch to a branch, or type a new name",
        });
        if (h == 0) return;
        const vis: usize = @intCast(h);
        if (a.item < a.item_top) a.item_top = a.item;
        if (a.item >= a.item_top + vis) a.item_top = a.item + 1 - vis;
        if (total == 0) {
            const s = switch (a.mode) {
                .grep => if (a.pick_in.buf.items.len < 2) "Type at least two characters" else if (a.grep != null and !a.grep.?.done.load(.acquire)) "Searching…" else "No matches",
                .files => if (!a.walker.?.done.load(.acquire)) "Looking for files…" else "No matching files",
                else => "No matches",
            };
            _ = a.put(b.x + 3, b.y + 3, w - 6, f.faint, s);
            return;
        }
        for (a.item_top..@min(a.items.items.len, a.item_top + vis), 0..) |i, row| {
            const at: Box = .{ .x = b.x + 2, .y = b.y + 3 + @as(i32, @intCast(row)), .w = w - 4, .h = 1 };
            const on = i == a.item;
            if (on or a.hovered(.{ .item = i })) a.shape(.pop, a.px(at), @splat(3 * k), if (on) f.pop.mix(f.accent, 0.36) else f.pop.mix(f.fg, 0.07));
            a.hit(at, .{ .item = i });
            const index = a.items.items[i].index;
            const x = at.x + 1;
            const room = at.w - 2;
            switch (a.mode) {
                .goto => {},
                .commands => {
                    const c = commands[index];
                    _ = a.put(x, at.y, room, if (on) f.fg else f.dim, c.title);
                    const s = a.keyName(c.cmd);
                    _ = a.put(at.x + at.w - 1 - term.width(s), at.y, 24, if (on) f.dim else f.faint, s);
                },
                .files => {
                    const p = a.walker.?.found.slice()[index];
                    var n: i32 = 0;
                    if (a.showIcons()) {
                        a.icon(.pop, x, at.y, std.fs.path.basename(p), null, false);
                        n = 3;
                    }
                    n += a.put(x + n, at.y, room - n, if (on) f.fg else f.dim, std.fs.path.basename(p));
                    if (std.fs.path.dirname(p)) |dir| if (room - n > 6) {
                        _ = a.put(x + n + 2, at.y, room - n - 2, if (on) f.dim else f.faint, dir);
                    };
                },
                .projects => {
                    const p = a.places.items[index];
                    var n: i32 = 0;
                    if (a.showIcons()) {
                        a.icon(.pop, x, at.y, std.fs.path.basename(p), false, index >= a.recent);
                        n = 3;
                    }
                    n += a.put(x + n, at.y, room - n, if (on) f.fg else f.dim, std.fs.path.basename(p));
                    const tag: i32 = if (index < a.recent) 7 else 0;
                    if (std.fs.path.dirname(p)) |dir| if (room - n - tag > 8) {
                        _ = a.put(x + n + 2, at.y, room - n - tag - 3, if (on) f.dim else f.faint, a.short(dir));
                    };
                    if (tag > 0) _ = a.put(at.x + at.w - 7, at.y, 6, if (on) f.dim else f.faint, "recent");
                },
                .branches => {
                    const list = a.git.branches.items;
                    if (index >= list.len) {
                        _ = a.put(x, at.y, room, if (on) f.fg else f.dim, a.print("Create branch “{s}”", .{a.pick_in.buf.items}));
                    } else {
                        const here = std.mem.eql(u8, list[index], a.git.branch);
                        _ = a.put(x, at.y, room - 8, if (on or here) f.fg else f.dim, list[index]);
                        if (here) _ = a.put(at.x + at.w - 8, at.y, 7, f.accent, "current");
                    }
                },
                .places => {
                    const m = a.intel.places.items[index];
                    const where = a.print("{s}:{d}", .{ files.relative(a.root, m.path) orelse a.short(m.path), m.line + 1 });
                    const ww = @min(term.width(where), @divFloor(room, 2));
                    _ = a.put(at.x + at.w - 1 - ww, at.y, ww, if (on) f.dim else f.faint, where);
                    var n: i32 = 0;
                    if (m.level > 0) {
                        a.sym(.ctl, x, at.y, if (m.level == 1) .failure else if (m.level == 2) .warning else .info, intel.levelColor(a, m.level), if (m.level == 1) "●" else if (m.level == 2) "▲" else "■");
                        n = 3;
                    }
                    _ = a.put(x + n, at.y, room - ww - 2 - n, if (on) f.fg else f.dim, m.text);
                },
                .grep => {
                    const m = a.grep.?.found.slice()[index];
                    const where = a.print("{s}:{d}", .{ m.path, m.line + 1 });
                    const ww = @min(term.width(where), @divFloor(room, 2));
                    _ = a.put(at.x + at.w - 1 - ww, at.y, ww, if (on) f.dim else f.faint, where);
                    _ = a.put(x, at.y, room - ww - 2, if (on) f.fg else f.dim, m.text);
                    // Underline the hit inside the line.
                    if (@import("text.zig").find(m.text, a.pick_in.buf.items, a.finder.ignores(a.pick_in.buf.items))) |p| {
                        const from = term.width(m.text[0..p]);
                        var c = from;
                        while (c < from + term.width(a.pick_in.buf.items) and c < room - ww - 3) : (c += 1) if (a.cell(x + c, at.y)) |q| {
                            q.style.fg = f.accent.mix(f.fg, 0.25);
                            q.style.bold = true;
                        };
                    }
                },
            }
        }
        const n = a.items.items.len;
        const large = if (a.mode == .grep and a.grep != null) a.grep.?.large.load(.monotonic) else 0;
        const s = a.print("{s}{s}", .{ if (large > 0) a.print("{d} file{s} over 16 MB not searched   ", .{ large, if (large == 1) "" else "s" }) else "", if (a.mode == .grep and n == 5000) "first 5000" else a.print("{d}", .{n}) });
        if (n > vis or large > 0) _ = a.put(b.x + b.w - 3 - term.width(s), b.y + 2, b.w - 6, f.faint, s);
    }

    fn drawPrompt(a: *App, cols: i32, rows: i32) void {
        const f = a.th;
        const title_of = if (a.asked()) |d| d.name() else "";
        const Choice = struct { u8, []const u8, []const u8 };
        var n: usize = 0;
        for (a.docs.items) |x| n += @intFromBool(x.dirty());
        const next = if (a.then_root) |x| std.fs.path.basename(x) else "";
        const title, const choices: []const Choice = switch (a.prompt) {
            .close => .{ a.print("Save changes to {s}?", .{title_of}), &.{ .{ 's', "S", "Save" }, .{ 'd', "D", "Discard" }, .{ 27, "Esc", "Cancel" } } },
            .quit => .{ if (next.len > 0) a.print("Save changes before opening {s}?", .{next}) else if (n == 1) "One file has unsaved changes" else a.print("{d} files have unsaved changes", .{n}), &.{ .{ 's', "S", "Save all" }, .{ 'd', "D", "Discard" }, .{ 27, "Esc", "Cancel" } } },
            .overwrite => .{ a.print("{s} is different on disk", .{title_of}), &.{ .{ 'o', "O", "Overwrite" }, .{ 'r', "R", "Use the disk version" }, .{ 27, "Esc", "Cancel" } } },
            .replace => .{ a.print("{s} is there already", .{std.fs.path.basename(a.prompt_path)}), &.{ .{ 'o', "O", "Replace it" }, .{ 27, "Esc", "Cancel" } } },
            .save_as => .{ "Save as", &.{ .{ '\r', "Enter", "Save" }, .{ 27, "Esc", "Cancel" } } },
            .discard => .{ a.print("{s} {s}?", .{ if (a.changes.victim_new) "Move to trash:" else "Throw away all changes in", std.fs.path.basename(a.changes.victim) }), if (a.changes.victim_new) &.{ .{ 'd', "D", "Move to trash" }, .{ 27, "Esc", "Cancel" } } else &.{ .{ 'd', "D", "Throw away" }, .{ 27, "Esc", "Cancel" } } },
            .new_file, .new_folder => .{ a.print("New {s} in {s}", .{ if (a.prompt == .new_file) "file" else "folder", std.fs.path.basename(a.menu.path) }), &.{ .{ '\r', "Enter", "Create" }, .{ 27, "Esc", "Cancel" } } },
            .move => .{ a.print("Rename {s}", .{std.fs.path.basename(a.menu.path)}), &.{ .{ '\r', "Enter", "Rename" }, .{ 27, "Esc", "Cancel" } } },
            .trash => .{ a.print("Move {s} to the trash?", .{std.fs.path.basename(a.menu.path)}), &.{ .{ 'd', "D", "Move to trash" }, .{ 27, "Esc", "Cancel" } } },
            .rename => .{ "Rename everywhere", &.{ .{ '\r', "Enter", "Rename" }, .{ 27, "Esc", "Cancel" } } },
        };
        const w = @min(cols - 4, 60);
        const with_field = a.hasField();
        const b: Box = .{ .x = @divFloor(cols - w, 2), .y = @divFloor(rows, 4), .w = w, .h = if (with_field) 7 else 5 };
        a.popup(b);
        _ = a.t.put(b.x + 3, b.y + 1, w - 6, .{ .fg = f.fg, .bold = true }, title);
        if (with_field) a.field(.pop, .{ .x = b.x + 2, .y = b.y + 3, .w = w - 4, .h = 1 }, &a.prompt_in, true, if (a.prompt == .save_as) "Path in this project, or a full path" else if (a.prompt == .new_file) "Name, or folder/name" else "New name");
        var x = b.x + 3;
        const y = b.y + b.h - 2;
        for (choices) |c| {
            const cw = term.width(c[1]) + 1 + term.width(c[2]);
            const at: Box = .{ .x = x - 1, .y = y, .w = cw + 2, .h = 1 };
            if (a.hovered(.{ .choice = c[0] })) a.shape(.pop, a.px(at), @splat(3 * a.u()), f.pop.mix(f.fg, 0.14));
            const m = a.t.put(x, y, 10, .{ .fg = f.accent, .bold = true }, c[1]);
            _ = a.put(x + m + 1, y, 30, f.dim, c[2]);
            a.hit(at, .{ .choice = c[0] });
            x += cw + 3;
        }
    }
};
