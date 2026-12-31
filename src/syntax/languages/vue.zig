//! Vue: tags with `{{ code }}` and code in attributes. How they are read is in `markup.zig`.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Vue",
    .files = &.{".vue"},
    .open = "<!--",
    .close = "-->",
    .style = .markup,
    .mix = .vue,
};

test "Vue" {
    try @import("../check.zig").colours("a.vue", &.{"<A :x=\"n + 1\" y=\"n\" @click=\"go(1)\">{{ n }}</A>"}, &.{".t pp.sv . ns p.sss pppppp.sff.n.s... v ....t."});
}
