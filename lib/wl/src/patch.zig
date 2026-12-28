const std = @import("std");

const Proxy = opaque {};
const Display = opaque {};
const Queue = opaque {};

const Interface = extern struct {
    name: [*:0]const u8,
    version: c_int,
    method_count: c_int,
    methods: ?[*]const Message,
    event_count: c_int,
    events: ?[*]const Message,
};
const Message = extern struct { name: [*:0]const u8, signature: [*:0]const u8, types: [*]const ?*const Interface };
const Arg = extern union { i: i32, u: u32, s: ?[*:0]const u8, o: ?*anyopaque, h: c_int, n: u32 };

const Lib = struct {
    wl_proxy_marshal_array_flags: *const fn (*Proxy, u32, ?*const Interface, u32, u32, [*]Arg) callconv(.c) ?*Proxy,
    wl_proxy_add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    wl_proxy_destroy: *const fn (*Proxy) callconv(.c) void,
    wl_proxy_get_version: *const fn (*Proxy) callconv(.c) u32,
    wl_proxy_create_wrapper: *const fn (*anyopaque) callconv(.c) ?*Proxy,
    wl_event_queue_destroy: *const fn (*Queue) callconv(.c) void,
    wl_proxy_wrapper_destroy: *const fn (*Proxy) callconv(.c) void,
    wl_proxy_set_queue: *const fn (*Proxy, *Queue) callconv(.c) void,
    wl_display_create_queue: *const fn (*Display) callconv(.c) ?*Queue,
    wl_display_roundtrip_queue: *const fn (*Display, *Queue) callconv(.c) c_int,
    wl_display_dispatch_queue: *const fn (*Display, *Queue) callconv(.c) c_int,
    wl_display_flush: *const fn (*Display) callconv(.c) c_int,
    wl_registry_interface: *const Interface,
    wl_compositor_interface: *const Interface,
    wl_subcompositor_interface: *const Interface,
    wl_subsurface_interface: *const Interface,
    wl_surface_interface: *const Interface,
    wl_region_interface: *const Interface,
    wl_shm_interface: *const Interface,
    wl_shm_pool_interface: *const Interface,
    wl_buffer_interface: *const Interface,
    wl_callback_interface: *const Interface,
};
var lib: Lib = undefined;

const none = [_]?*const Interface{ null, null, null, null };
const viewport_interface: Interface = .{
    .name = "wp_viewport",
    .version = 1,
    .method_count = 3,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "set_source", .signature = "ffff", .types = &none },
        .{ .name = "set_destination", .signature = "ii", .types = &none },
    },
    .event_count = 0,
    .events = &[_]Message{},
};
const viewporter_interface: Interface = .{
    .name = "wp_viewporter",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "get_viewport", .signature = "no", .types = &[_]?*const Interface{ &viewport_interface, null } },
    },
    .event_count = 0,
    .events = &[_]Message{},
};

fn load() bool {
    const so = std.c.dlopen("libwayland-client.so.0", .{ .NOW = true }) orelse return false;
    inline for (@typeInfo(Lib).@"struct".field_names) |name| @field(lib, name) = @ptrCast(@alignCast(std.c.dlsym(so, name) orelse return false));
    return true;
}

fn call(p: *Proxy, op: u32, made: ?*const Interface, args: []const Arg) ?*Proxy {
    var buf: [8]Arg = undefined;
    @memcpy(buf[0..args.len], args);
    return lib.wl_proxy_marshal_array_flags(p, op, made, lib.wl_proxy_get_version(p), 0, &buf);
}

pub const Paint = struct {
    pixels: []u32,
    w: u32,
    h: u32,
    cx: f32,
    cy: f32,
    scale: f32,
    now: i128,
};

pub const Place = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    cx: f32 = 0,
    cy: f32 = 0,
    density: f32 = 1,
    scale: f32 = 1,
    shown: bool = false,
    covers: [most_covers][4]f32 = @splat(@splat(0)),
    cover_n: usize = 0,

    pub fn cover(self: *Place, x0: f32, y0: f32, x1: f32, y1: f32) void {
        if (self.cover_n == most_covers) return;
        const x = @as(f32, @floatFromInt(self.x)) * self.density;
        const y = @as(f32, @floatFromInt(self.y)) * self.density;
        const w = @as(f32, @floatFromInt(self.w)) * self.density;
        const h = @as(f32, @floatFromInt(self.h)) * self.density;
        const r = [4]f32{ @round(@max(0, x0 - x)), @round(@max(0, y0 - y)), @round(@min(w, x1 - x)), @round(@min(h, y1 - y)) };
        if (r[0] >= r[2] or r[1] >= r[3]) return;
        self.covers[self.cover_n] = r;
        self.cover_n += 1;
    }
};

pub const most_covers = 48;
const count = 3;

pub const Patch = struct {
    gpa: std.mem.Allocator,
    display: *Display,
    queue: *Queue,
    parent: *Proxy,
    draw: *const fn (Paint) void,
    wait_ns: u64,
    compositor: ?*Proxy = null,
    subcompositor: ?*Proxy = null,
    shm: ?*Proxy = null,
    viewporter: ?*Proxy = null,
    surface: *Proxy = undefined,
    subsurface: *Proxy = undefined,
    viewport: ?*Proxy = null,
    lock: std.c.pthread_mutex_t = .{},
    bell: std.c.pthread_cond_t = .{},
    place: Place = .{},
    turn: u32 = 0,
    memory: []align(std.heap.page_size_min) u8 = &.{},
    buffers: [count]?*Proxy = @splat(null),
    size: [2]u32 = .{ 0, 0 },
    next: usize = 0,
    waiting: bool = false,
    drawn: bool = false,
    tied: bool = false,
    ending: bool = false,
    frame: ?*Proxy = null,
    registry: ?*Proxy = null,
    alarm: ?*Proxy = null,

    const registry_listener = [_]*const anyopaque{ @ptrCast(&global), @ptrCast(&gone) };
    const frame_listener = [_]*const anyopaque{@ptrCast(&done)};
    const alarm_listener = [_]*const anyopaque{@ptrCast(&rang)};

    pub fn start(gpa: std.mem.Allocator, display: *anyopaque, parent: *anyopaque, wait_ms: u32, draw: *const fn (Paint) void) ?*Patch {
        if (!load()) return null;
        const d: *Display = @ptrCast(display);
        const queue = lib.wl_display_create_queue(d) orelse return null;
        const self = gpa.create(Patch) catch return null;
        self.* = .{ .gpa = gpa, .display = d, .queue = queue, .parent = @ptrCast(parent), .draw = draw, .wait_ns = @as(u64, wait_ms) * std.time.ns_per_ms };
        const door = lib.wl_proxy_create_wrapper(display) orelse return null;
        defer lib.wl_proxy_wrapper_destroy(door);
        lib.wl_proxy_set_queue(door, queue);
        const registry = call(door, 1, lib.wl_registry_interface, &.{.{ .n = 0 }}) orelse return null;
        _ = lib.wl_proxy_add_listener(registry, &registry_listener, self);
        if (lib.wl_display_roundtrip_queue(d, queue) < 0) return null;
        self.registry = registry;
        const sub = self.subcompositor orelse return null;
        const comp = self.compositor orelse return null;
        if (self.shm == null) return null;
        self.surface = call(comp, 0, lib.wl_surface_interface, &.{.{ .n = 0 }}) orelse return null;
        self.subsurface = call(sub, 1, lib.wl_subsurface_interface, &.{ .{ .n = 0 }, .{ .o = self.surface }, .{ .o = self.parent } }) orelse return null;
        _ = call(self.subsurface, 5, null, &.{});
        if (call(comp, 1, lib.wl_region_interface, &.{.{ .n = 0 }})) |region| {
            _ = call(self.surface, 5, null, &.{.{ .o = region }});
            var empty = [_]Arg{.{ .u = 0 }};
            _ = lib.wl_proxy_marshal_array_flags(region, 0, null, lib.wl_proxy_get_version(region), 1, &empty);
        }
        if (self.viewporter) |v| self.viewport = call(v, 1, &viewport_interface, &.{ .{ .n = 0 }, .{ .o = self.surface } });
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
        t.detach();
        return self;
    }

    pub fn set(self: *Patch, place: Place) bool {
        _ = std.c.pthread_mutex_lock(&self.lock);
        defer _ = std.c.pthread_mutex_unlock(&self.lock);
        self.untie();
        if (std.meta.eql(place, self.place)) return false;
        if (place.x != self.place.x or place.y != self.place.y) _ = call(self.subsurface, 1, null, &.{ .{ .i = place.x }, .{ .i = place.y } });
        self.place = place;
        self.turn +%= 1;
        _ = std.c.pthread_cond_signal(&self.bell);
        return true;
    }

    fn untie(self: *Patch) void {
        if (!self.tied) return;
        self.tied = false;
        _ = call(self.subsurface, 5, null, &.{});
        self.turn +%= 1;
        _ = std.c.pthread_cond_signal(&self.bell);
    }

    pub fn swap(self: *Patch, place: Place) bool {
        _ = std.c.pthread_mutex_lock(&self.lock);
        defer _ = std.c.pthread_mutex_unlock(&self.lock);
        self.untie();
        const same = std.meta.eql(place, self.place);
        if (place.shown == self.place.shown and (same or !place.shown)) return false;
        if (place.shown != self.place.shown) _ = call(self.subsurface, 4, null, &.{});
        if (place.x != self.place.x or place.y != self.place.y) _ = call(self.subsurface, 1, null, &.{ .{ .i = place.x }, .{ .i = place.y } });
        const turned = place.shown != self.place.shown;
        self.place = place;
        if (turned) {
            self.tied = true;
            self.paint();
        }
        self.turn +%= 1;
        _ = std.c.pthread_cond_signal(&self.bell);
        return true;
    }

    pub fn stop(self: *Patch) void {
        _ = std.c.pthread_mutex_lock(&self.lock);
        defer _ = std.c.pthread_mutex_unlock(&self.lock);
        @atomicStore(bool, &self.ending, true, .release);
        self.turn +%= 1;
        if (lib.wl_proxy_create_wrapper(self.display)) |door| {
            lib.wl_proxy_set_queue(door, self.queue);
            self.alarm = call(door, 0, lib.wl_callback_interface, &.{.{ .n = 0 }});
            if (self.alarm) |a| _ = lib.wl_proxy_add_listener(a, &alarm_listener, self);
            lib.wl_proxy_wrapper_destroy(door);
            _ = lib.wl_display_flush(self.display);
        }
        _ = std.c.pthread_cond_signal(&self.bell);
    }

    fn away(p: ?*Proxy, op: ?u32) void {
        const x = p orelse return;
        const o = op orelse return lib.wl_proxy_destroy(x);
        var args = [_]Arg{.{ .u = 0 }};
        _ = lib.wl_proxy_marshal_array_flags(x, o, null, lib.wl_proxy_get_version(x), 1, &args);
    }

    fn finish(self: *Patch) void {
        if (self.alarm) |a| lib.wl_proxy_destroy(a);
        away(self.frame, null);
        for (self.buffers) |b| away(b, 0);
        away(self.viewport, 0);
        away(self.subsurface, 0);
        away(self.surface, 0);
        away(self.viewporter, 0);
        away(self.subcompositor, 0);
        away(self.shm, null);
        away(self.compositor, null);
        away(self.registry, null);
        if (self.memory.len > 0) std.posix.munmap(self.memory);
        _ = lib.wl_display_flush(self.display);
        lib.wl_event_queue_destroy(self.queue);
        self.gpa.destroy(self);
    }

    fn run(self: *Patch) void {
        while (true) {
            _ = std.c.pthread_mutex_lock(&self.lock);
            while ((self.tied or (!self.place.shown and !self.drawn)) and !self.ending) _ = std.c.pthread_cond_wait(&self.bell, &self.lock);
            if (self.ending) {
                _ = std.c.pthread_mutex_unlock(&self.lock);
                return self.finish();
            }
            self.paint();
            const turn = self.turn;
            _ = std.c.pthread_mutex_unlock(&self.lock);
            _ = lib.wl_display_flush(self.display);
            while (self.waiting and !@atomicLoad(bool, &self.ending, .acquire)) if (lib.wl_display_dispatch_queue(self.display, self.queue) < 0) return;
            const rest = self.wait_ns - @as(u64, @intCast(@mod(clock(.MONOTONIC), self.wait_ns)));
            var until: std.c.timespec = undefined;
            _ = std.c.clock_gettime(.REALTIME, &until);
            const at = @as(u64, @intCast(until.nsec)) + rest;
            until.sec += @intCast(at / std.time.ns_per_s);
            until.nsec = @intCast(at % std.time.ns_per_s);
            _ = std.c.pthread_mutex_lock(&self.lock);
            while (self.turn == turn) if (std.c.pthread_cond_timedwait(&self.bell, &self.lock, &until) != .SUCCESS) break;
            _ = std.c.pthread_mutex_unlock(&self.lock);
        }
    }

    fn paint(self: *Patch) void {
        const p = self.place;
        const w: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(@max(1, p.w))) * p.density));
        const h: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(@max(1, p.h))) * p.density));
        if (w != self.size[0] or h != self.size[1]) self.resize(w, h) catch return;
        const one = @as(usize, w) * h * 4;
        const bytes = self.memory[self.next * one ..][0..one];
        const pixels: []u32 = @alignCast(std.mem.bytesAsSlice(u32, bytes));
        @memset(pixels, 0);
        self.drawn = p.shown;
        if (p.shown) self.draw(.{ .pixels = pixels, .w = w, .h = h, .cx = p.cx, .cy = p.cy, .scale = p.scale, .now = clock(.MONOTONIC) });
        for (p.covers[0..p.cover_n]) |r| {
            const x0: usize = @min(w, @as(usize, @round(r[0])));
            const x1: usize = @min(w, @as(usize, @round(r[2])));
            for (@min(h, @as(usize, @round(r[1])))..@min(h, @as(usize, @round(r[3])))) |y| @memset(pixels[y * w + x0 .. y * w + x1], 0);
        }
        if (self.viewport) |v| _ = call(v, 2, null, &.{ .{ .i = @max(1, p.w) }, .{ .i = @max(1, p.h) } });
        _ = call(self.surface, 1, null, &.{ .{ .o = self.buffers[self.next] }, .{ .i = 0 }, .{ .i = 0 } });
        _ = call(self.surface, 9, null, &.{ .{ .i = 0 }, .{ .i = 0 }, .{ .i = @intCast(w) }, .{ .i = @intCast(h) } });
        if (self.frame == null) if (call(self.surface, 3, lib.wl_callback_interface, &.{.{ .n = 0 }})) |f| {
            self.waiting = true;
            self.frame = f;
            _ = lib.wl_proxy_add_listener(f, &frame_listener, self);
        };
        _ = call(self.surface, 6, null, &.{});
        self.next = (self.next + 1) % count;
    }

    fn resize(self: *Patch, w: u32, h: u32) !void {
        for (&self.buffers) |*b| if (b.*) |old| {
            var args = [_]Arg{.{ .u = 0 }};
            _ = lib.wl_proxy_marshal_array_flags(old, 0, null, lib.wl_proxy_get_version(old), 1, &args);
            b.* = null;
        };
        if (self.memory.len > 0) std.posix.munmap(self.memory);
        self.memory = &.{};
        self.size = .{ 0, 0 };
        const one = @as(usize, w) * h * 4;
        const fd = std.c.memfd_create("tamamo-patch", 1);
        if (fd < 0) return error.Memory;
        defer _ = std.c.close(fd);
        if (std.c.ftruncate(fd, @intCast(one * count)) != 0) return error.Memory;
        self.memory = try std.posix.mmap(null, one * count, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        const pool = call(self.shm.?, 0, lib.wl_shm_pool_interface, &.{ .{ .n = 0 }, .{ .h = fd }, .{ .i = @intCast(one * count) } }) orelse return error.Memory;
        for (&self.buffers, 0..) |*b, i| b.* = call(pool, 0, lib.wl_buffer_interface, &.{ .{ .n = 0 }, .{ .i = @intCast(one * i) }, .{ .i = @intCast(w) }, .{ .i = @intCast(h) }, .{ .i = @intCast(w * 4) }, .{ .u = 0 } });
        var args = [_]Arg{.{ .u = 0 }};
        _ = lib.wl_proxy_marshal_array_flags(pool, 1, null, lib.wl_proxy_get_version(pool), 1, &args);
        self.size = .{ w, h };
        self.next = 0;
    }

    fn global(data: ?*anyopaque, registry: *Proxy, name: u32, id: [*:0]const u8, version: u32) callconv(.c) void {
        const self: *Patch = @ptrCast(@alignCast(data.?));
        const is = std.mem.span(id);
        const wants = .{ .{ "wl_compositor", "compositor", lib.wl_compositor_interface, 4 }, .{ "wl_subcompositor", "subcompositor", lib.wl_subcompositor_interface, 1 }, .{ "wl_shm", "shm", lib.wl_shm_interface, 1 }, .{ "wp_viewporter", "viewporter", &viewporter_interface, 1 } };
        inline for (wants) |want| if (std.mem.eql(u8, is, want[0])) {
            const v: u32 = @min(version, want[3]);
            var args = [_]Arg{ .{ .u = name }, .{ .s = want[0] }, .{ .u = v }, .{ .n = 0 } };
            @field(self, want[1]) = lib.wl_proxy_marshal_array_flags(registry, 0, want[2], v, 0, &args);
        };
    }

    fn gone(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}

    fn rang(data: ?*anyopaque, callback: *Proxy, _: u32) callconv(.c) void {
        const self: *Patch = @ptrCast(@alignCast(data.?));
        self.alarm = null;
        lib.wl_proxy_destroy(callback);
    }

    fn done(data: ?*anyopaque, callback: *Proxy, _: u32) callconv(.c) void {
        const self: *Patch = @ptrCast(@alignCast(data.?));
        self.waiting = false;
        self.frame = null;
        lib.wl_proxy_destroy(callback);
    }
};

pub fn clock(which: std.c.clockid_t) i128 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(which, &ts);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}
