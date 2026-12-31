//! Lua.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Lua",
    .files = &.{".lua"},
    .line = &.{"--"},
    .keywords = "and break do else elseif end for function goto if in local not or repeat return then until while",
    .constants = "true false nil self",
};
