const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const river = wayland.client.river;
const tokens = @import("tokens");
const linux = std.os.linux;

pub const Look = struct {
    radius: i32 = 0,
    border: i32 = 0,
    color: tokens.Rgba = .{ .r = 0, .g = 0, .b = 0 },
    scale: i32 = 1,

    fn corner(self: Look) i32 {
        return @max(self.radius, self.border);
    }
};

pub const Kit = struct {
    gpa: std.mem.Allocator,
    compositor: *wl.Compositor,
    subs: *wl.Subcompositor,
    shm: *wl.Shm,
    views: *wp.Viewporter,
    pixels: *wp.SinglePixelBufferManagerV1,
    rounds: std.ArrayList(struct { look: Look, buffer: *wl.Buffer }) = .empty,
    solids: std.ArrayList(struct { color: tokens.Rgba, buffer: *wl.Buffer }) = .empty,

    fn solid(self: *Kit, color: tokens.Rgba) !*wl.Buffer {
        for (self.solids.items) |s| if (std.meta.eql(s.color, color)) return s.buffer;
        const b = try self.pixels.createU32RgbaBuffer(wide(color.r, color.a), wide(color.g, color.a), wide(color.b, color.a), wide(255, color.a));
        try self.solids.append(self.gpa, .{ .color = color, .buffer = b });
        return b;
    }

    fn round(self: *Kit, look: Look) !*wl.Buffer {
        for (self.rounds.items) |r| if (std.meta.eql(r.look, look)) return r.buffer;
        const side: usize = @intCast(2 * look.corner() * look.scale);
        const size = side * side * 4;
        const rc = linux.memfd_create("tamamo-frame", linux.MFD.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.OutOfMemory;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        if (linux.errno(linux.ftruncate(fd, @intCast(size))) != .SUCCESS) return error.OutOfMemory;
        const map = try std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        defer std.posix.munmap(map);
        paint(std.mem.bytesAsSlice(u32, map[0..size]), side, look);
        const pool = try self.shm.createPool(fd, @intCast(size));
        defer pool.destroy();
        const b = try pool.createBuffer(0, @intCast(side), @intCast(side), @intCast(side * 4), .argb8888);
        try self.rounds.append(self.gpa, .{ .look = look, .buffer = b });
        return b;
    }
};

fn wide(v: u8, a: u8) u32 {
    return @as(u32, @intCast(@as(u32, v) * a / 255)) * 0x01010101;
}

fn cover(x: f32, y: f32, half: f32, radius: f32) f32 {
    const qx = @abs(x) - (half - radius);
    const qy = @abs(y) - (half - radius);
    const out = std.math.hypot(@max(qx, 0), @max(qy, 0)) + @min(@max(qx, qy), 0) - radius;
    return std.math.clamp(0.5 - out, 0, 1);
}

fn paint(px: []u32, side: usize, look: Look) void {
    const s: f32 = @floatFromInt(look.scale);
    const half = @as(f32, @floatFromInt(side)) / 2;
    const outer = @as(f32, @floatFromInt(look.radius)) * s;
    const line = @as(f32, @floatFromInt(look.border)) * s;
    const inner = @max(0, outer - line);
    const c = look.color;
    for (px, 0..) |*p, i| {
        const x = @as(f32, @floatFromInt(i % side)) + 0.5 - half;
        const y = @as(f32, @floatFromInt(i / side)) + 0.5 - half;
        const a = cover(x, y, half, outer) * (1 - if (half > line) cover(x, y, half - line, inner) else 0) * @as(f32, @floatFromInt(c.a)) / 255;
        p.* = part(255, a) << 24 | part(c.r, a) << 16 | part(c.g, a) << 8 | part(c.b, a);
    }
}

fn part(v: u8, a: f32) u32 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(v)) * a));
}

const Piece = struct { surface: *wl.Surface, sub: *wl.Subsurface, view: *wp.Viewport };

pub const Frame = struct {
    kit: *Kit,
    root: *wl.Surface,
    deco: *river.DecorationV1,
    pieces: [8]Piece,
    look: ?Look = null,
    w: i32 = 0,
    h: i32 = 0,

    pub fn create(kit: *Kit, window: *river.WindowV1) !Frame {
        const root = try kit.compositor.createSurface();
        const region = try kit.compositor.createRegion();
        defer region.destroy();
        root.setInputRegion(region);
        var self: Frame = .{ .kit = kit, .root = root, .deco = try window.getDecorationAbove(root), .pieces = undefined };
        for (&self.pieces) |*p| {
            const surface = try kit.compositor.createSurface();
            surface.setInputRegion(region);
            p.* = .{ .surface = surface, .sub = try kit.subs.getSubsurface(surface, root), .view = try kit.views.getViewport(surface) };
        }
        root.attach(try kit.solid(.{ .r = 0, .g = 0, .b = 0, .a = 0 }), 0, 0);
        return self;
    }

    pub fn destroy(self: *Frame) void {
        for (self.pieces) |p| {
            p.view.destroy();
            p.sub.destroy();
            p.surface.destroy();
        }
        self.deco.destroy();
        self.root.destroy();
    }

    pub fn update(self: *Frame, look: Look, w: i32, h: i32) !void {
        if (self.look) |old| if (std.meta.eql(old, look) and self.w == w and self.h == h) return;
        const fresh = if (self.look) |old| !std.meta.eql(old, look) else true;
        const k = look.corner();
        const b = look.border;
        if (w < 2 * k or h < 2 * k) return;
        if (fresh) {
            const ring = try self.kit.round(look);
            const plain = try self.kit.solid(look.color);
            for (self.pieces, 0..) |p, i| {
                p.surface.attach(if (i < 4) ring else plain, 0, 0);
                p.surface.damageBuffer(0, 0, std.math.maxInt(i32), std.math.maxInt(i32));
                if (i < 4) {
                    const q = k * look.scale;
                    p.view.setSource(.fromInt(@intCast(if (i % 2 == 0) 0 else q)), .fromInt(@intCast(if (i < 2) 0 else q)), .fromInt(@intCast(q)), .fromInt(@intCast(q)));
                    p.view.setDestination(k, k);
                }
            }
        }
        const spots = [8][4]i32{
            .{ 0, 0, k, k },
            .{ w - k, 0, k, k },
            .{ 0, h - k, k, k },
            .{ w - k, h - k, k, k },
            .{ k, 0, w - 2 * k, b },
            .{ k, h - b, w - 2 * k, b },
            .{ 0, k, b, h - 2 * k },
            .{ w - b, k, b, h - 2 * k },
        };
        for (self.pieces, spots, 0..) |p, s, i| {
            p.sub.setPosition(s[0], s[1]);
            if (i >= 4) p.view.setDestination(@max(1, s[2]), @max(1, s[3]));
            p.surface.commit();
        }
        self.deco.setOffset(-b, -b);
        self.deco.syncNextCommit();
        self.root.commit();
        self.look = look;
        self.w = w;
        self.h = h;
    }
};

test "the ring covers a square corner" {
    var b: i32 = 1;
    while (b <= 6) : (b += 1) {
        const r = @floor(@as(f32, @floatFromInt(b)) * 3.41 + 0.5);
        const at = @as(f32, @floatFromInt(b)) + 0.5;
        try std.testing.expect(cover(at - 50, at - 50, 50, r) > 0.45);
    }
}

test "the outside of the corner is clear" {
    var px: [400]u32 = undefined;
    paint(&px, 20, .{ .radius = 10, .border = 3, .color = .{ .r = 255, .g = 0, .b = 0 } });
    try std.testing.expectEqual(@as(u32, 0), px[0]);
    try std.testing.expectEqual(@as(u32, 0xffff0000), px[10]);
    try std.testing.expectEqual(@as(u32, 0), px[10 * 20 + 10]);
}
