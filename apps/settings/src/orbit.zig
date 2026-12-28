const std = @import("std");
const dvui = @import("dvui");
const patch = @import("tamamo_patch");
const look = @import("tamamo_look");

const sdl = dvui.backend.c;

pub const wait_ms = 80;

var near: ?*patch.Patch = null;
var wide: ?*patch.Patch = null;
var density: f32 = 1;
var moving = false;
var window: ?*sdl.SDL_Window = null;

pub fn now() i128 {
    return patch.clock(.MONOTONIC);
}

pub fn open(win: *sdl.SDL_Window) void {
    window = win;
    const display = sdl.SDL_GetPointerProperty(sdl.SDL_GetGlobalProperties(), sdl.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return;
    const surface = sdl.SDL_GetPointerProperty(sdl.SDL_GetWindowProperties(win), sdl.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null) orelse return;
    const a = std.heap.c_allocator;
    wide = patch.Patch.start(a, display, surface, wait_ms, &paintWide) orelse return;
    near = patch.Patch.start(a, display, surface, wait_ms, &paintNear);
}

pub fn apart() bool {
    return near != null and wide != null;
}

pub fn begin(turning: bool) void {
    moving = turning;
    density = @max(0.5, sdl.SDL_GetWindowPixelDensity(window));
}

const Handover = struct {
    frames: u8 = 0,

    fn step(self: *Handover, p: *patch.Patch, place: patch.Place) bool {
        const changed = p.set(place);
        if (!place.shown) self.frames = 0 else if (self.frames < 3) self.frames += 1;
        if (changed or (place.shown and self.frames < 3)) dvui.refresh(null, @src(), null);
        return self.frames >= 3;
    }
};

var near_step: Handover = .{};
var wide_step: Handover = .{};

fn placed(cx: f32, cy: f32, scale: f32, x0: f32, y0: f32, x1: f32, y1: f32) patch.Place {
    const x = @floor(x0 / density);
    const y = @floor(y0 / density);
    return .{
        .x = @intFromFloat(x),
        .y = @intFromFloat(y),
        .w = @intFromFloat(@max(1, @ceil(x1 / density) - x)),
        .h = @intFromFloat(@max(1, @ceil(y1 / density) - y)),
        .cx = cx - x * density,
        .cy = cy - y * density,
        .density = density,
        .scale = scale,
        .shown = true,
    };
}

pub fn ring(p: look.Pen, steady: bool) bool {
    const s = near orelse return false;
    const r = 30 * p.s;
    var place = placed(p.x, p.y, p.s, p.x - r, p.y - r, p.x + r, p.y + r);
    place.shown = steady and moving;
    return near_step.step(s, place);
}

const reach = 219;

var due: ?struct { p: look.Pen, whole: dvui.Rect.Physical } = null;
var hidden: [patch.most_covers]dvui.Rect.Physical = undefined;
var hidden_n: usize = 0;

pub fn drift(p: look.Pen, whole: dvui.Rect.Physical) bool {
    if (wide == null) return false;
    due = .{ .p = p, .whole = whole };
    hidden_n = 0;
    dvui.covers.heard = &heard;
    return wide_step.frames >= 3;
}

fn heard(r: dvui.Rect.Physical, alpha: u8) void {
    if (alpha < 200 or hidden_n == hidden.len) return;
    const d = due orelse return;
    const seen = r.intersect(dvui.clipGet());
    if (seen.empty() or seen.x + seen.w <= d.p.x - reach * d.p.s or seen.y >= d.p.y + reach * d.p.s) return;
    hidden[hidden_n] = seen;
    hidden_n += 1;
}

pub fn end() void {
    dvui.covers.heard = null;
    const s = wide orelse return;
    const d = due orelse return;
    due = null;
    const p = d.p;
    const whole = d.whole;
    var place = placed(p.x, p.y, p.s, @max(whole.x, p.x - reach * p.s), whole.y, whole.x + whole.w, @min(whole.y + whole.h, p.y + reach * p.s));
    place.w = @min(place.w, @as(i32, @intFromFloat((whole.x + whole.w) / density)) - place.x);
    place.shown = moving;
    for (hidden[0..hidden_n]) |r| place.cover(r.x, r.y, r.x + r.w, r.y + r.h);
    const was = wide_step.frames;
    if (wide_step.step(s, place) and was < 3) dvui.refresh(null, @src(), null);
}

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

fn paintNear(p: patch.Paint) void {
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

fn paintWide(p: patch.Paint) void {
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
                const near_dot = half((d[2] - std.math.hypot(x - d[0], y - d[1])) * s);
                if (near_dot > 0) out.* = mix(0xf3f2ee, near_dot * 33.0 / 255.0);
            }
        }
    }
}
