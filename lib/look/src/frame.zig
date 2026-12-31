const std = @import("std");
const dvui = @import("dvui");
const look = @import("look.zig");

const sdl = dvui.backend.c;

var handle: ?*sdl.SDL_Window = null;
var grip: f32 = 0;
var solids: [64]dvui.Rect = undefined;
var solid_count: usize = 0;
var scale: f32 = 1;
pub var fixed = false;

pub fn open(win: *dvui.Window) void {
    handle = win.backend.impl.window;
    _ = sdl.SDL_SetWindowBordered(handle, false);
    _ = sdl.SDL_SetWindowHitTest(handle, &hitTest, null);
    _ = sdl.SDL_ShowWindow(handle);
}

fn hitTest(_: ?*sdl.SDL_Window, at: [*c]const sdl.SDL_Point, _: ?*anyopaque) callconv(.c) sdl.SDL_HitTestResult {
    const x: f32 = @floatFromInt(at.*.x);
    const y: f32 = @floatFromInt(at.*.y);
    if (y >= grip) return sdl.SDL_HITTEST_NORMAL;
    for (solids[0..solid_count]) |r| {
        if (x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h) return sdl.SDL_HITTEST_NORMAL;
    }
    return sdl.SDL_HITTEST_DRAGGABLE;
}

pub fn begin() void {
    var w: c_int = 0;
    _ = sdl.SDL_GetWindowSize(handle, &w, null);
    const drawn = dvui.windowRectPixels();
    scale = @as(f32, @floatFromInt(w)) / @max(1, drawn.w);
    var now: [2]c_int = .{ 0, 0 };
    if (sdl.SDL_GetWindowSizeInPixels(handle, &now[0], &now[1]) and (@as(f32, @floatFromInt(now[0])) != drawn.w or @as(f32, @floatFromInt(now[1])) != drawn.h)) dvui.refresh(null, @src(), null);
    solid_count = 0;
    look.watchKeys();
}

pub fn solid(r: dvui.Rect.Physical) void {
    if (solid_count == solids.len) return;
    solids[solid_count] = .{ .x = r.x * scale, .y = r.y * scale, .w = r.w * scale, .h = r.h * scale };
    solid_count += 1;
}

fn covered() bool {
    for (dvui.currentWindow().subwindows.stack.items[1..]) |w| if (w.used) return true;
    return false;
}

pub fn end(height: f32) void {
    grip = if (covered()) 0 else height * dvui.windowNaturalScale() * scale;
}

pub fn flags() sdl.SDL_WindowFlags {
    return sdl.SDL_GetWindowFlags(handle);
}

pub fn resting() bool {
    return flags() & (sdl.SDL_WINDOW_MINIMIZED | sdl.SDL_WINDOW_OCCLUDED | sdl.SDL_WINDOW_HIDDEN) != 0;
}

fn control(which: look.Control, name: []const u8, idx: usize) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = idx, .background = false, .margin = .{ .w = 4 }, .padding = .{}, .min_size_content = .{ .w = 28, .h = 28 }, .gravity_y = 0.5, .label = .{ .text = name } });
    defer bw.deinit();
    bw.processEvents();
    const lit = look.glide(bw.data().id, "lit", if (look.aimed(&bw)) 1 else 0, 0.18);
    look.control(.middle(bw.data().contentRectScale()), which, look.easeOut(lit));
    return bw.clicked();
}

pub fn controls() bool {
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .gravity_y = 0.5 });
    defer box.deinit();
    solid(box.data().borderRectScale().r);
    if (!fixed and control(.minimize, "最小化", 0)) _ = sdl.SDL_MinimizeWindow(handle);
    if (!fixed and control(.maximize, "最大化", 1)) _ = if (flags() & sdl.SDL_WINDOW_MAXIMIZED != 0) sdl.SDL_RestoreWindow(handle) else sdl.SDL_MaximizeWindow(handle);
    return control(.close, "閉じる", 2);
}

pub fn askClose() void {
    var e: sdl.SDL_Event = std.mem.zeroes(sdl.SDL_Event);
    e.window = .{ .type = sdl.SDL_EVENT_WINDOW_CLOSE_REQUESTED, .windowID = sdl.SDL_GetWindowID(handle) };
    _ = sdl.SDL_PushEvent(&e);
}

pub fn menu(over: *dvui.WidgetData) void {
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .mouse or e.evt.mouse.action != .press or e.evt.mouse.button != .right) continue;
        if (!dvui.eventMatchSimple(e, over)) continue;
        e.handle(@src(), over);
        var x: f32 = 0;
        var y: f32 = 0;
        _ = sdl.SDL_GetMouseState(&x, &y);
        _ = sdl.SDL_ShowWindowSystemMenu(handle, @intFromFloat(x), @intFromFloat(y));
    }
}
