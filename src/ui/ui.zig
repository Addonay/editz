//! The editor: what it holds, and the loop that runs it. What it shows is
//! cells of text with pictures below and above them. What the window does is
//! in the files beside this one, listed at the end of `App`.
const log = @import("../log.zig");
const std = @import("std");
const terminal = @import("../project/terminal.zig");
const own_window = @import("window.zig");
const links = @import("../lsp/links.zig");
const updates = @import("../update.zig");
const view = @import("../preview/view.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const term = @import("../screen/term.zig");
const bidi = @import("../text/bidi.zig");
const canvas = @import("../screen/canvas.zig");
const syntax = @import("../syntax/syntax.zig");
const files = @import("../project/files.zig");
const doc_mod = @import("../text/doc.zig");
const moving = @import("../project/moving.zig");
const panes = @import("panes.zig");
const folding = @import("../text/rows.zig");
const Doc = doc_mod.Doc;
const Sel = doc_mod.Sel;
const Finder = @import("../text/finder.zig").Finder;
const search = @import("search.zig");
const picker = @import("picker.zig");
const keymap = @import("keymap.zig");
const hunt = @import("hunt.zig");
const runner = @import("../project/run.zig");
const theme = @import("../screen/theme.zig");
const Theme = theme.Theme;
const settings = @import("../settings/settings.zig");
const Settings = settings.Settings;
const Bind = settings.Bind;
const bindName = settings.bindName;
const projects = @import("../project/projects.zig");
const panel = @import("../settings/panel.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const icons = @import("../screen/icons.zig");
const pages = @import("../preview/page.zig");
const pdf = @import("../preview/pdf.zig");
const pictures = @import("../preview/pictures.zig");
const intel = @import("../lsp/intel.zig");
const git = @import("../git/git.zig");
const changes = @import("../git/changes.zig");
const notebook = @import("../notebook/notebook.zig");
const table = @import("../preview/table.zig");
const menu = @import("menu.zig");
const home = @import("home.zig");
const Color = canvas.Color;
const Rect = canvas.Rect;
const bars = @import("bars.zig");
const marks = @import("marks.zig");
const Style = term.Style;
const key = term.key;

pub const Cmd = @import("commands.zig").Cmd;
pub const commands = @import("commands.zig").commands;
pub const titleOf = @import("commands.zig").titleOf;
pub const Input = @import("input.zig").Input;

// ---- pieces ----------------------------------------------------------------

pub const Box = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
};

pub const Act = union(enum) { block, home: usize, tab: usize, tab_close: usize, row: usize, side_head, side_edge, code, map, bar: BarId, item: usize, find_field, replace_field, find: search.Act, pick: picker.Act, run: runner.Act, terminal: terminal.Act, cmd: Cmd, crease: usize, unfold: usize, replace_one, replace_all, close_find, choice: u8, panel: panel.Act, intel: intel.Act, side: Side, name_field, git: changes.Act, table: table.Act, note: notebook.Act, page: pages.Act, keys: keymap.Act, hunt: hunt.Act, menu: menu.Act, update: updates.Act, divider: panes.Edge };
const Hit = struct { r: Rect, act: Act, pane: ?*panes.Pane = null };

pub const Layer = struct {
    id: u32,
    z: i32,
    shapes: std.ArrayList(canvas.Shape) = .empty,
    pics: std.ArrayList(Pic) = .empty,
};
pub const LayerName = enum { card, tree, tabs, guides, under, thumb, pop, ctl };
/// A picture beside the text; the pixels belong to the icon cache.
const Pic = struct { at: *const canvas.Canvas, x: f32, y: f32, clip: Rect };
/// Cells for code in a size or font of its own, drawn as one picture per line.
pub const Grid = struct {
    /// Used in this frame.
    open: bool = false,
    cols: i32 = 0,
    rows: i32 = 0,
    size: f32 = 0,
    /// What it is written in, upright and slanted.
    faces: [2]gui.FaceName = .{ .code, .italic },
    cells: std.ArrayList(term.Cell) = .empty,
    /// Pictures by what is in them.
    strips: std.AutoHashMapUnmanaged(u64, Strip) = .empty,
    /// The two pictures that each row shows, 0 for none.
    shown: std.ArrayList(u32) = .empty,
    at: [2]f32 = .{ -1, -1 },
    /// Columns that are pictures of their own, as the others move sideways.
    split: i32 = 0,
    moved: [4]f32 = @splat(0),
    /// The part of the window that `shown` was placed in.
    within: Rect = canvas.everywhere,
    frame: u32 = 0,
    paint: canvas.Canvas,

    const Strip = struct { id: u32, frame: u32 };

    pub fn cell(g: *Grid, x: i32, y: i32) ?*term.Cell {
        if (x < 0 or y < 0 or x >= g.cols or y >= g.rows) return null;
        return &g.cells.items[@intCast(y * g.cols + x)];
    }
    pub fn line(g: *const Grid, y: i32) []const term.Cell {
        const cols: usize = @intCast(@max(g.cols, 0));
        if (y < 0 or y >= g.rows) return &.{};
        const from = @as(usize, @intCast(y)) * cols;
        return if (from + cols <= g.cells.items.len) g.cells.items[from..][0..cols] else &.{};
    }
    /// Where a cell shows, or the gap before it.
    pub fn across(g: *const Grid, x: i32, y: i32, gap: bool) i32 {
        const cells = g.line(y);
        if (x < 0 or x > cells.len) return x;
        const at: usize = @intCast(x);
        return @intCast(if (gap) bidi.gap(cells, at) else bidi.seen(cells, at));
    }
};
/// Where code is on screen, and the size of its cells.
pub const Metrics = struct {
    x: f32 = 0,
    y: f32 = 0,
    cw: f32 = 1,
    ch: f32 = 1,
    /// Pixels by which the columns from `from` on are further left, up to
    /// `edge`. The ones before that are numbers, which stay.
    slide: f32 = 0,
    from: i32 = 0,
    edge: f32 = 0,
    /// The same for the rows below the first, which is the head of a table.
    drop: f32 = 0,

    /// Where a column of the text begins.
    pub fn at(m: Metrics, col: i32) f32 {
        return m.x + @as(f32, @floatFromInt(col)) * m.cw - m.slide;
    }
};

/// Pictures of a view have its number added, which is at most 20.
pub const map_image = 20;
pub const picture_image = 45;

const Side = enum { files, git };
/// A name being typed in the sidebar, for a new file or an old one.
const Naming = struct { kind: PromptKind, dir: bool, seen: bool = false };
pub const PromptKind = enum { close, quit, save_as, overwrite, replace, rename, discard, new_file, new_folder, move, trash, drop_stash };

/// What a scrollbar moves. `i` is the cell of a notebook.
pub const BarId = struct {
    of: enum { code, code_x, table, table_x, changes, changes_x, page, page_x, note, cell_x, out_x, tree, tree_x, git, settings, choices, run, terminal, keymap, hunt },
    i: usize = 0,
    /// The view it is in.
    pane: u32 = 0,
};
pub const Bar = struct { id: BarId, track: Rect, thumb: Rect, max: f32, across: bool };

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
    icon_preview: ?[]const u8 = null,
    /// The desktop is set to dark.
    desk_dark: bool = true,
    panel: panel.State = .{},
    g: gui.Gui,
    /// The view that is in use; while others are drawn, the one of those.
    p: *panes.Pane,
    /// All of them, as rows and columns, and in reading order.
    top: panes.Node,
    views: std.ArrayList(*panes.Pane) = .empty,
    last_axis: u32 = 0,
    last_strip: u32 = 100,
    /// Pictures of views that are gone.
    dead: std.ArrayList(u32) = .empty,
    /// The view that is being drawn, null for everything around them.
    drawing: ?*panes.Pane = null,
    hover_in: ?*panes.Pane = null,
    divider: panes.Edge = .{ .axis = 0, .i = 0 },
    /// A tab or a file on its way somewhere.
    carry: ?panes.Carry = null,
    moving: moving.State = .{},
    /// The next file is only looked at.
    glancing: bool = false,
    /// The file from the sidebar that is on its way.
    carried: []u8 = "",
    /// Drawing goes to the grid of `p` instead of the terminal.
    /// The code being drawn is a cell that is not being edited.
    passive: bool = false,
    /// The cursor that was set before the code was drawn.
    outside: ?[2]i32 = null,
    in_grid: bool = false,
    note_view: notebook.View = .{},
    pics: pictures.Store,
    menu: menu.State = .{},
    intel: intel.State,
    zeta: @import("../zeta/zeta.zig").State = .{},
    follow: @import("follow.zig").State = .{},
    splices: @import("splice.zig").State = .{},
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
    /// How many pixels of that row are out of view.
    row_slip: f32 = 0,
    /// How many pixels of the rows are left of the sidebar, and how many can be.
    row_left: f32 = 0,
    row_past: f32 = 0,
    /// How many rows there are below the first, and how many have room.
    row_seen: [2]usize = .{ 0, 0 },
    /// Where the list in the sidebar is.
    side_list: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// False asks the sidebar to scroll to `row`.
    saw_row: bool = true,
    walker: ?*files.Walker = null,

    /// Every open file; which tabs they have is up to the views.
    docs: std.ArrayList(*Doc) = .empty,
    side: Side = .files,
    naming: ?Naming = null,
    name_in: Input = .{},
    turn: u64 = 1,
    focus: enum { code, tree, name, git, message, find, replace, pick, prompt, settings, terminal } = .code,

    find_in: Input = .{},
    replace_in: Input = .{},
    finder: Finder,
    search: search.State = .{},
    pick: picker.State,
    keymap: keymap.State = .{},
    hunt: hunt.State,
    home: home.State = .{},
    run: runner.State,
    shell: terminal.State = .{},
    /// What has the whole window to itself.
    filled: enum { none, view, terminal } = .none,
    /// A jump that waits for the scan to get there.
    want: enum { none, first, next, prev } = .none,
    scan: []u8,

    mode: picker.Mode = .files,
    pick_in: Input = .{},
    items: std.ArrayList(picker.Item) = .empty,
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
    calls: @import("calls.zig").State = .{},
    /// Only here for a file: its folder is not a project that was opened.
    lone: bool = false,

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
    /// Shapes and symbols stay inside of this.
    bounds: Rect = canvas.everywhere,
    /// What still moves by itself.
    glide: bars.Glide = .{},
    /// Forget what the terminal shows, after a resize.
    force: bool = true,

    hits: std.ArrayList(Hit) = .empty,
    hover: ?Act = null,
    drag: enum { none, select, words, lines, edge, side, map, bar, slider, divider, carry, run_edge, run_text, terminal, terminal_edge, block, page } = .none,
    drag_from: Sel = .at(0),
    /// The row and the column where a block begins.
    block_from: struct { pos: usize = 0, x: isize = 0 } = .{},
    grip: f32 = 0,
    mouse: struct { x: f32 = 0, y: f32 = 0 } = .{},
    /// The mouse is beside the text, where blocks can be folded.
    over_gutter: bool = false,
    /// Ctrl+K was pressed and another key is to follow.
    chord: bool = false,
    /// The mouse was used, so its place is known.
    moused: bool = false,
    /// The mouse was used after the keyboard.
    pointing: bool = false,
    /// The row below the sidebar.
    side_end: i32 = 0,
    ctrl: bool = false,
    click: struct { at: i64 = 0, x: i32 = 0, y: i32 = 0, n: u32 = 0 } = .{},
    bars: std.ArrayList(Bar) = .empty,
    /// The scrollbar being dragged.
    held: BarId = .{ .of = .code },
    cursor: ?[2]i32 = null,
    last_disk: i64 = 0,
    last_input: i64 = 0,
    last_draw: i64 = 0,
    /// Go here once enough lines are known.
    goto_line: ?struct { doc: *Doc, line: usize, col: usize, from: usize, version: u64 } = null,
    /// Every file is being saved, also after a question about one.
    all: bool = false,
    quit: bool = false,
    /// Start again after quitting, with the same files.
    reloading: bool = false,
    update: updates.State = .{},

    pub fn init(io: Io, gpa: Allocator, t: *term.Term, env: *const std.process.Environ.Map, root: []const u8, state_dir: ?[]const u8, settings_path: ?[]const u8) !App {
        const first = try panes.create(gpa, 1);
        var a: App = .{
            .p = first,
            .top = .{ .pane = first },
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
            .pics = .{ .gpa = gpa, .io = io },
            .g = .init(gpa),
            .git = try .init(gpa, io, env, root, -1),
            .intel = .{ .client = .init(gpa, io, env, root), .place_arena = .init(gpa) },
            .finder = .init(gpa),
            .pick = .init(gpa),
            .hunt = .init(gpa),
            .run = .init(gpa),
            .scan = try gpa.alloc(u8, 256 * 1024),
        };
        try a.views.append(gpa, first);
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
        a.desk_dark = a.deskDark();
        const found = a.store.load(&a.set) catch |e| blk: {
            a.say(true, "Settings not used, the file has a mistake: {s}", .{@errorName(e)});
            break :blk true;
        };
        if (!found) a.oldLayout();
        a.tree.hidden = a.set.hidden;
        _ = try a.tree.refresh();
        a.row = a.tree.rows.len;
        try a.apply();
        updates.begin(&a);
        return a;
    }

    pub fn deinit(a: *App) void {
        a.calls.end(a);
        moving.settle(a);
        a.moving.deinit(a.gpa);
        a.update.deinit();
        a.remember();
        if (a.store.unsaved(a.set)) a.store.save(a.set) catch {}; // nobody is left to tell
        a.store.deinit();
        a.theme_arena.deinit();
        a.place_arena.deinit();
        a.panel.deinit(a.gpa);
        a.g.deinit();
        a.pics.deinit();
        panes.destroyTree(a.gpa, a.top);
        a.views.deinit(a.gpa);
        a.dead.deinit(a.gpa);
        a.gpa.free(a.carried);
        a.gpa.free(a.menu.path);
        a.gpa.free(a.prompt_path);
        a.note_view.shown.deinit(a.gpa);
        a.note_view.next.deinit(a.gpa);
        a.t.wake = -1;
        a.git.deinit();
        a.changes.deinit(a.gpa);
        a.zeta.deinit(a.gpa);
        a.follow.names.deinit(a.gpa);
        a.intel.deinit(a.gpa);
        for (a.closed.items) |x| a.gpa.free(x);
        a.closed.deinit(a.gpa);
        defer if (a.root_own) |x| a.gpa.free(x);
        if (a.then_root) |x| a.gpa.free(x);
        for (a.docs.items) |d| d.destroy();
        a.docs.deinit(a.gpa);
        a.tree.deinit();
        if (a.walker) |w| w.destroy();
        a.finder.deinit();
        a.search.deinit(a.gpa);
        a.home.deinit(a.gpa);
        a.pick.deinit(a.gpa);
        a.keymap.deinit(a.gpa);
        a.hunt.deinit(a.gpa);
        a.run.deinit(a.gpa);
        a.shell.deinit(a.gpa);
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

    // ---- saving by itself --------------------------------------------------

    /// What typing goes to: the open file, or a cell of an open notebook.
    pub fn doc(a: *App) ?*Doc {
        const d = a.file() orelse return null;
        if (d.view == .notebook) if (notebook.edited(d)) |c| return c;
        return d;
    }
    /// The file in the current tab.
    pub fn file(a: *App) ?*Doc {
        const d = a.p.file() orelse return null;
        d.sit(a.p.slot);
        return d;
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
        if (a.drag == .block or a.drag == .select or a.drag == .words or a.drag == .lines) a.drag = .none;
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
        try a.showDoc(d);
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
        if (bad) std.log.warn("{s}", .{s}) else std.log.debug("{s}", .{s});
    }

    pub fn explain(e: anyerror) []const u8 {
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
            error.StillCounting => "still counting the lines of this file, try again in a moment",
            error.PathAlreadyExists => "a leftover temporary file is in the way",
            else => @errorName(e),
        };
    }

    // ---- main loop ---------------------------------------------------------

    /// The window is called after the project and the file.
    fn nameWindow(a: *App) !void {
        var buf: [300]u8 = undefined;
        var w: Io.Writer = .fixed(&buf);
        const folder = std.fs.path.basename(a.root);
        w.writeAll(if (folder.len > 0) folder else "/") catch {};
        if (a.doc()) |d| w.print(" — {s}", .{d.name()}) catch {};
        try a.t.setTitle(w.buffered());
    }

    pub fn loop(a: *App) !void {
        errdefer a.rescue();
        const began = a.t.now();
        var first = true;
        _ = try @import("../zeta/zeta.zig").tick(a);
        a.shell.open = a.set.terminal_open;
        while (!a.quit) {
            try a.nameWindow();
            try a.draw();
            const now = a.t.now();
            if (first) std.log.info("The first picture took {d} ms", .{now - began});
            first = false;
            var wait: i32 = 1000;
            if (a.msg_len > 0) wait = @intCast(std.math.clamp(a.msg_until - now, 1, 1000));
            if (a.busy()) wait = 60;
            wait = @min(wait, a.zeta.patience(now), a.follow.patience(now), updates.patience(a));
            if (a.mapLate() or a.drag == .page or a.drag == .block or a.drag == .select or a.drag == .words or a.drag == .lines) wait = 40;
            if (a.set.autosave == .delay) for (a.docs.items) |d| if (canAutosave(d)) {
                wait = @min(wait, 200);
            };
            if (a.store.unsaved(a.set)) wait = @min(wait, 200);
            wait = @min(wait, @min(notebook.patience(a), @min(intel.patience(a), @min(runner.patience(a), terminal.patience(a), @min(moving.patience(a), changes.patience(a))))));
            const blinks = a.shell.open and a.shell.blinks or a.set.blink and a.changes.focused and (home.blinks(a) or (a.p.grid.shown.items.len > 0 and a.focus == .code));
            if (blinks) wait = @min(wait, @as(i32, @intCast(530 - @mod(now - a.last_input, 530))) + 1);
            if (a.glide.left != 0) wait = 0;
            if (a.finder.scanning() or marks.busy(a) or view.behind(a) or (a.home.shown and a.home.wants_fonts)) wait = 0;
            // Work and events that change nothing visible do not redraw.
            while (true) {
                try a.t.poll(if (a.glide.left != 0 and a.t.late) 100 else wait);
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
                    changed = true;
                }
                if (a.tick() catch |x| a.trouble(x)) changed = true;
                // Not before the last step can be seen.
                if (!a.t.late and bars.step(a)) changed = true;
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
        }
        if (hunt.busy(a)) return true;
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
            // Not when something else was done meanwhile.
            if (g.doc.main().head == g.from and g.doc.version == g.version) a.jump(g.doc, g.line, g.col, 0);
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
            const n = if (a.mode == .files and a.walker != null) a.walker.?.found.slice().len else a.seen;
            if (n != a.seen) {
                try picker.filter(a);
                changed = true;
            }
        }
        if (try a.calls.tick(a)) changed = true;
        if (try marks.tick(a)) changed = true;
        if (hunt.tick(a)) changed = true;
        if (a.deskDark() != a.desk_dark) {
            a.desk_dark = a.deskDark();
            try a.retheme();
            changed = true;
        }
        if (try intel.tick(a)) changed = true;
        if (try @import("follow.zig").tick(a)) changed = true;
        if (try @import("../zeta/zeta.zig").tick(a)) changed = true;
        if (links.update(a) catch false) {
            try a.pointer();
            changed = true;
        }
        if (try notebook.tick(a)) changed = true;
        if (try runner.tick(a)) changed = true;
        if (try terminal.tick(a)) changed = true;
        if (a.pics.news()) changed = true;
        if (try changes.tick(a)) changed = true;
        if (try moving.tick(a)) changed = true;
        if (home.tick(a)) changed = true;
        if (updates.tick(a)) changed = true;
        if (a.drag == .page and view.pull(a)) changed = true;
        if (view.behind(a)) changed = true;
        if (a.mapLate() and now - a.last_input > 35) changed = true;
        if (a.drag == .block or a.drag == .select or a.drag == .words or a.drag == .lines) if (a.doc()) |d| {
            const y = (a.mouse.y - a.p.text.y) / a.p.text.ch;
            const top: f32 = @floatFromInt(a.p.code.y);
            if (y < top) folding.scroll(d, @intFromFloat(@ceil((top - y) / 2)), true, 1);
            const bottom: f32 = @floatFromInt(a.p.code.y + a.p.code.h);
            if (y >= bottom - 0.2) folding.scroll(d, @intFromFloat(@max(@ceil((y - bottom) / 2), 1)), false, 1);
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

    pub fn checkDisk(a: *App) !bool {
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
            // The log grows all the time. Stay at its end, and say nothing: that
            // would be written to it as well.
            const own = d.path != null and log.path() != null and std.mem.eql(u8, d.path.?, log.path().?);
            const at_end = d.main().head == d.buf.len();
            if (try d.checkDisk()) {
                if (own) {
                    d.clearHistory(&d.undos);
                    d.clearHistory(&d.redos);
                    if (at_end) {
                        d.select(.at(d.buf.len()));
                        d.reveal = .yes;
                    }
                } else if (d == a.file()) a.say(false, "Reloaded {s}, it changed on disk", .{d.name()});
                changed = true;
            }
            if (d.conflict != before) {
                a.say(true, "{s} was changed by another program", .{d.name()});
                changed = true;
            }
        }
        return changed;
    }

    fn deskDark(a: *const App) bool {
        return a.t.platform.appearance().theme != .light;
    }

    fn mapLate(a: *const App) bool {
        for (a.views.items) |v| if (v.map_late) return true;
        return false;
    }

    pub fn refreshTree(a: *App) !bool {
        const at = if (a.row < a.tree.rows.len) try a.gpa.dupe(u8, a.tree.rows[a.row].path) else null;
        defer if (at) |p| a.gpa.free(p);
        if (a.drag == .carry or !try a.tree.refresh()) return false;
        a.git.stale = true;
        a.row = if (at == null) a.tree.rows.len else @min(a.row, a.tree.rows.len -| 1);
        if (at) |p| for (a.tree.rows, 0..) |r, i| if (std.mem.eql(u8, r.path, p)) {
            a.row = i;
        };
        return true;
    }

    /// The desktop is going away: keep copies of unsaved work.
    pub fn rescue(a: *App) void {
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

    // ---- picker ------------------------------------------------------------

    pub fn openPicker(a: *App, mode: picker.Mode) !void {
        return picker.open(a, mode);
    }

    /// Show the line while its number is typed.
    pub fn peek(a: *App) !void {
        const d = a.doc() orelse return;
        const q = a.pick_in.buf.items;
        const n = std.fmt.parseInt(usize, q[0 .. std.mem.findScalar(u8, q, ':') orelse q.len], 10) catch return a.unpeek();
        if (n > 0 and n <= d.buf.lineCount()) a.jump(d, n - 1, 0, 0);
    }
    pub fn unpeek(a: *App) void {
        const b = a.before_goto orelse return;
        const d = a.doc() orelse return;
        d.select(b.sel);
        d.top = @min(b.top, d.buf.lineCount() - 1);
        d.reveal = .no;
    }

    /// Whether git ignores a file of the project.
    pub fn isIgnored(a: *App, rel: []const u8) bool {
        if (!a.set.git or a.git.state != .ready) return false;
        const p = std.fs.path.join(a.gpa, &.{ a.root, rel }) catch return false;
        defer a.gpa.free(p);
        return a.git.markOf(p, false) == .ignored;
    }

    /// Whether a project can be opened beside this one.
    /// This window is for files, not for a project.
    pub fn alone(a: *App) void {
        a.lone = true;
        a.store.hideSide(&a.set);
    }
    pub fn canOpenWindow(a: *const App) bool {
        _ = a;
        return true;
    }
    pub fn newWindow(a: *App, path: []const u8) !void {
        try own_window.open(a.io, a.frame.allocator(), &.{ "--", path });
    }

    // ---- what is in files of its own ---------------------------------------
    pub const command = @import("commands.zig").command;
    pub const keyName = @import("commands.zig").keyName;
    pub const lookup = @import("commands.zig").lookup;

    pub const base = @import("looks.zig").base;
    pub const loadThemes = @import("looks.zig").loadThemes;
    pub const themeName = @import("looks.zig").themeName;
    pub const chooseTheme = @import("looks.zig").chooseTheme;
    pub const unlook = @import("looks.zig").unlook;
    pub const themeIndex = @import("looks.zig").themeIndex;
    pub const retheme = @import("looks.zig").retheme;
    pub const apply = @import("looks.zig").apply;
    pub const saveSettings = @import("looks.zig").saveSettings;
    pub const showIcons = @import("looks.zig").showIcons;
    pub const keysOf = @import("looks.zig").keysOf;
    pub const codeStyle = @import("looks.zig").codeStyle;

    pub const projectsPath = @import("session.zig").projectsPath;
    pub const remember = @import("session.zig").remember;
    pub const restore = @import("session.zig").restore;
    pub const pack = @import("session.zig").pack;
    pub const unpack = @import("session.zig").unpack;
    pub const leave = @import("session.zig").leave;
    pub const openProject = @import("session.zig").openProject;
    pub const short = @import("session.zig").short;
    pub const addPlace = @import("session.zig").addPlace;
    pub const addFolders = @import("session.zig").addFolders;
    pub const findPlaces = @import("session.zig").findPlaces;

    pub const canAutosave = @import("documents.zig").canAutosave;
    pub const autosave = @import("documents.zig").autosave;
    pub const showTool = @import("documents.zig").showTool;
    pub const openPath = @import("documents.zig").openPath;
    pub const glanceAt = @import("documents.zig").glanceAt;
    pub const look = @import("documents.zig").look;
    pub const enter = @import("documents.zig").enter;
    pub const bring = @import("documents.zig").bring;
    pub const showDoc = @import("documents.zig").showDoc;
    pub const wake = @import("documents.zig").wake;
    pub const show = @import("documents.zig").show;
    pub const closeTab = @import("documents.zig").closeTab;
    pub const dropped = @import("documents.zig").dropped;
    pub const closeDoc = @import("documents.zig").closeDoc;
    pub const destroyDoc = @import("documents.zig").destroyDoc;
    pub const saveAll = @import("documents.zig").saveAll;
    pub const save = @import("documents.zig").save;
    pub const finishSaves = @import("documents.zig").finishSaves;
    pub const ask = @import("documents.zig").ask;
    pub const askAbout = @import("documents.zig").askAbout;
    pub const asked = @import("documents.zig").asked;
    pub const jump = @import("documents.zig").jump;
    pub const openAt = @import("documents.zig").openAt;
    pub const saveAs = @import("documents.zig").saveAs;
    pub const saveTo = @import("documents.zig").saveTo;

    pub const research = @import("finding.zig").research;
    pub const settle = @import("finding.zig").settle;
    pub const step = @import("finding.zig").step;
    pub const openFind = @import("finding.zig").openFind;
    pub const replaceOne = @import("finding.zig").replaceOne;
    pub const replaceAll = @import("finding.zig").replaceAll;

    pub const toClipboard = @import("clipboard.zig").toClipboard;
    pub const setClip = @import("clipboard.zig").setClip;
    pub const copy = @import("clipboard.zig").copy;
    pub const paste = @import("clipboard.zig").paste;
    pub const pasteText = @import("clipboard.zig").pasteText;

    pub const event = @import("keys.zig").event;
    pub const typed = @import("keys.zig").typed;
    pub const hasField = @import("keys.zig").hasField;
    pub const entered = @import("keys.zig").entered;
    pub const answer = @import("keys.zig").answer;
    pub const press = @import("keys.zig").press;
    pub const unname = @import("keys.zig").unname;
    pub const escape = @import("keys.zig").escape;
    pub const activate = @import("keys.zig").activate;

    pub const cellAt = @import("mouse.zig").cellAt;
    pub const hitAt = @import("mouse.zig").hitAt;
    pub const pointer = @import("mouse.zig").pointer;
    pub const divideShape = @import("mouse.zig").divideShape;
    pub const textAt = @import("mouse.zig").textAt;
    pub const charAt = @import("mouse.zig").charAt;
    pub const inGutter = @import("mouse.zig").inGutter;
    pub const mouseEvent = @import("mouse.zig").mouseEvent;
    pub const lift = @import("mouse.zig").lift;
    pub const clickFile = @import("mouse.zig").clickFile;
    pub const dragTo = @import("mouse.zig").dragTo;
    pub const dragging = @import("mouse.zig").dragging;

    pub const addBar = @import("bars.zig").addBar;
    pub const addBarAt = @import("bars.zig").addBarAt;
    pub const noteBar = @import("bars.zig").noteBar;
    pub const below = @import("bars.zig").below;
    pub const column = @import("bars.zig").column;
    pub const lane = @import("bars.zig").lane;
    pub const barOf = @import("bars.zig").barOf;
    pub const holdBar = @import("bars.zig").holdBar;
    pub const pullBar = @import("bars.zig").pullBar;
    pub const maxTop = @import("bars.zig").maxTop;
    pub const scrollTo = @import("bars.zig").scrollTo;
    pub const wheel = @import("bars.zig").wheel;

    pub const layer = @import("paint.zig").layer;
    pub const shape = @import("paint.zig").shape;
    pub const px = @import("paint.zig").px;
    pub const cell = @import("paint.zig").cell;
    pub const write = @import("paint.zig").write;
    pub const u = @import("paint.zig").u;
    pub const put = @import("paint.zig").put;
    pub const hit = @import("paint.zig").hit;
    pub const toEdge = @import("paint.zig").toEdge;
    pub const hitRect = @import("paint.zig").hitRect;
    pub const hovered = @import("paint.zig").hovered;
    pub const print = @import("paint.zig").print;
    pub const flush = @import("paint.zig").flush;
    pub const popup = @import("paint.zig").popup;
    pub const field = @import("paint.zig").field;
    pub const fieldText = @import("paint.zig").fieldText;
    pub const symbolOf = @import("paint.zig").symbolOf;
    pub const icon = @import("paint.zig").icon;
    pub const sym = @import("paint.zig").sym;
    pub const symButton = @import("paint.zig").symButton;

    pub const codeSize = @import("grid.zig").codeSize;
    pub const actAt = @import("mouse.zig").actAt;
    pub const openGrid = @import("grid.zig").openGrid;
    pub const closeGrid = @import("grid.zig").closeGrid;
    pub const flushGrid = @import("grid.zig").flushGrid;
    pub const paintStrip = @import("grid.zig").paintStrip;
    pub const paintRuns = @import("grid.zig").paintRuns;
    pub const under = @import("grid.zig").under;
    pub const zoomAll = @import("grid.zig").zoomAll;
    pub const zoom = @import("grid.zig").zoom;

    pub const draw = @import("frame.zig").draw;
    pub const drawView = @import("frame.zig").drawView;
    pub const drawRest = @import("frame.zig").drawRest;
    pub const placePicture = @import("frame.zig").placePicture;
    pub const drawTabs = @import("frame.zig").drawTabs;
    pub const drawPanels = @import("frame.zig").drawPanels;
    pub const drawServers = @import("frame.zig").drawServers;
    pub const drawStatus = @import("frame.zig").drawStatus;
    pub const drawPrompt = @import("frame.zig").drawPrompt;

    pub const drawSide = @import("sidebar.zig").drawSide;
    pub const sideBar = @import("sidebar.zig").sideBar;
    pub const openList = @import("sidebar.zig").openList;
    pub const closeList = @import("sidebar.zig").closeList;
    pub const slideList = @import("sidebar.zig").slideList;
    pub const scrollList = @import("sidebar.zig").scrollList;
    pub const crossList = @import("sidebar.zig").crossList;
    pub const ring = @import("sidebar.zig").ring;
    pub const corners = @import("sidebar.zig").corners;
    pub const drawName = @import("sidebar.zig").drawName;
    pub const sideEdge = @import("sidebar.zig").sideEdge;

    pub const Line = @import("code.zig").Line;
    pub const wraps = @import("code.zig").wraps;
    pub const drawCode = @import("code.zig").drawCode;
    pub const drawHint = @import("code.zig").drawHint;
    pub const drawDiags = @import("code.zig").drawDiags;
    pub const markFound = @import("code.zig").markFound;
    pub const highlight = @import("code.zig").highlight;
    pub const span = @import("code.zig").span;
    pub const selection = @import("code.zig").selection;
    pub const drawBar = @import("code.zig").drawBar;
    pub const drawMap = @import("code.zig").drawMap;
};
