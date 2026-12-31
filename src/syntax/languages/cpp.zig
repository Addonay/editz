//! C++, and shaders, which look much like it.
const Lang = @import("../language.zig").Lang;
const c_words = @import("c.zig").c_words;

pub const grammar: Lang = .{
    .name = "C++",
    .files = &.{ ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".cu", ".glsl", ".wgsl", ".hlsl" },
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .sigils = "#",
    .soft = "final override import module export fn let var",
    .prefix = "L u U u8 R LR uR UR u8R",
    .has = .{ .c = true },
    .keywords = c_words ++ " class public private protected virtual override final namespace using template typename new " ++
        "delete this try catch throw operator friend constexpr noexcept concept requires import module " ++
        "export co_await co_return co_yield fn let var",
    .types = "int char float double void long short signed unsigned bool size_t string vector uint8_t " ++
        "uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t vec2 vec3 vec4 mat4",
    .constants = "nullptr NULL true false",
};
