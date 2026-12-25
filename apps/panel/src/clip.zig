const std = @import("std");
const linux = std.os.linux;

const Interface = extern struct { name: [*:0]const u8, version: c_int, method_count: c_int, methods: ?[*]const Message, event_count: c_int, events: ?[*]const Message };
const Message = extern struct { name: [*:0]const u8, signature: [*:0]const u8, types: [*]const ?*const Interface };
const Arg = extern union { i: i32, u: u32, s: ?[*:0]const u8, o: ?*anyopaque };
const Proxy = opaque {};

const Wl = struct {
    connect: *const fn (?[*:0]const u8) callconv(.c) ?*Proxy,
    get_fd: *const fn (*Proxy) callconv(.c) c_int,
    dispatch: *const fn (*Proxy) callconv(.c) c_int,
    dispatch_pending: *const fn (*Proxy) callconv(.c) c_int,
    flush: *const fn (*Proxy) callconv(.c) c_int,
    roundtrip: *const fn (*Proxy) callconv(.c) c_int,
    marshal: *const fn (*Proxy, u32, ?*const Interface, u32, u32, [*]Arg) callconv(.c) ?*Proxy,
    add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    registry_interface: *const Interface,
    seat_interface: *const Interface,
};
var wl: Wl = undefined;

fn load() bool {
    const lib = std.c.dlopen("libwayland-client.so.0", .{ .NOW = true }) orelse return false;
    inline for (.{
        .{ "connect", "wl_display_connect" },
        .{ "get_fd", "wl_display_get_fd" },
        .{ "dispatch", "wl_display_dispatch" },
        .{ "dispatch_pending", "wl_display_dispatch_pending" },
        .{ "flush", "wl_display_flush" },
        .{ "roundtrip", "wl_display_roundtrip" },
        .{ "marshal", "wl_proxy_marshal_array_flags" },
        .{ "add_listener", "wl_proxy_add_listener" },
        .{ "registry_interface", "wl_registry_interface" },
        .{ "seat_interface", "wl_seat_interface" },
    }) |pair| @field(wl, pair[0]) = @ptrCast(@alignCast(std.c.dlsym(lib, pair[1]) orelse return false));
    return true;
}

const none = [_]?*const Interface{ null, null };
const offer_interface: Interface = .{
    .name = "ext_data_control_offer_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "receive", .signature = "sh", .types = &none },
        .{ .name = "destroy", .signature = "", .types = &none },
    },
    .event_count = 1,
    .events = &[_]Message{.{ .name = "offer", .signature = "s", .types = &none }},
};
const source_interface: Interface = .{
    .name = "ext_data_control_source_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{
        .{ .name = "offer", .signature = "s", .types = &none },
        .{ .name = "destroy", .signature = "", .types = &none },
    },
    .event_count = 2,
    .events = &[_]Message{
        .{ .name = "send", .signature = "sh", .types = &none },
        .{ .name = "cancelled", .signature = "", .types = &none },
    },
};
const device_interface: Interface = .{
    .name = "ext_data_control_device_v1",
    .version = 1,
    .method_count = 3,
    .methods = &[_]Message{
        .{ .name = "set_selection", .signature = "?o", .types = &[_]?*const Interface{&source_interface} },
        .{ .name = "destroy", .signature = "", .types = &none },
        .{ .name = "set_primary_selection", .signature = "?o", .types = &[_]?*const Interface{&source_interface} },
    },
    .event_count = 4,
    .events = &[_]Message{
        .{ .name = "data_offer", .signature = "n", .types = &[_]?*const Interface{&offer_interface} },
        .{ .name = "selection", .signature = "?o", .types = &[_]?*const Interface{&offer_interface} },
        .{ .name = "finished", .signature = "", .types = &none },
        .{ .name = "primary_selection", .signature = "?o", .types = &[_]?*const Interface{&offer_interface} },
    },
};
const manager_interface: Interface = .{
    .name = "ext_data_control_manager_v1",
    .version = 1,
    .method_count = 3,
    .methods = &[_]Message{
        .{ .name = "create_data_source", .signature = "n", .types = &[_]?*const Interface{&source_interface} },
        .{ .name = "get_data_device", .signature = "no", .types = &[_]?*const Interface{ &device_interface, null } },
        .{ .name = "destroy", .signature = "", .types = &none },
    },
    .event_count = 0,
    .events = null,
};

const mark = "application/x-tamamo-clipboard";
const secret = "x-kde-passwordManagerHint";
const kept = [_][:0]const u8{ "text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "text/html", "text/uri-list", "x-special/gnome-copied-files", "application/x-kde-cutselection", "image/png" };
const texts = 3;
const max_part = 32 << 20;
const max_total = 96 << 20;

pub const Part = struct { mime: [:0]const u8, bytes: []u8 };

pub const Item = struct {
    id: u64,
    parts: [kept.len]Part = undefined,
    n: usize = 0,

    pub fn text(self: *const Item) ?[]const u8 {
        for ([_][]const u8{ "text/plain", "text/uri-list" }) |want| for (self.parts[0..self.n]) |p| if (std.mem.startsWith(u8, p.mime, want)) return p.bytes;
        return null;
    }

    pub fn image(self: *const Item) ?[]const u8 {
        for (self.parts[0..self.n]) |p| if (std.mem.eql(u8, p.mime, "image/png")) return p.bytes;
        return null;
    }

    fn size(self: *const Item) usize {
        var sum: usize = 0;
        for (self.parts[0..self.n]) |p| sum += p.bytes.len;
        return sum;
    }

    fn same(a: *const Item, b: *const Item) bool {
        if (a.text()) |x| if (b.text()) |y| return std.mem.eql(u8, x, y);
        if (a.text() != null or b.text() != null) return false;
        const x = a.image() orelse return false;
        return std.mem.eql(u8, x, b.image() orelse return false);
    }

    fn free(self: *Item, gpa: std.mem.Allocator) void {
        for (self.parts[0..self.n]) |p| {
            std.crypto.secureZero(u8, @constCast(p.bytes));
            gpa.free(p.bytes);
        }
    }
};

const Offer = struct { proxy: *Proxy, has: [kept.len]bool = @splat(false), secret: bool = false, mine: bool = false };

pub const Clips = struct {
    gpa: std.mem.Allocator,
    wake: *const fn () void,
    mutex: std.c.pthread_mutex_t = .{},
    items: std.ArrayList(Item) = .empty,
    keep: usize = 50,
    on: std.atomic.Value(bool) = .init(true),
    refill: std.atomic.Value(bool) = .init(true),
    generation: u64 = 0,
    next_id: u64 = 1,
    wanted: ?u64 = null,
    placed: std.atomic.Value(bool) = .init(false),
    bell: i32 = -1,

    display: *Proxy = undefined,
    manager: ?*Proxy = null,
    seat: ?*Proxy = null,
    device: ?*Proxy = null,
    source: ?*Proxy = null,
    offers: std.ArrayList(*Offer) = .empty,
    fresh: ?*Offer = null,
    emptied: bool = false,
    served: u64 = 0,
    hidden: bool = false,

    pub fn start(gpa: std.mem.Allocator, keep: usize, wake: *const fn () void) ?*Clips {
        const self = gpa.create(Clips) catch return null;
        self.* = .{ .gpa = gpa, .wake = wake, .keep = keep };
        const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return null;
        self.bell = @intCast(rc);
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
        t.detach();
        return self;
    }

    pub fn lock(self: *Clips) void {
        _ = std.c.pthread_mutex_lock(&self.mutex);
    }

    pub fn unlock(self: *Clips) void {
        _ = std.c.pthread_mutex_unlock(&self.mutex);
    }

    pub fn choose(self: *Clips, id: u64) void {
        self.lock();
        self.wanted = id;
        self.unlock();
        const one: u64 = 1;
        _ = linux.write(self.bell, std.mem.asBytes(&one), 8);
    }

    pub fn takePlaced(self: *Clips) bool {
        return self.placed.swap(false, .acq_rel);
    }

    pub fn forget(self: *Clips, id: ?u64) void {
        self.lock();
        defer self.unlock();
        var i = self.items.items.len;
        while (i > 0) {
            i -= 1;
            if (id != null and self.items.items[i].id != id.?) continue;
            var gone = self.items.orderedRemove(i);
            gone.free(self.gpa);
        }
        self.generation += 1;
    }

    fn insert(self: *Clips, item: Item) void {
        self.lock();
        defer self.unlock();
        for (self.items.items, 0..) |*x, i| if (x.same(&item)) {
            var gone = self.items.orderedRemove(i);
            gone.free(self.gpa);
            break;
        };
        self.items.insert(self.gpa, 0, item) catch return;
        var sum: usize = 0;
        var i: usize = 0;
        while (i < self.items.items.len) {
            sum += self.items.items[i].size();
            if (i == 0 or (i < self.keep and sum <= max_total)) {
                i += 1;
                continue;
            }
            var gone = self.items.orderedRemove(i);
            sum -= gone.size();
            gone.free(self.gpa);
        }
        self.generation += 1;
    }

    fn global(data: ?*anyopaque, registry: *Proxy, name: u32, iface: [*:0]const u8, _: u32) callconv(.c) void {
        const self: *Clips = @ptrCast(@alignCast(data));
        const is_seat = std.mem.orderZ(u8, iface, "wl_seat") == .eq;
        if (!is_seat and std.mem.orderZ(u8, iface, manager_interface.name) != .eq) return;
        if (is_seat and self.seat != null) return;
        const what = if (is_seat) wl.seat_interface else &manager_interface;
        var args = [_]Arg{ .{ .u = name }, .{ .s = what.name }, .{ .u = 1 }, .{ .u = 0 } };
        const p = wl.marshal(registry, 0, what, 1, 0, &args);
        if (is_seat) self.seat = p else self.manager = p;
    }

    fn ignore(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}

    fn onOffer(data: ?*anyopaque, _: *Proxy, proxy: *Proxy) callconv(.c) void {
        const self: *Clips = @ptrCast(@alignCast(data));
        const o = self.gpa.create(Offer) catch return;
        o.* = .{ .proxy = proxy };
        self.offers.append(self.gpa, o) catch return;
        _ = wl.add_listener(proxy, &offer_listener, o);
    }

    fn onMime(data: ?*anyopaque, _: *Proxy, text: [*:0]const u8) callconv(.c) void {
        const o: *Offer = @ptrCast(@alignCast(data));
        const mime = std.mem.span(text);
        for (kept, &o.has) |k, *h| if (std.mem.eql(u8, k, mime)) {
            h.* = true;
        };
        if (std.mem.eql(u8, mime, mark)) o.mine = true;
        if (std.mem.eql(u8, mime, secret)) o.secret = true;
    }

    fn drop(self: *Clips, o: *Offer) void {
        for (self.offers.items, 0..) |x, i| if (x == o) {
            _ = self.offers.swapRemove(i);
            break;
        };
        _ = wl.marshal(o.proxy, 1, null, 1, 1, @constCast(&[_]Arg{.{ .u = 0 }}));
        self.gpa.destroy(o);
    }

    fn find(self: *Clips, proxy: ?*Proxy) ?*Offer {
        const p = proxy orelse return null;
        for (self.offers.items) |o| if (o.proxy == p) return o;
        return null;
    }

    fn onSelection(data: ?*anyopaque, _: *Proxy, proxy: ?*Proxy) callconv(.c) void {
        const self: *Clips = @ptrCast(@alignCast(data));
        if (self.fresh) |old| self.drop(old);
        self.fresh = self.find(proxy);
        self.emptied = proxy == null;
    }

    fn onPrimary(data: ?*anyopaque, _: *Proxy, proxy: ?*Proxy) callconv(.c) void {
        const self: *Clips = @ptrCast(@alignCast(data));
        if (self.find(proxy)) |o| self.drop(o);
    }

    fn onFinished(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Clips = @ptrCast(@alignCast(data));
        self.device = null;
    }

    fn onSend(data: ?*anyopaque, _: *Proxy, mime: [*:0]const u8, fd: i32) callconv(.c) void {
        const self: *Clips = @ptrCast(@alignCast(data));
        defer _ = linux.close(fd);
        self.lock();
        const copy: ?[]u8 = found: for (self.items.items) |*it| {
            if (it.id != self.served) continue;
            for (it.parts[0..it.n]) |p| {
                const plain = std.mem.startsWith(u8, p.mime, "text/plain") and isText(std.mem.span(mime));
                if (plain or std.mem.eql(u8, p.mime, std.mem.span(mime))) break :found self.gpa.dupe(u8, p.bytes) catch null;
            }
        } else null;
        self.unlock();
        const bytes = copy orelse return;
        defer self.gpa.free(bytes);
        _ = linux.fcntl(fd, linux.F.SETFL, @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
        var sent: usize = 0;
        while (sent < bytes.len) {
            var p = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
            if (linux.poll(&p, 1, 3000) != 1) return;
            const rc = linux.write(fd, bytes[sent..].ptr, bytes.len - sent);
            switch (linux.errno(rc)) {
                .SUCCESS => sent += rc,
                .AGAIN, .INTR => continue,
                else => return,
            }
        }
    }

    fn isText(mime: []const u8) bool {
        for (kept[0..texts]) |k| if (std.mem.eql(u8, k, mime)) return true;
        return std.mem.eql(u8, mime, "STRING") or std.mem.eql(u8, mime, "TEXT");
    }

    fn onCancelled(data: ?*anyopaque, proxy: *Proxy) callconv(.c) void {
        const self: *Clips = @ptrCast(@alignCast(data));
        if (self.source == proxy) self.source = null;
        _ = wl.marshal(proxy, 1, null, 1, 1, @constCast(&[_]Arg{.{ .u = 0 }}));
    }

    const registry_listener = [_]*const anyopaque{ @ptrCast(&global), @ptrCast(&ignore) };
    const offer_listener = [_]*const anyopaque{@ptrCast(&onMime)};
    const device_listener = [_]*const anyopaque{ @ptrCast(&onOffer), @ptrCast(&onSelection), @ptrCast(&onFinished), @ptrCast(&onPrimary) };
    const source_listener = [_]*const anyopaque{ @ptrCast(&onSend), @ptrCast(&onCancelled) };

    fn receive(self: *Clips, o: *Offer, mime: [:0]const u8) ?[]u8 {
        var fds: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return null;
        defer _ = linux.close(fds[0]);
        var args = [_]Arg{ .{ .s = mime }, .{ .i = fds[1] } };
        _ = wl.marshal(o.proxy, 0, null, 1, 0, &args);
        _ = wl.flush(self.display);
        _ = linux.close(fds[1]);
        var out: std.ArrayList(u8) = .empty;
        var buf: [65536]u8 = undefined;
        while (true) {
            var p = [_]linux.pollfd{.{ .fd = fds[0], .events = linux.POLL.IN, .revents = 0 }};
            const ready = linux.poll(&p, 1, 2000);
            const rc = if (ready == 1) linux.read(fds[0], &buf, buf.len) else 1;
            if (ready == 1 and linux.errno(rc) == .SUCCESS and rc == 0) break;
            if (ready != 1 or linux.errno(rc) != .SUCCESS or out.items.len + rc > max_part) {
                out.deinit(self.gpa);
                return null;
            }
            out.appendSlice(self.gpa, buf[0..rc]) catch {
                out.deinit(self.gpa);
                return null;
            };
        }
        if (out.items.len == 0) {
            out.deinit(self.gpa);
            return null;
        }
        return out.toOwnedSlice(self.gpa) catch null;
    }

    fn take(self: *Clips) void {
        const o = self.fresh orelse return;
        self.fresh = null;
        defer self.drop(o);
        if (o.mine or !self.on.load(.acquire)) return;
        self.hidden = o.secret;
        if (o.secret) return;
        var item: Item = .{ .id = self.next_id };
        self.next_id += 1;
        var got_text = false;
        for (kept, o.has, 0..) |mime, has, i| {
            if (!has or (i < texts and got_text)) continue;
            const bytes = self.receive(o, mime) orelse continue;
            if (i < texts) got_text = true;
            item.parts[item.n] = .{ .mime = if (i < texts) kept[0] else mime, .bytes = bytes };
            item.n += 1;
        }
        const blank = if (item.text()) |t| std.mem.trim(u8, t, " \t\r\n").len == 0 else item.image() == null;
        if (blank) return item.free(self.gpa);
        self.insert(item);
        self.wake();
    }

    fn serve(self: *Clips) bool {
        const d = self.device orelse return false;
        self.lock();
        var mimes: [kept.len][:0]const u8 = undefined;
        var n: usize = 0;
        if (self.items.items.len > 0) {
            const it = &self.items.items[0];
            self.served = it.id;
            for (it.parts[0..it.n]) |p| {
                mimes[n] = p.mime;
                n += 1;
            }
        }
        self.unlock();
        if (n == 0) return false;
        var fresh = [_]Arg{.{ .u = 0 }};
        const source = wl.marshal(self.manager.?, 0, &source_interface, 1, 0, &fresh) orelse return false;
        _ = wl.add_listener(source, &source_listener, self);
        for (mimes[0..n]) |m| {
            offerMime(source, m);
            if (std.mem.eql(u8, m, kept[0])) for (kept[1..texts]) |x| offerMime(source, x);
        }
        offerMime(source, mark);
        var args = [_]Arg{.{ .o = source }};
        _ = wl.marshal(d, 0, null, 1, 0, &args);
        self.source = source;
        return true;
    }

    fn offerMime(source: *Proxy, mime: [:0]const u8) void {
        var args = [_]Arg{.{ .s = mime }};
        _ = wl.marshal(source, 0, null, 1, 0, &args);
    }

    fn answer(self: *Clips) void {
        self.lock();
        const id = self.wanted;
        self.wanted = null;
        var found = false;
        if (id) |x| for (self.items.items, 0..) |it, i| if (it.id == x) {
            const one = self.items.orderedRemove(i);
            self.items.insertAssumeCapacity(0, one);
            self.generation += 1;
            found = true;
            break;
        };
        self.unlock();
        if (!found or !self.serve()) return;
        _ = wl.roundtrip(self.display);
        self.placed.store(true, .release);
        self.wake();
    }

    fn run(self: *Clips) void {
        if (!load()) return;
        self.display = wl.connect(null) orelse return;
        var args = [_]Arg{.{ .u = 0 }};
        const registry = wl.marshal(self.display, 1, wl.registry_interface, 1, 0, &args) orelse return;
        _ = wl.add_listener(registry, &registry_listener, self);
        _ = wl.roundtrip(self.display);
        const m = self.manager orelse return;
        var dev = [_]Arg{ .{ .u = 0 }, .{ .o = self.seat orelse return } };
        self.device = wl.marshal(m, 1, &device_interface, 1, 0, &dev);
        _ = wl.add_listener(self.device orelse return, &device_listener, self);
        while (self.device != null) {
            _ = wl.dispatch_pending(self.display);
            self.take();
            if (self.emptied) {
                self.emptied = false;
                if (!self.hidden and self.refill.load(.acquire)) _ = self.serve();
            }
            _ = wl.flush(self.display);
            var p = [_]linux.pollfd{
                .{ .fd = wl.get_fd(self.display), .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = self.bell, .events = linux.POLL.IN, .revents = 0 },
            };
            _ = linux.poll(&p, 2, -1);
            if (p[1].revents != 0) {
                var n: u64 = 0;
                _ = linux.read(self.bell, std.mem.asBytes(&n), 8);
                self.answer();
            }
            if (p[0].revents != 0 and wl.dispatch(self.display) < 0) return;
        }
    }
};

fn testItem(gpa: std.mem.Allocator, id: u64, text: []const u8) !Item {
    var it: Item = .{ .id = id, .n = 1 };
    it.parts[0] = .{ .mime = kept[0], .bytes = try gpa.dupe(u8, text) };
    return it;
}

fn quiet() void {}

test "the same text moves to the front, old ones go" {
    const gpa = std.testing.allocator;
    var c: Clips = .{ .gpa = gpa, .wake = &quiet, .keep = 2 };
    defer c.items.deinit(gpa);
    c.insert(try testItem(gpa, 1, "a"));
    c.insert(try testItem(gpa, 2, "b"));
    c.insert(try testItem(gpa, 3, "a"));
    try std.testing.expectEqual(@as(usize, 2), c.items.items.len);
    try std.testing.expectEqualStrings("a", c.items.items[0].text().?);
    c.insert(try testItem(gpa, 4, "c"));
    try std.testing.expectEqual(@as(usize, 2), c.items.items.len);
    try std.testing.expectEqualStrings("a", c.items.items[1].text().?);
    c.forget(4);
    try std.testing.expectEqual(@as(usize, 1), c.items.items.len);
    c.forget(null);
    try std.testing.expectEqual(@as(usize, 0), c.items.items.len);
}
