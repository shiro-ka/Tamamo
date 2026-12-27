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
    format: ?wl.Shm.Format = null,
    state: enum { waiting, ready, failed, unreadable } = .waiting,

    pub fn start(self: *Probe, manager: *zwlr.ScreencopyManagerV1, shm: *wl.Shm, output: *wl.Output, x: i32, y: i32, w: i32) !void {
        self.* = .{ .shm = shm, .frame = try manager.captureOutputRegion(0, output, x, y, w, 1) };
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
            .buffer => |b| self.take(b.format, b.width, b.height, b.stride) catch |err| {
                self.state = if (err == error.Format) .unreadable else .failed;
            },
            .ready => self.state = .ready,
            .failed => if (self.state != .unreadable) {
                self.state = .failed;
            },
            else => {},
        }
    }

    fn take(self: *Probe, format: wl.Shm.Format, width: u32, height: u32, stride: u32) !void {
        if (self.buffer != null) return;
        self.format = format;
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
        self.frame.copy(self.buffer.?);
    }
};

pub const Key = struct {
    on: bool,
    screen: usize,
    x: i32,
    y: i32,
    w: i32,
};

const ms = std.time.ns_per_ms;
const sec = std.time.ns_per_s;
const waits = [_]i128{ 120 * ms, 400 * ms, 1000 * ms, 2500 * ms };
const rest = 30 * sec;
const title_least = 4 * sec;

pub const Watch = struct {
    key: ?Key = null,
    at: i128 = 0,
    step: u8 = 0,
    agreed: u8 = 0,
    settled: bool = false,
    restless: u3 = 0,
    failures: u3 = 0,
    titled: bool = false,
    title_at: i128 = 0,
    title_gap: i128 = title_least,

    pub fn aim(self: *Watch, key: ?Key, known: bool, now: i128) bool {
        const k = key orelse {
            const was = self.key != null;
            self.key = null;
            self.at = 0;
            return was;
        };
        if (self.key) |old| {
            if (std.meta.eql(old, k)) return false;
            if (self.settled and old.on == k.on and old.screen == k.screen and old.w == k.w) {
                self.key = k;
                return false;
            }
        }
        self.key = k;
        self.failures = 0;
        self.begin(known, now);
        return true;
    }

    fn begin(self: *Watch, known: bool, now: i128) void {
        self.settled = false;
        self.titled = false;
        self.agreed = @intFromBool(known);
        self.step = @intFromBool(known);
        self.at = now + waits[self.step];
    }

    pub fn retitle(self: *Watch, now: i128) void {
        if (self.key == null or !self.settled or self.failures > 0) return;
        const next = @max(now + waits[1], self.title_at + self.title_gap);
        if (self.at != 0 and self.at <= next) return;
        self.at = next;
        self.titled = true;
    }

    pub fn due(self: *Watch, now: i128) bool {
        if (self.at == 0 or now < self.at) return false;
        self.at = 0;
        if (self.settled) {
            self.settled = false;
            self.agreed = 1;
            self.step = 1;
            if (self.titled) self.title_at = now;
        }
        self.step += 1;
        return true;
    }

    pub fn got(self: *Watch, same_color: bool, now: i128) void {
        self.failures = 0;
        if (self.titled) self.title_gap = if (same_color) @min(self.title_gap * 2, rest) else title_least;
        self.titled = false;
        self.agreed = if (same_color) self.agreed + 1 else 1;
        if (self.agreed >= 2) {
            self.restless = 0;
        } else if (self.step >= @as(u8, if (self.restless > 0) 2 else 4)) {
            self.restless = @min(self.restless + 1, 3);
        } else {
            self.at = now + waits[self.step];
            return;
        }
        self.pause(self.restless, now);
    }

    pub fn failed(self: *Watch, now: i128) void {
        self.failures = @min(self.failures + 1, 4);
        self.titled = false;
        self.pause(self.failures, now);
    }

    fn pause(self: *Watch, doublings: u3, now: i128) void {
        self.settled = true;
        self.at = if (self.key.?.on) now + (@as(i128, rest) << doublings) else 0;
    }
};

pub fn above(other_low: bool, other_at: usize, low: bool, at: usize) bool {
    return if (other_low != low) low else other_at > at;
}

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

const spot: Key = .{ .on = true, .screen = 1, .x = 10, .y = 20, .w = 300 };

fn readsIn(w: *Watch, from: i128, until: i128, color: *const fn (usize) bool) usize {
    var n: usize = 0;
    var now = from;
    while (now < until) : (now += 10 * ms) if (w.due(now)) {
        w.got(color(n), now);
        n += 1;
    };
    return n;
}

fn steady(_: usize) bool {
    return true;
}

fn first(n: usize) bool {
    return n > 0;
}

fn never(_: usize) bool {
    return false;
}

test "a quiet window is read twice, then every half minute only while chosen" {
    const t = std.testing;
    var w: Watch = .{};
    try t.expect(w.aim(spot, false, 0));
    try t.expect(!w.aim(spot, false, 0));
    try t.expectEqual(2, readsIn(&w, 0, 20 * sec, first));
    try t.expectEqual(1, readsIn(&w, 20 * sec, 50 * sec, steady));
    var off = spot;
    off.on = false;
    try t.expect(w.aim(off, true, 50 * sec));
    try t.expectEqual(1, readsIn(&w, 50 * sec, 600 * sec, steady));
}

test "moving while waiting starts over, moving after settling does not" {
    const t = std.testing;
    var w: Watch = .{};
    _ = w.aim(spot, false, 0);
    try t.expect(w.due(120 * ms));
    var moved = spot;
    moved.x += 5;
    try t.expect(w.aim(moved, false, 130 * ms));
    try t.expect(!w.due(200 * ms));
    try t.expectEqual(2, readsIn(&w, 200 * ms, 10 * sec, first));
    try t.expect(!w.aim(spot, true, 10 * sec));
    var other = spot;
    other.screen = 2;
    try t.expect(w.aim(other, true, 10 * sec));
    other.w = 200;
    try t.expect(w.aim(other, true, 10 * sec));
    try t.expect(w.aim(null, true, 10 * sec));
    try t.expect(!w.aim(null, true, 10 * sec));
    try t.expectEqual(0, readsIn(&w, 10 * sec, 100 * sec, steady));
}

test "a color that keeps changing is given up on" {
    const t = std.testing;
    var w: Watch = .{};
    _ = w.aim(spot, false, 0);
    try t.expectEqual(4, readsIn(&w, 0, 30 * sec, never));
    try t.expect(readsIn(&w, 30 * sec, 630 * sec, never) <= 6);
}

test "a title that keeps changing is read less and less" {
    const t = std.testing;
    var w: Watch = .{};
    var off = spot;
    off.on = false;
    _ = w.aim(off, true, 0);
    try t.expectEqual(1, readsIn(&w, 0, 2 * sec, steady));
    var n: usize = 0;
    for (2..122) |s| {
        w.retitle(@as(i128, s) * sec);
        n += readsIn(&w, @as(i128, s) * sec, @as(i128, s + 1) * sec, steady);
    }
    try t.expect(n >= 3 and n <= 7);
    try t.expectEqual(0, readsIn(&w, 200 * sec, 500 * sec, steady) -| 1);
}

test "a failed read waits longer each time" {
    const t = std.testing;
    var w: Watch = .{};
    _ = w.aim(spot, true, 0);
    var n: usize = 0;
    var now: i128 = 0;
    while (now < 600 * sec) : (now += 100 * ms) if (w.due(now)) {
        w.failed(now);
        n += 1;
    };
    try t.expectEqual(4, n);
}

test "only what is drawn later covers a window" {
    const t = std.testing;
    try t.expect(above(true, 3, true, 2));
    try t.expect(!above(true, 1, true, 2));
    try t.expect(above(false, 0, true, 2));
    try t.expect(!above(true, 9, false, 2));
}
