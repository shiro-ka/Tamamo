const std = @import("std");
const dvui = @import("dvui");
const hud = @import("tamamo_look");
const layer = @import("tamamo_wl");
const main = @import("main.zig");
const launcher = @import("launcher.zig");

const Color = dvui.Color;
const count = main.power_items.len;

const reach = [2]i32{ 14, 9 };
const wide = 2 * reach[0] + 1;
const tall = 2 * reach[1] + 1;
const radius: f32 = 78;
const high: f32 = radius * @sqrt(3.0);
const step: f32 = 1.5 * radius;
const middle: f32 = 500.0 / 1080.0;

const Spot = struct { c: i32, w: i32 };

var at: usize = 0;
var glide: f32 = 0;
var part: f32 = 0;
var parting = false;
var pulse: f32 = 1;
var armed_for: f32 = 0;
var lit: [count]f32 = @splat(0);
var heat: [wide][tall]f32 = @splat(@splat(0));
var under: ?Spot = null;
var mouse: ?dvui.Point.Physical = null;
var last: i128 = 0;

pub fn open() void {
    at = 0;
    glide = 0;
    part = 0;
    parting = false;
    pulse = 0;
    armed_for = 0;
    lit = @splat(0);
    lit[0] = 1;
    heat = @splat(@splat(0));
    under = null;
    mouse = null;
    last = 0;
}

fn ink(alpha: f32) Color {
    return hud.ink.opacity(std.math.clamp(alpha, 0, 1));
}

fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn place(s: Spot) [2]f32 {
    return .{ @as(f32, @floatFromInt(s.c)) * step, @as(f32, @floatFromInt(s.w)) * high + if (@mod(s.c, 2) != 0) high / 2 else 0 };
}

fn itemAt(s: Spot) ?usize {
    if (s.w != 0 or @mod(s.c, 2) != 0) return null;
    const i = @divExact(s.c, 2) + @as(i32, count / 2);
    return if (i >= 0 and i < count) @intCast(i) else null;
}

fn itemX(i: f32) f32 {
    return (i - @as(f32, count / 2)) * 2 * step;
}

fn nearest(x: f32, y: f32) ?Spot {
    const col: i32 = @round(x / step);
    var best: ?Spot = null;
    var least: f32 = radius * radius;
    for ([_]i32{ -1, 0, 1 }) |dc| {
        const c = col + dc;
        const lift: f32 = if (@mod(c, 2) != 0) high / 2 else 0;
        const s: Spot = .{ .c = c, .w = @round((y - lift) / high) };
        const p = place(s);
        const far = (p[0] - x) * (p[0] - x) + (p[1] - y) * (p[1] - y);
        if (far < least) {
            least = far;
            best = s;
        }
    }
    return best;
}

fn around(s: Spot) [6]Spot {
    const d: i32 = if (@mod(s.c, 2) != 0) 1 else 0;
    return .{ .{ .c = s.c, .w = s.w - 1 }, .{ .c = s.c, .w = s.w + 1 }, .{ .c = s.c - 1, .w = s.w + d - 1 }, .{ .c = s.c - 1, .w = s.w + d }, .{ .c = s.c + 1, .w = s.w + d - 1 }, .{ .c = s.c + 1, .w = s.w + d } };
}

fn warm(s: Spot, v: f32) void {
    if (@abs(s.c) > reach[0] or @abs(s.w) > reach[1]) return;
    const cell = &heat[@intCast(s.c + reach[0])][@intCast(s.w + reach[1])];
    cell.* = @max(cell.*, v);
}

fn hexagon(r: f32) [6]hud.Spot {
    var out: [6]hud.Spot = undefined;
    for (&out, 0..) |*p, i| {
        const a = -std.math.tau * @as(f32, @floatFromInt(i)) / 6;
        p.* = .{ r * @cos(a), r * @sin(a) };
    }
    return out;
}

fn choose(i: usize) void {
    if (i == at) return;
    at = i;
    main.power_armed = null;
    pulse = 0;
}

fn press(wins: *layer.Windows) void {
    const before = main.power_armed;
    if (!main.choosePower(wins, at)) return leave();
    if (main.power_armed != before) {
        armed_for = 0;
        pulse = 0;
    }
}

fn leave() void {
    if (parting) return;
    parting = true;
    main.power_armed = null;
}

fn input(wins: *layer.Windows, eye: hud.Pen) void {
    for (dvui.events()) |*e| {
        if (e.handled or parting) continue;
        switch (e.evt) {
            .key => |k| {
                if (k.action == .up) continue;
                switch (k.code) {
                    .left, .up => choose(at -| 1),
                    .right, .down => choose(@min(at + 1, count - 1)),
                    .enter, .kp_enter => if (k.action == .down) press(wins),
                    .escape => leave(),
                    else => continue,
                }
                e.handled = true;
            },
            .mouse => |m| {
                const x = (m.p.x - eye.x) / eye.s;
                const y = (m.p.y - eye.y) / eye.s;
                const over = if (nearest(x, y)) |s| itemAt(s) else null;
                switch (m.action) {
                    .motion => {
                        mouse = m.p;
                        if (over) |i| choose(i);
                    },
                    .press => if (m.button == .left) {
                        const i = over orelse return leave();
                        if (i == at) press(wins) else choose(i);
                    } else leave(),
                    else => {},
                }
                e.handled = true;
            },
            else => {},
        }
    }
}

fn toward(v: *f32, to: f32, rate: f32, dt: f32) bool {
    v.* = if (@abs(to - v.*) < 0.002 or !main.moving()) to else v.* + (to - v.*) * (1 - @exp(-dt * rate));
    return v.* != to;
}

fn advance() bool {
    const now = main.nowNs();
    const dt: f32 = if (last == 0) 0 else @min(0.05, @as(f32, @floatFromInt(now - last)) / std.time.ns_per_s);
    last = now;
    var busy = false;
    if (!main.moving()) {
        part = if (parting) 0 else 1;
        pulse = 1;
    } else {
        part = std.math.clamp(part + if (parting) -dt / 0.18 else dt / 0.5, 0, 1);
        pulse = @min(1, pulse + dt * 1.2);
        busy = part != @as(f32, if (parting) 0 else 1) or pulse < 1;
    }
    armed_for += dt;
    if (toward(&glide, @floatFromInt(at), 11, dt)) busy = true;
    for (&lit, 0..) |*v, i| if (toward(v, if (i == at) 1 else 0, 13, dt)) {
        busy = true;
    };
    for (&heat) |*col| for (col) |*v| if (v.* > 0) {
        v.* = if (v.* < 0.01) 0 else v.* * @exp(-dt * 1.6);
        busy = true;
    };
    return busy;
}

pub fn frame(wins: *layer.Windows) bool {
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    const rs = over.data().contentRectScale();
    const w = rs.r.w / rs.s;
    const h = rs.r.h / rs.s;
    const k = @min(w / 1920, h / 1080);
    const eye: hud.Pen = .{ .x = rs.r.x + rs.r.w / 2, .y = rs.r.y + rs.r.h * middle, .s = rs.s * k };
    input(wins, eye);
    if (advance()) dvui.refresh(null, @src(), null) else if (main.power_armed != null and main.moving()) dvui.timer(over.data().id, 33 * std.time.us_per_ms);
    if (parting and part <= 0) return false;
    const seen = if (parting) part * part else hud.easeOut(part);
    if (main.moving() and !parting and seen > 0.6) if (mouse) |m| {
        const s = nearest((m.x - eye.x) / eye.s, (m.y - eye.y) / eye.s);
        if (!std.meta.eql(s, under)) if (s) |x| {
            warm(x, 1);
            for (around(x)) |n| warm(n, 0.42);
            dvui.refresh(null, @src(), null);
        };
        under = s;
    };
    rs.r.fill(.all(0), .{ .color = .{ .color = (Color{ .r = 5, .g = 7, .b = 10, .a = 255 }).opacity(0.72 * seen) } });
    draw(eye, seen, w / k / 2, h / k);
    label(rs, eye, k, seen, h / k);
    return true;
}

fn draw(eye: hud.Pen, seen: f32, half: f32, whole: f32) void {
    const x0 = itemX(glide);
    const armed = main.power_armed != null;
    const cols: i32 = @min(reach[0], @as(i32, @ceil(half / step)) + 1);
    var c = -cols;
    while (c <= cols) : (c += 1) {
        var row: i32 = -reach[1];
        while (row <= reach[1]) : (row += 1) {
            const s: Spot = .{ .c = c, .w = row };
            const p = place(s);
            if (p[1] < -whole * middle - radius or p[1] > whole * (1 - middle) + radius) continue;
            const u = hud.easeOut(seen * 2.1 - std.math.hypot(p[0], p[1]) / 950);
            if (u <= 0) continue;
            const pen = eye.moved(p[0], p[1]);
            const away = std.math.hypot(p[0] - x0, p[1]);
            const crest = (away - pulse * 1500) / 90;
            const wave = @exp(-crest * crest) * (1 - pulse);
            const near = @exp(-(away / 210) * (away / 210));
            if (itemAt(s)) |i| {
                const z = lit[i];
                const shape = hexagon((radius - 6) * u * (1 + z * 0.12));
                pen.fill(&shape, (Color{ .r = 44, .g = 47, .b = 53, .a = 242 }).lerp(hud.plate, z));
                pen.stroke(&shape, 1.5, ink(0.07 + near * 0.2 + wave * 0.6), true);
                launcher.actIcon(pen.scaled(mix(2.3, 3, z) * u / (27.0 / 24.0)), i, if (z > 0.5) hud.plate_ink else hud.ink);
                continue;
            }
            const hot = std.math.pow(f32, heat[@intCast(c + reach[0])][@intCast(row + reach[1])], 1.6);
            const shape = hexagon((radius - 6) * u);
            pen.fill(&shape, ink(0.012 + near * 0.07 + wave * 0.22 + hot * 0.085));
            const beat = 0.5 + 0.5 * @sin(armed_for * 6 - away / 70);
            pen.stroke(&shape, 1.5, if (armed) hud.accent.opacity(0.05 + beat * 0.4 * @exp(-away / 520)) else ink(0.07 + near * 0.2 + wave * 0.6 + hot * 0.2), true);
        }
    }
}

fn label(rs: dvui.RectScale, eye: hud.Pen, k: f32, seen: f32, whole: f32) void {
    const shown = hud.easeOut(seen * 2 - 1);
    if (shown <= 0) return;
    const before = dvui.alpha(shown);
    defer dvui.alphaSet(before);
    const armed = main.power_armed == at;
    const words = if (armed) "もう一度押す" else main.power_items[at].label;
    const font = hud.font(92 * k);
    const size = font.textSize(words);
    const pen = eye.moved(0, whole * (868.0 / 1080.0 - middle));
    const half = size.w / k / 2 + 90;
    pen.fill(&.{ .{ -half + 46, -60 }, .{ -half, 0 }, .{ -half + 46, 60 }, .{ half - 46, 60 }, .{ half, 0 }, .{ half - 46, -60 } }, Color{ .r = 5, .g = 7, .b = 10, .a = 184 });
    const r: dvui.Rect.Physical = .{ .x = pen.x - size.w * rs.s / 2, .y = pen.y - size.h * rs.s / 2, .w = size.w * rs.s + 2, .h = size.h * rs.s };
    dvui.renderText(.{ .font = font, .text = words, .rs = .{ .r = r, .s = rs.s }, .color = if (armed) hud.accent else hud.ink }) catch {};
}

test "the cell under a point is the one whose middle is closest" {
    const t = std.testing;
    try t.expectEqual(Spot{ .c = 0, .w = 0 }, nearest(3, -5).?);
    for ([_]Spot{ .{ .c = 3, .w = -2 }, .{ .c = -4, .w = 1 }, .{ .c = 1, .w = 0 } }) |s| {
        const p = place(s);
        try t.expectEqual(s, nearest(p[0] + 20, p[1] - 20).?);
        for (around(s)) |n| {
            const q = place(n);
            try t.expectApproxEqAbs(high, std.math.hypot(q[0] - p[0], q[1] - p[1]), 0.01);
        }
    }
}

test "the five items are in the middle row" {
    const t = std.testing;
    for (0..count) |i| {
        const x = itemX(@floatFromInt(i));
        try t.expectEqual(i, itemAt(nearest(x, 0).?).?);
    }
    try t.expectEqual(null, itemAt(.{ .c = 1, .w = 0 }));
    try t.expectEqual(null, itemAt(.{ .c = 6, .w = 0 }));
}
