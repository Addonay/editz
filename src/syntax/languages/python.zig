//! Python.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Python",
    .files = &.{ ".py", ".pyi" },
    .line = &.{"#"},
    .multi = &.{ "\"\"\"", "'''" },
    .sigils = "@",
    .prefix = "r b f u t rb br fr rf tr rt",
    .soft = "match case type",
    .indent_after = "{([:",
    .keywords = "and as assert async await break class continue def del elif else except finally for from global " ++
        "if import in is lambda match case nonlocal type not or pass raise return try while with yield",
    .types = "int float str bool bytes list dict set tuple object type",
    .constants = "True False None self cls",
};

test "Python" {
    try @import("../check.zig").colours("a.py", &.{
        "a = f\"b {c + 1:>4} {{d}}\" + rb'\\'",
        "match (a, b):",
        "match = \"\"\"x",
        "y\"\"\"",
    }, &.{ "v . ssss.v . nooo.seessss . sssss", "kkkkk .v. v..", "vvvvv . ssss", "ssss" });
}
