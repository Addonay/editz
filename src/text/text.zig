//! Text storage. A document is a balanced tree of pieces that point into the
//! original file (often memory mapped) or into append-only memory, so opening,
//! editing and undoing cost the same for 5 KB and 5 GB. Nodes are reference
//! counted and copied on write: keeping an old root is an undo step.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// Added text is kept in pieces of at most this size.
const piece_max = 64 * 1024;
/// Newlines are counted per block; finding a line scans at most one or two.
const block = 8 * 1024;
const segment_blocks = 512;
/// Undo steps are given up beyond this many pieces, about 700 MB.
pub const most_nodes = 8_000_000;

const Vec = @Vector(32, u8);

pub fn countNewlines(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i + 32 <= s.len) : (i += 32) {
        const v: Vec = s[i..][0..32].*;
        n += @popCount(@as(u32, @bitCast(v == @as(Vec, @splat('\n')))));
    }
    for (s[i..]) |c| n += @intFromBool(c == '\n');
    return n;
}

fn flipCase(c: u8) u8 {
    return if (std.ascii.isAlphabetic(c)) c ^ 0x20 else c;
}

/// First occurrence of `needle`, optionally ignoring ASCII case.
pub fn find(hay: []const u8, needle: []const u8, nocase: bool) ?usize {
    if (needle.len == 0 or hay.len < needle.len) return null;
    const first = needle[0];
    const last = needle[needle.len - 1];
    const f0: Vec = @splat(first);
    const f1: Vec = @splat(if (nocase) flipCase(first) else first);
    const l0: Vec = @splat(last);
    const l1: Vec = @splat(if (nocase) flipCase(last) else last);
    const end = hay.len - needle.len + 1;
    var i: usize = 0;
    while (i + 32 <= end) : (i += 32) {
        const a: Vec = hay[i..][0..32].*;
        const b: Vec = hay[i + needle.len - 1 ..][0..32].*;
        const fa: u32 = @as(u32, @bitCast(a == f0)) | @as(u32, @bitCast(a == f1));
        const fb: u32 = @as(u32, @bitCast(b == l0)) | @as(u32, @bitCast(b == l1));
        var m = fa & fb;
        while (m != 0) : (m &= m - 1) {
            const at = i + @ctz(m);
            if (same(hay[at..][0..needle.len], needle, nocase)) return at;
        }
    }
    while (i < end) : (i += 1) if (same(hay[i..][0..needle.len], needle, nocase)) return i;
    return null;
}

fn same(a: []const u8, b: []const u8, nocase: bool) bool {
    return if (nocase) std.ascii.eqlIgnoreCase(a, b) else std.mem.eql(u8, a, b);
}

/// The file as it was opened, with newline counts per block. Large files are
/// counted by background threads; `known` is how far the counts reach.
const Source = struct {
    data: []const u8,
    /// Newlines before each block.
    cum: []u64,
    counts: []u32,
    known: usize = 0,
    next: std.atomic.Value(usize) = .init(0),
    stop: std.atomic.Value(bool) = .init(false),
    done: []std.atomic.Value(bool),
    front: usize = 0,
    threads: [4]?std.Thread = @splat(null),
    /// The file, to count without filling memory with it; or -1.
    fd: i32 = -1,

    fn segEnd(s: *const Source, seg: usize) usize {
        return @min((seg + 1) * segment_blocks, s.counts.len);
    }

    fn countSegment(s: *Source, seg: usize) void {
        if (s.fd >= 0) return s.countFile(seg);
        for (seg * segment_blocks..s.segEnd(seg)) |b| {
            if (s.stop.load(.monotonic)) return;
            s.counts[b] = @intCast(countNewlines(s.data[b * block .. @min((b + 1) * block, s.data.len)]));
        }
        s.done[seg].store(true, .release);
    }

    /// The same through a small buffer: neither this process nor the system's
    /// cache ends up holding the whole file.
    fn countFile(s: *Source, seg: usize) void {
        var buf: [32 * block]u8 = undefined;
        var b = seg * segment_blocks;
        const end = s.segEnd(seg);
        while (b < end) {
            if (s.stop.load(.monotonic)) return;
            const n: usize = @min(end - b, 32);
            const want = @min(n * block, s.data.len - b * block);
            var got: usize = 0;
            while (got < want) {
                const k = readSome(s.fd, buf[got..want], b * block + got);
                if (k == 0) break; // cut short on disk
                got += k;
            }
            for (0..n) |i| s.counts[b + i] = @intCast(countNewlines(buf[@min(i * block, got)..@min((i + 1) * block, got)]));
            b += n;
        }
        s.done[seg].store(true, .release);
    }

    fn work(s: *Source) void {
        while (!s.stop.load(.monotonic)) {
            const seg = s.next.fetchAdd(1, .monotonic);
            if (seg >= s.done.len) return;
            s.countSegment(seg);
        }
    }

    /// Fold finished segments into the running totals.
    fn advance(s: *Source) bool {
        const before = s.front;
        while (s.front < s.done.len and s.done[s.front].load(.acquire)) : (s.front += 1) {
            for (s.front * segment_blocks..s.segEnd(s.front)) |b| s.cum[b + 1] = s.cum[b] + s.counts[b];
            s.known = @min(s.segEnd(s.front) * block, s.data.len);
        }
        return s.front != before;
    }

    fn prefix(s: *const Source, x: usize) u64 {
        const b = x / block;
        return s.cum[b] + countNewlines(s.data[b * block .. x]);
    }
};

fn readSome(fd: i32, out: []u8, at: usize) usize {
    const linux = std.os.linux;
    const uncached = 0x80; // RWF_DONTCACHE
    var flags: u32 = uncached;
    while (true) {
        const v = [_]std.posix.iovec{.{ .base = out.ptr, .len = out.len }};
        const r = linux.preadv2(fd, &v, 1, @intCast(at), flags);
        switch (linux.errno(r)) {
            .SUCCESS => return r,
            .INTR => {},
            else => if (flags == 0) return 0 else {
                flags = 0; // older systems, and file systems that cannot
            },
        }
    }
}

const Node = struct {
    l: ?*Node = null,
    r: ?*Node = null,
    refs: u32 = 1,
    /// Pieces in this subtree.
    count: u32 = 1,
    ptr: [*]const u8,
    len: usize,
    nl: u64,
    bytes: usize,
    lines: u64,
};

pub const Root = ?*Node;

pub const Buffer = struct {
    gpa: Allocator,
    src: *Source,
    root: Root = null,
    chunks: std.ArrayList([]u8) = .empty,
    used: usize = 0,
    rng: u64 = 0x9e3779b97f4a7c15,
    /// Nodes in all kept trees.
    live: usize = 0,

    /// `data` must outlive the buffer. Files over `sync_limit` are counted in
    /// the background; call `advance` until it is done.
    pub fn init(gpa: Allocator, data: []const u8, sync_limit: usize) !Buffer {
        return open(gpa, data, sync_limit, -1);
    }
    /// `fd` is the file that `data` maps, or -1.
    pub fn open(gpa: Allocator, data: []const u8, sync_limit: usize, fd: i32) !Buffer {
        const blocks = (data.len + block - 1) / block;
        const s = try gpa.create(Source);
        s.* = .{
            .data = data,
            .cum = try gpa.alloc(u64, blocks + 1),
            .counts = try gpa.alloc(u32, blocks),
            .done = try gpa.alloc(std.atomic.Value(bool), (blocks + segment_blocks - 1) / segment_blocks),
        };
        s.cum[0] = 0;
        if (fd >= 0) {
            const copy = std.os.linux.dup(fd);
            if (std.os.linux.errno(copy) == .SUCCESS) s.fd = @intCast(copy);
        }
        for (s.done) |*d| d.* = .init(false);
        if (data.len <= sync_limit) {
            s.work();
        } else {
            // Enough for the first screen, then the rest in parallel.
            s.countSegment(s.next.fetchAdd(1, .monotonic));
            for (&s.threads) |*t| t.* = std.Thread.spawn(.{}, Source.work, .{s}) catch null;
            if (s.threads[0] == null) s.work();
        }
        _ = s.advance();
        var b: Buffer = .{ .gpa = gpa, .src = s };
        if (data.len > 0) b.root = b.node(data);
        return b;
    }

    pub fn deinit(b: *Buffer) void {
        b.release(b.root);
        b.src.stop.store(true, .monotonic);
        for (b.src.threads) |t| if (t) |x| x.join();
        if (b.src.fd >= 0) _ = std.os.linux.close(b.src.fd);
        b.gpa.free(b.src.cum);
        b.gpa.free(b.src.counts);
        b.gpa.free(b.src.done);
        b.gpa.destroy(b.src);
        for (b.chunks.items) |c| b.gpa.free(c);
        b.chunks.deinit(b.gpa);
    }

    // ---- background line counting ------------------------------------------

    pub fn indexing(b: *const Buffer) bool {
        return b.src.known < b.src.data.len;
    }
    pub fn indexed(b: *const Buffer) f32 {
        return @floatCast(@as(f64, @floatFromInt(b.src.known)) / @as(f64, @floatFromInt(@max(b.src.data.len, 1))));
    }
    /// True when more lines are known; every kept root then needs `recount`.
    pub fn advance(b: *Buffer) bool {
        return b.indexing() and b.src.advance();
    }
    pub fn recount(b: *Buffer, root: Root) void {
        const n = root orelse return;
        b.recount(n.l);
        b.recount(n.r);
        n.nl = b.newlines(n.ptr, n.len);
        update(n);
    }

    fn newlines(b: *const Buffer, ptr: [*]const u8, n: usize) u64 {
        const s = b.src;
        const at = @intFromPtr(ptr) -% @intFromPtr(s.data.ptr);
        if (at >= s.data.len) return countNewlines(ptr[0..n]);
        const lo = @min(at, s.known);
        const hi = @min(at + n, s.known);
        if (hi - lo <= block) return countNewlines(s.data[lo..hi]);
        return s.prefix(hi) - s.prefix(lo);
    }

    /// Offset in the piece just after its `k`th newline (from 1).
    fn afterNewline(b: *const Buffer, n: *const Node, k_in: u64) usize {
        const s = b.src;
        var k = k_in;
        var bytes = n.ptr[0..n.len];
        const at = @intFromPtr(n.ptr) -% @intFromPtr(s.data.ptr);
        if (at < s.data.len and n.len > block) {
            const want = s.prefix(at) + k;
            // Last block with fewer than `want` newlines before it.
            var lo: usize = at / block;
            var hi: usize = @min(at + n.len, s.known) / block;
            while (lo < hi) {
                const mid = (lo + hi + 1) / 2;
                if (s.cum[mid] < want) lo = mid else hi = mid - 1;
            }
            const from = @max(lo * block, at);
            k = want - s.prefix(from);
            bytes = s.data[from .. at + n.len];
        }
        var i: usize = 0;
        while (i + 32 <= bytes.len) : (i += 32) {
            const v: Vec = bytes[i..][0..32].*;
            const c = @popCount(@as(u32, @bitCast(v == @as(Vec, @splat('\n')))));
            if (c >= k) break;
            k -= c;
        }
        while (true) : (i += 1) if (bytes[i] == '\n') {
            k -= 1;
            if (k == 0) return @intFromPtr(bytes.ptr) - @intFromPtr(n.ptr) + i + 1;
        };
    }

    // ---- tree --------------------------------------------------------------

    fn node(b: *Buffer, s: []const u8) *Node {
        const n = b.gpa.create(Node) catch @panic("out of memory");
        b.live += 1;
        const nl = b.newlines(s.ptr, s.len);
        n.* = .{ .ptr = s.ptr, .len = s.len, .nl = nl, .bytes = s.len, .lines = nl };
        return n;
    }

    fn update(n: *Node) void {
        n.bytes = n.len;
        n.lines = n.nl;
        n.count = 1;
        for ([_]Root{ n.l, n.r }) |c| if (c) |x| {
            n.bytes += x.bytes;
            n.lines += x.lines;
            n.count += x.count;
        };
    }

    pub fn retain(root: Root) Root {
        if (root) |n| n.refs += 1;
        return root;
    }

    pub fn release(b: *Buffer, root: Root) void {
        const n = root orelse return;
        n.refs -= 1;
        if (n.refs > 0) return;
        b.release(n.l);
        b.release(n.r);
        b.live -= 1;
        b.gpa.destroy(n);
    }

    /// Trade a reference for a node that nobody else sees.
    fn own(b: *Buffer, n: *Node) *Node {
        if (n.refs == 1) return n;
        const c = b.gpa.create(Node) catch @panic("out of memory");
        b.live += 1;
        c.* = n.*;
        c.refs = 1;
        _ = retain(c.l);
        _ = retain(c.r);
        n.refs -= 1;
        return c;
    }

    fn random(b: *Buffer, below: u64) u64 {
        b.rng ^= b.rng << 13;
        b.rng ^= b.rng >> 7;
        b.rng ^= b.rng << 17;
        return b.rng % below;
    }

    /// Picking the root by size keeps the tree balanced without rotations.
    fn merge(b: *Buffer, l: Root, r: Root) Root {
        const x = l orelse return r;
        const y = r orelse return l;
        if (b.random(@as(u64, x.count) + y.count) < x.count) {
            const n = b.own(x);
            n.r = b.merge(n.r, y);
            update(n);
            return n;
        }
        const n = b.own(y);
        n.l = b.merge(x, n.l);
        update(n);
        return n;
    }

    const Pair = struct { Root, Root };

    fn split(b: *Buffer, root: Root, at: usize) Pair {
        const n = b.own(root orelse return .{ null, null });
        const lb = if (n.l) |l| l.bytes else 0;
        if (at <= lb) {
            const p = b.split(n.l, at);
            n.l = p[1];
            update(n);
            return .{ p[0], n };
        }
        if (at >= lb + n.len) {
            const p = b.split(n.r, at - lb - n.len);
            n.r = p[0];
            update(n);
            return .{ n, p[1] };
        }
        const k = at - lb;
        const right = b.node(n.ptr[k..n.len]);
        const rest = n.r;
        n.r = null;
        n.len = k;
        n.nl = b.newlines(n.ptr, k);
        update(n);
        return .{ n, b.merge(right, rest) };
    }

    /// Copy into append-only memory, as much as fits in one chunk.
    fn stash(b: *Buffer, s: []const u8) []const u8 {
        if (b.chunks.items.len == 0 or b.used == piece_max) {
            const c = b.gpa.alloc(u8, piece_max) catch @panic("out of memory");
            b.chunks.append(b.gpa, c) catch @panic("out of memory");
            b.used = 0;
        }
        const c = b.chunks.items[b.chunks.items.len - 1];
        const n = @min(s.len, piece_max - b.used);
        const dst = c[b.used..][0..n];
        @memcpy(dst, s[0..n]);
        b.used += n;
        return dst;
    }

    /// Grow the last piece if `s` directly follows it in memory.
    fn extend(b: *Buffer, root: Root, s: []const u8) ?*Node {
        const top = root orelse return null;
        var n = top;
        while (n.r) |r| n = r;
        if (n.ptr + n.len != s.ptr or b.used == s.len) return null;
        return b.extendAt(top, s);
    }
    fn extendAt(b: *Buffer, top: *Node, s: []const u8) *Node {
        const n = b.own(top);
        if (n.r) |r| n.r = b.extendAt(r, s) else {
            n.len += s.len;
            n.nl += countNewlines(s);
        }
        update(n);
        return n;
    }

    pub fn insert(b: *Buffer, at: usize, bytes: []const u8) void {
        if (bytes.len == 0) return;
        const p = b.split(b.root, at);
        var l = p[0];
        var rest = bytes;
        while (rest.len > 0) {
            const s = b.stash(rest);
            rest = rest[s.len..];
            l = b.extend(l, s) orelse b.merge(l, b.node(s));
        }
        b.root = b.merge(l, p[1]);
    }

    pub fn delete(b: *Buffer, lo: usize, hi: usize) void {
        if (hi <= lo) return;
        const p = b.split(b.root, lo);
        const q = b.split(p[1], hi - lo);
        b.release(q[0]);
        b.root = b.merge(p[0], q[1]);
    }

    /// Replace `size` bytes at each of the sorted offsets, in one pass.
    pub fn replaceMany(b: *Buffer, at: []const usize, size: usize, with: []const u8) !void {
        return b.replaceEach(at, &.{}, size, &.{with});
    }
    /// The same with a size and a text for each place, if there are as many.
    pub fn replaceEach(b: *Buffer, at: []const usize, sizes: []const u32, same_size: usize, with: []const []const u8) !void {
        // One text for all is kept once.
        var shared: std.ArrayList([]const u8) = .empty;
        defer shared.deinit(b.gpa);
        if (with.len == 1) {
            var rest = with[0];
            while (rest.len > 0) {
                const got = b.stash(rest);
                try shared.append(b.gpa, got);
                rest = rest[got.len..];
            }
        }
        var out: std.ArrayList([]const u8) = .empty;
        defer out.deinit(b.gpa);
        const old = try b.pieces(b.gpa);
        defer b.gpa.free(old);
        var i: usize = 0; // piece
        var off: usize = 0; // within it
        var pos: usize = 0;
        for (0..at.len + 1) |m| {
            const stop = if (m < at.len) at[m] else b.len();
            while (pos < stop) {
                const n = @min(old[i].len - off, stop - pos);
                try out.append(b.gpa, old[i][off..][0..n]);
                pos += n;
                off += n;
                if (off == old[i].len) {
                    i += 1;
                    off = 0;
                }
            }
            if (m == at.len) break;
            if (with.len == 1) try out.appendSlice(b.gpa, shared.items) else {
                var rest = with[m];
                while (rest.len > 0) {
                    const got = b.stash(rest);
                    try out.append(b.gpa, got);
                    rest = rest[got.len..];
                }
            }
            const size = if (sizes.len > 0) sizes[m] else same_size;
            var skip = size;
            while (skip > 0) {
                const n = @min(old[i].len - off, skip);
                skip -= n;
                off += n;
                if (off == old[i].len) {
                    i += 1;
                    off = 0;
                }
            }
            pos = stop + size;
        }
        const next = b.build(out.items);
        b.release(b.root);
        b.root = next;
    }

    fn build(b: *Buffer, list: []const []const u8) Root {
        if (list.len == 0) return null;
        const mid = list.len / 2;
        const n = b.node(list[mid]);
        n.l = b.build(list[0..mid]);
        n.r = b.build(list[mid + 1 ..]);
        update(n);
        return n;
    }

    // ---- reading -----------------------------------------------------------

    pub fn len(b: *const Buffer) usize {
        return if (b.root) |n| n.bytes else 0;
    }

    /// Whether the end of a line is known. In files that are still being
    /// counted it is not, past what has been counted.
    pub fn settled(b: *const Buffer, line: usize) bool {
        return !b.indexing() or line < b.breaks();
    }
    fn breaks(b: *const Buffer) usize {
        return if (b.root) |r| @intCast(r.lines) else 0;
    }
    /// Where the next line starts; null on the last one. Only for settled lines.
    pub fn after(b: *const Buffer, line: usize) ?usize {
        return if (line < b.breaks()) b.lineStart(line + 1) else null;
    }

    /// Lines that can be shown. While counting, the unfinished tail is left out.
    pub fn lineCount(b: *const Buffer) usize {
        const n: usize = if (b.root) |r| @intCast(r.lines) else 0;
        return if (b.indexing()) @max(n, 1) else n + 1;
    }

    /// Offset of the start of a line (from 0), or the end of the text.
    pub fn lineStart(b: *const Buffer, line: usize) usize {
        if (line == 0) return 0;
        var k: u64 = line;
        var base: usize = 0;
        var n = b.root orelse return 0;
        if (k > n.lines) return n.bytes;
        while (true) {
            if (n.l) |l| {
                if (k <= l.lines) {
                    n = l;
                    continue;
                }
                k -= l.lines;
                base += l.bytes;
            }
            if (k <= n.nl) return base + b.afterNewline(n, k);
            k -= n.nl;
            base += n.len;
            n = n.r.?;
        }
    }

    pub fn lineOf(b: *const Buffer, pos: usize) usize {
        var at = pos;
        var line: u64 = 0;
        var cur = b.root;
        while (cur) |n| {
            if (n.l) |l| {
                if (at < l.bytes) {
                    cur = l;
                    continue;
                }
                at -= l.bytes;
                line += l.lines;
            }
            if (at < n.len) return @intCast(line + b.newlines(n.ptr, at));
            line += n.nl;
            at -= n.len;
            cur = n.r;
        }
        return @intCast(line);
    }

    /// The contiguous bytes from `pos` to the end of its piece.
    pub fn chunk(b: *const Buffer, pos: usize) []const u8 {
        var at = pos;
        var cur = b.root;
        while (cur) |n| {
            if (n.l) |l| {
                if (at < l.bytes) {
                    cur = l;
                    continue;
                }
                at -= l.bytes;
            }
            if (at < n.len) return n.ptr[at..n.len];
            at -= n.len;
            cur = n.r;
        }
        return "";
    }

    pub fn read(b: *const Buffer, pos: usize, out: []u8) []u8 {
        var n: usize = 0;
        while (n < out.len) {
            const c = b.chunk(pos + n);
            if (c.len == 0) break;
            const k = @min(c.len, out.len - n);
            @memcpy(out[n..][0..k], c[0..k]);
            n += k;
        }
        return out[0..n];
    }

    pub fn byte(b: *const Buffer, pos: usize) ?u8 {
        const c = b.chunk(pos);
        return if (c.len > 0) c[0] else null;
    }

    /// All pieces in order; they stay valid until `deinit`.
    pub fn pieces(b: *const Buffer, gpa: Allocator) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        errdefer out.deinit(gpa);
        try collect(gpa, b.root, &out);
        return out.toOwnedSlice(gpa);
    }
    fn collect(gpa: Allocator, root: Root, out: *std.ArrayList([]const u8)) !void {
        const n = root orelse return;
        try collect(gpa, n.l, out);
        try out.append(gpa, n.ptr[0..n.len]);
        try collect(gpa, n.r, out);
    }
};

fn expectSame(b: *const Buffer, model: []const u8) !void {
    const eq = std.testing.expectEqual;
    const gpa = std.testing.allocator;
    const got = try gpa.alloc(u8, model.len + 1);
    defer gpa.free(got);
    try std.testing.expectEqualStrings(model, b.read(0, got));
    try eq(countNewlines(model) + 1, b.lineCount());
    var line: usize = 0;
    var start: usize = 0;
    for (0..model.len + 1) |i| {
        try eq(line, b.lineOf(i));
        if (i == model.len or model[i] == '\n') {
            try eq(start, b.lineStart(line));
            start = i + 1;
            line += 1;
        }
    }
}

test "random edits match a plain array, and old roots stay intact" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    const original = "one\ntwo\n\nthree four\nfive";
    var b: Buffer = try .init(gpa, original, 1 << 20);
    defer b.deinit();
    var model: std.ArrayList(u8) = .empty;
    defer model.deinit(gpa);
    try model.appendSlice(gpa, original);

    var kept: std.ArrayList(struct { root: Root, text: []u8 }) = .empty;
    defer {
        for (kept.items) |k| {
            b.release(k.root);
            gpa.free(k.text);
        }
        kept.deinit(gpa);
    }
    for (0..1500) |step| {
        const at = r.uintAtMost(usize, model.items.len);
        if (r.boolean() or model.items.len < 20) {
            var s: [9]u8 = undefined;
            for (&s) |*c| c.* = if (r.uintLessThan(u8, 5) == 0) '\n' else r.intRangeAtMost(u8, 'a', 'z');
            const part = s[0..r.uintAtMost(usize, s.len)];
            b.insert(at, part);
            try model.insertSlice(gpa, at, part);
        } else {
            const hi = @min(at + r.uintAtMost(usize, 12), model.items.len);
            b.delete(at, hi);
            model.replaceRangeAssumeCapacity(at, hi - at, "");
        }
        if (step % 10 == 0) try expectSame(&b, model.items);
        if (step % 100 == 0) try kept.append(gpa, .{ .root = Buffer.retain(b.root), .text = try gpa.dupe(u8, model.items) });
    }
    const now = b.root;
    defer b.root = now;
    for (kept.items) |k| {
        b.root = k.root;
        try expectSame(&b, k.text);
    }
}

test "background counting agrees with a plain count" {
    const gpa = std.testing.allocator;
    const data = try gpa.alloc(u8, 20 << 20);
    defer gpa.free(data);
    for (data, 0..) |*c, i| c.* = if (i % 61 == 0 or i % 1009 == 0) '\n' else 'x';
    var b: Buffer = try .init(gpa, data, 0);
    defer b.deinit();
    b.insert(5 << 20, "a\nb");
    while (b.indexing()) if (b.advance()) b.recount(b.root) else std.Thread.yield() catch {};
    const model = try std.mem.concat(gpa, u8, &.{ data[0 .. 5 << 20], "a\nb", data[5 << 20 ..] });
    defer gpa.free(model);
    try std.testing.expectEqual(countNewlines(model) + 1, b.lineCount());
    for ([_]usize{ 0, 1, 61, 65536, 5 << 20, (5 << 20) + 2, 13 << 20, model.len }) |p| {
        const line = countNewlines(model[0..p]);
        try std.testing.expectEqual(line, b.lineOf(p));
        const start = if (std.mem.findScalarLast(u8, model[0..p], '\n')) |i| i + 1 else 0;
        try std.testing.expectEqual(start, b.lineStart(line));
    }
}

test "find and replace many" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(3, find("xx Foo", "foo", true));
    try std.testing.expectEqual(null, find("xx Foo", "foo", false));
    const long: [116]u8 = @as([70]u8, @splat('.')) ++ "needle".* ++ @as([40]u8, @splat('.'));
    try std.testing.expectEqual(70, find(&long, "NEEDLE", true));
    var b: Buffer = try .init(gpa, "ab ab\nab", 100);
    defer b.deinit();
    b.insert(2, "!");
    try b.replaceMany(&.{ 0, 4, 7 }, 2, "xyz");
    try expectSame(&b, "xyz! xyz\nxyz");
    try b.replaceMany(&.{ 0, 5, 9 }, 3, "");
    try expectSame(&b, "! \n");
}
