//! Everything the editor can be told to do: its commands with their keys, and
//! what each one does.
const std = @import("std");
const terminal = @import("../project/terminal.zig");
const view = @import("../preview/view.zig");
const term = @import("../screen/term.zig");
const files = @import("../project/files.zig");
const doc_mod = @import("../text/doc.zig");
const panes = @import("panes.zig");
const folding = @import("../text/rows.zig");
const Doc = doc_mod.Doc;
const runner = @import("../project/run.zig");
const settings = @import("../settings/settings.zig");
const Bind = settings.Bind;
const bindName = settings.bindName;
const projects = @import("../project/projects.zig");
const panel = @import("../settings/panel.zig");
const pages = @import("../preview/page.zig");
const intel = @import("../lsp/intel.zig");
const changes = @import("../git/changes.zig");
const notebook = @import("../notebook/notebook.zig");
const menu = @import("menu.zig");
const updates = @import("../update.zig");
const keymap = @import("keymap.zig");
const key = term.key;

const copy = @import("clipboard.zig").copy;
const paste = @import("clipboard.zig").paste;
const save = @import("documents.zig").save;
const moving = @import("../project/moving.zig");
const App = @import("ui.zig").App;
const explain = @import("ui.zig").App.explain;

pub const Cmd = enum { terminal, terminal_new, terminal_close, terminal_right, terminal_down, terminal_left, terminal_up, dock_left, dock_bottom, dock_right, terminal_settings, fill, projects, settings, themes, icon_themes, language, keymap, settings_file, log, reopen, open, commands, save, save_as, save_all, new, close, next_tab, prev_tab, find, replace, find_next, find_prev, grep, goto, sidebar, side_flip, focus_tree, minimap, undo, redo, cut, copy, paste, select_all, select_line, add_next, add_all, cursor_up, cursor_down, line_up, line_down, duplicate, duplicate_up, delete_line, line_below, line_above, bracket, grow, shrink, comment, indent, outdent, definition, references, documentation, rename_symbol, format, suggest, signature, actions, preview, preview_side, go_back, problems, next_problem, prev_problem, servers, server_log, restart_servers, hints, bigger, smaller, normal_size, all_bigger, all_smaller, all_normal, git_panel, outline, symbols, tab_switcher, run_file, run_project, run_again, run_stop, run_panel, changes, next_change, prev_change, toggle_change, toggle_changes, undo_change, undo_move, file_history, stash, stashes, amend, blame, commit, stage_all, unstage_all, branches, fetch, pull, push, new_here, folder_here, fold_all, code_fold, code_unfold, code_toggle, code_fold_all, code_unfold_all, code_fold_deep, code_unfold_deep, wrap, as_text, note_run, note_run_next, note_run_all, note_interrupt, note_restart, note_add_code, note_add_text, note_kind, note_up, note_down, note_delete, note_clear, split_right, split_down, split_left, split_up, view_left, view_right, view_up, view_down, view_next, zeta_menu, zeta_login, zeta_logout, zeta_refresh, zeta_account, zeta_privacy, zeta_provider, zeta_buffer, zeta_language, zeta_all, zeta_mode, zeta_clear, zeta_show, zeta_accept, zeta_word, zeta_line, zeta_dismiss, update, notes, reload, quit };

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

// The keys are those of the terminal edition, where some never arrive, so
// the first one listed works in both.
pub const commands = [_]Entry{
    .{ .cmd = .open, .title = "Open file", .keys = &.{ctrl('e')} },
    .{ .cmd = .projects, .title = "Open project", .keys = &.{ctrl('r')} },
    .{ .cmd = .commands, .title = "All commands", .keys = &.{ ctrl('p'), .{ .code = key.f1 }, ctrlShift('p') } },
    .{ .cmd = .settings, .title = "Settings", .keys = &.{ alt(','), ctrl(',') } },
    .{ .cmd = .themes, .title = "Change theme", .keys = &.{alt('t')} },
    .{ .cmd = .icon_themes, .title = "Change icon theme", .keys = &.{} },
    .{ .cmd = .language, .title = "Change language", .keys = &.{} },
    .{ .cmd = .keymap, .title = "Open keymap", .keys = &.{} },
    .{ .cmd = .settings_file, .title = "Open settings file", .keys = &.{} },
    .{ .cmd = .save, .title = "Save", .keys = &.{ctrl('s')} },
    .{ .cmd = .save_as, .title = "Save as", .keys = &.{altShift('s')} },
    .{ .cmd = .save_all, .title = "Save all", .keys = &.{} },
    .{ .cmd = .new, .title = "New file", .keys = &.{ctrl('n')} },
    .{ .cmd = .close, .title = "Close tab", .keys = &.{ctrl('w')} },
    .{ .cmd = .reopen, .title = "Reopen closed tab", .keys = &.{ altShift('t'), ctrlShift('t') } },
    .{ .cmd = .next_tab, .title = "Next tab", .keys = &.{ alt(key.right), ctrl(key.page_down) } },
    .{ .cmd = .prev_tab, .title = "Previous tab", .keys = &.{ alt(key.left), ctrl(key.page_up) } },
    .{ .cmd = .tab_switcher, .title = "Go to a recent tab", .keys = &.{ ctrl('`'), ctrl(key.tab), ctrlShift(key.tab) } },
    .{ .cmd = .split_right, .title = "Split right", .keys = &.{ ctrl('\\'), altShift('\\') } },
    .{ .cmd = .split_down, .title = "Split down", .keys = &.{} },
    .{ .cmd = .split_left, .title = "Split left", .keys = &.{} },
    .{ .cmd = .split_up, .title = "Split up", .keys = &.{} },
    .{ .cmd = .view_right, .title = "Go to the view on the right", .keys = &.{} },
    .{ .cmd = .view_left, .title = "Go to the view on the left", .keys = &.{} },
    .{ .cmd = .view_up, .title = "Go to the view above", .keys = &.{} },
    .{ .cmd = .view_down, .title = "Go to the view below", .keys = &.{} },
    .{ .cmd = .view_next, .title = "Go to the next view", .keys = &.{alt('w')} },
    .{ .cmd = .find, .title = "Find", .keys = &.{ctrl('f')} },
    .{ .cmd = .replace, .title = "Find and replace", .keys = &.{ctrl('h')} },
    .{ .cmd = .find_next, .title = "Next match", .keys = &.{.{ .code = key.f1 + 2 }} },
    .{ .cmd = .find_prev, .title = "Previous match", .keys = &.{.{ .code = key.f1 + 2, .mods = .{ .shift = true } }} },
    .{ .cmd = .grep, .title = "Search in all files", .keys = &.{ alt('f'), ctrlShift('f') } },
    .{ .cmd = .goto, .title = "Go to line", .keys = &.{ctrl('g')} },
    .{ .cmd = .outline, .title = "Go to a name in this file", .keys = &.{ alt('o'), ctrlShift('o') } },
    .{ .cmd = .symbols, .title = "Go to a name in the project", .keys = &.{ctrl('t')} },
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
    .{ .cmd = .zeta_menu, .title = "Zeta edit predictions menu", .keys = &.{.{ .code = 'i', .mods = .{ .ctrl = true, .alt = true, .shift = true } }} },
    .{ .cmd = .zeta_login, .title = "Sign in to Zed for Zeta", .keys = &.{} },
    .{ .cmd = .zeta_logout, .title = "Sign out of Zed", .keys = &.{} },
    .{ .cmd = .zeta_refresh, .title = "Refresh Zed account and usage", .keys = &.{} },
    .{ .cmd = .zeta_account, .title = "Open Zed account", .keys = &.{} },
    .{ .cmd = .zeta_privacy, .title = "Zed privacy policy", .keys = &.{} },
    .{ .cmd = .zeta_provider, .title = "Turn Zeta on or off", .keys = &.{} },
    .{ .cmd = .zeta_buffer, .title = "Toggle edit predictions for this buffer", .keys = &.{.{ .code = 'e', .mods = .{ .ctrl = true, .alt = true, .shift = true } }} },
    .{ .cmd = .zeta_language, .title = "Toggle predictions for this language", .keys = &.{} },
    .{ .cmd = .zeta_all, .title = "Toggle automatic predictions for all files", .keys = &.{} },
    .{ .cmd = .zeta_mode, .title = "Switch Zeta preview mode", .keys = &.{} },
    .{ .cmd = .zeta_clear, .title = "Clear Zeta edit history", .keys = &.{} },
    .{ .cmd = .zeta_show, .title = "Predict edit at cursor", .keys = &.{alt('\\')} },
    .{ .cmd = .zeta_accept, .title = "Accept Zeta prediction", .keys = &.{ alt('l'), alt(key.tab) } },
    .{ .cmd = .zeta_word, .title = "Accept next word of prediction", .keys = &.{alt('k')} },
    .{ .cmd = .zeta_line, .title = "Accept next line of prediction", .keys = &.{alt('j')} },
    .{ .cmd = .zeta_dismiss, .title = "Dismiss Zeta prediction", .keys = &.{} },
    .{ .cmd = .bracket, .title = "Go to matching bracket", .keys = &.{ ctrlShift('\\'), alt('\\') } },
    .{ .cmd = .grow, .title = "Select more around the cursor", .keys = &.{altShift(key.right)} },
    .{ .cmd = .shrink, .title = "Select less again", .keys = &.{altShift(key.left)} },
    .{ .cmd = .comment, .title = "Toggle comment", .keys = &.{ctrl('/')} },
    .{ .cmd = .indent, .title = "Indent", .keys = &.{ctrl(']')} },
    .{ .cmd = .outdent, .title = "Outdent", .keys = &.{ctrl('[')} },
    .{ .cmd = .definition, .title = "Go to definition", .keys = &.{.{ .code = key.f1 + 11 }} },
    .{ .cmd = .references, .title = "Find all references", .keys = &.{ .{ .code = key.f1 + 11, .mods = .{ .shift = true } }, .{ .code = key.f1 + 11, .mods = .{ .alt = true } } } },
    .{ .cmd = .go_back, .title = "Go back", .keys = &.{ .{ .code = key.left, .mods = .{ .ctrl = true, .alt = true } }, .{ .code = '-', .mods = .{ .ctrl = true, .alt = true } } } },
    .{ .cmd = .documentation, .title = "Show documentation", .keys = &.{alt('k')} },
    .{ .cmd = .rename_symbol, .title = "Rename symbol", .keys = &.{.{ .code = key.f1 + 1 }} },
    .{ .cmd = .suggest, .title = "Show suggestions", .keys = &.{alt('/')} },
    .{ .cmd = .signature, .title = "Show parameters", .keys = &.{altShift('/')} },
    .{ .cmd = .actions, .title = "Fixes and code actions", .keys = &.{ctrl('.')} },
    .{ .cmd = .format, .title = "Format file", .keys = &.{altShift('f')} },
    .{ .cmd = .next_problem, .title = "Go to next problem", .keys = &.{.{ .code = key.f1 + 7 }} },
    .{ .cmd = .prev_problem, .title = "Go to previous problem", .keys = &.{.{ .code = key.f1 + 7, .mods = .{ .shift = true } }} },
    .{ .cmd = .problems, .title = "List problems", .keys = &.{ alt('p'), ctrlShift('m') } },
    .{ .cmd = .hints, .title = "Show or hide inlay hints", .keys = &.{altShift('h')} },
    .{ .cmd = .servers, .title = "Language servers", .keys = &.{} },
    .{ .cmd = .log, .title = "Open log", .keys = &.{} },
    .{ .cmd = .server_log, .title = "Language server log", .keys = &.{} },
    .{ .cmd = .restart_servers, .title = "Restart language servers", .keys = &.{} },
    .{ .cmd = .run_file, .title = "Run this file", .keys = &.{ctrl(' ')} },
    .{ .cmd = .run_project, .title = "Run the project", .keys = &.{ctrlShift(' ')} },
    .{ .cmd = .run_again, .title = "Run the same again", .keys = &.{} },
    .{ .cmd = .run_stop, .title = "Stop what is running", .keys = &.{} },
    .{ .cmd = .terminal, .title = "Show or hide the terminal", .keys = &.{ctrl('j')} },
    .{ .cmd = .terminal_new, .title = "New terminal", .keys = &.{ctrlShift('`')} },
    .{ .cmd = .terminal_close, .title = "Close this terminal", .keys = &.{} },
    .{ .cmd = .terminal_right, .title = "Split the terminal to the right", .keys = &.{ctrlShift('5')} },
    .{ .cmd = .terminal_down, .title = "Split the terminal downwards", .keys = &.{} },
    .{ .cmd = .terminal_left, .title = "Split the terminal to the left", .keys = &.{} },
    .{ .cmd = .terminal_up, .title = "Split the terminal upwards", .keys = &.{} },
    .{ .cmd = .dock_left, .title = "Terminal on the left", .keys = &.{} },
    .{ .cmd = .dock_bottom, .title = "Terminal at the bottom", .keys = &.{} },
    .{ .cmd = .dock_right, .title = "Terminal on the right", .keys = &.{} },
    .{ .cmd = .fill, .title = "Fill the window with this view, or stop that", .keys = &.{.{ .code = key.escape, .mods = .{ .shift = true } }} },
    .{ .cmd = .terminal_settings, .title = "Terminal settings", .keys = &.{} },
    .{ .cmd = .run_panel, .title = "Show or hide the output panel", .keys = &.{alt('r')} },
    .{ .cmd = .bigger, .title = "Make code bigger", .keys = &.{ alt('='), ctrl('=') } },
    .{ .cmd = .smaller, .title = "Make code smaller", .keys = &.{ alt('-'), ctrl('-') } },
    .{ .cmd = .normal_size, .title = "Code in the usual size", .keys = &.{ alt('0'), ctrl('0') } },
    .{ .cmd = .all_bigger, .title = "Make everything bigger", .keys = &.{ctrlShift('=')} },
    .{ .cmd = .all_smaller, .title = "Make everything smaller", .keys = &.{ctrlShift('-')} },
    .{ .cmd = .all_normal, .title = "Everything in the usual size", .keys = &.{ctrlShift('0')} },
    .{ .cmd = .git_panel, .title = "Git panel", .keys = &.{ alt('g'), ctrlShift('g') } },
    .{ .cmd = .changes, .title = "Show or hide changes in this file", .keys = &.{alt('c')} },
    .{ .cmd = .next_change, .title = "Go to next change", .keys = &.{.{ .code = key.f1 + 6 }} },
    .{ .cmd = .prev_change, .title = "Go to previous change", .keys = &.{.{ .code = key.f1 + 6, .mods = .{ .shift = true } }} },
    .{ .cmd = .toggle_change, .title = "Show or hide the committed text here", .keys = &.{ctrl('\'')} },
    .{ .cmd = .toggle_changes, .title = "Show or hide the committed text of all changes", .keys = &.{ctrlShift('\'')} },
    .{ .cmd = .undo_change, .title = "Restore committed text here", .keys = &.{alt('z')} },
    .{ .cmd = .blame, .title = "Show or hide inline blame", .keys = &.{altShift('b')} },
    .{ .cmd = .commit, .title = "Commit", .keys = &.{altShift('g')} },
    .{ .cmd = .amend, .title = "Amend the last commit", .keys = &.{} },
    .{ .cmd = .file_history, .title = "History of this file", .keys = &.{} },
    .{ .cmd = .stash, .title = "Stash all changes", .keys = &.{} },
    .{ .cmd = .stashes, .title = "List stashes", .keys = &.{} },
    .{ .cmd = .stage_all, .title = "Stage all changes", .keys = &.{} },
    .{ .cmd = .unstage_all, .title = "Unstage all changes", .keys = &.{} },
    .{ .cmd = .branches, .title = "Switch branch", .keys = &.{altShift('c')} },
    .{ .cmd = .fetch, .title = "Fetch", .keys = &.{} },
    .{ .cmd = .pull, .title = "Pull", .keys = &.{} },
    .{ .cmd = .push, .title = "Push", .keys = &.{} },
    .{ .cmd = .new_here, .title = "New file in this folder", .keys = &.{alt('n')} },
    .{ .cmd = .folder_here, .title = "New folder in this folder", .keys = &.{altShift('n')} },
    .{ .cmd = .undo_move, .title = "Undo the last move or rename of a file", .keys = &.{} },
    .{ .cmd = .fold_all, .title = "Close all folders in the sidebar", .keys = &.{} },
    .{ .cmd = .code_fold, .title = "Fold", .keys = &.{ctrlShift('[')} },
    .{ .cmd = .code_unfold, .title = "Unfold", .keys = &.{ctrlShift(']')} },
    .{ .cmd = .code_toggle, .title = "Toggle fold", .keys = &.{} },
    .{ .cmd = .code_fold_all, .title = "Fold all", .keys = &.{} },
    .{ .cmd = .code_unfold_all, .title = "Unfold all", .keys = &.{} },
    .{ .cmd = .code_fold_deep, .title = "Fold with everything inside", .keys = &.{} },
    .{ .cmd = .code_unfold_deep, .title = "Unfold with everything inside", .keys = &.{} },
    .{ .cmd = .wrap, .title = "Wrap long lines in this file", .keys = &.{altShift('z')} },
    .{ .cmd = .preview, .title = "Show or hide the preview", .keys = &.{ altShift('v'), ctrlShift('v') } },
    .{ .cmd = .preview_side, .title = "Show or hide the preview beside the text", .keys = &.{} },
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
    .{ .cmd = .update, .title = "Check for updates", .keys = &.{} },
    .{ .cmd = .notes, .title = "View release notes", .keys = &.{} },
    .{ .cmd = .reload, .title = "Reload", .keys = &.{} },
    .{ .cmd = .quit, .title = "Quit", .keys = &.{ctrl('q')} },
};

/// Keys that come after Ctrl+K, with or without Ctrl; the same as in Zed.
const Chord = struct { code: u21, cmd: Cmd, held: ?bool = null };
pub const chords = [_]Chord{
    .{ .code = 'l', .cmd = .code_toggle },
    .{ .code = '0', .cmd = .code_fold_all },
    .{ .code = 'j', .cmd = .code_unfold_all },
    .{ .code = '[', .cmd = .code_fold_deep },
    .{ .code = ']', .cmd = .code_unfold_deep },
    .{ .code = 'z', .cmd = .wrap },
    .{ .code = 'v', .cmd = .preview_side },
    .{ .code = 't', .cmd = .themes },
    .{ .code = 's', .cmd = .keymap },
    .{ .code = 'm', .cmd = .language },
    .{ .code = key.right, .cmd = .split_right, .held = false },
    .{ .code = key.down, .cmd = .split_down, .held = false },
    .{ .code = key.left, .cmd = .split_left, .held = false },
    .{ .code = key.up, .cmd = .split_up, .held = false },
    .{ .code = key.right, .cmd = .view_right, .held = true },
    .{ .code = key.down, .cmd = .view_down, .held = true },
    .{ .code = key.left, .cmd = .view_left, .held = true },
    .{ .code = key.up, .cmd = .view_up, .held = true },
};

pub fn titleOf(c: Cmd) []const u8 {
    for (commands) |e| if (e.cmd == c) return e.title;
    return "";
}

/// What does nothing in a tab without text.
fn needsText(c: Cmd) bool {
    return switch (c) {
        .save, .save_as, .undo, .redo, .cut, .copy, .select_all, .select_line, .find, .replace, .find_next, .find_prev, .goto, .outline, .as_text, .preview, .preview_side, .add_next, .add_all, .cursor_up, .cursor_down, .line_up, .line_down, .duplicate, .duplicate_up, .delete_line, .line_below, .line_above, .bracket, .grow, .shrink, .comment, .indent, .outdent, .definition, .references, .documentation, .rename_symbol, .format, .suggest, .signature, .actions, .toggle_change, .toggle_changes, .undo_change, .next_change, .prev_change, .next_problem, .prev_problem, .changes, .file_history, .wrap, .code_fold, .code_unfold, .code_toggle, .code_fold_all, .code_unfold_all, .code_fold_deep, .code_unfold_deep => true,
        else => false,
    };
}

pub fn command(a: *App, c: Cmd) anyerror!void {
    if (a.focus == .terminal and try terminal.does(a, c)) return;
    if (c == .copy and try runner.copy(a)) return;
    if (c == .undo_move or c == .undo and a.focus == .tree and a.moving.done.items.len > 0) return moving.undo(a);
    if (a.focus == .code) if (a.file()) |d| if (d.view == .search or d.view == .keymap) {
        if (d.view == .search and try @import("hunt.zig").command(a, c)) return;
        if (needsText(c)) return;
    };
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
    if ((c == .next_problem or c == .prev_problem) and a.zeta.ready) a.zeta.next_trigger = "diagnostic_navigation";
    if (try changes.command(a, c)) return;
    if (try notebook.command(a, c)) return;
    switch (c) {
        .zeta_menu, .zeta_login, .zeta_logout, .zeta_refresh, .zeta_account, .zeta_privacy, .zeta_provider, .zeta_buffer, .zeta_language, .zeta_all, .zeta_mode, .zeta_clear, .zeta_show, .zeta_accept, .zeta_word, .zeta_line, .zeta_dismiss => return @import("../zeta/view.zig").command(a, c),
        .open => return a.openPicker(.files),
        .commands => return a.openPicker(.commands),
        .grep => return @import("hunt.zig").open(a),
        .goto => return a.openPicker(.goto),
        .outline => {
            const d = a.doc() orelse return;
            if (d.view == .notebook) return a.say(false, "Press Enter to be in a cell first", .{});
            if (d.view != .text or d.image != null) return a.say(false, "There are no names to list here", .{});
            return a.openPicker(.outline);
        },
        .symbols => return a.openPicker(.symbols),
        .tab_switcher => return a.openPicker(.tabs),
        .run_file => return if (runner.canRun(a, false) or a.doc() == null) runner.start(a, false) else a.command(.suggest),
        .run_project => return if (runner.canRun(a, true) or a.doc() == null) runner.start(a, true) else a.command(.signature),
        .run_again => return runner.again(a),
        .run_stop => return if (a.run.job != null) runner.stop(a) else a.say(false, "Nothing is running", .{}),
        .terminal => return terminal.toggle(a),
        .terminal_new => return terminal.new(a),
        .terminal_close => return terminal.closeFront(a),
        .terminal_right => return terminal.split(a, .right),
        .terminal_down => return terminal.split(a, .down),
        .terminal_left => return terminal.split(a, .left),
        .terminal_up => return terminal.split(a, .up),
        .dock_left => return terminal.move(a, .left),
        .dock_bottom => return terminal.move(a, .bottom),
        .dock_right => return terminal.move(a, .right),
        .fill => {
            if (a.focus == .terminal) return terminal.full(a);
            a.focus = .code;
            a.filled = if (a.filled == .view) .none else .view;
            return;
        },
        .terminal_settings => return @import("../settings/panel.zig").open(a, .terminal),
        .run_panel => {
            if (a.run.open) a.run.open = false else runner.show(a);
            return;
        },
        .projects => return a.openPicker(.projects),
        .settings => return panel.open(a, a.panel.page),
        .preview => return pages.toggle(a),
        .preview_side => return view.beside(a),
        .themes => return a.openPicker(.themes),
        .icon_themes => return a.openPicker(.icon_themes),
        .language => {
            const d = a.doc() orelse return;
            if (d.view != .text or d.binary or d.image != null) return a.say(false, "Only text has a language", .{});
            return a.openPicker(.languages);
        },
        .keymap => return keymap.open(a),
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
            const blank: *Doc = try .create(a.gpa, a.io);
            try a.docs.append(a.gpa, blank);
            return a.showDoc(blank);
        },
        .sidebar => {
            // A view that fills the window hides it as well.
            a.set.side_open = a.filled == .view or !a.set.side_open;
            if (a.filled == .view) a.filled = .none;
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
            for (a.tree.rows) |row| if (row.dir and row.open and row.depth > 0) try a.tree.setOpen(row.path, false);
            _ = try a.refreshTree();
            return;
        },
        .save_all => {
            return a.saveAll();
        },
        .update => return updates.check(a),
        .notes => return updates.notes(a, updates.version),
        .reload => {
            // Asks about unsaved files, as quitting does.
            try a.command(.quit);
            a.reloading = true;
            return;
        },
        .quit => {
            a.reloading = false;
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
        .split_right, .split_down, .split_left, .split_up => {
            const d = a.file() orelse return;
            const v = try panes.split(a, a.p, switch (c) {
                .split_right => .right,
                .split_down => .down,
                .split_left => .left,
                else => .up,
            }) orelse return panes.tooMany(a);
            try a.enter(v);
            return a.showDoc(d);
        },
        .view_right, .view_left, .view_up, .view_down => {
            const v = panes.beside(a, a.p, switch (c) {
                .view_right => .right,
                .view_down => .down,
                .view_left => .left,
                else => .up,
            }) orelse return;
            return a.enter(v);
        },
        .view_next => {
            const i = std.mem.findScalar(*panes.Pane, a.views.items, a.p) orelse return;
            a.focus = .code;
            return a.enter(a.views.items[(i + 1) % a.views.items.len]);
        },
        .servers => return intel.click(a, .servers),
        .log => {
            const p = @import("../log.zig").path() orelse return a.say(true, "There is no log: it is turned off, or its folder cannot be written to", .{});
            try a.openPath(p);
            _ = try a.checkDisk();
            if (a.doc()) |d| {
                d.select(.at(d.buf.len()));
                d.reveal = .center;
            }
        },
        .server_log => return intel.anyLog(a),
        .restart_servers => return intel.restartAll(a),
        .problems => return intel.problems(a),
        .go_back => return intel.back(a),
        .bigger => return a.zoom(1),
        .smaller => return a.zoom(-1),
        .normal_size => return a.zoom(0),
        .all_bigger => return a.zoomAll(1),
        .all_smaller => return a.zoomAll(-1),
        .all_normal => return a.zoomAll(0),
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
            if (try intel.format.start(a, whole, true)) return;
            _ = try a.save(whole, false);
            return;
        },
        .save_as => {
            a.ask(.save_as);
            return a.prompt_in.set(a.gpa, if (whole.path) |p| files.relative(a.root, p) orelse p else "");
        },
        .close => {
            const elsewhere = for (a.views.items) |v| {
                if (v != a.p and v.indexOf(whole) != null) break true;
            } else false;
            if (elsewhere) return a.closeTab(a.p, whole);
            if (whole.dirty()) return a.ask(.close);
            if (whole.job != null) return a.say(true, "Still saving {s}", .{whole.name()});
            return a.closeDoc(whole);
        },
        .next_tab => return a.show((a.p.front + 1) % a.p.tabs.items.len),
        .prev_tab => return a.show((a.p.front + a.p.tabs.items.len - 1) % a.p.tabs.items.len),
        else => {},
    }
    if (try view.command(a, c)) return;
    const d = a.doc() orelse return;
    if (d.image != null) return;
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
        .format => {
            _ = try intel.format.start(a, d, false);
            return;
        },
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
            return d.select(.{ .anchor = lo, .head = if (d.buf.settled(l)) d.buf.after(l) orelse d.buf.len() else s.hi() });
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
        .code_fold => folding.close(d),
        .code_unfold => {
            _ = folding.open(d);
        },
        .code_toggle => if (folding.folded(d, d.buf.lineOf(d.main().head))) {
            _ = folding.open(d);
        } else folding.close(d),
        .code_fold_all => folding.closeAll(d, null, null),
        .code_unfold_all => {
            d.folds.clearRetainingCapacity();
            d.reveal = .yes;
        },
        .code_fold_deep => folding.deep(d, true),
        .code_unfold_deep => folding.deep(d, false),
        .wrap => {
            d.wrapped = !a.wraps(d);
            d.reveal = .yes;
        },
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

pub fn keyName(a: *App, c: Cmd) []const u8 {
    const k = a.keysOf(c);
    if (k.len > 0) return bindName(a.frame.allocator(), k[0]);
    for (chords) |x| if (x.cmd == c) return a.print("Ctrl+K {s}", .{bindName(a.frame.allocator(), .{ .code = x.code, .mods = .{ .ctrl = x.held orelse false } })});
    return "";
}

pub fn lookup(a: *const App, code: u21, mods: term.Mods) ?Cmd {
    for (commands) |c| {
        switch (c.cmd) {
            .zeta_show => if (a.set.edit_prediction_provider == .none or a.set.disable_ai) continue,
            .zeta_word, .zeta_line, .zeta_accept => continue, // handled in context
            else => {},
        }
        for (a.keysOf(c.cmd)) |b| if (b.code == code and b.mods == mods) return c.cmd;
    }
    return null;
}
