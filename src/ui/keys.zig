//! What typing does, and answers to questions.
const std = @import("std");
const terminal = @import("../project/terminal.zig");
const term = @import("../screen/term.zig");
const doc_mod = @import("../text/doc.zig");
const folding = @import("../text/rows.zig");
const search = @import("search.zig");
const picker = @import("picker.zig");
const keymap = @import("keymap.zig");
const hunt = @import("hunt.zig");
const panel = @import("../settings/panel.zig");
const pages = @import("../preview/page.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const notebook = @import("../notebook/notebook.zig");
const table = @import("../preview/table.zig");
const menu = @import("menu.zig");
const key = term.key;

const chords = @import("commands.zig").chords;
const canAutosave = @import("documents.zig").canAutosave;
const Input = @import("input.zig").Input;
const home = @import("home.zig");

const App = @import("ui.zig").App;
const explain = @import("ui.zig").App.explain;

/// True when the screen may differ.
pub fn event(a: *App, e: term.Event) !bool {
    switch (e) {
        .text => |s| {
            a.pointing = false;
            try a.typed(s);
        },
        .paste => |s| {
            if (a.focus == .code) if (a.doc()) |d| if (d.binary or d.image != null) return false;
            try a.pasteText(s);
        },
        .key => |k| {
            a.pointing = false;
            try a.press(k.code, k.mods);
        },
        // The links under the mouse follow in `tick`.
        .held => |code| {
            if (code == key.left_alt or code == key.right_alt) {
                a.zeta.alt = true;
                return a.zeta.current != null;
            }
            if (code == key.left_ctrl or code == key.right_ctrl) a.ctrl = true;
            return false;
        },
        // Letting go of Ctrl takes the tab, as in Zed.
        .released => |code| {
            if (code == key.left_alt or code == key.right_alt) {
                a.zeta.alt = false;
                return a.zeta.current != null;
            }
            if (code == key.left_ctrl or code == key.right_ctrl) a.ctrl = false;
            if (a.focus != .pick or a.mode != .tabs or (code != key.left_ctrl and code != key.right_ctrl)) return false;
            try picker.choose(a);
        },
        .mouse => |m| return a.mouseEvent(m),
        .focus => |on| {
            a.changes.focused = on;
            if (!on) {
                a.ctrl = false;
                a.zeta.alt = false;
            }
            a.git.stale = true;
            if (on) return a.checkDisk();
            if (a.set.autosave == .off or a.focus == .prompt) return false;
            for (a.docs.items) |d| if (canAutosave(d)) try a.autosave(d);
        },
        .command => |c| {
            if (c != .quit) {
                // A question has to be answered first.
                if (a.focus == .prompt) return true;
                menu.close(a);
                if (a.focus == .settings) try panel.close(a);
                if (a.focus == .pick) {
                    const same = a.mode == .commands;
                    a.escape();
                    if (same and c == .commands) return true;
                }
            }
            try a.command(c);
        },
    }
    return true;
}

pub fn typed(a: *App, s: []const u8) !void {
    // The second key of a chord, without Ctrl.
    if (a.chord) {
        if (s.len == 1) return a.press(s[0], .{});
        a.chord = false;
    }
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
            try picker.query(a);
        },
        .settings => try panel.typed(a, s),
        .terminal => terminal.typed(a, s),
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
            const d = a.doc() orelse return home.typed(a, s);
            if (d.image != null) return;
            if (d.binary and d.view != .preview) return a.say(true, "Binary files are read-only here", .{});
            if (d.view == .search) return hunt.typed(a, s);
            if (d.view == .keymap) return keymap.typed(a, s);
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

pub fn hasField(a: *const App) bool {
    return switch (a.prompt) {
        .save_as, .rename, .new_file, .new_folder, .move => true,
        else => false,
    };
}
/// Enter in a prompt with a text field.
pub fn entered(a: *App) !void {
    if (a.prompt == .save_as) return a.saveAs();
    if (a.prompt != .rename) {
        _ = try menu.finish(a, a.prompt, a.prompt_in.buf.items);
        return;
    }
    const name = std.mem.trim(u8, a.prompt_in.buf.items, " ");
    a.focus = .code;
    if (name.len > 0) try intel.rename(a, name);
}

pub fn answer(a: *App, c: u8) !void {
    if (a.prompt == .trash) {
        if (c == 'd') try menu.trashNow(a);
        return;
    }
    if (a.prompt == .drop_stash) {
        if (c == 'd') try changes.dropNow(a);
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
        .save_as, .rename, .new_file, .new_folder, .move, .trash, .drop_stash => return,
        .replace => if (c == 'o') {
            a.focus = .code;
            try a.saveTo(d, a.prompt_path);
        },
        .discard => if (c == 'd') try changes.discardNow(a),
        .overwrite => if (c == 'o') {
            a.focus = .code;
            const ok = try a.save(d, true);
            if (a.all and ok) try a.saveAll();
        } else if (c == 'r') {
            a.focus = .code;
            // Pretend to be clean so the disk version is taken; undo has ours.
            d.saved_id = d.id;
            d.stamp = null;
            d.conflict = false;
            _ = try d.checkDisk();
            if (a.all) try a.saveAll();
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
            for (a.docs.items) |x| if (x.dirty() and x.job == null) {
                a.bring(x);
                if (!try a.save(x, false)) return;
            };
            a.then = .quit;
            try a.finishSaves();
        },
    }
}

pub fn press(a: *App, code: u21, mods: term.Mods) !void {
    if (a.menu.isOpen()) return menu.press(a, code);
    if (a.focus == .settings) return panel.press(a, code, mods);
    if (a.focus == .terminal) return terminal.press(a, code, mods);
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
    changes.closeCard(a);
    if (a.focus == .code and !a.chord) if (a.file()) |d| {
        if (d.view == .search and try hunt.press(a, code, mods)) return;
        if (d.view == .keymap and try keymap.press(a, code, mods)) return;
    };
    if (a.focus == .code) {
        if (try intel.press(a, code, mods)) return;
        if (!a.chord and try @import("follow.zig").press(a, code, mods)) return;
        if (!a.chord and try @import("../zeta/view.zig").press(a, code, mods)) return;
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
    if (a.focus == .code and a.file() == null and try home.press(a, code, mods)) return;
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
                if (a.focus == .pick) try picker.query(a);
            }
            return;
        }
        if (code == 'v' and mods.ctrl) return a.paste();
    }
    if (a.focus == .find or a.focus == .replace) if (try search.press(a, code, mods)) return;
    switch (a.focus) {
        .pick => {
            if (try picker.press(a, code, mods)) return;
            const n = a.items.items.len;
            defer if (a.focus == .pick) {
                a.pick.follow = true;
            };
            const page: usize = 10;
            switch (code) {
                key.enter => return picker.choose(a),
                key.up => if (try picker.recall(a, true)) return else if (n > 0) {
                    a.item = (a.item + n - 1) % n;
                    try picker.moved(a);
                },
                key.down => if (try picker.recall(a, false)) return else if (n > 0) {
                    a.item = (a.item + 1) % n;
                    try picker.moved(a);
                },
                // Go into the folder, to look for one inside it.
                key.tab => if (a.mode == .projects and a.item < n) {
                    try a.pick_in.set(a.gpa, a.print("{s}/", .{a.short(a.places.items[a.items.items[a.item].index])}));
                    a.pick_in.all = false;
                    return picker.query(a);
                },
                key.page_up, key.page_down => {
                    a.item = if (code == key.page_up) a.item -| page else @min(a.item + page, n -| 1);
                    try picker.moved(a);
                },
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
                a.p.replacing = true;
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
    if (a.chord) {
        a.chord = false;
        a.msg_len = 0;
        if (a.focus == .code and code >= '1' and code <= '9') {
            const d = a.doc() orelse return;
            if (d.view == .text) try folding.closeAll(d, code - '0', null);
            return;
        }
        for (chords) |x| if (x.code == code and (x.held orelse mods.ctrl) == mods.ctrl) return a.command(x.cmd);
        return;
    }
    if (a.lookup(code, mods)) |c| return a.command(c);
    if (code == 'k' and mods.ctrl and !mods.alt and !mods.shift) {
        a.chord = true;
        return a.say(false, "Ctrl+K …", .{});
    }
    if (a.focus != .code) return;
    const d = a.doc() orelse return;
    if (d.image != null or d.view != .text) return;
    const page: usize = @intCast(@max(a.p.code.h - a.p.extra - 2, 1));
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
        if (m == .page_up or m == .page_down) folding.scroll(d, page, m == .page_up, 1);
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

pub fn unname(a: *App) void {
    a.naming = null;
    if (a.focus == .name) a.focus = .tree;
}

pub fn escape(a: *App) void {
    switch (a.focus) {
        .name => a.unname(),
        .prompt => {
            a.then = .nothing;
            a.all = false;
            a.focus = .code;
        },
        .pick => {
            if (a.pick.menu) {
                a.pick.menu = false;
                return;
            }
            picker.closed(a);
            if (a.mode == .goto or a.mode == .outline) a.unpeek();
            a.focus = .code;
        },
        .tree, .git, .message => a.focus = .code,
        .settings, .terminal => {},
        .find, .replace => {
            a.p.find_open = false;
            a.focus = .code;
        },
        .code => if (a.doc()) |d| {
            if (d.sels.items.len > 1) d.select(d.main()) else if (a.p.find_open) a.p.find_open = false else if (!d.main().empty()) d.select(.at(d.main().head)) else a.run.open = false;
        } else if (a.p.find_open) {
            a.p.find_open = false;
        } else {
            a.run.open = false;
        },
    }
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
