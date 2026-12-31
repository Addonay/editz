//! One account client per editor. Keep at most one network request in flight
//! and coalesce typing into a single newer request while waiting.
const std = @import("std");
const ui = @import("../ui/ui.zig");
const App = ui.App;
const Doc = @import("../text/doc.zig").Doc;
const lsp = @import("../lsp/lsp.zig");
const pos = @import("../lsp/positions.zig");
const filter = @import("filter.zig");
const edits = @import("edits.zig");
const context = @import("context.zig");
const related = @import("related.zig");
const History = @import("history.zig").History;
const Allocator = std.mem.Allocator;

const config: lsp.Config = .{
    .name = "Zeta",
    .langs = &.{},
    .exe = "/proc/self/exe",
    .args = &.{"--zeta-worker"},
};

const Snapshot = struct {
    id: usize,
    slot: u32,
    version: u64,
    head: usize,
    len: usize,
    path: u64,

    fn at(a: *App, d: *Doc) Snapshot {
        return .{ .id = d.uid, .slot = a.p.slot, .version = d.version, .head = d.main().head, .len = d.buf.len(), .path = std.hash.Wyhash.hash(0, (d.owner orelse d).path orelse "") };
    }

    fn sameFile(s: Snapshot, other: Snapshot) bool {
        return s.id == other.id and s.slot == other.slot and s.path == other.path;
    }
};

const Pending = struct {
    at: Snapshot,
    span: context.Range,
    started: i64,
    manual: bool,
    canceled: bool = false,
};

const Reply = struct {
    method: enum { login, logout, restore, refresh, predict, reject, accept },
    signed: bool,
    ready: bool,
    status: []const u8,
    session_only: bool = false,
    @"error": ?[]const u8 = null,
    timeout: bool = false,
    prediction: ?edits.Response = null,
};

pub const Current = struct {
    arena: std.heap.ArenaAllocator,
    at: Snapshot,
    set: edits.Set,
    /// One of its changes was taken.
    accepted: bool = false,
    response: edits.Response,
    latency: i64,
    manual: bool,
    shown: bool = false,
    virtual_top: i32 = 0,
    virtual_rows: i32 = 0,
};

/// How long a request waits for what a language server is about to tell. Zeta
/// is much better with it, and servers mostly answer sooner.
const patient = 120;

pub const State = struct {
    worker: ?*lsp.Server = null,
    failed: bool = false,
    signed: bool = false,
    ready: bool = false,
    connecting: bool = false,
    signing_out: bool = false,
    alt: bool = false,
    /// The column of the button in the status bar, where the menu opens.
    button: ?i32 = null,
    status: []const u8 = "",
    history: History = .{},
    related: related.Store = .{},
    /// What answered last, as Zed names it.
    model: []const u8 = "",
    lookup_due: ?i64 = null,
    revision: usize = 0,
    automatic: bool = false,
    last: ?Snapshot = null,
    trigger: ?[]const u8 = null,
    pending: ?Pending = null,
    current: ?Current = null,
    due: i64 = 0,
    earliest: i64 = 0,
    backoff: i64 = 0,
    next_trigger: ?[]const u8 = null,

    pub fn clear(z: *State, al: Allocator) void {
        if (z.current) |c| c.arena.deinit();
        z.current = null;
        z.trigger = null;
        z.next_trigger = null;
        if (z.pending) |*q| q.canceled = true;
        z.history.clear(al);
        z.related.clear(al);
        z.lookup_due = null;
        z.last = null;
    }

    pub fn deinit(z: *State, al: Allocator) void {
        z.clear(al);
        al.free(z.model);
        al.free(z.status);
        if (z.worker) |w| {
            w.stop();
            w.pending.deinit(al);
            w.log.deinit(al);
            al.destroy(w);
        }
        z.* = .{};
    }

    fn say(z: *State, al: Allocator, s: []const u8) !void {
        const text = try al.dupe(u8, s);
        al.free(z.status);
        z.status = text;
    }

    fn finish(z: *State, reason: ?[]const u8) void {
        const c = z.current orelse return;
        if (z.worker) |w| {
            if (if (c.accepted) null else reason) |why| {
                reject(w, c.response, c.latency, why, c.shown);
            } else w.notify("accept", .{ .request_id = c.response.request_id, .model_version = c.response.model_version, .e2e_latency_ms = c.latency }) catch {};
        }
        c.arena.deinit();
        z.current = null;
    }

    pub fn patience(z: *const State, now: i64) i32 {
        var at = z.lookup_due orelse now + 1000;
        // Late answers of a language server are not waited for any longer.
        if (z.trigger != null and z.pending == null) at = @min(at, if (z.due > now) z.due else z.due + patient);
        return @intCast(std.math.clamp(at - now, 1, 1000));
    }
};

fn reject(w: *lsp.Server, r: edits.Response, latency: i64, reason: []const u8, shown: bool) void {
    w.notify("reject", .{ .request_id = r.request_id, .model_version = r.model_version, .e2e_latency_ms = latency, .reason = reason, .was_shown = shown }) catch {};
}

fn enabled(a: *const App) bool {
    return !a.set.disable_ai and a.set.edit_prediction_provider == .zed;
}

fn start(a: *App, method: []const u8) !void {
    const z = &a.zeta;
    if (z.worker == null) {
        const w = try a.gpa.create(lsp.Server);
        errdefer a.gpa.destroy(w);
        w.* = .{ .gpa = a.gpa, .io = a.io, .config = &config, .wake = a.intel.client.wake };
        try w.start(a.env, "/");
        z.worker = w;
    }
    try z.worker.?.notify(method, null);
    z.connecting = true;
    z.ready = false;
}

pub fn account(a: *App, method: []const u8) !void {
    const z = &a.zeta;
    const logout = std.mem.eql(u8, method, "logout");
    const login = std.mem.eql(u8, method, "login");
    if (a.set.disable_ai and !logout) return a.say(true, "Turn off Disable AI in Languages & Tools first", .{});
    if (!login and !logout and !enabled(a)) return a.say(false, "Enable Zed predictions or sign in first", .{});
    if (z.connecting and !logout) return a.say(false, "Zed sign-in in progress", .{});
    if (logout or z.failed) z.deinit(a.gpa);
    if (login) a.set.edit_prediction_provider = .zed;
    z.clear(a.gpa);
    try start(a, method);
    z.signing_out = logout;
    if (login) a.say(false, "Sign in to Zed in your browser. Zeta sends code context to Zed", .{});
}

fn receive(a: *App, bytes: []const u8) !void {
    const z = &a.zeta;
    var arena = std.heap.ArenaAllocator.init(a.gpa);
    var owned = false;
    defer if (!owned) arena.deinit();
    const al = arena.allocator();
    const reply = std.json.parseFromSliceLeaky(Reply, al, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch {
        z.pending = null;
        z.connecting = false;
        z.backoff = a.t.now() + 10000;
        return a.say(true, "Invalid reply from Zeta", .{});
    };
    const now = a.t.now();
    z.signed = reply.signed;
    z.ready = reply.ready;
    if (reply.method != .predict) z.connecting = false;
    try z.say(a.gpa, reply.@"error" orelse reply.status);
    if (reply.method == .logout) {
        a.set.edit_prediction_provider = .none;
        z.signing_out = false;
    }
    if (!reply.ready) z.clear(a.gpa);
    if (reply.@"error") |err| {
        const manual = if (z.pending) |q| q.manual else false;
        if (reply.method == .predict) z.pending = null;
        z.backoff = now + if (reply.timeout) @as(i64, 10000) else 3000;
        z.trigger = null;
        if (manual or reply.method != .predict or !reply.ready) a.say(true, "Zeta · {s}", .{err});
        return;
    }
    if (reply.method != .predict) {
        z.backoff = 0;
        if (reply.method != .restore) a.say(false, "Zeta · {s}{s}", .{
            if (reply.method == .logout) "Signed out" else reply.status,
            if (reply.session_only) " (session only, keyring unavailable)" else "",
        });
        if (reply.ready) z.next_trigger = "user_info_changed";
        return;
    }
    const q = z.pending orelse return;
    z.pending = null;
    const r = reply.prediction orelse return;
    if (r.model_version) |name| if (!std.mem.eql(u8, name, z.model)) {
        const own = try a.gpa.dupe(u8, name);
        a.gpa.free(z.model);
        z.model = own;
    };
    const latency = now - q.started;
    const w = z.worker.?;
    const d = a.doc();
    if (q.canceled or d == null or !std.meta.eql(q.at, Snapshot.at(a, d.?)) or
        !filter.eligible(a, d.?) or (!q.manual and !filter.automatic(a, d.?)))
    {
        return reject(w, r, latency, "Canceled", false);
    }
    const p = (edits.compute(al, d.?, q.span, r) catch {
        reject(w, r, latency, "InterpolateFailed", false);
        return a.say(true, "Zed returned an invalid edit", .{});
    }) orelse {
        if (q.manual) a.say(false, "Zeta has no edit here", .{});
        return reject(w, r, latency, "Empty", false);
    };
    z.finish("Replaced");
    z.current = .{ .arena = arena, .at = q.at, .set = p, .manual = q.manual, .response = r, .latency = latency };
    owned = true;
}

fn drain(a: *App) !bool {
    const z = &a.zeta;
    const w = z.worker orelse return false;
    var list = w.in.take();
    const changed = list != null;
    while (list) |m| {
        list = m.next;
        defer {
            a.gpa.free(m.bytes);
            a.gpa.destroy(m);
        }
        switch (m.kind) {
            .log => {}, // Do not log private helper output.
            .message => receive(a, m.bytes) catch |err| a.say(true, "Zeta · {s}", .{@errorName(err)}),
            .exit => {
                z.failed = true;
                z.signing_out = false;
                z.ready = false;
                z.connecting = false;
                z.pending = null;
                z.clear(a.gpa);
                try z.say(a.gpa, "Zeta stopped. Sign in to restart");
                a.say(true, "{s}", .{z.status});
            },
        }
    }
    return changed;
}

pub fn tick(a: *App) !bool {
    const z = &a.zeta;
    if (!enabled(a) and !z.signing_out) {
        if (z.worker != null or z.failed) z.deinit(a.gpa);
        return false;
    }
    if (z.failed) return false;
    if (z.worker == null) start(a, "restore") catch {
        z.failed = true;
        try z.say(a.gpa, "Could not start Zeta worker");
        a.say(true, "{s}", .{z.status});
        return true;
    };
    var changed = try drain(a);
    if (!z.ready) return changed;
    const now = a.t.now();
    if (z.revision != a.store.prediction_revision or z.automatic != a.set.show_edit_predictions) {
        z.clear(a.gpa);
        z.revision = a.store.prediction_revision;
        z.automatic = a.set.show_edit_predictions;
    }
    const d = a.doc() orelse {
        if (z.last != null) {
            z.finish("Discarded");
            z.trigger = null;
            z.last = null;
            if (z.pending) |*q| q.canceled = true;
        }
        return changed;
    };
    const at = Snapshot.at(a, d);
    const last = z.last;
    const moved = last == null or !std.meta.eql(last.?, at);
    const trigger = z.next_trigger;
    z.next_trigger = null;
    if (moved or trigger != null or d.sels.items.len != 1 or !d.main().empty() or d.view != .text) {
        if (z.pending) |*q| q.canceled = true;
        z.trigger = null;
        z.last = at;
        if (last != null and last.?.id == at.id and last.?.path != at.path) z.history.clear(a.gpa);
        const auto = filter.automatic(a, d);
        const manual = if (trigger) |s| std.mem.eql(u8, s, "explicit") else false;
        const ok = filter.eligible(a, d);
        const predicted = if (trigger) |s| std.mem.startsWith(u8, s, "prediction_") else false;
        if (ok and (auto or manual)) {
            try z.history.observe(a.gpa, d, filter.cursorPath(a, d), now, predicted);
        } else z.history.reset(a.gpa);
        if (z.current) |*c| {
            if (ok and c.at.sameFile(at) and !manual and (c.manual or auto)) {
                if (std.meta.eql(c.at, at)) return changed;
                if (c.at.version != at.version and c.set.first.consume(d, c.at.head, c.at.len)) {
                    c.set.shift(c.at.head, c.at.len, at.len);
                    c.at = at;
                    if (c.set.first.text.len > 0 or c.set.advance()) return true;
                    z.finish("InterpolatedEmpty");
                }
            }
            z.finish("Discarded");
            changed = true;
        }
        if (!ok or (!manual and !auto)) return changed;
        // Look names up whenever the cursor moves, to know them before typing.
        if (a.set.lsp and pos.quietServer(d, .definition) != null) z.lookup_due = now + 40;
        const fresh = last == null or !last.?.sameFile(at);
        const edited = !fresh and last.?.version != at.version;
        if (now >= z.backoff and (manual or edited or fresh or trigger != null)) {
            z.trigger = trigger orelse if (fresh) "editor_created" else "buffer_edit";
            z.due = if (manual) now else @max(z.earliest, now + a.set.prediction_debounce);
            if (z.lookup_due != null) z.lookup_due = now;
            changed = true;
        }
    }
    if (z.lookup_due) |at_ms| if (now >= at_ms) {
        z.lookup_due = null;
        related.lookup(a, d) catch {};
        // Recompute the loop's wait for the remaining debounce interval.
        if (z.trigger != null) changed = true;
    };
    if (z.trigger) |why| {
        if (z.pending == null and now >= z.due and (now >= z.due + patient or !z.related.waiting(now))) {
            z.trigger = null;
            const manual = std.mem.eql(u8, why, "explicit");
            if (a.focus != .code or !a.changes.focused or !filter.eligible(a, d) or (!manual and !filter.automatic(a, d))) return true;
            const span = context.send(a, d, why) catch |err| {
                if (manual) a.say(true, "Zeta · {s}", .{App.explain(err)});
                return true;
            };
            z.pending = .{ .at = at, .started = now, .span = span, .manual = manual };
            z.earliest = now + 300;
            return true;
        }
    }
    return changed;
}

pub fn show(a: *App) void {
    const z = &a.zeta;
    if (!enabled(a) or !z.ready) return a.say(false, "Zeta · {s}", .{if (z.status.len == 0) "Sign in to Zed first" else z.status});
    if (a.t.now() < z.backoff) return a.say(false, "Zeta · {s}", .{z.status});
    const d = a.doc() orelse return;
    if (!filter.eligible(a, d)) return a.say(false, "Predictions are disabled here", .{});
    a.intel.closeComp(a.gpa);
    if (z.current) |*c| {
        c.manual = true;
        return;
    }
    z.next_trigger = "explicit";
}

/// Clearing history should not itself trigger a new upload.
pub fn clearHistory(a: *App) void {
    const z = &a.zeta;
    z.clear(a.gpa);
    if (a.doc()) |d| z.last = Snapshot.at(a, d);
}

pub fn dismiss(a: *App) bool {
    const z = &a.zeta;
    if (z.current == null and z.trigger == null and (z.pending == null or z.pending.?.canceled)) return false;
    z.finish("Rejected");
    z.trigger = null;
    if (z.pending) |*q| q.canceled = true;
    return true;
}

pub fn active(a: *App, d: *Doc) ?*Current {
    const c = &(a.zeta.current orelse return null);
    if (!enabled(a) or !a.zeta.ready or !std.meta.eql(c.at, Snapshot.at(a, d)) or d.sels.items.len != 1 or
        !d.main().empty() or d.view != .text or a.focus != .code or a.passive) return null;
    return c;
}

pub fn accept(a: *App, part: edits.Part) !void {
    const d = a.doc() orelse return;
    const c = active(a, d) orelse return;
    if (!filter.eligible(a, d)) return;
    a.intel.closeComp(a.gpa);
    if (c.set.first.jump(d) and @import("../lsp/popups.zig").cellOf(a, d, c.set.first.lo) == null) {
        d.select(.at(c.set.first.lo));
        d.reveal = .center;
        c.at = Snapshot.at(a, d);
        a.zeta.last = c.at;
        return;
    }
    const at = c.set.first.lo;
    const was = d.buf.len();
    const done = try c.set.first.apply(d, part);
    c.set.shift(at, was, d.buf.len());
    if (done) c.accepted = true;
    if (done and !c.set.advance()) {
        a.zeta.finish(null);
        a.zeta.next_trigger = "prediction_accepted";
    } else {
        c.at = Snapshot.at(a, d);
        a.zeta.next_trigger = "prediction_partially_accepted";
    }
}
