//! Zig.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Zig",
    .files = &.{ ".zig", ".zon" },
    .line = &.{"//"},
    .char_quote = true,
    .sigils = "@",
    .has = .{ .literals = true },
    .keywords = "addrspace align allowzero and asm break callconv catch comptime const continue defer else enum " ++
        "errdefer error export extern fn for if inline linksection noalias noinline nosuspend opaque or " ++
        "orelse packed pub resume return struct suspend switch test threadlocal try union var volatile " ++
        "while",
    .types = "anyframe anytype bool void noreturn type anyerror anyopaque usize isize f16 f32 f64 f80 f128 " ++
        "comptime_int comptime_float c_int c_uint c_long c_ulong c_char",
    .constants = "true false null undefined unreachable",
};

test "Zig" {
    try @import("../check.zig").colours("a.zig", &.{"const a = @import(b); .{ .c = .d, .e == x.f }"}, &.{"kkkkk.v...kkkkkkk.v.......p....o...o....v.p.."});
}
