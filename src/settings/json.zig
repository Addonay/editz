//! Settings files as people write them, with comments, commas too many and
//! half-typed ends. Finds out where in one a place is, and changes values
//! without touching the rest.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const Token = struct {
    lo: usize,
    hi: usize,
    kind: enum { string, word, open, close, colon, comma },
    /// A string that ends.
    shut: bool = false,

    /// What a string says; escapes stay as they are.
    pub fn text(t: Token, src: []const u8) []const u8 {
        if (t.kind != .string) return src[t.lo..t.hi];
        return src[t.lo + 1 .. if (t.shut) t.hi - 1 else t.hi];
    }
};

pub fn tokens(al: Allocator, s: []const u8) ![]const Token {
    var out: std.ArrayList(Token) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const lo = i;
        switch (s[i]) {
            ' ', '\t', '\r', '\n' => i += 1,
            '"' => {
                i += 1;
                // One that is not closed ends with its line.
                while (i < s.len and s[i] != '"' and s[i] != '\n') i = @min(i + @as(usize, if (s[i] == '\\') 2 else 1), s.len);
                const shut = i < s.len and s[i] == '"';
                if (shut) i += 1;
                try out.append(al, .{ .lo = lo, .hi = i, .kind = .string, .shut = shut });
            },
            '{', '[', '}', ']', ':', ',' => |c| {
                i += 1;
                try out.append(al, .{ .lo = lo, .hi = i, .kind = switch (c) {
                    '{', '[' => .open,
                    '}', ']' => .close,
                    ':' => .colon,
                    else => .comma,
                } });
            },
            '/' => if (comment(s, i)) |end| {
                i = end;
            } else {
                i += 1;
            },
            else => {
                while (i < s.len and std.mem.findScalar(u8, " \t\r\n\"{}[]:,/", s[i]) == null) i += 1;
                try out.append(al, .{ .lo = lo, .hi = i, .kind = .word });
            },
        }
    }
    return out.items;
}
/// Where a comment that starts here ends.
fn comment(s: []const u8, i: usize) ?usize {
    if (i + 1 >= s.len) return null;
    if (s[i + 1] == '/') return std.mem.findScalarPos(u8, s, i, '\n') orelse s.len;
    if (s[i + 1] == '*') return if (std.mem.findPos(u8, s, i + 2, "*/")) |e| e + 2 else s.len;
    return null;
}
fn inComment(s: []const u8, pos: usize) bool {
    var i: usize = 0;
    while (i < pos) switch (s[i]) {
        '"' => {
            i += 1;
            while (i < s.len and s[i] != '"' and s[i] != '\n') i += if (s[i] == '\\') 2 else 1;
            i += 1;
        },
        '/' => if (comment(s, i)) |end| {
            if (pos <= end and (pos < end or s[i + 1] == '/')) return true;
            i = end;
        } else {
            i += 1;
        },
        else => i += 1,
    };
    return false;
}

/// One step into a file: a name in an object, or a place in a list.
pub const Step = union(enum) { key: []const u8, item };

pub const Spot = struct {
    path: []const Step,
    /// A name is wanted here, not a value.
    key: bool,
    /// What is there already, with its quotes; empty when nothing is.
    lo: usize,
    hi: usize,
    quoted: bool,
    /// A colon follows, so a name has its value.
    valued: bool,
    /// Something follows that a comma has to keep apart.
    comma_after: bool,
    /// What comes before ends here and has no comma.
    comma_before: ?usize,
    /// The names in the same object, but not the one here.
    used: []const []const u8,
};

const Frame = struct { list: bool, id: usize, state: enum { start, key, colon, value, after } = .start, name: []const u8 = "" };

/// What is wanted at `pos`; null in comments, between a name and its colon,
/// and outside of everything.
pub fn spotAt(al: Allocator, s: []const u8, pos: usize) !?Spot {
    if (inComment(s, pos)) return null;
    const list = try tokens(al, s);
    var stack: std.ArrayList(Frame) = .empty;
    var i: usize = 0;
    while (i < list.len) : (i += 1) {
        const t = list[i];
        const touches = switch (t.kind) {
            .string => t.lo < pos and (pos < t.hi or !t.shut and pos == t.hi),
            .word => t.lo <= pos and pos <= t.hi,
            else => false,
        };
        if (touches or t.lo >= pos) break;
        try step(al, &stack, list, i, s);
    }
    if (stack.items.len == 0) return null;
    const f = stack.items[stack.items.len - 1];
    const here: ?Token = if (i < list.len) switch (list[i].kind) {
        .string => if (list[i].lo < pos) list[i] else null,
        .word => if (list[i].lo <= pos) list[i] else null,
        else => null,
    } else null;
    const at_key = !f.list and f.state != .colon and f.state != .value;
    if (!f.list and f.state == .colon) return null;
    var path: std.ArrayList(Step) = .empty;
    for (stack.items[0 .. stack.items.len - 1]) |x| try path.append(al, if (x.list) .item else .{ .key = x.name });
    if (f.list) try path.append(al, .item) else if (!at_key) try path.append(al, .{ .key = f.name });
    const next = if (here != null) i + 1 else i;
    var used: std.ArrayList([]const u8) = .empty;
    // Once through all of it, for the names on both sides.
    if (at_key) {
        var again: std.ArrayList(Frame) = .empty;
        for (list, 0..) |t, k| {
            if (k == i and here != null) {
                // An unfinished name would confuse what comes after it.
                if (again.items.len > 0) again.items[again.items.len - 1].state = if (next < list.len and list[next].kind == .colon) .colon else .after;
                continue;
            }
            const depth = again.items.len;
            const mine = depth > 0 and again.items[depth - 1].id == f.id and again.items[depth - 1].state != .value and again.items[depth - 1].state != .colon;
            if (mine and t.kind == .string) try used.append(al, t.text(s));
            try step(al, &again, list, k, s);
        }
    }
    const follows = if (next < list.len) list[next].kind else .close;
    return .{
        .path = path.items,
        .key = at_key,
        .lo = if (here) |t| t.lo else pos,
        .hi = if (here) |t| t.hi else pos,
        .quoted = here != null and here.?.kind == .string,
        .valued = follows == .colon,
        .comma_after = follows != .close and follows != .comma and follows != .colon,
        .comma_before = if (f.state == .after and i > 0) list[i - 1].hi else null,
        .used = used.items,
    };
}
fn step(al: Allocator, stack: *std.ArrayList(Frame), list: []const Token, i: usize, s: []const u8) !void {
    const t = list[i];
    const top: ?*Frame = if (stack.items.len > 0) &stack.items[stack.items.len - 1] else null;
    switch (t.kind) {
        .open => {
            if (top) |f| f.state = .after;
            try stack.append(al, .{ .list = s[t.lo] == '[', .id = i });
        },
        .close => _ = stack.pop(),
        .comma => if (top) |f| {
            f.state = .key;
        },
        .colon => if (top) |f| {
            f.state = .value;
        },
        .string, .word => if (top) |f| {
            if (!f.list and f.state != .value) {
                f.name = t.text(s);
                f.state = .colon;
            } else f.state = .after;
        },
    }
}

/// A name at the top level and where its value is.
pub const Member = struct { name: []const u8, key: usize, lo: usize, hi: usize, comma: ?usize };

/// What the outermost object holds, and where that opens and closes.
pub fn members(al: Allocator, s: []const u8) !struct { []const Member, usize, usize } {
    const list = try tokens(al, s);
    var out: std.ArrayList(Member) = .empty;
    if (list.len == 0 or s[list[0].lo] != '{') return error.SyntaxError;
    var i: usize = 1;
    while (i < list.len and list[i].kind != .close) {
        if (list[i].kind == .comma) {
            i += 1;
            continue;
        }
        if (list[i].kind != .string or i + 2 >= list.len or list[i + 1].kind != .colon) return error.SyntaxError;
        const key = list[i];
        i += 2;
        const lo = list[i].lo;
        var depth: usize = 0;
        while (i < list.len) : (i += 1) {
            if (list[i].kind == .open) depth += 1;
            if (list[i].kind == .close) depth = std.math.sub(usize, depth, 1) catch return error.SyntaxError;
            if (depth == 0) break;
        } else return error.SyntaxError;
        const hi = list[i].hi;
        i += 1;
        try out.append(al, .{ .name = key.text(s), .key = key.lo, .lo = lo, .hi = hi, .comma = if (i < list.len and list[i].kind == .comma) list[i].lo else null });
    }
    if (i >= list.len) return error.SyntaxError;
    return .{ out.items, list[0].lo, list[i].lo };
}

/// `s` with another value under `name`, or without it when that is null.
pub fn set(al: Allocator, s: []const u8, name: []const u8, value: ?[]const u8) ![]const u8 {
    const list, const open, const close = try members(al, s);
    const at = for (list, 0..) |m, i| {
        if (std.mem.eql(u8, m.name, name)) break i;
    } else {
        const v = value orelse return s;
        if (list.len == 0) return std.fmt.allocPrint(al, "{s}\n    \"{s}\": {s}\n{s}", .{ s[0 .. open + 1], name, v, std.mem.trimStart(u8, s[open + 1 ..], " \t\r\n") });
        const last = list[list.len - 1];
        const end = if (last.comma) |c| c + 1 else last.hi;
        // A comment behind the last value stays with it.
        const eol = std.mem.findScalarPos(u8, s, end, '\n') orelse end;
        const line = if (eol < close) eol else end;
        return std.fmt.allocPrint(al, "{s}{s}{s}\n{s}\"{s}\": {s}{s}{s}", .{ s[0..end], if (last.comma == null) "," else "", s[end..line], margin(s, last.key), name, v, if (line == eol) "" else "\n", s[line..] });
    };
    const m = list[at];
    if (value) |v| return std.mem.concat(al, u8, &.{ s[0..m.lo], v, s[m.hi..] });
    var lo = m.key;
    while (lo > 0 and (s[lo - 1] == ' ' or s[lo - 1] == '\t')) lo -= 1;
    var hi = if (m.comma) |c| c + 1 else m.hi;
    var end = hi;
    while (end < s.len and (s[end] == ' ' or s[end] == '\t' or s[end] == '\r')) end += 1;
    // The whole line, if it was alone on it.
    if (end < s.len and s[end] == '\n' and (lo == 0 or s[lo - 1] == '\n')) hi = end + 1 else lo = m.key;
    const before = if (m.comma == null and at > 0) list[at - 1].comma else null;
    if (before) |c| return std.mem.concat(al, u8, &.{ s[0..c], s[c + 1 .. lo], s[hi..] });
    return std.mem.concat(al, u8, &.{ s[0..lo], s[hi..] });
}
/// The spaces before what is at `pos`.
pub fn margin(s: []const u8, pos: usize) []const u8 {
    const start = if (std.mem.findScalarLast(u8, s[0..pos], '\n')) |i| i + 1 else 0;
    const line = s[start..pos];
    return line[0 .. std.mem.findNone(u8, line, " \t") orelse line.len];
}

/// Bring `s` from the values in `was` to those in `now`. Only what differs
/// between these two is touched.
pub fn update(al: Allocator, s: []const u8, was: Value, now: Value) ![]const u8 {
    var out = s;
    var gone = was.object.iterator();
    while (gone.next()) |e| if (now.object.get(e.key_ptr.*) == null) {
        out = try set(al, out, e.key_ptr.*, null);
    };
    var it = now.object.iterator();
    while (it.next()) |e| {
        if (was.object.get(e.key_ptr.*)) |old| if (same(old, e.value_ptr.*)) continue;
        const flat = try std.json.Stringify.valueAlloc(al, e.value_ptr.*, .{ .whitespace = .indent_4 });
        out = try set(al, out, e.key_ptr.*, try std.mem.replaceOwned(u8, al, flat, "\n", "\n    "));
    }
    return out;
}
fn same(a: Value, b: Value) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    switch (a) {
        .object => |x| {
            if (x.count() != b.object.count()) return false;
            var it = x.iterator();
            while (it.next()) |e| if (!same(e.value_ptr.*, b.object.get(e.key_ptr.*) orelse return false)) return false;
            return true;
        },
        .array => |x| {
            if (x.items.len != b.array.items.len) return false;
            for (x.items, b.array.items) |p, q| if (!same(p, q)) return false;
            return true;
        },
        .string => |x| return std.mem.eql(u8, x, b.string),
        .number_string => |x| return std.mem.eql(u8, x, b.number_string),
        .integer => |x| return x == b.integer,
        .float => |x| return x == b.float,
        .bool => |x| return x == b.bool,
        .null => return true,
    }
}

fn testSpot(al: Allocator, with_bar: []const u8) !?Spot {
    const at = std.mem.findScalar(u8, with_bar, '|').?;
    return spotAt(al, try std.mem.concat(al, u8, &.{ with_bar[0..at], with_bar[at + 1 ..] }), at);
}

test "where a place in a settings file is" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const Case = struct { []const u8, ?[]const u8, bool };
    for ([_]Case{
        .{ "{|}", "", true },
        .{ "{\"|\"}", "", true },
        .{ "{\"a\": |}", "a", false },
        .{ "{\"a\": \"|\", \"b\": 1}", "a", false },
        .{ "{\"a\": tr|}", "a", false },
        .{ "{\"a\": 1, |}", "", true },
        .{ "{\"a\" |: 1}", null, true },
        .{ "{// x|\n}", null, true },
        .{ "{/* { */ \"a\": {\"b c\": {\"|", "a.b c", true },
        .{ "{\"a\": [\"x\", {\"b\": \"|\"}]}", "a.*.b", false },
        .{ "{\"a\": [|]}", "a.*", false },
        .{ "{\"a\": {}}|", null, true },
    }) |c| {
        const got = try testSpot(al, c[0]);
        try t.expectEqual(c[1] == null, got == null);
        if (got) |g| {
            var path: std.ArrayList(u8) = .empty;
            for (g.path, 0..) |p, i| try path.print(al, "{s}{s}", .{ if (i > 0) "." else "", if (p == .item) "*" else p.key });
            try t.expectEqualStrings(c[1].?, path.items);
            try t.expectEqual(c[2], g.key);
        }
    }
    const g = (try testSpot(al, "{\"a\": 1\n \"|\" \"b\": {\"c\": 2}, \"d\": 3}")).?;
    try t.expect(g.comma_before.? == 7 and g.comma_after and g.quoted and !g.valued);
    try t.expectEqual(3, g.used.len);
    try t.expect((try testSpot(al, "{\"|a\": 1}")).?.valued);
}

test "a changed value leaves the rest of the file alone" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const src =
        \\{
        \\    // The look
        \\    "theme": "Nord", // cold
        \\    "own": {"x": [1, 2]},
        \\    "tab_size": 2
        \\}
        \\
    ;
    try t.expectEqualStrings(
        \\{
        \\    // The look
        \\    "theme": "Nord", // cold
        \\    "own": {"x": [1, 2]}
        \\}
        \\
    , try set(al, src, "tab_size", null));
    try t.expectEqualStrings(
        \\{
        \\    // The look
        \\    "theme": "One", // cold
        \\    "own": {"x": [1, 2]},
        \\    "tab_size": 2,
        \\    "blink": false
        \\}
        \\
    , try set(al, try set(al, src, "blink", "false"), "theme", "\"One\""));
    try t.expectEqualStrings("{\n    \"a\": 1\n}", try set(al, "{}", "a", "1"));
    try t.expectEqualStrings("{\"b\": 2 }", try set(al, "{\"b\": 2, \"a\": 1}", "a", null));
    const was = try std.json.parseFromSliceLeaky(Value, al, "{\"tab_size\":2,\"theme\":\"Nord\"}", .{});
    const now = try std.json.parseFromSliceLeaky(Value, al, "{\"theme\":\"Nord\",\"wrap\":\"always\"}", .{});
    const out = try update(al, src, was, now);
    try t.expect(std.mem.find(u8, out, "tab_size") == null and std.mem.find(u8, out, "\"wrap\": \"always\"") != null and std.mem.find(u8, out, "// cold") != null);
}
