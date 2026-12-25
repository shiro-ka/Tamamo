const std = @import("std");
const dvui = @import("dvui");

pub fn takeCtrl(code: dvui.enums.Key) bool {
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key) continue;
        const k = e.evt.key;
        if (k.action != .down or k.code != code or !k.mod.control() or k.mod.shift() or k.mod.alt()) continue;
        e.handled = true;
        return true;
    }
    return false;
}

pub fn wantsClose() bool {
    return takeCtrl(.q) or takeCtrl(.w);
}

var had_focus = false;

pub fn lostFocus() bool {
    const sdl = dvui.backend.c;
    const has = sdl.SDL_GetWindowFlags(dvui.currentWindow().backend.impl.window) & sdl.SDL_WINDOW_INPUT_FOCUS != 0;
    defer had_focus = has;
    return had_focus and !has;
}

pub var before_exit: ?*const fn () void = null;

pub fn start(io: std.Io) void {
    dropLaunchTokens(io);
    watchDisplay();
}

fn watchDisplay() void {
    const sdl = dvui.backend.c;
    const display = sdl.SDL_GetPointerProperty(sdl.SDL_GetGlobalProperties(), sdl.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return;
    const lib = std.c.dlopen("libwayland-client.so.0", .{ .NOW = true }) orelse return;
    const getFd: *const fn (*anyopaque) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "wl_display_get_fd") orelse return));
    const t = std.Thread.spawn(.{}, waitForDisplay, .{getFd(display)}) catch return;
    t.detach();
}

fn waitForDisplay(fd: i32) void {
    const linux = std.os.linux;
    var p = [_]linux.pollfd{.{ .fd = fd, .events = 0, .revents = 0 }};
    while (p[0].revents == 0) _ = linux.poll(&p, 1, -1);
    if (before_exit) |f| f();
    std.c._exit(0);
}

fn dropLaunchTokens(io: std.Io) void {
    const now = std.c.environ;
    var n: usize = 0;
    while (now[n] != null) n += 1;
    const own = std.heap.c_allocator.allocSentinel(?[*:0]u8, n, null) catch return;
    var kept: usize = 0;
    outer: for (now[0..n]) |entry| {
        const name = std.mem.sliceTo(std.mem.span(entry.?), '=');
        for ([_][]const u8{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" }) |used| if (std.mem.eql(u8, name, used)) continue :outer;
        own[kept] = entry;
        kept += 1;
    }
    own[kept] = null;
    const threaded: *std.Io.Threaded = @ptrCast(@alignCast(io.userdata));
    threaded.environ.process_environ = .{ .block = .{ .slice = own[0..kept :null] } };
}
