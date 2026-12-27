const std = @import("std");

pub const Order = struct {
    gpa: std.mem.Allocator,
    keys: std.ArrayList([]u8) = .empty,

    pub fn deinit(self: *Order) void {
        for (self.keys.items) |k| self.gpa.free(k);
        self.keys.deinit(self.gpa);
    }

    pub fn find(self: *const Order, key: []const u8) ?usize {
        for (self.keys.items, 0..) |k, i| if (std.mem.eql(u8, k, key)) return i;
        return null;
    }

    fn has(list: []const []const u8, key: []const u8) bool {
        for (list) |k| if (std.mem.eql(u8, k, key)) return true;
        return false;
    }

    fn put(self: *Order, at: usize, key: []const u8) void {
        const own = self.gpa.dupe(u8, key) catch return;
        self.keys.insert(self.gpa, at, own) catch self.gpa.free(own);
    }

    pub fn sync(self: *Order, pinned: []const []const u8, running: []const []const u8) void {
        var i: usize = 0;
        while (i < self.keys.items.len) {
            const k = self.keys.items[i];
            if (has(pinned, k) or has(running, k)) {
                i += 1;
                continue;
            }
            self.gpa.free(self.keys.orderedRemove(i));
        }
        var next: usize = 0;
        var after: usize = 0;
        for (self.keys.items, 0..) |k, slot| if (has(pinned, k)) {
            while (next < pinned.len and self.find(pinned[next]) == null) next += 1;
            if (next < pinned.len and !std.mem.eql(u8, k, pinned[next])) {
                const other = self.find(pinned[next]).?;
                std.mem.swap([]u8, &self.keys.items[slot], &self.keys.items[other]);
            }
            next += 1;
            after = slot + 1;
        };
        for (pinned, 0..) |k, n| if (self.find(k) == null) {
            const at = if (n == 0) 0 else if (self.find(pinned[n - 1])) |b| b + 1 else after;
            self.put(at, k);
        };
        for (running) |k| if (self.find(k) == null) self.put(self.keys.items.len, k);
    }

    pub fn move(self: *Order, key: []const u8, target: []const u8) bool {
        const from = self.find(key) orelse return false;
        const to = self.find(target) orelse return false;
        if (from == to) return false;
        const k = self.keys.orderedRemove(from);
        self.keys.insertAssumeCapacity(to, k);
        return true;
    }

    pub fn rename(self: *Order, from: []const u8, to: []const u8) void {
        if (std.mem.eql(u8, from, to) or self.find(to) != null) return;
        const at = self.find(from) orelse return;
        const own = self.gpa.dupe(u8, to) catch return;
        self.gpa.free(self.keys.items[at]);
        self.keys.items[at] = own;
    }
};

fn expectKeys(o: *const Order, want: []const u8) !void {
    var buf: [128]u8 = undefined;
    var n: usize = 0;
    for (o.keys.items) |k| {
        @memcpy(buf[n..][0..k.len], k);
        n += k.len;
    }
    try std.testing.expectEqualStrings(want, buf[0..n]);
}

test "pins first, then what opens" {
    var o: Order = .{ .gpa = std.testing.allocator };
    defer o.deinit();
    o.sync(&.{ "a", "b" }, &.{ "x", "a" });
    try expectKeys(&o, "abx");
    o.sync(&.{ "a", "b" }, &.{ "x", "y" });
    try expectKeys(&o, "abxy");
    try std.testing.expect(o.move("y", "a"));
    try expectKeys(&o, "yabx");
    try std.testing.expect(o.move("a", "x"));
    try expectKeys(&o, "ybxa");
    o.sync(&.{ "b", "a" }, &.{ "x", "y" });
    try expectKeys(&o, "ybxa");
    o.sync(&.{ "b", "a" }, &.{"y"});
    try expectKeys(&o, "yba");
}

test "the file wins over the order on screen" {
    var o: Order = .{ .gpa = std.testing.allocator };
    defer o.deinit();
    o.sync(&.{ "a", "b", "c" }, &.{"x"});
    _ = o.move("x", "b");
    try expectKeys(&o, "axbc");
    o.sync(&.{ "c", "a", "b" }, &.{"x"});
    try expectKeys(&o, "cxab");
    o.sync(&.{ "c", "d", "b" }, &.{"x"});
    try expectKeys(&o, "cdxb");
}

test "a new pin stays where it was" {
    var o: Order = .{ .gpa = std.testing.allocator };
    defer o.deinit();
    o.sync(&.{"a"}, &.{ "x", "y" });
    o.rename("x", "org.x");
    o.sync(&.{ "a", "org.x" }, &.{"y"});
    try expectKeys(&o, "aorg.xy");
}
