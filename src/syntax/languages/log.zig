//! Logs: when, how bad, and what was said.
const std = @import("std");
const Lang = @import("../language.zig").Lang;
const Kind = @import("../state.zig").Kind;

pub const grammar: Lang = .{
    .name = "Log",
    .files = &.{".log"},
    .quotes = "",
    .constants = "",
};

const Word = struct { []const u8, Kind };
const words = [_]Word{
    .{ "fatal", .variable }, .{ "panic", .variable }, .{ "error", .variable }, .{ "err", .variable },
    .{ "warn", .type },      .{ "warning", .type },   .{ "info", .func },      .{ "notice", .func },
    .{ "debug", .keyword },  .{ "trace", .comment },
};

pub fn line(s: []const u8, out: []Kind) void {
    var i: usize = 0;
    // Only the first of these words is the level.
    var level = false;
    while (i < s.len) {
        const c = s[i];
        var j = i + 1;
        if (std.ascii.isDigit(c)) {
            while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or std.mem.findScalar(u8, "-:.+", s[j]) != null)) j += 1;
            const date = std.mem.findAny(u8, s[i..j], "-:") != null;
            @memset(out[i..j], if (date) .comment else .number);
        } else if (std.ascii.isAlphabetic(c)) {
            while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '_')) j += 1;
            if (!level) for (words) |w| if (std.ascii.eqlIgnoreCase(w[0], s[i..j])) {
                @memset(out[i..j], w[1]);
                level = true;
            };
        } else if (c == '"') {
            if (std.mem.findScalarPos(u8, s, j, '"')) |end| {
                j = end + 1;
                @memset(out[i..j], .string);
            }
        } else if (c == '[' and i < 60) {
            if (std.mem.findScalarPos(u8, s, j, ']')) |end| if (!std.ascii.isDigit(s[j]) and for (words) |w| {
                if (std.ascii.eqlIgnoreCase(w[0], s[j..end])) break false;
            } else true) {
                j = end + 1;
                @memset(out[i..j], .keyword);
            };
        }
        i = j;
    }
}

test line {
    const t = std.testing;
    const s = "2026-12-31T03:12:04+03:00 WARN  41 [lsp] zls: \"no\" error";
    var k: [s.len]Kind = @splat(.text);
    line(s, &k);
    const want = [_]struct { []const u8, Kind }{ .{ "2026", .comment }, .{ "WARN", .type }, .{ "41 ", .number }, .{ "[lsp]", .keyword }, .{ "zls", .text }, .{ "\"no\"", .string }, .{ "error", .text } };
    for (want) |w| try t.expectEqual(w[1], k[std.mem.find(u8, s, w[0]).?]);
}
