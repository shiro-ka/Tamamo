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

pub const Shape = @import("tamamo_link").Shape;

pub fn Landing(comptime T: type) type {
    return union(enum) {
        beside: struct { target: T, side: Dir },
        join: T,
        swap: T,
        near: ?T,
        between: struct { before: T, after: T },
        edge: Dir,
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
                return std.mem.findScalar(T, g.items.items, item);
            }
        };

        pub const Node = struct {
            parent: ?*Node = null,
            rect: Rect = .{},
            share: f32 = 1,
            room: f32 = 1,
            kind: union(enum) {
                leaf: Group,
                split: Split,
            },
        };

        pub const Split = struct {
            axis: Axis,
            kids: std.ArrayList(*Node) = .empty,
            held: bool = false,

            fn at(s: *const Split, n: *const Node) usize {
                for (s.kids.items, 0..) |k, i| if (k == n) return i;
                unreachable;
            }

            fn sum(s: *const Split) f32 {
                var all: f32 = 0;
                for (s.kids.items) |k| all += k.share;
                return all;
            }
        };

        pub const Edge = struct {
            split: *Node,
            at: usize,

            pub fn pair(e: Edge) [2]*Node {
                return e.split.kind.split.kids.items[e.at..][0..2].*;
            }

            pub fn axis(e: Edge) Axis {
                return e.split.kind.split.axis;
            }

            pub fn length(e: Edge) i32 {
                const a, const b = e.pair();
                return @max(1, if (e.axis() == .row) b.rect.x + b.rect.w - a.rect.x else b.rect.y + b.rect.h - a.rect.y);
            }

            pub fn ratio(e: Edge) f32 {
                const s = &e.split.kind.split;
                if (s.held) {
                    for (s.kids.items) |k| k.share = k.room;
                    s.held = false;
                }
                const a, const b = e.pair();
                return a.share / (a.share + b.share);
            }

            pub fn set(e: Edge, to: f32) void {
                const a, const b = e.pair();
                const both = a.share + b.share;
                a.share = both * std.math.clamp(to, min_ratio, 1 - min_ratio);
                b.share = both - a.share;
            }

            pub fn even(e: Edge) void {
                for (e.split.kind.split.kids.items) |k| k.share = 1;
            }

            pub fn holder(e: Edge) struct { T, Dir } {
                var n = e.pair()[0];
                while (n.kind == .split) {
                    const s = &n.kind.split;
                    n = if (s.axis == e.axis()) s.kids.getLast() else s.kids.items[0];
                }
                return .{ n.kind.leaf.active(), if (e.axis() == .row) .right else .down };
            }

            pub fn place(e: Edge, gap: i32, thick: i32) Rect {
                const a = e.pair()[0].rect;
                const r = e.split.rect;
                const back = @divTrunc(thick - gap, 2);
                return switch (e.axis()) {
                    .row => .{ .x = a.x + a.w - back, .y = r.y, .w = thick, .h = r.h },
                    .column => .{ .x = r.x, .y = a.y + a.h - back, .w = r.w, .h = thick },
                };
            }

            pub fn landing(e: Edge, item: T) ?Landing(T) {
                const a, const b = e.pair();
                return .{ .between = .{ .before = someBut(a, item) orelse return null, .after = someBut(b, item) orelse return null } };
            }
        };

        fn someBut(n: *const Node, item: T) ?T {
            switch (n.kind) {
                .leaf => |g| for (g.items.items) |x| {
                    if (x != item) return x;
                },
                .split => |s| for (s.kids.items) |k| {
                    if (someBut(k, item)) |x| return x;
                },
            }
            return null;
        }

        gpa: std.mem.Allocator,
        root: ?*Node = null,
        whole: Rect = .{ .w = 1600, .h = 900 },
        needs: ?*const fn (*const Group) [2]i32 = null,
        half: ?Dir = null,

        pub fn deinit(self: *Self) void {
            if (self.root) |r| self.free(r);
            self.root = null;
        }

        fn free(self: *Self, n: *Node) void {
            switch (n.kind) {
                .leaf => |*g| g.items.deinit(self.gpa),
                .split => |*s| {
                    for (s.kids.items) |k| self.free(k);
                    s.kids.deinit(self.gpa);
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
                .split => |s| for (s.kids.items) |k| {
                    if (findIn(k, item)) |x| break x;
                } else null,
            };
        }

        pub fn copy(self: *const Self) !Self {
            var out: Self = .{ .gpa = self.gpa, .whole = self.whole, .needs = self.needs, .half = self.half };
            if (self.root) |r| out.root = try out.copyNode(r, null);
            return out;
        }

        fn copyNode(self: *Self, from: *const Node, parent: ?*Node) !*Node {
            const n = try self.gpa.create(Node);
            errdefer self.gpa.destroy(n);
            n.* = .{ .parent = parent, .rect = from.rect, .share = from.share, .kind = undefined };
            switch (from.kind) {
                .leaf => |g| n.kind = .{ .leaf = .{ .items = try g.items.clone(self.gpa), .at = g.at, .tabs = g.tabs, .loose = g.loose } },
                .split => |s| {
                    n.kind = .{ .split = .{ .axis = s.axis, .kids = try .initCapacity(self.gpa, s.kids.items.len) } };
                    const kids = &n.kind.split.kids;
                    errdefer {
                        for (kids.items) |k| self.free(k);
                        kids.deinit(self.gpa);
                    }
                    for (s.kids.items) |k| kids.appendAssumeCapacity(try self.copyNode(k, n));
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
                .between => |b| try self.insertBetween(item, b.before, b.after),
                .edge => |side| try self.insertEdge(item, side),
            }
        }

        fn insertBetween(self: *Self, item: T, before: T, after: T) !void {
            var n = self.find(after) orelse return self.insert(item, null);
            const p = while (n.parent) |p| : (n = p) {
                if (findIn(p, before) != null) break p;
            } else return self.insertBeside(item, after, .left);
            const s = &p.kind.split;
            try self.addKid(p, s.at(n), item, s.sum() / @as(f32, @floatFromInt(s.kids.items.len)));
        }

        fn insertEdge(self: *Self, item: T, side: Dir) !void {
            const r = self.root orelse {
                try self.insert(item, null);
                self.half = side;
                return;
            };
            if (r.kind == .leaf or r.kind.split.axis != side.axis()) return self.wrap(r, item, side);
            const s = &r.kind.split;
            try self.addKid(r, if (side.after()) s.kids.items.len else 0, item, s.sum() / @as(f32, @floatFromInt(s.kids.items.len)));
        }

        fn addKid(self: *Self, p: *Node, at: usize, item: T, share: f32) !void {
            const s = &p.kind.split;
            try s.kids.ensureUnusedCapacity(self.gpa, 1);
            const leaf = try self.newLeaf(p, item);
            leaf.share = share;
            s.kids.insertAssumeCapacity(at, leaf);
            self.place(p, p.rect, 0);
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
                self.half = null;
                return;
            };
            if (n.kind == .leaf and n.kind.leaf.tabs) return self.joinNode(n, item);
            if (self.half) |side| return self.splitNode(n, item, side.opposite());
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
            if (n.parent) |p| if (p.kind.split.axis == side.axis()) {
                const i = p.kind.split.at(n);
                const half = n.share / 2;
                try self.addKid(p, if (side.after()) i + 1 else i, item, half);
                n.share = half;
                return self.place(p, p.rect, 0);
            };
            try self.wrap(n, item, side);
        }

        fn wrap(self: *Self, n: *Node, item: T, side: Dir) !void {
            const split = try self.gpa.create(Node);
            errdefer self.gpa.destroy(split);
            split.* = .{ .parent = n.parent, .rect = n.rect, .share = n.share, .kind = .{ .split = .{ .axis = side.axis() } } };
            const kids = &split.kind.split.kids;
            try kids.ensureTotalCapacity(self.gpa, 2);
            errdefer kids.deinit(self.gpa);
            const leaf = try self.newLeaf(split, item);
            kids.appendSliceAssumeCapacity(if (side.after()) &.{ n, leaf } else &.{ leaf, n });
            self.replace(n, split);
            n.parent = split;
            n.share = 1;
            if (split.parent == null) {
                split.rect = self.whole;
                self.half = null;
            }
            self.place(split, split.rect, 0);
        }

        fn replace(self: *Self, old: *Node, new: *Node) void {
            if (old.parent) |p| p.kind.split.kids.items[p.kind.split.at(old)] = new else self.root = new;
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
                self.half = null;
                return;
            };
            const s = &p.kind.split;
            _ = s.kids.orderedRemove(s.at(n));
            if (s.kids.items.len > 1) return;
            const last = s.kids.items[0];
            last.share = p.share;
            self.replace(p, last);
            s.kids.deinit(self.gpa);
            self.gpa.destroy(p);
            self.melt(last);
        }

        fn melt(self: *Self, n: *Node) void {
            const p = n.parent orelse return;
            if (n.kind == .leaf or n.kind.split.axis != p.kind.split.axis) return;
            const s = &p.kind.split;
            const inner = &n.kind.split;
            s.kids.ensureUnusedCapacity(self.gpa, inner.kids.items.len) catch return;
            const i = s.at(n);
            const scale = n.share / inner.sum();
            for (inner.kids.items) |k| {
                k.parent = p;
                k.share *= scale;
            }
            _ = s.kids.orderedRemove(i);
            s.kids.insertSliceAssumeCapacity(i, inner.kids.items);
            inner.kids.deinit(self.gpa);
            self.gpa.destroy(n);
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
            const r = self.root orelse return;
            self.place(r, if (r.kind == .leaf) if (self.half) |side| part(whole, side, gap, self.need(r, gap)) else whole else whole, gap);
        }

        fn part(r: Rect, side: Dir, gap: i32, needs: [2]i32) Rect {
            const w = @min(r.w, @max(1, @divTrunc(r.w - gap, 2), needs[0]));
            const h = @min(r.h, @max(1, @divTrunc(r.h - gap, 2), needs[1]));
            return switch (side) {
                .left => .{ .x = r.x, .y = r.y, .w = w, .h = r.h },
                .right => .{ .x = r.x + r.w - w, .y = r.y, .w = w, .h = r.h },
                .up => .{ .x = r.x, .y = r.y, .w = r.w, .h = h },
                .down => .{ .x = r.x, .y = r.y + r.h - h, .w = r.w, .h = h },
            };
        }

        pub fn alone(self: *const Self, item: T) bool {
            return someBut(self.root orelse return true, item) == null;
        }

        fn need(self: *const Self, n: *const Node, gap: i32) [2]i32 {
            const ask = self.needs orelse return .{ 0, 0 };
            switch (n.kind) {
                .leaf => |*g| return ask(g),
                .split => |s| {
                    const along: usize = @backingInt(s.axis);
                    var out = [2]i32{ 0, 0 };
                    out[along] = gap * (@as(i32, @intCast(s.kids.items.len)) - 1);
                    for (s.kids.items) |k| {
                        const x = self.need(k, gap);
                        out[along] += x[along];
                        out[1 - along] = @max(out[1 - along], x[1 - along]);
                    }
                    return out;
                },
            }
        }

        fn divide(self: *const Self, s: *Split, total: f32, gap: i32) void {
            const along: usize = @backingInt(s.axis);
            s.held = false;
            for (s.kids.items) |k| k.room = k.share * total / s.sum();
            var least: f32 = 0;
            for (s.kids.items) |k| least += @floatFromInt(self.need(k, gap)[along]);
            if (least == 0 or least > total) return;
            for (s.kids.items) |_| {
                var free_room = total;
                var free_share: f32 = 0;
                var short = false;
                for (s.kids.items) |k| {
                    const low: f32 = @floatFromInt(self.need(k, gap)[along]);
                    if (k.room <= low and low > 0) {
                        short = short or k.room < low;
                        k.room = low;
                        free_room -= low;
                    } else free_share += k.share;
                }
                if (!short) return;
                s.held = true;
                for (s.kids.items) |k| {
                    const low: f32 = @floatFromInt(self.need(k, gap)[along]);
                    if (low == 0 or k.room != low) k.room = k.share * free_room / free_share;
                }
            }
        }

        fn place(self: *const Self, n: *Node, r: Rect, gap: i32) void {
            n.rect = r;
            const s = switch (n.kind) {
                .leaf => return,
                .split => |*s| s,
            };
            const k: i32 = @intCast(s.kids.items.len);
            const total: f32 = @floatFromInt(@max(k, (if (s.axis == .row) r.w else r.h) - gap * (k - 1)));
            self.divide(s, total, gap);
            var before: f32 = 0;
            var from: i32 = 0;
            for (s.kids.items, 0..) |kid, i| {
                before += kid.room;
                const to: i32 = @round(before);
                const size = @max(1, to - from);
                const at = from + gap * @as(i32, @intCast(i));
                self.place(kid, if (s.axis == .row) .{ .x = r.x + at, .y = r.y, .w = size, .h = r.h } else .{ .x = r.x, .y = r.y + at, .w = r.w, .h = size }, gap);
                from = to;
            }
        }

        pub fn gapAt(self: *const Self, x: i32, y: i32, gap: i32, reach: i32) ?Edge {
            return gapIn(self.root orelse return null, x, y, gap, 2 * reach);
        }

        fn gapIn(n: *Node, x: i32, y: i32, gap: i32, thick: i32) ?Edge {
            if (n.kind == .leaf or !n.rect.contains(x, y)) return null;
            const kids = n.kind.split.kids.items;
            for (0..kids.len - 1) |i| {
                const e: Edge = .{ .split = n, .at = i };
                if (e.place(gap, thick).contains(x, y)) return e;
            }
            return for (kids) |k| {
                if (gapIn(k, x, y, gap, thick)) |e| break e;
            } else null;
        }

        pub fn edgeAt(self: *const Self, x: i32, y: i32, reach: i32, item: T) ?Dir {
            const r = self.whole;
            const far = [_]i32{ x - r.x, r.x + r.w - 1 - x, y - r.y, r.y + r.h - 1 - y };
            const at = std.mem.findMin(i32, &far);
            if (far[at] >= reach) return null;
            const side = ([_]Dir{ .left, .right, .up, .down })[at];
            if (self.alone(item)) return if (side == .up and far[at] > 1) null else side;
            const root = self.root.?;
            if (root.kind == .split and root.kind.split.axis == side.axis()) {
                const kids = root.kind.split.kids.items;
                if (someBut(if (side.after()) kids[kids.len - 1] else kids[0], item) == null) return null;
            }
            return side;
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
                .split => |s| for (s.kids.items) |k| search(k, from, own, dir, best, best_score),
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
            try self.insertEdge(item, dir);
            self.find(item).?.kind.leaf.tabs = tabs;
            return true;
        }

        pub fn arrange(self: *Self, shape: Shape, first: ?T) !void {
            var all: std.ArrayList(T) = .empty;
            defer all.deinit(self.gpa);
            try self.gather(self.root orelse return, &all);
            const items = all.items;
            var out: Self = .{ .gpa = self.gpa, .whole = self.whole, .needs = self.needs };
            errdefer out.deinit();
            if (shape == .main) {
                const at = if (first) |f| std.mem.findScalar(T, items, f) orelse 0 else 0;
                std.mem.rotate(T, items[0 .. at + 1], at);
                try out.insert(items[0], null);
                for (items[1..], 1..) |x, i| if (i == 1) try out.insertEdge(x, .right) else try out.insertBeside(x, items[i - 1], .down);
                if (items.len > 2) out.edge(items[1], .down).?.even();
                if (items.len > 1) {
                    out.root.?.kind.split.kids.items[0].share = 3;
                    out.root.?.kind.split.kids.items[1].share = 2;
                }
            } else {
                const places: usize = switch (shape) {
                    .two => 2,
                    .three => 3,
                    else => 4,
                };
                for (items, 0..) |x, i| {
                    if (i == 0) try out.insert(x, null) else if (i >= places) try out.land(x, .{ .join = items[places - 1] }) else if (shape != .four or i == 1) try out.insertEdge(x, .right) else if (i == 2) try out.insertEdge(x, .down) else try out.insertBeside(x, items[2], .right);
                }
            }
            self.deinit();
            self.root = out.root;
            self.half = null;
        }

        pub fn biggest(self: *const Self) ?*Node {
            var best: ?*Node = null;
            if (self.root) |r| bigger(r, &best);
            return best;
        }

        fn bigger(n: *Node, best: *?*Node) void {
            switch (n.kind) {
                .leaf => if (best.* == null or areaOf(n) > areaOf(best.*.?)) {
                    best.* = n;
                },
                .split => |s| for (s.kids.items) |k| bigger(k, best),
            }
        }

        fn areaOf(n: *const Node) i64 {
            return @as(i64, n.rect.w) * n.rect.h;
        }

        pub fn gather(self: *const Self, n: *const Node, out: *std.ArrayList(T)) !void {
            switch (n.kind) {
                .leaf => |g| try out.appendSlice(self.gpa, g.items.items),
                .split => |s| for (s.kids.items) |k| try self.gather(k, out),
            }
        }

        pub fn turn(self: *Self, item: T) void {
            const p = (self.find(item) orelse return).parent orelse return;
            const s = &p.kind.split;
            s.axis = if (s.axis == .row) .column else .row;
        }

        pub fn edge(self: *const Self, item: T, side: Dir) ?Edge {
            var n = self.find(item) orelse return null;
            while (n.parent) |p| : (n = p) {
                const s = &p.kind.split;
                if (s.axis != side.axis()) continue;
                const i = s.at(n);
                if (side.after() and i + 1 < s.kids.items.len) return .{ .split = p, .at = i };
                if (!side.after() and i > 0) return .{ .split = p, .at = i - 1 };
            }
            return null;
        }

        pub fn nudge(self: *Self, item: T, dir: Dir, amount: i32) void {
            const e = self.edge(item, dir) orelse self.edge(item, dir.opposite()) orelse return;
            const delta = @as(f32, @floatFromInt(amount)) / @as(f32, @floatFromInt(e.length()));
            e.set(e.ratio() + if (dir.after()) delta else -delta);
        }
    };
}

const testing = std.testing;
const area: Rect = .{ .w = 1010, .h = 600 };

fn rectOf(t: anytype, item: u32) Rect {
    return t.find(item).?.rect;
}

test "1枚だけのとき、端に落とすと半分になり、次の1枚は空いたほうに入る" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    t.layout(area, 10);
    for ([_]struct { [2]i32, Dir, Rect, Rect }{
        .{ .{ 3, 300 }, .left, .{ .w = 500, .h = 600 }, .{ .x = 510, .w = 500, .h = 600 } },
        .{ .{ 1050, 300 }, .right, .{ .x = 510, .w = 500, .h = 600 }, .{ .w = 500, .h = 600 } },
        .{ .{ 500, -5 }, .up, .{ .w = 1010, .h = 295 }, .{ .y = 305, .w = 1010, .h = 295 } },
        .{ .{ 500, 598 }, .down, .{ .y = 305, .w = 1010, .h = 295 }, .{ .w = 1010, .h = 295 } },
    }) |c| {
        try t.insert(1, null);
        t.layout(area, 10);
        try testing.expectEqual(area, rectOf(&t, 1));
        try testing.expectEqual(c[1], t.edgeAt(c[0][0], c[0][1], 16, 1).?);
        try t.land(1, .{ .edge = c[1] });
        t.layout(area, 10);
        try testing.expectEqual(c[2], rectOf(&t, 1));
        var seen = try t.copy();
        defer seen.deinit();
        try seen.land(1, .{ .near = null });
        seen.layout(area, 10);
        try testing.expectEqual(area, rectOf(&seen, 1));
        try t.insert(2, 1);
        t.layout(area, 10);
        try testing.expectEqual(c[2], rectOf(&t, 1));
        try testing.expectEqual(c[3], rectOf(&t, 2));
        t.remove(2);
        t.layout(area, 10);
        try testing.expectEqual(area, rectOf(&t, 1));
        t.remove(1);
    }
    try testing.expectEqual(null, t.edgeAt(500, 12, 16, 1));
    try testing.expectEqual(null, t.edgeAt(500, 300, 16, 1));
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

fn check(n: anytype, parent: @TypeOf(n.parent)) !usize {
    try testing.expectEqual(parent, n.parent);
    try testing.expect(n.share > 0);
    if (n.kind == .leaf) return n.kind.leaf.items.items.len;
    try testing.expect(n.kind.split.kids.items.len > 1);
    var count: usize = 0;
    for (n.kind.split.kids.items) |k| count += try check(k, n);
    return count;
}

test "3つ並べて、間に入れて、閉じる" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    try t.insertBeside(2, 1, .right);
    try t.insertBeside(3, 2, .down);
    t.layout(.{ .w = 920, .h = 610 }, 10);
    const e = t.gapAt(460, 100, 10, 16).?;
    try testing.expectEqual(@as(?Landing(u32), null), e.landing(1));
    try t.land(3, e.landing(3).?);
    t.layout(t.whole, 10);
    try testing.expectEqual(Rect{ .w = 300, .h = 610 }, rectOf(&t, 1));
    try testing.expectEqual(Rect{ .x = 310, .w = 300, .h = 610 }, rectOf(&t, 3));
    try testing.expectEqual(Rect{ .x = 620, .w = 300, .h = 610 }, rectOf(&t, 2));
    t.nudge(1, .right, 61);
    t.layout(t.whole, 10);
    try testing.expectEqual(@as(i32, 360), rectOf(&t, 1).w);
    try testing.expectEqual(Rect{ .x = 620, .w = 300, .h = 610 }, rectOf(&t, 2));
    t.edge(3, .right).?.even();
    t.remove(3);
    t.layout(t.whole, 10);
    try testing.expectEqual(rectOf(&t, 1).w, rectOf(&t, 2).w);
}

test "画面の端に落とす" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.insert(1, null);
    try t.insertBeside(2, 1, .right);
    try t.insertBeside(3, 2, .down);
    t.layout(.{ .w = 1010, .h = 610 }, 10);
    try testing.expectEqual(@as(?Dir, .down), t.edgeAt(400, 640, 16, 3));
    try testing.expectEqual(@as(?Dir, null), t.edgeAt(3, 300, 16, 1));
    try testing.expectEqual(@as(?Dir, null), t.edgeAt(400, 500, 16, 3));
    try t.land(3, .{ .edge = .down });
    t.layout(t.whole, 10);
    try testing.expectEqual(Rect{ .y = 310, .w = 1010, .h = 300 }, rectOf(&t, 3));
    try testing.expectEqual(Rect{ .w = 500, .h = 300 }, rectOf(&t, 1));
    try t.land(3, .{ .edge = .left });
    t.layout(.{ .w = 920, .h = 610 }, 10);
    try testing.expectEqual(Rect{ .w = 300, .h = 610 }, rectOf(&t, 3));
    try testing.expectEqual(Rect{ .x = 310, .w = 300, .h = 610 }, rectOf(&t, 1));
}

test "並べ方を選ぶ" {
    var t: Tree(u32) = .{ .gpa = testing.allocator };
    defer t.deinit();
    for (1..6) |i| try t.insert(@intCast(i), if (i > 1) @intCast(i - 1) else null);
    const whole: Rect = .{ .w = 920, .h = 610 };
    try t.arrange(.four, 1);
    t.layout(whole, 10);
    try testing.expectEqual(Rect{ .w = 455, .h = 300 }, rectOf(&t, 1));
    try testing.expectEqual(Rect{ .x = 465, .y = 310, .w = 455, .h = 300 }, rectOf(&t, 4));
    try testing.expectEqual(t.find(4), t.find(5));
    try testing.expect(t.find(4).?.kind.leaf.tabs);
    try t.arrange(.three, null);
    t.layout(whole, 10);
    for ([_]u32{ 1, 2, 3 }, 0..) |x, i| try testing.expectEqual(Rect{ .x = @intCast(310 * i), .w = 300, .h = 610 }, rectOf(&t, x));
    try testing.expectEqual(@as(usize, 3), t.find(3).?.kind.leaf.items.items.len);
    try t.arrange(.main, 4);
    t.layout(whole, 10);
    try testing.expectEqual(Rect{ .w = 546, .h = 610 }, rectOf(&t, 4));
    for ([_]u32{ 1, 2, 3, 5 }) |x| try testing.expect(rectOf(&t, x).w == 364 and rectOf(&t, x).h >= 144);
    for ([_]u32{ 1, 2, 3 }) |x| t.remove(x);
    try t.arrange(.two, null);
    t.layout(whole, 10);
    try testing.expectEqual(Rect{ .w = 455, .h = 610 }, rectOf(&t, 4));
    try testing.expect(!t.find(5).?.kind.leaf.tabs);
    t.remove(4);
    for ([_]Shape{ .two, .main, .three, .four }) |s| {
        try t.arrange(s, 9);
        t.layout(whole, 10);
        try testing.expectEqual(whole, rectOf(&t, 5));
    }
}

test "でたらめに動かしても、木が壊れない" {
    var rng: std.Random.DefaultPrng = .init(7);
    const rand = rng.random();
    for (0..40) |_| {
        var t: Tree(u32) = .{ .gpa = testing.allocator };
        defer t.deinit();
        var here: [9]bool = @splat(false);
        for (0..200) |_| {
            const x = rand.uintLessThan(u32, 9);
            const y = rand.uintLessThan(u32, 9);
            if (!here[x]) {
                try t.insert(x, if (here[y]) y else null);
                here[x] = true;
            } else switch (rand.uintLessThan(u8, 10)) {
                0 => {
                    t.remove(x);
                    here[x] = false;
                },
                1 => _ = try t.move(x, rand.enumValue(Dir)),
                2 => try t.toggle(x),
                8 => try t.arrange(rand.enumValue(Shape), x),
                3 => t.turn(x),
                4 => t.nudge(x, rand.enumValue(Dir), 300),
                5 => if (t.edgeAt(rand.uintLessThan(u16, 1010), rand.uintLessThan(u16, 600), 90, x)) |d| try t.land(x, .{ .edge = d }),
                6, 7 => if (t.gapAt(rand.uintLessThan(u16, 1010), rand.uintLessThan(u16, 600), 10, 90)) |e| if (e.landing(x)) |how| try t.land(x, how),
                else => if (x != y and here[y]) try t.land(x, if (rand.boolean()) .{ .join = y } else .{ .beside = .{ .target = y, .side = rand.enumValue(Dir) } }),
            }
            t.layout(area, 10);
            var all: usize = 0;
            for (here, 0..) |on, i| {
                try testing.expectEqual(on, t.find(@intCast(i)) != null);
                all += @intFromBool(on);
            }
            if (t.root) |root| try testing.expectEqual(all, try check(root, null)) else try testing.expectEqual(0, all);
            var c = try t.copy();
            defer c.deinit();
            for (here, 0..) |on, i| if (on) try testing.expectEqual(rectOf(&t, @intCast(i)), rectOf(&c, @intCast(i)));
        }
    }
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

fn testNeeds(g: *const Tree(u32).Group) [2]i32 {
    return .{ if (g.active() == 1) 640 else 100, 100 };
}

test "それより細くならないものがあるときは、隣が縮む" {
    var t: Tree(u32) = .{ .gpa = testing.allocator, .needs = &testNeeds };
    defer t.deinit();
    try t.insert(1, null);
    try t.insert(2, 1);
    t.layout(area, 10);
    try testing.expectEqual(Rect{ .w = 640, .h = 600 }, rectOf(&t, 1));
    try testing.expectEqual(Rect{ .x = 650, .w = 360, .h = 600 }, rectOf(&t, 2));

    const wide: Rect = .{ .w = 2010, .h = 600 };
    t.layout(wide, 10);
    try testing.expectEqual(@as(i32, 1000), rectOf(&t, 1).w);
    t.layout(area, 10);
    const e = t.edge(1, .right).?;
    e.set(e.ratio() + 0.1);
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 740), rectOf(&t, 1).w);
    e.set(0.1);
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 640), rectOf(&t, 1).w);
    e.set(0.99);
    t.layout(area, 10);
    try testing.expectEqual(@as(i32, 100), rectOf(&t, 2).w);

    t.layout(.{ .w = 610, .h = 600 }, 10);
    try testing.expectEqual(@as(i32, 610), rectOf(&t, 2).x + rectOf(&t, 2).w);
    try testing.expect(rectOf(&t, 1).w < 640);
}

test "半分でも、アプリの最小サイズより細くならない" {
    var t: Tree(u32) = .{ .gpa = testing.allocator, .needs = &testNeeds };
    defer t.deinit();
    try t.insertEdge(1, .right);
    t.layout(area, 10);
    try testing.expectEqual(Rect{ .x = 370, .w = 640, .h = 600 }, rectOf(&t, 1));
    t.layout(.{ .w = 2010, .h = 600 }, 10);
    try testing.expectEqual(Rect{ .x = 1010, .w = 1000, .h = 600 }, rectOf(&t, 1));
    t.layout(.{ .w = 500, .h = 600 }, 10);
    try testing.expectEqual(Rect{ .w = 500, .h = 600 }, rectOf(&t, 1));
}
