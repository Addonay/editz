//! Java and languages that look like it: Kotlin, C#, Swift, Scala and Dart.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Java",
    .files = &.{ ".java", ".kt", ".kts", ".cs", ".swift", ".scala", ".dart" },
    .line = &.{"//"},
    .open = "/*",
    .close = "*/",
    .sigils = "@",
    .keywords = "abstract as break case catch class const continue data default do else enum extends final " ++
        "finally for fun func guard if implements import in instanceof interface internal is let " ++
        "namespace native new object open override package private protected public return sealed static " ++
        "struct super switch synchronized this throw throws try using val var virtual void volatile when " ++
        "where while",
    .types = "boolean bool byte char double float int long short string",
    .constants = "true false null nil",
};
