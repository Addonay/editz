//! TypeScript, and with tags in it.
const Lang = @import("../language.zig").Lang;
const js_words = @import("javascript.zig").js_words;

pub const grammar: Lang = .{
    .name = "TypeScript",
    .files = &.{ ".ts", ".mts", ".cts" },
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .multi = &.{"`"},
    .ident = "$",
    .has = .{ .regex = true, .objects = true },
    .soft = "type get set of from as is infer declare namespace abstract readonly public private protected " ++
        "satisfies async static enum interface implements debugger override accessor",
    .keywords = js_words,
    .types = "string number boolean any unknown never object symbol bigint",
    .constants = "true false null undefined NaN Infinity",
};

pub const tsx: Lang = .{
    .name = "TypeScript",
    .files = &.{".tsx"},
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .multi = &.{"`"},
    .ident = "$",
    .has = .{ .regex = true, .objects = true, .jsx = true },
    .soft = "type get set of from as is infer declare namespace abstract readonly public private protected " ++
        "satisfies async static enum interface implements debugger override accessor",
    .keywords = js_words,
    .types = "string number boolean any unknown never object symbol bigint",
    .constants = "true false null undefined NaN Infinity",
};

test "TypeScript" {
    try @import("../check.zig").colours("a.ts", &.{
        "const a = b / c / d, e = /[/\"]+/g.test(f);",
        "x = `a ${{ b: `n ${1}` }} c",
        "d`; type T = { type: number }; type.of = from;",
    }, &.{ "kkkkk v . v . v . v. v . eeeeeeee.ffff.v..", "v . sss... p. sss..n.s ..ss", "ss. kkkk t . . pppp. tttttt .. vvvv.pp . vvvv." });
}

test "TypeScript with tags" {
    try @import("../check.zig").colours("a.tsx", &.{
        "return <A.B c=\"d\" e={f < 1} g>",
        "  it's {h ? <i /> : `j`} for if",
        "</A.B>;",
        "const k = <T,>(x: T) => a < b;",
    }, &.{ "kkkkkk .ttt p.sss p..v . n. p.", "       .v . .k .. . sss.       ", "..ttt..", "kkkkk v . .t...v. t. .. v . v." });
}
