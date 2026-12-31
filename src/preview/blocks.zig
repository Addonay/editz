//! What a page is made of, whatever it was written in.
const std = @import("std");
const Allocator = std.mem.Allocator;
const gui = @import("../screen/gui.zig");

pub const Mark = struct { bold: bool = false, italic: bool = false, code: bool = false, strike: bool = false, small: bool = false, marked: bool = false, raised: bool = false, lowered: bool = false };
pub const Span = struct { text: []const u8, mark: Mark = .{}, href: []const u8 = "" };
pub const Align = gui.Align;
pub const TableRow = struct {
    cells: []const []const Span,
    head: bool = false,
    /// Under the names of the columns, like their types.
    sub: bool = false,
    /// How many cells at the start name the row.
    lead: usize = 0,
};

/// What a quote warns of.
pub const Alert = enum {
    none,
    note,
    tip,
    important,
    warning,
    caution,

    pub fn name(x: Alert) []const u8 {
        return switch (x) {
            .none => "",
            .note => "Note",
            .tip => "Tip",
            .important => "Important",
            .warning => "Warning",
            .caution => "Caution",
        };
    }
};

/// What a page is read for.
pub const Look = struct {
    /// Pictures from the network are part of it.
    web: bool = false,
    /// Pages can name other pictures for a dark background.
    dark: bool = false,
};
pub const Block = struct {
    kind: enum { text, heading, code, rule, table, image } = .text,
    level: u8 = 0,
    /// Depth of lists and of quotes.
    indent: u8 = 0,
    quote: u8 = 0,
    marker: []const u8 = "",
    center: bool = false,
    /// Belongs to the block before, without a gap.
    tight: bool = false,
    spans: []const Span = &.{},
    /// Code, or where a picture is.
    text: []const u8 = "",
    lang: []const u8 = "",
    rows: []const TableRow = &.{},
    aligns: []const Align = &.{},
    width: f32 = 0,
    alert: Alert = .none,
    /// How far in its first quote is.
    outer: u8 = 0,
    /// How many of its quotes the block before is in too.
    joined: u8 = 0,
    /// The name of an alert.
    title: bool = false,
    /// A note at the end of the page.
    small: bool = false,
    /// Pictures: right after the one before, and where a click goes.
    beside: bool = false,
    href: []const u8 = "",
    /// The line of the source that it begins on.
    line: usize = 0,
    /// What links in the page call it.
    anchor: []const u8 = "",
};
pub const Blocks = std.ArrayList(Block);
pub const Spans = std.ArrayList(Span);

fn trimmed(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r");
}

pub fn plain(al: Allocator, spans: []const Span) ![]const u8 {
    if (spans.len == 0) return "";
    if (spans.len == 1) return std.mem.trim(u8, spans[0].text, " \n");
    var out: std.ArrayList(u8) = .empty;
    for (spans) |s| try out.appendSlice(al, s.text);
    return std.mem.trim(u8, out.items, " \n");
}
