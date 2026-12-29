//! Running cells in Python.
const std = @import("std");
const Io = std.Io;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ui = @import("../ui/ui.zig");
const doc_mod = @import("../text/doc.zig");
const lsp = @import("../lsp/lsp.zig");
const App = ui.App;
const Doc = doc_mod.Doc;

const get = @import("format.zig").get;
const joined = @import("format.zig").joined;
const lineList = @import("format.zig").lineList;
const number = @import("format.zig").number;
const of = @import("format.zig").of;
const pending = @import("format.zig").pending;
const reread = @import("format.zig").reread;
const str = @import("format.zig").str;
const sync = @import("format.zig").sync;
const Notebook = @import("notebook.zig").Notebook;
const clean = @import("outputs.zig").clean;

pub fn startKernel(a: *App, d: *Doc, n: *Notebook) !*lsp.Server {
    if (n.kernel) |k| {
        if (k.state == .running or k.state == .starting) return k;
        n.stopKernel();
    }
    // The project's own Python first.
    var exe: []const u8 = "python3";
    for ([_][]const u8{ ".venv/bin/python", "venv/bin/python" }) |p| {
        const full = a.print("{s}/{s}", .{ a.root, p });
        if (Io.Dir.cwd().statFile(a.io, full, .{})) |_| {
            exe = full;
            break;
        } else |_| {}
    } else if (a.env.get("VIRTUAL_ENV")) |v| exe = a.print("{s}/bin/python", .{v});
    a.gpa.free(n.exe);
    n.exe = "";
    n.exe = try a.gpa.dupe(u8, exe);
    n.config.exe = n.exe;
    const k = try a.gpa.create(lsp.Server);
    errdefer a.gpa.destroy(k);
    k.* = .{ .gpa = a.gpa, .io = a.io, .config = &n.config, .wake = a.intel.client.wake };
    try k.start(a.env, std.fs.path.dirname(d.path orelse "") orelse a.root);
    n.kernel = k;
    return k;
}

pub fn run(a: *App, d: *Doc, i: usize) !void {
    const n = try of(a, d);
    if (i >= n.cells.items.len) return;
    const c = n.cells.items[i];
    if (c.kind != .code) return;
    if (!n.python) return a.say(true, "Only Python cells can run here", .{});
    if (c.state != .idle) return;
    const al = a.frame.allocator();
    const code = try c.text(al);
    if (std.mem.trim(u8, code, " \n\t").len == 0) return;
    const k = startKernel(a, d, n) catch |e| return a.say(true, "Cannot start Python: {s}", .{@errorName(e)});
    c.outputs.clearRetainingCapacity();
    c.forgetItems();
    _ = c.arena.reset(.free_all);
    c.count = null;
    c.state = .queued;
    c.seconds = 0;
    c.ok = true;
    c.raw = "";
    c.fresh = true;
    n.changed = true;
    n.touched = a.t.now();
    try k.notify("execute", .{ .id = c.uid, .code = code });
}

/// Take in what kernels sent. True when the screen may differ.
pub fn tick(a: *App) !bool {
    var changed = false;
    const now = a.t.now();
    for (a.docs.items) |d| {
        const n = d.note orelse continue;
        if (n.kernel) |k| {
            var m = k.in.take();
            while (m) |x| {
                m = x.next;
                defer {
                    a.gpa.free(x.bytes);
                    a.gpa.destroy(x);
                }
                changed = true;
                switch (x.kind) {
                    .log => k.addLog(x.bytes),
                    .message => try message(a, n, k, x.bytes),
                    .exit => {
                        k.state = .failed;
                        for (n.cells.items) |c| c.state = .idle;
                        a.say(true, "Python stopped; run a cell to start it again", .{});
                    },
                }
            }
        }
        // While a cell runs its output is only shown, not written.
        var running = false;
        for (n.cells.items) |c| if (c.state == .running) {
            running = true;
        };
        if (pending(d)) {
            var last = n.touched;
            for (n.cells.items) |c| if (c.seen != c.doc.version and c.doc.touched_note != c.doc.version) {
                c.doc.touched_note = c.doc.version;
                n.touched = now;
                last = now;
            };
            if (!running and now - last > 150) {
                reread(a, d);
                try sync(d);
                changed = true;
            }
        }
    }
    return changed;
}
pub fn patience(a: *App) i32 {
    for (a.docs.items) |d| if (pending(d)) return 100;
    return 1000;
}

fn message(a: *App, n: *Notebook, k: *lsp.Server, bytes: []const u8) !void {
    const v = std.json.parseFromSlice(Value, a.gpa, bytes, .{}) catch return;
    defer v.deinit();
    const p = get(v.value, "params");
    const method = str(get(v.value, "method")) orelse return;
    if (std.mem.eql(u8, method, "ready")) {
        k.state = .running;
        a.gpa.free(n.kernel_name);
        n.kernel_name = "";
        n.kernel_name = try std.fmt.allocPrint(a.gpa, "Python {s}", .{str(get(p, "version")) orelse ""});
        return;
    }
    const uid = number(get(p, "id")) orelse return;
    const c = for (n.cells.items) |c| {
        if (c.uid == uid) break c;
    } else return;
    const al = c.arena.allocator();
    if (std.mem.eql(u8, method, "started")) {
        c.state = .running;
        return;
    }
    if (std.mem.eql(u8, method, "done")) {
        c.state = .idle;
        c.count = number(get(p, "count"));
        const ok = get(p, "ok");
        c.ok = ok == null or ok.? != .bool or ok.?.bool;
        c.seconds = if (get(p, "seconds")) |s| switch (s) {
            .float => |f| f,
            else => 0,
        } else 0;
        c.raw = "";
        c.fresh = true;
        n.changed = true;
        n.touched = a.t.now();
        // Like Jupyter: an error stops what is waiting.
        if (!c.ok) try dropQueue(a, n);
        return;
    }
    var o: std.json.ObjectMap = .empty;
    if (std.mem.eql(u8, method, "stream")) {
        const name = str(get(p, "name")) orelse "stdout";
        const text = str(get(p, "text")) orelse "";
        // Text goes on in the same output. Progress bars go back to the start.
        if (c.outputs.items.len > 0) {
            const last = &c.outputs.items[c.outputs.items.len - 1];
            if (std.mem.eql(u8, str(get(last.*, "output_type")) orelse "", "stream") and std.mem.eql(u8, str(get(last.*, "name")) orelse "", name)) {
                const before = try joined(al, get(last.*, "text"));
                if (before.len > 1 << 20) return;
                try last.object.put(al, "text", try lineList(al, try overwrite(al, before, text)));
                c.forgetItems();
                return;
            }
        }
        try o.put(al, "name", .{ .string = try al.dupe(u8, name) });
        try o.put(al, "output_type", .{ .string = "stream" });
        try o.put(al, "text", try lineList(al, try overwrite(al, "", text)));
    } else if (std.mem.eql(u8, method, "error")) {
        try o.put(al, "ename", .{ .string = try al.dupe(u8, str(get(p, "ename")) orelse "") });
        try o.put(al, "evalue", .{ .string = try al.dupe(u8, str(get(p, "evalue")) orelse "") });
        try o.put(al, "output_type", .{ .string = "error" });
        var tb: std.json.Array = .init(al);
        if (get(p, "traceback")) |t| if (t == .array) for (t.array.items) |l| if (l == .string) try tb.append(.{ .string = try al.dupe(u8, l.string) });
        try o.put(al, "traceback", .{ .array = tb });
    } else if (std.mem.eql(u8, method, "display") or std.mem.eql(u8, method, "result")) {
        const result = method[0] == 'r';
        var data: std.json.ObjectMap = .empty;
        if (get(p, "data")) |x| if (x == .object) {
            var it = x.object.iterator();
            while (it.next()) |e| if (e.value_ptr.* == .string) {
                const s = try al.dupe(u8, e.value_ptr.string);
                const name = try al.dupe(u8, e.key_ptr.*);
                try data.put(al, name, if (std.mem.startsWith(u8, name, "text/")) try lineList(al, s) else .{ .string = s });
            };
        };
        try o.put(al, "data", .{ .object = data });
        if (result) try o.put(al, "execution_count", if (number(get(p, "count"))) |x| .{ .integer = x } else .null);
        try o.put(al, "metadata", .{ .object = .empty });
        try o.put(al, "output_type", .{ .string = if (result) "execute_result" else "display_data" });
    } else return;
    try c.outputs.append(n.gpa, .{ .object = o });
    c.forgetItems();
}

/// The waiting cells must not run, but the process has them already.
fn dropQueue(a: *App, n: *Notebook) !void {
    var waiting = false;
    for (n.cells.items) |c| if (c.state == .queued) {
        c.state = .idle;
        waiting = true;
    };
    if (n.kernel) |k| try k.notify("skip", .{ .id = 0 });
    if (waiting) a.say(false, "Stopped at the first error", .{});
}

/// Add terminal output to text: `\r` goes back to the start of the line.
fn overwrite(al: Allocator, before: []const u8, more: []const u8) ![]const u8 {
    if (std.mem.findScalar(u8, more, '\r') == null) return std.mem.concat(al, u8, &.{ before, more });
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(al, before);
    var i: usize = 0;
    while (i < more.len) : (i += 1) {
        if (more[i] == '\r') {
            if (i + 1 < more.len and more[i + 1] == '\n') continue;
            out.items.len = if (std.mem.findScalarLast(u8, out.items, '\n')) |x| x + 1 else 0;
        } else try out.append(al, more[i]);
    }
    return out.items;
}

pub fn interrupt(n: *Notebook) void {
    const k = n.kernel orelse return;
    const child = k.child orelse return;
    if (child.id) |id| _ = linux.kill(-id, .INT);
}

test "progress bars overwrite themselves" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    try t.expectEqualStrings("a\n20%", try overwrite(al, "a\n10%", "\r20%"));
    try t.expectEqualStrings("x\ny", try overwrite(al, "x", "\r\ny"));
    try t.expectEqualStrings("red", try clean(al, "\x1b[31mred\x1b[0m"));
}
