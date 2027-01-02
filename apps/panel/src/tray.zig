const std = @import("std");

pub const Bus = opaque {};
pub const Msg = opaque {};
const Slot = opaque {};
pub const Err = extern struct { name: ?[*:0]const u8 = null, message: ?[*:0]const u8 = null, need_free: c_int = 0 };
const Handler = *const fn (?*Msg, ?*anyopaque, ?*Err) callconv(.c) c_int;

pub const Sd = struct {
    open_user: *const fn (*?*Bus) callconv(.c) c_int,
    new_method_call: *const fn (*Bus, *?*Msg, [*:0]const u8, [*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    append_basic: *const fn (*Msg, u8, *const anyopaque) callconv(.c) c_int,
    open_container: *const fn (*Msg, u8, [*:0]const u8) callconv(.c) c_int,
    close_container: *const fn (*Msg) callconv(.c) c_int,
    set_expect_reply: *const fn (*Msg, c_int) callconv(.c) c_int,
    call: *const fn (*Bus, *Msg, u64, *Err, *?*Msg) callconv(.c) c_int,
    send: *const fn (*Bus, *Msg, ?*u64) callconv(.c) c_int,
    unref: *const fn (?*Msg) callconv(.c) ?*Msg,
    read_basic: *const fn (*Msg, u8, *anyopaque) callconv(.c) c_int,
    read_array: *const fn (*Msg, u8, *?[*]const u8, *usize) callconv(.c) c_int,
    enter: *const fn (*Msg, u8, ?[*:0]const u8) callconv(.c) c_int,
    exit: *const fn (*Msg) callconv(.c) c_int,
    peek: *const fn (*Msg, *u8, *?[*:0]const u8) callconv(.c) c_int,
    skip: *const fn (*Msg, ?[*:0]const u8) callconv(.c) c_int,
    add_match: *const fn (*Bus, ?*?*Slot, [*:0]const u8, ?Handler, ?*anyopaque) callconv(.c) c_int,
    request_name: *const fn (*Bus, [*:0]const u8, u64) callconv(.c) c_int,
    get_fd: *const fn (*Bus) callconv(.c) c_int,
    get_events: *const fn (*Bus) callconv(.c) c_int,
    get_timeout: *const fn (*Bus, *u64) callconv(.c) c_int,
    process: *const fn (*Bus, ?*?*Msg) callconv(.c) c_int,
    flush: *const fn (*Bus) callconv(.c) c_int,
    error_free: *const fn (*Err) callconv(.c) void,
    add_object: *const fn (*Bus, ?*?*Slot, [*:0]const u8, Handler, ?*anyopaque) callconv(.c) c_int,
    is_call: *const fn (*Msg, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    get_sender: *const fn (*Msg) callconv(.c) ?[*:0]const u8,
    new_return: *const fn (*Msg, *?*Msg) callconv(.c) c_int,
    new_signal: *const fn (*Bus, *?*Msg, [*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,

    pub fn load() ?Sd {
        const lib = std.c.dlopen("libsystemd.so.0", .{ .NOW = true }) orelse return null;
        var out: Sd = undefined;
        inline for (.{
            .{ "open_user", "sd_bus_open_user" },
            .{ "new_method_call", "sd_bus_message_new_method_call" },
            .{ "append_basic", "sd_bus_message_append_basic" },
            .{ "open_container", "sd_bus_message_open_container" },
            .{ "close_container", "sd_bus_message_close_container" },
            .{ "set_expect_reply", "sd_bus_message_set_expect_reply" },
            .{ "call", "sd_bus_call" },
            .{ "send", "sd_bus_send" },
            .{ "unref", "sd_bus_message_unref" },
            .{ "read_basic", "sd_bus_message_read_basic" },
            .{ "read_array", "sd_bus_message_read_array" },
            .{ "enter", "sd_bus_message_enter_container" },
            .{ "exit", "sd_bus_message_exit_container" },
            .{ "peek", "sd_bus_message_peek_type" },
            .{ "skip", "sd_bus_message_skip" },
            .{ "add_match", "sd_bus_add_match" },
            .{ "request_name", "sd_bus_request_name" },
            .{ "get_fd", "sd_bus_get_fd" },
            .{ "get_events", "sd_bus_get_events" },
            .{ "get_timeout", "sd_bus_get_timeout" },
            .{ "process", "sd_bus_process" },
            .{ "flush", "sd_bus_flush" },
            .{ "error_free", "sd_bus_error_free" },
            .{ "add_object", "sd_bus_add_object" },
            .{ "is_call", "sd_bus_message_is_method_call" },
            .{ "get_sender", "sd_bus_message_get_sender" },
            .{ "new_return", "sd_bus_message_new_method_return" },
            .{ "new_signal", "sd_bus_message_new_signal" },
        }) |t| {
            const p = std.c.dlsym(lib, t[1]) orelse return null;
            @field(out, t[0]) = @ptrCast(@alignCast(p));
        }
        return out;
    }
};

pub fn Text(comptime n: usize) type {
    return struct {
        buf: [n:0]u8 = @splat(0),
        len: usize = 0,

        pub fn set(self: *@This(), s: []const u8) void {
            self.len = @min(s.len, n);
            while (self.len > 0 and self.len < s.len and s[self.len] & 0xc0 == 0x80) self.len -= 1;
            @memcpy(self.buf[0..self.len], s[0..self.len]);
            self.buf[self.len] = 0;
        }

        pub fn get(self: *const @This()) []const u8 {
            return self.buf[0..self.len];
        }

        pub fn z(self: *const @This()) [*:0]const u8 {
            return &self.buf;
        }
    };
}

pub const Item = struct {
    service: Text(96) = .{},
    path: Text(128) = .{},
    title: Text(128) = .{},
    tip: Text(128) = .{},
    id: Text(128) = .{},
    icon_name: Text(128) = .{},
    theme_path: Text(256) = .{},
    menu: Text(128) = .{},
    item_is_menu: bool = false,
    passive: bool = false,
    pixels: ?[]u8 = null,
    width: u32 = 0,
    height: u32 = 0,

    pub fn key(self: *const Item) []const u8 {
        return self.service.get();
    }

    pub fn name(self: *const Item) []const u8 {
        for ([_][]const u8{ self.title.get(), self.tip.get(), self.id.get() }) |n| if (n.len > 0) return n;
        return self.service.get();
    }

    pub fn address(self: *const Item) Address {
        return .{ .service = self.service, .path = self.path, .menu = self.menu };
    }
};

pub const Address = struct {
    service: Text(96) = .{},
    path: Text(128) = .{},
    menu: Text(128) = .{},

    pub fn eql(a: *const Address, b: *const Address) bool {
        return std.mem.eql(u8, a.service.get(), b.service.get()) and std.mem.eql(u8, a.path.get(), b.path.get());
    }
};

pub const MenuEntry = struct {
    id: i32,
    label: Text(128) = .{},
    enabled: bool = true,
    separator: bool = false,
    depth: u8 = 0,
    toggle: ?bool = null,
};

const Point = struct { item: Address, x: i32, y: i32 };
const Request = union(enum) {
    activate: Point,
    secondary: Point,
    context: Point,
    menu: Address,
    menu_click: struct { item: Address, id: i32 },
};

pub const max_items = 32;
const max_side = 1024;
pub const max_entries = 64;

pub const Tray = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    sd: Sd,
    bus: *Bus,
    wake: *const fn () void,
    pipe: [2]c_int = .{ -1, -1 },
    mutex: std.Io.Mutex = .init,
    dirty: bool = true,
    generation: u64 = 0,
    items: [max_items]Item = undefined,
    item_n: usize = 0,
    requests: [16]Request = undefined,
    request_n: usize = 0,
    menu_generation: u64 = 0,
    menu_item: Address = .{},
    entries: [max_entries]MenuEntry = undefined,
    entry_n: usize = 0,

    pub fn start(gpa: std.mem.Allocator, io: std.Io, wake: *const fn () void) ?*Tray {
        const sd = Sd.load() orelse return null;
        var bus: ?*Bus = null;
        if (sd.open_user(&bus) < 0) return null;
        const self = gpa.create(Tray) catch return null;
        self.* = .{ .gpa = gpa, .io = io, .sd = sd, .bus = bus.?, .wake = wake };
        if (std.c.pipe(&self.pipe) != 0) return null;
        var name_buf: [96]u8 = undefined;
        const name = std.fmt.bufPrintSentinel(&name_buf, "org.kde.StatusNotifierHost-{d}", .{std.c.getpid()}, 0) catch return null;
        _ = sd.request_name(self.bus, name, 0);
        self.callVoid("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", "org.kde.StatusNotifierWatcher", "RegisterStatusNotifierHost", name);
        _ = sd.add_match(self.bus, null, "type='signal',interface='org.kde.StatusNotifierWatcher'", &onSignal, self);
        _ = sd.add_match(self.bus, null, "type='signal',interface='org.kde.StatusNotifierItem'", &onSignal, self);
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
        t.detach();
        return self;
    }

    fn onSignal(_: ?*Msg, data: ?*anyopaque, _: ?*Err) callconv(.c) c_int {
        const self: *Tray = @ptrCast(@alignCast(data));
        self.dirty = true;
        return 0;
    }

    fn poke(self: *Tray) void {
        const b = [1]u8{1};
        _ = std.c.write(self.pipe[1], &b, 1);
    }

    pub fn push(self: *Tray, r: Request) void {
        self.mutex.lockUncancelable(self.io);
        if (self.request_n < self.requests.len) {
            self.requests[self.request_n] = r;
            self.request_n += 1;
        }
        self.mutex.unlock(self.io);
        self.poke();
    }

    pub fn activate(self: *Tray, item: Address, x: i32, y: i32) void {
        self.push(.{ .activate = .{ .item = item, .x = x, .y = y } });
    }

    pub fn secondary(self: *Tray, item: Address, x: i32, y: i32) void {
        self.push(.{ .secondary = .{ .item = item, .x = x, .y = y } });
    }

    pub fn context(self: *Tray, item: Address, x: i32, y: i32) void {
        self.push(.{ .context = .{ .item = item, .x = x, .y = y } });
    }

    pub fn openMenu(self: *Tray, item: Address) void {
        self.push(.{ .menu = item });
    }

    pub fn clickMenu(self: *Tray, item: Address, id: i32) void {
        self.push(.{ .menu_click = .{ .item = item, .id = id } });
    }

    pub fn lock(self: *Tray) void {
        self.mutex.lockUncancelable(self.io);
    }

    pub fn unlock(self: *Tray) void {
        self.mutex.unlock(self.io);
    }

    fn run(self: *Tray) void {
        var fds = [2]std.posix.pollfd{
            .{ .fd = 0, .events = 0, .revents = 0 },
            .{ .fd = self.pipe[0], .events = std.posix.POLL.IN, .revents = 0 },
        };
        while (true) {
            while (self.sd.process(self.bus, null) > 0) {}
            if (self.dirty) {
                self.dirty = false;
                self.refresh();
                self.wake();
            }
            self.handleRequests();
            _ = self.sd.flush(self.bus);
            fds[0] = .{ .fd = self.sd.get_fd(self.bus), .events = @intCast(self.sd.get_events(self.bus)), .revents = 0 };
            fds[1].revents = 0;
            var usec: u64 = std.math.maxInt(u64);
            _ = self.sd.get_timeout(self.bus, &usec);
            const timeout: i32 = if (usec == std.math.maxInt(u64)) -1 else blk: {
                var now: std.c.timespec = undefined;
                _ = std.c.clock_gettime(.MONOTONIC, &now);
                const now_us: u64 = @as(u64, @intCast(now.sec)) * 1_000_000 + @as(u64, @intCast(now.nsec)) / 1000;
                break :blk if (usec <= now_us) 0 else @intCast(@min((usec - now_us) / 1000 + 1, 60_000));
            };
            _ = std.posix.poll(&fds, timeout) catch {};
            if (fds[1].revents != 0) {
                var b: [64]u8 = undefined;
                _ = std.c.read(self.pipe[0], &b, b.len);
            }
        }
    }

    fn handleRequests(self: *Tray) void {
        var list: [16]Request = undefined;
        self.lock();
        const n = self.request_n;
        @memcpy(list[0..n], self.requests[0..n]);
        self.request_n = 0;
        self.unlock();
        for (list[0..n]) |r| switch (r) {
            .activate, .secondary, .context => |a| {
                const method: [*:0]const u8 = switch (r) {
                    .activate => "Activate",
                    .secondary => "SecondaryActivate",
                    else => "ContextMenu",
                };
                self.sendXY(a.item.service.z(), a.item.path.z(), method, a.x, a.y);
            },
            .menu => |item| {
                if (item.menu.len == 0) continue;
                var entries: [max_entries]MenuEntry = undefined;
                const got = self.fetchMenu(item.service.z(), item.menu.z(), &entries);
                self.lock();
                @memcpy(self.entries[0..got], entries[0..got]);
                self.entry_n = got;
                self.menu_item = item;
                self.menu_generation += 1;
                self.unlock();
                self.wake();
            },
            .menu_click => |m| {
                if (m.item.menu.len == 0) continue;
                self.menuEvent(m.item.service.z(), m.item.menu.z(), m.id);
            },
        };
    }

    fn sendXY(self: *Tray, service: [*:0]const u8, path: [*:0]const u8, method: [*:0]const u8, x: i32, y: i32) void {
        var m: ?*Msg = null;
        if (self.sd.new_method_call(self.bus, &m, service, path, "org.kde.StatusNotifierItem", method) < 0) return;
        defer _ = self.sd.unref(m);
        _ = self.sd.append_basic(m.?, 'i', &x);
        _ = self.sd.append_basic(m.?, 'i', &y);
        _ = self.sd.set_expect_reply(m.?, 0);
        _ = self.sd.send(self.bus, m.?, null);
    }

    fn callVoid(self: *Tray, service: [*:0]const u8, path: [*:0]const u8, iface: [*:0]const u8, method: [*:0]const u8, arg: [*:0]const u8) void {
        var m: ?*Msg = null;
        if (self.sd.new_method_call(self.bus, &m, service, path, iface, method) < 0) return;
        defer _ = self.sd.unref(m);
        _ = self.sd.append_basic(m.?, 's', arg);
        var err: Err = .{};
        defer self.sd.error_free(&err);
        var reply: ?*Msg = null;
        _ = self.sd.call(self.bus, m.?, 2 * std.time.us_per_s, &err, &reply);
        _ = self.sd.unref(reply);
    }

    fn getProperty(self: *Tray, service: [*:0]const u8, path: [*:0]const u8, iface: [*:0]const u8, prop: [*:0]const u8) ?*Msg {
        var m: ?*Msg = null;
        if (self.sd.new_method_call(self.bus, &m, service, path, "org.freedesktop.DBus.Properties", "Get") < 0) return null;
        defer _ = self.sd.unref(m);
        _ = self.sd.append_basic(m.?, 's', iface);
        _ = self.sd.append_basic(m.?, 's', prop);
        var err: Err = .{};
        defer self.sd.error_free(&err);
        var reply: ?*Msg = null;
        if (self.sd.call(self.bus, m.?, 2 * std.time.us_per_s, &err, &reply) < 0) return null;
        return reply;
    }

    fn refresh(self: *Tray) void {
        var fresh: [max_items]Item = undefined;
        var n: usize = 0;
        if (self.getProperty("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", "org.kde.StatusNotifierWatcher", "RegisteredStatusNotifierItems")) |reply| {
            defer _ = self.sd.unref(reply);
            if (self.sd.enter(reply, 'v', "as") > 0) {
                if (self.sd.enter(reply, 'a', "s") > 0) {
                    var s: ?[*:0]const u8 = null;
                    while (n < max_items and self.sd.read_basic(reply, 's', @ptrCast(&s)) > 0) {
                        const full = std.mem.span(s.?);
                        var it: Item = .{};
                        if (std.mem.findScalar(u8, full, '/')) |slash| {
                            it.service.set(full[0..slash]);
                            it.path.set(full[slash..]);
                        } else {
                            it.service.set(full);
                            it.path.set("/StatusNotifierItem");
                        }
                        fresh[n] = it;
                        n += 1;
                    }
                }
            }
        }
        var kept: usize = 0;
        for (fresh[0..n]) |*it| {
            if (self.loadItem(it)) {
                fresh[kept] = it.*;
                kept += 1;
            }
        }
        self.lock();
        for (self.items[0..self.item_n]) |old| if (old.pixels) |p| self.gpa.free(p);
        @memcpy(self.items[0..kept], fresh[0..kept]);
        self.item_n = kept;
        self.generation += 1;
        self.unlock();
    }

    fn loadItem(self: *Tray, it: *Item) bool {
        var m: ?*Msg = null;
        if (self.sd.new_method_call(self.bus, &m, it.service.z(), it.path.z(), "org.freedesktop.DBus.Properties", "GetAll") < 0) return false;
        defer _ = self.sd.unref(m);
        _ = self.sd.append_basic(m.?, 's', "org.kde.StatusNotifierItem");
        var err: Err = .{};
        defer self.sd.error_free(&err);
        var reply: ?*Msg = null;
        if (self.sd.call(self.bus, m.?, std.time.us_per_s, &err, &reply) < 0) return false;
        defer _ = self.sd.unref(reply);
        const r = reply.?;
        if (self.sd.enter(r, 'a', "{sv}") <= 0) return false;
        while (self.sd.enter(r, 'e', "sv") > 0) {
            var key: ?[*:0]const u8 = null;
            _ = self.sd.read_basic(r, 's', @ptrCast(&key));
            var t: u8 = 0;
            var contents: ?[*:0]const u8 = null;
            _ = self.sd.peek(r, &t, &contents);
            const sig = if (contents) |cc| std.mem.span(cc) else "";
            const k = std.mem.span(key.?);
            if (self.sd.enter(r, 'v', contents) > 0) {
                if (std.mem.eql(u8, sig, "s") or std.mem.eql(u8, sig, "o")) {
                    var v: ?[*:0]const u8 = null;
                    _ = self.sd.read_basic(r, sig[0], @ptrCast(&v));
                    const val = std.mem.span(v.?);
                    if (std.mem.eql(u8, k, "Title")) it.title.set(val);
                    if (std.mem.eql(u8, k, "Id")) it.id.set(val);
                    if (std.mem.eql(u8, k, "IconName")) it.icon_name.set(val);
                    if (std.mem.eql(u8, k, "IconThemePath")) it.theme_path.set(val);
                    if (std.mem.eql(u8, k, "Status")) it.passive = std.mem.eql(u8, val, "Passive");
                    if (std.mem.eql(u8, k, "Menu") and !std.mem.eql(u8, val, "/")) it.menu.set(val);
                } else if (std.mem.eql(u8, sig, "b")) {
                    var b: c_int = 0;
                    _ = self.sd.read_basic(r, 'b', &b);
                    if (std.mem.eql(u8, k, "ItemIsMenu")) it.item_is_menu = b != 0;
                } else if (std.mem.eql(u8, sig, "a(iiay)") and std.mem.eql(u8, k, "IconPixmap")) {
                    self.readPixmap(r, it);
                } else if (std.mem.eql(u8, sig, "(sa(iiay)ss)") and std.mem.eql(u8, k, "ToolTip")) {
                    if (self.sd.enter(r, 'r', "sa(iiay)ss") > 0) {
                        var tip: ?[*:0]const u8 = null;
                        _ = self.sd.skip(r, "sa(iiay)");
                        if (self.sd.read_basic(r, 's', @ptrCast(&tip)) > 0) it.tip.set(std.mem.span(tip.?));
                        _ = self.sd.skip(r, "s");
                        _ = self.sd.exit(r);
                    }
                } else {
                    _ = self.sd.skip(r, contents);
                }
                _ = self.sd.exit(r);
            } else {
                _ = self.sd.skip(r, "v");
            }
            _ = self.sd.exit(r);
        }
        _ = self.sd.exit(r);
        return true;
    }

    fn readPixmap(self: *Tray, r: *Msg, it: *Item) void {
        if (self.sd.enter(r, 'a', "(iiay)") <= 0) return;
        defer _ = self.sd.exit(r);
        var best_w: i32 = 0;
        while (self.sd.enter(r, 'r', "iiay") > 0) {
            var w: i32 = 0;
            var h: i32 = 0;
            _ = self.sd.read_basic(r, 'i', &w);
            _ = self.sd.read_basic(r, 'i', &h);
            var ptr: ?[*]const u8 = null;
            var size: usize = 0;
            _ = self.sd.read_array(r, 'y', &ptr, &size);
            _ = self.sd.exit(r);
            if (w <= 0 or h <= 0 or w > max_side or h > max_side or ptr == null) continue;
            const dots = @as(usize, @intCast(w)) * @as(usize, @intCast(h));
            if (size < dots * 4) continue;
            const better = best_w == 0 or (best_w < 48 and w > best_w) or (w >= 48 and w < best_w);
            if (!better) continue;
            const rgba = self.gpa.alloc(u8, dots * 4) catch continue;
            const src = ptr.?;
            for (0..dots) |i| {
                const a = src[i * 4];
                const red = src[i * 4 + 1];
                const g = src[i * 4 + 2];
                const b = src[i * 4 + 3];
                rgba[i * 4 + 0] = @intCast(@as(u16, red) * a / 255);
                rgba[i * 4 + 1] = @intCast(@as(u16, g) * a / 255);
                rgba[i * 4 + 2] = @intCast(@as(u16, b) * a / 255);
                rgba[i * 4 + 3] = a;
            }
            if (it.pixels) |old| self.gpa.free(old);
            it.pixels = rgba;
            it.width = @intCast(w);
            it.height = @intCast(h);
            best_w = w;
        }
    }

    fn fetchMenu(self: *Tray, service: [*:0]const u8, path: [*:0]const u8, entries: *[max_entries]MenuEntry) usize {
        {
            var m: ?*Msg = null;
            if (self.sd.new_method_call(self.bus, &m, service, path, "com.canonical.dbusmenu", "AboutToShow") >= 0) {
                defer _ = self.sd.unref(m);
                const zero: i32 = 0;
                _ = self.sd.append_basic(m.?, 'i', &zero);
                var err: Err = .{};
                defer self.sd.error_free(&err);
                var reply: ?*Msg = null;
                _ = self.sd.call(self.bus, m.?, std.time.us_per_s, &err, &reply);
                _ = self.sd.unref(reply);
            }
        }
        var m: ?*Msg = null;
        if (self.sd.new_method_call(self.bus, &m, service, path, "com.canonical.dbusmenu", "GetLayout") < 0) return 0;
        defer _ = self.sd.unref(m);
        const parent: i32 = 0;
        const depth: i32 = -1;
        _ = self.sd.append_basic(m.?, 'i', &parent);
        _ = self.sd.append_basic(m.?, 'i', &depth);
        _ = self.sd.open_container(m.?, 'a', "s");
        _ = self.sd.close_container(m.?);
        var err: Err = .{};
        defer self.sd.error_free(&err);
        var reply: ?*Msg = null;
        if (self.sd.call(self.bus, m.?, 2 * std.time.us_per_s, &err, &reply) < 0) return 0;
        defer _ = self.sd.unref(reply);
        const r = reply.?;
        var revision: u32 = 0;
        _ = self.sd.read_basic(r, 'u', &revision);
        var n: usize = 0;
        if (self.sd.enter(r, 'r', "ia{sv}av") > 0) {
            var id: i32 = 0;
            _ = self.sd.read_basic(r, 'i', &id);
            _ = self.sd.skip(r, "a{sv}");
            self.readChildren(r, entries, &n, 0);
            _ = self.sd.exit(r);
        }
        return n;
    }

    fn readChildren(self: *Tray, r: *Msg, out: *[max_entries]MenuEntry, n: *usize, depth: u8) void {
        if (self.sd.enter(r, 'a', "v") <= 0) return;
        defer _ = self.sd.exit(r);
        while (self.sd.enter(r, 'v', "(ia{sv}av)") > 0) {
            defer _ = self.sd.exit(r);
            if (self.sd.enter(r, 'r', "ia{sv}av") <= 0) continue;
            defer _ = self.sd.exit(r);
            var e: MenuEntry = .{ .id = 0, .depth = depth };
            _ = self.sd.read_basic(r, 'i', &e.id);
            var visible = true;
            var submenu = false;
            if (self.sd.enter(r, 'a', "{sv}") > 0) {
                while (self.sd.enter(r, 'e', "sv") > 0) {
                    var key: ?[*:0]const u8 = null;
                    _ = self.sd.read_basic(r, 's', @ptrCast(&key));
                    const k = std.mem.span(key.?);
                    var t: u8 = 0;
                    var contents: ?[*:0]const u8 = null;
                    _ = self.sd.peek(r, &t, &contents);
                    const sig = if (contents) |cc| std.mem.span(cc) else "";
                    if (self.sd.enter(r, 'v', contents) > 0) {
                        if (std.mem.eql(u8, sig, "s")) {
                            var v: ?[*:0]const u8 = null;
                            _ = self.sd.read_basic(r, 's', @ptrCast(&v));
                            const val = std.mem.span(v.?);
                            if (std.mem.eql(u8, k, "label")) setLabel(&e.label, val);
                            if (std.mem.eql(u8, k, "type")) e.separator = std.mem.eql(u8, val, "separator");
                            if (std.mem.eql(u8, k, "children-display")) submenu = std.mem.eql(u8, val, "submenu");
                        } else if (std.mem.eql(u8, sig, "b")) {
                            var b: c_int = 0;
                            _ = self.sd.read_basic(r, 'b', &b);
                            if (std.mem.eql(u8, k, "enabled")) e.enabled = b != 0;
                            if (std.mem.eql(u8, k, "visible")) visible = b != 0;
                        } else if (std.mem.eql(u8, sig, "i")) {
                            var v: i32 = 0;
                            _ = self.sd.read_basic(r, 'i', &v);
                            if (std.mem.eql(u8, k, "toggle-state")) e.toggle = v == 1;
                        } else {
                            _ = self.sd.skip(r, contents);
                        }
                        _ = self.sd.exit(r);
                    } else {
                        _ = self.sd.skip(r, "v");
                    }
                    _ = self.sd.exit(r);
                }
                _ = self.sd.exit(r);
            }
            if (visible and n.* < max_entries) {
                out[n.*] = e;
                n.* += 1;
            }
            if (visible and submenu) {
                self.readChildren(r, out, n, depth + 1);
            } else {
                _ = self.sd.skip(r, "av");
            }
        }
    }

    fn menuEvent(self: *Tray, service: [*:0]const u8, path: [*:0]const u8, id: i32) void {
        var m: ?*Msg = null;
        if (self.sd.new_method_call(self.bus, &m, service, path, "com.canonical.dbusmenu", "Event") < 0) return;
        defer _ = self.sd.unref(m);
        _ = self.sd.append_basic(m.?, 'i', &id);
        _ = self.sd.append_basic(m.?, 's', "clicked");
        _ = self.sd.open_container(m.?, 'v', "i");
        const zero: i32 = 0;
        _ = self.sd.append_basic(m.?, 'i', &zero);
        _ = self.sd.close_container(m.?);
        const ts: u32 = 0;
        _ = self.sd.append_basic(m.?, 'u', &ts);
        _ = self.sd.set_expect_reply(m.?, 0);
        _ = self.sd.send(self.bus, m.?, null);
    }
};

fn setLabel(out: *Text(128), raw: []const u8) void {
    var buf: [128]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len and n < buf.len) : (i += 1) {
        if (raw[i] == '_') {
            if (i + 1 < raw.len and raw[i + 1] == '_') {
                buf[n] = '_';
                n += 1;
                i += 1;
            }
            continue;
        }
        buf[n] = raw[i];
        n += 1;
    }
    out.set(buf[0..n]);
}

test "setLabel drops mnemonics" {
    var t: Text(128) = .{};
    setLabel(&t, "_Quit");
    try std.testing.expectEqualStrings("Quit", t.get());
    setLabel(&t, "a__b");
    try std.testing.expectEqualStrings("a_b", t.get());
}
