//! JSON, with comments.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "JSON",
    .files = &.{ ".json", ".jsonc", ".jsonl", ".webmanifest", "bun.lock" },
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .quotes = "\"",
    .json_keys = true,
};
