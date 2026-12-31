//! What git knows about the project. Commands run on threads of their own and
//! report back through a queue, so nothing here ever makes typing wait.
const std = @import("std");
const log = std.log.scoped(.git);
const Io = std.Io;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Doc = @import("../text/doc.zig").Doc;
const files = @import("../project/files.zig");

pub const Mark = enum { none, ignored, untracked, added, modified, renamed, deleted, conflict };
pub const Entry = struct {
    /// Relative to the top of the repository.
    path: []const u8,
    mark: Mark,
    staged: enum { no, partly, yes },
};
pub const Hunk = struct { a0: usize, a1: usize, b0: usize, b1: usize };
pub const Author = struct { name: []const u8 = "", time: i64 = 0, summary: []const u8 = "", id: []const u8 = "", mail: []const u8 = "", edge: bool = false };
pub const Blame = struct {
    arena: std.heap.ArenaAllocator,
    authors: []const Author,
    /// Index into `authors` for each line.
    lines: []const u32,

    fn deinit(b: *Blame) void {
        b.arena.deinit();
    }
};

/// Bigger files get no change marks.
const size_limit = 4 << 20;

/// What is known about one open file.
pub const File = struct {
    /// The committed text; null when there is none.
    base: ?[]u8 = null,
    /// The answer has arrived.
    known: bool = false,
    /// The commit that `base` was asked for.
    asked: u64 = 0,
    hunks: std.ArrayList(Hunk) = .empty,
    version: u64 = std.math.maxInt(u64),
    blame: ?Blame = null,
    blame_asked: u64 = 0,

    fn deinit(f: *File, gpa: Allocator) void {
        if (f.base) |b| gpa.free(b);
        f.hunks.deinit(gpa);
        if (f.blame) |*b| b.deinit();
        gpa.destroy(f);
    }
};

pub const Kind = enum { history, before, after, stashes, last_message, last, times, sizes, top, status, base, blame, branches, message, patch, action };
pub const Job = struct {
    next: ?*Job = null,
    arena: std.heap.ArenaAllocator,
    kind: Kind,
    argv: []const []const u8,
    /// What an action is called in messages.
    name: []const u8 = "",
    doc: usize = 0,
    commit: u64 = 0,
    /// Talks to another computer, so it may take long.
    far: bool = false,
    ok: bool = false,
    out: []const u8 = "",
    err: []const u8 = "",
    repo: *Repo,
    thread: ?std.Thread = null,
};

/// The newest commit, and how many there were over time.
pub const Story = struct {
    pub const bars = 52;
    asked: u64 = 0,
    subject: []const u8 = "",
    time: i64 = 0,
    counts: [bars]u32 = @splat(0),
    /// One for each day; otherwise for each week.
    days: bool = false,

    /// Read the times of commits, one on each line.
    fn count(s: *Story, out: []const u8, now: i64) void {
        s.counts = @splat(0);
        var oldest = now;
        var it = std.mem.tokenizeScalar(u8, out, '\n');
        while (it.next()) |l| oldest = @min(oldest, std.fmt.parseInt(i64, l, 10) catch now);
        // All of a young project would be in the last few weeks.
        s.days = now - oldest < bars * std.time.s_per_day;
        const one: i64 = if (s.days) std.time.s_per_day else std.time.s_per_week;
        it.reset();
        while (it.next()) |l| {
            const t = std.fmt.parseInt(i64, l, 10) catch continue;
            const back = @divFloor(@max(now - t, 0), one);
            if (back < bars) s.counts[@intCast(bars - 1 - back)] += 1;
        }
    }
};

/// One commit that changed a file, and what the file was called then.
pub const Change = struct { id: []const u8, name: []const u8, time: i64, subject: []const u8, path: []const u8 = "", old_path: []const u8 = "", mark: u8 = 'M' };
/// Changes that were put aside.
pub const Stash = struct { ref: []const u8, time: i64, text: []const u8 };

/// Read `log -z --name-status` with a line of our own for each commit.
fn parseHistory(al: Allocator, out: []const u8) ![]const Change {
    var list: std.ArrayList(Change) = .empty;
    var it = std.mem.splitScalar(u8, try al.dupe(u8, out), 0);
    while (it.next()) |raw| {
        const s = std.mem.trimStart(u8, raw, "\n");
        if (s.len == 0) continue;
        if (s[0] == 1) {
            const name = it.next() orelse break;
            const time = it.next() orelse break;
            const subject = it.next() orelse break;
            try list.append(al, .{ .id = s[1..], .name = name, .time = std.fmt.parseInt(i64, time, 10) catch 0, .subject = subject });
            continue;
        }
        // A letter, and the path; after R and C the old one comes first.
        const old = it.next() orelse break;
        const new = if (s[0] == 'R' or s[0] == 'C') it.next() orelse break else old;
        if (list.items.len == 0) continue;
        const c = &list.items[list.items.len - 1];
        c.mark = s[0];
        c.old_path = old;
        c.path = new;
    }
    // Merges can come without a path; it is the one that the next has.
    var i = list.items.len;
    while (i > 0) {
        i -= 1;
        const c = &list.items[i];
        if (c.path.len == 0 and i + 1 < list.items.len) c.path = list.items[i + 1].path;
        if (c.old_path.len == 0) c.old_path = c.path;
    }
    return list.items;
}

/// `On main: what it was called`, without what git puts before it.
fn parseStashes(al: Allocator, out: []const u8) ![]const Stash {
    var list: std.ArrayList(Stash) = .empty;
    var it = std.mem.splitScalar(u8, try al.dupe(u8, out), 0);
    while (it.next()) |ref| {
        if (ref.len == 0) break;
        const time = it.next() orelse break;
        const text = it.next() orelse break;
        try list.append(al, .{ .ref = ref, .time = std.fmt.parseInt(i64, time, 10) catch 0, .text = text });
    }
    return list.items;
}

pub const Repo = struct {
    gpa: Allocator,
    io: Io,
    env: std.process.Environ.Map,
    /// Wakes the editor.
    wake: i32,
    root: []const u8,
    state: enum { unknown, asking, none, ready } = .unknown,
    top: []u8 = "",

    arena: std.heap.ArenaAllocator,
    entries: []const Entry = &.{},
    marks: std.StringHashMapUnmanaged(Mark) = .empty,
    dirs: std.StringHashMapUnmanaged(Mark) = .empty,
    branch: []const u8 = "",
    upstream: bool = false,
    ahead: u32 = 0,
    behind: u32 = 0,
    /// Stands for the newest commit; 0 when there is none.
    commit: u64 = 0,
    hash: u64 = 0,

    /// Something may have changed.
    stale: bool = true,
    asked_at: i64 = 0,
    running: [2]?*Job = .{ null, null },
    todo: std.ArrayList(*Job) = .empty,
    done: std.atomic.Value(?*Job) = .init(null),
    files: std.AutoHashMapUnmanaged(usize, *File) = .empty,
    branches: std.ArrayList([]const u8) = .empty,
    branch_arena: std.heap.ArenaAllocator,
    story: Story = .{},
    story_arena: std.heap.ArenaAllocator,
    /// Lines that are new and gone in changed files, by path.
    sizes: std.StringHashMapUnmanaged([2]u32) = .empty,
    sizes_arena: std.heap.ArenaAllocator,
    sizes_asked: u64 = 0,
    /// For the lists that were asked for last.
    history: []const Change = &.{},
    history_arena: std.heap.ArenaAllocator,
    stashes: []const Stash = &.{},
    stash_arena: std.heap.ArenaAllocator,

    pub fn init(gpa: Allocator, io: Io, env: *const std.process.Environ.Map, root: []const u8, wake: i32) !Repo {
        var e = try env.clone(gpa);
        errdefer e.deinit();
        // Only look, unless told otherwise, and never ask in the terminal.
        try e.put("GIT_OPTIONAL_LOCKS", "0");
        try e.put("GIT_TERMINAL_PROMPT", "0");
        try e.put("GIT_EDITOR", "true");
        try e.put("SSH_ASKPASS_REQUIRE", "force");
        return .{ .gpa = gpa, .io = io, .env = e, .wake = wake, .root = root, .arena = .init(gpa), .branch_arena = .init(gpa), .story_arena = .init(gpa), .sizes_arena = .init(gpa), .history_arena = .init(gpa), .stash_arena = .init(gpa) };
    }

    pub fn deinit(r: *Repo) void {
        r.close();
        r.env.deinit();
        r.arena.deinit();
        r.branch_arena.deinit();
        r.story_arena.deinit();
        r.sizes_arena.deinit();
        r.history_arena.deinit();
        r.stash_arena.deinit();
        r.branches.deinit(r.gpa);
        r.todo.deinit(r.gpa);
        r.files.deinit(r.gpa);
    }

    /// Forget the project; waits for running commands.
    pub fn close(r: *Repo) void {
        for (&r.running) |*x| if (x.*) |j| {
            if (j.thread) |t| t.join();
            x.* = null;
            free(j);
        };
        r.done.store(null, .release);
        for (r.todo.items) |j| free(j);
        r.todo.clearRetainingCapacity();
        var it = r.files.valueIterator();
        while (it.next()) |f| f.*.deinit(r.gpa);
        r.files.clearRetainingCapacity();
        r.gpa.free(r.top);
        r.top = "";
        r.entries = &.{};
        r.marks = .empty;
        r.dirs = .empty;
        r.branch = "";
        r.commit = 0;
        r.hash = 0;
        r.upstream = false;
        r.ahead = 0;
        r.behind = 0;
        _ = r.arena.reset(.free_all);
        r.state = .unknown;
        r.stale = true;
        r.story = .{};
        r.sizes = .empty;
        r.sizes_asked = 0;
        r.history = &.{};
        r.stashes = &.{};
    }

    fn free(j: *Job) void {
        var arena = j.arena;
        arena.deinit();
    }

    /// Ask for what the screen without a file shows, unless it is known.
    /// `turn` is another number each time that appears.
    pub fn tell(r: *Repo, turn: u64) !void {
        if (r.commit == 0) return;
        if (r.story.asked != r.commit) {
            r.story.asked = r.commit;
            try r.start(.{ .kind = .last }, &.{ "log", "-1", "--format=%ct %s" });
            try r.start(.{ .kind = .times }, &.{ "log", "--since=52 weeks ago", "--max-count=50000", "--format=%ct" });
        }
        const now = std.hash.Wyhash.hash(turn, std.mem.asBytes(&r.hash)) | 1;
        if (r.sizes_asked != now) {
            r.sizes_asked = now;
            // Paths count from the top, as they do in the status.
            try r.start(.{ .kind = .sizes }, &.{ "diff", "--numstat", "-z", "--no-ext-diff", "HEAD", "--", ":/" });
        }
    }

    // ---- running git -------------------------------------------------------

    /// Queue `git args…`. The strings are copied.
    pub fn start(r: *Repo, what: struct { kind: Kind, name: []const u8 = "", doc: usize = 0, far: bool = false }, args: []const []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        errdefer arena.deinit();
        const al = arena.allocator();
        const argv = try al.alloc([]const u8, args.len + 5);
        argv[0..5].* = .{ "git", "-c", "core.fsmonitor=false", "-c", "color.ui=false" };
        for (args, argv[5..]) |s, *d| d.* = try al.dupe(u8, s);
        const name = try al.dupe(u8, what.name);
        const j = try al.create(Job);
        j.* = .{ .arena = undefined, .kind = what.kind, .argv = argv, .name = name, .doc = what.doc, .far = what.far, .commit = r.commit, .repo = r };
        j.arena = arena;
        try r.todo.append(r.gpa, j);
        r.next();
    }

    pub fn busy(r: *const Repo, kind: Kind) bool {
        for (r.running) |x| if (x) |j| if (j.kind == kind) return true;
        for (r.todo.items) |j| if (j.kind == kind) return true;
        return false;
    }
    /// The action that is running now.
    pub fn acting(r: *const Repo) ?[]const u8 {
        for (r.running) |x| if (x) |j| if (j.kind == .action) return j.name;
        return null;
    }

    /// One command at a time, plus one that talks to another computer.
    fn next(r: *Repo) void {
        var i: usize = 0;
        while (i < r.todo.items.len) {
            const lane = &r.running[@intFromBool(r.todo.items[i].far)];
            if (lane.* != null) {
                i += 1;
                continue;
            }
            const j = r.todo.orderedRemove(i);
            lane.* = j;
            j.thread = std.Thread.spawn(.{}, run, .{j}) catch null;
            if (j.thread == null) run(j);
        }
    }

    fn run(j: *Job) void {
        const r = j.repo;
        const al = j.arena.allocator();
        if (std.process.run(al, r.io, .{ .argv = j.argv, .cwd = .{ .path = r.root }, .environ_map = &r.env, .stdout_limit = .limited(64 << 20), .stderr_limit = .limited(1 << 20) })) |x| {
            j.ok = x.term.success();
            j.out = x.stdout;
            j.err = x.stderr;
        } else |e| j.err = @errorName(e);
        // Some are only tried, such as those for a folder without a repository.
        var skip = false;
        const what = for (j.argv[1..]) |x| {
            if (!skip and !std.mem.startsWith(u8, x, "-")) break x;
            skip = std.mem.eql(u8, x, "-c") or std.mem.eql(u8, x, "-C");
        } else "";
        if (j.ok) log.debug("git {s}", .{what}) else log.info("git {s} failed: {s}", .{ what, j.err[0..@min(j.err.len, 400)] });
        var old = r.done.load(.monotonic);
        while (true) {
            j.next = old;
            old = r.done.cmpxchgWeak(old, j, .release, .monotonic) orelse break;
        }
        const one: u64 = 1;
        if (r.wake >= 0) _ = linux.write(r.wake, @ptrCast(&one), 8);
    }

    /// A finished job, for `take`'s caller to look at and `free`.
    pub fn take(r: *Repo) ?*Job {
        const j = r.done.swap(null, .acquire) orelse return null;
        // Put back all but one.
        if (j.next) |rest| {
            var last = rest;
            while (last.next) |n| last = n;
            var old = r.done.load(.monotonic);
            while (true) {
                last.next = old;
                old = r.done.cmpxchgWeak(old, rest, .release, .monotonic) orelse break;
            }
            j.next = null;
        }
        if (j.thread) |t| t.join();
        j.thread = null;
        for (&r.running) |*x| if (x.* == j) {
            x.* = null;
        };
        r.next();
        return j;
    }
    pub fn release(_: *Repo, j: *Job) void {
        free(j);
    }

    // ---- results -----------------------------------------------------------

    /// Take in what a job found. True when the screen may differ.
    pub fn accept(r: *Repo, j: *Job) !bool {
        switch (j.kind) {
            .top => {
                if (r.state != .asking) return false;
                const t = std.mem.trimEnd(u8, j.out, "\n");
                if (!j.ok or t.len == 0) {
                    r.state = .none;
                    return true;
                }
                r.gpa.free(r.top);
                r.top = try r.gpa.dupe(u8, t);
                r.state = .ready;
                r.stale = true;
                return true;
            },
            .status => return if (j.ok) r.parse(j.out) else false,
            .base => {
                const f = r.files.get(j.doc) orelse return false;
                if (f.asked != j.commit) return false;
                if (f.base) |b| r.gpa.free(b);
                f.base = null;
                if (j.ok and j.out.len <= size_limit and std.mem.findScalar(u8, j.out[0..@min(j.out.len, 8000)], 0) == null) f.base = try r.gpa.dupe(u8, j.out);
                f.known = true;
                f.version = std.math.maxInt(u64);
                return true;
            },
            .blame => {
                const f = r.files.get(j.doc) orelse return false;
                if (!j.ok or f.blame_asked != j.commit) return false;
                const b = try parseBlame(r.gpa, j.out);
                if (f.blame) |*old| old.deinit();
                f.blame = b;
                return true;
            },
            .branches => {
                r.branches.clearRetainingCapacity();
                _ = r.branch_arena.reset(.retain_capacity);
                const al = r.branch_arena.allocator();
                var it = std.mem.tokenizeScalar(u8, j.out, '\n');
                while (it.next()) |l| if (!std.mem.endsWith(u8, l, "/HEAD")) try r.branches.append(r.gpa, try al.dupe(u8, l));
                return true;
            },
            .last => {
                if (!j.ok or j.commit != r.commit) return false;
                const l = std.mem.trimEnd(u8, j.out, "\n");
                const cut = std.mem.findScalar(u8, l, ' ') orelse return false;
                _ = r.story_arena.reset(.retain_capacity);
                r.story.time = std.fmt.parseInt(i64, l[0..cut], 10) catch 0;
                r.story.subject = "";
                r.story.subject = try r.story_arena.allocator().dupe(u8, l[cut + 1 ..]);
                return true;
            },
            .times => {
                if (!j.ok or j.commit != r.commit) return false;
                r.story.count(j.out, @intCast(@divFloor(Io.Clock.real.now(r.io).nanoseconds, std.time.ns_per_s)));
                return true;
            },
            .sizes => {
                if (!j.ok) return false;
                try r.measure(j.out);
                return true;
            },
            .history => {
                r.history = &.{};
                _ = r.history_arena.reset(.retain_capacity);
                if (j.ok) r.history = try parseHistory(r.history_arena.allocator(), j.out);
                return true;
            },
            .stashes => {
                r.stashes = &.{};
                _ = r.stash_arena.reset(.retain_capacity);
                if (j.ok) r.stashes = try parseStashes(r.stash_arena.allocator(), j.out);
                return true;
            },
            .message, .patch, .before, .after, .last_message => return true,
            .action => {
                r.stale = true;
                return true;
            },
        }
    }

    /// `new\tgone\tpath`, or without a path and then the old and the new one.
    fn measure(r: *Repo, out: []const u8) !void {
        r.sizes = .empty;
        _ = r.sizes_arena.reset(.retain_capacity);
        const al = r.sizes_arena.allocator();
        var it = std.mem.splitScalar(u8, out, 0);
        while (it.next()) |l| {
            var part = std.mem.splitScalar(u8, l, '\t');
            const new = part.next() orelse continue;
            const gone = part.next() orelse continue;
            var path = part.rest();
            if (path.len == 0) {
                _ = it.next();
                path = it.next() orelse return;
            }
            // Dashes stand for files that are not text.
            const n = std.fmt.parseInt(u32, new, 10) catch continue;
            try r.sizes.put(al, try al.dupe(u8, path), .{ n, std.fmt.parseInt(u32, gone, 10) catch continue });
        }
    }

    pub fn parse(r: *Repo, out: []const u8) !bool {
        const hash = std.hash.Wyhash.hash(1, out);
        if (hash == r.hash) return false;
        r.hash = hash;
        r.marks = .empty;
        r.dirs = .empty;
        r.entries = &.{};
        r.branch = "";
        r.upstream = false;
        r.ahead = 0;
        r.behind = 0;
        r.commit = 0;
        _ = r.arena.reset(.retain_capacity);
        const al = r.arena.allocator();
        var list: std.ArrayList(Entry) = .empty;
        var it = std.mem.splitScalar(u8, try al.dupe(u8, out), 0);
        while (it.next()) |l| {
            if (l.len < 3) continue;
            switch (l[0]) {
                '#' => {
                    const x = l[2..];
                    if (std.mem.startsWith(u8, x, "branch.oid ")) {
                        const id = x["branch.oid ".len..];
                        if (id[0] != '(') r.commit = std.hash.Wyhash.hash(7, id) | 1;
                    } else if (std.mem.startsWith(u8, x, "branch.head ")) r.branch = x["branch.head ".len..] //
                    else if (std.mem.startsWith(u8, x, "branch.upstream ")) r.upstream = true //
                    else if (std.mem.startsWith(u8, x, "branch.ab ")) {
                        var n = std.mem.tokenizeAny(u8, x["branch.ab ".len..], " +-");
                        r.ahead = std.fmt.parseInt(u32, n.next() orelse "0", 10) catch 0;
                        r.behind = std.fmt.parseInt(u32, n.next() orelse "0", 10) catch 0;
                    }
                },
                '!' => try r.marks.put(al, std.mem.trimEnd(u8, l[2..], "/"), .ignored),
                '?' => {
                    try list.append(al, .{ .path = l[2..], .mark = .untracked, .staged = .no });
                    try r.marks.put(al, std.mem.trimEnd(u8, l[2..], "/"), .untracked);
                    try r.above(l[2..], .untracked);
                },
                '1', '2', 'u' => {
                    // The path comes after a fixed number of fields.
                    const skip: usize = switch (l[0]) {
                        '1' => 8,
                        '2' => 9,
                        else => 10,
                    };
                    var at: usize = 0;
                    for (0..skip) |_| at = (std.mem.findScalarPos(u8, l, at, ' ') orelse break) + 1 else {
                        const path = l[at..];
                        const x = l[2];
                        const y = l[3];
                        const mark: Mark = if (l[0] == 'u') .conflict else if (x == 'D' or y == 'D') .deleted else if (x == 'A') .added else if (l[0] == '2') .renamed else .modified;
                        try list.append(al, .{ .path = path, .mark = mark, .staged = if (l[0] == 'u' or x == '.') .no else if (y == '.') .yes else .partly });
                        // What was new or renamed and then changed counts as changed.
                        const now: Mark = if (y == 'M' and mark != .conflict) .modified else mark;
                        try r.marks.put(al, path, now);
                        // A renamed file is new where it is, and gone from where it was.
                        try r.above(path, if (now == .renamed) .added else now);
                    }
                    if (l[0] == '2') if (it.next()) |old| try r.above(old, .deleted);
                },
                else => {},
            }
        }
        std.mem.sort(Entry, list.items, {}, struct {
            fn rank(e: Entry) u8 {
                return switch (e.mark) {
                    .conflict => 0,
                    .untracked => 2,
                    else => 1,
                };
            }
            fn less(_: void, x: Entry, y: Entry) bool {
                if (rank(x) != rank(y)) return rank(x) < rank(y);
                return std.mem.lessThan(u8, x.path, y.path);
            }
        }.less);
        r.entries = list.items;
        return true;
    }

    /// Folders show the most important thing inside them.
    fn above(r: *Repo, path: []const u8, mark: Mark) !void {
        var dir = std.fs.path.dirname(std.mem.trimEnd(u8, path, "/"));
        while (dir) |d| : (dir = std.fs.path.dirname(d)) {
            const e = try r.dirs.getOrPutValue(r.arena.allocator(), d, mark);
            if (@backingInt(mark) > @backingInt(e.value_ptr.*)) e.value_ptr.* = mark;
        }
        const top = try r.dirs.getOrPutValue(r.arena.allocator(), "", mark);
        if (@backingInt(mark) > @backingInt(top.value_ptr.*)) top.value_ptr.* = mark;
    }

    /// The state of a file or folder, given its full path.
    pub fn markOf(r: *const Repo, path: []const u8, dir: bool) Mark {
        if (r.state != .ready) return .none;
        const rel = files.relative(r.top, path) orelse return if (std.mem.eql(u8, r.top, path)) r.dirs.get("") orelse .none else .none;
        if (r.marks.get(rel)) |m| return m;
        if (dir) if (r.dirs.get(rel)) |m| return m;
        var up = std.fs.path.dirname(rel);
        while (up) |d| : (up = std.fs.path.dirname(d)) if (r.marks.get(d)) |m| switch (m) {
            .ignored, .untracked => return m,
            else => {},
        };
        return .none;
    }

    // ---- open files --------------------------------------------------------

    pub fn forget(r: *Repo, d: *const Doc) void {
        if (r.files.fetchRemove(d.uid)) |kv| kv.value.deinit(r.gpa);
    }

    /// What is known about an open file, asking git when that is nothing yet.
    pub fn fileOf(r: *Repo, d: *Doc, want_blame: bool) !?*File {
        // An old version of a file was put here with what it is compared to.
        if (r.state == .ready and d.path == null) return r.files.get(d.uid);
        if (r.state != .ready or d.path == null or d.binary or d.image != null or d.buf.len() > size_limit) return null;
        const rel = files.relative(r.top, d.path.?) orelse return null;
        const f = r.files.get(d.uid) orelse blk: {
            const f = try r.gpa.create(File);
            errdefer r.gpa.destroy(f);
            f.* = .{};
            try r.files.put(r.gpa, d.uid, f);
            break :blk f;
        };
        if (r.commit == 0) return f;
        var name: [Io.Dir.max_path_bytes + 5]u8 = undefined;
        if (f.asked != r.commit) {
            f.asked = r.commit;
            try r.start(.{ .kind = .base, .doc = d.uid }, &.{ "cat-file", "blob", try std.fmt.bufPrint(&name, "HEAD:{s}", .{rel}) });
        }
        if (want_blame and f.blame_asked != r.commit and f.base != null) {
            f.blame_asked = r.commit;
            try r.start(.{ .kind = .blame, .doc = d.uid }, &.{ "blame", "--porcelain", "HEAD", "--", d.path.? });
        }
        return f;
    }

    /// Compare a text that is no file with `base` from now on.
    pub fn against(r: *Repo, d: *const Doc, base: []const u8) !void {
        const f = try r.gpa.create(File);
        errdefer r.gpa.destroy(f);
        f.* = .{ .base = try r.gpa.dupe(u8, base), .known = true };
        errdefer r.gpa.free(f.base.?);
        try r.files.put(r.gpa, d.uid, f);
    }

    /// Compare the text with the committed one again if it changed.
    pub fn compare(r: *Repo, f: *File, d: *Doc) !void {
        if (f.version == d.version) return;
        f.version = d.version;
        f.hunks.clearRetainingCapacity();
        const base = f.base orelse return;
        const now = try r.gpa.alloc(u8, d.buf.len());
        defer r.gpa.free(now);
        const x = try hashLines(r.gpa, base);
        defer r.gpa.free(x);
        const y = try hashLines(r.gpa, d.buf.read(0, now));
        defer r.gpa.free(y);
        try diff(r.gpa, x, y, &f.hunks);
    }
};

/// The line in the committed text for a line of the current one; null when it
/// is new or changed.
pub fn origin(hunks: []const Hunk, line: usize) ?usize {
    var shift: isize = 0;
    for (hunks) |h| {
        if (line < h.b0) break;
        if (line < h.b1) return null;
        shift = @as(isize, @intCast(h.a1)) - @as(isize, @intCast(h.b1));
    }
    return @intCast(@as(isize, @intCast(line)) + shift);
}

pub fn hashLines(gpa: Allocator, s: []const u8) ![]u64 {
    var out: std.ArrayList(u64) = .empty;
    errdefer out.deinit(gpa);
    var it = std.mem.splitScalar(u8, s, '\n');
    // A line that has a break after it differs from the same one at the end.
    while (it.next()) |l| try out.append(gpa, std.hash.Wyhash.hash(@intFromBool(it.index != null), std.mem.trimEnd(u8, l, "\r")));
    return out.toOwnedSlice(gpa);
}

/// Smallest set of changed lines, after Myers. Texts that differ too much
/// come back as one big change.
pub fn diff(gpa: Allocator, a_all: []const u64, b_all: []const u64, out: *std.ArrayList(Hunk)) !void {
    var lo: usize = 0;
    while (lo < a_all.len and lo < b_all.len and a_all[lo] == b_all[lo]) lo += 1;
    var tail: usize = 0;
    while (tail < a_all.len - lo and tail < b_all.len - lo and a_all[a_all.len - 1 - tail] == b_all[b_all.len - 1 - tail]) tail += 1;
    const a = a_all[lo .. a_all.len - tail];
    const b = b_all[lo .. b_all.len - tail];
    if (a.len == 0 and b.len == 0) return;
    const whole: Hunk = .{ .a0 = lo, .a1 = lo + a.len, .b0 = lo, .b1 = lo + b.len };
    if (a.len == 0 or b.len == 0) return out.append(gpa, whole);

    const n: isize = @intCast(a.len);
    const m: isize = @intCast(b.len);
    const most: usize = @min(a.len + b.len, 1200);
    const v = try gpa.alloc(isize, 2 * most + 3);
    defer gpa.free(v);
    @memset(v, 0);
    const mid: isize = @intCast(most + 1);
    var trace: std.ArrayList(isize) = .empty;
    defer trace.deinit(gpa);
    var steps: usize = 0;
    const found = search: while (steps <= most) : (steps += 1) {
        const d: isize = @intCast(steps);
        // What this step starts from, for finding the way back.
        try trace.appendSlice(gpa, v[@intCast(mid - d)..@intCast(mid + d + 1)]);
        var k = -d;
        while (k <= d) : (k += 2) {
            const down = k == -d or (k != d and v[@intCast(mid + k - 1)] < v[@intCast(mid + k + 1)]);
            var x = if (down) v[@intCast(mid + k + 1)] else v[@intCast(mid + k - 1)] + 1;
            var y = x - k;
            while (x < n and y < m and a[@intCast(x)] == b[@intCast(y)]) {
                x += 1;
                y += 1;
            }
            v[@intCast(mid + k)] = x;
            if (x >= n and y >= m) break :search true;
        }
    } else false;
    if (!found) return out.append(gpa, whole);

    const gone = try gpa.alloc(bool, a.len);
    defer gpa.free(gone);
    const new = try gpa.alloc(bool, b.len);
    defer gpa.free(new);
    @memset(gone, false);
    @memset(new, false);
    var x = n;
    var y = m;
    while (steps > 0) : (steps -= 1) {
        const d: isize = @intCast(steps);
        // Step `s` stored 2s + 1 numbers, so they start at s².
        const at: isize = d * d + d;
        const k = x - y;
        const get = struct {
            fn get(t: []const isize, base: isize, i: isize, reach: isize) isize {
                return if (i < -reach or i > reach) -1 else t[@intCast(base + i)];
            }
        }.get;
        const down = k == -d or (k != d and get(trace.items, at, k - 1, d) < get(trace.items, at, k + 1, d));
        const pk = if (down) k + 1 else k - 1;
        const px = get(trace.items, at, pk, d);
        const py = px - pk;
        if (down) new[@intCast(py)] = true else gone[@intCast(px)] = true;
        x = px;
        y = py;
    }
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len or j < b.len) {
        const p = i;
        const q = j;
        while (i < a.len and gone[i]) i += 1;
        while (j < b.len and new[j]) j += 1;
        if (i > p or j > q) {
            try out.append(gpa, .{ .a0 = lo + p, .a1 = lo + i, .b0 = lo + q, .b1 = lo + j });
        } else {
            i += 1;
            j += 1;
        }
    }
}

pub fn parseBlame(gpa: Allocator, out: []const u8) !Blame {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const al = arena.allocator();
    var authors: std.ArrayList(Author) = .empty;
    var lines: std.ArrayList(u32) = .empty;
    var known: std.StringHashMapUnmanaged(u32) = .empty;
    var now: u32 = 0;
    var it = std.mem.splitScalar(u8, out, '\n');
    var head = true;
    while (it.next()) |l| {
        if (l.len == 0) continue;
        if (l[0] == '\t') {
            try lines.append(al, now);
            head = true;
        } else if (head) {
            head = false;
            const id = l[0 .. std.mem.findScalar(u8, l, ' ') orelse return error.BadBlame];
            const e = try known.getOrPut(al, id);
            if (!e.found_existing) {
                e.key_ptr.* = try al.dupe(u8, id);
                e.value_ptr.* = @intCast(authors.items.len);
                try authors.append(al, .{ .id = e.key_ptr.* });
            }
            now = e.value_ptr.*;
        } else if (std.mem.startsWith(u8, l, "author ")) {
            authors.items[now].name = try al.dupe(u8, l[7..]);
        } else if (std.mem.startsWith(u8, l, "author-mail ")) {
            authors.items[now].mail = try al.dupe(u8, l[12..]);
        } else if (std.mem.eql(u8, l, "boundary")) {
            authors.items[now].edge = true;
        } else if (std.mem.startsWith(u8, l, "author-time ")) {
            authors.items[now].time = std.fmt.parseInt(i64, l[12..], 10) catch 0;
        } else if (std.mem.startsWith(u8, l, "summary ")) {
            authors.items[now].summary = try al.dupe(u8, l[8..]);
        }
    }
    return .{ .arena = arena, .authors = authors.items, .lines = lines.items };
}

/// `22 minutes ago`
pub fn ago(buf: *[32]u8, seconds: i64, now: i64) []const u8 {
    const s: u64 = @intCast(@max(now - seconds, 0));
    if (s < 60) return "just now";
    const steps = [_]struct { u64, []const u8 }{ .{ 60, "minute" }, .{ 3600, "hour" }, .{ 86400, "day" }, .{ 7 * 86400, "week" }, .{ 2629800, "month" }, .{ 31557600, "year" } };
    var i: usize = steps.len - 1;
    while (s < steps[i][0]) i -= 1;
    const n = s / steps[i][0];
    return std.fmt.bufPrint(buf, "{d} {s}{s} ago", .{ n, steps[i][1], if (n == 1) "" else "s" }) catch "";
}
test "times gone by" {
    var buf: [32]u8 = undefined;
    const t = std.testing;
    try t.expectEqualStrings("just now", ago(&buf, 100, 90));
    try t.expectEqualStrings("1 minute ago", ago(&buf, 0, 119));
    try t.expectEqualStrings("22 minutes ago", ago(&buf, 0, 22 * 60 + 5));
    try t.expectEqualStrings("2 years ago", ago(&buf, 0, 2 * 31557600));
}

/// `12 Dec 2026`
pub fn date(buf: *[16]u8, seconds: i64) []const u8 {
    const day = (std.time.epoch.EpochSeconds{ .secs = @intCast(@max(seconds, 0)) }).getEpochDay().calculateYearDay();
    const md = day.calculateMonthDay();
    const names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    return std.fmt.bufPrint(buf, "{d} {s} {d}", .{ @as(u32, md.day_index) + 1, names[md.month.numeric() - 1], day.year }) catch "";
}

test "line differences turn one text into the other" {
    const t = std.testing;
    var prng: std.Random.DefaultPrng = .init(5);
    const rnd = prng.random();
    for (0..400) |round| {
        var a: [60]u64 = undefined;
        var b: [60]u64 = undefined;
        const n = rnd.uintAtMost(usize, a.len);
        const m = rnd.uintAtMost(usize, b.len);
        const kinds: u64 = 1 + round % 9;
        for (a[0..n]) |*x| x.* = rnd.uintLessThan(u64, kinds);
        for (b[0..m]) |*x| x.* = rnd.uintLessThan(u64, kinds);
        var h: std.ArrayList(Hunk) = .empty;
        defer h.deinit(t.allocator);
        try diff(t.allocator, a[0..n], b[0..m], &h);
        // Rebuild `b` from `a` and the hunks.
        var out: std.ArrayList(u64) = .empty;
        defer out.deinit(t.allocator);
        var i: usize = 0;
        for (h.items) |x| {
            try t.expect(x.a0 >= i and (x.a1 > x.a0 or x.b1 > x.b0));
            try out.appendSlice(t.allocator, a[i..x.a0]);
            try t.expectEqual(x.b0, out.items.len);
            try out.appendSlice(t.allocator, b[x.b0..x.b1]);
            i = x.a1;
        }
        try out.appendSlice(t.allocator, a[i..n]);
        try t.expectEqualSlices(u64, b[0..m], out.items);
        for (0..m) |l| if (origin(h.items, l)) |o| try t.expectEqual(b[l], a[o]);
    }
}

test "small differences are found exactly" {
    const t = std.testing;
    var h: std.ArrayList(Hunk) = .empty;
    defer h.deinit(t.allocator);
    try diff(t.allocator, &.{ 1, 2, 3, 4, 5, 6 }, &.{ 1, 9, 3, 4, 6, 7 }, &h);
    try t.expectEqualSlices(Hunk, &.{ .{ .a0 = 1, .a1 = 2, .b0 = 1, .b1 = 2 }, .{ .a0 = 4, .a1 = 5, .b0 = 4, .b1 = 4 }, .{ .a0 = 6, .a1 = 6, .b0 = 5, .b1 = 6 } }, h.items);
}

test "status" {
    const t = std.testing;
    var env: std.process.Environ.Map = .init(t.allocator);
    defer env.deinit();
    var r: Repo = try .init(t.allocator, t.io, &env, "/r/sub", -1);
    defer r.deinit();
    r.top = try t.allocator.dupe(u8, "/r");
    r.state = .ready;
    const z = "\x00";
    try t.expect(try r.parse("# branch.oid abc" ++ z ++ "# branch.head main" ++ z ++ "# branch.upstream origin/main" ++ z ++ "# branch.ab +2 -1" ++ z ++
        "1 .M N... 100644 100644 100644 a b src/with space.zig" ++ z ++ "1 A. N... 0 1 1 a b new.zig" ++ z ++
        "2 R. N... 1 1 1 a b R100 to.c" ++ z ++ "from.c" ++ z ++ "u UU N... 1 1 1 1 a b c deep/er/x.c" ++ z ++ "? lib/" ++ z ++ "! zig-out/" ++ z));
    try t.expectEqualStrings("main", r.branch);
    try t.expectEqual(2, r.ahead);
    try t.expectEqual(1, r.behind);
    try t.expectEqual(5, r.entries.len);
    try t.expectEqualStrings("deep/er/x.c", r.entries[0].path);
    try t.expectEqual(.modified, r.markOf("/r/src/with space.zig", false));
    try t.expectEqual(.modified, r.markOf("/r/src", true));
    try t.expectEqual(.added, r.markOf("/r/new.zig", false));
    try t.expectEqual(.renamed, r.markOf("/r/to.c", false));
    try t.expectEqual(.none, r.markOf("/r/from.c", false));
    try t.expectEqual(.conflict, r.markOf("/r/deep", true));
    try t.expectEqual(.untracked, r.markOf("/r/lib/a/b.c", false));
    try t.expectEqual(.ignored, r.markOf("/r/zig-out/bin", true));
    try t.expectEqual(.none, r.markOf("/elsewhere", false));
    try t.expectEqual(.conflict, r.markOf("/r", true));
    // Moving a file out of a folder shows there as something deleted.
    try t.expect(try r.parse("2 R. N... 1 1 1 a b R100 new/a.c" ++ z ++ "old/a.c" ++ z ++ "2 RM N... 1 1 1 a b R90 new/b.c" ++ z ++ "b.c" ++ z));
    try t.expectEqual(.deleted, r.markOf("/r/old", true));
    try t.expectEqual(.modified, r.markOf("/r/new", true));
    try t.expectEqual(.modified, r.markOf("/r/new/b.c", false));
    try t.expectEqual(.deleted, r.markOf("/r", true));
}

test "sizes of changes, and commits over time" {
    const t = std.testing;
    var env: std.process.Environ.Map = .init(t.allocator);
    defer env.deinit();
    var r: Repo = try .init(t.allocator, t.io, &env, "/r", -1);
    defer r.deinit();
    try r.measure("3\t1\ta b.zig\x00-\t-\tx.png\x000\t2\t\x00old.c\x00new.c\x00");
    try t.expectEqual(2, r.sizes.count());
    try t.expectEqual([2]u32{ 3, 1 }, r.sizes.get("a b.zig").?);
    try t.expectEqual([2]u32{ 0, 2 }, r.sizes.get("new.c").?);
    const day = std.time.s_per_day;
    var s: Story = .{};
    s.count("8640000\n8639999\n8553599\n", 100 * day);
    try t.expect(s.days);
    try t.expectEqual([3]u32{ 0, 1, 2 }, s.counts[49..].*);
    s.count("8640000\n86400\n", 100 * day);
    try t.expect(!s.days);
    try t.expectEqual(1, s.counts[51]);
    try t.expectEqual(1, s.counts[51 - 14]);
}

test "history and stashes" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const h = try parseHistory(al, "\x01c3\x00Ann\x0030\x00Merge\x00\x01c2\x00Bo\x0020\x00two\x00\nR080\x00a.txt\x00b c.txt\x00\x01c1\x00Ann\x0010\x00one\x00\nA\x00a.txt\x00");
    try t.expectEqual(3, h.len);
    try t.expectEqualStrings("b c.txt", h[0].path);
    try t.expectEqualStrings("b c.txt", h[1].path);
    try t.expectEqualStrings("a.txt", h[1].old_path);
    try t.expect(h[1].time == 20 and h[2].mark == 'A');
    try t.expectEqualStrings("one", h[2].subject);
    const s = try parseStashes(al, "stash@{0}\x005\x00On main: x\x00stash@{1}\x004\x00WIP on main: y\x00");
    try t.expectEqual(2, s.len);
    try t.expectEqualStrings("stash@{1}", s[1].ref);
}

test "blame" {
    const t = std.testing;
    var b = try parseBlame(t.allocator, "aaa 1 1 2\nauthor Some One\nauthor-time 86400\nsummary First\nfilename x\n\tcode\naaa 2 2\n\t\nbbb 1 3 1\nauthor B\nsummary Two\n\tauthor X\n");
    defer b.deinit();
    try t.expectEqualSlices(u32, &.{ 0, 0, 1 }, b.lines);
    try t.expectEqualStrings("Some One", b.authors[0].name);
    try t.expectEqualStrings("Two", b.authors[1].summary);
    var buf: [16]u8 = undefined;
    try t.expectEqualStrings("2 Jan 1970", date(&buf, b.authors[0].time));
}
