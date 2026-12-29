//! Rust.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Rust",
    .files = &.{".rs"},
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .nested = true,
    .char_quote = true,
    .multi = &.{"\""},
    .soft = "union",
    .prefix = "r b br c cr",
    .has = .{ .lifetimes = true },
    .keywords = "as async await break const continue crate dyn else enum extern fn for if impl in let loop match " ++
        "mod move mut pub ref return self Self static struct super trait type union unsafe use where " ++
        "while",
    .types = "bool char str u8 u16 u32 u64 u128 usize i8 i16 i32 i64 i128 isize f32 f64",
    .constants = "true false",
};

test "Rust" {
    try @import("../check.zig").colours("a.rs", &.{
        "impl<'a> Foo<'a> { fn b(c: &'a str) -> char { 'x' } }",
        "let s = r#\"a\" b\"#; let r#type = f().await;",
        "let t = \"one",
        "two\"; vec![1.5e-3, 0xff]",
    }, &.{ "kkkk.oo. ttt.oo. . kk f.v. .oo ttt. .. tttt . sss . .", "kkk v . sssssssss. kkk vvvvvv . f...kkkkk.", "kkk v . ssss", "ssss. ffff.nnnnnn. nnnn." });
}
