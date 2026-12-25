const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const river = wayland.client.river;
const tokens = @import("tamamo_tokens");
const Rect = @import("tree.zig").Rect;
const linux = std.os.linux;

pub const Look = struct {
    radius: i32 = 0,
    border: i32 = 0,
    color: tokens.Rgba = .{ .r = 0, .g = 0, .b = 0 },
    fill: tokens.Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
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
        const in = if (half > line) cover(x, y, half - line, inner) else 0;
        const a = cover(x, y, half, outer) * (1 - in) * @as(f32, @floatFromInt(c.a)) / 255;
        const f = look.fill;
        const b = in * @as(f32, @floatFromInt(f.a)) / 255;
        p.* = both(255, a, 255, b) << 24 | both(c.r, a, f.r, b) << 16 | both(c.g, a, f.g, b) << 8 | both(c.b, a, f.b, b);
    }
}

fn both(v: u8, a: f32, u: u8, b: f32) u32 {
    return @intFromFloat(@round(@as(f32, @floatFromInt(v)) * a + @as(f32, @floatFromInt(u)) * b));
}

const Piece = struct {
    surface: *wl.Surface,
    sub: *wl.Subsurface,
    view: *wp.Viewport,

    fn create(kit: *Kit, root: *wl.Surface, region: *wl.Region) !Piece {
        const surface = try kit.compositor.createSurface();
        surface.setInputRegion(region);
        return .{ .surface = surface, .sub = try kit.subs.getSubsurface(surface, root), .view = try kit.views.getViewport(surface) };
    }

    fn destroy(p: Piece) void {
        p.view.destroy();
        p.sub.destroy();
        p.surface.destroy();
    }

    fn corner(p: Piece, i: usize, buffer: *wl.Buffer, look: Look) void {
        const k = look.corner();
        const q = k * look.scale;
        p.paint(buffer);
        p.view.setSource(.fromInt(@intCast(if (i % 2 == 0) 0 else q)), .fromInt(@intCast(if (i < 2) 0 else q)), .fromInt(@intCast(q)), .fromInt(@intCast(q)));
        p.view.setDestination(k, k);
    }

    fn paint(p: Piece, buffer: *wl.Buffer) void {
        p.surface.attach(buffer, 0, 0);
        p.surface.damageBuffer(0, 0, std.math.maxInt(i32), std.math.maxInt(i32));
    }
};

pub const Frame = struct {
    kit: *Kit,
    root: *wl.Surface,
    deco: *river.DecorationV1,
    pieces: [8]Piece,
    look: ?Look = null,
    w: i32 = 0,
    h: i32 = 0,
    top: i32 = 0,

    pub fn create(kit: *Kit, window: *river.WindowV1) !Frame {
        const root = try kit.compositor.createSurface();
        const region = try kit.compositor.createRegion();
        defer region.destroy();
        root.setInputRegion(region);
        var self: Frame = .{ .kit = kit, .root = root, .deco = try window.getDecorationAbove(root), .pieces = undefined };
        for (&self.pieces) |*p| p.* = try .create(kit, root, region);
        root.attach(try kit.solid(.{ .r = 0, .g = 0, .b = 0, .a = 0 }), 0, 0);
        return self;
    }

    pub fn destroy(self: *Frame) void {
        for (self.pieces) |p| p.destroy();
        self.deco.destroy();
        self.root.destroy();
    }

    pub fn update(self: *Frame, look: Look, w: i32, h: i32, top: i32) !void {
        if (self.look) |old| if (std.meta.eql(old, look) and self.w == w and self.h == h and self.top == top) return;
        const fresh = if (self.look) |old| !std.meta.eql(old, look) else true;
        const k = look.corner();
        const b = look.border;
        if (w < 2 * k or h < 2 * k) return;
        if (fresh) {
            const ring = try self.kit.round(look);
            const plain = try self.kit.solid(look.color);
            for (self.pieces, 0..) |p, i| if (i < 4) p.corner(i, ring, look) else p.paint(plain);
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
        self.deco.setOffset(-b, -b - top);
        self.deco.syncNextCommit();
        self.root.commit();
        self.look = look;
        self.w = w;
        self.h = h;
        self.top = top;
    }
};

pub const Strip = struct {
    root: *wl.Surface,
    shell: *river.ShellSurfaceV1,
    node: *river.NodeV1,
    view: *wp.Viewport,
    w: i32 = 0,
    h: i32 = 0,

    pub fn create(kit: *Kit, manager: *river.WindowManagerV1) !Strip {
        const root = try kit.compositor.createSurface();
        const shell = try manager.getShellSurface(root);
        const self: Strip = .{ .root = root, .shell = shell, .node = try shell.getNode(), .view = try kit.views.getViewport(root) };
        root.attach(try kit.solid(.{ .r = 0, .g = 0, .b = 0, .a = 0 }), 0, 0);
        return self;
    }

    pub fn destroy(self: *Strip) void {
        self.view.destroy();
        self.node.destroy();
        self.shell.destroy();
        self.root.destroy();
    }

    pub fn place(self: *Strip, r: Rect) void {
        self.node.setPosition(r.x, r.y);
        self.node.placeTop();
        if (self.w == r.w and self.h == r.h) return;
        self.w = r.w;
        self.h = r.h;
        self.view.setDestination(@max(1, r.w), @max(1, r.h));
        self.shell.syncNextCommit();
        self.root.commit();
    }
};

pub const Board = struct {
    kit: *Kit,
    root: *wl.Surface,
    shell: *river.ShellSurfaceV1,
    node: *river.NodeV1,
    pieces: [max_boxes][11]Piece,
    look: ?Look = null,
    boxes: [max_boxes]Rect = @splat(.{}),
    n: usize = 0,

    pub const max_boxes = 2;

    pub fn create(kit: *Kit, manager: *river.WindowManagerV1) !Board {
        const root = try kit.compositor.createSurface();
        const region = try kit.compositor.createRegion();
        defer region.destroy();
        root.setInputRegion(region);
        const shell = try manager.getShellSurface(root);
        var self: Board = .{ .kit = kit, .root = root, .shell = shell, .node = try shell.getNode(), .pieces = undefined };
        for (&self.pieces) |*box| for (box) |*p| {
            p.* = try .create(kit, root, region);
        };
        root.attach(try kit.solid(.{ .r = 0, .g = 0, .b = 0, .a = 0 }), 0, 0);
        return self;
    }

    pub fn destroy(self: *Board) void {
        for (self.pieces) |box| for (box) |p| p.destroy();
        self.node.destroy();
        self.shell.destroy();
        self.root.destroy();
    }

    pub fn update(self: *Board, look: Look, boxes: []const Rect) !void {
        self.node.setPosition(boxes[0].x, boxes[0].y);
        self.node.placeTop();
        const same = if (self.look) |old| std.meta.eql(old, look) else false;
        if (same and self.n == boxes.len and for (boxes, self.boxes[0..self.n]) |a, b| {
            if (!std.meta.eql(a, b)) break false;
        } else true) return;
        const ring = try self.kit.round(look);
        const line = try self.kit.solid(look.color);
        const fill = try self.kit.solid(look.fill);
        for (self.pieces, 0..) |box, at| {
            if (at >= boxes.len) {
                for (box) |p| {
                    p.surface.attach(null, 0, 0);
                    p.surface.commit();
                }
                continue;
            }
            const r = boxes[at];
            const k = @min(look.corner(), @divTrunc(@min(r.w, r.h), 2));
            const b = look.border;
            const spots = [11][4]i32{
                .{ 0, 0, k, k },
                .{ r.w - k, 0, k, k },
                .{ 0, r.h - k, k, k },
                .{ r.w - k, r.h - k, k, k },
                .{ k, 0, r.w - 2 * k, b },
                .{ k, r.h - b, r.w - 2 * k, b },
                .{ 0, k, b, r.h - 2 * k },
                .{ r.w - b, k, b, r.h - 2 * k },
                .{ k, b, r.w - 2 * k, k - b },
                .{ b, k, r.w - 2 * b, r.h - 2 * k },
                .{ k, r.h - k, r.w - 2 * k, k - b },
            };
            for (box, spots, 0..) |p, s, i| {
                if (s[2] <= 0 or s[3] <= 0) p.surface.attach(null, 0, 0) else {
                    if (i < 4) p.corner(i, ring, look) else p.paint(if (i < 8) line else fill);
                    p.sub.setPosition(r.x - boxes[0].x + s[0], r.y - boxes[0].y + s[1]);
                    p.view.setDestination(s[2], s[3]);
                }
                p.surface.commit();
            }
        }
        self.shell.syncNextCommit();
        self.root.commit();
        self.look = look;
        self.n = boxes.len;
        @memcpy(self.boxes[0..boxes.len], boxes);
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
    try std.testing.expect(px[10] >> 24 > 250);
    try std.testing.expectEqual(px[10] >> 24, px[10] >> 16 & 0xff);
    try std.testing.expectEqual(@as(u32, 0), px[10 * 20 + 10]);
}

test "the board is filled inside its line" {
    var px: [400]u32 = undefined;
    paint(&px, 20, .{ .radius = 7, .border = 2, .color = .{ .r = 255, .g = 0, .b = 0 }, .fill = .{ .r = 0, .g = 0, .b = 255, .a = 51 } });
    try std.testing.expectEqual(@as(u32, 0), px[0]);
    try std.testing.expectEqual(@as(u32, 0xffff0000), px[10]);
    try std.testing.expectEqual(@as(u32, 0x33000033), px[10 * 20 + 10]);
}
