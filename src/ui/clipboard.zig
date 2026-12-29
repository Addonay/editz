//! Copying and pasting.
const std = @import("std");
const term = @import("../screen/term.zig");
const doc_mod = @import("../text/doc.zig");
const Doc = doc_mod.Doc;
const picker = @import("picker.zig");
const panel = @import("../settings/panel.zig");
const table = @import("../preview/table.zig");
const key = term.key;

const App = @import("ui.zig").App;
const explain = @import("ui.zig").App.explain;

pub fn toClipboard(a: *App, s: []const u8) !void {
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

pub fn copy(a: *App, cutting: bool) !void {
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

pub fn paste(a: *App) !void {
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

pub fn pasteText(a: *App, raw: []const u8) !void {
    if (raw.len == 0 or a.intel.menu) return;
    switch (a.focus) {
        .find => {
            try a.find_in.insert(a.gpa, raw);
            return a.research(true);
        },
        .replace => return a.replace_in.insert(a.gpa, raw),
        .name => return a.name_in.insert(a.gpa, raw),
        .pick => {
            try a.pick_in.insert(a.gpa, raw);
            return picker.query(a);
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
