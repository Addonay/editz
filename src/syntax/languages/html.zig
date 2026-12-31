//! HTML, XML and SVG. How tags are read is in `markup.zig`.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "HTML",
    .files = &.{ ".html", ".htm", ".xml", ".svg" },
    .open = "<!--",
    .close = "-->",
    .style = .markup,
};
