//! Ruby and Elixir.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Ruby",
    .files = &.{ ".rb", "Gemfile", "Rakefile", ".ex", ".exs" },
    .line = &.{"#"},
    .sigils = "@",
    .keywords = "alias and begin break case class def defmodule defp do else elsif end ensure fn for if in " ++
        "module next not or raise redo require rescue retry return self super then unless until when " ++
        "while yield",
    .constants = "true false nil",
};
