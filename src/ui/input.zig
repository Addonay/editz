//! A line of text being typed, as in the find bar or a picker.
const std = @import("std");
const Allocator = std.mem.Allocator;
const term = @import("../screen/term.zig");
const key = term.key;

const press = @import("keys.zig").press;

pub const Input = struct {
    buf: std.ArrayList(u8) = .empty,
    cur: usize = 0,
    /// Everything is selected; typing replaces it.
    all: bool = false,

    pub fn set(in: *Input, gpa: Allocator, s: []const u8) !void {
        in.buf.clearRetainingCapacity();
        for (s) |c| if (c >= ' ') try in.buf.append(gpa, c);
        in.cur = in.buf.items.len;
        in.all = in.cur > 0;
    }
    pub fn insert(in: *Input, gpa: Allocator, s: []const u8) !void {
        if (in.all) {
            in.buf.clearRetainingCapacity();
            in.cur = 0;
            in.all = false;
        }
        for (s) |c| if (c >= ' ' and in.buf.items.len < 4096) {
            try in.buf.insert(gpa, in.cur, c);
            in.cur += 1;
        };
    }
    fn back(in: *const Input, word: bool) usize {
        var i = in.cur;
        const s = in.buf.items;
        if (word) {
            while (i > 0 and !std.ascii.isAlphanumeric(s[i - 1])) i -= 1;
            while (i > 0 and std.ascii.isAlphanumeric(s[i - 1])) i -= 1;
            return i;
        }
        if (i > 0) i -= 1;
        while (i > 0 and s[i] & 0xc0 == 0x80) i -= 1;
        return i;
    }
    /// True when the text changed.
    pub fn press(in: *Input, code: u21, mods: term.Mods) bool {
        const s = in.buf.items;
        switch (code) {
            key.left => in.cur = in.back(mods.ctrl),
            key.right => if (in.cur < s.len) {
                in.cur += @min(term.decodeChar(s[in.cur..]).len, s.len - in.cur);
            },
            key.home => in.cur = 0,
            key.end => in.cur = s.len,
            'a' => if (mods.ctrl) {
                in.all = s.len > 0;
                return false;
            },
            key.backspace => {
                if (in.all) {
                    in.buf.clearRetainingCapacity();
                    in.cur = 0;
                } else {
                    const to = in.back(mods.ctrl or mods.alt);
                    in.buf.replaceRangeAssumeCapacity(to, in.cur - to, "");
                    in.cur = to;
                }
                in.all = false;
                return true;
            },
            else => return false,
        }
        in.all = false;
        return false;
    }
};
