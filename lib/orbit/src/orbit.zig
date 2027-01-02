const std = @import("std");
const dvui = @import("dvui");
const patch = @import("tamamo_patch");
const look = @import("tamamo_look");

pub const reach = 219;

pub const Still = struct {
    pixels: []u32 = &.{},
    drawn: ?patch.Paint = null,

    pub fn paint(self: *Still, draw: *const fn (patch.Paint) void, place: patch.Place, now: i128, alpha: f32) void {
        const w: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(place.w)) * place.density));
        const h: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(place.h)) * place.density));
        const a = std.heap.c_allocator;
        const n = @as(usize, w) * h;
        if (self.pixels.len != n) {
            self.free();
            self.pixels = a.alloc(u32, n) catch return;
        }
        const want: patch.Paint = .{ .pixels = self.pixels, .w = w, .h = h, .cx = place.cx, .cy = place.cy, .scale = place.scale, .now = now };
        if (self.drawn == null or !std.meta.eql(self.drawn.?, want)) {
            @memset(self.pixels, 0);
            draw(want);
            for (self.pixels) |*p| p.* = (p.* & 0xff00ff00) | ((p.* & 0xff) << 16) | ((p.* >> 16) & 0xff);
            self.drawn = want;
        }
        const r: dvui.Rect.Physical = .{ .x = @as(f32, @floatFromInt(place.x)) * place.density, .y = @as(f32, @floatFromInt(place.y)) * place.density, .w = @floatFromInt(w), .h = @floatFromInt(h) };
        dvui.renderImage(.{ .pixelsPMA = .{ .rgba = @ptrCast(self.pixels), .width = w, .height = h, .interpolation = .nearest, .invalidation = .bytes } }, .{ .r = r, .s = place.scale }, .{ .colormod = dvui.Color.white.opacity(alpha) }) catch {};
    }

    pub fn free(self: *Still) void {
        std.heap.c_allocator.free(self.pixels);
        self.* = .{};
    }
};

const Arc = struct { from: f32, len: f32 };

fn half(v: f32) f32 {
    return std.math.clamp(v + 0.5, 0, 1);
}

fn onRing(d: f32, r: f32, w: f32) f32 {
    return half(w / 2 - @abs(d - r));
}

fn onArcs(a: f32, r: f32, arcs: []const Arc) f32 {
    var most: f32 = 0;
    for (arcs) |x| {
        const at = @mod(a - x.from, std.math.tau);
        const inside = if (at <= x.len) @min(at, x.len - at) else -@min(at - x.len, std.math.tau - at);
        most = @max(most, half(inside * r));
    }
    return most;
}

fn mix(comptime rgb: u24, a: f32) u32 {
    const c = [3]f32{ rgb >> 16, (rgb >> 8) & 0xff, rgb & 0xff };
    var out: u32 = @as(u32, @round(a * 255)) << 24;
    for (c, 0..) |v, i| out |= @as(u32, @round(v * a)) << @intCast(16 - 8 * i);
    return out;
}

fn segment(x: f32, y: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
    const dx = bx - ax;
    const dy = by - ay;
    const t = std.math.clamp(((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy), 0, 1);
    return std.math.hypot(x - ax - dx * t, y - ay - dy * t);
}

fn open_part(x: f32, y: f32, s: f32) f32 {
    const sum = @abs(x) + @abs(y);
    const root2 = std.math.sqrt2;
    var free = half((sum - 25.46) * s / root2);
    free = @max(free, half((-15.5 - x - @abs(y)) * s / root2));
    if (x > -14) return free;
    free = @min(free, 1 - half(0.85 * s - segment(x, @abs(y), -24.5, 9, -15.5, 0) * s));
    free = @min(free, 1 - half((5 - @abs(x + 27.5) - @abs(y)) * s / root2));
    return free;
}

pub fn near(p: patch.Paint) void {
    const turn = look.angle(p.now, look.lap);
    const s = p.scale;
    const inner = [2]Arc{ .{ .from = -turn, .len = 24.263 / 22.3 }, .{ .from = -turn + 35.029 / 22.3, .len = 94.321 / 22.3 } };
    const outer = [2]Arc{ .{ .from = turn, .len = 59.547 / 26.5 }, .{ .from = turn + 74.002 / 26.5, .len = 78.048 / 26.5 } };
    const dot = std.math.degreesToRadians(250) - turn;
    const dx = 26.5 * @cos(dot);
    const dy = 26.5 * @sin(dot);
    for (0..p.h) |j| {
        const y = (@as(f32, @floatFromInt(j)) + 0.5 - p.cy) / s;
        for (p.pixels[j * p.w ..][0..p.w], 0..) |*out, i| {
            const x = (@as(f32, @floatFromInt(i)) + 0.5 - p.cx) / s;
            const d = std.math.hypot(x, y);
            if (d < 21 or d > 29.5) continue;
            const a = std.math.atan2(y, x);
            var v = @max(onRing(d * s, 22.3 * s, s) * onArcs(a, 22.3 * s, &inner), onRing(d * s, 26.5 * s, s) * onArcs(a, 26.5 * s, &outer));
            v = @max(v, half((1.9 - std.math.hypot(x - dx, y - dy)) * s));
            if (v > 0) v *= open_part(x, y, s);
            if (v > 0) out.* = mix(0x5f6165, v);
        }
    }
}

pub fn wide(p: patch.Paint) void {
    const turn = look.angle(p.now, look.wide_lap);
    const s = p.scale;
    const k = look.wide;
    const far = 152 * k;
    const small = 60 * k;
    const arcs = [2]Arc{ .{ .from = turn - 143.0 / 152.0, .len = 403.0 / 152.0 }, .{ .from = turn + 300.0 / 152.0, .len = 500.0 / 152.0 } };
    const step = std.math.tau / 38.0;
    var dots: [3][3]f32 = undefined;
    for (look.stars, &dots) |d, *o| o.* = .{ k * (d[0] * @cos(turn) - d[1] * @sin(turn)), k * (d[0] * @sin(turn) + d[1] * @cos(turn)), d[2] * k };
    for (0..p.h) |j| {
        const y = (@as(f32, @floatFromInt(j)) + 0.5 - p.cy) / s;
        for (p.pixels[j * p.w ..][0..p.w], 0..) |*out, i| {
            const x = (@as(f32, @floatFromInt(i)) + 0.5 - p.cx) / s;
            const d2 = x * x + y * y;
            var v: f32 = 0;
            if (d2 > (far - 1.5) * (far - 1.5) and d2 < (far + 1.5) * (far + 1.5)) {
                v = onRing(@sqrt(d2) * s, far * s, s) * onArcs(std.math.atan2(y, x), far * s, &arcs);
            } else if (d2 > (small - 1.5) * (small - 1.5) and d2 < (small + 1.5) * (small + 1.5)) {
                const at = @mod(std.math.atan2(y, x) - turn, step);
                v = onRing(@sqrt(d2) * s, small * s, s) * half(@min(at, 0.05 - at) * small * s);
            }
            if (v > 0) out.* = mix(0xf3f2ee, v * 33.0 / 255.0);
            for (dots) |d| {
                const spot = half((d[2] - std.math.hypot(x - d[0], y - d[1])) * s);
                if (spot > 0) out.* = mix(0xf3f2ee, spot * 33.0 / 255.0);
            }
        }
    }
}

pub const Wave = struct { high: f32, speed: f32, shift: f32, alpha: f32 };
pub const waves = [_]Wave{ .{ .high = 6, .speed = 0.35, .shift = 0, .alpha = 50.0 / 255.0 }, .{ .high = 8.5, .speed = -0.28, .shift = 2, .alpha = 33.0 / 255.0 } };

pub fn waveAt(w: Wave, x: f32, length: f32, t: f32) f32 {
    const calm = std.math.clamp(@min(x, length - x) / (length * 0.18), 0, 1);
    return @sin(x / 58 + t * w.speed + w.shift) * w.high * calm;
}

pub fn seconds(now: i128) f32 {
    return @floatCast(@as(f64, @floatFromInt(@mod(now, 3600 * std.time.ns_per_s))) / std.time.ns_per_s);
}

pub fn water(p: patch.Paint) void {
    const s = p.scale;
    const t = seconds(p.now);
    const width: f32 = @floatFromInt(p.w);
    const length = width / s;
    for (waves) |w| for (0..p.w) |i| {
        const x = (@as(f32, @floatFromInt(i)) + 0.5) / s;
        const y = p.cy + waveAt(w, x, length, t) * s;
        const slope = waveAt(w, x + 0.5, length, t) - waveAt(w, x - 0.5, length, t);
        const near_line = @sqrt(1 + slope * slope);
        const top: usize = @intFromFloat(@max(0, @floor(y - s - 1)));
        const end: usize = @min(p.h, @as(usize, @intFromFloat(@max(0, @ceil(y + s + 1)))));
        for (@min(top, end)..end) |j| {
            const v = half(s / 2 - @abs(@as(f32, @floatFromInt(j)) + 0.5 - y) / near_line);
            if (v <= 0) continue;
            const out = &p.pixels[j * p.w + i];
            const over = mix(0xf3f2ee, v * w.alpha);
            if (over >> 24 > out.* >> 24) out.* = over;
        }
    };
}

test "the water stays inside its strip and is still at both ends" {
    var pixels: [600 * 24]u32 = @splat(0);
    water(.{ .pixels = &pixels, .w = 600, .h = 24, .cx = 0, .cy = 12, .scale = 1, .now = 7 * std.time.ns_per_s });
    for ([_]usize{ 0, 599 }) |x| {
        var lit: usize = 0;
        for (0..24) |y| if (pixels[y * 600 + x] != 0) {
            lit += 1;
            try std.testing.expect(y >= 11 and y <= 12);
        };
        try std.testing.expect(lit > 0);
    }
    for (0..600) |x| try std.testing.expect(pixels[x] == 0 and pixels[23 * 600 + x] == 0);
}
