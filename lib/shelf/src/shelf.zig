const std = @import("std");
const Allocator = std.mem.Allocator;

pub const file = "apps.zon";

pub const Item = struct {
    app: ?[]const u8 = null,
    name: []const u8 = "",
    apps: []const []const u8 = &.{},

    pub fn isFolder(self: Item) bool {
        return self.app == null;
    }

    fn holds(self: Item, id: []const u8) bool {
        if (self.app) |own| return std.mem.eql(u8, own, id);
        return has(self.apps, id);
    }
};

pub const Name = enum { login, full };

pub const Saved = struct {
    name: Name = .login,
    order: ?[]const Item = null,
    hidden: []const []const u8 = &.{},
};

pub const Place = struct { at: usize, inside: ?usize = null };

fn has(list: []const []const u8, id: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, id)) return true;
    return false;
}

fn placed(list: []const Item, id: []const u8) bool {
    for (list) |x| if (x.holds(id)) return true;
    return false;
}

pub fn arrange(a: Allocator, saved: Saved, known: []const []const u8) ![]const Item {
    var out: std.ArrayList(Item) = .empty;
    for (saved.order orelse &.{}) |item| {
        if (item.app) |id| {
            if (has(known, id) and !has(saved.hidden, id) and !placed(out.items, id)) try out.append(a, item);
            continue;
        }
        var apps: std.ArrayList([]const u8) = .empty;
        for (item.apps) |id| {
            if (has(known, id) and !has(saved.hidden, id) and !placed(out.items, id) and !has(apps.items, id)) try apps.append(a, id);
        }
        try put(a, &out, .{ .name = item.name, .apps = apps.items });
    }
    for (known) |id| if (!has(saved.hidden, id) and !placed(out.items, id)) try out.append(a, .{ .app = id });
    return out.items;
}

fn put(a: Allocator, out: *std.ArrayList(Item), item: Item) !void {
    if (!item.isFolder() or item.apps.len > 1) return out.append(a, item);
    if (item.apps.len == 1) try out.append(a, .{ .app = item.apps[0] });
}

fn without(a: Allocator, item: Item, inside: usize) !Item {
    var apps: std.ArrayList([]const u8) = .empty;
    for (item.apps, 0..) |id, i| if (i != inside) try apps.append(a, id);
    return .{ .name = item.name, .apps = apps.items };
}

fn taken(items: []const Item, from: Place) ?Item {
    if (from.at >= items.len) return null;
    const item = items[from.at];
    const i = from.inside orelse return item;
    if (!item.isFolder() or i >= item.apps.len) return null;
    return .{ .app = item.apps[i] };
}

pub fn move(a: Allocator, items: []const Item, from: Place, to: usize) ![]const Item {
    const it = taken(items, from) orelse return items;
    var out: std.ArrayList(Item) = .empty;
    for (items, 0..) |x, i| {
        if (i == to) try out.append(a, it);
        if (i != from.at) {
            try out.append(a, x);
        } else if (from.inside) |k| try put(a, &out, try without(a, x, k));
    }
    if (to >= items.len) try out.append(a, it);
    return out.items;
}

pub fn join(a: Allocator, items: []const Item, from: Place, onto: usize, name: []const u8) ![]const Item {
    const it = taken(items, from) orelse return items;
    const id = it.app orelse return items;
    if (onto >= items.len or onto == from.at) return items;
    var out: std.ArrayList(Item) = .empty;
    for (items, 0..) |x, i| {
        if (i == onto) {
            const old: []const []const u8 = if (x.app) |own| &.{own} else x.apps;
            const apps = try std.mem.concat(a, []const u8, &.{ old, &.{id} });
            try out.append(a, .{ .name = if (x.isFolder()) x.name else name, .apps = apps });
        } else if (i != from.at) {
            try out.append(a, x);
        } else if (from.inside) |k| try put(a, &out, try without(a, x, k));
    }
    return out.items;
}

pub fn rename(a: Allocator, items: []const Item, at: usize, name: []const u8) ![]const Item {
    if (at >= items.len or !items[at].isFolder()) return items;
    const out = try a.dupe(Item, items);
    out[at].name = name;
    return out;
}

pub fn setHidden(a: Allocator, hidden: []const []const u8, id: []const u8, on: bool) ![]const []const u8 {
    if (has(hidden, id) == on) return hidden;
    if (on) return std.mem.concat(a, []const u8, &.{ hidden, &.{id} });
    var out: std.ArrayList([]const u8) = .empty;
    for (hidden) |x| if (!std.mem.eql(u8, x, id)) try out.append(a, x);
    return out.items;
}

fn whereIs(list: []const Item, id: []const u8) ?usize {
    for (list, 0..) |x, i| if (x.holds(id)) return i;
    return null;
}

pub fn folderOf(list: []const Item, members: []const []const u8) ?usize {
    for (members) |id| if (whereIs(list, id)) |i| if (list[i].isFolder()) return i;
    return null;
}

test "a folder is found again after the places move" {
    const list = [_]Item{ .{ .app = "a" }, .{ .name = "F", .apps = &.{ "b", "c" } }, .{ .name = "G", .apps = &.{ "d", "e" } } };
    try std.testing.expectEqual(@as(?usize, 2), folderOf(&list, &.{ "x", "e" }));
    try std.testing.expectEqual(@as(?usize, null), folderOf(&list, &.{ "x", "a" }));
    try std.testing.expectEqual(@as(?usize, null), folderOf(&list, &.{}));
}

fn home(list: []const Item, name: []const u8, members: []const []const u8) ?usize {
    var alone: ?usize = null;
    var other: ?usize = null;
    for (members) |id| {
        const i = whereIs(list, id) orelse continue;
        if (!list[i].isFolder()) {
            if (alone == null) alone = i;
        } else if (std.mem.eql(u8, list[i].name, name)) return i else if (other == null) other = i;
    }
    return alone orelse other;
}

pub fn weave(a: Allocator, old: []const Item, now: []const Item) ![]const Item {
    var out: std.ArrayList(Item) = .empty;
    try out.appendSlice(a, now);
    var before: ?[]const u8 = null;
    for (old) |item| {
        const members: []const []const u8 = if (item.app) |*id| id[0..1] else item.apps;
        if (members.len == 0) continue;
        defer before = members[0];
        const at = home(out.items, item.name, members) orelse {
            const i = if (before) |id| (whereIs(out.items, id) orelse 0) + 1 else 0;
            try out.insert(a, @min(i, out.items.len), item);
            continue;
        };
        const here = out.items[at];
        var apps: std.ArrayList([]const u8) = .empty;
        if (here.app) |id| try apps.append(a, id) else try apps.appendSlice(a, here.apps);
        const count = apps.items.len;
        for (members, 0..) |id, k| {
            if (placed(out.items, id) or has(apps.items, id)) continue;
            const spot = for (0..k) |back| {
                const near = members[k - 1 - back];
                break for (apps.items, 0..) |x, i| {
                    if (std.mem.eql(u8, x, near)) break i + 1;
                } else continue;
            } else 0;
            try apps.insert(a, spot, id);
        }
        if (apps.items.len > count) out.items[at] = .{ .name = if (here.isFolder()) here.name else item.name, .apps = apps.items };
    }
    return out.items;
}

test "saving keeps the place of what is not shown" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const old = [_]Item{ .{ .app = "a" }, .{ .app = "b" }, .{ .name = "F", .apps = &.{ "c", "d", "e" } }, .{ .app = "f" } };
    const all = [_][]const u8{ "a", "b", "c", "d", "e", "f" };
    for ([_][]const []const u8{ &.{"b"}, &.{"a"}, &.{"f"}, &.{"d"}, &.{ "c", "d" }, &.{ "d", "e" }, &.{ "c", "d", "e" }, &.{ "a", "b", "c", "f" } }) |hidden| {
        const shown = try arrange(a, .{ .order = &old, .hidden = hidden }, &all);
        try expectOrder("a b F[c,d,e] f", try weave(a, &old, shown));
    }
    const shown = try arrange(a, .{ .order = &old, .hidden = &.{ "b", "d" } }, &all);
    try expectOrder("a F[c,e] f", shown);
    try expectOrder("f a b F[c,d,e]", try weave(a, &old, try move(a, shown, .{ .at = 2 }, 0)));
    const out = try move(a, shown, .{ .at = 1, .inside = 0 }, 0);
    try expectOrder("c a e f", out);
    try expectOrder("c a b e f", try arrange(a, .{ .order = try weave(a, &old, out), .hidden = &.{"d"} }, &all));
    try expectOrder("a b", try weave(a, &.{}, &.{ .{ .app = "a" }, .{ .app = "b" } }));
}

fn expectOrder(want: []const u8, items: []const Item) !void {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (items, 0..) |x, i| {
        if (i > 0) try w.writeByte(' ');
        if (x.app) |id| {
            try w.writeAll(id);
            continue;
        }
        try w.print("{s}[", .{x.name});
        for (x.apps, 0..) |id, k| try w.print("{s}{s}", .{ if (k > 0) "," else "", id });
        try w.writeByte(']');
    }
    try std.testing.expectEqualStrings(want, w.buffered());
}

test "a new app goes last and a removed one leaves no gap" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectOrder("a b c", try arrange(a, .{}, &.{ "a", "b", "c" }));
    const saved: Saved = .{ .order = &.{ .{ .app = "c" }, .{ .name = "F", .apps = &.{ "a", "x", "b" } }, .{ .app = "gone" }, .{ .app = "c" } } };
    try expectOrder("c F[a,b] new", try arrange(a, saved, &.{ "a", "b", "c", "new" }));
    try expectOrder("c a new", try arrange(a, saved, &.{ "a", "c", "new" }));
    try expectOrder("new", try arrange(a, saved, &.{"new"}));
}

test "a hidden app is left out everywhere" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const order: []const Item = &.{ .{ .name = "F", .apps = &.{ "a", "b", "c" } }, .{ .app = "d" } };
    const hidden = try setHidden(a, try setHidden(a, &.{}, "b", true), "d", true);
    try expectOrder("F[a,c]", try arrange(a, .{ .order = order, .hidden = hidden }, &.{ "a", "b", "c", "d" }));
    const shown = try setHidden(a, hidden, "d", false);
    try expectOrder("F[a,c] d", try arrange(a, .{ .order = order, .hidden = shown }, &.{ "a", "b", "c", "d" }));
}

test "moving, joining and taking out" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const items = try arrange(a, .{}, &.{ "a", "b", "c", "d" });
    try expectOrder("b c a d", try move(a, items, .{ .at = 0 }, 3));
    try expectOrder("d a b c", try move(a, items, .{ .at = 3 }, 0));
    try expectOrder("b c d a", try move(a, items, .{ .at = 0 }, 4));
    try expectOrder("a b c d", try move(a, items, .{ .at = 1 }, 1));
    try expectOrder("a b c d", try move(a, items, .{ .at = 1 }, 2));
    const two = try join(a, items, .{ .at = 0 }, 2, "F");
    try expectOrder("b F[c,a] d", two);
    const three = try join(a, two, .{ .at = 2 }, 1, "G");
    try expectOrder("b F[c,a,d]", three);
    try expectOrder("a b F[c,d]", try move(a, three, .{ .at = 1, .inside = 1 }, 0));
    try expectOrder("b c a", try move(a, two[0..2], .{ .at = 1, .inside = 1 }, 2));
    try expectOrder("F[b,a] c d", try join(a, two, .{ .at = 1, .inside = 1 }, 0, "F"));
    try expectOrder("b F[c,a] d", try join(a, two, .{ .at = 1 }, 0, "F"));
    try expectOrder("b 絵[c,a] d", try rename(a, two, 1, "絵"));
    try expectOrder("b F[c,a] d", try rename(a, two, 0, "絵"));
}
