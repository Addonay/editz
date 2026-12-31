//! How a language is described.
const std = @import("std");
const css = @import("languages/css.zig").css;
const markdown = @import("languages/markdown.zig").markdown;
const yaml = @import("languages/yaml.zig").yaml;

pub const Lang = struct {
    name: []const u8,
    /// Extensions with the dot, or whole file names.
    files: []const []const u8,
    line: []const []const u8 = &.{},
    open: []const u8 = "",
    close: []const u8 = "",
    nested: bool = false,
    quotes: []const u8 = "\"'",
    /// Delimiters of strings that span lines.
    multi: []const []const u8 = &.{},
    keywords: []const u8 = "",
    types: []const u8 = "",
    constants: []const u8 = "true false null",
    /// 'x' is a character and a lone ' is something else.
    char_quote: bool = false,
    /// `key:` or `key =` at the start of a line.
    keys: bool = false,
    /// `"key":`
    json_keys: bool = false,
    /// Identifier characters beyond letters, digits and _.
    ident: []const u8 = "",
    /// Prefixes that turn a word into a keyword: @import, #include, $var.
    sigils: []const u8 = "",
    indent_after: []const u8 = "{([",
    style: enum { code, markdown, markup, css, yaml } = .code,
    /// What else is in a file with tags.
    mix: enum { html, svelte, vue, astro } = .html,
    /// Words that are only keywords when something follows that suits them.
    soft: []const u8 = "",
    /// Letters that can stand before a string.
    prefix: []const u8 = "",
    /// Things that only some languages have.
    has: packed struct { jsx: bool = false, regex: bool = false, objects: bool = false, lifetimes: bool = false, literals: bool = false, shell: bool = false, c: bool = false, sections: bool = false } = .{},
    pub const plain: Lang = .{ .name = "Plain Text", .files = &.{".txt"}, .quotes = "", .constants = "" };
    /// Files that nothing here is for.
    pub const unknown: Lang = .{ .name = "Unknown", .files = &.{}, .quotes = "", .constants = "" };

    /// Neither has anything to colour.
    pub fn bare(l: *const Lang) bool {
        return l == &plain or l == &unknown;
    }
    /// What the language is called on the screen.
    pub fn title(l: *const Lang) []const u8 {
        return if (l.files.len > 0 and std.mem.eql(u8, l.files[0], ".tsx")) "TSX" else l.name;
    }
};
