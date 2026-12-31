//! JavaScript, with tags in it.
const Lang = @import("../language.zig").Lang;

/// Words that TypeScript has too.
pub const js_words = "if else for while do switch case default break continue return function const let var class " ++
    "extends new delete typeof instanceof in of import export from as async await yield try catch " ++
    "finally throw static get set super this void with debugger interface type enum implements " ++
    "declare namespace abstract readonly public private protected keyof infer is satisfies override " ++
    "accessor";

pub const grammar: Lang = .{
    .name = "JavaScript",
    .files = &.{ ".js", ".jsx", ".mjs", ".cjs" },
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .multi = &.{"`"},
    .ident = "$",
    .has = .{ .regex = true, .objects = true, .jsx = true },
    .soft = "type get set of from as is infer declare namespace abstract readonly public private protected " ++
        "satisfies async static enum interface implements debugger override accessor",
    .keywords = js_words,
    .constants = "true false null undefined NaN Infinity",
};
