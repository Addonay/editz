//! Suggestions while typing.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const lsp = @import("lsp.zig");
const doc_mod = @import("../text/doc.zig");
const ui = @import("../ui/ui.zig");
const schema = @import("../settings/schema.zig");
const syntax = @import("../syntax/syntax.zig");
const term = @import("../screen/term.zig");
const files = @import("../project/files.zig");
const App = ui.App;
const Doc = doc_mod.Doc;
const key = term.key;

const convert = @import("edits.zig").convert;
const useFix = @import("fixes.zig").useFix;
const Item = @import("intel.zig").Item;
const ask = @import("jumps.zig").ask;
const arr = @import("positions.zig").arr;
const docOf = @import("positions.zig").docOf;
const get = @import("positions.zig").get;
const int = @import("positions.zig").int;
const num = @import("positions.zig").num;
const offset = @import("positions.zig").offset;
const position = @import("positions.zig").position;
const quietServer = @import("positions.zig").quietServer;
const str = @import("positions.zig").str;
const menuKey = @import("servers.zig").menuKey;

fn wordStart(d: *const Doc, pos: usize) usize {
    var p = pos;
    while (p > 0) {
        const c = d.buf.byte(p - 1) orelse break;
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c < 0x80) break;
        p -= 1;
    }
    return p;
}

/// Whether this is the editor's own settings file.
pub fn isSettings(a: *const App, d: *const Doc) bool {
    return a.store.path != null and d.path != null and d.view == .text and std.mem.eql(u8, d.path.?, a.store.path.?);
}
pub fn textOf(a: *App, d: *const Doc) ![]const u8 {
    return d.buf.read(0, try a.frame.allocator().alloc(u8, d.buf.len()));
}
/// Suggest what the settings can hold at the cursor: when asked `by_hand`
/// anywhere, and otherwise only where something is being written.
fn suggestSettings(a: *App, d: *Doc, by_hand: bool) !void {
    a.intel.closeComp(a.gpa);
    if (d.sels.items.len > 1 or !d.main().empty() or d.buf.len() > 1 << 20) return;
    const head = d.main().head;
    const al = a.frame.allocator();
    try a.loadThemes();
    var names: schema.Names = .{ .fonts = a.g.allFamilies(a) };
    const list = try al.alloc([]const u8, a.themes.items.len);
    for (a.themes.items, list) |t, *n| n.* = t.name;
    names.themes = list;
    const icon_list = a.g.iconThemes(a);
    const icons = try al.alloc([]const u8, icon_list.len);
    for (icon_list, icons) |t, *n| n.* = t.name;
    names.icon_themes = icons;
    const commands = @import("../ui/commands.zig").commands;
    const own = try al.alloc([2][]const u8, commands.len);
    for (commands, own) |c, *n| n.* = .{ @tagName(c.cmd), c.title };
    names.commands = own;
    const o = try schema.offers(al, try textOf(a, d), head, names) orelse return;
    if (!by_hand and !o.begun) return;

    // In the form in which servers send them.
    const at = .{ .start = position(d, o.lo, false), .end = position(d, o.hi, false) };
    const Place = @TypeOf(at);
    const Change = struct { range: Place, newText: []const u8 };
    const Out = struct { label: []const u8, detail: []const u8, documentation: []const u8, kind: u8, sortText: []const u8, insertTextFormat: u8 = 2, textEdit: Change, additionalTextEdits: []const Change, more: bool };
    const out = try al.alloc(Out, o.list.len);
    const comma: []const Change = if (o.comma) |c| try al.dupe(Change, &.{.{ .range = .{ .start = position(d, c, false), .end = position(d, c, false) }, .newText = "," }}) else &.{};
    for (o.list, out, 0..) |x, *y, i| y.* = .{
        .label = x.label,
        .detail = x.note,
        .documentation = x.about,
        .kind = if (x.key) 10 else 12,
        .sortText = if (x.key) x.label else try std.fmt.allocPrint(al, "{d:0>5}", .{i}),
        .textEdit = .{ .range = at, .newText = x.insert },
        .additionalTextEdits = comma,
        .more = x.more,
    };
    const v = try std.json.parseFromSlice(Value, a.gpa, try std.json.Stringify.valueAlloc(al, out, .{}), .{ .allocate = .alloc_always });
    a.intel.comp = .{ .parsed = v, .list = v.value.array.items, .doc = d.uid, .from = o.from, .asked = head, .server = null, .version = d.version, .partial = false };
    try narrow(a);
}

/// Ask for the list by hand.
pub fn suggest(a: *App) !void {
    const d = a.doc() orelse return;
    if (isSettings(a, d)) return suggestSettings(a, d, true);
    if (quietServer(d, .completion) == null) return a.say(false, "No language server knows this text", .{});
    a.intel.closeComp(a.gpa);
    try ask(a, .completion, d.main().head);
}

/// After typing `s`: open, narrow or close the list.
pub fn typed(a: *App, s: []const u8) !void {
    a.intel.closeCard(a.gpa);
    const d = a.doc() orelse return;
    if (isSettings(a, d)) {
        const c = s[s.len - 1];
        const open = a.intel.comp != null;
        if (a.set.completion and (c == '"' or std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80 or open)) return suggestSettings(a, d, false);
        return a.intel.closeComp(a.gpa);
    }
    if (!a.set.lsp or d.sels.items.len > 1) return a.intel.closeComp(a.gpa);
    const c = s[s.len - 1];
    if (quietServer(d, .signature)) |srv| if (a.intel.sig != null or (a.set.parameters and std.mem.findScalar(u8, srv.calls, c) != null)) try ask(a, .signature, d.main().head);
    if (!a.set.completion) return a.intel.closeComp(a.gpa);
    const word = std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
    if (a.intel.comp) |*x| {
        if (word and wordStart(d, d.main().head) == x.from) {
            if (x.partial) try ask(a, .completion, d.main().head);
            return narrow(a);
        }
        a.intel.closeComp(a.gpa);
    }
    const srv = quietServer(d, .completion) orelse return;
    const trigger = std.mem.findScalar(u8, srv.triggers, c) != null;
    // Numbers are not names.
    const first = d.buf.byte(wordStart(d, d.main().head)) orelse 0;
    if (!trigger and (!word or std.ascii.isDigit(first))) return;
    // Nothing useful inside comments and strings, except after a trigger.
    if (!trigger and inText(a, d)) return;
    try ask(a, .completion, d.main().head);
}

fn inText(a: *App, d: *Doc) bool {
    const pos = d.main().head;
    const line = d.buf.lineOf(pos);
    const start = d.buf.lineStart(line);
    if (pos == start or pos - start > doc_mod.lex_limit) return false;
    const kinds = a.frame.allocator().alloc(syntax.Kind, doc_mod.lex_limit) catch return false;
    var tmp: [doc_mod.lex_limit]u8 = undefined;
    const s = d.buf.read(start, tmp[0 .. pos - start]);
    _ = syntax.line(d.lang, d.stateAt(line), s, kinds);
    return kinds[s.len - 1] == .comment or kinds[s.len - 1] == .string;
}

/// The text got shorter, or the cursor moved.
pub fn moved(a: *App) void {
    const d = a.doc() orelse {
        a.intel.closeComp(a.gpa);
        return a.intel.closeSig(a.gpa);
    };
    const head = d.main().head;
    if (a.intel.fixes) |f| if (f.doc != d.uid or f.pos != head) a.intel.closeFixes(a.gpa);
    if (a.intel.sig) |c| {
        if (c.doc != d.uid or d.buf.lineOf(head) != d.buf.lineOf(@min(c.pos, d.buf.len()))) a.intel.closeSig(a.gpa) //
        else if (c.pos != head and (d.version != d.sent or head != c.pos)) ask(a, .signature, head) catch {};
        if (a.intel.sig) |*x| x.pos = head;
    }
    const c = &(a.intel.comp orelse return);
    if (c.server == null) {
        if (d.uid != c.doc) return a.intel.closeComp(a.gpa);
        if (c.asked == head and c.version == d.version) return;
        // Moving about closes it; deleting letters does not.
        const typing = c.version != d.version;
        return if (typing) suggestSettings(a, d, false) catch a.intel.closeComp(a.gpa) else a.intel.closeComp(a.gpa);
    }
    if (d.uid != c.doc or head < c.from or wordStart(d, head) != c.from or (head == c.from and c.asked != c.from)) return a.intel.closeComp(a.gpa);
    narrow(a) catch a.intel.closeComp(a.gpa);
}

pub fn completions(a: *App, s: *lsp.Server, q: lsp.Pending, r: ?Value, v: std.json.Parsed(Value)) !bool {
    const d = docOf(a, q.doc) orelse return false;
    if (a.doc() != d or a.focus != .code) return false;
    const head = d.main().head;
    const from = wordStart(d, head);
    // Typing went on elsewhere since the question.
    if (from != wordStart(d, @min(q.pos, d.buf.len())) or head < q.pos) return false;
    const list = if (r != null and r.? == .array) r.?.array.items else arr(get(r, "items"));
    a.intel.closeComp(a.gpa);
    if (list.len == 0) return false;
    const partial = get(r, "isIncomplete");
    a.intel.comp = .{ .parsed = v, .list = list, .doc = d.uid, .from = from, .asked = q.pos, .server = s, .partial = partial != null and partial.? == .bool and partial.?.bool };
    // From here on the list owns the message, even if it closes at once.
    narrow(a) catch a.intel.closeComp(a.gpa);
    return true;
}

pub fn hashTo(a: *App, d: *const Doc, len: usize) u64 {
    const s = a.gpa.alloc(u8, len) catch return 0;
    defer a.gpa.free(s);
    return std.hash.Wyhash.hash(1, d.buf.read(0, s));
}

/// Fetch what the list left out about the chosen entry.
pub fn learn(a: *App) !void {
    const c = &(a.intel.comp orelse return);
    if (c.row >= c.items.items.len) return;
    const i = c.items.items[c.row].index;
    const server = c.server orelse return;
    if (c.more_of == i or c.more_asked == i or !server.caps.contains(.resolve) or get(c.list[i], "documentation") != null) return;
    c.more_asked = i;
    try server.request(.resolve, "completionItem/resolve", .{ .doc = c.doc, .pos = i }, c.list[i]);
}

fn filterText(v: Value) []const u8 {
    return str(get(v, "filterText")) orelse str(get(v, "label")) orelse "";
}

fn narrow(a: *App) !void {
    const c = &(a.intel.comp orelse return);
    const d = a.doc() orelse return;
    var tmp: [200]u8 = undefined;
    const word = d.buf.read(c.from, tmp[0..@min(d.main().head -| c.from, tmp.len)]);
    c.items.clearRetainingCapacity();
    for (c.list, 0..) |v, i| {
        const t = filterText(v);
        var score = files.fuzzy(word, t) orelse continue;
        if (std.mem.startsWith(u8, t, word)) score += 100 else if (std.ascii.startsWithIgnoreCase(t, word)) score += 60;
        if (word.len == 0) score = 0;
        try c.items.append(a.gpa, .{ .index = i, .score = score });
    }
    // One that has been typed in full stays: it may bring more than its name.
    if (c.items.items.len == 0) return a.intel.closeComp(a.gpa);
    std.mem.sort(Item, c.items.items, c.list, struct {
        fn less(l: []const Value, x: Item, y: Item) bool {
            if (x.score != y.score) return x.score > y.score;
            const p = str(get(l[x.index], "sortText")) orelse filterText(l[x.index]);
            const q = str(get(l[y.index], "sortText")) orelse filterText(l[y.index]);
            return switch (std.mem.order(u8, p, q)) {
                .lt => true,
                .gt => false,
                .eq => x.index < y.index,
            };
        }
    }.less);
    c.row = 0;
    c.top = 0;
    c.scroll = 0;
    try learn(a);
}

/// A place in a snippet where something is to be filled in.
const Stop = struct { n: u32, lo: usize, hi: usize };

/// Turn `foo(${1:a}, $2)` into text and the places to fill in, in their order.
fn plain(gpa: Allocator, s: []const u8, out: *std.ArrayList(u8), stops: *std.ArrayList(Stop)) !void {
    var i: usize = 0;
    // Places that are still open, for `}`; a plain brace is not one.
    var open_stops: [8]usize = undefined;
    var depth: usize = 0;
    while (i < s.len) {
        if (s[i] == '\\' and i + 1 < s.len) {
            try out.append(gpa, s[i + 1]);
            i += 2;
            continue;
        }
        if (s[i] == '}' and depth > 0) {
            depth -= 1;
            stops.items[open_stops[depth]].hi = out.items.len;
            i += 1;
            continue;
        }
        if (s[i] != '$' or i + 1 >= s.len) {
            try out.append(gpa, s[i]);
            i += 1;
            continue;
        }
        const brace = s[i + 1] == '{';
        var j = i + 1 + @as(usize, @intFromBool(brace));
        const from = j;
        while (j < s.len and std.ascii.isDigit(s[j])) j += 1;
        if (j == from) {
            try out.append(gpa, '$');
            i += 1;
            continue;
        }
        const n = std.fmt.parseInt(u32, s[from..j], 10) catch 0;
        try stops.append(gpa, .{ .n = n, .lo = out.items.len, .hi = out.items.len });
        if (brace and j < s.len and s[j] == ':') {
            if (depth < open_stops.len) {
                open_stops[depth] = stops.items.len - 1;
                depth += 1;
            }
            j += 1;
        } else if (brace) {
            // Choices: take the first.
            if (j < s.len and s[j] == '|') {
                j += 1;
                while (j < s.len and s[j] != ',' and s[j] != '|') : (j += 1) try out.append(gpa, s[j]);
                stops.items[stops.items.len - 1].hi = out.items.len;
            }
            while (j < s.len and s[j] != '}') j += 1;
            j = @min(j + 1, s.len);
        }
        i = j;
    }
    // The same number twice means the same text; the first will do. Number
    // zero is where it all ends.
    var k: usize = 0;
    for (stops.items, 0..) |x, at| {
        const again = for (stops.items[0..at]) |y| {
            if (y.n == x.n) break true;
        } else false;
        if (again) continue;
        stops.items[k] = x;
        k += 1;
    }
    stops.items.len = k;
    std.mem.sort(Stop, stops.items, {}, struct {
        fn less(_: void, x: Stop, y: Stop) bool {
            return x.n -% 1 < y.n -% 1;
        }
    }.less);
}

/// A function is written with its brackets, and with the cursor in between
/// if it takes anything. The names of its parameters are left out, except in Zig.
fn asCall(gpa: Allocator, d: *Doc, v: Value, lo: usize, hi: usize, out: *std.ArrayList(u8), stops: *std.ArrayList(Stop)) !void {
    switch (int(get(v, "kind")) orelse 0) {
        2, 3 => {}, // methods and functions
        else => return,
    }
    const calling = [_][]const u8{ "Zig", "Rust", "C", "C++", "Go", "TypeScript", "JavaScript", "Python", "Java", "Lua", "Svelte" };
    for (calling) |x| {
        if (std.mem.eql(u8, d.lang.name, x)) break;
    } else return;
    const paren = std.mem.findScalar(u8, out.items, '(');
    const name = std.mem.trimEnd(u8, out.items[0 .. paren orelse out.items.len], " ");
    if (name.len == 0) return;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c < 0x80 and std.mem.findScalar(u8, "_@!.:$", c) == null) return;
    var takes = true;
    if (paren) |o| {
        // More than a call, such as a body.
        if (std.mem.trimEnd(u8, out.items, " ;")[std.mem.trimEnd(u8, out.items, " ;").len - 1] != ')') return;
        const end = std.mem.findScalarLast(u8, out.items, ')').?;
        takes = std.mem.trim(u8, out.items[o + 1 .. end], " ").len > 0;
        for (stops.items) |x| takes = takes or (x.lo > o and x.hi <= end);
    } else for ([_]?[]const u8{ str(get(get(v, "labelDetails"), "detail")), str(get(v, "label")), str(get(v, "detail")) }) |x| {
        const t = x orelse continue;
        const o = std.mem.findScalar(u8, t, '(') orelse continue;
        takes = !std.mem.startsWith(u8, t[o..], "()");
        break;
    }
    // In Zig the parameters stay, as places to fill in one after another.
    if (paren != null and std.mem.eql(u8, d.lang.name, "Zig") and d.buf.byte(hi) != '(') return;
    const size = name.len;
    out.shrinkRetainingCapacity(size);
    stops.clearRetainingCapacity();
    // Names in imports and decorators are not calls, and one can be there.
    const next = d.buf.byte(hi) orelse 0;
    if (next == '(') return;
    const start = d.buf.lineStart(d.buf.lineOf(lo));
    var tmp: [512]u8 = undefined;
    const line = std.mem.trimStart(u8, d.buf.read(start, tmp[0..@min(lo - start, tmp.len)]), " \t");
    for ([_][]const u8{ "import ", "from ", "use ", "pub use ", "#include" }) |x| if (std.mem.startsWith(u8, line, x)) return;
    if (std.mem.eql(u8, d.lang.name, "Python") and std.mem.startsWith(u8, line, "@")) return;
    try out.appendSlice(gpa, "()");
    if (takes) try stops.append(gpa, .{ .n = 1, .lo = size + 1, .hi = size + 1 });
}

pub fn accept(a: *App, i: usize) !void {
    const more = if (a.intel.comp) |*c| c.server == null and i < c.items.items.len and get(c.list[c.items.items[i].index], "more").? == .bool and get(c.list[c.items.items[i].index], "more").?.bool else false;
    try insert(a, i);
    // Between new quotes there is something to choose from again.
    if (more) if (a.doc()) |d| try suggestSettings(a, d, false);
}
fn insert(a: *App, i: usize) !void {
    const c = &(a.intel.comp orelse return);
    defer a.intel.closeComp(a.gpa);
    const d = a.doc() orelse return;
    if (i >= c.items.items.len or d.uid != c.doc) return;
    const index = c.items.items[i].index;
    const v = c.list[index];
    const edit = get(v, "textEdit");
    const raw = str(get(edit, "newText")) orelse str(get(v, "insertText")) orelse str(get(v, "label")) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a.gpa);
    var stops: std.ArrayList(Stop) = .empty;
    defer stops.deinit(a.gpa);
    if ((int(get(v, "insertTextFormat")) orelse 1) == 2) try plain(a.gpa, raw, &out, &stops) else try out.appendSlice(a.gpa, raw);
    const utf16 = if (c.server) |x| x.utf16 else false;
    const head = d.main().head;
    // Replace what has been typed, and as much around it as the server says.
    // Its range is for the text as it was when asked; since then only the
    // word at the cursor has changed.
    var lo = c.from;
    var hi = head;
    if (get(edit, "range") orelse get(edit, "replace")) |r| {
        const line = d.buf.lineOf(c.from);
        const s = get(r, "start");
        const e = get(r, "end");
        if (num(get(s, "line")) == line) lo = @min(offset(d, line, num(get(s, "character")), utf16), c.from);
        const asked = position(d, @min(c.asked, d.buf.len()), utf16);
        if (num(get(e, "line")) == line and num(get(e, "character")) > asked.character and c.asked <= head) hi = offset(d, line, position(d, head, utf16).character + num(get(e, "character")) - asked.character, utf16);
    }
    // In the middle of a word, what follows may be part of the new one.
    if (hi == head) {
        var tmp: [200]u8 = undefined;
        const after = d.buf.read(head, &tmp);
        var n: usize = 0;
        while (n < after.len and (std.ascii.isAlphanumeric(after[n]) or after[n] == '_' or after[n] >= 0x80)) n += 1;
        if (n > 0 and std.mem.endsWith(u8, out.items, after[0..n])) hi += n;
    }
    if (a.set.call_brackets) try asCall(a.gpa, d, v, lo, hi, &out, &stops);
    const more = c.entry(index);
    const extra = convert(a, d, arr(get(more, "additionalTextEdits") orelse get(v, "additionalTextEdits")), utf16) catch &.{};
    var before: isize = 0;
    for (extra) |x| if (x.hi <= lo) {
        before += @as(isize, @intCast(x.text.len)) - @as(isize, @intCast(x.hi - x.lo));
    };
    try d.complete(.{ .lo = lo, .hi = hi, .text = out.items }, extra);
    if (a.zeta.ready) a.zeta.next_trigger = "lsp_completion_accepted";
    const base: usize = @intCast(@as(isize, @intCast(lo)) + before);
    if (stops.items.len > 0) {
        d.stops.clearRetainingCapacity();
        d.stop = 0;
        for (stops.items) |x| try d.stops.append(d.gpa, .{ .anchor = base + x.lo, .head = base + x.hi });
        // Whatever comes last, Tab ends up behind the new text.
        if (stops.items[stops.items.len - 1].n != 0) try d.stops.append(d.gpa, .at(base + out.items.len));
        d.select(d.stops.items[0]);
        if (d.stops.items.len == 1) d.stops.clearRetainingCapacity();
    }
    // Imports may only be known to a second question.
    if (extra.len == 0 and c.more_of != index) if (c.server) |server| if (server.caps.contains(.resolve)) {
        a.intel.late = .{ .doc = d.uid, .len = base, .hash = hashTo(a, d, base) };
        try server.request(.late, "completionItem/resolve", .{ .doc = d.uid }, v);
    };
    if (a.set.parameters and out.items.len > 0 and std.mem.findScalar(u8, out.items, '(') != null) try ask(a, .signature, d.main().head);
}

/// Keys that belong to the list while it is open. True when used.
pub fn press(a: *App, code: u21, mods: term.Mods) !bool {
    const st = &a.intel;
    if (st.menu) return menuKey(a, code, mods);
    if (st.fixes) |*f| {
        const n = f.list.items.len;
        if (code == key.escape) {
            st.closeFixes(a.gpa);
            return true;
        }
        if (n > 0 and mods.none()) switch (code) {
            key.up => {
                f.row = (f.row + n - 1) % n;
                return true;
            },
            key.down => {
                f.row = (f.row + 1) % n;
                return true;
            },
            key.enter, key.tab => {
                try useFix(a, f.row);
                return true;
            },
            else => {},
        };
        st.closeFixes(a.gpa);
    }
    if (code == key.escape and st.comp == null and (st.card != null or st.sig != null)) {
        st.closeCard(a.gpa);
        st.closeSig(a.gpa);
        return true;
    }
    if (st.comp) |*c| {
        const n = c.items.items.len;
        // The documentation beside the list.
        if (mods.ctrl and !mods.alt and !mods.shift and (code == key.up or code == key.down)) {
            c.scroll = @max(c.scroll + (if (code == key.up) -a.t.ch else a.t.ch) * 3, 0);
            return true;
        }
        if (mods.none()) {
            const was = c.row;
            switch (code) {
                key.escape => st.closeComp(a.gpa),
                key.up => c.row = (c.row + n - 1) % n,
                key.down => c.row = (c.row + 1) % n,
                key.page_up => c.row -|= 8,
                key.page_down => c.row = @min(c.row + 8, n - 1),
                key.enter, key.tab => {
                    try accept(a, c.row);
                    return true;
                },
                else => return false,
            }
            if (st.comp) |*x| if (x.row != was) {
                x.scroll = 0;
                try learn(a);
            };
            return true;
        }
    }
    // Then Tab goes on to the next thing to fill in.
    if (code == key.tab and !mods.ctrl and !mods.alt) if (a.doc()) |d| if (d.stops.items.len > 0) return d.nextStop(mods.shift);
    return false;
}

test "snippets become text with places to fill in" {
    const t = std.testing;
    const cases = [_]struct { []const u8, []const u8, []const Stop }{
        .{ "foo(${1:a}, $2)$0", "foo(a, )", &.{ .{ .n = 1, .lo = 4, .hi = 5 }, .{ .n = 2, .lo = 7, .hi = 7 }, .{ .n = 0, .lo = 8, .hi = 8 } } },
        .{ "x\\$y", "x$y", &.{} },
        .{ "for ${1|a,b|} {\n\t$0\n}", "for a {\n\t\n}", &.{ .{ .n = 1, .lo = 4, .hi = 5 }, .{ .n = 0, .lo = 9, .hi = 9 } } },
        .{ "a${2:b${3:c}}$2", "abc", &.{ .{ .n = 2, .lo = 1, .hi = 3 }, .{ .n = 3, .lo = 2, .hi = 3 } } },
        .{ "$", "$", &.{} },
        .{ "${1", "", &.{.{ .n = 1, .lo = 0, .hi = 0 }} },
    };
    for (cases) |c| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(t.allocator);
        var stops: std.ArrayList(Stop) = .empty;
        defer stops.deinit(t.allocator);
        try plain(t.allocator, c[0], &out, &stops);
        try t.expectEqualStrings(c[1], out.items);
        try t.expectEqualSlices(Stop, c[2], stops.items);
    }
}

test "functions are completed with their brackets" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, []const u8, []const u8, []const u8, usize }{
        // file, text with the cursor at |, the item, what is inserted, places to fill in
        .{ "a.zig", "|", "{\"kind\":3,\"t\":\"cut(${1:comptime T: type}, ${2:x: []const T})\"}", "cut(comptime T: type, x: []const T)", 2 },
        .{ "a.zig", "|", "{\"kind\":3,\"t\":\"none()\"}", "none()", 0 },
        .{ "a.zig", "|(1)", "{\"kind\":3,\"t\":\"cut($1)\"}", "cut", 0 },
        .{ "a.zig", "|", "{\"kind\":14,\"t\":\"while\"}", "while", 0 },
        .{ "a.py", "x = |", "{\"kind\":3,\"t\":\"f\"}", "f()", 1 },
        .{ "a.py", "from a import |", "{\"kind\":3,\"t\":\"f\"}", "f", 0 },
        .{ "a.py", "@|", "{\"kind\":3,\"t\":\"f\"}", "f", 0 },
        .{ "a.py", "x.|", "{\"kind\":2,\"t\":\"m\",\"detail\":\"def m() -> int\"}", "m()", 0 },
        .{ "a.rs", "|", "{\"kind\":15,\"t\":\"fn ${1:name}() {}\"}", "fn name() {}", 1 },
        .{ "a.css", "|", "{\"kind\":3,\"t\":\"var\"}", "var", 0 },
    };
    for (cases) |c| {
        const at = std.mem.findScalar(u8, c[1], '|').?;
        const text = try std.mem.concat(gpa, u8, &.{ c[1][0..at], c[1][at + 1 ..] });
        defer gpa.free(text);
        const d = try doc_mod.testDoc(text, c[0]);
        defer d.destroy();
        const v = try std.json.parseFromSlice(Value, gpa, c[2], .{});
        defer v.deinit();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        var stops: std.ArrayList(Stop) = .empty;
        defer stops.deinit(gpa);
        try plain(gpa, str(get(v.value, "t")).?, &out, &stops);
        try asCall(gpa, d, v.value, at, at, &out, &stops);
        try std.testing.expectEqualStrings(c[3], out.items);
        try std.testing.expectEqual(c[4], stops.items.len);
    }
}
