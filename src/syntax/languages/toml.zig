//! TOML and other settings with sections.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "TOML",
    .files = &.{ ".toml", ".ini", ".cfg", ".conf", ".desktop", ".service", ".env", ".properties", "Cargo.lock" },
    .line = &.{ "#", ";" },
    .multi = &.{ "\"\"\"", "'''" },
    .ident = "-.",
    .has = .{ .sections = true },
    .keys = true,
};

test "TOML" {
    try @import("../check.zig").colours("a.toml", &.{ "[a.b] # c", "d = 1" }, &.{ ".t.t. ccc", "p . n" });
}
