//! Languages as tables, worked out before the program runs: what each byte can
//! begin, and which words are known.
const std = @import("std");

const Lang = @import("language.zig").Lang;
const Kind = @import("state.zig").Kind;
const syntax = @import("syntax.zig");

const Entry = struct { word: []const u8, kind: Kind, soft: bool = false };
const Class = packed struct(u8) {
    space: bool = false,
    /// Begins a word, and goes on with one.
    start: bool = false,
    more: bool = false,
    digit: bool = false,
    open: bool = false,
    close: bool = false,
    quote: bool = false,
    /// Something to look at more closely.
    special: bool = false,
};
/// What is worked out about a language before the program runs.
pub const Table = struct {
    class: [256]Class,
    words: []const Entry,
    slots: [512]u8,

    pub fn find(t: *const Table, w: []const u8) ?Entry {
        if (w.len > 24) return null;
        var i = hash(w);
        while (t.slots[i] != 0) : (i = (i + 1) % 512) {
            const e = t.words[t.slots[i] - 1];
            if (std.mem.eql(u8, e.word, w)) return e;
        }
        return null;
    }
};
fn hash(w: []const u8) usize {
    return (w.len * 37 + @as(usize, w[0]) * 11 + @as(usize, w[w.len - 1]) * 131 + @as(usize, w[w.len / 2]) * 29) % 512;
}
/// A few bytes as a number that is never zero.
pub fn mark16(w: []const u8) u16 {
    return @as(u16, @truncate(std.hash.Fnv1a_32.hash(w))) | 1;
}

fn tableFor(comptime l: Lang) Table {
    @setEvalBranchQuota(400_000);
    var t: Table = .{ .class = @splat(.{}), .words = &.{}, .slots = @splat(0) };
    for (&t.class, 0..) |*c, i| {
        const b: u8 = i;
        c.space = b == ' ' or b == '\t';
        c.start = std.ascii.isAlphabetic(b) or b == '_' or b >= 0x80;
        c.digit = std.ascii.isDigit(b);
        c.more = c.start or c.digit;
        c.open = b == '(' or b == '[' or b == '{';
        c.close = b == ')' or b == ']' or b == '}';
    }
    for (l.ident) |b| t.class[b].more = true;
    if (std.mem.findScalar(u8, l.ident, '$') != null) t.class['$'].start = true;
    for (l.quotes) |b| t.class[b].quote = true;
    if (l.open.len > 0) t.class[l.open[0]].special = true;
    for (l.line) |x| t.class[x[0]].special = true;
    for (l.multi) |x| t.class[x[0]].special = true;
    for (l.sigils) |b| t.class[b].special = true;
    if (l.char_quote or l.has.shell) t.class['\\'].special = true;
    if (l.has.regex) t.class['/'].special = true;
    if (l.has.jsx or l.has.shell) t.class['<'].special = true;
    if (l.has.sections) t.class['['].special = true;
    var words: []const Entry = &.{};
    for (.{ l.keywords, l.constants, l.types }, .{ Kind.keyword, Kind.constant, Kind.type }) |all, kind| {
        var it = std.mem.tokenizeScalar(u8, all, ' ');
        while (it.next()) |w| {
            var soft = false;
            var is = std.mem.tokenizeScalar(u8, l.soft, ' ');
            while (is.next()) |x| if (std.mem.eql(u8, x, w)) {
                soft = kind == .keyword;
            };
            var at = hash(w);
            const twice = while (t.slots[at] != 0) : (at = (at + 1) % 512) {
                if (std.mem.eql(u8, words[t.slots[at] - 1].word, w)) break true;
            } else false;
            if (twice) continue;
            words = words ++ .{Entry{ .word = w, .kind = kind, .soft = soft }};
            t.slots[at] = words.len;
        }
    }
    t.words = words;
    return t;
}
const plain_table = tableFor(Lang.plain);
const tables = blk: {
    var t: [syntax.langs.len]Table = undefined;
    for (&t, syntax.langs) |*x, l| x.* = tableFor(l);
    break :blk t;
};
pub fn tableOf(lang: *const Lang) *const Table {
    const at = (@intFromPtr(lang) -% @intFromPtr(&syntax.langs)) / @sizeOf(Lang);
    return if (at < syntax.langs.len) &tables[at] else &plain_table;
}
