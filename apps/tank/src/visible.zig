const std = @import("std");

pub const Rect = struct {
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,

    pub fn empty(r: Rect) bool {
        return r.x0 >= r.x1 or r.y0 >= r.y1;
    }

    pub fn area(r: Rect) i64 {
        if (r.empty()) return 0;
        return @as(i64, r.x1 - r.x0) * @as(i64, r.y1 - r.y0);
    }
};

pub const max_pieces = 256;

pub const Region = struct {
    rects: [max_pieces]Rect = undefined,
    len: usize = 0,
    overflow: bool = false,

    pub fn init(screen: Rect) Region {
        var r: Region = .{};
        if (!screen.empty()) {
            r.rects[0] = screen;
            r.len = 1;
        }
        return r;
    }

    fn push(self: *Region, out: *[max_pieces]Rect, n: *usize, r: Rect) void {
        if (r.empty()) return;
        if (n.* == max_pieces) {
            self.overflow = true;
            return;
        }
        out[n.*] = r;
        n.* += 1;
    }

    pub fn subtract(self: *Region, cut: Rect) void {
        if (cut.empty() or self.overflow) return;
        var out: [max_pieces]Rect = undefined;
        var n: usize = 0;
        for (self.rects[0..self.len]) |r| {
            if (cut.x1 <= r.x0 or cut.x0 >= r.x1 or cut.y1 <= r.y0 or cut.y0 >= r.y1) {
                self.push(&out, &n, r);
                continue;
            }
            const my0 = @max(r.y0, cut.y0);
            const my1 = @min(r.y1, cut.y1);
            self.push(&out, &n, .{ .x0 = r.x0, .y0 = r.y0, .x1 = r.x1, .y1 = my0 });
            self.push(&out, &n, .{ .x0 = r.x0, .y0 = my1, .x1 = r.x1, .y1 = r.y1 });
            self.push(&out, &n, .{ .x0 = r.x0, .y0 = my0, .x1 = @max(r.x0, cut.x0), .y1 = my1 });
            self.push(&out, &n, .{ .x0 = @min(r.x1, cut.x1), .y0 = my0, .x1 = r.x1, .y1 = my1 });
        }
        if (self.overflow) return;
        @memcpy(self.rects[0..n], out[0..n]);
        self.len = n;
    }

    pub fn same(self: *const Region, other: *const Region) bool {
        if (self.overflow != other.overflow or self.len != other.len) return false;
        for (self.rects[0..self.len], other.rects[0..other.len]) |x, y| if (!std.meta.eql(x, y)) return false;
        return true;
    }

    pub fn area(self: *const Region) i64 {
        var a: i64 = 0;
        for (self.rects[0..self.len]) |r| a += r.area();
        return a;
    }

    pub fn reduce(self: *Region, max: usize) void {
        while (self.len > max and self.len > 1) {
            var best_i: usize = 0;
            var best_j: usize = 1;
            var best_cost: i64 = std.math.maxInt(i64);
            for (0..self.len) |i| {
                for (i + 1..self.len) |j| {
                    const u = join(self.rects[i], self.rects[j]);
                    const cost = u.area() - self.rects[i].area() - self.rects[j].area();
                    if (cost < best_cost) {
                        best_cost = cost;
                        best_i = i;
                        best_j = j;
                    }
                }
            }
            self.rects[best_i] = join(self.rects[best_i], self.rects[best_j]);
            self.rects[best_j] = self.rects[self.len - 1];
            self.len -= 1;
        }
    }

    pub fn bounds(self: *const Region) ?Rect {
        if (self.len == 0) return null;
        var b = self.rects[0];
        for (self.rects[1..self.len]) |r| {
            b.x0 = @min(b.x0, r.x0);
            b.y0 = @min(b.y0, r.y0);
            b.x1 = @max(b.x1, r.x1);
            b.y1 = @max(b.y1, r.y1);
        }
        return b;
    }
};

pub fn withoutGaps(screen: Rect, covers: []const Rect, from: Region, wide: i32) Region {
    var spots = Region.init(.{ .x0 = screen.x0, .y0 = screen.y0, .x1 = screen.x1 - wide, .y1 = screen.y1 - wide });
    for (covers) |r| spots.subtract(.{ .x0 = r.x0 - wide, .y0 = r.y0 - wide, .x1 = r.x1, .y1 = r.y1 });
    if (spots.overflow) return from;
    var gaps = Region.init(screen);
    for (covers) |r| gaps.subtract(r);
    for (spots.rects[0..spots.len]) |s| gaps.subtract(.{ .x0 = s.x0, .y0 = s.y0, .x1 = s.x1 + wide, .y1 = s.y1 + wide });
    if (gaps.overflow) return from;
    var out = from;
    for (gaps.rects[0..gaps.len]) |g| out.subtract(g);
    return if (out.overflow) from else out;
}

fn join(a: Rect, b: Rect) Rect {
    return .{ .x0 = @min(a.x0, b.x0), .y0 = @min(a.y0, b.y0), .x1 = @max(a.x1, b.x1), .y1 = @max(a.y1, b.y1) };
}

const test_screen: Rect = .{ .x0 = 0, .y0 = 0, .x1 = 1280, .y1 = 800 };

test "全部隠れると空になる" {
    var r = Region.init(test_screen);
    r.subtract(.{ .x0 = -10, .y0 = -10, .x1 = 2000, .y1 = 2000 });
    try std.testing.expectEqual(@as(usize, 0), r.len);
    try std.testing.expect(r.bounds() == null);
}

test "左半分を覆うと右半分が残る" {
    var r = Region.init(test_screen);
    r.subtract(.{ .x0 = 0, .y0 = 0, .x1 = 640, .y1 = 760 });
    try std.testing.expectEqual(@as(i64, 1280 * 800 - 640 * 760), r.area());
    try std.testing.expectEqual(Rect{ .x0 = 0, .y0 = 0, .x1 = 1280, .y1 = 800 }, r.bounds().?);
}

test "端だけ見える" {
    var r = Region.init(test_screen);
    r.subtract(.{ .x0 = 0, .y0 = 0, .x1 = 1200, .y1 = 800 });
    try std.testing.expectEqual(Rect{ .x0 = 1200, .y0 = 0, .x1 = 1280, .y1 = 800 }, r.bounds().?);
}

test "重なったウィンドウを2回引いても面積が合う" {
    var r = Region.init(test_screen);
    r.subtract(.{ .x0 = 100, .y0 = 100, .x1 = 500, .y1 = 500 });
    r.subtract(.{ .x0 = 300, .y0 = 300, .x1 = 700, .y1 = 700 });
    try std.testing.expectEqual(@as(i64, 1280 * 800 - (400 * 400 * 2 - 200 * 200)), r.area());
}

test "画面の外のウィンドウは何も変えない" {
    var r = Region.init(test_screen);
    r.subtract(.{ .x0 = 2000, .y0 = 0, .x1 = 2500, .y1 = 800 });
    try std.testing.expectEqual(@as(i64, 1280 * 800), r.area());
}

test "まとめても見えている所は全部覆う" {
    var r = Region.init(test_screen);
    var x: i32 = 0;
    while (x < 1280) : (x += 100) r.subtract(.{ .x0 = x, .y0 = 0, .x1 = x + 90, .y1 = 760 });
    const before = r;
    r.reduce(4);
    try std.testing.expect(r.len <= 4);
    for (before.rects[0..before.len]) |piece| {
        var covered = false;
        for (r.rects[0..r.len]) |big| {
            if (big.x0 <= piece.x0 and big.y0 <= piece.y0 and big.x1 >= piece.x1 and big.y1 >= piece.y1) covered = true;
        }
        try std.testing.expect(covered);
    }
}

test "上と下の細い部分は別々に残す" {
    var r = Region.init(test_screen);
    r.subtract(.{ .x0 = 0, .y0 = 30, .x1 = 1280, .y1 = 760 });
    r.reduce(8);
    try std.testing.expectEqual(@as(i64, 1280 * 30 + 1280 * 40), r.area());
}

fn holds(r: *const Region, x: i32, y: i32) bool {
    for (r.rects[0..r.len]) |a| if (x >= a.x0 and x < a.x1 and y >= a.y0 and y < a.y1) return true;
    return false;
}

test "ウィンドウの間と縁は外し、広い所は残す" {
    const all = Region.init(test_screen);
    const two = [_]Rect{ .{ .x0 = 8, .y0 = 8, .x1 = 600, .y1 = 792 }, .{ .x0 = 608, .y0 = 8, .x1 = 1272, .y1 = 792 } };
    const tiled = withoutGaps(test_screen, &two, all, 32);
    for ([_][2]i32{ .{ 604, 400 }, .{ 4, 400 }, .{ 700, 3 }, .{ 1276, 799 } }) |p| try std.testing.expect(!holds(&tiled, p[0], p[1]));
    for ([_][2]i32{ .{ 300, 400 }, .{ 900, 20 } }) |p| try std.testing.expect(holds(&tiled, p[0], p[1]));
    const half = withoutGaps(test_screen, two[0..1], all, 32);
    for ([_][2]i32{ .{ 604, 400 }, .{ 900, 3 }, .{ 1279, 799 } }) |p| try std.testing.expect(holds(&half, p[0], p[1]));
    try std.testing.expect(!holds(&half, 300, 3) and !holds(&half, 4, 400));
    const none = withoutGaps(test_screen, &.{}, all, 32);
    try std.testing.expectEqual(all.area(), none.area());
}
