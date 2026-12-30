//! Going to where something is defined or used, and back.
const std = @import("std");
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const noteVersions = @import("edits.zig").noteVersions;
const Place = @import("intel.zig").Place;
const cellOfUri = @import("positions.zig").cellOfUri;
const offset = @import("positions.zig").offset;
const position = @import("positions.zig").position;
const serverAt = @import("positions.zig").serverAt;
const serverFor = @import("positions.zig").serverFor;
const uriOf = @import("positions.zig").uriOf;

/// Show a file, or a cell of a notebook, and return its text.
fn goToPlace(a: *App, path: []const u8, cell: usize) !?*Doc {
    try a.openPath(path);
    const f = a.file() orelse return null;
    if (f.path == null or !std.mem.eql(u8, f.path.?, path)) return null;
    const n = f.note orelse return f;
    if (cell == 0 or f.view != .notebook) return f;
    for (n.cells.items, 0..) |c, i| if (c.doc.uid == cell) {
        n.sel = i;
        n.editing = true;
        n.seek = true;
        return c.doc;
    };
    return null;
}
pub fn goTo(a: *App, u: []const u8) !?*Doc {
    if (cellOfUri(a, u)) |c| {
        const path = try a.gpa.dupe(u8, c.owner.?.path orelse return null);
        defer a.gpa.free(path);
        return goToPlace(a, path, c.uid);
    }
    const path = try lsp.pathOf(a.gpa, u) orelse return null;
    defer a.gpa.free(path);
    return goToPlace(a, path, 0);
}

/// Remember this spot for "Go back".
pub fn remember(a: *App, d: *Doc) !void {
    const p = (d.owner orelse d).path orelse return;
    const t = &a.intel.trail;
    if (t.items.len >= 100) a.gpa.free(t.orderedRemove(0).path);
    const own = try a.gpa.dupe(u8, p);
    errdefer a.gpa.free(own);
    try t.append(a.gpa, .{ .path = own, .pos = d.main().head, .cell = if (d.owner != null) d.uid else 0 });
}
pub fn back(a: *App) !void {
    const x = a.intel.trail.pop() orelse return a.say(false, "Nowhere to go back to", .{});
    defer a.gpa.free(x.path);
    const d = try goToPlace(a, x.path, x.cell) orelse return;
    d.select(.at(x.pos));
    d.reveal = .center;
}

pub fn visit(a: *App, p: Place) !void {
    if (a.doc()) |d| try remember(a, d);
    const d = try goToPlace(a, p.path, p.cell) orelse return;
    d.select(.{ .anchor = offset(d, p.line, p.col, p.utf16), .head = offset(d, p.line, p.col + p.len, p.utf16) });
    d.reveal = .center;
}

/// Ask about the place at `pos`.
pub fn ask(a: *App, kind: lsp.Kind, pos: usize) !void {
    return askIn(a, a.doc() orelse return, kind, pos);
}
pub fn askIn(a: *App, d: *Doc, kind: lsp.Kind, pos: usize) !void {
    const quiet = kind == .prediction_context or kind == .prediction_type or kind == .link or kind == .hover or kind == .signature or kind == .completion;
    const s = serverFor(a, d, if (kind == .link or kind == .prediction_context) .definition else kind) orelse {
        if (quiet) return;
        const any = serverAt(d, 0) orelse serverAt(d, 1) orelse return a.say(false, "No language server is running for this file", .{});
        return a.say(false, "{s} cannot do that", .{any.name()});
    };
    const u = try uriOf(a.gpa, d);
    defer a.gpa.free(u);
    const doc: struct { uri: []const u8 } = .{ .uri = u };
    const at = position(d, pos, s.utf16);
    const about: lsp.About = .{ .doc = d.uid, .version = d.version, .pos = pos };
    switch (kind) {
        .hover => try s.request(kind, "textDocument/hover", about, .{ .textDocument = doc, .position = at }),
        .signature => {
            try s.request(kind, "textDocument/signatureHelp", about, .{ .textDocument = doc, .position = at });
            a.intel.sig_on = true;
        },
        .definition, .link, .prediction_context => try s.request(kind, "textDocument/definition", about, .{ .textDocument = doc, .position = at }),
        .prediction_type => try s.request(kind, "textDocument/typeDefinition", about, .{ .textDocument = doc, .position = at }),
        .references => try s.request(kind, "textDocument/references", about, .{ .textDocument = doc, .position = at, .context = .{ .includeDeclaration = true } }),
        .completion => try s.request(kind, "textDocument/completion", about, .{ .textDocument = doc, .position = at }),
        .format => try s.request(kind, "textDocument/formatting", about, .{ .textDocument = doc, .options = .{ .tabSize = d.indent, .insertSpaces = !d.tabs } }),
        else => {},
    }
}

/// Ask for the names in the file, or for those in the project that fit.
/// False when there is nobody to ask.
pub fn symbols(a: *App, fitting: ?[]const u8) !bool {
    if (fitting) |q| {
        const s = blk: {
            if (a.doc()) |d| if (serverFor(a, d, .all_symbols)) |s| break :blk s;
            for (a.intel.client.servers.items) |s| if (s.state == .running and s.caps.contains(.all_symbols)) break :blk s;
            a.say(false, "No running language server can list the names in a project", .{});
            return false;
        };
        try s.request(.all_symbols, "workspace/symbol", .{}, .{ .query = q });
        return true;
    }
    const d = a.doc() orelse return false;
    const s = serverFor(a, d, .symbols) orelse return false;
    const u = try uriOf(a.gpa, d);
    defer a.gpa.free(u);
    try s.request(.symbols, "textDocument/documentSymbol", .{ .doc = d.uid, .version = d.version }, .{ .textDocument = .{ .uri = u } });
    return true;
}

pub fn rename(a: *App, name: []const u8) !void {
    const d = a.doc() orelse return;
    const s = serverFor(a, d, .rename) orelse return;
    const u = try uriOf(a.gpa, d);
    defer a.gpa.free(u);
    try noteVersions(a);
    try s.request(.rename, "textDocument/rename", .{ .doc = d.uid, .version = d.version }, .{ .textDocument = .{ .uri = u }, .position = position(d, d.main().head, s.utf16), .newName = name });
}
pub fn canRename(a: *App) bool {
    return serverFor(a, a.doc() orelse return false, .rename) != null;
}
