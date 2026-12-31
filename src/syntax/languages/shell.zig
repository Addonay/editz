//! Shell scripts.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Shell",
    .files = &.{ ".sh", ".bash", ".zsh", ".fish", ".bashrc", ".zshrc", ".profile", "PKGBUILD" },
    .line = &.{"#"},
    .sigils = "$",
    .quotes = "",
    .multi = &.{ "\"", "'" },
    .has = .{ .shell = true },
    .ident = "-",
    .constants = "",
    .keywords = "if then else elif fi for in do done while until case esac function return local export readonly " ++
        "declare unset end begin switch and or not exit break continue",
};

test "Shell" {
    try @import("../check.zig").colours("a.sh", &.{
        "A=1 ls -l \"$B $(c d)\" # e's",
        "if f; then g <<'H'",
        "it's $x",
        "H",
        "fi",
    }, &.{ "v.n ff .  svvs..f  .s ccccc", "kk f. kkkk f sssss", "sssssss", "s", "kk" });
}
