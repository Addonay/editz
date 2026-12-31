//! The keymap editor, in a tab of its own: every command with its keys, a
//! search by name or by keys, and a small window to change one. It is
//! arranged as in Zed.
const std = @import("std");
const ui = @import("ui.zig");
const gui = @import("../screen/gui.zig");
const window = @import("../settings/window.zig");
const settings = @import("../settings/settings.zig");
const files = @import("../project/files.zig");
const picker = @import("picker.zig");
const search = @import("search.zig");
const term = @import("../screen/term.zig");
const canvas = @import("../screen/canvas.zig");
const Doc = @import("../text/doc.zig").Doc;
const commands = @import("commands.zig");
const App = ui.App;
const Box = ui.Box;
const Cmd = ui.Cmd;
const Bind = settings.Bind;
const Rect = canvas.Rect;
const Color = canvas.Color;
const key = term.key;

const Show = enum { all, own, none };
pub const Act = union(enum) { nothing, away, field, by_keys, filter, show: Show, json, create, row: usize, edit: usize, record, name, choice: usize, save, cancel, remove, reset };

/// A command with one of its keys. Those with several have several rows.
const Row = struct {
    cmd: Cmd,
    bind: ?Bind = null,
    /// It comes after Ctrl+K, which cannot be changed here.
    chord: ?usize = null,
    own: bool = false,
    score: i32 = 0,
};

/// The window to change a key.
const Edit = struct {
    /// Null until one was chosen for a new key.
    cmd: ?Cmd,
    /// The key that is replaced, if one is.
    old: ?Bind = null,
    bind: ?Bind = null,
    recording: bool = false,
    /// A command has to be chosen first.
    fresh: bool = false,
    choice: usize = 0,
};

pub const State = struct {
    in: ui.Input = .{},
    /// The field takes keys instead of a name.
    by_keys: bool = false,
    keys: ?Bind = null,
    show: Show = .all,
    menu: bool = false,
    rows: std.ArrayList(Row) = .empty,
    row: usize = 0,
    /// Pixels scrolled.
    y: f32 = 0,
    follow: bool = false,
    /// The keyboard is in the table.
    in_table: bool = false,
    edit: ?Edit = null,
    name_in: ui.Input = .{},
    /// Commands that fit what is typed there.
    choices: [5]Cmd = undefined,
    choice_count: usize = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.in.buf.deinit(gpa);
        s.name_in.buf.deinit(gpa);
        s.rows.deinit(gpa);
    }
};

pub fn open(a: *App) !void {
    const s = &a.keymap;
    s.edit = null;
    s.menu = false;
    s.in_table = false;
    s.in.all = s.in.buf.items.len > 0;
    try list(a);
    try a.showTool(.keymap, "Keymap Editor");
}

/// Change the keys of one command.
pub fn change(a: *App, c: Cmd) !void {
    const s = &a.keymap;
    s.by_keys = false;
    s.show = .all;
    try s.in.set(a.gpa, picker.name(c));
    try open(a);
    for (s.rows.items, 0..) |r, i| if (r.cmd == c) {
        s.row = i;
        return edit(a, i);
    };
}

/// How well a name fits what was typed: whole words before scattered letters.
fn fits(q: []const u8, name: []const u8) ?i32 {
    const score = files.fuzzy(q, name) orelse return null;
    return if (q.len > 0 and std.ascii.findIgnoreCase(name, q) != null) score + 10_000 else score;
}

fn list(a: *App) !void {
    const s = &a.keymap;
    const kept: ?Row = if (s.row < s.rows.items.len) s.rows.items[s.row] else null;
    s.rows.clearRetainingCapacity();
    const q = if (s.by_keys) "" else s.in.buf.items;
    for (commands.commands) |e| {
        const own = a.store.keysOf(@tagName(e.cmd)) != null;
        const score = fits(q, picker.name(e.cmd)) orelse continue;
        if (s.show == .own and !own) continue;
        var any = false;
        for (a.keysOf(e.cmd)) |b| {
            any = true;
            if (s.show == .none or (s.by_keys and s.keys != null and !std.meta.eql(s.keys.?, b))) continue;
            try s.rows.append(a.gpa, .{ .cmd = e.cmd, .bind = b, .own = own, .score = score });
        }
        for (commands.chords, 0..) |x, i| if (x.cmd == e.cmd) {
            any = true;
            if (s.show != .all or (s.by_keys and s.keys != null)) continue;
            try s.rows.append(a.gpa, .{ .cmd = e.cmd, .chord = i, .score = score });
        };
        if (!any and !(s.by_keys and s.keys != null)) try s.rows.append(a.gpa, .{ .cmd = e.cmd, .own = own, .score = score });
    }
    // What has a key first, what was changed before the rest, then by name.
    std.mem.sort(Row, s.rows.items, q.len > 0, struct {
        fn less(typed_name: bool, x: Row, y: Row) bool {
            if (typed_name and x.score != y.score) return x.score > y.score;
            const bare = .{ x.bind == null and x.chord == null, y.bind == null and y.chord == null };
            if (bare[0] != bare[1]) return bare[1];
            if (x.own != y.own) return x.own;
            return std.mem.order(u8, picker.name(x.cmd), picker.name(y.cmd)) == .lt;
        }
    }.less);
    s.row = 0;
    if (kept) |k| for (s.rows.items, 0..) |r, i| if (r.cmd == k.cmd and std.meta.eql(r.bind, k.bind) and r.chord == k.chord) {
        s.row = i;
    };
}

fn again(a: *App) !void {
    a.keymap.y = 0;
    try list(a);
    a.keymap.row = 0;
}

// ---- changing --------------------------------------------------------------

fn edit(a: *App, i: usize) !void {
    const s = &a.keymap;
    if (i >= s.rows.items.len) return;
    const r = s.rows.items[i];
    s.row = i;
    s.menu = false;
    s.edit = .{ .cmd = r.cmd, .old = r.bind, .bind = r.bind, .recording = true };
}

fn create(a: *App) !void {
    const s = &a.keymap;
    s.menu = false;
    s.edit = .{ .cmd = null, .fresh = true };
    try s.name_in.set(a.gpa, "");
    choose(a);
}

/// List the commands that fit the name in the window.
fn choose(a: *App) void {
    const s = &a.keymap;
    const e = if (s.edit) |*x| x else return;
    s.choice_count = 0;
    e.choice = 0;
    e.cmd = null;
    var scores: [s.choices.len]i32 = undefined;
    for (commands.commands) |c| {
        const score = fits(s.name_in.buf.items, picker.name(c.cmd)) orelse continue;
        var at = s.choice_count;
        while (at > 0 and scores[at - 1] < score) at -= 1;
        if (at == s.choices.len) continue;
        s.choice_count = @min(s.choice_count + 1, s.choices.len);
        var i = s.choice_count - 1;
        while (i > at) : (i -= 1) {
            s.choices[i] = s.choices[i - 1];
            scores[i] = scores[i - 1];
        }
        s.choices[at] = c.cmd;
        scores[at] = score;
    }
}
fn pick(a: *App, i: usize) !void {
    const s = &a.keymap;
    const e = if (s.edit) |*x| x else return;
    if (i >= s.choice_count) return;
    e.cmd = s.choices[i];
    e.recording = true;
    try s.name_in.set(a.gpa, picker.name(e.cmd.?));
    s.name_in.all = false;
}

/// What else has this key. Predictions share theirs with other commands.
fn taken(a: *App, c: Cmd, b: Bind) ?Cmd {
    for (commands.commands) |e| {
        if (e.cmd == c) continue;
        switch (e.cmd) {
            .zeta_word, .zeta_line, .zeta_accept, .zeta_show => continue,
            else => {},
        }
        for (a.keysOf(e.cmd)) |x| if (std.meta.eql(x, b)) return e.cmd;
    }
    return null;
}

fn put(a: *App, c: Cmd, binds: []const Bind) !void {
    const usual = for (commands.commands) |e| {
        if (e.cmd == c) break e.keys;
    } else return;
    const same = usual.len == binds.len and for (usual, binds) |x, y| {
        if (!std.meta.eql(x, y)) break false;
    } else true;
    if (same) a.store.resetKeys(@tagName(c)) else try a.store.setKeys(@tagName(c), binds);
}
/// Its keys with `old` exchanged for `new`, either of which can be nothing.
fn swap(a: *App, c: Cmd, old: ?Bind, new: ?Bind) !void {
    var out: std.ArrayList(Bind) = .empty;
    const al = a.frame.allocator();
    var done = new == null;
    for (a.keysOf(c)) |b| {
        const gone = old != null and std.meta.eql(b, old.?);
        const it = if (gone and !done) new.? else b;
        if (gone and !done) done = true else if (gone) continue;
        if (new != null and !gone and std.meta.eql(b, new.?)) continue;
        try out.append(al, it);
    }
    if (!done) try out.append(al, new.?);
    try put(a, c, out.items);
}

fn save(a: *App) !void {
    const s = &a.keymap;
    const e = s.edit orelse return;
    const c = e.cmd orelse return;
    const b = e.bind orelse return;
    if (taken(a, c, b)) |other| try swap(a, other, b, null);
    try swap(a, c, e.old, b);
    s.edit = null;
    s.in_table = true;
    try list(a);
    for (s.rows.items, 0..) |r, i| if (r.cmd == c and r.bind != null and std.meta.eql(r.bind.?, b)) {
        s.row = i;
        s.follow = true;
    };
}

fn remove(a: *App, r: Row) !void {
    if (r.chord != null) return a.say(true, "Keys after Ctrl+K cannot be changed", .{});
    const b = r.bind orelse return;
    try swap(a, r.cmd, b, null);
    try list(a);
}

// ---- keyboard and mouse ----------------------------------------------------

fn bindable(code: u21, mods: term.Mods) bool {
    const fun = code >= key.f1 and code < key.f1 + 12;
    return fun or mods.ctrl or mods.alt;
}

pub fn typed(a: *App, t: []const u8) !void {
    const s = &a.keymap;
    if (s.edit) |*e| {
        if (e.recording) return;
        if (e.fresh) {
            try s.name_in.insert(a.gpa, t);
            choose(a);
        }
        return;
    }
    if (s.by_keys) return;
    s.in_table = false;
    try s.in.insert(a.gpa, t);
    try again(a);
}

/// True when the key was used.
pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    const s = &a.keymap;
    if (s.edit) |*e| {
        if (e.recording and bindable(code, mods)) {
            e.bind = .{ .code = code, .mods = mods };
            e.recording = false;
            return true;
        }
        switch (code) {
            key.escape => if (e.recording and e.bind != null) {
                e.recording = false;
            } else {
                s.edit = null;
            },
            key.enter => if (e.fresh and e.cmd == null) try pick(a, e.choice) else if (e.recording and e.bind == null) {} else try save(a),
            key.up => e.choice -|= 1,
            key.down => e.choice = @min(e.choice + 1, s.choice_count -| 1),
            key.tab => if (e.fresh and e.cmd == null) try pick(a, e.choice) else {
                e.recording = !e.recording;
            },
            else => if (e.fresh and !e.recording) {
                if (code == 'v' and mods.ctrl) try a.paste() else if (s.name_in.press(code, mods)) choose(a);
            } else if (code == key.backspace and mods.none()) {
                e.bind = null;
                e.recording = true;
            },
        }
        return true;
    }
    if (s.by_keys and !s.in_table and code != key.escape and bindable(code, mods)) {
        s.keys = .{ .code = code, .mods = mods };
        try again(a);
        return true;
    }
    const n = s.rows.items.len;
    if (mods.ctrl and !mods.alt and !mods.shift) switch (code) {
        'e' => {
            try click(a, .json);
            return true;
        },
        'k' => {
            try create(a);
            return true;
        },
        'f' => {
            s.in_table = false;
            s.in.all = s.in.buf.items.len > 0;
            return true;
        },
        else => {},
    };
    if (!mods.none() and (s.in_table or mods.alt)) return false;
    s.follow = true;
    switch (code) {
        key.escape => if (s.menu) {
            s.menu = false;
        } else if (s.in_table) {
            s.in_table = false;
        } else if (s.by_keys) {
            s.by_keys = false;
            try again(a);
        } else if (s.in.buf.items.len > 0) {
            try s.in.set(a.gpa, "");
            try again(a);
        },
        key.up => if (s.row == 0) {
            s.in_table = false;
        } else {
            s.row -= 1;
        },
        key.down => if (!s.in_table) {
            s.in_table = true;
        } else {
            s.row = @min(s.row + 1, n -| 1);
        },
        key.page_up => s.row -|= 15,
        key.page_down => s.row = @min(s.row + 15, n -| 1),
        key.enter => try edit(a, s.row),
        key.delete => if (s.in_table and s.row < n) try remove(a, s.rows.items[s.row]),
        else => {
            if (s.in_table) return false;
            if (s.by_keys) {
                if (code == key.backspace) {
                    s.keys = null;
                    try again(a);
                }
                return true;
            }
            if (code == 'v' and mods.ctrl) return false;
            if (!s.in.press(code, mods)) return code == 'a' and mods.ctrl or code == key.left or code == key.right or code == key.home or code == key.end or code == key.backspace;
            try again(a);
        },
    }
    return true;
}

pub fn click(a: *App, x: Act) !void {
    const s = &a.keymap;
    const menu_was = s.menu;
    if (x != .nothing) s.menu = false;
    switch (x) {
        .nothing => {},
        .away, .cancel => s.edit = null,
        .field => {
            s.in_table = false;
            if (a.click.n == 2) s.in.all = s.in.buf.items.len > 0;
        },
        .by_keys => {
            s.by_keys = !s.by_keys;
            s.keys = null;
            s.in_table = false;
            try again(a);
        },
        .filter => s.menu = !menu_was,
        .show => |w| {
            s.show = w;
            try again(a);
        },
        .json => try a.command(.settings_file),
        .create => try create(a),
        .row => |i| {
            s.row = i;
            s.in_table = true;
            if (a.click.n == 2) try edit(a, i);
        },
        .edit => |i| try edit(a, i),
        .record => if (s.edit) |*e| {
            if (!e.fresh or e.cmd != null) e.recording = !e.recording;
        },
        .name => if (s.edit) |*e| {
            e.recording = false;
        },
        .choice => |i| try pick(a, i),
        .save => try save(a),
        .remove => {
            const e = s.edit orelse return;
            s.edit = null;
            if (e.old) |b| try swap(a, e.cmd.?, b, null);
            try list(a);
        },
        .reset => {
            const e = s.edit orelse return;
            s.edit = null;
            a.store.resetKeys(@tagName(e.cmd.?));
            try list(a);
        },
    }
}

pub fn pointer(x: Act) []const u8 {
    return switch (x) {
        .nothing, .away, .row => "default",
        .field, .name => "text",
        else => "pointer",
    };
}

// ---- drawing ---------------------------------------------------------------

/// Where a command does something, in Zed's words.
fn context(c: Cmd) []const []const u8 {
    const name = picker.name(c);
    const group = name[0 .. std.mem.findScalar(u8, name, ':') orelse name.len];
    const pairs = [_]struct { []const u8, []const []const u8 }{
        .{ "editor", &.{"Editor"} },
        .{ "zeta", &.{ "Editor", "&&", "edit_prediction" } },
        .{ "notebook", &.{"NotebookEditor"} },
        .{ "pane", &.{"Pane"} },
        .{ "project panel", &.{"ProjectPanel"} },
        .{ "buffer search", &.{ "Editor", "&&", "searchable" } },
        .{ "diagnostics", &.{"Editor"} },
        .{ "outline", &.{"Editor"} },
    };
    for (pairs) |p| if (std.mem.eql(u8, p[0], group)) return p[1];
    return &.{"Workspace"};
}

pub fn dashed(a: *App, b: Bind) []const u8 {
    return picker.dashed(a, settings.bindName(a.frame.allocator(), b));
}
fn keysText(a: *App, r: Row) []const u8 {
    if (r.bind) |b| return dashed(a, b);
    if (r.chord) |i| {
        const x = commands.chords[i];
        return a.print("Ctrl-K {s}", .{dashed(a, .{ .code = x.code, .mods = .{ .ctrl = x.held orelse false } })});
    }
    return "";
}

pub fn draw(a: *App, b: Box) void {
    const s = &a.keymap;
    const f = a.th;
    const g = &a.g;
    if (!g.ready(a)) return;
    const u = window.unit(a);
    const size = window.textSize(a) * 0.93;
    const small = window.textSize(a) * 0.72;
    const r = a.toEdge(b);
    const fg = f.fg.mix(if (f.dark) .hex(0xffffff) else .hex(0), 0.3);
    const muted = f.bg.mix(f.fg, 0.68);
    a.hitRect(r, .{ .keys = .nothing });
    g.lower(true);
    defer g.lower(false);
    g.clip = r;
    defer g.clip = gui.everywhere;

    // The search, and what else can be done.
    const h = @round(32 * u);
    const y0 = r.y + @round(8 * u);
    var right = r.right() - 9 * u;
    const mid = y0 + h / 2;
    const wide = r.w > 640 * u;
    if (wide) {
        const kw = g.width(.ui, small, "Ctrl-K");
        const tw = g.width(.ui, size, "Create Keybinding");
        const at: Rect = .{ .x = right - tw - kw - 18 * u, .y = @round(mid - 11 * u), .w = tw + kw + 18 * u, .h = @round(22 * u) };
        const over = a.hovered(.{ .keys = .create });
        g.shape(at, 4 * u, f.bg.mix(f.fg, if (over) 0.26 else 0.18).mix(f.accent, 0.05));
        _ = g.text(a, .ui, size, .{ .x = at.x + 4 * u, .y = at.y, .w = tw + 2, .h = at.h }, .left, fg, "Create Keybinding");
        _ = g.text(a, .ui, small, .{ .x = at.x + tw + 13 * u, .y = at.y, .w = kw + 2, .h = at.h }, .left, muted, "Ctrl-K");
        a.hitRect(at, .{ .keys = .create });
        right = at.x - 5 * u;
        const jw = g.width(.ui, size, "Edit in JSON");
        const ew = g.width(.ui, small, "Ctrl-E");
        const json: Rect = .{ .x = right - jw - ew - 17 * u, .y = at.y, .w = jw + ew + 17 * u, .h = at.h };
        if (a.hovered(.{ .keys = .json })) g.shape(json, 4 * u, f.fg.alpha(0.1));
        _ = g.text(a, .ui, size, .{ .x = json.x + 4 * u, .y = at.y, .w = jw + 2, .h = at.h }, .left, fg, "Edit in JSON");
        _ = g.text(a, .ui, small, .{ .x = json.x + jw + 12 * u, .y = at.y, .w = ew + 2, .h = at.h }, .left, muted, "Ctrl-E");
        a.hitRect(json, .{ .keys = .json });
        right = json.x - 3 * u;
    } else {
        const at: Rect = .{ .x = right - 24 * u, .y = mid - 12 * u, .w = 24 * u, .h = 24 * u };
        search.button(a, at, .plus, false, .{ .keys = .create });
        right = at.x;
    }
    var filter_at: Rect = undefined;
    for ([_]struct { gui.Sym, Act, bool }{ .{ .sliders, .filter, s.show != .all or s.menu }, .{ .keyboard, .by_keys, s.by_keys } }) |t| {
        const at: Rect = .{ .x = right - 25 * u, .y = mid - 12 * u, .w = 24 * u, .h = 24 * u };
        search.button(a, at, t[0], t[2], .{ .keys = t[1] });
        if (t[1] == .filter) filter_at = at;
        right = at.x;
    }
    const field: Rect = .{ .x = r.x + 8 * u, .y = y0, .w = right - 7 * u - r.x - 8 * u, .h = h };
    const focused = a.focus == .code and !s.in_table and s.edit == null;
    if (s.by_keys) {
        g.box(field, 6 * u, if (focused) f.bg.mix(f.accent, 0.5) else f.border, f.bg);
        const inner: Rect = .{ .x = field.x + 10 * u, .y = field.y, .w = field.w - 16 * u, .h = field.h };
        if (s.keys) |k| _ = g.text(a, .ui, size, inner, .left, fg, dashed(a, k)) else _ = g.text(a, .ui, size, inner, .left, f.bg.mix(f.fg, 0.45), "Press the keys to look for…");
        a.hitRect(field, .{ .keys = .field });
    } else search.field(a, field, &s.in, focused, "Filter action names…", .{ .keys = .field }, null, f.fg, 0);

    // The table.
    const table: Rect = .{ .x = field.x, .y = field.bottom() + 5 * u, .w = r.right() - 8 * u - field.x, .h = r.bottom() - field.bottom() - 5 * u };
    const head = @round(32 * u);
    const cols = [_]f32{ 0, @round(27 * u), @round(table.w * 0.4), @round(table.w * 0.62), @round(table.w * 0.89) };
    for ([_][]const u8{ "", "Action", "Keystrokes", "Context", "Source" }, cols) |t, x| if (t.len > 0) {
        _ = g.text(a, .ui, size, .{ .x = table.x + x + 4 * u, .y = table.y, .w = table.w * 0.3, .h = head }, .left, fg, t);
    };
    g.shape(.{ .x = table.x, .y = table.y + head, .w = table.w, .h = 1 }, 0, f.border);
    const view: Rect = .{ .x = table.x, .y = table.y + head + 1, .w = table.w, .h = table.h - head - 1 };
    const row_h = @round(29.4 * u);
    const total = row_h * @as(f32, @floatFromInt(s.rows.items.len)) + 8 * u;
    if (s.follow) {
        const y = row_h * @as(f32, @floatFromInt(s.row));
        if (y < s.y) s.y = y;
        if (y + row_h > s.y + view.h) s.y = y + row_h - view.h;
        s.follow = false;
    }
    s.y = @round(std.math.clamp(s.y, 0, @max(total - view.h, 0)));
    if (s.rows.items.len == 0) _ = g.text(a, .ui, size, .{ .x = view.x, .y = view.y + 30 * u, .w = view.w, .h = 24 * u }, .center, muted, if (s.by_keys) "Nothing has these keys" else "No matches");
    g.clip = view;
    const first: usize = @intFromFloat(s.y / row_h);
    var i = first;
    while (i < s.rows.items.len) : (i += 1) {
        const y = view.y + row_h * @as(f32, @floatFromInt(i)) - s.y;
        if (y > view.bottom()) break;
        const x = s.rows.items[i];
        const line: Rect = .{ .x = view.x, .y = y, .w = view.w, .h = row_h };
        const bar: Rect = .{ .x = view.x + 1, .y = y + 2 * u, .w = view.w - 2, .h = row_h - 4 * u };
        const over = a.hovered(.{ .keys = .{ .row = i } }) or a.hovered(.{ .keys = .{ .edit = i } });
        if (over) g.shape(bar, 0, f.fg.alpha(0.12)) else if (i % 2 == 1) g.shape(bar, 0, f.fg.alpha(0.07));
        if (i == s.row and (s.in_table or s.edit != null)) for ([_]Rect{
            .{ .x = line.x, .y = y, .w = line.w, .h = 2 },
            .{ .x = line.x, .y = y + row_h - 2, .w = line.w, .h = 2 },
            .{ .x = line.x, .y = y, .w = 2, .h = row_h },
            .{ .x = line.right() - 2, .y = y, .w = 2, .h = row_h },
        }) |e| g.shape(e, 0, f.bg.mix(f.accent, 0.75));
        clipped(a, line, view, .{ .row = i });
        if (over or (i == s.row and s.in_table)) {
            const at: Rect = .{ .x = line.x + 3 * u, .y = y, .w = 22 * u, .h = row_h };
            g.sym(a, .pencil, at, 13 * u, if (a.hovered(.{ .keys = .{ .edit = i } })) fg else muted);
            clipped(a, at, view, .{ .edit = i });
        }
        const cell = struct {
            fn at(l: Rect, c: []const f32, n: usize, pad: f32) Rect {
                const end = if (n + 1 < c.len) c[n + 1] else l.w;
                return .{ .x = l.x + c[n] + pad, .y = l.y, .w = end - c[n] - 2 * pad, .h = l.h };
            }
        }.at;
        _ = g.text(a, .ui, size, cell(line, &cols, 1, 5 * u), .left, if (x.bind == null and x.chord == null) muted else fg, picker.name(x.cmd));
        _ = g.text(a, .ui, size * 0.95, cell(line, &cols, 2, 5 * u), .left, f.bg.mix(f.fg, 0.85), keysText(a, x));
        if (x.bind != null or x.chord != null) {
            var at = cell(line, &cols, 3, 5 * u);
            for (context(x.cmd)) |w| {
                const op = !std.ascii.isAlphabetic(w[0]);
                const n = g.text(a, .ui, size, at, .left, if (op) muted else f.kinds[@backingInt(@import("../syntax/syntax.zig").Kind.variable)], w) + g.width(.ui, size, " ");
                at.x += n;
                at.w -= n;
            }
            _ = g.text(a, .ui, size, cell(line, &cols, 4, 5 * u), .left, fg, if (x.own) "User" else "Default");
        }
    }
    for (cols[1..]) |x| g.shape(.{ .x = table.x + x, .y = view.y, .w = 1, .h = @min(total - s.y, view.h) }, 0, f.border);
    g.clip = r;
    if (total > view.h) slider(a, .{ .x = r.right() - 8 * u, .y = view.y, .w = 7 * u, .h = view.h }, s.y, view.h, total, .keymap);

    g.lower(false);
    g.clip = gui.everywhere;
    if (s.menu) filterMenu(a, filter_at, size, fg);
    if (s.edit != null) dialog(a, r, size, fg, muted);
}
fn clipped(a: *App, r: Rect, view: Rect, x: Act) void {
    const top = @max(r.y, view.y);
    const end = @min(r.bottom(), view.bottom());
    if (end > top) a.hitRect(.{ .x = r.x, .y = top, .w = r.w, .h = end - top }, .{ .keys = x });
}

/// A scrollbar for a view that is drawn in pixels.
pub fn slider(a: *App, r: Rect, at: f32, seen: f32, total: f32, of: @FieldType(ui.BarId, "of")) void {
    var id: ui.BarId = .{ .of = of };
    if (a.drawing) |v| id.pane = v.slot;
    const h = @min(@max(r.h * seen / total, 24 * window.unit(a)), r.h);
    const thumb: Rect = .{ .x = r.x, .y = r.y + (r.h - h) * at / @max(total - seen, 1), .w = r.w, .h = h };
    const on = a.hovered(.{ .bar = id }) or (a.drag == .bar and std.meta.eql(a.held, id));
    a.g.shape(thumb, 0, a.th.fg.alpha(if (on) 0.3 else 0.18));
    a.noteBar(.{ .id = id, .track = r, .thumb = thumb, .max = total - seen, .across = false });
    a.hitRect(r, .{ .bar = id });
}

fn filterMenu(a: *App, from: Rect, size: f32, fg: Color) void {
    const u = window.unit(a);
    const g = &a.g;
    const names = [_][]const u8{ "All Keybindings", "Changed by You", "Without Keystrokes" };
    const h = @round(24 * u);
    const w = @round(190 * u);
    const m: Rect = .{ .x = from.right() - w, .y = from.bottom() + 4 * u, .w = w, .h = h * names.len + 8 * u };
    g.surfaceOf(a, m, 6 * u, a.th.pop);
    a.hitRect(m, .{ .keys = .nothing });
    for (names, 0..) |s, i| {
        const what: Show = @fromBackingInt(@intCast(i));
        const at: Rect = .{ .x = m.x + 4 * u, .y = m.y + 4 * u + h * @as(f32, @floatFromInt(i)), .w = w - 8 * u, .h = h };
        if (a.hovered(.{ .keys = .{ .show = what } })) g.shape(at, 4 * u, a.th.pop.mix(a.th.fg, 0.13));
        _ = g.text(a, .ui, size, .{ .x = at.x + 6 * u, .y = at.y, .w = at.w - 26 * u, .h = h }, .left, fg, s);
        if (a.keymap.show == what) g.sym(a, .check, .{ .x = at.right() - 20 * u, .y = at.y, .w = 14 * u, .h = h }, 13 * u, a.th.accent);
        a.hitRect(at, .{ .keys = .{ .show = what } });
    }
}

fn dialog(a: *App, r: Rect, size: f32, fg: Color, muted: Color) void {
    const s = &a.keymap;
    const e = s.edit.?;
    const u = window.unit(a);
    const f = a.th;
    const g = &a.g;
    const small = window.textSize(a) * 0.8;
    const clash = if (e.cmd != null and e.bind != null) taken(a, e.cmd.?, e.bind.?) else null;
    const line = @round(22 * u);
    const picking = e.fresh and e.cmd == null;
    const own = !e.fresh and a.store.keysOf(@tagName(e.cmd.?)) != null;
    const top_h: f32 = if (e.fresh) 62 * u + (if (picking) 26 * u * @as(f32, @floatFromInt(s.choice_count)) + 4 * u else 0) else 60 * u;
    const w = @round(@min(542 * u, r.w - 20 * u));
    const h = @round(top_h + 74 * u + (if (clash != null) 40 * u else 0) + 39 * u);
    const m: Rect = .{ .x = @round(r.x + (r.w - w) / 2), .y = @round(r.y + 19 * u), .w = w, .h = h };
    a.hitRect(r, .{ .keys = .away });
    g.surfaceOf(a, m, 8 * u, f.bg);
    a.hitRect(m, .{ .keys = .nothing });
    const x = m.x + 12 * u;
    const inner = w - 24 * u;
    var y = m.y + 10 * u;
    if (e.fresh) {
        _ = g.text(a, .ui, size, .{ .x = x, .y = y, .w = inner, .h = line }, .left, fg, "Action");
        const at: Rect = .{ .x = x, .y = y + line + 3 * u, .w = inner, .h = @round(31 * u) };
        search.field(a, at, &s.name_in, !e.recording, "Type an action name…", .{ .keys = .name }, null, f.fg, 0);
        y = at.bottom() + 4 * u;
        if (picking) for (s.choices[0..s.choice_count], 0..) |c, i| {
            const row: Rect = .{ .x = x, .y = y, .w = inner, .h = 26 * u };
            const act: ui.Act = .{ .keys = .{ .choice = i } };
            if (i == e.choice) g.shape(row, 4 * u, f.bg.mix(f.fg, 0.17)) else if (a.hovered(act)) g.shape(row, 4 * u, f.bg.mix(f.fg, 0.09));
            _ = g.text(a, .ui, size, .{ .x = row.x + 8 * u, .y = y, .w = inner - 16 * u, .h = row.h }, .left, fg, picker.name(c));
            a.hitRect(row, act);
            y += row.h;
        };
        y = m.y + top_h;
    } else {
        _ = g.text(a, .ui, size, .{ .x = x, .y = y, .w = inner, .h = line }, .left, fg, picker.name(e.cmd.?));
        const about = a.print("{s}.", .{commands.titleOf(e.cmd.?)});
        const n = g.text(a, .ui, small, .{ .x = x, .y = y + line, .w = inner, .h = line }, .left, muted, about);
        g.shape(.{ .x = x, .y = @round(y + 2 * line + 3 * u), .w = n, .h = 1 }, 0, f.border);
        y = m.y + top_h;
    }
    _ = g.text(a, .ui, size, .{ .x = x, .y = y + 2 * u, .w = inner, .h = line }, .left, fg, if (e.fresh) "Keystroke" else "Edit Keystroke");
    const keys: Rect = .{ .x = x, .y = @round(y + line + 5 * u), .w = inner, .h = @round(39 * u) };
    g.box(keys, 6 * u, if (e.recording) f.bg.mix(f.failure, 0.6) else f.border, f.bg);
    const shown = if (e.bind) |b| dashed(a, b) else if (e.recording) "Press the keys…" else "No keystroke";
    _ = g.text(a, .ui, size, keys, .center, if (e.bind == null or e.recording) muted else fg, shown);
    a.hitRect(keys, .{ .keys = .record });
    g.sym(a, if (e.recording) .record else .play, .{ .x = keys.right() - 32 * u, .y = keys.y, .w = 20 * u, .h = keys.h }, 13 * u, if (e.recording) f.failure else fg);
    y = keys.bottom() + 8 * u;
    if (clash) |c| {
        const at: Rect = .{ .x = x, .y = y, .w = inner, .h = @round(31 * u) };
        g.box(at, 5 * u, f.bg.mix(f.warn, 0.4), f.bg.mix(f.warn, 0.1));
        g.sym(a, .warning, .{ .x = at.x + 8 * u, .y = at.y, .w = 14 * u, .h = at.h }, 14 * u, f.warn);
        _ = g.text(a, .ui, small, .{ .x = at.x + 28 * u, .y = at.y, .w = at.w - 34 * u, .h = at.h }, .left, fg, a.print("Now used by “{s}”; saving takes it from there.", .{picker.name(c)}));
    }
    const foot = m.bottom() - 39 * u;
    g.shape(.{ .x = m.x + 1, .y = @round(foot), .w = w - 2, .h = 1 }, 0, f.border);
    const ready = e.cmd != null and e.bind != null;
    var end = m.right() - 8 * u;
    for ([_]struct { []const u8, Act, bool }{ .{ "Save", .save, ready }, .{ "Cancel", .cancel, true } }) |t| end = word(a, .{ .x = end, .y = foot }, t[0], t[1], t[2], size, fg, true) - 2 * u;
    if (e.fresh) return;
    var from = m.x + 8 * u;
    if (e.old != null) from = word(a, .{ .x = from, .y = foot }, "Delete", .remove, true, size, muted, false) + 2 * u;
    if (own) _ = word(a, .{ .x = from, .y = foot }, "Reset to Default", .reset, true, size, muted, false);
}
/// A word that can be clicked, before or after a place. Returns its far end.
fn word(a: *App, at: struct { x: f32, y: f32 }, s: []const u8, x: Act, on: bool, size: f32, ink: Color, before: bool) f32 {
    const u = window.unit(a);
    const w = a.g.width(.ui, size, s) + 9 * u;
    const r: Rect = .{ .x = if (before) at.x - w else at.x, .y = at.y + 8 * u, .w = w, .h = 23 * u };
    if (on and a.hovered(.{ .keys = x })) a.g.shape(r, 4 * u, a.th.bg.mix(a.th.fg, 0.13));
    _ = a.g.text(a, .ui, size, r, .center, if (on) ink else a.th.bg.mix(a.th.fg, 0.4), s);
    if (on) a.hitRect(r, .{ .keys = x });
    return if (before) r.x else r.right();
}
