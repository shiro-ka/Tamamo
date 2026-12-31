const std = @import("std");
const live = @import("live.zig");

pub const max = 12;
const alloc = std.heap.c_allocator;

pub const Target = struct {
    uuid: [48:0]u8 = @splat(0),
    w: u32 = 0,
    h: u32 = 0,
};

pub const Thumb = struct {
    pixels: []u8,
    w: u32,
    h: u32,

    pub fn free(self: Thumb) void {
        alloc.free(self.pixels);
    }
};

pub const Previews = struct {
    io: std.Io,
    wake: *const fn () void,
    pipe: [2]c_int = .{ -1, -1 },
    mutex: std.Io.Mutex = .init,
    targets: [max]Target = @splat(.{}),
    target_n: usize = 0,
    generation: u64 = 0,
    once: bool = false,
    ready: [max]?Thumb = @splat(null),

    pub fn start(gpa: std.mem.Allocator, io: std.Io, wake: *const fn () void) ?*Previews {
        const self = gpa.create(Previews) catch return null;
        self.* = .{ .io = io, .wake = wake };
        if (std.c.pipe(&self.pipe) != 0) return null;
        const t = std.Thread.spawn(.{}, live.run, .{self}) catch return null;
        t.detach();
        return self;
    }

    pub fn request(self: *Previews, targets: []const Target, once: bool) void {
        self.mutex.lockUncancelable(self.io);
        self.target_n = @min(targets.len, max);
        @memcpy(self.targets[0..self.target_n], targets[0..self.target_n]);
        self.generation += 1;
        self.once = once;
        for (&self.ready) |*r| if (r.*) |t| {
            t.free();
            r.* = null;
        };
        self.mutex.unlock(self.io);
        const b = [1]u8{1};
        _ = std.c.write(self.pipe[1], &b, 1);
    }

    pub fn take(self: *Previews, i: usize) ?Thumb {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const t = self.ready[i];
        self.ready[i] = null;
        return t;
    }

    pub fn put(self: *Previews, i: usize, gen: u64, thumb: Thumb) void {
        self.mutex.lockUncancelable(self.io);
        if (self.generation == gen) {
            if (self.ready[i]) |old| old.free();
            self.ready[i] = thumb;
        } else thumb.free();
        self.mutex.unlock(self.io);
    }

    pub fn wanted(self: *Previews, out: *[max]Target) struct { usize, u64 } {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        out.* = self.targets;
        return .{ self.target_n, self.generation };
    }
};

pub fn fit(w: u32, h: u32, max_w: u32, max_h: u32) [2]u32 {
    if (w == 0 or h == 0) return .{ max_w, max_h };
    const sx = @as(f64, @floatFromInt(max_w)) / @as(f64, @floatFromInt(w));
    const sy = @as(f64, @floatFromInt(max_h)) / @as(f64, @floatFromInt(h));
    const s = @min(sx, sy, 1.0);
    return .{
        @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(w)) * s)))),
        @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(h)) * s)))),
    };
}

pub fn scale(raw: []const u8, sw: u32, sh: u32, stride: u32, format: u32, max_w: u32, max_h: u32) ?Thumb {
    const bgra = format == 4 or format == 5 or format == 6;
    const opaque_src = format == 4 or format == 16;
    const premultiplied = format == 6 or format == 18;
    if (!bgra and format != 16 and format != 17 and format != 18) return null;
    const d = fit(sw, sh, max_w, max_h);
    const dw = d[0];
    const dh = d[1];
    const out = alloc.alloc(u8, @as(usize, dw) * dh * 4) catch return null;
    var dy: u32 = 0;
    while (dy < dh) : (dy += 1) {
        const y0 = @as(u64, dy) * sh / dh;
        const y1 = @max(y0 + 1, @as(u64, dy + 1) * sh / dh);
        var dx: u32 = 0;
        while (dx < dw) : (dx += 1) {
            const x0 = @as(u64, dx) * sw / dw;
            const x1 = @max(x0 + 1, @as(u64, dx + 1) * sw / dw);
            var sum: [4]u64 = .{ 0, 0, 0, 0 };
            var y = y0;
            while (y < y1) : (y += 1) {
                const row = raw[@as(usize, @intCast(y)) * stride ..];
                var x = x0;
                while (x < x1) : (x += 1) {
                    const px = row[@as(usize, @intCast(x)) * 4 ..][0..4];
                    var r: u64 = if (bgra) px[2] else px[0];
                    var g: u64 = px[1];
                    var b: u64 = if (bgra) px[0] else px[2];
                    const a: u64 = if (opaque_src) 255 else px[3];
                    if (!premultiplied and !opaque_src) {
                        r = r * a / 255;
                        g = g * a / 255;
                        b = b * a / 255;
                    }
                    sum[0] += r;
                    sum[1] += g;
                    sum[2] += b;
                    sum[3] += a;
                }
            }
            const cnt = (y1 - y0) * (x1 - x0);
            const o = out[(@as(usize, dy) * dw + dx) * 4 ..][0..4];
            for (0..4) |k| o[k] = @intCast(sum[k] / cnt);
        }
    }
    return .{ .pixels = out, .w = dw, .h = dh };
}

test "fit keeps aspect" {
    try std.testing.expectEqual([2]u32{ 240, 135 }, fit(1920, 1080, 240, 150));
    try std.testing.expectEqual([2]u32{ 100, 150 }, fit(400, 600, 240, 150));
    try std.testing.expectEqual([2]u32{ 50, 40 }, fit(50, 40, 240, 150));
}

test "scale averages and swaps bgra" {
    const raw = [_]u8{ 10, 20, 30, 255, 30, 40, 50, 255 };
    const t = scale(&raw, 2, 1, 8, 6, 1, 1).?;
    defer t.free();
    try std.testing.expectEqualSlices(u8, &.{ 40, 30, 20, 255 }, t.pixels);
}
