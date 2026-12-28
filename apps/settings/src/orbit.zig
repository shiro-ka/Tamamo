const std = @import("std");
const dvui = @import("dvui");
const patch = @import("tamamo_patch");
const look = @import("tamamo_look");
const art = @import("tamamo_orbit");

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
    wide = patch.Patch.start(a, display, surface, wait_ms, &art.wide) orelse return;
    near = patch.Patch.start(a, display, surface, wait_ms, &art.near);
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

const reach = art.reach;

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
