//! C.
const Lang = @import("../language.zig").Lang;

/// Words that C++ has too.
pub const c_words = "if else for while do switch case default break continue return goto sizeof typedef struct union " ++
    "enum static const extern inline volatile register restrict auto";

pub const grammar: Lang = .{
    .name = "C",
    .files = &.{ ".c", ".h" },
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .sigils = "#",
    .prefix = "L u U u8",
    .has = .{ .c = true },
    .keywords = c_words,
    .types = "int char float double void long short signed unsigned bool size_t ssize_t uint8_t uint16_t " ++
        "uint32_t uint64_t int8_t int16_t int32_t int64_t uintptr_t FILE",
    .constants = "NULL true false",
};

test "C" {
    try @import("../check.zig").colours("a.c", &.{ "#include <a.h>", "size_t n = 1'000;", "#error don't" }, &.{ "kkkkkkkk sssss", "tttttt v . nnnnn.", "kkkkkkssssss" });
}
