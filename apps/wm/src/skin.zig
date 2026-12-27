const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const zwlr = wayland.client.zwlr;
const tokens = @import("tamamo_tokens");
const linux = std.os.linux;

pub const Probe = struct {
    frame: *zwlr.ScreencopyFrameV1,
    shm: *wl.Shm,
    buffer: ?*wl.Buffer = null,
    bytes: ?[]align(std.heap.page_size_min) u8 = null,
    width: usize = 0,
    order: ?[3]u2 = null,
    patient: bool,
    state: enum { waiting, ready, failed } = .waiting,

    pub fn start(self: *Probe, manager: *zwlr.ScreencopyManagerV1, shm: *wl.Shm, output: *wl.Output, x: i32, y: i32, w: i32, patient: bool) !void {
        self.* = .{ .patient = patient, .shm = shm, .frame = try manager.captureOutputRegion(0, output, x, y, w, 1) };
        self.frame.setListener(*Probe, onFrame, self);
    }

    pub fn stop(self: *Probe) void {
        self.frame.destroy();
        if (self.buffer) |b| b.destroy();
        if (self.bytes) |b| std.posix.munmap(b);
    }

    pub fn color(self: *const Probe) ?tokens.Rgba {
        const order = self.order orelse return null;
        return common((self.bytes orelse return null)[0 .. self.width * 4], order);
    }

    fn onFrame(_: *zwlr.ScreencopyFrameV1, event: zwlr.ScreencopyFrameV1.Event, self: *Probe) void {
        switch (event) {
            .buffer => |b| self.take(b.format, b.width, b.height, b.stride) catch {
                self.state = .failed;
            },
            .ready => self.state = .ready,
            .failed => self.state = .failed,
            else => {},
        }
    }

    fn take(self: *Probe, format: wl.Shm.Format, width: u32, height: u32, stride: u32) !void {
        if (self.buffer != null) return;
        self.order = switch (format) {
            .argb8888, .xrgb8888 => .{ 2, 1, 0 },
            .abgr8888, .xbgr8888 => .{ 0, 1, 2 },
            else => return error.Format,
        };
        if (width == 0 or height == 0 or stride < width * 4) return error.Format;
        self.width = width;
        const size = @as(usize, stride) * height;
        const rc = linux.memfd_create("tamamo-skin", linux.MFD.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.OutOfMemory;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        if (linux.errno(linux.ftruncate(fd, @intCast(size))) != .SUCCESS) return error.OutOfMemory;
        self.bytes = try std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        const pool = try self.shm.createPool(fd, @intCast(size));
        defer pool.destroy();
        self.buffer = try pool.createBuffer(0, @intCast(width), @intCast(height), @intCast(stride), format);
        if (self.patient) self.frame.copyWithDamage(self.buffer.?) else self.frame.copy(self.buffer.?);
    }
};

const near = 6;

fn alike(a: [3]u8, b: [3]u8) bool {
    for (a, b) |x, y| if (@max(x, y) - @min(x, y) > near) return false;
    return true;
}

pub fn same(a: ?tokens.Rgba, b: ?tokens.Rgba) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return alike(.{ x.r, x.g, x.b }, .{ y.r, y.g, y.b });
}

fn common(bytes: []const u8, order: [3]u2) ?tokens.Rgba {
    const n = bytes.len / 4;
    var best: [3]u8 = undefined;
    var votes: usize = 0;
    for (0..n) |i| {
        const c = pixel(bytes, order, i);
        if (votes == 0) best = c;
        if (alike(best, c)) votes += 1 else votes -= 1;
    }
    var count: usize = 0;
    var sum: [3]usize = .{ 0, 0, 0 };
    for (0..n) |i| {
        const c = pixel(bytes, order, i);
        if (!alike(best, c)) continue;
        count += 1;
        for (&sum, c) |*s, v| s.* += v;
    }
    if (count * 2 <= n) return null;
    return .{ .r = @intCast(sum[0] / count), .g = @intCast(sum[1] / count), .b = @intCast(sum[2] / count) };
}

fn pixel(bytes: []const u8, order: [3]u2, i: usize) [3]u8 {
    const p = bytes[i * 4 ..][0..4];
    return .{ p[order[0]], p[order[1]], p[order[2]] };
}

fn light(c: tokens.Rgba) f32 {
    var sum: f32 = 0;
    for ([_]u8{ c.r, c.g, c.b }, [_]f32{ 0.2126, 0.7152, 0.0722 }) |v, k| {
        const x = @as(f32, @floatFromInt(v)) / 255;
        sum += k * if (x <= 0.04045) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
    }
    return sum;
}

pub fn contrast(a: tokens.Rgba, b: tokens.Rgba) f32 {
    const x = light(a);
    const y = light(b);
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

test "the color most of the row has" {
    const t = std.testing;
    const gray = [4]u8{ 3, 2, 1, 0 };
    const other = [4]u8{ 200, 100, 50, 0 };
    try t.expectEqual(tokens.Rgba{ .r = 1, .g = 2, .b = 3 }, common(&(gray ++ other ++ gray ++ gray), .{ 2, 1, 0 }).?);
    try t.expectEqual(null, common(&(gray ++ other ++ [4]u8{ 90, 90, 90, 0 } ++ gray), .{ 2, 1, 0 }));
    try t.expectEqual(null, common(&.{}, .{ 2, 1, 0 }));
    try t.expect(contrast(.{ .r = 0, .g = 0, .b = 0 }, .{ .r = 255, .g = 255, .b = 255 }) > 20.9);
}
