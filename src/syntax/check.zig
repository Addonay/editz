//! For the tests of languages: whether lines get the colours they should.
const std = @import("std");
const syntax = @import("syntax.zig");

/// One letter for each byte: k keyword, v variable, s string, p property,
/// f function, t type, c comment, n number, o constant, e escape, . anything.
pub fn colours(file: []const u8, lines: []const []const u8, marks: []const []const u8) !void {
    var kinds: [120]syntax.Kind = undefined;
    const lang = syntax.detect(file, "");
    var st: syntax.State = .{};
    for (lines, marks) |l, m| {
        st = syntax.line(lang, st, l, &kinds);
        for (m, 0..) |x, i| {
            const want: syntax.Kind = switch (x) {
                'k' => .keyword,
                'v' => .variable,
                's' => .string,
                'p' => .property,
                'f' => .func,
                't' => .type,
                'c' => .comment,
                'n' => .number,
                'o' => .constant,
                'e' => .escape,
                else => continue,
            };
            std.testing.expectEqual(want, kinds[i]) catch |e| {
                std.debug.print("{s}: {s} at {d}\n", .{ file, l, i });
                return e;
            };
        }
    }
}
