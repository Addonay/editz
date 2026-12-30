//! A small shop report, written to try out following a changed name.
//!
//! Change a name where it is declared, wait a moment, then press Tab.
//!
//!   1. `total` in `summarize`     several uses close together, two on one line
//!   2. `basket` in `main`         uses far apart, so Tab has to scroll
//!   3. `count` in `average`       `longestRun` has a `count` of its own
//!   4. `discount` in `Item`       a field, used all over the file
//!   5. `kadane`                   a function, called near the end
//!
//! Tab goes there and changes it, Shift+Tab skips one, Escape stops.
const std = @import("std");

const Kind = enum { fruit, bread, drink, other };

const Item = struct {
    name: []const u8,
    kind: Kind,
    cents: i32,
    amount: i32 = 1,
    /// In percent.
    discount: i32 = 0,

    fn price(item: Item) i32 {
        const full = item.cents * item.amount;
        return full - @divTrunc(full * item.discount, 100);
    }

    fn isCheap(item: Item) bool {
        return item.discount > 0 or item.cents < 200;
    }
};

const Summary = struct {
    sum: i32,
    tax: i32,
    most: i32,
    cheap: usize,
};

// 1. Change `total` here. The word total in this comment stays as it is.
fn summarize(items: []const Item, tax_percent: i32) Summary {
    var total: i32 = 0;
    var most: i32 = 0;
    var cheap: usize = 0;
    for (items) |item| {
        total += item.price();
        most = @max(most, item.price());
        if (item.isCheap()) cheap += 1;
    }
    if (total < 0) @"total" = 0;
    const tax = @divTrunc(@"total" * tax_percent, 100);
    std.debug.print("total before tax: {d}\n", .{@"total"});
    return .{ .sum = @"total" + tax, .tax = tax, .most = most, .cheap = cheap };
}

// 3. Change `count` here. The one in `longestRun` is another variable: with
// zls running it is left out, without it you can skip it with Shift+Tab.
fn average(values: []const i32) i32 {
    var countings: i32 = 0;
    var sum: i32 = 0;
    for (values) |value| {
        sum += value;
        countings += 1; 
    }
    if (countings == 0) return 0;
    return @divTrunc(sum, countings);
}

fn longestRun(values: []const i32) usize {
    var count: usize = 0;
    var best: usize = 0;
    for (values) |value| {
        if (value > 0) {
            count += 1;
            best = @max(best, count);
        } else {
            count = 0;
        }
    }
    return best;
}

// 5. Change `kadane` here. It is called at the very end of the file.
fn kadane(values: []const i32) i32 {
    var best: i32 = 0;
    var ending: i32 = 0;
    for (values) |value| {
        ending = @max(0, ending + value);
        best = @max(best, ending);
    }
    return best;
}

fn countKind(items: []const Item, kind: Kind) usize {
    var found: usize = 0;
    for (items) |item| {
        if (item.kind == kind) found += 1;
    }
    return found;
}

fn find(items: []const Item, name: []const u8) ?Item {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }
    return null;
}

fn printItem(item: Item) void {
    std.debug.print("  {s:<10} {d:>3} x {d:>5}", .{ item.name, item.amount, item.cents });
    if (item.discount > 0) {
        std.debug.print("  -{d}%", .{item.discount});
    }
    std.debug.print("  = {d}\n", .{item.price()});
}

pub fn main() void {
    // 2. Change `basket` here.
    const baskets = [_]Item{
        .{ .name = "apple", .kind = .fruit, .cents = 45, .amount = 6 },
        .{ .name = "banana", .kind = .fruit, .cents = 30, .amount = 4, .discount = 10 },
        .{ .name = "sourdough", .kind = .bread, .cents = 520 },
        .{ .name = "bagel", .kind = .bread, .cents = 150, .amount = 3, .discount = 25 },
        .{ .name = "coffee", .kind = .drink, .cents = 380, .amount = 2 },
        .{ .name = "candle", .kind = .other, .cents = 899 },
    };

    std.debug.print("{d} things in the basket\n", .{baskets.len});
    for (baskets) |item| printItem(item);

    const summary = summarize(&baskets, 16);
    std.debug.print("sum {d}, tax {d}\n", .{ summary.sum, summary.tax });
    std.debug.print("dearest {d}, cheap {d}\n", .{ summary.most, summary.cheap });

    for (std.enums.values(Kind)) |kind| {
        std.debug.print("{s}: {d}\n", .{ @tagName(kind), countKind(&baskets, kind) });
    }

    if (find(&baskets, "coffee")) |coffee| {
        std.debug.print("coffee costs {d}\n", .{coffee.price()});
    }

    // How sales went compared to the day before.
    const changes = [_]i32{ -2, 1, -3, 4, -1, 2, 1, -5, 4 };
    std.debug.print("average change: {d}\n", .{average(&changes)});
    std.debug.print("longest run: {d} days\n", .{longestRun(&changes)});
    std.debug.print("best stretch: {d}\n", .{kadane(&changes)});

    const last = baskets[baskets.len - 1];
    std.debug.print("last in the basket: {s}\n", .{last.name});
}
