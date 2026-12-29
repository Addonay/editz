//! Svelte: tags with `{code}` and `{#blocks}`. How they are read is in `markup.zig`.
const Lang = @import("../language.zig").Lang;

pub const grammar: Lang = .{
    .name = "Svelte",
    .files = &.{".svelte"},
    .open = "<!--",
    .close = "-->",
    .style = .markup,
    .mix = .svelte,
};

test "Svelte" {
    try @import("../check.zig").colours("a.svelte", &.{
        "<script lang=\"ts\">",
        "  let n: number = $state(1); /* x",
        "  y */ const s = `a",
        "  b`;</script>",
        "{#if n > 1}<b class=\"x {n} y\" on:click={() => go(1)}>hi {n}</b>{:else}no{/if}",
        "<style>",
        ".a { color: red }",
        "</style><p>let</p>",
    }, &.{ ".kkkkkk pppp.ssss.", "  kkk v. tttttt . ffffff.n.. cccc", "cccccc kkkkk v . ss", "ssss...kkkkkk.", ".kkk v . n..k ppppp.sss.v.sss pppppppp.... .. ff.n...   .v...k..kkkkk.  .kkk.", ".kkkkk.", "ff . ppppp.     .", "..kkkkk..k.   ..k." });
}
