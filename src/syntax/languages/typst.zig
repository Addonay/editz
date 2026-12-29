//! Typst.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Typst",
    .files = &.{".typ"},
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .quotes = "\"",
    .sigils = "#",
    .ident = "-",
    .keywords = "let set show import include if else for while return",
    .constants = "true false none auto",
};
