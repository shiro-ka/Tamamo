const std = @import("std");

const Interface = opaque {};
const Proxy = opaque {};
const Arg = extern union { i: i32, u: u32, s: ?[*:0]const u8, o: ?*anyopaque, n: u32 };

const Wl = struct {
    marshal: *const fn (*Proxy, u32, ?*const Interface, u32, u32, [*]Arg) callconv(.c) ?*Proxy,
    add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    destroy: *const fn (*Proxy) callconv(.c) void,
    create_wrapper: *const fn (*Proxy) callconv(.c) ?*Proxy,
    wrapper_destroy: *const fn (*Proxy) callconv(.c) void,
    set_queue: *const fn (*Proxy, ?*anyopaque) callconv(.c) void,
    create_queue: *const fn (*Proxy) callconv(.c) ?*anyopaque,
    queue_destroy: *const fn (*anyopaque) callconv(.c) void,
    dispatch_queue: *const fn (*Proxy, *anyopaque) callconv(.c) c_int,
    roundtrip: *const fn (*Proxy) callconv(.c) c_int,
    flush: *const fn (*Proxy) callconv(.c) c_int,
    registry: *const Interface,
    seat: *const Interface,
    pointer: *const Interface,
    manager: *const Interface,
    source: *const Interface,
    device: *const Interface,
};

var wl: Wl = undefined;
var display: ?*Proxy = null;
var seat: ?*Proxy = null;
var manager: ?*Proxy = null;
var press: u32 = 0;
var text: []u8 = &.{};
var wake: *const fn () void = undefined;
var over = std.atomic.Value(bool).init(true);
var busy = false;

const version = 3;
const copy = 1;
const destructor = 1;

fn load() bool {
    const lib = std.c.dlopen("libwayland-client.so.0", .{ .NOW = true }) orelse return false;
    inline for (.{
        .{ "marshal", "wl_proxy_marshal_array_flags" },
        .{ "add_listener", "wl_proxy_add_listener" },
        .{ "destroy", "wl_proxy_destroy" },
        .{ "create_wrapper", "wl_proxy_create_wrapper" },
        .{ "wrapper_destroy", "wl_proxy_wrapper_destroy" },
        .{ "set_queue", "wl_proxy_set_queue" },
        .{ "create_queue", "wl_display_create_queue" },
        .{ "queue_destroy", "wl_event_queue_destroy" },
        .{ "dispatch_queue", "wl_display_dispatch_queue" },
        .{ "roundtrip", "wl_display_roundtrip" },
        .{ "flush", "wl_display_flush" },
        .{ "registry", "wl_registry_interface" },
        .{ "seat", "wl_seat_interface" },
        .{ "pointer", "wl_pointer_interface" },
        .{ "manager", "wl_data_device_manager_interface" },
        .{ "source", "wl_data_source_interface" },
        .{ "device", "wl_data_device_interface" },
    }) |pair| {
        const p = std.c.dlsym(lib, pair[1]) orelse return false;
        @field(wl, pair[0]) = @ptrCast(@alignCast(p));
    }
    return true;
}

fn call(p: *Proxy, op: u32, args: []const Arg) void {
    var buf: [4]Arg = undefined;
    @memcpy(buf[0..args.len], args);
    _ = wl.marshal(p, op, null, version, 0, &buf);
}

fn global(_: ?*anyopaque, registry: *Proxy, name: u32, iface: [*:0]const u8, has: u32) callconv(.c) void {
    const id = std.mem.span(iface);
    if (std.mem.eql(u8, id, "wl_seat") and seat == null) {
        var args = [_]Arg{ .{ .u = name }, .{ .s = "wl_seat" }, .{ .u = 1 }, .{ .n = 0 } };
        seat = wl.marshal(registry, 0, wl.seat, 1, 0, &args);
    } else if (std.mem.eql(u8, id, "wl_data_device_manager") and has >= version) {
        var args = [_]Arg{ .{ .u = name }, .{ .s = "wl_data_device_manager" }, .{ .u = version }, .{ .n = 0 } };
        manager = wl.marshal(registry, 0, wl.manager, version, 0, &args);
    }
}

fn nothing(_: ?*anyopaque, _: *Proxy) callconv(.c) void {}

fn button(_: ?*anyopaque, _: *Proxy, serial: u32, _: u32, _: u32, state: u32) callconv(.c) void {
    if (state == 1) press = serial;
}

const registry_events = [_]*const anyopaque{ @ptrCast(&global), @ptrCast(&nothing) };
const pointer_events = [_]*const anyopaque{ @ptrCast(&nothing), @ptrCast(&nothing), @ptrCast(&nothing), @ptrCast(&button), @ptrCast(&nothing) };
const source_events = [_]*const anyopaque{ @ptrCast(&nothing), @ptrCast(&send), @ptrCast(&ended), @ptrCast(&nothing), @ptrCast(&ended), @ptrCast(&nothing) };

pub fn open(on: ?*anyopaque, call_back: *const fn () void) void {
    const d: *Proxy = @ptrCast(on orelse return);
    if (!load()) return;
    wake = call_back;
    var args = [_]Arg{.{ .n = 0 }};
    const registry = wl.marshal(d, 1, wl.registry, 1, 0, &args) orelse return;
    _ = wl.add_listener(registry, &registry_events, null);
    _ = wl.roundtrip(d);
    const s = seat orelse return;
    var pargs = [_]Arg{.{ .n = 0 }};
    const p = wl.marshal(s, 0, wl.pointer, 1, 0, &pargs) orelse return;
    _ = wl.add_listener(p, &pointer_events, null);
    if (manager != null) display = d;
}

fn send(_: ?*anyopaque, _: *Proxy, _: [*:0]const u8, fd: c_int) callconv(.c) void {
    defer _ = std.c.close(fd);
    var left: []const u8 = text;
    while (left.len > 0) {
        const n = std.c.write(fd, left.ptr, left.len);
        if (n <= 0) return;
        left = left[@intCast(n)..];
    }
}

fn ended(_: ?*anyopaque, _: *Proxy) callconv(.c) void {
    over.store(true, .release);
}

fn follow(d: *Proxy, queue: *anyopaque, source: *Proxy) void {
    while (!over.load(.acquire)) if (wl.dispatch_queue(d, queue) < 0) break;
    var none = [_]Arg{.{ .u = 0 }};
    _ = wl.marshal(source, 1, null, version, destructor, &none);
    _ = wl.flush(d);
    wl.queue_destroy(queue);
    over.store(true, .release);
    done.store(true, .release);
    wake();
}

var done = std.atomic.Value(bool).init(false);

pub fn active() bool {
    return busy;
}

pub fn finished(gpa: std.mem.Allocator) bool {
    if (!busy or !done.load(.acquire)) return false;
    busy = false;
    gpa.free(text);
    text = &.{};
    return true;
}

pub fn start(surface: ?*anyopaque, list: []u8) bool {
    const d = display orelse return false;
    const from = surface orelse return false;
    if (busy or press == 0) return false;
    const queue = wl.create_queue(d) orelse return false;
    const m = wl.create_wrapper(manager.?) orelse {
        wl.queue_destroy(queue);
        return false;
    };
    wl.set_queue(m, queue);
    var sargs = [_]Arg{.{ .n = 0 }};
    const made = wl.marshal(m, 0, wl.source, version, 0, &sargs);
    wl.wrapper_destroy(m);
    const source = made orelse {
        wl.queue_destroy(queue);
        return false;
    };
    _ = wl.add_listener(source, &source_events, null);
    call(source, 0, &.{.{ .s = "text/uri-list" }});
    call(source, 2, &.{.{ .u = copy }});
    over.store(false, .release);
    done.store(false, .release);
    const t = std.Thread.spawn(.{}, follow, .{ d, queue, source }) catch {
        var none = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(source, 1, null, version, destructor, &none);
        wl.queue_destroy(queue);
        return false;
    };
    t.detach();
    text = list;
    busy = true;
    var dargs = [_]Arg{ .{ .n = 0 }, .{ .o = seat } };
    if (wl.marshal(manager.?, 1, wl.device, version, 0, &dargs)) |device| {
        call(device, 0, &.{ .{ .o = source }, .{ .o = from }, .{ .o = null }, .{ .u = press } });
        var none = [_]Arg{.{ .u = 0 }};
        _ = wl.marshal(device, 2, null, version, destructor, &none);
    } else over.store(true, .release);
    _ = wl.flush(d);
    return true;
}
