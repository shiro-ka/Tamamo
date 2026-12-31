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

pub const Window = struct {
    owner: *Windows,
    id: u32,
    focused: bool = false,
    here: bool = true,
    seen: bool = false,
    x: i32 = 0,
    y: i32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    minimized: bool = false,
    app_id: [64:0]u8 = @splat(0),
    title: [160:0]u8 = @splat(0),
    uuid: [48:0]u8 = @splat(0),

    pub fn titleText(self: *const Window) []const u8 {
        return std.mem.sliceTo(&self.title, 0);
    }

    pub fn uuidText(self: *const Window) []const u8 {
        return std.mem.sliceTo(&self.uuid, 0);
    }

    pub fn appIdText(self: *const Window) []const u8 {
        return std.mem.sliceTo(&self.app_id, 0);
    }

    pub fn activate(self: *Window) void {
        self.owner.send(.{ .activate = self.id });
    }

    pub fn drag(self: *Window) void {
        self.owner.send(.{ .drag = self.id });
    }

    pub fn minimize(self: *Window) void {
        self.owner.send(.{ .minimize = self.id });
    }

    pub fn close(self: *Window) void {
        self.owner.send(.{ .close = self.id });
    }
};

pub const Windows = struct {
    gpa: std.mem.Allocator,
    list: std.ArrayList(*Window) = .empty,
    changed: bool = true,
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
                    x.* = .{ .owner = self, .id = v.id };
                    try self.list.append(self.gpa, x);
                    break :blk x;
                };
                w.uuid = @splat(0);
                if (v.ident.len > 0 and v.ident.len <= w.uuid.len) @memcpy(w.uuid[0..v.ident.len], v.ident) else _ = std.fmt.bufPrint(&w.uuid, "{d}", .{v.id}) catch {};
                w.seen = true;
                w.focused = v.focused;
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

    pub fn connect(self: *Windows, shell: *const Shell) bool {
        if (!shell.river) return false;
        const r = self.gpa.create(Remote) catch return false;
        r.* = .{ .gpa = self.gpa, .owner = self };
        self.remote = r;
        const t = std.Thread.spawn(.{}, Remote.run, .{r}) catch return false;
        t.detach();
        return true;
    }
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
