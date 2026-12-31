//! What is known at the start of a line: inside of which string, comment, tag or
//! brackets it is.
const bracket = @import("code.zig").bracket;
const string = @import("code.zig").string;
const word = @import("code.zig").word;
const css = @import("languages/css.zig").css;
const tag = @import("markup.zig").tag;

pub const Kind = enum(u8) { text, comment, string, number, keyword, type, func, constant, property, punct, heading, variable, escape, bracket1, bracket2, bracket3, bracket4, bracket5, bracket6, bracket7, bracket8, bracket9, bracket10, bracket11, bracket12, bracket13 };
/// Levels of brackets with a colour of their own.
pub const levels = 13;

/// Where a line begins. It is kept for each line that was looked at.
pub const State = packed struct(u192) {
    /// `jsx` is inside of a tag and `text` between tags, in JavaScript.
    in: enum(u4) { code, comment, string, fence, tag, jsx, text } = .code,
    /// Comment depth, or what kind of string is open; see `Str`.
    n: u12 = 0,
    /// Open brackets around this point.
    depth: u16 = 0,
    // The next are for languages inside of another.
    /// What this is written in, if not in the language of the file.
    inner: Inner = .none,
    /// What ends that.
    until: enum(u3) { script, style, bracket, rule, quote } = .script,
    /// It began inside a tag.
    tagged: bool = false,
    /// Inside a value in a tag.
    quote: enum(u2) { none, single, double } = .none,
    /// What follows the tag that is open.
    next: Inner = .none,
    /// The attribute before this point runs code; a tag in JavaScript is a
    /// closing one; a value in CSS or a command in a shell goes on.
    live: bool = false,
    /// The word that ends a string, as a number, or the least indentation
    /// that goes on with one in YAML.
    end: u16 = 0,
    /// The language of a fence in Markdown, counted from one, and the fence.
    fence: u6 = 0,
    ticks: u4 = 0,
    tilde: bool = false,
    /// What to go back to after the brackets that are open now.
    frames: u4 = 0,
    stack: u112 = 0,
    _: u4 = 0,

    const Back = enum(u2) { code, string, jsx, text };
    const Frame = packed struct(u8) { to: Back, depth: u6 };

    /// After the brackets that open next, go back to where this is.
    /// Deeper than there is room for, it just goes on as code.
    pub fn push(st: *State, to: Back) void {
        if (st.frames == 14) return;
        const f: Frame = .{ .to = to, .depth = @truncate(st.depth) };
        const at: u7 = @as(u7, st.frames) * 8;
        st.stack = st.stack & ~(@as(u112, 0xff) << at) | @as(u112, @as(u8, @bitCast(f))) << at;
        st.frames += 1;
    }
    /// The brackets since the last `push` have closed.
    pub fn pop(st: *State) ?Back {
        if (st.frames == 0) return null;
        const at: u7 = @as(u7, st.frames - 1) * 8;
        const f: Frame = @bitCast(@as(u8, @truncate(st.stack >> at)));
        if (f.depth != @as(u6, @truncate(st.depth))) return null;
        st.frames -= 1;
        st.stack &= ~(@as(u112, 0xff) << at);
        return f.to;
    }
};
pub const Inner = enum(u3) { none, js, ts, tsx, css };
/// Strings that can go over several lines, in `State.n`.
pub const Str = packed struct(u12) {
    /// Which of `Lang.multi`, or how many # follow the end in Rust.
    n: u6 = 0,
    kind: enum(u2) { plain, hashes, word } = .plain,
    /// Backslashes are nothing special.
    raw: bool = false,
    /// There can be code inside.
    holes: bool = false,
    _: u2 = 0,
};
