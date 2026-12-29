//! Changes, coloured by the first character of each line.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Diff",
    .files = &.{ ".diff", ".patch" },
    .quotes = "",
    .constants = "",
};
