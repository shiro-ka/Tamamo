const std = @import("std");
const tray = @import("tray.zig");
const Sd = tray.Sd;
const Bus = tray.Bus;
const Msg = tray.Msg;
const Err = tray.Err;

pub const max = 12;
const together = 4;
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
    kwin: ?struct { sd: Sd, bus: *Bus },
    wake: *const fn () void,
    pipe: [2]c_int = .{ -1, -1 },
    mutex: std.Io.Mutex = .init,
    targets: [max]Target = @splat(.{}),
    target_n: usize = 0,
    generation: u64 = 0,
    once: bool = false,
    ready: [max]?Thumb = @splat(null),

    pub fn start(gpa: std.mem.Allocator, io: std.Io, river: bool, wake: *const fn () void) ?*Previews {
        const self = gpa.create(Previews) catch return null;
        self.* = .{ .io = io, .kwin = null, .wake = wake };
        if (!river) {
            const sd = Sd.load() orelse return null;
            var bus: ?*Bus = null;
            if (sd.open_user(&bus) < 0) return null;
            self.kwin = .{ .sd = sd, .bus = bus.? };
        }
        if (std.c.pipe(&self.pipe) != 0) return null;
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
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

    fn asked(self: *Previews) u64 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.generation;
    }

    fn run(self: *Previews) void {
        var last_gen: u64 = 0;
        while (true) {
            self.mutex.lockUncancelable(self.io);
            const n = self.target_n;
            const gen = self.generation;
            const once = self.once;
            var targets: [max]Target = undefined;
            @memcpy(targets[0..n], self.targets[0..n]);
            self.mutex.unlock(self.io);

            var fds = [_]std.posix.pollfd{.{ .fd = self.pipe[0], .events = std.posix.POLL.IN, .revents = 0 }};
            const timeout: i32 = if (n == 0) -1 else if (gen != last_gen) 0 else if (once) -1 else 2000;
            if (std.posix.poll(&fds, timeout) catch 0 > 0) {
                var b: [64]u8 = undefined;
                _ = std.c.read(self.pipe[0], &b, b.len);
                continue;
            }
            last_gen = gen;
            var batch: Batch = .{ .all = self, .targets = targets[0..n], .gen = gen };
            var helpers: [together - 1]?std.Thread = @splat(null);
            if (self.kwin == null and n > 1) for (helpers[0..@min(helpers.len, n - 1)]) |*h| {
                h.* = std.Thread.spawn(.{}, Batch.work, .{&batch}) catch null;
            };
            batch.work();
            for (helpers) |h| if (h) |t| t.join();
        }
    }

    const Batch = struct {
        all: *Previews,
        targets: []const Target,
        gen: u64,
        next: std.atomic.Value(usize) = .init(0),

        fn work(self: *Batch) void {
            const all = self.all;
            while (true) {
                const i = self.next.fetchAdd(1, .monotonic);
                if (i >= self.targets.len or all.asked() != self.gen) return;
                const thumb = all.capture(&self.targets[i]) orelse continue;
                all.mutex.lockUncancelable(all.io);
                if (all.generation == self.gen) {
                    if (all.ready[i]) |old| old.free();
                    all.ready[i] = thumb;
                } else thumb.free();
                all.mutex.unlock(all.io);
                all.wake();
            }
        }
    };

    fn grim(self: *Previews, t: *const Target) ?Thumb {
        const id = std.mem.sliceTo(&t.uuid, 0);
        if (id.len == 0) return null;
        const r = std.process.run(alloc, self.io, .{
            .argv = &.{ "timeout", "2", "grim", "-s", "1", "-t", "ppm", "-T", id, "-" },
            .stdout_limit = .limited(128 << 20),
            .stderr_limit = .limited(1 << 16),
        }) catch return null;
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        const p = parsePpm(r.stdout) orelse return null;
        const raw = alloc.alloc(u8, p.data.len / 3 * 4) catch return null;
        defer alloc.free(raw);
        for (0..p.data.len / 3) |i| {
            raw[i * 4 ..][0..3].* = p.data[i * 3 ..][0..3].*;
            raw[i * 4 + 3] = 255;
        }
        return scale(raw, p.w, p.h, p.w * 4, 16, t.w, t.h);
    }

    fn capture(self: *Previews, t: *const Target) ?Thumb {
        const kwin = &(self.kwin orelse return self.grim(t));
        const sd = &kwin.sd;
        var p: [2]c_int = undefined;
        if (std.c.pipe(&p) != 0) return null;
        var rfd_open = true;
        defer if (rfd_open) {
            _ = std.c.close(p[0]);
        };
        var m: ?*Msg = null;
        if (sd.new_method_call(kwin.bus, &m, "org.kde.KWin", "/org/kde/KWin/ScreenShot2", "org.kde.KWin.ScreenShot2", "CaptureWindow") < 0) {
            _ = std.c.close(p[1]);
            return null;
        }
        defer _ = sd.unref(m);
        const uuid_ptr: [*:0]const u8 = &t.uuid;
        _ = sd.append_basic(m.?, 's', @ptrCast(uuid_ptr));
        _ = sd.open_container(m.?, 'a', "{sv}");
        _ = sd.close_container(m.?);
        _ = sd.append_basic(m.?, 'h', @ptrCast(&p[1]));
        var err: Err = .{};
        var reply: ?*Msg = null;
        const r = sd.call(kwin.bus, m.?, 3 * std.time.us_per_s, &err, &reply);
        _ = std.c.close(p[1]);
        sd.error_free(&err);
        if (r < 0) return null;
        defer _ = sd.unref(reply);

        var width: u32 = 0;
        var height: u32 = 0;
        var stride: u32 = 0;
        var format: u32 = 0;
        if (sd.enter(reply.?, 'a', "{sv}") > 0) {
            while (sd.enter(reply.?, 'e', "sv") > 0) {
                var key: [*:0]const u8 = "";
                _ = sd.read_basic(reply.?, 's', @ptrCast(&key));
                var ty: u8 = 0;
                var contents: ?[*:0]const u8 = null;
                _ = sd.peek(reply.?, &ty, &contents);
                if (sd.enter(reply.?, 'v', contents) > 0) {
                    var inner: u8 = 0;
                    var inner_c: ?[*:0]const u8 = null;
                    _ = sd.peek(reply.?, &inner, &inner_c);
                    if (inner == 'u') {
                        var v: u32 = 0;
                        _ = sd.read_basic(reply.?, 'u', @ptrCast(&v));
                        const k = std.mem.span(key);
                        if (std.mem.eql(u8, k, "width")) width = v;
                        if (std.mem.eql(u8, k, "height")) height = v;
                        if (std.mem.eql(u8, k, "stride")) stride = v;
                        if (std.mem.eql(u8, k, "format")) format = v;
                    } else _ = sd.skip(reply.?, null);
                    _ = sd.exit(reply.?);
                }
                _ = sd.exit(reply.?);
            }
            _ = sd.exit(reply.?);
        }
        if (width == 0 or height == 0 or stride < width * 4) return null;
        const size = @as(usize, stride) * height;
        const raw = alloc.alloc(u8, size) catch return null;
        defer alloc.free(raw);
        var got: usize = 0;
        while (got < size) {
            var fds = [_]std.posix.pollfd{.{ .fd = p[0], .events = std.posix.POLL.IN, .revents = 0 }};
            if ((std.posix.poll(&fds, 3000) catch 0) <= 0) return null;
            const n = std.c.read(p[0], raw[got..].ptr, size - got);
            if (n <= 0) return null;
            got += @intCast(n);
        }
        _ = std.c.close(p[0]);
        rfd_open = false;
        return scale(raw, width, height, stride, format, t.w, t.h);
    }
};

const Ppm = struct { w: u32, h: u32, data: []const u8 };

fn parsePpm(text: []const u8) ?Ppm {
    if (!std.mem.startsWith(u8, text, "P6")) return null;
    var i: usize = 2;
    var n: [3]u32 = undefined;
    for (&n) |*v| {
        while (i < text.len and std.ascii.isWhitespace(text[i])) i += 1;
        const from = i;
        while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
        v.* = std.fmt.parseInt(u32, text[from..i], 10) catch return null;
    }
    i += 1;
    const size = @as(usize, n[0]) * n[1] * 3;
    if (n[2] != 255 or size == 0 or text.len < i + size) return null;
    return .{ .w = n[0], .h = n[1], .data = text[i..][0..size] };
}

test "ppm を読む" {
    const p = parsePpm("P6\n2 1\n255\nabcdef").?;
    try std.testing.expectEqual(@as(u32, 2), p.w);
    try std.testing.expectEqualStrings("abcdef", p.data);
    try std.testing.expect(parsePpm("P6\n2 1\n255\nabc") == null);
    try std.testing.expect(parsePpm("P5\n2 1\n255\nabcdef") == null);
}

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
