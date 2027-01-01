const std = @import("std");
const portal = @import("portal.zig");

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
    dispatch_pending: *const fn (*Proxy, *anyopaque) callconv(.c) c_int,
    prepare_read: *const fn (*Proxy, *anyopaque) callconv(.c) c_int,
    read_events: *const fn (*Proxy) callconv(.c) c_int,
    cancel_read: *const fn (*Proxy) callconv(.c) void,
    get_fd: *const fn (*Proxy) callconv(.c) c_int,
    roundtrip: *const fn (*Proxy) callconv(.c) c_int,
    roundtrip_queue: *const fn (*Proxy, *anyopaque) callconv(.c) c_int,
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
var wake: *const fn () void = undefined;
var now: ?*Trip = null;

const Trip = struct {
    gpa: std.mem.Allocator,
    text: []u8,
    grant: ?portal.Grant,
    queue: *anyopaque,
    source: *Proxy,
    dropped: std.atomic.Value(bool) = .init(false),
    over: std.atomic.Value(bool) = .init(false),
    holders: std.atomic.Value(u8) = .init(2),

    fn letGo(self: *Trip) void {
        if (self.holders.fetchSub(1, .acq_rel) != 1) return;
        self.gpa.free(self.text);
        if (self.grant) |*g| g.close();
        self.gpa.destroy(self);
    }
};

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
        .{ "dispatch_pending", "wl_display_dispatch_queue_pending" },
        .{ "prepare_read", "wl_display_prepare_read_queue" },
        .{ "read_events", "wl_display_read_events" },
        .{ "cancel_read", "wl_display_cancel_read" },
        .{ "get_fd", "wl_display_get_fd" },
        .{ "roundtrip", "wl_display_roundtrip" },
        .{ "roundtrip_queue", "wl_display_roundtrip_queue" },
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
const source_events = [_]*const anyopaque{ @ptrCast(&nothing), @ptrCast(&send), @ptrCast(&ended), @ptrCast(&dropped), @ptrCast(&ended), @ptrCast(&nothing) };

const device_events = [_]*const anyopaque{ @ptrCast(&offered), @ptrCast(&nothing), @ptrCast(&nothing), @ptrCast(&nothing), @ptrCast(&nothing), @ptrCast(&nothing) };

const Offers = struct { all: [8]*Proxy = undefined, n: usize = 0 };

fn offered(data: ?*anyopaque, _: *Proxy, offer: *Proxy) callconv(.c) void {
    const got: *Offers = @ptrCast(@alignCast(data));
    if (got.n == got.all.len) return;
    got.all[got.n] = offer;
    got.n += 1;
}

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

fn ready(fd: c_int, what: i16, ms: i32) bool {
    var fds = [1]std.posix.pollfd{.{ .fd = fd, .events = what, .revents = 0 }};
    const n = std.posix.poll(&fds, ms) catch return false;
    return n > 0;
}

fn send(data: ?*anyopaque, _: *Proxy, mime: [*:0]const u8, fd: c_int) callconv(.c) void {
    const trip: *Trip = @ptrCast(@alignCast(data));
    defer _ = std.c.close(fd);
    const granted = if (trip.grant) |*g| (if (std.mem.eql(u8, std.mem.span(mime), portal.mime)) g.key() else null) else null;
    writeAll(fd, granted orelse trip.text, 3000);
}

fn writeAll(fd: c_int, text: []const u8, patience_ms: i32) void {
    var left = text;
    while (left.len > 0) {
        if (!ready(fd, std.posix.POLL.OUT, patience_ms)) return;
        const n = std.c.write(fd, left.ptr, @min(left.len, 4096));
        if (n > 0) {
            left = left[@intCast(n)..];
        } else switch (std.c.errno(n)) {
            .INTR, .AGAIN => {},
            else => return,
        }
    }
}

fn dropped(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
    const trip: *Trip = @ptrCast(@alignCast(data));
    trip.dropped.store(true, .release);
    wake();
}

fn ended(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
    const trip: *Trip = @ptrCast(@alignCast(data));
    trip.over.store(true, .release);
}

const step_ms = 500;
const linger = 120;

fn follow(d: *Proxy, trip: *Trip) void {
    const fd = wl.get_fd(d);
    var waited: u32 = 0;
    while (!trip.over.load(.acquire) and waited < linger) {
        if (wl.prepare_read(d, trip.queue) != 0) {
            if (wl.dispatch_pending(d, trip.queue) < 0) break;
            continue;
        }
        _ = wl.flush(d);
        if (ready(fd, std.posix.POLL.IN, step_ms)) {
            if (wl.read_events(d) < 0) break;
        } else {
            wl.cancel_read(d);
            if (trip.dropped.load(.acquire)) waited += 1;
        }
        if (wl.dispatch_pending(d, trip.queue) < 0) break;
    }
    end(trip.source, 1);
    _ = wl.flush(d);
    wl.queue_destroy(trip.queue);
    trip.over.store(true, .release);
    trip.letGo();
    wake();
}

pub fn active() bool {
    const trip = now orelse return false;
    return !trip.dropped.load(.acquire) and !trip.over.load(.acquire);
}

pub fn settle() bool {
    const trip = now orelse return true;
    if (!trip.over.load(.acquire)) return false;
    now = null;
    trip.letGo();
    return true;
}

pub fn giveUp() void {
    const trip = now orelse return;
    now = null;
    trip.over.store(true, .release);
    trip.letGo();
}

pub fn start(gpa: std.mem.Allocator, surface: ?*anyopaque, list: []u8, grant: ?portal.Grant) bool {
    const d = display orelse return false;
    const from = surface orelse return false;
    if (press == 0) return false;
    giveUp();
    const queue = wl.create_queue(d) orelse return false;
    const m = wl.create_wrapper(manager.?) orelse {
        wl.queue_destroy(queue);
        return false;
    };
    wl.set_queue(m, queue);
    defer wl.wrapper_destroy(m);
    var sargs = [_]Arg{.{ .n = 0 }};
    const source = wl.marshal(m, 0, wl.source, version, 0, &sargs) orelse {
        wl.queue_destroy(queue);
        return false;
    };
    var dargs = [_]Arg{ .{ .n = 0 }, .{ .o = seat } };
    const device = wl.marshal(m, 1, wl.device, version, 0, &dargs) orelse return refuse(queue, source);
    var offers: Offers = .{};
    _ = wl.add_listener(device, &device_events, &offers);
    const met = wl.roundtrip_queue(d, queue) >= 0;
    defer _ = wl.flush(d);
    const trip = if (met) gpa.create(Trip) catch null else null;
    if (trip) |t| {
        t.* = .{ .gpa = gpa, .text = list, .grant = grant, .queue = queue, .source = source };
        _ = wl.add_listener(source, &source_events, t);
        if (grant != null) call(source, 0, &.{.{ .s = portal.mime }});
        call(source, 0, &.{.{ .s = "text/uri-list" }});
        call(source, 2, &.{.{ .u = copy }});
        call(device, 0, &.{ .{ .o = source }, .{ .o = from }, .{ .o = null }, .{ .u = press } });
    }
    end(device, 2);
    for (offers.all[0..offers.n]) |x| end(x, 2);
    const t = trip orelse return refuse(queue, source);
    const thread = std.Thread.spawn(.{}, follow, .{ d, t }) catch {
        gpa.destroy(t);
        return refuse(queue, source);
    };
    thread.detach();
    now = t;
    return true;
}

fn end(p: *Proxy, op: u32) void {
    var none = [_]Arg{.{ .u = 0 }};
    _ = wl.marshal(p, op, null, version, destructor, &none);
}

fn refuse(queue: *anyopaque, source: *Proxy) bool {
    end(source, 1);
    wl.queue_destroy(queue);
    return false;
}

test "a slow reader still gets the whole list" {
    var ends: [2]c_int = undefined;
    try std.testing.expectEqual(0, std.c.pipe(&ends));
    const flags = std.c.fcntl(ends[1], std.c.F.GETFL);
    _ = std.c.fcntl(ends[1], std.c.F.SETFL, flags | @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true })));
    const text = try std.testing.allocator.alloc(u8, 300_000);
    defer std.testing.allocator.free(text);
    @memset(text, 'a');
    const t = try std.Thread.spawn(.{}, struct {
        fn go(fd: c_int, all: []const u8) void {
            writeAll(fd, all, 3000);
            _ = std.c.close(fd);
        }
    }.go, .{ ends[1], text });
    var got: usize = 0;
    var buf: [5000]u8 = undefined;
    while (true) {
        const n = std.c.read(ends[0], &buf, buf.len);
        if (n <= 0) break;
        got += @intCast(n);
    }
    t.join();
    _ = std.c.close(ends[0]);
    try std.testing.expectEqual(text.len, got);
}

test "a reader that never reads does not hold us" {
    var ends: [2]c_int = undefined;
    try std.testing.expectEqual(0, std.c.pipe(&ends));
    const text = try std.testing.allocator.alloc(u8, 300_000);
    defer std.testing.allocator.free(text);
    writeAll(ends[1], text, 20);
    for (ends) |fd| _ = std.c.close(fd);
}
