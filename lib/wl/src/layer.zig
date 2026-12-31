const std = @import("std");
const link = @import("tamamo_link");

pub const Interface = extern struct {
    name: [*:0]const u8,
    version: c_int,
    method_count: c_int,
    methods: ?[*]const Message,
    event_count: c_int,
    events: ?[*]const Message,
};

pub const Message = extern struct {
    name: [*:0]const u8,
    signature: [*:0]const u8,
    types: [*]const ?*const Interface,
};

pub const Arg = extern union {
    i: i32,
    u: u32,
    s: ?[*:0]const u8,
    o: ?*anyopaque,
    n: u32,
};

pub const Proxy = opaque {};

const Wl = struct {
    marshal: *const fn (*Proxy, u32, ?*const Interface, u32, u32, [*]Arg) callconv(.c) ?*Proxy,
    add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    get_version: *const fn (*Proxy) callconv(.c) u32,
    destroy: *const fn (*Proxy) callconv(.c) void,
    roundtrip: *const fn (*Proxy) callconv(.c) c_int,
    registry_interface: *const Interface,
    compositor_interface: *const Interface,
    region_interface: *const Interface,
    callback_interface: *const Interface,
    seat_interface: *const Interface,
};

var wl: Wl = undefined;

fn load() bool {
    const lib = std.c.dlopen("libwayland-client.so.0", .{ .NOW = true }) orelse return false;
    inline for (.{
        .{ "marshal", "wl_proxy_marshal_array_flags" },
        .{ "add_listener", "wl_proxy_add_listener" },
        .{ "get_version", "wl_proxy_get_version" },
        .{ "destroy", "wl_proxy_destroy" },
        .{ "roundtrip", "wl_display_roundtrip" },
        .{ "registry_interface", "wl_registry_interface" },
        .{ "compositor_interface", "wl_compositor_interface" },
        .{ "region_interface", "wl_region_interface" },
        .{ "callback_interface", "wl_callback_interface" },
        .{ "seat_interface", "wl_seat_interface" },
    }) |pair| {
        const p = std.c.dlsym(lib, pair[1]) orelse return false;
        @field(wl, pair[0]) = @ptrCast(@alignCast(p));
    }
    return true;
}

const none = [_]?*const Interface{ null, null, null, null, null };

const layer_surface_interface: Interface = .{
    .name = "zwlr_layer_surface_v1",
    .version = 4,
    .method_count = 9,
    .methods = &[_]Message{
        .{ .name = "set_size", .signature = "uu", .types = &none },
        .{ .name = "set_anchor", .signature = "u", .types = &none },
        .{ .name = "set_exclusive_zone", .signature = "i", .types = &none },
        .{ .name = "set_margin", .signature = "iiii", .types = &none },
        .{ .name = "set_keyboard_interactivity", .signature = "u", .types = &none },
        .{ .name = "get_popup", .signature = "o", .types = &none },
        .{ .name = "ack_configure", .signature = "u", .types = &none },
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "set_layer", .signature = "2u", .types = &none },
    },
    .event_count = 2,
    .events = &[_]Message{
        .{ .name = "configure", .signature = "uuu", .types = &none },
        .{ .name = "closed", .signature = "", .types = &none },
    },
};

const layer_shell_interface: Interface = .{
    .name = "zwlr_layer_shell_v1",
    .version = 4,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "get_layer_surface", .signature = "no?ous", .types = &[_]?*const Interface{ &layer_surface_interface, null, null, null, null } },
        .{ .name = "destroy", .signature = "3", .types = &none },
    },
    .event_count = 0,
    .events = null,
};

const lock_surface_interface: Interface = .{
    .name = "ext_session_lock_surface_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "ack_configure", .signature = "u", .types = &none },
    },
    .event_count = 1,
    .events = &[_]Message{.{ .name = "configure", .signature = "uuu", .types = &none }},
};

const fade_surface_interface: Interface = .{
    .name = "wp_alpha_modifier_surface_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "set_multiplier", .signature = "u", .types = &none },
    },
    .event_count = 0,
    .events = &[_]Message{},
};

const fade_interface: Interface = .{
    .name = "wp_alpha_modifier_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "get_surface", .signature = "no", .types = &[_]?*const Interface{ &fade_surface_interface, null } },
    },
    .event_count = 0,
    .events = &[_]Message{},
};

const lock_interface: Interface = .{
    .name = "ext_session_lock_v1",
    .version = 1,
    .method_count = 3,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "get_lock_surface", .signature = "noo", .types = &[_]?*const Interface{ &lock_surface_interface, null, null } },
        .{ .name = "unlock_and_destroy", .signature = "", .types = &none },
    },
    .event_count = 2,
    .events = &[_]Message{
        .{ .name = "locked", .signature = "", .types = &none },
        .{ .name = "finished", .signature = "", .types = &none },
    },
};

const lock_manager_interface: Interface = .{
    .name = "ext_session_lock_manager_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "lock", .signature = "n", .types = &[_]?*const Interface{&lock_interface} },
    },
    .event_count = 0,
    .events = null,
};

const idle_notification_interface: Interface = .{
    .name = "ext_idle_notification_v1",
    .version = 2,
    .method_count = 1,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
    },
    .event_count = 2,
    .events = &[_]Message{
        .{ .name = "idled", .signature = "", .types = &none },
        .{ .name = "resumed", .signature = "", .types = &none },
    },
};

const idle_notifier_interface: Interface = .{
    .name = "ext_idle_notifier_v1",
    .version = 2,
    .method_count = 3,
    .methods = &[_]Message{
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "get_idle_notification", .signature = "nuo", .types = &[_]?*const Interface{ &idle_notification_interface, null, null } },
        .{ .name = "get_input_idle_notification", .signature = "2nuo", .types = &[_]?*const Interface{ &idle_notification_interface, null, null } },
    },
    .event_count = 0,
    .events = null,
};

pub const Untouched = struct {
    notifier: ?*Proxy = null,
    seat: ?*Proxy = null,
    now: bool = false,
    wake: ?*const fn () void = null,

    fn global(data: ?*anyopaque, registry: *Proxy, name: u32, iface: [*:0]const u8, version: u32) callconv(.c) void {
        const self: *Untouched = @ptrCast(@alignCast(data));
        if (std.mem.orderZ(u8, iface, idle_notifier_interface.name) == .eq and version >= 2) {
            var args = [_]Arg{ .{ .u = name }, .{ .s = idle_notifier_interface.name }, .{ .u = 2 }, .{ .n = 0 } };
            self.notifier = wl.marshal(registry, 0, &idle_notifier_interface, 2, 0, &args);
        } else if (std.mem.orderZ(u8, iface, "wl_seat") == .eq and self.seat == null) {
            var args = [_]Arg{ .{ .u = name }, .{ .s = "wl_seat" }, .{ .u = 1 }, .{ .n = 0 } };
            self.seat = wl.marshal(registry, 0, wl.seat_interface, 1, 0, &args);
        }
    }

    fn gone(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}

    fn idled(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Untouched = @ptrCast(@alignCast(data));
        self.now = true;
        if (self.wake) |f| f();
    }

    fn resumed(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Untouched = @ptrCast(@alignCast(data));
        self.now = false;
        if (self.wake) |f| f();
    }

    const registry_listener = [_]*const anyopaque{ @ptrCast(&global), @ptrCast(&gone) };
    const listener = [_]*const anyopaque{ @ptrCast(&idled), @ptrCast(&resumed) };

    pub fn start(self: *Untouched, on: *anyopaque, ms: u32, wake: *const fn () void) bool {
        if (!load()) return false;
        const display: *Proxy = @ptrCast(on);
        self.* = .{ .wake = wake };
        var args = [_]Arg{.{ .n = 0 }};
        const registry = wl.marshal(display, 1, wl.registry_interface, wl.get_version(display), 0, &args) orelse return false;
        _ = wl.add_listener(registry, &registry_listener, self);
        _ = wl.roundtrip(display);
        var fresh = [_]Arg{ .{ .n = 0 }, .{ .u = ms }, .{ .o = self.seat orelse return false } };
        const p = wl.marshal(self.notifier orelse return false, 2, &idle_notification_interface, 2, 0, &fresh) orelse return false;
        _ = wl.add_listener(p, &listener, self);
        return true;
    }
};

pub const Lock = struct {
    display: *Proxy,
    manager: ?*Proxy = null,
    lock: ?*Proxy = null,
    locked: bool = false,
    finished: bool = false,
    wake: ?*const fn () void = null,

    fn global(data: ?*anyopaque, registry: *Proxy, name: u32, iface: [*:0]const u8, _: u32) callconv(.c) void {
        const self: *Lock = @ptrCast(@alignCast(data));
        if (std.mem.orderZ(u8, iface, lock_manager_interface.name) != .eq) return;
        var args = [_]Arg{ .{ .u = name }, .{ .s = lock_manager_interface.name }, .{ .u = 1 }, .{ .n = 0 } };
        self.manager = wl.marshal(registry, 0, &lock_manager_interface, 1, 0, &args);
    }

    fn gone(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}

    fn onLocked(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Lock = @ptrCast(@alignCast(data));
        self.locked = true;
        if (self.wake) |f| f();
    }

    fn onFinished(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Lock = @ptrCast(@alignCast(data));
        self.finished = true;
        if (self.wake) |f| f();
    }

    const registry_listener = [_]*const anyopaque{ @ptrCast(&global), @ptrCast(&gone) };
    const listener = [_]*const anyopaque{ @ptrCast(&onLocked), @ptrCast(&onFinished) };

    pub fn start(self: *Lock, display: *anyopaque, wake: *const fn () void) bool {
        if (!load()) return false;
        self.* = .{ .display = @ptrCast(display), .wake = wake };
        var args = [_]Arg{.{ .n = 0 }};
        const registry = wl.marshal(self.display, 1, wl.registry_interface, wl.get_version(self.display), 0, &args) orelse return false;
        _ = wl.add_listener(registry, &registry_listener, self);
        _ = wl.roundtrip(self.display);
        var fresh = [_]Arg{.{ .n = 0 }};
        self.lock = wl.marshal(self.manager orelse return false, 1, &lock_interface, 1, 0, &fresh);
        _ = wl.add_listener(self.lock orelse return false, &listener, self);
        return true;
    }

    pub fn wrap(self: *Lock, surface: *anyopaque, output: *anyopaque, out: *LockSurface) bool {
        var args = [_]Arg{ .{ .n = 0 }, .{ .o = surface }, .{ .o = output } };
        const p = wl.marshal(self.lock orelse return false, 1, &lock_surface_interface, 1, 0, &args) orelse return false;
        out.* = .{ .proxy = p };
        _ = wl.add_listener(p, &LockSurface.listener, out);
        _ = wl.roundtrip(self.display);
        return out.width > 0 and out.height > 0;
    }

    pub fn unlock(self: *Lock) bool {
        var args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(self.lock orelse return false, 2, null, 1, 1, &args);
        self.lock = null;
        return wl.roundtrip(self.display) >= 0;
    }
};

pub const LockSurface = struct {
    proxy: *Proxy,
    width: u32 = 0,
    height: u32 = 0,
    serial: u32 = 0,
    pending: bool = false,

    fn configure(data: ?*anyopaque, _: *Proxy, serial: u32, w: u32, h: u32) callconv(.c) void {
        const self: *LockSurface = @ptrCast(@alignCast(data));
        self.serial = serial;
        self.width = w;
        self.height = h;
        self.pending = true;
    }

    const listener = [_]*const anyopaque{@ptrCast(&configure)};

    pub fn ack(self: *LockSurface) ?[2]u32 {
        if (!self.pending) return null;
        self.pending = false;
        var args = [_]Arg{.{ .u = self.serial }};
        _ = wl.marshal(self.proxy, 1, null, 1, 0, &args);
        return .{ self.width, self.height };
    }

    pub fn destroy(self: *LockSurface) void {
        var args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(self.proxy, 0, null, 1, 1, &args);
    }
};

pub const Layer = enum(u32) { background = 0, bottom = 1, top = 2, overlay = 3 };

pub const Anchor = struct {
    pub const top: u32 = 1;
    pub const bottom: u32 = 2;
    pub const left: u32 = 4;
    pub const right: u32 = 8;
    pub const all: u32 = 15;
};

pub const SurfaceOptions = struct {
    layer: Layer,
    namespace: [*:0]const u8,
    output: ?*anyopaque = null,
    anchor: u32 = Anchor.all,
    exclusive: i32 = -1,
    width: u32 = 0,
    height: u32 = 0,
    click_through: bool = false,
    margin: [4]i32 = .{ 0, 0, 0, 0 },
    keyboard: u32 = 0,
    see_through: bool = false,
};

pub const Shell = struct {
    display: *Proxy,
    registry: *Proxy,
    shell: ?*Proxy = null,
    shell_version: u32 = 0,
    wm_name: ?u32 = null,
    wm_version: u32 = 0,
    vd_name: ?u32 = null,
    vd_version: u32 = 0,
    river: bool = false,
    compositor: ?*Proxy = null,
    fades: ?*Proxy = null,

    fn global(data: ?*anyopaque, registry: *Proxy, name: u32, iface: [*:0]const u8, version: u32) callconv(.c) void {
        const self: *Shell = @ptrCast(@alignCast(data));
        if (std.mem.orderZ(u8, iface, "wl_compositor") == .eq) {
            const v = @min(version, 4);
            var args = [_]Arg{ .{ .u = name }, .{ .s = "wl_compositor" }, .{ .u = v }, .{ .n = 0 } };
            self.compositor = wl.marshal(registry, 0, wl.compositor_interface, v, 0, &args);
            return;
        }
        if (std.mem.orderZ(u8, iface, fade_interface.name) == .eq) {
            var args = [_]Arg{ .{ .u = name }, .{ .s = fade_interface.name }, .{ .u = 1 }, .{ .n = 0 } };
            self.fades = wl.marshal(registry, 0, &fade_interface, 1, 0, &args);
            return;
        }
        if (std.mem.orderZ(u8, iface, desktop_management_interface.name) == .eq) {
            self.vd_name = name;
            self.vd_version = version;
            return;
        }
        if (std.mem.orderZ(u8, iface, window_management_interface.name) == .eq) {
            self.wm_name = name;
            self.wm_version = version;
            return;
        }
        if (std.mem.orderZ(u8, iface, "river_window_manager_v1") == .eq) self.river = true;
        if (std.mem.orderZ(u8, iface, layer_shell_interface.name) != .eq) return;
        const v = @min(version, 4);
        var args = [_]Arg{ .{ .u = name }, .{ .s = layer_shell_interface.name }, .{ .u = v }, .{ .n = 0 } };
        self.shell = wl.marshal(registry, 0, &layer_shell_interface, v, 0, &args);
        self.shell_version = v;
    }

    fn globalRemove(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}

    const registry_listener = [_]*const anyopaque{ @ptrCast(&global), @ptrCast(&globalRemove) };

    pub fn connect(self: *Shell, display: *anyopaque) bool {
        if (!load()) return false;
        self.* = .{ .display = @ptrCast(display), .registry = undefined };
        var args = [_]Arg{.{ .n = 0 }};
        self.registry = wl.marshal(self.display, 1, wl.registry_interface, wl.get_version(self.display), 0, &args) orelse return false;
        _ = wl.add_listener(self.registry, &registry_listener, self);
        _ = wl.roundtrip(self.display);
        return self.shell != null;
    }

    pub fn wrap(self: *Shell, surface: *anyopaque, opts: SurfaceOptions, out: *Surface) bool {
        var args = [_]Arg{ .{ .n = 0 }, .{ .o = surface }, .{ .o = opts.output }, .{ .u = @backingInt(opts.layer) }, .{ .s = opts.namespace } };
        const ls = wl.marshal(self.shell.?, 0, &layer_surface_interface, self.shell_version, 0, &args) orelse return false;
        out.* = .{ .proxy = ls, .surface = @ptrCast(surface), .version = self.shell_version, .shell = self, .margin = opts.margin };
        _ = wl.add_listener(ls, &Surface.listener, out);
        out.request(1, &.{.{ .u = opts.anchor }});
        out.request(2, &.{.{ .i = opts.exclusive }});
        out.request(0, &.{ .{ .u = opts.width }, .{ .u = opts.height } });
        if (opts.keyboard != 0) out.request(4, &.{.{ .u = opts.keyboard }});
        if (!std.mem.allEqual(i32, &opts.margin, 0)) out.request(3, &.{ .{ .i = opts.margin[0] }, .{ .i = opts.margin[1] }, .{ .i = opts.margin[2] }, .{ .i = opts.margin[3] } });
        if (opts.click_through) out.letClicksThrough();
        if (opts.see_through) out.fade(0);
        var none_args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(out.surface, 6, null, wl.get_version(out.surface), 0, &none_args);
        _ = wl.roundtrip(self.display);
        return out.width > 0 and out.height > 0;
    }
};

pub const Surface = struct {
    proxy: *Proxy,
    surface: *Proxy,
    version: u32,
    width: u32 = 0,
    height: u32 = 0,
    serial: u32 = 0,
    pending: bool = false,
    closed: bool = false,
    wake: ?*const fn () void = null,
    frame: ?*Proxy = null,
    on_frame: ?*const fn () void = null,
    shell: *Shell,
    margin: [4]i32,
    veil: ?*Proxy = null,

    pub fn letClicksThrough(self: *Surface) void {
        const comp = self.shell.compositor orelse return;
        var rargs = [_]Arg{.{ .n = 0 }};
        const region = wl.marshal(comp, 1, wl.region_interface, wl.get_version(comp), 0, &rargs) orelse return;
        var sargs = [_]Arg{.{ .o = region }};
        _ = wl.marshal(self.surface, 5, null, wl.get_version(self.surface), 0, &sargs);
        var dargs = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(region, 0, null, wl.get_version(region), 1, &dargs);
    }

    pub fn takeClicks(self: *Surface, spots: []const [4]i32) void {
        const comp = self.shell.compositor orelse return;
        var rargs = [_]Arg{.{ .n = 0 }};
        const region = wl.marshal(comp, 1, wl.region_interface, wl.get_version(comp), 0, &rargs) orelse return;
        for (spots) |s| {
            var args = [_]Arg{ .{ .i = s[0] }, .{ .i = s[1] }, .{ .i = s[2] }, .{ .i = s[3] } };
            _ = wl.marshal(region, 1, null, wl.get_version(region), 0, &args);
        }
        var sargs = [_]Arg{.{ .o = region }};
        _ = wl.marshal(self.surface, 5, null, wl.get_version(self.surface), 0, &sargs);
        var dargs = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(region, 0, null, wl.get_version(region), 1, &dargs);
    }

    pub fn fade(self: *Surface, part: f32) void {
        const fades = self.shell.fades orelse return;
        if (self.veil == null) {
            var args = [_]Arg{ .{ .n = 0 }, .{ .o = self.surface } };
            self.veil = wl.marshal(fades, 1, &fade_surface_interface, 1, 0, &args);
        }
        const most: f64 = std.math.maxInt(u32);
        var args = [_]Arg{.{ .u = @intFromFloat(std.math.clamp(part, 0, 1) * most) }};
        _ = wl.marshal(self.veil orelse return, 1, null, 1, 0, &args);
    }

    pub fn shift(self: *Surface, x: i32, y: i32) void {
        const m = self.margin;
        self.request(3, &.{ .{ .i = m[0] + y }, .{ .i = m[1] - x }, .{ .i = m[2] - y }, .{ .i = m[3] + x } });
    }

    pub fn commit(self: *Surface) void {
        var args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(self.surface, 6, null, wl.get_version(self.surface), 0, &args);
    }

    pub fn askFrame(self: *Surface) void {
        if (self.frame) |old| wl.destroy(old);
        var args = [_]Arg{.{ .n = 0 }};
        const p = wl.marshal(self.surface, 3, wl.callback_interface, wl.get_version(self.surface), 0, &args) orelse return;
        self.frame = p;
        _ = wl.add_listener(p, &frame_listener, self);
    }

    fn frameDone(data: ?*anyopaque, p: *Proxy, _: u32) callconv(.c) void {
        const self: *Surface = @ptrCast(@alignCast(data));
        wl.destroy(p);
        self.frame = null;
        if (self.on_frame) |f| f();
    }

    const frame_listener = [_]*const anyopaque{@ptrCast(&frameDone)};

    pub fn place(self: *Surface, left: i32, top: i32, w: u32, h: u32) void {
        self.request(3, &.{ .{ .i = top }, .{ .i = 0 }, .{ .i = 0 }, .{ .i = left } });
        self.request(0, &.{ .{ .u = w }, .{ .u = h } });
        self.commit();
    }

    pub fn reshape(self: *Surface, opts: SurfaceOptions) void {
        self.margin = opts.margin;
        self.request(1, &.{.{ .u = opts.anchor }});
        self.request(2, &.{.{ .i = opts.exclusive }});
        self.request(0, &.{ .{ .u = opts.width }, .{ .u = opts.height } });
        self.shift(0, 0);
        self.commit();
    }

    pub fn releaseKeyboard(self: *Surface) void {
        self.request(4, &.{.{ .u = 0 }});
        self.commit();
    }

    fn configure(data: ?*anyopaque, _: *Proxy, serial: u32, w: u32, h: u32) callconv(.c) void {
        const self: *Surface = @ptrCast(@alignCast(data));
        self.serial = serial;
        self.width = w;
        self.height = h;
        self.pending = true;
        if (self.wake) |f| f();
    }

    fn closedEvent(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Surface = @ptrCast(@alignCast(data));
        self.closed = true;
    }

    const listener = [_]*const anyopaque{ @ptrCast(&configure), @ptrCast(&closedEvent) };

    fn request(self: *Surface, opcode: u32, args: []const Arg) void {
        var buf: [4]Arg = undefined;
        @memcpy(buf[0..args.len], args);
        _ = wl.marshal(self.proxy, opcode, null, self.version, 0, &buf);
    }

    pub fn destroy(self: *Surface) void {
        if (self.frame) |p| wl.destroy(p);
        self.frame = null;
        var veil_args = [_]Arg{.{ .u = 0 }};
        if (self.veil) |v| _ = wl.marshal(v, 0, null, 1, 1, &veil_args);
        self.veil = null;
        var args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(self.proxy, 7, null, self.version, 1, &args);
    }

    pub fn ack(self: *Surface) ?[2]u32 {
        if (!self.pending) return null;
        self.pending = false;
        self.request(6, &.{.{ .u = self.serial }});
        return .{ self.width, self.height };
    }
};

const window_interface: Interface = .{
    .name = "org_kde_plasma_window",
    .version = 16,
    .method_count = 8,
    .methods = &[_]Message{
        .{ .name = "set_state", .signature = "uu", .types = &none },
        .{ .name = "set_virtual_desktop", .signature = "u", .types = &none },
        .{ .name = "set_minimized_geometry", .signature = "ouuuu", .types = &none },
        .{ .name = "unset_minimized_geometry", .signature = "o", .types = &none },
        .{ .name = "close", .signature = "", .types = &none },
        .{ .name = "request_move", .signature = "3", .types = &none },
        .{ .name = "request_resize", .signature = "3", .types = &none },
        .{ .name = "destroy", .signature = "4", .types = &none },
    },
    .event_count = 17,
    .events = &[_]Message{
        .{ .name = "title_changed", .signature = "s", .types = &none },
        .{ .name = "app_id_changed", .signature = "s", .types = &none },
        .{ .name = "state_changed", .signature = "u", .types = &none },
        .{ .name = "virtual_desktop_changed", .signature = "i", .types = &none },
        .{ .name = "themed_icon_name_changed", .signature = "s", .types = &none },
        .{ .name = "unmapped", .signature = "", .types = &none },
        .{ .name = "initial_state", .signature = "4", .types = &none },
        .{ .name = "parent_window", .signature = "5?o", .types = &none },
        .{ .name = "geometry", .signature = "6iiuu", .types = &none },
        .{ .name = "icon_changed", .signature = "7", .types = &none },
        .{ .name = "pid_changed", .signature = "8u", .types = &none },
        .{ .name = "virtual_desktop_entered", .signature = "8s", .types = &none },
        .{ .name = "virtual_desktop_left", .signature = "8s", .types = &none },
        .{ .name = "application_menu", .signature = "10ss", .types = &none },
        .{ .name = "activity_entered", .signature = "14s", .types = &none },
        .{ .name = "activity_left", .signature = "14s", .types = &none },
        .{ .name = "resource_name_changed", .signature = "16s", .types = &none },
    },
};

const window_management_interface: Interface = .{
    .name = "org_kde_plasma_window_management",
    .version = 16,
    .method_count = 3,
    .methods = &[_]Message{
        .{ .name = "show_desktop", .signature = "u", .types = &none },
        .{ .name = "get_window", .signature = "nu", .types = &[_]?*const Interface{ &window_interface, null, null, null, null } },
        .{ .name = "get_window_by_uuid", .signature = "12ns", .types = &[_]?*const Interface{ &window_interface, null, null, null, null } },
    },
    .event_count = 5,
    .events = &[_]Message{
        .{ .name = "show_desktop_changed", .signature = "u", .types = &none },
        .{ .name = "window", .signature = "u", .types = &none },
        .{ .name = "stacking_order_changed", .signature = "11a", .types = &none },
        .{ .name = "stacking_order_uuid_changed", .signature = "12s", .types = &none },
        .{ .name = "window_with_uuid", .signature = "13us", .types = &none },
    },
};

fn ignore(_: ?*anyopaque, _: *Proxy) callconv(.c) void {}

pub const Window = struct {
    owner: *Windows,
    proxy: ?*Proxy,
    id: u32 = 0,
    here: bool = true,
    seen: bool = false,
    x: i32 = 0,
    y: i32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    minimized: bool = false,
    flags: u32 = 0,
    app_id: [64:0]u8 = @splat(0),
    title: [160:0]u8 = @splat(0),
    uuid: [48:0]u8 = @splat(0),
    icon_name: [96:0]u8 = @splat(0),
    desktops: [max_desktops]DesktopId = undefined,
    desktop_n: usize = 0,

    pub fn onDesktop(self: *const Window, current: ?DesktopId) bool {
        if (self.proxy == null) return self.here;
        const cur = current orelse return true;
        if (self.flags & 0x40 != 0) return true;
        for (self.desktops[0..self.desktop_n]) |d| {
            if (d.eql(cur)) return true;
        }
        return false;
    }

    fn desktopEntered(data: ?*anyopaque, _: *Proxy, id: [*:0]const u8) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        const d = DesktopId.from(id);
        for (self.desktops[0..self.desktop_n]) |e| if (e.eql(d)) return;
        if (self.desktop_n == max_desktops) return;
        self.desktops[self.desktop_n] = d;
        self.desktop_n += 1;
        self.owner.notify();
    }

    fn desktopLeft(data: ?*anyopaque, _: *Proxy, id: [*:0]const u8) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        const d = DesktopId.from(id);
        for (self.desktops[0..self.desktop_n], 0..) |e, i| {
            if (e.eql(d)) {
                self.desktops[i] = self.desktops[self.desktop_n - 1];
                self.desktop_n -= 1;
                break;
            }
        }
        self.owner.notify();
    }

    pub fn active(self: *const Window) bool {
        return self.flags & 0x1 != 0;
    }

    pub fn skipTaskbar(self: *const Window) bool {
        return self.flags & 0x1000 != 0;
    }

    pub fn titleText(self: *const Window) []const u8 {
        return std.mem.sliceTo(&self.title, 0);
    }

    pub fn uuidText(self: *const Window) []const u8 {
        return std.mem.sliceTo(&self.uuid, 0);
    }

    pub fn appIdText(self: *const Window) []const u8 {
        return std.mem.sliceTo(&self.app_id, 0);
    }

    pub fn iconNameText(self: *const Window) []const u8 {
        return std.mem.sliceTo(&self.icon_name, 0);
    }

    fn iconNameChanged(data: ?*anyopaque, _: *Proxy, text: [*:0]const u8) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        copyText(&self.icon_name, text);
        self.owner.notify();
    }

    fn setState(self: *Window, mask: u32, state: u32) void {
        var args = [_]Arg{ .{ .u = mask }, .{ .u = state } };
        _ = wl.marshal(self.proxy.?, 0, null, self.owner.version, 0, &args);
    }

    pub fn activate(self: *Window) void {
        if (self.proxy == null) return self.owner.send(.{ .activate = self.id });
        self.setState(0x1 | 0x2, 0x1);
    }

    pub fn drag(self: *Window) void {
        if (self.proxy == null) self.owner.send(.{ .drag = self.id });
    }

    pub fn minimize(self: *Window) void {
        if (self.proxy == null) return self.owner.send(.{ .minimize = self.id });
        self.setState(0x2, 0x2);
    }

    pub fn close(self: *Window) void {
        const proxy = self.proxy orelse return self.owner.send(.{ .close = self.id });
        var args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(proxy, 4, null, self.owner.version, 0, &args);
    }

    fn titleChanged(data: ?*anyopaque, _: *Proxy, text: [*:0]const u8) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        copyText(&self.title, text);
        self.owner.notify();
    }

    pub fn helper(self: *const Window) bool {
        return self.flags & 0x1000 != 0 and self.flags & 0x40000 != 0;
    }

    fn appId(data: ?*anyopaque, _: *Proxy, id: [*:0]const u8) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        copyText(&self.app_id, id);
        self.owner.notify();
    }

    fn stateChanged(data: ?*anyopaque, _: *Proxy, flags: u32) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        self.minimized = flags & 0x2 != 0;
        self.flags = flags;
        self.owner.notify();
    }

    fn geometry(data: ?*anyopaque, _: *Proxy, x: i32, y: i32, w: u32, h: u32) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        self.x = x;
        self.y = y;
        self.w = w;
        self.h = h;
        self.owner.notify();
    }

    fn unmapped(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        self.owner.remove(self);
    }

    const listener = blk: {
        var l: [17]*const anyopaque = @splat(@ptrCast(&ignore));
        l[0] = @ptrCast(&titleChanged);
        l[1] = @ptrCast(&appId);
        l[2] = @ptrCast(&stateChanged);
        l[4] = @ptrCast(&iconNameChanged);
        l[5] = @ptrCast(&unmapped);
        l[8] = @ptrCast(&geometry);
        l[11] = @ptrCast(&desktopEntered);
        l[12] = @ptrCast(&desktopLeft);
        break :blk l;
    };
};

pub const Windows = struct {
    gpa: std.mem.Allocator,
    proxy: ?*Proxy = null,
    version: u32 = 0,
    list: std.ArrayList(*Window) = .empty,
    show_desktop: bool = false,
    changed: bool = true,
    current: ?DesktopId = null,
    vd: ?*Proxy = null,
    wake: ?*const fn () void = null,
    remote: ?*Remote = null,
    ask: link.Ask = .{},
    ask_waiting: bool = false,
    switcher: link.Switcher = .{},
    stack: link.Ids = .{},
    games: link.Ids = .{},
    ring: ?link.Ring = null,
    tabs: [max_tabs]link.Tabs = undefined,
    tabs_n: usize = 0,
    corner: f32 = 6,
    online: bool = false,
    ask_seen: bool = false,
    menu: link.Menu = .{},
    menu_waiting: bool = false,
    menu_seen: bool = false,

    fn notify(self: *Windows) void {
        self.changed = true;
        if (self.wake) |f| f();
    }

    fn desktopCreated(data: ?*anyopaque, mgr: *Proxy, id: [*:0]const u8, _: u32) callconv(.c) void {
        const self: *Windows = @ptrCast(@alignCast(data));
        var args = [_]Arg{ .{ .n = 0 }, .{ .s = id } };
        const p = wl.marshal(mgr, 0, &desktop_interface, wl.get_version(mgr), 0, &args) orelse return;
        _ = wl.add_listener(p, &desktop_listener, self);
    }

    fn desktopId(data: ?*anyopaque, p: *Proxy, id: [*:0]const u8) callconv(.c) void {
        _ = data;
        const slot = desktopSlot(p) orelse return;
        slot.* = .{ .proxy = p, .id = DesktopId.from(id) };
    }

    fn desktopActivated(data: ?*anyopaque, p: *Proxy) callconv(.c) void {
        const self: *Windows = @ptrCast(@alignCast(data));
        for (&desktop_slots) |*sl| {
            if (sl.proxy == p) {
                self.current = sl.id;
                self.notify();
                return;
            }
        }
    }

    const desktop_listener = blk: {
        var l: [6]*const anyopaque = @splat(@ptrCast(&ignore));
        l[0] = @ptrCast(&desktopId);
        l[2] = @ptrCast(&desktopActivated);
        break :blk l;
    };

    const desktop_management_listener = blk: {
        var l: [4]*const anyopaque = @splat(@ptrCast(&ignore));
        l[0] = @ptrCast(&desktopCreated);
        break :blk l;
    };

    fn showDesktop(data: ?*anyopaque, _: *Proxy, state: u32) callconv(.c) void {
        const self: *Windows = @ptrCast(@alignCast(data));
        self.show_desktop = state != 0;
        self.notify();
    }

    fn windowWithUuid(data: ?*anyopaque, wm: *Proxy, _: u32, uuid: [*:0]const u8) callconv(.c) void {
        const self: *Windows = @ptrCast(@alignCast(data));
        const win = self.gpa.create(Window) catch return;
        var args = [_]Arg{ .{ .n = 0 }, .{ .s = uuid } };
        const p = wl.marshal(wm, 2, &window_interface, self.version, 0, &args) orelse {
            self.gpa.destroy(win);
            return;
        };
        win.* = .{ .owner = self, .proxy = p };
        const u = std.mem.span(uuid);
        @memcpy(win.uuid[0..@min(u.len, 48)], u[0..@min(u.len, 48)]);
        self.list.append(self.gpa, win) catch {
            self.gpa.destroy(win);
            return;
        };
        _ = wl.add_listener(p, &Window.listener, win);
    }

    fn remove(self: *Windows, win: *Window) void {
        for (self.list.items, 0..) |w, i| {
            if (w == win) {
                _ = self.list.orderedRemove(i);
                break;
            }
        }
        var args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(win.proxy.?, 7, null, self.version, 1, &args);
        self.gpa.destroy(win);
        self.notify();
    }

    const listener = blk: {
        var l: [5]*const anyopaque = @splat(@ptrCast(&ignore));
        l[0] = @ptrCast(&showDesktop);
        l[4] = @ptrCast(&windowWithUuid);
        break :blk l;
    };

    fn connectRemote(self: *Windows) bool {
        const r = self.gpa.create(Remote) catch return false;
        r.* = .{ .gpa = self.gpa, .owner = self };
        self.remote = r;
        const t = std.Thread.spawn(.{}, Remote.run, .{r}) catch return false;
        t.detach();
        return true;
    }

    pub fn send(self: *Windows, order: link.Order) void {
        const r = self.remote orelse return;
        const fd = r.fd.load(.acquire);
        if (fd >= 0) link.send(fd, order);
    }

    pub fn pull(self: *Windows) void {
        const r = self.remote orelse return;
        if (!r.dirty.swap(false, .acq_rel)) return;
        r.lock();
        defer r.unlock();
        for (self.list.items) |w| w.seen = false;
        self.switcher = .{};
        self.online = r.latest.items.len > 0;
        if (!self.online) {
            self.ask_seen = false;
            self.menu_seen = false;
        }
        self.ring = null;
        self.tabs_n = 0;
        self.stack = .{};
        self.games = .{};
        var known: usize = 0;
        var lines = std.mem.splitScalar(u8, r.latest.items, '\n');
        while (lines.next()) |line| if (line.len > 0) {
            self.applyLine(line) catch continue;
            known += 1;
        };
        self.online = known > 0;
        var i: usize = 0;
        while (i < self.list.items.len) {
            const w = self.list.items[i];
            if (w.seen) {
                i += 1;
                continue;
            }
            _ = self.list.orderedRemove(i);
            self.gpa.destroy(w);
        }
        self.changed = true;
    }

    pub fn withId(self: *const Windows, id: u32) ?*Window {
        for (self.list.items) |w| if (w.id == id) return w;
        return null;
    }

    fn applyLine(self: *Windows, line: []const u8) !void {
        if (line.len == 0) return;
        switch (try link.State.read(line)) {
            .ask => |a| {
                const fresh = self.ask_seen and a.seq != self.ask.seq;
                self.ask_seen = true;
                self.ask = a;
                self.ask_waiting = fresh or self.ask_waiting;
            },
            .menu => |m| {
                const fresh = self.menu_seen and m.seq != self.menu.seq;
                self.menu_seen = true;
                self.menu = m;
                self.menu_waiting = fresh or self.menu_waiting;
            },
            .corner => |v| self.corner = @floatFromInt(v),
            .tabs => |t| if (self.tabs_n < max_tabs) {
                self.tabs[self.tabs_n] = t;
                self.tabs_n += 1;
            },
            .ring => |r| self.ring = r,
            .switcher => |v| self.switcher = v,
            .stack => |v| self.stack = v,
            .games => |v| self.games = v,
            .window => |v| {
                const w = self.withId(v.id) orelse blk: {
                    const x = try self.gpa.create(Window);
                    errdefer self.gpa.destroy(x);
                    x.* = .{ .owner = self, .proxy = null, .id = v.id };
                    try self.list.append(self.gpa, x);
                    break :blk x;
                };
                w.uuid = @splat(0);
                if (v.ident.len > 0 and v.ident.len <= w.uuid.len) @memcpy(w.uuid[0..v.ident.len], v.ident) else _ = std.fmt.bufPrint(&w.uuid, "{d}", .{v.id}) catch {};
                w.seen = true;
                w.flags = @intFromBool(v.focused);
                w.here = v.here;
                w.minimized = v.minimized;
                w.x = v.x;
                w.y = v.y;
                w.w = v.w;
                w.h = v.h;
                copySlice(&w.app_id, v.app_id);
                copySlice(&w.title, v.title);
            },
        }
    }

    pub fn connect(self: *Windows, shell: *Shell) bool {
        const name = shell.wm_name orelse return shell.river and self.connectRemote();
        const v = @min(shell.wm_version, 16);
        if (v < 13) return false;
        var args = [_]Arg{ .{ .u = name }, .{ .s = window_management_interface.name }, .{ .u = v }, .{ .n = 0 } };
        if (shell.vd_name) |vd| {
            const vv = @min(shell.vd_version, 2);
            var vargs = [_]Arg{ .{ .u = vd }, .{ .s = desktop_management_interface.name }, .{ .u = vv }, .{ .n = 0 } };
            if (wl.marshal(shell.registry, 0, &desktop_management_interface, vv, 0, &vargs)) |m| {
                self.vd = m;
                _ = wl.add_listener(m, &desktop_management_listener, self);
            }
        }
        self.proxy = wl.marshal(shell.registry, 0, &window_management_interface, v, 0, &args) orelse return false;
        self.version = v;
        _ = wl.add_listener(self.proxy.?, &listener, self);
        _ = wl.roundtrip(shell.display);
        _ = wl.roundtrip(shell.display);
        _ = wl.roundtrip(shell.display);
        return true;
    }
};

pub const max_desktops = 8;

fn copyText(dst: anytype, src_z: [*:0]const u8) void {
    const src = std.mem.span(src_z);
    var n = @min(src.len, dst.len);
    while (n > 0 and n < src.len and src[n] & 0xC0 == 0x80) n -= 1;
    @memcpy(dst[0..n], src[0..n]);
    dst[n] = 0;
}

pub const DesktopId = struct {
    buf: [64]u8 = @splat(0),
    len: u8 = 0,

    fn from(id: [*:0]const u8) DesktopId {
        const src = std.mem.span(id);
        var d: DesktopId = .{};
        const n = @min(src.len, d.buf.len);
        @memcpy(d.buf[0..n], src[0..n]);
        d.len = @intCast(n);
        return d;
    }

    fn eql(a: DesktopId, b: DesktopId) bool {
        return std.mem.eql(u8, a.buf[0..a.len], b.buf[0..b.len]);
    }
};

const DesktopSlot = struct {
    proxy: ?*Proxy = null,
    id: DesktopId = .{},
};

var desktop_slots: [32]DesktopSlot = @splat(.{});

fn desktopSlot(p: *Proxy) ?*DesktopSlot {
    for (&desktop_slots) |*sl| if (sl.proxy == p) return sl;
    for (&desktop_slots) |*sl| if (sl.proxy == null) return sl;
    return null;
}

const desktop_interface: Interface = .{
    .name = "org_kde_plasma_virtual_desktop",
    .version = 2,
    .method_count = 1,
    .methods = &[_]Message{
        .{ .name = "request_activate", .signature = "", .types = &none },
    },
    .event_count = 6,
    .events = &[_]Message{
        .{ .name = "desktop_id", .signature = "s", .types = &none },
        .{ .name = "name", .signature = "s", .types = &none },
        .{ .name = "activated", .signature = "", .types = &none },
        .{ .name = "deactivated", .signature = "", .types = &none },
        .{ .name = "done", .signature = "", .types = &none },
        .{ .name = "removed", .signature = "", .types = &none },
    },
};

const desktop_management_interface: Interface = .{
    .name = "org_kde_plasma_virtual_desktop_management",
    .version = 2,
    .method_count = 3,
    .methods = &[_]Message{
        .{ .name = "get_virtual_desktop", .signature = "ns", .types = &[_]?*const Interface{ &desktop_interface, null, null, null, null } },
        .{ .name = "request_create_virtual_desktop", .signature = "su", .types = &none },
        .{ .name = "request_remove_virtual_desktop", .signature = "s", .types = &none },
    },
    .event_count = 4,
    .events = &[_]Message{
        .{ .name = "desktop_created", .signature = "su", .types = &none },
        .{ .name = "desktop_removed", .signature = "s", .types = &none },
        .{ .name = "done", .signature = "", .types = &none },
        .{ .name = "rows", .signature = "2u", .types = &none },
    },
};

const linux = std.os.linux;

fn copySlice(dst: []u8, src: []const u8) void {
    var n = @min(src.len, dst.len - 1);
    while (n > 0 and n < src.len and src[n] & 0xC0 == 0x80) n -= 1;
    @memset(dst, 0);
    @memcpy(dst[0..n], src[0..n]);
}

pub const max_tabs = 16;

const Remote = struct {
    gpa: std.mem.Allocator,
    owner: *Windows,
    fd: std.atomic.Value(i32) = .init(-1),
    dirty: std.atomic.Value(bool) = .init(false),
    mutex: std.c.pthread_mutex_t = .{},
    latest: std.ArrayList(u8) = .empty,

    fn lock(self: *Remote) void {
        _ = std.c.pthread_mutex_lock(&self.mutex);
    }

    fn unlock(self: *Remote) void {
        _ = std.c.pthread_mutex_unlock(&self.mutex);
    }

    fn run(self: *Remote) void {
        while (true) {
            if (link.connect()) |fd| {
                self.fd.store(fd, .release);
                self.listen(fd) catch {};
                self.fd.store(-1, .release);
                _ = linux.close(fd);
                self.accept("");
            }
            var pause: linux.timespec = .{ .sec = 1, .nsec = 0 };
            _ = linux.nanosleep(&pause, null);
        }
    }

    fn listen(self: *Remote, fd: i32) !void {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(self.gpa);
        var buf: [4096]u8 = undefined;
        while (true) {
            const rc = linux.read(fd, &buf, buf.len);
            switch (linux.errno(rc)) {
                .SUCCESS => if (rc == 0) return,
                .INTR => continue,
                else => return,
            }
            try text.appendSlice(self.gpa, buf[0..rc]);
            while (link.stateEnd(text.items)) |end| {
                self.accept(text.items[0..end]);
                std.mem.copyForwards(u8, text.items, text.items[end..]);
                text.shrinkRetainingCapacity(text.items.len - end);
            }
        }
    }

    fn accept(self: *Remote, text: []const u8) void {
        self.lock();
        self.latest.clearRetainingCapacity();
        self.latest.appendSlice(self.gpa, text) catch {};
        self.unlock();
        self.dirty.store(true, .release);
        if (self.owner.wake) |f| f();
    }
};
