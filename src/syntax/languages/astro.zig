//! Astro: tags with code, and code at the top. How they are read is in `markup.zig`.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Astro",
    .files = &.{".astro"},
    .open = "<!--",
    .close = "-->",
    .style = .markup,
    .mix = .astro,
};

test "Astro" {
    try @import("../check.zig").colours("a.astro", &.{ "---", "const a = 1", "---", "<p>{a}</p>" }, &.{ "...", "kkkkk v . n", "...", ".k..v...k." });
}
