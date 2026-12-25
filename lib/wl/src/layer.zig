const std = @import("std");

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

    fn global(data: ?*anyopaque, registry: *Proxy, name: u32, iface: [*:0]const u8, version: u32) callconv(.c) void {
        const self: *Shell = @ptrCast(@alignCast(data));
        if (std.mem.orderZ(u8, iface, "wl_compositor") == .eq) {
            const v = @min(version, 4);
            var args = [_]Arg{ .{ .u = name }, .{ .s = "wl_compositor" }, .{ .u = v }, .{ .n = 0 } };
            self.compositor = wl.marshal(registry, 0, wl.compositor_interface, v, 0, &args);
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
        out.* = .{ .proxy = ls, .surface = @ptrCast(surface), .version = self.shell_version };
        _ = wl.add_listener(ls, &Surface.listener, out);
        out.request(1, &.{.{ .u = opts.anchor }});
        out.request(2, &.{.{ .i = opts.exclusive }});
        out.request(0, &.{ .{ .u = opts.width }, .{ .u = opts.height } });
        if (opts.keyboard != 0) out.request(4, &.{.{ .u = opts.keyboard }});
        if (!std.mem.allEqual(i32, &opts.margin, 0)) out.request(3, &.{ .{ .i = opts.margin[0] }, .{ .i = opts.margin[1] }, .{ .i = opts.margin[2] }, .{ .i = opts.margin[3] } });
        if (opts.click_through) if (self.compositor) |comp| {
            var rargs = [_]Arg{.{ .n = 0 }};
            if (wl.marshal(comp, 1, wl.region_interface, wl.get_version(comp), 0, &rargs)) |region| {
                var sargs = [_]Arg{.{ .o = region }};
                _ = wl.marshal(out.surface, 5, null, wl.get_version(out.surface), 0, &sargs);
                var dargs = [_]Arg{.{ .u = 0 }};
                _ = wl.marshal(region, 0, null, wl.get_version(region), 1, &dargs);
            }
        };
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
    }

    const frame_listener = [_]*const anyopaque{@ptrCast(&frameDone)};

    pub fn place(self: *Surface, left: i32, top: i32, w: u32, h: u32) void {
        self.request(3, &.{ .{ .i = top }, .{ .i = 0 }, .{ .i = 0 }, .{ .i = left } });
        self.request(0, &.{ .{ .u = w }, .{ .u = h } });
        var none_args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(self.surface, 6, null, wl.get_version(self.surface), 0, &none_args);
    }

    pub fn releaseKeyboard(self: *Surface) void {
        self.request(4, &.{.{ .u = 0 }});
        var none_args = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(self.surface, 6, null, wl.get_version(self.surface), 0, &none_args);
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
        if (self.proxy == null) return self.owner.command("activate", self.id);
        self.setState(0x1 | 0x2, 0x1);
    }

    pub fn pull(self: *Window) void {
        if (self.proxy == null) self.owner.command("pull", self.id);
    }

    pub fn minimize(self: *Window) void {
        if (self.proxy == null) return self.owner.command("minimize", self.id);
        self.setState(0x2, 0x2);
    }

    pub fn close(self: *Window) void {
        const proxy = self.proxy orelse return self.owner.command("close", self.id);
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
    ask: Ask = .{},
    switcher: Switcher = .{},
    ring: ?Ring = null,
    tabs: [max_tabs]Tabs = undefined,
    tabs_n: usize = 0,
    corner: f32 = 6,
    online: bool = false,
    ask_seen: bool = false,
    menu: MenuAsk = .{},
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

    pub fn arrange(self: *Windows, shape: u32, x: i32, y: i32) void {
        var buf: [64]u8 = undefined;
        self.send(std.fmt.bufPrint(&buf, "arrange {d} {d} {d}\n", .{ shape, x, y }) catch return);
    }

    pub fn chooseScreen(self: *Windows, x: i32, y: i32) void {
        var buf: [64]u8 = undefined;
        self.send(std.fmt.bufPrint(&buf, "screen 0 {d} {d}\n", .{ x, y }) catch return);
    }

    fn command(self: *Windows, verb: []const u8, id: u32) void {
        var buf: [64]u8 = undefined;
        self.send(std.fmt.bufPrint(&buf, "{s} {d}\n", .{ verb, id }) catch return);
    }

    fn send(self: *Windows, line: []const u8) void {
        const r = self.remote orelse return;
        const fd = r.fd.load(.acquire);
        if (fd >= 0) _ = linux.sendto(fd, line.ptr, line.len, linux.MSG.NOSIGNAL, null, 0);
    }

    pub fn pull(self: *Windows) void {
        const r = self.remote orelse return;
        if (!r.dirty.swap(false, .acq_rel)) return;
        r.lock();
        defer r.unlock();
        for (self.list.items) |w| w.seen = false;
        self.switcher.n = 0;
        self.online = r.latest.items.len > 0;
        if (!self.online) {
            self.ask_seen = false;
            self.menu_seen = false;
        }
        self.ring = null;
        self.tabs_n = 0;
        var lines = std.mem.splitScalar(u8, r.latest.items, '\n');
        while (lines.next()) |line| self.applyLine(line) catch continue;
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

    pub fn leave(self: *Windows) void {
        self.command("exit", 0);
    }

    pub fn reload(self: *Windows) void {
        self.send("look 0\n");
    }

    pub fn paste(self: *Windows) void {
        self.command("paste", 0);
    }

    fn applyTabs(self: *Windows, line: []const u8) !void {
        if (self.tabs_n == max_tabs) return;
        var it = std.mem.splitScalar(u8, line, '\t');
        _ = it.first();
        var n: [3]i32 = undefined;
        for (&n) |*v| v.* = try std.fmt.parseInt(i32, it.next() orelse return error.Short, 10);
        var t: Tabs = .{ .x = n[0], .y = n[1], .w = @intCast(@max(1, n[2])), .at = try std.fmt.parseInt(u32, it.next() orelse return error.Short, 10) };
        while (it.next()) |text| {
            if (t.n == t.ids.len) break;
            t.ids[t.n] = try std.fmt.parseInt(u32, text, 10);
            t.n += 1;
        }
        self.tabs[self.tabs_n] = t;
        self.tabs_n += 1;
    }

    fn applyRing(self: *Windows, line: []const u8) !void {
        var it = std.mem.splitScalar(u8, line, '\t');
        _ = it.first();
        var n: [9]i32 = undefined;
        for (&n) |*v| v.* = try std.fmt.parseInt(i32, it.next() orelse return error.Short, 10);
        var r: Ring = .{ .seq = n[0], .x = n[1], .y = n[2], .at = if (n[3] >= 0 and n[3] < 8) @intCast(n[3]) else null, .grab = n[4] != 0, .open = n[5] != 0, .appear = n[6], .fade = n[7], .linger = n[8] };
        for (&r.items) |*x| x.* = std.meta.stringToEnum(Ring.Item, it.next() orelse return error.Short) orelse .none;
        self.ring = r;
    }

    fn applyAsk(self: *Windows, line: []const u8) !void {
        var it = std.mem.splitScalar(u8, line, '\t');
        _ = it.first();
        const seq = try std.fmt.parseInt(u32, it.next() orelse return error.Short, 10);
        const kind = std.meta.stringToEnum(Ask.Kind, it.next() orelse return error.Short) orelse return error.Unknown;
        const x = try std.fmt.parseInt(i32, it.next() orelse return error.Short, 10);
        const y = try std.fmt.parseInt(i32, it.next() orelse return error.Short, 10);
        const fresh = self.ask_seen and seq != self.ask.seq;
        self.ask_seen = true;
        self.ask = .{ .seq = seq, .kind = kind, .x = x, .y = y, .waiting = fresh or self.ask.waiting };
    }

    fn applyMenu(self: *Windows, line: []const u8) !void {
        var it = std.mem.splitScalar(u8, line, '\t');
        _ = it.first();
        const seq = try std.fmt.parseInt(u32, it.next() orelse return error.Short, 10);
        const id = try std.fmt.parseInt(u32, it.next() orelse return error.Short, 10);
        const x = try std.fmt.parseInt(i32, it.next() orelse return error.Short, 10);
        const y = try std.fmt.parseInt(i32, it.next() orelse return error.Short, 10);
        const fresh = self.menu_seen and seq != self.menu.seq;
        self.menu_seen = true;
        self.menu = .{ .seq = seq, .id = id, .x = x, .y = y, .waiting = fresh or self.menu.waiting };
    }

    fn applySwitch(self: *Windows, line: []const u8) !void {
        var it = std.mem.splitScalar(u8, line, '\t');
        _ = it.first();
        self.switcher.at = try std.fmt.parseInt(usize, it.next() orelse return error.Short, 10);
        while (it.next()) |text| {
            if (self.switcher.n == self.switcher.ids.len) break;
            self.switcher.ids[self.switcher.n] = try std.fmt.parseInt(u32, text, 10);
            self.switcher.n += 1;
        }
    }

    pub fn withId(self: *const Windows, id: u32) ?*Window {
        for (self.list.items) |w| if (w.id == id) return w;
        return null;
    }

    fn applyLine(self: *Windows, line: []const u8) !void {
        if (std.mem.startsWith(u8, line, "ask\t")) return self.applyAsk(line);
        if (std.mem.startsWith(u8, line, "menu\t")) return self.applyMenu(line);
        if (std.mem.startsWith(u8, line, "look\t")) {
            self.corner = @floatFromInt(try std.fmt.parseInt(u16, line[5..], 10));
            return;
        }
        if (std.mem.startsWith(u8, line, "tabs\t")) return self.applyTabs(line);
        if (std.mem.startsWith(u8, line, "ring\t")) return self.applyRing(line);
        if (std.mem.startsWith(u8, line, "switch\t")) return self.applySwitch(line);
        var it = std.mem.splitScalar(u8, line, '\t');
        var n: [8]i32 = undefined;
        for (&n) |*v| v.* = try std.fmt.parseInt(i32, it.next() orelse return error.Short, 10);
        const app_id = it.next() orelse return error.Short;
        const title = it.rest();
        const id: u32 = @intCast(n[0]);
        const w = for (self.list.items) |x| {
            if (x.id == id) break x;
        } else blk: {
            const x = try self.gpa.create(Window);
            errdefer self.gpa.destroy(x);
            x.* = .{ .owner = self, .proxy = null, .id = id };
            _ = std.fmt.bufPrint(&x.uuid, "{d}", .{id}) catch {};
            try self.list.append(self.gpa, x);
            break :blk x;
        };
        w.seen = true;
        w.flags = @intFromBool(n[1] != 0);
        w.here = n[2] != 0;
        w.minimized = n[3] != 0;
        w.x = n[4];
        w.y = n[5];
        w.w = @intCast(@max(0, n[6]));
        w.h = @intCast(@max(0, n[7]));
        copySlice(&w.app_id, app_id);
        copySlice(&w.title, title);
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
pub const Tabs = struct { x: i32, y: i32, w: u32, at: u32, ids: [32]u32 = undefined, n: usize = 0 };

pub const Ring = struct {
    pub const Item = enum { none, copy, paste, cut, undo, screenshot, close, mute, launcher, clipboard, move };

    seq: i32,
    x: i32,
    y: i32,
    at: ?usize,
    grab: bool,
    open: bool,
    appear: i32,
    fade: i32,
    linger: i32,
    items: [8]Item = @splat(.none),
};

pub const Switcher = struct { ids: [32]u32 = undefined, n: usize = 0, at: usize = 0 };

pub const MenuAsk = struct { seq: u32 = 0, id: u32 = 0, x: i32 = 0, y: i32 = 0, waiting: bool = false };

pub const Ask = struct {
    pub const Kind = enum { launcher, power, clipboard };

    seq: u32 = 0,
    kind: Kind = .launcher,
    x: i32 = 0,
    y: i32 = 0,
    waiting: bool = false,
};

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

    fn open() ?i32 {
        const dir = std.c.getenv("XDG_RUNTIME_DIR") orelse return null;
        const display = std.c.getenv("WAYLAND_DISPLAY") orelse return null;
        var addr: linux.sockaddr.un = .{ .path = @splat(0) };
        _ = std.fmt.bufPrint(addr.path[0 .. addr.path.len - 1], "{s}/tamamo-wm-{s}.sock", .{ dir, display }) catch return null;
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return null;
        const fd: i32 = @intCast(rc);
        if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) == .SUCCESS) return fd;
        _ = linux.close(fd);
        return null;
    }

    fn run(self: *Remote) void {
        while (true) {
            if (open()) |fd| {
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
            while (snapshotEnd(text.items)) |end| {
                self.accept(text.items[0..end]);
                std.mem.copyForwards(u8, text.items, text.items[end..]);
                text.shrinkRetainingCapacity(text.items.len - end);
            }
        }
    }

    fn snapshotEnd(text: []const u8) ?usize {
        if (text.len > 0 and text[0] == '\n') return 1;
        return if (std.mem.indexOf(u8, text, "\n\n")) |i| i + 2 else null;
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
