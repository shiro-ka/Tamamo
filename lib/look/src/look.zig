const std = @import("std");
const dvui = @import("dvui");
const desktop = @import("tamamo_desktop");
const tamamo_theme = @import("tamamo_theme");

pub const frame = @import("frame.zig");
pub const kit = @import("kit.zig");
pub const rows = @import("rows.zig");

const Color = dvui.Color;
const Point = dvui.Point.Physical;

var by_key = false;

pub fn watchKeys() void {
    for (dvui.events()) |*e| switch (e.evt) {
        .key => |k| if (k.action != .up) switch (k.code) {
            .tab, .up, .down, .left, .right => by_key = true,
            else => {},
        },
        .mouse => |m| if (m.action == .press) {
            by_key = false;
        },
        else => {},
    };
}

pub fn keyed(id: dvui.Id) bool {
    return by_key and dvui.focusedWidgetId() == id;
}

pub fn aimed(bw: *dvui.ButtonWidget) bool {
    return bw.hovered() or keyed(bw.data().id);
}

pub const Spot = [2]f32;

fn hex(comptime v: u24) Color {
    return .{ .r = v >> 16, .g = (v >> 8) & 0xff, .b = v & 0xff, .a = 255 };
}

pub const bg = hex(0x0c0e13);
pub const ink = hex(0xf3f2ee);
pub const dim = hex(0xa3a5ac);
pub const line = Color{ .r = 255, .g = 255, .b = 255, .a = 43 };
pub const accent = hex(0x7fd3e6);
pub const plate = hex(0xeceae5);
pub const plate_ink = hex(0x14151a);
const inside = hex(0x0b0d12);
pub const stone = hex(0x272c37);
const stone_lit = hex(0x3a414f);
pub const icon_dim = hex(0xaeb1b9);
const orbit = hex(0x5f6165);
pub const off = hex(0x6f737d);
pub const off_lit = hex(0xa3a7b1);

pub fn big() f32 {
    return tamamo_theme.current.font_size / 17;
}

pub fn font(px: f32) dvui.Font {
    return dvui.themeGet().font_body.withSize(px * 0.783 * big());
}

pub fn wear(win: *dvui.Window) void {
    var t = win.theme;
    const body = t.font_body.withSize(16 * 0.783 * big());
    t.name = "tamamo hud";
    t.font_body = body;
    t.font_heading = body;
    t.font_mono = body;
    t.focus = accent;
    t.text_select = hex(0x1d4a56);
    t.fill = hex(0x12151b);
    t.fill_hover = hex(0x1b1f27);
    t.fill_press = stone;
    t.text = ink;
    t.text_hover = ink;
    t.text_press = ink;
    t.border = Color{ .r = 255, .g = 255, .b = 255, .a = 60 };
    t.corner = .round(3);
    t.control.fill = hex(0x1b1f27);
    t.control.fill_hover = stone;
    t.control.fill_press = stone_lit;
    t.control.text = ink;
    t.control.text_hover = ink;
    t.control.text_press = ink;
    t.control.border = line;
    t.window.fill = bg;
    t.window.fill_hover = stone;
    t.window.fill_press = stone_lit;
    t.window.text = ink;
    t.highlight.fill = plate;
    t.highlight.fill_hover = hex(0xffffff);
    t.highlight.fill_press = hex(0xc9c7c2);
    t.highlight.text = plate_ink;
    t.highlight.text_hover = plate_ink;
    t.highlight.text_press = plate_ink;
    t.highlight.border = plate;
    win.themeSet(t);
}

pub const Pen = struct {
    x: f32,
    y: f32,
    s: f32,

    pub fn middle(rs: dvui.RectScale) Pen {
        return .{ .x = rs.r.x + rs.r.w / 2, .y = rs.r.y + rs.r.h / 2, .s = rs.s };
    }

    pub fn moved(self: Pen, x: f32, y: f32) Pen {
        return .{ .x = self.x + x * self.s, .y = self.y + y * self.s, .s = self.s };
    }

    pub fn scaled(self: Pen, k: f32) Pen {
        return .{ .x = self.x, .y = self.y, .s = self.s * k };
    }

    fn put(self: Pen, spots: []const Spot, out: []Point) []Point {
        for (spots, out[0..spots.len]) |p, *o| o.* = .{ .x = self.x + p[0] * self.s, .y = self.y + p[1] * self.s };
        return out[0..spots.len];
    }

    pub fn stroke(self: Pen, spots: []const Spot, w: f32, color: Color, closed: bool) void {
        var buf: [96]Point = undefined;
        const path: dvui.Path = .{ .points = self.put(spots, &buf) };
        path.stroke(.{ .thickness = w * self.s, .color = .{ .color = color }, .closed = closed });
    }

    pub fn fill(self: Pen, spots: []const Spot, color: Color) void {
        var buf: [96]Point = undefined;
        const path: dvui.Path = .{ .points = self.put(spots, &buf) };
        path.fillConvex(.{ .color = .{ .color = color }, .fade = 1 });
    }

    pub fn shape(self: Pen, contours: []const []const Spot, color: Color) void {
        var bufs: [2][64]Point = undefined;
        var paths: [2]dvui.Path = undefined;
        for (contours, 0..) |c, i| paths[i] = .{ .points = self.put(c, &bufs[i]) };
        dvui.Path.fill(paths[0..contours.len], .{ .color = .{ .color = color }, .fill_rule = .evenodd });
    }

    pub fn dot(self: Pen, x: f32, y: f32, r: f32, color: Color) void {
        var spots: [28]Spot = undefined;
        for (&spots, 0..) |*p, i| {
            const a = -std.math.tau * @as(f32, @floatFromInt(i)) / spots.len;
            p.* = .{ x + r * @cos(a), y + r * @sin(a) };
        }
        self.fill(&spots, color);
    }

    pub fn arc(self: Pen, x: f32, y: f32, r: f32, from: f32, to: f32, w: f32, color: Color) void {
        var spots: [90]Spot = undefined;
        const n: usize = @intFromFloat(std.math.clamp(@ceil(@abs(to - from) / 0.075), 2, 89));
        for (spots[0 .. n + 1], 0..) |*p, i| {
            const a = from + (to - from) * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
            p.* = .{ x + r * @cos(a), y + r * @sin(a) };
        }
        self.stroke(spots[0 .. n + 1], w, color, false);
    }

    pub fn diamond(self: Pen, x: f32, y: f32, q: f32, color: Color) void {
        self.fill(&.{ .{ x, y - q }, .{ x - q, y }, .{ x, y + q }, .{ x + q, y } }, color);
    }
};

const root2 = std.math.sqrt2;

fn turned(half: f32, x: f32, y: f32) Spot {
    const dx = x - half;
    const dy = y - half;
    return .{ (dx - dy) / root2, (dx + dy) / root2 };
}

fn corner(out: []Spot, half: f32, cx: f32, cy: f32, r: f32, from: f32) void {
    for (out, 0..) |*p, i| {
        const a = from + std.math.pi / 2.0 * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(out.len - 1));
        p.* = turned(half, cx + r * @cos(a), cy + r * @sin(a));
    }
}

fn stoneShape(side: f32, r: f32) [24]Spot {
    var out: [24]Spot = undefined;
    const h = side / 2;
    corner(out[0..6], h, r, r, r, std.math.pi);
    corner(out[6..12], h, side - r, r, r, std.math.pi * 1.5);
    corner(out[12..18], h, side - r, side - r, r, 0);
    corner(out[18..24], h, r, side - r, r, std.math.pi / 2.0);
    std.mem.reverse(Spot, &out);
    return out;
}

const cut = 7.04;

fn pickedShape(in: f32, out: *[21]Spot) []Spot {
    const side = 36;
    const h = side / 2;
    const r = 3 - in;
    out[0] = turned(h, in, side - cut);
    corner(out[1..7], h, 3, 3, r, std.math.pi);
    corner(out[7..13], h, side - 3, 3, r, std.math.pi * 1.5);
    corner(out[13..19], h, side - 3, side - 3, r, 0);
    out[19] = turned(h, cut, side - in);
    out[20] = turned(h, cut, side - cut);
    return out;
}

pub const lap = 36 * std.time.ns_per_s;

pub fn angle(now: i128, period: i128) f32 {
    return std.math.tau * @as(f32, @floatFromInt(@mod(now, period))) / @as(f32, @floatFromInt(period));
}

fn ring(p: Pen, r: f32, parts: [4]f32, turn: f32, w: f32, color: Color) void {
    var a = turn;
    for (parts, 0..) |len, i| {
        const next = a + len / r;
        if (i % 2 == 0) p.arc(0, 0, r, a, next, w, color);
        a = next;
    }
}

pub fn orbits(p: Pen, alpha: f32, now: i128) void {
    if (alpha <= 0) return;
    const turn = angle(now, lap);
    const grey = orbit.opacity(alpha);
    ring(p, 22.3, .{ 24.263, 10.766, 94.321, 10.766 }, -turn, 1, grey);
    ring(p, 26.5, .{ 59.547, 14.455, 78.048, 14.455 }, turn, 1, grey);
    const at = std.math.degreesToRadians(250) - turn;
    p.dot(26.5 * @cos(at), 26.5 * @sin(at), 1.9, grey);
}

pub fn picked(p: Pen, alpha: f32) void {
    if (alpha <= 0) return;
    var buf: [21]Spot = undefined;
    p.shape(&.{pickedShape(0, &buf)}, inside.opacity(alpha));
    p.stroke(pickedShape(0.85, &buf)[0..20], 1.7, plate.opacity(alpha), false);
}

pub fn cursor(p: Pen, alpha: f32, shift: f32) void {
    if (alpha <= 0) return;
    const c = accent.opacity(alpha);
    const o = p.moved(-24.5 + shift, 0);
    o.stroke(&.{ .{ -21, 0 }, .{ -7.5, 0 } }, 1.7, c, false);
    o.dot(-21, 0, 1.8, c);
    o.diamond(-3, 0, 5, c);
    o.stroke(&.{ .{ 0, -9 }, .{ 9, 0 }, .{ 0, 9 } }, 1.7, c, false);
}

pub fn resting(p: Pen, alpha: f32, lit: f32) void {
    if (alpha <= 0) return;
    p.fill(&stoneShape(32, 3), stone.lerp(stone_lit, lit).opacity(alpha));
}

pub const Icon = enum { screens, sound, network, bluetooth, ring, desk, power, notes, panel, menu };

fn rect(x: f32, y: f32, w: f32, h: f32) [4]Spot {
    return .{ .{ x, y }, .{ x, y + h }, .{ x + w, y + h }, .{ x + w, y } };
}

pub fn icon(p: Pen, which: Icon, size: f32, color: Color) void {
    const g = p.moved(-size / 2, -size / 2).scaled(size / 24);
    const deg = std.math.degreesToRadians;
    switch (which) {
        .screens => {
            g.fill(&rect(2.5, 4, 19, 12.5), color);
            g.fill(&rect(10, 16.4, 4, 2.7), color);
            g.fill(&rect(7, 19, 10, 1.8), color);
        },
        .sound => {
            g.shape(&.{&.{ .{ 3, 9 }, .{ 7, 9 }, .{ 12.5, 4.3 }, .{ 12.5, 19.7 }, .{ 7, 15 }, .{ 3, 15 } }}, color);
            g.arc(12.42, 12, 4.3, deg(-44.0), deg(44.0), 2, color);
            g.arc(12.69, 12, 8, deg(-45.0), deg(45.0), 2, color);
        },
        .network => {
            g.arc(12, 19.3, 13.3, deg(-134.0), deg(-46.0), 2.5, color);
            g.arc(12, 19.53, 8.3, deg(-133.0), deg(-47.0), 2.5, color);
            g.dot(12, 17.8, 2.3, color);
        },
        .bluetooth => g.stroke(&.{ .{ 6.8, 7.5 }, .{ 17.2, 16.5 }, .{ 12, 21 }, .{ 12, 3 }, .{ 17.2, 7.5 }, .{ 6.8, 16.5 } }, 2.2, color, false),
        .ring => {
            for (0..4) |i| {
                const from = deg(9.7) + std.math.pi / 2.0 * @as(f32, @floatFromInt(i));
                g.arc(12, 12, 7.4, from, from + deg(70.6), 4, color);
            }
            g.dot(12, 12, 2.3, color);
        },
        .desk => {
            g.shape(&.{&.{ .{ 2.5, 3.5 }, .{ 16, 3.5 }, .{ 16, 7 }, .{ 6.7, 7 }, .{ 6.7, 15 }, .{ 2.5, 15 } }}, color);
            g.fill(&rect(8.5, 8.8, 13, 11.7), color);
        },
        .power => {
            g.arc(12, 7.7, 4, -std.math.pi, 0, 2.2, color);
            g.stroke(&.{ .{ 8, 7.6 }, .{ 8, 10.6 } }, 2.2, color, false);
            g.stroke(&.{ .{ 16, 7.6 }, .{ 16, 10.6 } }, 2.2, color, false);
            g.shape(&.{ &rect(4.8, 10.3, 14.4, 10.7), &rect(11, 14, 2, 3.5) }, color);
        },
        .notes => {
            var spots: [20]Spot = undefined;
            for (spots[0..16], 0..) |*s, i| {
                const a = -std.math.pi * @as(f32, @floatFromInt(i)) / 15;
                s.* = .{ 12 + 6.2 * @cos(a), 9 + 6.2 * @sin(a) };
            }
            spots[16..20].* = .{ .{ 5.8, 14 }, .{ 3.8, 17.3 }, .{ 20.2, 17.3 }, .{ 18.2, 14 } };
            g.shape(&.{&spots}, color);
            var clap: [10]Spot = undefined;
            for (&clap, 0..) |*s, i| {
                const a = std.math.pi * (1 - @as(f32, @floatFromInt(i)) / 9);
                s.* = .{ 12 + 2.7 * @cos(a), 18.7 + 2.7 * @sin(a) };
            }
            g.fill(&clap, color);
        },
        .panel => {
            g.fill(&rect(2.5, 4.5, 12.3, 15), color.opacity(0.45));
            g.fill(&rect(16.6, 4.5, 4.9, 15), color);
        },
        .menu => for (0..9) |i| {
            const x: f32 = @floatFromInt(i % 3);
            const y: f32 = @floatFromInt(i / 3);
            g.fill(&rect(3.5 + 6.4 * x, 3.5 + 6.4 * y, 4.2, 4.2), color);
        },
    }
}

const thin = Color{ .r = 243, .g = 242, .b = 238, .a = 33 };
const rings = [_]f32{ 198, 146, 84 };
pub const stars = [_][3]f32{ .{ -rings[0] / root2, -rings[0] / root2, 4 }, .{ rings[2], 0, 3 }, .{ 0, 152, 3.5 } };
pub const wide = 1.075;
pub const wide_lap = 90 * std.time.ns_per_s;

pub fn ornament(p: Pen) void {
    const k = wide;
    for (rings) |r| p.arc(0, 0, r * k, 0, std.math.tau, 1, thin);
}

pub fn drift(p: Pen, now: i128) void {
    const k = wide;
    const turn = angle(now, wide_lap);
    ring(p, 152 * k, .{ 403 * k, 40 * k, 500 * k, 12 * k }, turn - 143.0 / 152.0, 1, thin);
    const n = 38;
    for (0..n) |i| {
        const a = turn + std.math.tau * @as(f32, @floatFromInt(i)) / n;
        p.arc(0, 0, 60 * k, a, a + 0.05, 1, thin);
    }
    for (stars) |d| {
        const x = d[0] * k;
        const y = d[1] * k;
        p.dot(x * @cos(turn) - y * @sin(turn), x * @sin(turn) + y * @cos(turn), d[2] * k, thin);
    }
}

pub const Control = enum { minimize, maximize, close };

pub fn control(p: Pen, which: Control, lit: f32) void {
    if (lit > 0) p.dot(0, 0, 14 * (0.4 + 0.6 * lit), plate.opacity(lit));
    const color = ink.lerp(plate_ink, lit);
    const w = @max(1, @round(p.s));
    const h = @round(4.5 * p.s / w) * w;
    const c: Pen = .{ .x = @floor(p.x) + @mod(w, 2) / 2, .y = @floor(p.y) + @mod(w, 2) / 2, .s = 1 };
    const ends = [_]Spot{ .{ -h, -h }, .{ h, -h }, .{ h, h }, .{ -h, h } };
    switch (which) {
        .minimize => {
            c.stroke(&.{ .{ -h, 0 }, .{ h, 0 } }, w, color, false);
            c.dot(-h, 0, 1.5 * w, color);
            c.dot(h, 0, 1.5 * w, color);
            return;
        },
        .maximize => for (0..4) |i| c.stroke(&.{ ends[i], ends[(i + 1) % 4] }, w, color, false),
        .close => {
            c.stroke(&.{ ends[0], ends[2] }, w, color, false);
            c.stroke(&.{ ends[1], ends[3] }, w, color, false);
        },
    }
    for (ends) |e| c.dot(e[0], e[1], 1.5 * w, color);
}

pub fn pointed(w: f32, h: f32) [6]Spot {
    const tip = h * 0.577;
    return .{ .{ -w + tip, -h }, .{ -w, 0 }, .{ -w + tip, h }, .{ w - tip, h }, .{ w, 0 }, .{ w - tip, -h } };
}

pub fn toggle(p: Pen, on: f32, lit: f32) void {
    const color = off.lerp(off_lit, lit).lerp(accent, on);
    p.stroke(&pointed(24.77, 10), 1.7, color, true);
    p.moved(-13.22 + 26.44 * on, 0).fill(&pointed(9.24, 8), color);
}

pub fn easeOut(t: f32) f32 {
    const left = 1 - std.math.clamp(t, 0, 1);
    return 1 - left * left * left;
}

pub fn more(side: anytype) [3]Spot {
    return switch (side) {
        .right => .{ .{ 2, -5 }, .{ -3, 0 }, .{ 2, 5 } },
        .left => .{ .{ -2, -5 }, .{ 3, 0 }, .{ -2, 5 } },
        .bottom => .{ .{ -5, 2 }, .{ 0, -3 }, .{ 5, 2 } },
        .top => .{ .{ -5, -2 }, .{ 0, 3 }, .{ 5, -2 } },
    };
}

pub var still = false;

pub fn readMotion() void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    still = !desktop.moves(a, dvui.io, desktop.load(a, dvui.io).windows.motion);
}

pub fn glide(id: dvui.Id, name: []const u8, target: f32, seconds: f32) f32 {
    if (still) {
        dvui.dataSet(null, id, name, target);
        return target;
    }
    var v = dvui.dataGet(null, id, name, f32) orelse target;
    if (v != target) {
        const step = @min(dvui.secondsSinceLastFrame(), 0.05) / seconds;
        v = if (v < target) @min(target, v + step) else @max(target, v - step);
        dvui.refresh(null, @src(), id);
    }
    dvui.dataSet(null, id, name, v);
    return v;
}

pub fn warm(id: dvui.Id, on: bool) f32 {
    return easeOut(glide(id, "lit", if (on) 1 else 0, 0.18));
}

test "the picked shape stays inside its own square" {
    var buf: [21]Spot = undefined;
    for (pickedShape(0, &buf)) |p| try std.testing.expect(@abs(p[0]) + @abs(p[1]) <= 25.46);
    const tip = turned(18, cut, 36 - cut);
    try std.testing.expectApproxEqAbs(@as(f32, -15.5), tip[0], 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 0), tip[1], 0.001);
}

test "both rings close" {
    try std.testing.expectApproxEqAbs(@as(f32, std.math.tau * 22.3), 24.263 + 10.766 + 94.321 + 10.766, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, std.math.tau * 26.5), 59.547 + 14.455 + 78.048 + 14.455, 0.01);
}
