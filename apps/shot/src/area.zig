const std = @import("std");

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn contains(r: Rect, x: f32, y: f32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }

    pub fn meet(a: Rect, b: Rect) ?Rect {
        const x = @max(a.x, b.x);
        const y = @max(a.y, b.y);
        const w = @min(a.x + a.w, b.x + b.w) - x;
        const h = @min(a.y + a.h, b.y + b.h) - y;
        return if (w > 0 and h > 0) .{ .x = x, .y = y, .w = w, .h = h } else null;
    }

    pub fn between(ax: f32, ay: f32, bx: f32, by: f32) Rect {
        return .{ .x = @min(ax, bx), .y = @min(ay, by), .w = @abs(ax - bx), .h = @abs(ay - by) };
    }
};

pub const Grab = struct {
    side: [2]i2,
    from: [2]f32,
    was: Rect,

    pub fn moved(g: Grab, x: f32, y: f32, all: Rect) Rect {
        const dx = x - g.from[0];
        const dy = y - g.from[1];
        if (g.side[0] == 0 and g.side[1] == 0) return .{
            .x = std.math.clamp(g.was.x + dx, all.x, @max(all.x, all.x + all.w - g.was.w)),
            .y = std.math.clamp(g.was.y + dy, all.y, @max(all.y, all.y + all.h - g.was.h)),
            .w = g.was.w,
            .h = g.was.h,
        };
        const across = line(g.was.x, g.was.w, g.side[0], dx);
        const down = line(g.was.y, g.was.h, g.side[1], dy);
        const r: Rect = .{ .x = across[0], .y = down[0], .w = across[1], .h = down[1] };
        return r.meet(all) orelse g.was;
    }

    fn line(at: f32, len: f32, side: i2, d: f32) [2]f32 {
        if (side == 0) return .{ at, len };
        const fixed = if (side < 0) at + len else at;
        const free = (if (side < 0) at else at + len) + d;
        return .{ @min(fixed, free), @max(1, @abs(free - fixed)) };
    }
};

pub fn sideAt(r: Rect, x: f32, y: f32, reach: f32) ?[2]i2 {
    if (r.w < 1 or r.h < 1) return null;
    if (x < r.x - reach or y < r.y - reach or x > r.x + r.w + reach or y > r.y + r.h + reach) return null;
    const near = struct {
        fn near(v: f32, at: f32, len: f32, far: f32) i2 {
            const a = @abs(v - at);
            const b = @abs(v - at - len);
            if (a <= far and a <= b) return -1;
            return if (b <= far) 1 else 0;
        }
    }.near;
    return .{ near(x, r.x, r.w, reach), near(y, r.y, r.h, reach) };
}

pub const Picture = struct {
    place: Rect,
    w: usize,
    h: usize,
    pixels: []const [4]u8,

    pub fn scale(p: Picture) f32 {
        return @as(f32, @floatFromInt(p.w)) / p.place.w;
    }
};

pub const Cut = struct { w: usize, h: usize, pixels: [][4]u8 };

pub fn cut(gpa: std.mem.Allocator, all: []const Picture, r: Rect) !Cut {
    var scale: f32 = 0;
    for (all) |p| if (p.place.meet(r) != null) {
        scale = @max(scale, p.scale());
    };
    if (scale == 0) return error.Empty;
    const w: usize = @intFromFloat(@max(1, @round((r.x + r.w) * scale) - @round(r.x * scale)));
    const h: usize = @intFromFloat(@max(1, @round((r.y + r.h) * scale) - @round(r.y * scale)));
    const out = try gpa.alloc([4]u8, w * h);
    @memset(out, .{ 0, 0, 0, 0 });
    for (all) |p| {
        if (p.place.meet(r) == null) continue;
        const k = p.scale() / scale;
        const left = (@round(r.x * scale) - @round(p.place.x * scale));
        const top = (@round(r.y * scale) - @round(p.place.y * scale));
        for (0..h) |row| {
            const sy = @floor((top + @as(f32, @floatFromInt(row)) + 0.5) * k);
            if (sy < 0 or sy >= @as(f32, @floatFromInt(p.h))) continue;
            const from = @as(usize, @intFromFloat(sy)) * p.w;
            for (0..w) |col| {
                const sx = @floor((left + @as(f32, @floatFromInt(col)) + 0.5) * k);
                if (sx < 0 or sx >= @as(f32, @floatFromInt(p.w))) continue;
                out[row * w + col] = p.pixels[from + @as(usize, @intFromFloat(sx))];
            }
        }
    }
    return .{ .w = w, .h = h, .pixels = out };
}

test "grabbing an edge moves only that edge" {
    const t = std.testing;
    const all: Rect = .{ .w = 1000, .h = 800 };
    const r: Rect = .{ .x = 100, .y = 100, .w = 200, .h = 100 };
    try t.expectEqual([2]i2{ -1, -1 }, sideAt(r, 98, 103, 8).?);
    try t.expectEqual([2]i2{ 1, 0 }, sideAt(r, 301, 150, 8).?);
    try t.expectEqual([2]i2{ 0, 0 }, sideAt(r, 200, 150, 8).?);
    try t.expectEqual(null, sideAt(r, 400, 150, 8));
    const right: Grab = .{ .side = .{ 1, 0 }, .from = .{ 300, 150 }, .was = r };
    try t.expectEqual(Rect{ .x = 100, .y = 100, .w = 250, .h = 100 }, right.moved(350, 170, all));
    try t.expectEqual(Rect{ .x = 50, .y = 100, .w = 50, .h = 100 }, right.moved(50, 150, all));
    const whole: Grab = .{ .side = .{ 0, 0 }, .from = .{ 200, 150 }, .was = r };
    try t.expectEqual(Rect{ .x = 800, .y = 0, .w = 200, .h = 100 }, whole.moved(5000, -90, all));
}

test "a cut keeps every pixel of one screen" {
    const t = std.testing;
    var px: [16][4]u8 = undefined;
    for (&px, 0..) |*p, i| p.* = .{ @intCast(i), 0, 0, 255 };
    const one = [_]Picture{.{ .place = .{ .x = 10, .y = 0, .w = 2, .h = 2 }, .w = 4, .h = 4, .pixels = &px }};
    const c = try cut(t.allocator, &one, .{ .x = 10.5, .y = 0.5, .w = 1, .h = 1 });
    defer t.allocator.free(c.pixels);
    try t.expectEqual(2, c.w);
    try t.expectEqual(5, c.pixels[0][0]);
    try t.expectEqual(10, c.pixels[3][0]);
}

test "a cut over two screens takes the finer scale" {
    const t = std.testing;
    const a: [4][4]u8 = @splat(.{ 1, 0, 0, 255 });
    const b: [16][4]u8 = @splat(.{ 2, 0, 0, 255 });
    const two = [_]Picture{
        .{ .place = .{ .x = 0, .w = 2, .h = 2 }, .w = 2, .h = 2, .pixels = &a },
        .{ .place = .{ .x = 2, .w = 2, .h = 2 }, .w = 4, .h = 4, .pixels = &b },
    };
    const c = try cut(t.allocator, &two, .{ .x = 1, .y = 0, .w = 2, .h = 3 });
    defer t.allocator.free(c.pixels);
    try t.expectEqual(4, c.w);
    try t.expectEqual(6, c.h);
    try t.expectEqual(1, c.pixels[1][0]);
    try t.expectEqual(2, c.pixels[2][0]);
    try t.expectEqual(0, c.pixels[5 * 4][3]);
    try t.expectError(error.Empty, cut(t.allocator, &two, .{ .x = 50, .y = 50, .w = 5, .h = 5 }));
}
