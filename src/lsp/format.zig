//! Formatting a file: by its language server, by things a server offers, by
//! Prettier or by any other program, one after another as the settings say.
const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const settings = @import("../settings/settings.zig");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const applyEdits = @import("edits.zig").applyEdits;
const applyWorkspace = @import("edits.zig").applyWorkspace;
const noteVersions = @import("edits.zig").noteVersions;
const size_limit = @import("intel.zig").size_limit;
const arr = @import("positions.zig").arr;
const docOf = @import("positions.zig").docOf;
const get = @import("positions.zig").get;
const position = @import("positions.zig").position;
const serverAt = @import("positions.zig").serverAt;
const str = @import("positions.zig").str;
const uriOf = @import("positions.zig").uriOf;
const Span = @import("sync.zig").Span;
const differ = @import("sync.zig").differ;
const push = @import("sync.zig").push;

pub const Run = struct {
    doc: usize,
    /// The text as it was when the step began.
    version: u64,
    steps: []const settings.Step,
    at: usize = 0,
    /// The next server to ask in this step.
    server: usize = 0,
    /// Save the file afterwards.
    saving: bool,
    /// Give up after this.
    until: i64,
    job: ?*Job = null,
    /// Something took part.
    done: bool = false,
    changed: bool = false,
    failed: bool = false,
};

/// Format `d`. False when there is nothing to do before saving.
pub fn start(a: *App, d: *Doc, saving: bool) !bool {
    const own = a.store.ownOf(d.lang.name);
    if (saving) {
        if (!(own.format_on_save orelse a.set.format_on_save) or d.path == null or a.doc() != d) return false;
        // Saving again while it runs saves at once.
        if (a.intel.fmt) |r| if (r.doc == d.uid) return false;
    }
    if (d.binary or d.image != null or d.buf.len() > size_limit) return false;
    const steps = own.formatter orelse a.store.formatter;
    if (steps.len == 0) {
        if (!saving) a.say(false, "The settings have no formatter for {s}", .{d.lang.name});
        return false;
    }
    stop(a);
    a.intel.fmt = .{ .doc = d.uid, .version = d.version, .steps = steps, .saving = saving, .until = a.t.now() + limit(saving) };
    try next(a);
    return true;
}
fn limit(saving: bool) i64 {
    return if (saving) 5000 else 30_000;
}

/// Forget what is running.
pub fn stop(a: *App) void {
    if (a.intel.fmt) |r| if (r.job) |j| j.end();
    a.intel.fmt = null;
}

/// Look after a program that runs, and after time. True when the screen may
/// differ.
pub fn tick(a: *App) !bool {
    const r = &(a.intel.fmt orelse return false);
    if (r.job) |j| if (j.done.load(.acquire)) {
        r.job = null;
        defer j.end();
        const d = docOf(a, r.doc) orelse {
            stop(a);
            return true;
        };
        if (!j.ok) {
            fail(a, "{s}: {s}", .{ std.fs.path.basename(j.argv[0]), firstLine(j.err) });
        } else if (d.version == r.version) {
            r.done = true;
            const q = differ(j.text, j.out);
            if (q.lo < q.old or q.lo < q.new) {
                try d.change(&.{.{ .lo = q.lo, .hi = q.old, .text = j.out[q.lo..q.new] }});
                r.changed = true;
            }
        }
        r.at += 1;
        r.server = 0;
        try next(a);
        return true;
    };
    if (a.t.now() < r.until) return false;
    fail(a, "Formatting takes too long", .{});
    if (r.job) |j| {
        r.job = null;
        j.end();
    }
    r.at = r.steps.len;
    try next(a);
    return true;
}
fn firstLine(s: []const u8) []const u8 {
    const t = std.mem.trim(u8, s, " \r\n");
    const l = t[0 .. std.mem.findScalar(u8, t, '\n') orelse t.len];
    return if (l.len == 0) "it failed" else l[0..@min(l.len, 160)];
}
fn fail(a: *App, comptime fmt: []const u8, args: anytype) void {
    if (a.intel.fmt) |*r| r.failed = true;
    a.say(true, fmt, args);
}

/// Begin the next step, or end.
fn next(a: *App) !void {
    while (true) {
        const r = &(a.intel.fmt orelse return);
        const d = docOf(a, r.doc) orelse return stop(a);
        if (r.at >= r.steps.len) {
            const x = r.*;
            a.intel.fmt = null;
            if (x.saving) {
                // What went wrong must stay to be read.
                if (x.failed) d.quiet = true;
                _ = try a.save(d, false);
            } else if (!x.failed) {
                if (x.done) a.say(false, "{s}", .{if (x.changed) "Formatted" else "Already formatted"}) //
                else if (serverAt(d, 0) orelse serverAt(d, 1)) |s| a.say(false, "{s} cannot format this file", .{s.name()}) //
                else a.say(false, "Nothing here can format {s}. See Formatter in the settings.", .{d.lang.name});
            }
            return;
        }
        r.version = d.version;
        const waits = one(a, r, d) catch |e| blk: {
            fail(a, "Cannot format: {s}", .{@errorName(e)});
            break :blk false;
        };
        if (waits) return;
        r.at += 1;
        r.server = 0;
    }
}

/// True when an answer is on its way.
fn one(a: *App, r: *Run, d: *Doc) !bool {
    switch (r.steps[r.at]) {
        .server => |name| {
            const s = for (0..2) |i| {
                const s = serverAt(d, i) orelse continue;
                if (s.caps.contains(.format) and (name.len == 0 or std.ascii.eqlIgnoreCase(name, s.name()))) break s;
            } else {
                if (name.len > 0) fail(a, "{s} is not running here, or cannot format", .{name});
                return false;
            };
            try push(a, d);
            const u = try uriOf(a.gpa, d);
            defer a.gpa.free(u);
            try s.request(.format, "textDocument/formatting", .{ .doc = d.uid, .version = d.version }, .{ .textDocument = .{ .uri = u }, .options = .{ .tabSize = d.indent, .insertSpaces = !d.tabs } });
            return true;
        },
        .action => |kind| {
            while (r.server < 2) {
                const i = r.server;
                r.server += 1;
                const s = serverAt(d, i) orelse continue;
                if (!s.caps.contains(.actions)) continue;
                try push(a, d);
                try noteVersions(a);
                const al = a.frame.allocator();
                var about: std.ArrayList(Value) = .empty;
                for (d.diags.items) |x| if (x.by == i) try about.append(al, x.raw);
                const u = try uriOf(a.gpa, d);
                defer a.gpa.free(u);
                try s.request(.format_actions, "textDocument/codeAction", .{ .doc = d.uid, .version = d.version }, .{ .textDocument = .{ .uri = u }, .range = Span{ .start = position(d, 0, s.utf16), .end = position(d, d.buf.len(), s.utf16) }, .context = .{ .diagnostics = about.items, .only = &[_][]const u8{kind}, .triggerKind = 2 } });
                return true;
            }
            return false;
        },
        .external => |x| {
            try begin(a, r, d, x.command, x.arguments);
            return true;
        },
        .prettier => {
            const path = pathOf(d) orelse return false;
            try begin(a, r, d, try prettier(a, path), &.{ "--stdin-filepath", "{buffer_path}" });
            return true;
        },
    }
}
fn pathOf(d: *const Doc) ?[]const u8 {
    return (d.owner orelse d).path;
}
/// The project's own Prettier, or any.
fn prettier(a: *App, path: []const u8) ![]const u8 {
    var dir = std.fs.path.dirname(path);
    while (dir) |x| : (dir = std.fs.path.dirname(x)) {
        const p = try std.fs.path.join(a.frame.allocator(), &.{ x, "node_modules/.bin/prettier" });
        if (std.Io.Dir.cwd().access(a.io, p, .{ .execute = true })) |_| return p else |_| {}
    }
    return "prettier";
}

/// An answer from a server; `r` is null when it refused.
pub fn answered(a: *App, s: *lsp.Server, q: lsp.Pending, r: ?Value) !void {
    const f = &(a.intel.fmt orelse return);
    const d = docOf(a, q.doc) orelse return;
    if (f.doc != q.doc or f.at >= f.steps.len) return;
    // Somebody typed meanwhile. Commands may change the text themselves.
    if (q.kind != .format_ran and (d.version != q.version or f.version != q.version)) {
        f.at = f.steps.len;
        return next(a);
    }
    switch (q.kind) {
        .format => {
            if (r != null) f.done = true else f.failed = true;
            if (applyEdits(a, d, arr(r), s.utf16)) |n| f.changed = f.changed or n > 0 else |_| f.failed = true;
        },
        .format_actions => {
            const kind = f.steps[f.at].action;
            const x = for (arr(r)) |x| {
                if (get(x, "disabled") == null and within(str(get(x, "kind")) orelse "", kind)) break x;
            } else null;
            if (x) |v| {
                if (get(v, "edit") == null and get(v, "command") == null and s.caps.contains(.action)) return s.request(.format_edit, "codeAction/resolve", .{ .doc = d.uid, .version = d.version }, v);
                if (try use(a, f, s, d, v)) return;
            }
            // The other server may have something as well.
            f.version = d.version;
            if (try one(a, f, d)) return;
        },
        .format_edit => {
            if (r) |v| if (try use(a, f, s, d, v)) return;
            f.version = d.version;
            if (try one(a, f, d)) return;
        },
        .format_ran => {
            f.changed = f.changed or d.version != f.version;
            f.version = d.version;
            if (try one(a, f, d)) return;
        },
        else => return,
    }
    f.at += 1;
    f.server = 0;
    try next(a);
}
/// `source.fixAll` also means `source.fixAll.eslint`.
fn within(kind: []const u8, wanted: []const u8) bool {
    return std.mem.startsWith(u8, kind, wanted) and (kind.len == wanted.len or kind[wanted.len] == '.');
}
/// True when a command runs, whose changes come by themselves.
fn use(a: *App, f: *Run, s: *lsp.Server, d: *Doc, v: Value) !bool {
    f.done = true;
    if (get(v, "edit")) |e| if (e != .null) {
        const n = applyWorkspace(a, e, s.utf16) catch 0;
        f.changed = f.changed or n > 0;
    };
    const c = get(v, "command") orelse return false;
    const name = str(c) orelse str(get(c, "command")) orelse return false;
    try noteVersions(a);
    f.version = d.version;
    try s.request(.format_ran, "workspace/executeCommand", .{ .doc = d.uid, .version = d.version }, .{ .command = name, .arguments = get(if (c == .string) v else c, "arguments") });
    return true;
}

// ---- programs ---------------------------------------------------------------

fn begin(a: *App, r: *Run, d: *Doc, command: []const u8, args: []const []const u8) !void {
    const path = pathOf(d) orelse d.name();
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    errdefer arena.deinit();
    const al = arena.allocator();
    const j = try al.create(Job);
    const argv = try al.alloc([]const u8, args.len + 1);
    argv[0] = try al.dupe(u8, command);
    for (args, argv[1..]) |x, *y| y.* = try std.mem.replaceOwned(u8, al, x, "{buffer_path}", path);
    j.* = .{ .arena = arena, .io = a.io, .env = a.intel.client.env, .argv = argv, .cwd = try al.dupe(u8, a.root), .text = d.buf.read(0, try al.alloc(u8, d.buf.len())), .wake = a.intel.client.wake };
    j.thread = try std.Thread.spawn(.{}, Job.run, .{j});
    r.job = j;
}

const Job = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    env: *const std.process.Environ.Map,
    argv: []const []const u8,
    cwd: []const u8,
    text: []const u8,
    wake: i32,
    thread: ?std.Thread = null,
    child: std.atomic.Value(i32) = .init(0),
    closing: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    ok: bool = false,
    out: []const u8 = "",
    err: []const u8 = "",

    fn run(j: *Job) void {
        j.work() catch |e| {
            j.ok = false;
            j.err = if (e == error.FileNotFound) "it is not installed" else @errorName(e);
        };
        const program = std.fs.path.basename(j.argv[0]);
        if (j.ok) std.log.scoped(.format).info("{s} is done", .{program}) else std.log.scoped(.format).warn("{s} failed: {s}", .{ program, j.err[0..@min(j.err.len, 400)] });
        j.done.store(true, .release);
        const n: u64 = 1;
        if (j.wake >= 0) _ = linux.write(j.wake, @ptrCast(&n), 8);
    }
    fn work(j: *Job) !void {
        const al = j.arena.allocator();
        var child = try std.process.spawn(j.io, .{ .argv = j.argv, .cwd = .{ .path = j.cwd }, .environ_map = j.env, .stdin = .pipe, .stdout = .pipe, .stderr = .pipe });
        defer child.kill(j.io);
        j.child.store(@intCast(child.id.?), .seq_cst);
        defer j.child.store(0, .seq_cst);
        if (j.closing.load(.seq_cst)) return error.Closing;
        // Some write before they have read everything.
        const feeder = try std.Thread.spawn(.{}, feed, .{ j, child.stdin.? });
        child.stdin = null;
        defer feeder.join();
        var buf: [4096]u8 = undefined;
        var r = child.stdout.?.reader(j.io, &buf);
        j.out = try r.interface.allocRemaining(al, .limited(64 << 20));
        var e = child.stderr.?.reader(j.io, &buf);
        j.err = try e.interface.allocRemaining(al, .limited(1 << 20));
        j.child.store(0, .seq_cst);
        j.ok = (try child.wait(j.io)).success();
        // An empty answer to a text is no formatting.
        if (j.ok and j.out.len == 0 and std.mem.trim(u8, j.text, " \t\r\n").len > 0) {
            j.ok = false;
            j.err = "it wrote nothing; does it use standard input and output?";
        }
    }
    fn feed(j: *Job, in: std.Io.File) void {
        in.writeStreamingAll(j.io, j.text) catch {};
        in.close(j.io);
    }
    /// Stop it if it still runs, and forget it.
    pub fn end(j: *Job) void {
        j.closing.store(true, .seq_cst);
        const id = j.child.load(.seq_cst);
        if (id > 0) _ = linux.kill(id, .KILL);
        if (j.thread) |t| t.join();
        var arena = j.arena;
        arena.deinit();
    }
};

test within {
    const t = std.testing;
    try t.expect(within("source.fixAll.eslint", "source.fixAll"));
    try t.expect(within("source.fixAll", "source.fixAll"));
    try t.expect(!within("source.fixAllThings", "source.fixAll") and !within("source", "source.fixAll"));
}
