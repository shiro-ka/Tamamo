const std = @import("std");
const dvui = @import("dvui");
const desktop = @import("tamamo_desktop");

pub const size = 200;
const ns_per_min = 60 * std.time.ns_per_s;

pub const Timer = struct {
    set: desktop.Timer = .{},
    state: enum { idle, running, paused, over } = .idle,
    ends: i128 = 0,
    left: i128 = 0,
    whole: i128 = 0,
    grab: ?dvui.Point.Physical = null,

    pub const Did = struct { save: bool = false, grabbed: bool = false, moved: ?[2]f32 = null, dropped: bool = false };

    fn length(self: *const Timer) i128 {
        return @as(i128, self.set.minutes) * ns_per_min;
    }

    pub fn remaining(self: *const Timer, now: i128) i128 {
        return switch (self.state) {
            .idle => self.length(),
            .running => @max(0, self.ends - now),
            .paused => self.left,
            .over => 0,
        };
    }

    pub fn finished(self: *Timer, now: i128) bool {
        if (self.state != .running or now < self.ends) return false;
        self.state = .over;
        return true;
    }

    pub fn nextTick(self: *const Timer, now: i128) ?i128 {
        if (self.state != .running) return null;
        return @mod(self.ends - now, std.time.ns_per_s) + std.time.ns_per_ms;
    }

    fn start(self: *Timer, now: i128) void {
        self.whole = self.length();
        self.ends = now + self.whole;
        self.state = .running;
    }

    fn add(self: *Timer, minutes: i32, now: i128) bool {
        const step = @as(i128, minutes) * ns_per_min;
        switch (self.state) {
            .idle, .over => {
                self.state = .idle;
                self.set.minutes = @intCast(std.math.clamp(@as(i32, self.set.minutes) + minutes, 1, 180));
                return true;
            },
            .running => {
                const next = @max(now + std.time.ns_per_s, self.ends + step);
                self.whole += next - self.ends;
                self.ends = next;
            },
            .paused => {
                const next = @max(std.time.ns_per_s, self.left + step);
                self.whole += next - self.left;
                self.left = next;
            },
        }
        return false;
    }

    fn ring(center: dvui.Point.Physical, radius: f32, part: f32, thickness: f32, color: dvui.Color) void {
        if (part <= 0) return;
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        const top = 1.5 * std.math.pi;
        const full = part >= 0.9999;
        path.addArc(center, radius, top, top - 2 * std.math.pi * @min(part, 1), full);
        path.build().stroke(.{ .thickness = thickness, .color = .{ .color = color }, .closed = full, .endcap_style = .none });
    }

    pub fn draw(self: *Timer, now: i128, at: [2]i32) Did {
        var did: Did = .{};
        const t = dvui.themeGet();
        var over = dvui.overlay(@src(), .{ .rect = .{ .x = @floatFromInt(at[0]), .y = @floatFromInt(at[1]), .w = size, .h = size } });
        defer over.deinit();
        const rs = over.data().contentRectScale();
        const middle: dvui.Point.Physical = .{ .x = rs.r.x + rs.r.w / 2, .y = rs.r.y + rs.r.h / 2 };
        const radius = @as(f32, size) / 2 * rs.s;
        {
            var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
            defer path.deinit();
            path.addArc(middle, radius - rs.s, 2 * std.math.pi, 0, true);
            path.build().fillConvex(.{ .color = .{ .color = t.color(.window, .fill).opacity(0.86) }, .fade = 1 });
        }
        const left = self.remaining(now);
        const whole = if (self.state == .idle) left else self.whole;
        ring(middle, radius - 9 * rs.s, 1, 5 * rs.s, t.color(.control, .fill));
        const part = if (whole > 0) @as(f32, @floatCast(@as(f64, @floatFromInt(left)) / @as(f64, @floatFromInt(whole)))) else 0;
        ring(middle, radius - 9 * rs.s, part, 5 * rs.s, t.focus);

        {
            var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = 0.5, .gravity_y = 0.5 });
            defer column.deinit();
            const seconds: u64 = @intCast(@divTrunc(left + std.time.ns_per_s - 1, std.time.ns_per_s));
            var buf: [32]u8 = undefined;
            const text = if (self.state == .over) "時間です" else std.fmt.bufPrint(&buf, "{d}:{d:0>2}", .{ seconds / 60, seconds % 60 }) catch "";
            dvui.labelNoFmt(@src(), text, .{ .align_x = 0.5 }, .{ .gravity_x = 0.5, .padding = .{}, .margin = .{ .y = 6, .h = 6 }, .min_size_content = .{ .w = 130 }, .font = t.font_body.withWeight(.bold).withSize(if (self.state == .over) 20 else 32) });
            var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 0.5 });
            defer line.deinit();
            switch (self.state) {
                .idle => {
                    if (press("−5", 0)) did.save = self.add(-5, now);
                    if (press("始める", 1)) self.start(now);
                    if (press("+5", 2)) did.save = self.add(5, now);
                },
                .running => if (press("止める", 3)) {
                    self.left = self.remaining(now);
                    self.state = .paused;
                },
                .paused => {
                    if (press("続ける", 4)) {
                        self.ends = now + self.left;
                        self.state = .running;
                    }
                    if (press("やめる", 5)) self.state = .idle;
                },
                .over => {
                    if (press("もう一度", 6)) self.start(now);
                    if (press("閉じる", 7)) self.state = .idle;
                },
            }
        }

        return did;
    }

    pub fn frame(self: *Timer, now: i128, show: bool) Did {
        var did: Did = if (show) self.draw(now, .{ 0, 0 }) else .{};
        const s = dvui.windowNaturalScale();
        for (dvui.events()) |*e| {
            if (e.handled or e.evt != .mouse) continue;
            const m = e.evt.mouse;
            switch (m.action) {
                .press => if (m.button == .left) {
                    self.grab = m.p;
                    did.grabbed = true;
                    e.handled = true;
                },
                .release => if (m.button == .left and self.grab != null) {
                    self.grab = null;
                    did.dropped = true;
                    e.handled = true;
                },
                .motion => if (self.grab) |g| {
                    did.moved = .{ (m.p.x - g.x) / s, (m.p.y - g.y) / s };
                    e.handled = true;
                },
                .wheel_y => |d| {
                    if (self.add(if (d > 0) 1 else -1, now)) did.save = true;
                    e.handled = true;
                },
                else => {},
            }
        }
        return did;
    }

    fn press(text: []const u8, idx: usize) bool {
        return dvui.button(@src(), text, .{ .draw_focus = false }, .{ .id_extra = idx, .font = dvui.themeGet().font_body.withSize(12), .padding = .{ .x = 8, .y = 5, .w = 8, .h = 5 }, .margin = .{ .x = 2, .w = 2 }, .corners = .all(6) });
    }
};

test "the end comes once" {
    var t: Timer = .{ .set = .{ .minutes = 1 } };
    t.start(0);
    try std.testing.expectEqual(@as(i128, 30 * std.time.ns_per_s), t.remaining(30 * std.time.ns_per_s));
    try std.testing.expect(!t.finished(59 * std.time.ns_per_s));
    try std.testing.expect(t.finished(61 * std.time.ns_per_s));
    try std.testing.expect(!t.finished(62 * std.time.ns_per_s));
}

test "minutes can change while it runs" {
    var t: Timer = .{ .set = .{ .minutes = 5 } };
    try std.testing.expect(t.add(-10, 0));
    try std.testing.expectEqual(@as(u16, 1), t.set.minutes);
    t.start(0);
    _ = t.add(2, 0);
    try std.testing.expectEqual(@as(i128, 3 * ns_per_min), t.remaining(0));
    _ = t.add(-10, 0);
    try std.testing.expectEqual(@as(i128, std.time.ns_per_s), t.remaining(0));

    var u: Timer = .{ .set = .{ .minutes = 25 } };
    u.start(0);
    _ = u.add(5, 10 * ns_per_min);
    try std.testing.expectEqual(@as(i128, 30 * ns_per_min), u.whole);
    try std.testing.expectEqual(u.whole, u.ends);
    _ = u.add(-10, 12 * ns_per_min);
    try std.testing.expectEqual(@as(i128, 20 * ns_per_min), u.whole);
}
