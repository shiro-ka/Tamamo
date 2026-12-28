const std = @import("std");
const dvui = @import("dvui");
const layer = @import("tamamo_wl");
const tamamo_theme = @import("tamamo_theme");
const SDLBackend = dvui.backend;
const c = SDLBackend.c;

pub fn makeWindow(w: u32, h: u32, title: [*:0]const u8, transparent: bool) ?*c.SDL_Window {
    const props = c.SDL_CreateProperties();
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN, true);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_HIGH_PIXEL_DENSITY_BOOLEAN, true);
    if (transparent) _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_TRANSPARENT_BOOLEAN, true);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, @max(w, 1));
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, @max(h, 1));
    _ = c.SDL_SetStringProperty(props, c.SDL_PROP_WINDOW_CREATE_TITLE_STRING, title);
    return c.SDL_CreateWindowWithProperties(props);
}

pub fn makeRenderer(window: *c.SDL_Window) ?*c.SDL_Renderer {
    const props = c.SDL_CreateProperties();
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetPointerProperty(props, c.SDL_PROP_RENDERER_CREATE_WINDOW_POINTER, window);
    const r = c.SDL_CreateRendererWithProperties(props) orelse return null;
    const pma = c.SDL_ComposeCustomBlendMode(c.SDL_BLENDFACTOR_ONE, c.SDL_BLENDFACTOR_ONE_MINUS_SRC_ALPHA, c.SDL_BLENDOPERATION_ADD, c.SDL_BLENDFACTOR_ONE, c.SDL_BLENDFACTOR_ONE_MINUS_SRC_ALPHA, c.SDL_BLENDOPERATION_ADD);
    _ = c.SDL_SetRenderDrawBlendMode(r, pma);
    return r;
}

pub fn surfaceOf(window: *c.SDL_Window) ?*anyopaque {
    return c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(window), c.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null);
}

pub const Popup = struct {
    window: *c.SDL_Window,
    renderer: *c.SDL_Renderer,
    back: SDLBackend,
    win: dvui.Window,
    surf: layer.Surface,
    since: i128 = 0,
    leaving: bool = false,
    away: f32 = 0,
    from: f32 = 0,
    slide: [2]i32 = .{ 0, 0 },

    pub fn enter(self: *Popup, now: i128, slide: [2]i32) void {
        self.since = now;
        self.slide = slide;
        self.away = 1;
        self.surf.fade(0);
        self.surf.shift(slide[0], slide[1]);
        self.surf.commit();
    }

    pub fn leave(self: *Popup, now: i128) void {
        self.since = now;
        self.leaving = true;
        self.from = self.away;
        self.surf.letClicksThrough();
        self.surf.releaseKeyboard();
    }

    pub fn step(self: *Popup, now: i128, ms: i32) bool {
        if (self.since == 0) return false;
        const whole = @as(f32, @floatFromInt(@max(1, ms))) * std.time.ns_per_ms;
        const part = @min(1, @as(f32, @floatFromInt(now - self.since)) / whole);
        const rest = (1 - part) * (1 - part) * (1 - part);
        const far = if (self.leaving) self.from + (@max(0.5, self.from) - self.from) * (1 - rest) else rest;
        self.away = if (self.leaving) self.from + (1 - self.from) * (1 - rest) else rest;
        self.surf.fade(1 - self.away);
        self.surf.shift(moved(self.slide[0], far), moved(self.slide[1], far));
        self.surf.commit();
        if (part < 1) return true;
        self.since = 0;
        return false;
    }

    fn moved(far: i32, part: f32) i32 {
        return @intFromFloat(@round(@as(f32, @floatFromInt(far)) * part));
    }

    pub fn create(gpa: std.mem.Allocator, io: std.Io, shell: *layer.Shell, opts: layer.SurfaceOptions, wake: *const fn () void, transparent: bool, id_extra: usize) ?*Popup {
        const self = gpa.create(Popup) catch return null;
        self.since = 0;
        self.leaving = false;
        self.away = 0;
        self.from = 0;
        self.slide = .{ 0, 0 };
        self.window = makeWindow(opts.width, opts.height, opts.namespace, transparent) orelse {
            gpa.destroy(self);
            return null;
        };
        const surface = surfaceOf(self.window) orelse return self.fail(gpa, false);
        if (!shell.wrap(surface, opts, &self.surf)) return self.fail(gpa, true);
        if (self.surf.ack()) |size| _ = c.SDL_SetWindowSize(self.window, @intCast(size[0]), @intCast(size[1]));
        self.surf.wake = wake;
        self.renderer = makeRenderer(self.window) orelse return self.fail(gpa, true);
        self.back = SDLBackend.init(io, self.window, self.renderer);
        self.back.clear_window_on_begin = transparent;
        self.win = dvui.Window.init(@src(), gpa, self.back.backend(), .{ .id_extra = id_extra }) catch {
            self.back.deinit();
            c.SDL_DestroyRenderer(self.renderer);
            return self.fail(gpa, true);
        };
        self.win.begin(self.win.frame_time_ns) catch {};
        tamamo_theme.apply(&self.win, io) catch {};
        _ = self.win.end(.{}) catch {};
        return self;
    }

    fn fail(self: *Popup, gpa: std.mem.Allocator, wrapped: bool) ?*Popup {
        if (wrapped) self.surf.destroy();
        c.SDL_DestroyWindow(self.window);
        gpa.destroy(self);
        return null;
    }

    pub fn destroy(self: *Popup, gpa: std.mem.Allocator) void {
        self.win.deinit();
        self.back.deinit();
        c.SDL_DestroyRenderer(self.renderer);
        self.surf.destroy();
        c.SDL_DestroyWindow(self.window);
        gpa.destroy(self);
    }
};
