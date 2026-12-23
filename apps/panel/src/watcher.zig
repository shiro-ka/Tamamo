const std = @import("std");
const tray = @import("tray.zig");
const Sd = tray.Sd;
const Bus = tray.Bus;
const Msg = tray.Msg;
const Err = tray.Err;
const Text = tray.Text;

const name = "org.kde.StatusNotifierWatcher";
const path = "/StatusNotifierWatcher";
const props = "org.freedesktop.DBus.Properties";
const gone_match = "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg2=''";

const Entry = struct {
    full: Text(224) = .{},
    owner: Text(96) = .{},
};

pub const Watcher = struct {
    sd: Sd,
    bus: *Bus,
    list: [tray.max_items]Entry = undefined,
    n: usize = 0,

    pub fn attach(gpa: std.mem.Allocator, sd: Sd, bus: *Bus) void {
        const self = gpa.create(Watcher) catch return;
        self.* = .{ .sd = sd, .bus = bus };
        if (sd.add_object(bus, null, path, &onCall, self) < 0) return;
        _ = sd.add_match(bus, null, gone_match, &onGone, self);
        _ = sd.request_name(bus, name, 0);
        self.signal("StatusNotifierHostRegistered", null);
    }

    fn signal(self: *Watcher, member: [*:0]const u8, arg: ?[*:0]const u8) void {
        var m: ?*Msg = null;
        if (self.sd.new_signal(self.bus, &m, path, name, member) < 0) return;
        defer _ = self.sd.unref(m);
        if (arg) |a| _ = self.sd.append_basic(m.?, 's', a);
        _ = self.sd.send(self.bus, m.?, null);
    }

    fn add(self: *Watcher, service: []const u8, sender: []const u8) void {
        const e = entryOf(service, sender) orelse return;
        for (self.list[0..self.n]) |*x| if (std.mem.eql(u8, x.full.get(), e.full.get())) return;
        if (self.n == self.list.len) return;
        self.list[self.n] = e;
        self.n += 1;
        self.signal("StatusNotifierItemRegistered", self.list[self.n - 1].full.z());
    }

    fn onGone(msg: ?*Msg, data: ?*anyopaque, _: ?*Err) callconv(.c) c_int {
        const self: *Watcher = @ptrCast(@alignCast(data));
        var s: ?[*:0]const u8 = null;
        if (self.sd.read_basic(msg.?, 's', @ptrCast(&s)) <= 0) return 0;
        const owner = std.mem.span(s.?);
        var i: usize = 0;
        while (i < self.n) {
            if (!std.mem.eql(u8, self.list[i].owner.get(), owner)) {
                i += 1;
                continue;
            }
            const old = self.list[i];
            std.mem.copyForwards(Entry, self.list[i .. self.n - 1], self.list[i + 1 .. self.n]);
            self.n -= 1;
            self.signal("StatusNotifierItemUnregistered", old.full.z());
        }
        return 0;
    }

    fn onCall(msg: ?*Msg, data: ?*anyopaque, _: ?*Err) callconv(.c) c_int {
        const self: *Watcher = @ptrCast(@alignCast(data));
        const m = msg orelse return 0;
        const sd = &self.sd;
        const item = sd.is_call(m, name, "RegisterStatusNotifierItem") > 0;
        if (item or sd.is_call(m, name, "RegisterStatusNotifierHost") > 0) {
            var s: ?[*:0]const u8 = null;
            if (sd.read_basic(m, 's', @ptrCast(&s)) <= 0) return -22;
            const sender = if (sd.get_sender(m)) |p| std.mem.span(p) else "";
            if (item) self.add(std.mem.span(s.?), sender);
            const r = self.reply(m) orelse return -12;
            defer _ = sd.unref(r);
            _ = sd.send(self.bus, r, null);
            return 1;
        }
        if (sd.is_call(m, props, "Get") > 0) {
            var iface: ?[*:0]const u8 = null;
            var key: ?[*:0]const u8 = null;
            if (sd.read_basic(m, 's', @ptrCast(&iface)) <= 0 or sd.read_basic(m, 's', @ptrCast(&key)) <= 0) return -22;
            const prop = std.meta.stringToEnum(Prop, std.mem.span(key.?)) orelse return 0;
            const r = self.reply(m) orelse return -12;
            defer _ = sd.unref(r);
            self.appendProp(r, prop);
            _ = sd.send(self.bus, r, null);
            return 1;
        }
        if (sd.is_call(m, props, "GetAll") > 0) {
            const r = self.reply(m) orelse return -12;
            defer _ = sd.unref(r);
            _ = sd.open_container(r, 'a', "{sv}");
            for (std.enums.values(Prop)) |p| {
                _ = sd.open_container(r, 'e', "sv");
                _ = sd.append_basic(r, 's', @tagName(p).ptr);
                self.appendProp(r, p);
                _ = sd.close_container(r);
            }
            _ = sd.close_container(r);
            _ = sd.send(self.bus, r, null);
            return 1;
        }
        return 0;
    }

    const Prop = enum { RegisteredStatusNotifierItems, IsStatusNotifierHostRegistered, ProtocolVersion };

    fn appendProp(self: *Watcher, r: *Msg, prop: Prop) void {
        const sd = &self.sd;
        switch (prop) {
            .RegisteredStatusNotifierItems => {
                _ = sd.open_container(r, 'v', "as");
                _ = sd.open_container(r, 'a', "s");
                for (self.list[0..self.n]) |*e| _ = sd.append_basic(r, 's', e.full.z());
                _ = sd.close_container(r);
            },
            .IsStatusNotifierHostRegistered => {
                _ = sd.open_container(r, 'v', "b");
                const yes: c_int = 1;
                _ = sd.append_basic(r, 'b', &yes);
            },
            .ProtocolVersion => {
                _ = sd.open_container(r, 'v', "i");
                const zero: i32 = 0;
                _ = sd.append_basic(r, 'i', &zero);
            },
        }
        _ = sd.close_container(r);
    }

    fn reply(self: *Watcher, m: *Msg) ?*Msg {
        var r: ?*Msg = null;
        return if (self.sd.new_return(m, &r) < 0) null else r;
    }
};

fn entryOf(service: []const u8, sender: []const u8) ?Entry {
    if (service.len == 0) return null;
    var e: Entry = .{};
    const own_path = service[0] == '/';
    const owner = if (own_path) sender else service;
    if (owner.len == 0) return null;
    var buf: [224]u8 = undefined;
    e.full.set(std.fmt.bufPrint(&buf, "{s}{s}", .{ owner, if (own_path) service else "/StatusNotifierItem" }) catch return null);
    e.owner.set(owner);
    return e;
}

test "名前と道の2通りの登録" {
    const a = entryOf("org.kde.StatusNotifierItem-12-1", ":1.5").?;
    try std.testing.expectEqualStrings("org.kde.StatusNotifierItem-12-1/StatusNotifierItem", a.full.get());
    try std.testing.expectEqualStrings("org.kde.StatusNotifierItem-12-1", a.owner.get());
    const b = entryOf("/org/ayatana/NotificationItem/x", ":1.5").?;
    try std.testing.expectEqualStrings(":1.5/org/ayatana/NotificationItem/x", b.full.get());
    try std.testing.expectEqualStrings(":1.5", b.owner.get());
    try std.testing.expect(entryOf("", ":1.5") == null);
}
