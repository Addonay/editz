//! Go.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Go",
    .files = &.{".go"},
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .multi = &.{"`"},
    .keywords = "break case chan const continue default defer else fallthrough for func go goto if import " ++
        "interface map package range return select struct switch type var",
    .types = "bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string " ++
        "uint uint8 uint16 uint32 uint64 uintptr any",
    .constants = "true false nil iota",
};
