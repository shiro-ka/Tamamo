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

    fn axis(d: Dir) Axis {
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

pub fn Tree(comptime T: type) type {
    return struct {
        const Self = @This();

        pub const Node = struct {
            parent: ?*Node = null,
            rect: Rect = .{},
            kind: union(enum) {
                leaf: T,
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
                .leaf => {},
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
                .leaf => |v| if (v == item) n else null,
                .split => |s| findIn(s.a, item) orelse findIn(s.b, item),
            };
        }

        pub fn first(self: *const Self) ?T {
            var n = self.root orelse return null;
            while (n.kind == .split) n = n.kind.split.a;
            return n.kind.leaf;
        }

        pub fn insert(self: *Self, item: T, near: ?T) !void {
            const at = if (near) |t| self.find(t) else null;
            const n = at orelse self.root orelse {
                const leaf = try self.gpa.create(Node);
                leaf.* = .{ .rect = self.whole, .kind = .{ .leaf = item } };
                self.root = leaf;
                return;
            };
            try self.splitNode(n, item, if (n.rect.h > n.rect.w) .down else .right);
        }

        pub fn insertBeside(self: *Self, item: T, target: T, side: Dir) !void {
            try self.splitNode(self.find(target) orelse return self.insert(item, null), item, side);
        }

        fn splitNode(self: *Self, n: *Node, item: T, side: Dir) !void {
            const leaf = try self.gpa.create(Node);
            errdefer self.gpa.destroy(leaf);
            const split = try self.gpa.create(Node);
            leaf.* = .{ .parent = split, .kind = .{ .leaf = item } };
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
            defer self.gpa.destroy(n);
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
            const a = self.find(x) orelse return;
            const b = self.find(y) orelse return;
            a.kind.leaf = y;
            b.kind.leaf = x;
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
            const from = (self.find(item) orelse return null).rect;
            var best: ?*Node = null;
            var best_score: i64 = 0;
            search(self.root.?, from, item, dir, &best, &best_score);
            return if (best) |b| b.kind.leaf else null;
        }

        fn search(n: *Node, from: Rect, item: T, dir: Dir, best: *?*Node, best_score: *i64) void {
            switch (n.kind) {
                .split => |s| {
                    search(s.a, from, item, dir, best, best_score);
                    search(s.b, from, item, dir, best, best_score);
                },
                .leaf => |v| {
                    if (v == item) return;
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
            const next = self.neighbor(item, dir) orelse return self.moveOut(item, dir);
            const a = self.find(item).?;
            const b = self.find(next).?;
            if (a.parent == b.parent) {
                self.swap(item, next);
                return true;
            }
            self.remove(item);
            try self.insertBeside(item, next, dir.opposite());
            return true;
        }

        fn moveOut(self: *Self, item: T, dir: Dir) !bool {
            const n = self.find(item) orelse return false;
            const p = n.parent orelse return false;
            if (p.kind.split.axis == dir.axis() and p.parent == null) return false;
            self.remove(item);
            try self.splitNode(self.root.?, item, dir);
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
