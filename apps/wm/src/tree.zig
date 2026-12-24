const std = @import("std");

pub const Rect = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,

    pub fn inset(r: Rect, d: i32) Rect {
        return .{ .x = r.x + d, .y = r.y + d, .w = @max(1, r.w - 2 * d), .h = @max(1, r.h - 2 * d) };
    }

    pub fn contains(r: Rect, x: i32, y: i32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }

    fn centerX(r: Rect) i32 {
        return r.x + @divTrunc(r.w, 2);
    }

    fn centerY(r: Rect) i32 {
        return r.y + @divTrunc(r.h, 2);
    }
};

pub const Dir = enum {
    left,
    right,
    up,
    down,

    pub fn axis(d: Dir) Axis {
        return if (d == .left or d == .right) .row else .column;
    }

    fn after(d: Dir) bool {
        return d == .right or d == .down;
    }

    pub fn opposite(d: Dir) Dir {
        return switch (d) {
            .left => .right,
            .right => .left,
            .up => .down,
            .down => .up,
        };
    }
};

pub const Axis = enum { row, column };

const min_ratio = 0.1;

pub fn Landing(comptime T: type) type {
    return union(enum) {
        beside: struct { target: T, side: Dir },
        join: T,
        swap: T,
        near: ?T,
    };
}

pub fn Tree(comptime T: type) type {
    return struct {
        const Self = @This();

        pub const Group = struct {
            items: std.ArrayList(T) = .empty,
            at: usize = 0,
            tabs: bool = false,
            loose: bool = false,

            pub fn active(g: *const Group) T {
                return g.items.items[g.at];
            }

            fn indexOf(g: *const Group, item: T) ?usize {
                return std.mem.indexOfScalar(T, g.items.items, item);
            }
        };

        pub const Node = struct {
            parent: ?*Node = null,
            rect: Rect = .{},
            kind: union(enum) {
                leaf: Group,
                split: struct { axis: Axis, ratio: f32 = 0.5, a: *Node, b: *Node },
            },
        };

        gpa: std.mem.Allocator,
        root: ?*Node = null,
        whole: Rect = .{ .w = 1600, .h = 900 },

        pub fn deinit(self: *Self) void {
            if (self.root) |r| self.free(r);
            self.root = null;
        }

        fn free(self: *Self, n: *Node) void {
            switch (n.kind) {
                .leaf => |*g| g.items.deinit(self.gpa),
                .split => |s| {
                    self.free(s.a);
                    self.free(s.b);
                },
            }
            self.gpa.destroy(n);
        }

        pub fn find(self: *const Self, item: T) ?*Node {
            return findIn(self.root orelse return null, item);
        }

        fn findIn(n: *Node, item: T) ?*Node {
            return switch (n.kind) {
                .leaf => |*g| if (g.indexOf(item) != null) n else null,
                .split => |s| findIn(s.a, item) orelse findIn(s.b, item),
            };
        }

        pub fn copy(self: *const Self) !Self {
            var out: Self = .{ .gpa = self.gpa, .whole = self.whole };
            if (self.root) |r| out.root = try out.copyNode(r, null);
            return out;
        }

        fn copyNode(self: *Self, from: *const Node, parent: ?*Node) !*Node {
            const n = try self.gpa.create(Node);
            errdefer self.gpa.destroy(n);
            n.* = .{ .parent = parent, .rect = from.rect, .kind = undefined };
            switch (from.kind) {
                .leaf => |g| n.kind = .{ .leaf = .{ .items = try g.items.clone(self.gpa), .at = g.at, .tabs = g.tabs, .loose = g.loose } },
                .split => |s| {
                    const a = try self.copyNode(s.a, n);
                    errdefer self.free(a);
                    n.kind = .{ .split = .{ .axis = s.axis, .ratio = s.ratio, .a = a, .b = try self.copyNode(s.b, n) } };
                },
            }
            return n;
        }

        pub fn land(self: *Self, item: T, how: Landing(T)) !void {
            if (how != .swap) self.remove(item);
            switch (how) {
                .beside => |b| try self.insertBeside(item, b.target, b.side),
                .join => |target| {
                    if (self.find(target)) |n| if (!n.kind.leaf.tabs) {
                        n.kind.leaf.tabs = true;
                        n.kind.leaf.loose = true;
                    };
                    try self.join(item, target);
                },
                .swap => |target| self.swap(item, target),
                .near => |target| try self.insert(item, target),
            }
        }

        fn newLeaf(self: *Self, parent: ?*Node, item: T) !*Node {
            const leaf = try self.gpa.create(Node);
            errdefer self.gpa.destroy(leaf);
            leaf.* = .{ .parent = parent, .rect = self.whole, .kind = .{ .leaf = .{} } };
            try leaf.kind.leaf.items.append(self.gpa, item);
            return leaf;
        }

        pub fn insert(self: *Self, item: T, near: ?T) !void {
            const at = if (near) |t| self.find(t) else null;
            const n = at orelse self.root orelse {
                self.root = try self.newLeaf(null, item);
                return;
            };
            if (n.kind == .leaf and n.kind.leaf.tabs) return self.joinNode(n, item);
            try self.splitNode(n, item, if (n.rect.h > n.rect.w) .down else .right);
        }

        pub fn insertBeside(self: *Self, item: T, target: T, side: Dir) !void {
            try self.splitNode(self.find(target) orelse return self.insert(item, null), item, side);
        }

        pub fn join(self: *Self, item: T, target: T) !void {
            try self.joinNode(self.find(target) orelse return self.insert(item, null), item);
        }

        fn joinNode(self: *Self, n: *Node, item: T) !void {
            const g = &n.kind.leaf;
            try g.items.append(self.gpa, item);
            g.at = g.items.items.len - 1;
        }

        pub fn activate(self: *Self, item: T) void {
            const g = &(self.find(item) orelse return).kind.leaf;
            g.at = g.indexOf(item).?;
        }

        pub fn beside(self: *const Self, item: T, step: i32) ?T {
            const g = &(self.find(item) orelse return null).kind.leaf;
            const i = @as(i64, @intCast(g.indexOf(item).?)) + step;
            if (i < 0 or i >= g.items.items.len) return null;
            return g.items.items[@intCast(i)];
        }

        pub fn toggle(self: *Self, item: T) !void {
            const n = self.find(item) orelse return;
            const g = &n.kind.leaf;
            if (!g.tabs) {
                g.tabs = true;
                return;
            }
            g.tabs = false;
            g.loose = false;
            var last = g.items.items[0];
            while (n.kind.leaf.items.items.len > 1) {
                const next = n.kind.leaf.items.items[1];
                self.remove(next);
                try self.insert(next, last);
                last = next;
            }
        }

        fn splitNode(self: *Self, n: *Node, item: T, side: Dir) !void {
            const split = try self.gpa.create(Node);
            errdefer self.gpa.destroy(split);
            const leaf = try self.newLeaf(split, item);
            split.* = .{ .parent = n.parent, .rect = n.rect, .kind = .{ .split = .{
                .axis = side.axis(),
                .a = if (side.after()) n else leaf,
                .b = if (side.after()) leaf else n,
            } } };
            self.replace(n, split);
            n.parent = split;
            place(split, split.rect, 0);
        }

        fn replace(self: *Self, old: *Node, new: *Node) void {
            if (old.parent) |p| {
                const s = &p.kind.split;
                if (s.a == old) s.a = new else s.b = new;
            } else self.root = new;
            new.parent = old.parent;
        }

        pub fn remove(self: *Self, item: T) void {
            const n = self.find(item) orelse return;
            const g = &n.kind.leaf;
            if (g.items.items.len > 1) {
                const i = g.indexOf(item).?;
                _ = g.items.orderedRemove(i);
                if (g.at > i or g.at == g.items.items.len) g.at -= 1;
                if (g.loose and g.items.items.len == 1) {
                    g.tabs = false;
                    g.loose = false;
                }
                return;
            }
            defer self.gpa.destroy(n);
            defer g.items.deinit(self.gpa);
            const p = n.parent orelse {
                self.root = null;
                return;
            };
            const s = p.kind.split;
            const other = if (s.a == n) s.b else s.a;
            self.replace(p, other);
            self.gpa.destroy(p);
        }

        pub fn swap(self: *Self, x: T, y: T) void {
            const a = &(self.find(x) orelse return).kind.leaf;
            const b = &(self.find(y) orelse return).kind.leaf;
            const i = a.indexOf(x).?;
            const j = b.indexOf(y).?;
            a.items.items[i] = y;
            b.items.items[j] = x;
        }

        pub fn layout(self: *Self, whole: Rect, gap: i32) void {
            self.whole = whole;
            if (self.root) |r| place(r, whole, gap);
        }

        fn place(n: *Node, r: Rect, gap: i32) void {
            n.rect = r;
            const s = switch (n.kind) {
                .leaf => return,
                .split => |s| s,
            };
            var a = r;
            var b = r;
            switch (s.axis) {
                .row => {
                    a.w = part(r.w - gap, s.ratio);
                    b.x = r.x + a.w + gap;
                    b.w = @max(1, r.w - gap - a.w);
                },
                .column => {
                    a.h = part(r.h - gap, s.ratio);
                    b.y = r.y + a.h + gap;
                    b.h = @max(1, r.h - gap - a.h);
                },
            }
            place(s.a, a, gap);
            place(s.b, b, gap);
        }

        fn part(total: i32, ratio: f32) i32 {
            return @max(1, @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(@max(2, total))) * ratio))));
        }

        pub fn neighbor(self: *const Self, item: T, dir: Dir) ?T {
            return if (self.nextNode(item, dir)) |b| b.kind.leaf.active() else null;
        }

        fn nextNode(self: *const Self, item: T, dir: Dir) ?*Node {
            const own = self.find(item) orelse return null;
            var best: ?*Node = null;
            var best_score: i64 = 0;
            search(self.root.?, own.rect, own, dir, &best, &best_score);
            return best;
        }

        fn search(n: *Node, from: Rect, own: *Node, dir: Dir, best: *?*Node, best_score: *i64) void {
            switch (n.kind) {
                .split => |s| {
                    search(s.a, from, own, dir, best, best_score);
                    search(s.b, from, own, dir, best, best_score);
                },
                .leaf => {
                    if (n == own) return;
                    const r = n.rect;
                    const dist: i64 = switch (dir) {
                        .left => from.x - (r.x + r.w),
                        .right => r.x - (from.x + from.w),
                        .up => from.y - (r.y + r.h),
                        .down => r.y - (from.y + from.h),
                    };
                    if (dist < 0) return;
                    const shared: i64 = switch (dir) {
                        .left, .right => @min(from.y + from.h, r.y + r.h) - @max(from.y, r.y),
                        .up, .down => @min(from.x + from.w, r.x + r.w) - @max(from.x, r.x),
                    };
                    if (shared <= 0) return;
                    const off: i64 = switch (dir) {
                        .left, .right => @abs(from.centerY() - r.centerY()),
                        .up, .down => @abs(from.centerX() - r.centerX()),
                    };
                    const score = dist * 10000 + off;
                    if (best.* == null or score < best_score.*) {
                        best.* = n;
                        best_score.* = score;
                    }
                },
            }
        }

        pub fn move(self: *Self, item: T, dir: Dir) !bool {
            const a = self.find(item) orelse return false;
            const g = &a.kind.leaf;
            if (g.items.items.len > 1) {
                if (dir.axis() == .row) if (self.beside(item, if (dir == .right) 1 else -1)) |other| {
                    self.swap(item, other);
                    self.activate(item);
                    return true;
                };
                self.remove(item);
                try self.splitNode(a, item, dir);
                return true;
            }
            const b = self.nextNode(item, dir) orelse return self.moveOut(item, dir);
            const next = b.kind.leaf.active();
            if (b.kind.leaf.tabs) {
                self.remove(item);
                try self.join(item, next);
                return true;
            }
            if (a.parent == b.parent) {
                std.mem.swap(Group, &a.kind.leaf, &b.kind.leaf);
                return true;
            }
            const tabs = g.tabs;
            self.remove(item);
            try self.insertBeside(item, next, dir.opposite());
            self.find(item).?.kind.leaf.tabs = tabs;
            return true;
        }

        fn moveOut(self: *Self, item: T, dir: Dir) !bool {
            const n = self.find(item) orelse return false;
            const p = n.parent orelse return false;
            if (p.kind.split.axis == dir.axis() and p.parent == null) return false;
            const tabs = n.kind.leaf.tabs;
            self.remove(item);
            try self.splitNode(self.root.?, item, dir);
            self.find(item).?.kind.leaf.tabs = tabs;
            return true;
        }

        pub fn turn(self: *Self, item: T) void {
            const p = (self.find(item) orelse return).parent orelse return;
            const s = &p.kind.split;
            s.axis = if (s.axis == .row) .column else .row;
        }

        pub fn edge(self: *const Self, item: T, side: Dir) ?*Node {
            var n = self.find(item) orelse return null;
            while (n.parent) |p| : (n = p) {
                const s = p.kind.split;
                if (s.axis == side.axis() and (s.a == n) == side.after()) return p;
            }
            return null;
        }

        pub fn besideGap(split: *const Node) struct { T, Dir } {
            const axis = split.kind.split.axis;
            var n = split.kind.split.a;
            while (n.kind == .split) n = if (n.kind.split.axis == axis) n.kind.split.b else n.kind.split.a;
            return .{ n.kind.leaf.active(), if (axis == .row) .right else .down };
        }

        pub fn even(split: *Node) void {
            const s = split.kind.split;
            const a = span(s.a, s.axis);
            setRatio(split, a / (a + span(s.b, s.axis)));
        }

        fn span(n: *const Node, axis: Axis) f32 {
            return switch (n.kind) {
                .leaf => 1,
                .split => |s| if (s.axis == axis) span(s.a, axis) + span(s.b, axis) else @max(span(s.a, axis), span(s.b, axis)),
            };
        }

        pub fn setRatio(n: *Node, ratio: f32) void {
            n.kind.split.ratio = std.math.clamp(ratio, min_ratio, 1 - min_ratio);
        }

        pub fn nudge(self: *Self, item: T, dir: Dir, amount: i32) void {
            const n = self.edge(item, dir) orelse self.edge(item, dir.opposite()) orelse return;
            const total = if (n.kind.split.axis == .row) n.rect.w else n.rect.h;
            const delta = @as(f32, @floatFromInt(amount)) / @as(f32, @floatFromInt(@max(1, total)));
            setRatio(n, n.kind.split.ratio + if (dir.after()) delta else -delta);
        }
    };
}

const testing = std.testing;
const area: Rect = .{ .w = 1010, .h = 600 };

fn rectOf(t: anytype, item: u32) Rect {
    return t.find(item).?.rect;
}

test "長い辺を割って並べる" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try testing.expectEqual(area, rectOf(&t, 1));
    try t.insert(2, 1);
    t.layout(area, 10);
    try testing.expectEqual(Rect{ .w = 500, .h = 600 }, rectOf(&t, 1));
    try testing.expectEqual(Rect{ .x = 510, .w = 500, .h = 600 }, rectOf(&t, 2));
    try t.insert(3, 2);
    t.layout(area, 10);
    try testing.expectEqual(Rect{ .x = 510, .w = 500, .h = 295 }, rectOf(&t, 2));
    try testing.expectEqual(Rect{ .x = 510, .y = 305, .w = 500, .h = 295 }, rectOf(&t, 3));
}

test "続けて足しても長い辺を割る" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try t.insert(2, 1);
    try t.insert(3, 2);
    t.layout(area, 10);
    try testing.expectEqual(Rect{ .x = 510, .y = 305, .w = 500, .h = 295 }, rectOf(&t, 3));
    for ([_]u32{ 1, 2, 3 }) |i| t.remove(i);
    try t.insert(1, null);
    try t.insert(2, 1);
    try t.insert(3, 2);
    t.layout(area, 10);
    try testing.expectEqual(Rect{ .x = 510, .y = 305, .w = 500, .h = 295 }, rectOf(&t, 3));
}

test "複製した木に落としても、元の木は変わらない" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    for (1..5) |i| {
        try t.insert(@intCast(i), if (i > 1) @intCast(i - 1) else null);
        t.layout(area, 10);
    }
    try t.toggle(2);
    const before = [_]Rect{ rectOf(&t, 1), rectOf(&t, 2), rectOf(&t, 3), rectOf(&t, 4) };
    const ways = [_]Landing(u32){
        .{ .beside = .{ .target = 1, .side = .left } },
        .{ .beside = .{ .target = 2, .side = .down } },
        .{ .beside = .{ .target = 3, .side = .up } },
        .{ .join = 2 },
        .{ .swap = 1 },
        .{ .near = null },
        .{ .near = 3 },
    };
    for (ways) |how| {
        var c = try t.copy();
        defer c.deinit();
        try c.land(4, how);
        c.layout(area, 10);
        for (before, 1..) |r, i| try testing.expectEqual(r, rectOf(&t, @intCast(i)));
        var real = try t.copy();
        defer real.deinit();
        try real.land(4, how);
        real.layout(area, 10);
        for (1..5) |i| try testing.expectEqual(rectOf(&real, @intCast(i)), rectOf(&c, @intCast(i)));
        if (how == .join) try testing.expectEqual(rectOf(&c, 2), rectOf(&c, 4));
        if (how == .swap) try testing.expectEqual(before[0], rectOf(&c, 4));
    }
}

test "落として作ったタブは、1枚になると解ける" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    try t.insert(2, 1);
    try t.insert(3, 2);
    try t.land(3, .{ .join = 1 });
    try testing.expect(t.find(1).?.kind.leaf.tabs);
    try testing.expectEqual(t.find(1), t.find(3));
    try t.land(3, .{ .beside = .{ .target = 1, .side = .down } });
    try testing.expect(!t.find(1).?.kind.leaf.tabs);
    try testing.expect(!t.find(3).?.kind.leaf.tabs);
    try t.toggle(1);
    try t.land(3, .{ .join = 1 });
    t.remove(3);
    try testing.expect(t.find(1).?.kind.leaf.tabs);
}

test "すき間の隣と、等分" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    try t.insertBeside(2, 1, .right);
    try t.insertBeside(3, 1, .down);
    try t.insertBeside(4, 1, .right);
    const root = t.root.?;
    const item, const side = Tree(u32).besideGap(root);
    try testing.expectEqual(root, t.edge(item, side).?);
    const low = root.kind.split.a;
    const top, const down = Tree(u32).besideGap(low);
    try testing.expectEqual(low, t.edge(top, down).?);
    Tree(u32).setRatio(root, 0.2);
    Tree(u32).even(root);
    try testing.expectApproxEqAbs(@as(f32, 2.0 / 3.0), root.kind.split.ratio, 0.001);
    Tree(u32).setRatio(low, 0.8);
    Tree(u32).even(low);
    try testing.expectEqual(@as(f32, 0.5), low.kind.split.ratio);
}

test "閉じると隣が広がる" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try t.insert(2, 1);
    t.layout(area, 10);
    try t.insert(3, 2);
    t.remove(1);
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 1010), rectOf(&t, 2).w);
    t.remove(2);
    t.layout(area, 10);
    try testing.expectEqual(area, rectOf(&t, 3));
    t.remove(3);
    try testing.expect(t.root == null);
}

test "隣を方向で探す" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try t.insert(2, 1);
    t.layout(area, 10);
    try t.insert(3, 2);
    t.layout(area, 10);
    try testing.expectEqual(@as(?u32, 1), t.neighbor(3, .left));
    try testing.expectEqual(@as(?u32, 2), t.neighbor(3, .up));
    try testing.expectEqual(@as(?u32, null), t.neighbor(3, .right));
    try testing.expectEqual(@as(?u32, null), t.neighbor(1, .left));
}

test "動かす" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try t.insert(2, 1);
    t.layout(area, 10);
    try testing.expect(try t.move(1, .right));
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 510), rectOf(&t, 1).x);
    try testing.expect(!try t.move(1, .right));
    try testing.expect(try t.move(1, .down));
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 305), rectOf(&t, 1).y);
    try testing.expectEqual(@as(i32, 1010), rectOf(&t, 1).w);
}

test "矢印の向きに境目を動かす" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try t.insert(2, 1);
    t.layout(area, 10);
    t.nudge(1, .right, 101);
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 600), rectOf(&t, 1).w);
    t.nudge(2, .left, 101);
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 500), rectOf(&t, 1).w);
    t.nudge(2, .right, 101);
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 600), rectOf(&t, 1).w);
}

test "束に入れて、並べ替えて、出す" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try t.toggle(1);
    try t.insert(2, 1);
    try t.insert(3, 1);
    t.layout(area, 10);
    try testing.expectEqual(area, rectOf(&t, 1));
    try testing.expectEqual(@as(u32, 3), t.find(1).?.kind.leaf.active());
    try testing.expectEqual(@as(?u32, 2), t.beside(3, -1));
    try testing.expectEqual(@as(?u32, null), t.beside(3, 1));
    try testing.expect(try t.move(3, .left));
    try testing.expectEqualSlices(u32, &.{ 1, 3, 2 }, t.find(1).?.kind.leaf.items.items);
    try testing.expectEqual(@as(u32, 3), t.find(1).?.kind.leaf.active());
    try testing.expect(try t.move(3, .down));
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 305), rectOf(&t, 3).y);
    try testing.expectEqual(rectOf(&t, 1), rectOf(&t, 2));
    try testing.expect(try t.move(3, .up));
    t.layout(area, 10);
    try testing.expectEqual(area, rectOf(&t, 3));
    try testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, t.find(1).?.kind.leaf.items.items);
}

test "束を解くと並びに戻る" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    t.layout(area, 10);
    try t.toggle(1);
    try t.insert(2, 1);
    try t.insert(3, 1);
    try t.toggle(2);
    t.layout(area, 10);
    try testing.expectEqual(Rect{ .w = 500, .h = 600 }, rectOf(&t, 1));
    try testing.expectEqual(Rect{ .x = 510, .w = 500, .h = 295 }, rectOf(&t, 2));
    try testing.expectEqual(Rect{ .x = 510, .y = 305, .w = 500, .h = 295 }, rectOf(&t, 3));
}

test "束の中のものを閉じる" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    try t.toggle(1);
    try t.insert(2, 1);
    try t.insert(3, 1);
    t.activate(2);
    t.remove(1);
    try testing.expectEqual(@as(u32, 2), t.find(3).?.kind.leaf.active());
    t.remove(2);
    try testing.expectEqual(@as(u32, 3), t.find(3).?.kind.leaf.active());
    t.remove(3);
    try testing.expect(t.root == null);
}
