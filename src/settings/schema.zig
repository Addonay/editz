//! What can be written at each place of settings.json, for suggestions while
//! it is typed and for help on what is there.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("json.zig");
const settings = @import("settings.zig");
const syntax = @import("../syntax/syntax.zig");
const theme = @import("../screen/theme.zig");

/// Names that are only known while the program runs.
pub const Names = struct {
    themes: []const []const u8 = &.{},
    icon_themes: []const []const u8 = &.{},
    fonts: []const []const u8 = &.{},
    commands: []const [2][]const u8 = &.{},
};
const Source = enum { languages, themes, icon_themes, fonts, commands, scopes };

const Choice = struct { []const u8, []const u8 };
/// Everything a value can be; more than one of these may hold.
const Node = struct {
    flag: bool = false,
    number: ?[]const u8 = null,
    /// Any text.
    text: bool = false,
    choices: []const Choice = &.{},
    /// Texts out of a list of names.
    from: ?Source = null,
    /// The names in an object.
    keys: []const Key = &.{},
    /// An object whose names are of this kind, and what each of them holds.
    map: ?struct { Source, *const Node } = null,
    list: ?*const Node = null,
};
const Key = struct { name: []const u8, about: []const u8, node: *const Node };

const flag: Node = .{ .flag = true };
const text: Node = .{ .text = true };
const texts: Node = .{ .list = &text };
const color: Node = .{ .text = true };

const external: Node = .{ .keys = &.{
    .{ .name = "command", .about = "The program. It gets the text on its standard input and writes the formatted text to its output.", .node = &text },
    .{ .name = "arguments", .about = "What the program is started with. `{buffer_path}` stands for the path of the file.", .node = &texts },
} };
const named_server: Node = .{ .keys = &.{.{ .name = "name", .about = "The language server to use, when a file has several, such as `ruff`.", .node = &text }} };
const code_action: Node = .{ .text = true, .choices = &.{
    .{ "source.organizeImports", "Sort imports, and remove those that are not used." },
    .{ "source.fixAll", "Fix everything that can be fixed without asking." },
    .{ "source.fixAll.eslint", "Fix what ESLint finds." },
    .{ "source.addMissingImports.ts", "Import the names that are not known yet." },
    .{ "source.removeUnusedImports", "Remove imports that are not used." },
} };
const format_step: Node = .{
    .choices = &.{
        .{ "auto", "The language server, if it can format." },
        .{ "language_server", "The language server, if it can format." },
        .{ "prettier", "Prettier, from the project's `node_modules` or else from the `PATH`." },
        .{ "none", "Nothing." },
    },
    .keys = &.{
        .{ .name = "external", .about = "A program of your own.", .node = &external },
        .{ .name = "language_server", .about = "A certain language server.", .node = &named_server },
        .{ .name = "code_action", .about = "Something that a language server offers for the whole file.", .node = &code_action },
    },
};
const formatter: Node = .{ .choices = format_step.choices, .keys = format_step.keys, .list = &format_step };
const tab_kind: Node = .{ .choices = &.{ .{ "spaces", "" }, .{ "tabs", "" } } };
const tab_size: Node = .{ .number = "4" };
const language: Node = .{ .keys = &.{
    .{ .name = "formatter", .about = "What formats files in this language: one thing, or a list of them that are done in turn.", .node = &formatter },
    .{ .name = "format_on_save", .about = "Format files in this language before they are saved.", .node = &flag },
    .{ .name = "tab_size", .about = "How wide a level of indentation is, when a file does not show it.", .node = &tab_size },
    .{ .name = "tab_kind", .about = "What new files in this language are indented with.", .node = &tab_kind },
    .{ .name = "trim", .about = "Remove spaces and tabs at the ends of lines on save.", .node = &flag },
    .{ .name = "final_newline", .about = "End files with a line break.", .node = &flag },
} };
const languages: Node = .{ .map = .{ .languages, &language } };
const roles: Node = .{ .keys = &blk: {
    const all = std.enums.values(theme.Role);
    var out: [all.len]Key = undefined;
    for (all, &out) |r, *k| k.* = .{ .name = @tagName(r), .about = theme.roleTitle(r) ++ ", as in `#61afef`.", .node = &color };
    const done = out;
    break :blk done;
} };
const theme_colors: Node = .{ .map = .{ .themes, &roles } };
const keys: Node = .{ .map = .{ .commands, &texts } };
const by_language: Node = .{ .map = .{ .languages, &flag } };
const scope: Node = .{ .from = .scopes };
const scopes: Node = .{ .list = &scope };
const font: Node = .{ .from = .fonts };
const theme_name: Node = .{ .from = .themes };
const icon_theme: Node = .{ .from = .icon_themes };

const root: Node = .{ .keys = &blk: {
    @setEvalBranchQuota(1_000_000);
    const S = @typeInfo(settings.Settings).@"struct";
    var out: [settings.infos.len]Key = undefined;
    for (settings.infos, &out) |i, *k| {
        const node: Node = if (settings.isToggle(i)) flag else if (i.labels.len > 0) tags: {
            const T = for (S.field_names, S.field_types) |n, T| {
                if (std.mem.eql(u8, n, i.field)) break T;
            } else unreachable;
            const own = @typeInfo(T).@"enum".field_names;
            var list: [own.len]Choice = undefined;
            for (own, i.labels, &list) |n, l, *c| c.* = .{ n, l };
            const kept = list;
            break :tags .{ .choices = &kept };
        } else .{ .number = std.fmt.comptimePrint("{d}", .{@as(f64, @floatFromInt(@as(i32, defaultOf(i.field)))) / @as(f64, @floatFromInt(i.scale))}) };
        k.* = .{ .name = i.field, .about = i.title ++ ". " ++ i.about, .node = &node };
    }
    const kept = out;
    var more: []const Key = &.{
        .{ .name = "languages", .about = "Settings for one language, in place of those for all.", .node = &languages },
        .{ .name = "formatter", .about = "What formats files: one thing, or a list of them that are done in turn.", .node = &formatter },
        .{ .name = "keys", .about = "Your own keys for a command, such as `[\"Ctrl+Shift+D\"]`.", .node = &keys },
        .{ .name = "theme_colors", .about = "Colours that you changed in a theme.", .node = &theme_colors },
        .{ .name = "terminal_env", .about = "Environment variables for new terminals, such as `{\"EDITOR\": \"vim\"}`.", .node = &.{} },
        .{ .name = "prediction_languages", .about = "Languages with or without automatic predictions.", .node = &by_language },
        .{ .name = "prediction_disabled_globs", .about = "Files that no predictions are asked for, such as `**/.env*`.", .node = &texts },
        .{ .name = "edit_predictions_disabled_in", .about = "Parts of the code without predictions.", .node = &scopes },
    };
    for (std.enums.values(settings.Text)) |t| more = more ++ &[_]Key{.{ .name = @tagName(t), .about = settings.textTitle(t)[0] ++ ". " ++ settings.textTitle(t)[1], .node = switch (t) {
        .ui_font, .code_font, .terminal_font => &font,
        .icon_theme => &icon_theme,
        .terminal_shell => &text,
        else => &theme_name,
    } }};
    break :blk (kept ++ more[0..more.len].*);
} };
fn defaultOf(comptime name: []const u8) i32 {
    const v = @field(settings.Settings{}, name);
    return if (@TypeOf(v) == i32) v else 0;
}

fn nodeAt(path: []const json.Step) ?*const Node {
    var n: *const Node = &root;
    for (path) |p| n = switch (p) {
        .item => n.list orelse return null,
        .key => |name| for (n.keys) |k| {
            if (std.mem.eql(u8, k.name, name)) break k.node;
        } else (n.map orelse return null)[1],
    };
    return n;
}

fn namesOf(al: Allocator, which: Source, names: Names) ![]const Choice {
    var out: std.ArrayList(Choice) = .empty;
    switch (which) {
        .languages => for (&syntax.langs) |*l| {
            for (out.items) |x| {
                if (std.mem.eql(u8, x[0], l.name)) break;
            } else try out.append(al, .{ l.name, "" });
            for ([_]*const syntax.Lang{ &syntax.Lang.plain, &syntax.Lang.unknown }) |x| try out.append(al, .{ x.name, "" });
        },
        .scopes => for ([_][]const u8{ "comment", "string", "number", "keyword", "type", "variable", "property", "constant" }) |s| try out.append(al, .{ s, "" }),
        .commands => for (names.commands) |c| try out.append(al, .{ c[0], c[1] }),
        inline .themes, .icon_themes, .fonts => |x| for (@field(names, @tagName(x))) |s| try out.append(al, .{ s, "" }),
    }
    return out.items;
}

pub const Offer = struct {
    label: []const u8,
    about: []const u8,
    /// What it is, in a word.
    note: []const u8,
    key: bool,
    /// With `$1` where to go on typing.
    insert: []const u8,
    /// The next thing to write has suggestions as well.
    more: bool,
};
pub const Offers = struct {
    list: []const Offer,
    /// What an offer takes the place of.
    lo: usize,
    hi: usize,
    /// Where typing began, after the quote.
    from: usize,
    /// A comma is missing here.
    comma: ?usize,
    /// Something is being written here, if only its quotes.
    begun: bool,
};

fn quoted(al: Allocator, s: []const u8) ![]const u8 {
    const flat = try std.json.Stringify.valueAlloc(al, s, .{});
    // These mean something in a snippet.
    const a = try std.mem.replaceOwned(u8, al, flat, "\\", "\\\\");
    const b = try std.mem.replaceOwned(u8, al, a, "$", "\\$");
    return std.mem.replaceOwned(u8, al, b, "}", "\\}");
}

fn kindOf(n: *const Node) []const u8 {
    if (n.flag) return "true or false";
    if (n.number != null) return "number";
    if (n.list != null and n.choices.len == 0) return "list";
    if (n.map != null or (n.keys.len > 0 and n.choices.len == 0)) return "object";
    return "";
}
/// How the value of a name begins, and whether suggestions follow in it.
fn start(al: Allocator, n: *const Node, margin: []const u8) !struct { []const u8, bool } {
    if (n.number) |x| return .{ try std.fmt.allocPrint(al, "${{1:{s}}}", .{x}), false };
    // Only texts fit, so the cursor goes between the quotes.
    if (!n.flag and n.keys.len == 0 and n.list == null and (n.choices.len > 0 or n.from != null)) return .{ "\"$1\"", true };
    if (n.flag or n.choices.len > 0 or n.from != null) return .{ "$1", true };
    if (n.keys.len > 0 or n.map != null) return .{ try std.fmt.allocPrint(al, "{{\n{s}    $1\n{s}}}", .{ margin, margin }), true };
    if (n.list) |x| return if (x.text) .{ "[\"$1\"]", false } else .{ "[$1]", true };
    return .{ "\"$1\"", false };
}

/// Everything that fits at `pos`.
pub fn offers(al: Allocator, s: []const u8, pos: usize, names: Names) !?Offers {
    const at = try json.spotAt(al, s, pos) orelse return null;
    const n = nodeAt(at.path) orelse return null;
    var out: std.ArrayList(Offer) = .empty;
    const margin = json.margin(s, at.lo);
    const end = if (at.comma_after) "," else "";
    if (at.key) {
        const Add = struct {
            fn one(l: *std.ArrayList(Offer), a: Allocator, p: json.Spot, room: []const u8, tail: []const u8, name: []const u8, about: []const u8, node: *const Node) !void {
                for (p.used) |u| if (std.mem.eql(u8, u, name)) return;
                const v, const more = try start(a, node, room);
                try l.append(a, .{
                    .label = name,
                    .about = about,
                    .note = kindOf(node),
                    .key = true,
                    .insert = if (p.valued) try quoted(a, name) else try std.fmt.allocPrint(a, "{s}: {s}{s}", .{ try quoted(a, name), v, tail }),
                    .more = more and !p.valued,
                });
            }
        };
        for (n.keys) |k| try Add.one(&out, al, at, margin, end, k.name, k.about, k.node);
        if (n.map) |m| for (try namesOf(al, m[0], names)) |c| try Add.one(&out, al, at, margin, end, c[0], c[1], m[1]);
    } else {
        const Add = struct {
            fn one(l: *std.ArrayList(Offer), a: Allocator, tail: []const u8, label: []const u8, about: []const u8, note: []const u8, insert: []const u8, more: bool) !void {
                try l.append(a, .{ .label = label, .about = about, .note = note, .key = false, .insert = try std.mem.concat(a, u8, &.{ insert, tail }), .more = more });
            }
        };
        if (n.flag) for ([_][]const u8{ "true", "false" }) |x| try Add.one(&out, al, end, x, "", "", x, false);
        for (n.choices) |c| try Add.one(&out, al, end, c[0], c[1], "", try quoted(al, c[0]), false);
        if (n.from) |f| for (try namesOf(al, f, names)) |c| try Add.one(&out, al, end, c[0], c[1], "", try quoted(al, c[0]), false);
        // Choices can also be objects, each with one of these names.
        if (n.keys.len > 0 and n.choices.len > 0) for (n.keys) |k| {
            const v, const more = try start(al, k.node, try std.mem.concat(al, u8, &.{ margin, "    " }));
            try Add.one(&out, al, end, try std.fmt.allocPrint(al, "{{ {s} }}", .{k.name}), k.about, "object", try std.fmt.allocPrint(al, "{{\n{s}    \"{s}\": {s}\n{s}}}", .{ margin, k.name, v, margin }), more);
        };
        if ((n.keys.len > 0 and n.choices.len == 0) or n.map != null) {
            const v, const more = try start(al, n, margin);
            try Add.one(&out, al, end, "{ }", "", "object", v, more);
        }
        if (n.list) |x| try Add.one(&out, al, end, "[ ]", if (n.choices.len > 0) "Several, one after another." else "", "list", if (x.text and x.choices.len == 0) "[\"$1\"]" else "[$1]", x.choices.len > 0 or x.from != null);
    }
    if (out.items.len == 0) return null;
    return .{ .list = out.items, .lo = at.lo, .hi = at.hi, .from = @min(at.lo + @intFromBool(at.quoted), pos), .comma = at.comma_before, .begun = at.hi > at.lo };
}

pub const Help = struct { lo: usize, hi: usize, text: []const u8 };
/// What is known about the name or the value at `pos`.
pub fn help(al: Allocator, s: []const u8, pos: usize) !?Help {
    const at = try json.spotAt(al, s, pos) orelse return null;
    if (at.lo == at.hi) return null;
    const word = std.mem.trim(u8, s[at.lo..at.hi], "\"");
    const n = nodeAt(at.path) orelse return null;
    var out: std.ArrayList(u8) = .empty;
    if (at.key) {
        const k = for (n.keys) |k| {
            if (std.mem.eql(u8, k.name, word)) break k;
        } else return null;
        try out.appendSlice(al, k.about);
        for (k.node.choices) |c| try out.print(al, "\n- `{s}`{s}{s}", .{ c[0], if (c[1].len > 0) ": " else "", c[1] });
    } else for (n.choices) |c| if (std.mem.eql(u8, c[0], word)) try out.appendSlice(al, c[1]);
    if (out.items.len == 0) return null;
    return .{ .lo = at.lo, .hi = at.hi, .text = out.items };
}

fn has(o: Offers, label: []const u8) ?Offer {
    for (o.list) |x| if (std.mem.eql(u8, x.label, label)) return x;
    return null;
}

test "suggestions fit the place, however deep" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const names: Names = .{ .themes = &.{ "Nord", "Rosé $1" }, .commands = &.{.{ "save", "Save" }} };
    const Case = struct { []const u8, []const []const u8, []const []const u8 };
    for ([_]Case{
        // text with the cursor at |, what is offered, what is not
        .{ "{\n    \"|\"\n}", &.{ "languages", "formatter", "tab_size", "theme", "minimap" }, &.{ "command", "Python" } },
        .{ "{\"tab_size\": 2, \"|\"}", &.{"languages"}, &.{"tab_size"} },
        .{ "{\"languages\": {\"|\"}}", &.{ "Python", "Zig", "TypeScript" }, &.{"formatter"} },
        .{ "{\"languages\": {\"Python\": {\"|\"}}}", &.{ "formatter", "format_on_save", "tab_size" }, &.{ "theme", "Python" } },
        .{ "{\"languages\": {\"Python\": {\"formatter\": \"|\"}}}", &.{ "language_server", "none", "{ external }", "[ ]" }, &.{"external"} },
        .{ "{\"languages\": {\"Python\": {\"formatter\": {\"|\"}}}}", &.{ "external", "code_action" }, &.{"auto"} },
        .{ "{\"languages\": {\"Python\": {\"formatter\": {\"external\": {\"|\"}}}}}", &.{ "command", "arguments" }, &.{"external"} },
        .{ "{\"formatter\": [{\"code_action\": \"|\"}]}", &.{"source.organizeImports"}, &.{"auto"} },
        .{ "{\"format_on_save\": |}", &.{ "true", "false" }, &.{} },
        .{ "{\"cursor\": \"|\"}", &.{ "bar", "block" }, &.{"true"} },
        .{ "{\"theme\": \"No|\"}", &.{"Nord"}, &.{} },
        .{ "{\"theme_colors\": {\"Nord\": {\"|\"}}}", &.{ "keyword", "background" }, &.{} },
        .{ "{\"keys\": {\"|\"}}", &.{"save"}, &.{} },
    }) |c| {
        const pos = std.mem.findScalar(u8, c[0], '|').?;
        const o = (try offers(al, try std.mem.concat(al, u8, &.{ c[0][0..pos], c[0][pos + 1 ..] }), pos, names)).?;
        for (c[1]) |x| if (has(o, x) == null) {
            std.debug.print("{s} lacks {s}\n", .{ c[0], x });
            return error.Missing;
        };
        for (c[2]) |x| try t.expectEqual(null, has(o, x));
    }
    try t.expectEqual(null, try offers(al, "{\"tab_size\": }", 13, names));
    try t.expectEqual(null, try offers(al, "{\"own\": {\"\"}}", 10, names));

    const o = (try offers(al, "{\n  \"a\": 1\n  \"\" \"b\": 2}", 14, names)).?;
    try t.expectEqualStrings("\"languages\": {\n      $1\n  },", has(o, "languages").?.insert);
    try t.expectEqualStrings("\"wrap\": \"$1\",", has(o, "wrap").?.insert);
    try t.expectEqualStrings("\"code_weight\": ${1:400},", has(o, "code_weight").?.insert);
    try t.expect(o.comma.? == 10 and o.lo == 13 and o.hi == 15 and o.from == 14);
    // A name that has its value only changes itself.
    try t.expectEqualStrings("\"wrap\"", has((try offers(al, "{\"wr\": 1}", 4, names)).?, "wrap").?.insert);
    try t.expectEqualStrings("\"Rosé \\$1\"", has((try offers(al, "{\"theme\": }", 10, names)).?, "Rosé $1").?.insert);

    // The cursor goes between the quotes of what can only be a text.
    try t.expectEqualStrings("\"theme\": \"$1\"", has((try offers(al, "{\"\"}", 2, names)).?, "theme").?.insert);
    try t.expect((try offers(al, "{\"\"}", 2, names)).?.begun and !(try offers(al, "{\n  \n}", 4, names)).?.begun);

    const h = (try help(al, "{\"languages\": {\"C\": {\"formatter\": 1}}}", 25)).?;
    try t.expect(std.mem.find(u8, h.text, "`prettier`") != null);
}
