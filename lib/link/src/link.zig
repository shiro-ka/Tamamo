const std = @import("std");
const linux = std.os.linux;

pub const tab_height = 30;

pub const Item = enum {
    none,
    copy,
    paste,
    cut,
    undo,
    screenshot,
    close,
    mute,
    launcher,
    clipboard,
    move,

    pub const old_names = .{.{ "history", "clipboard" }};
};

pub const Shape = enum { two, main, three, four };

pub const Order = union(enum) {
    activate: u32,
    drag: u32,
    minimize: u32,
    close: u32,
    paste,
    logout,
    @"reload-ring",
    @"reload-windows",
    @"pause-ring": bool,
    @"pause-screens": bool,
    arrange: struct { shape: Shape, x: i32, y: i32 },
    screen: struct { x: i32, y: i32 },

    pub fn write(self: Order, w: *std.Io.Writer) !void {
        try w.writeAll(@tagName(self));
        switch (self) {
            .activate, .drag, .minimize, .close => |id| try w.print(" {d}", .{id}),
            .@"pause-ring", .@"pause-screens" => |on| try w.writeAll(if (on) " on" else " off"),
            .arrange => |a| try w.print(" {s} {d} {d}", .{ @tagName(a.shape), a.x, a.y }),
            .screen => |a| try w.print(" {d} {d}", .{ a.x, a.y }),
            .paste, .logout, .@"reload-ring", .@"reload-windows" => {},
        }
        try w.writeByte('\n');
    }

    pub fn read(line: []const u8) !Order {
        var words: Words = .{ .it = std.mem.splitScalar(u8, line, ' ') };
        const verb = std.meta.stringToEnum(std.meta.Tag(Order), try words.next()) orelse return error.Unknown;
        const got: Order = switch (verb) {
            inline .activate, .drag, .minimize, .close => |v| @unionInit(Order, @tagName(v), try words.int(u32)),
            inline .@"pause-ring", .@"pause-screens" => |v| @unionInit(Order, @tagName(v), try words.choice(enum { off, on }) == .on),
            .arrange => .{ .arrange = .{ .shape = try words.choice(Shape), .x = try words.int(i32), .y = try words.int(i32) } },
            .screen => .{ .screen = .{ .x = try words.int(i32), .y = try words.int(i32) } },
            inline .paste, .logout, .@"reload-ring", .@"reload-windows" => |v| @unionInit(Order, @tagName(v), {}),
        };
        if (words.it.next() != null) return error.TooLong;
        return got;
    }
};

pub const Ask = struct {
    pub const Kind = enum { launcher, power, clipboard };

    seq: u32 = 0,
    kind: Kind = .launcher,
    x: i32 = 0,
    y: i32 = 0,
};

pub const Menu = struct { seq: u32 = 0, id: u32 = 0, x: i32 = 0, y: i32 = 0 };

pub const Ring = struct {
    seq: u32,
    x: i32,
    y: i32,
    at: ?usize,
    grab: bool,
    open: bool,
    appear: u16,
    fade: u16,
    linger: u16,
    items: [8]Item = @splat(.none),
};

pub const Ids = struct {
    list: [32]u32 = undefined,
    n: usize = 0,

    pub fn add(self: *Ids, id: u32) void {
        if (self.n == self.list.len) return;
        self.list[self.n] = id;
        self.n += 1;
    }

    pub fn items(self: *const Ids) []const u32 {
        return self.list[0..self.n];
    }
};

pub const Tabs = struct { x: i32, y: i32, w: u32, active: u32, ids: Ids = .{} };
pub const Switcher = struct { at: usize = 0, ids: Ids = .{} };

pub const Window = struct {
    id: u32,
    focused: bool,
    here: bool,
    minimized: bool,
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    ident: []const u8 = "",
    app_id: []const u8,
    title: []const u8,
};

pub const State = union(enum) {
    ask: Ask,
    menu: Menu,
    ring: Ring,
    corner: u16,
    tabs: Tabs,
    switcher: Switcher,
    stack: Ids,
    games: Ids,
    window: Window,

    pub fn write(self: State, w: *std.Io.Writer) !void {
        try w.writeAll(@tagName(self));
        switch (self) {
            .ask => |a| try w.print("\t{d}\t{s}\t{d}\t{d}", .{ a.seq, @tagName(a.kind), a.x, a.y }),
            .menu => |m| try w.print("\t{d}\t{d}\t{d}\t{d}", .{ m.seq, m.id, m.x, m.y }),
            .ring => |r| {
                try w.print("\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}", .{ r.seq, r.x, r.y, if (r.at) |i| @as(i32, @intCast(i)) else -1, @intFromBool(r.grab), @intFromBool(r.open), r.appear, r.fade, r.linger });
                for (r.items) |it| try w.print("\t{s}", .{@tagName(it)});
            },
            .corner => |c| try w.print("\t{d}", .{c}),
            .tabs => |t| {
                try w.print("\t{d}\t{d}\t{d}\t{d}", .{ t.x, t.y, t.w, t.active });
                for (t.ids.items()) |id| try w.print("\t{d}", .{id});
            },
            .switcher => |s| {
                try w.print("\t{d}", .{s.at});
                for (s.ids.items()) |id| try w.print("\t{d}", .{id});
            },
            .stack, .games => |s| for (s.items()) |id| try w.print("\t{d}", .{id}),
            .window => |v| try w.print("\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{d}\t{s}\t{s}\t{s}", .{ v.id, @intFromBool(v.focused), @intFromBool(v.here), @intFromBool(v.minimized), v.x, v.y, v.w, v.h, v.ident, v.app_id, v.title }),
        }
        try w.writeByte('\n');
    }

    pub fn read(line: []const u8) !State {
        var words: Words = .{ .it = std.mem.splitScalar(u8, line, '\t') };
        return switch (std.meta.stringToEnum(std.meta.Tag(State), try words.next()) orelse return error.Unknown) {
            .ask => .{ .ask = .{ .seq = try words.int(u32), .kind = try words.choice(Ask.Kind), .x = try words.int(i32), .y = try words.int(i32) } },
            .menu => .{ .menu = .{ .seq = try words.int(u32), .id = try words.int(u32), .x = try words.int(i32), .y = try words.int(i32) } },
            .ring => {
                var r: Ring = .{ .seq = try words.int(u32), .x = try words.int(i32), .y = try words.int(i32), .at = null, .grab = false, .open = false, .appear = 0, .fade = 0, .linger = 0 };
                const at = try words.int(i32);
                if (at >= 0 and at < r.items.len) r.at = @intCast(at);
                r.grab = try words.flag();
                r.open = try words.flag();
                r.appear = try words.int(u16);
                r.fade = try words.int(u16);
                r.linger = try words.int(u16);
                for (&r.items) |*it| it.* = try words.choice(Item);
                return .{ .ring = r };
            },
            .corner => .{ .corner = try words.int(u16) },
            .tabs => .{ .tabs = .{ .x = try words.int(i32), .y = try words.int(i32), .w = try words.int(u32), .active = try words.int(u32), .ids = try words.ids() } },
            .switcher => .{ .switcher = .{ .at = try words.int(usize), .ids = try words.ids() } },
            .stack => .{ .stack = try words.ids() },
            .games => .{ .games = try words.ids() },
            .window => .{ .window = .{
                .id = try words.int(u32),
                .focused = try words.flag(),
                .here = try words.flag(),
                .minimized = try words.flag(),
                .x = try words.int(i32),
                .y = try words.int(i32),
                .w = try words.int(u32),
                .h = try words.int(u32),
                .ident = try words.next(),
                .app_id = try words.next(),
                .title = words.it.rest(),
            } },
        };
    }
};

const Words = struct {
    it: std.mem.SplitIterator(u8, .scalar),

    fn next(self: *Words) ![]const u8 {
        return self.it.next() orelse error.Short;
    }

    fn int(self: *Words, comptime T: type) !T {
        return std.fmt.parseInt(T, try self.next(), 10);
    }

    fn flag(self: *Words) !bool {
        return try self.int(u1) != 0;
    }

    fn choice(self: *Words, comptime T: type) !T {
        return std.meta.stringToEnum(T, try self.next()) orelse error.Unknown;
    }

    fn ids(self: *Words) !Ids {
        var out: Ids = .{};
        while (self.it.next()) |text| out.add(try std.fmt.parseInt(u32, text, 10));
        return out;
    }
};

pub fn stateEnd(text: []const u8) ?usize {
    if (text.len > 0 and text[0] == '\n') return 1;
    return if (std.mem.find(u8, text, "\n\n")) |i| i + 2 else null;
}

pub fn address(dir: ?[*:0]const u8, display: ?[*:0]const u8) ?linux.sockaddr.un {
    var out: linux.sockaddr.un = .{ .path = @splat(0) };
    _ = std.fmt.bufPrint(out.path[0 .. out.path.len - 1], "{s}/tamamo-wm-{s}.sock", .{ dir orelse return null, display orelse return null }) catch return null;
    return out;
}

pub fn connect() ?i32 {
    const to = address(std.c.getenv("XDG_RUNTIME_DIR"), std.c.getenv("WAYLAND_DISPLAY")) orelse return null;
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    if (linux.errno(linux.connect(fd, @ptrCast(&to), @sizeOf(linux.sockaddr.un))) == .SUCCESS) return fd;
    _ = linux.close(fd);
    return null;
}

pub fn send(fd: i32, order: Order) void {
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    order.write(&w) catch return;
    _ = linux.sendto(fd, w.buffered().ptr, w.end, linux.MSG.NOSIGNAL, null, 0);
}

pub fn tell(order: Order) void {
    const fd = connect() orelse return;
    defer _ = linux.close(fd);
    send(fd, order);
}

pub fn readOnce(buf: []u8) []const u8 {
    const fd = connect() orelse return "";
    defer _ = linux.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        var p = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        if (linux.poll(&p, 1, 200) != 1) break;
        const rc = linux.read(fd, buf[n..].ptr, buf.len - n);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        n += rc;
        if (stateEnd(buf[0..n]) != null) break;
    }
    return buf[0..n];
}

test "orders are read as they were written" {
    const all = [_]Order{
        .{ .activate = 7 },                                         .{ .drag = 4294967295 },
        .{ .minimize = 0 },                                         .{ .close = 12 },
        .paste,                                                     .logout,
        .@"reload-ring",                                            .@"reload-windows",
        .{ .@"pause-ring" = true },                                 .{ .@"pause-ring" = false },
        .{ .@"pause-screens" = true },                              .{ .@"pause-screens" = false },
        .{ .arrange = .{ .shape = .three, .x = -1920, .y = 540 } }, .{ .screen = .{ .x = -960, .y = 540 } },
    };
    for (all) |o| {
        var buf: [128]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try o.write(&w);
        try std.testing.expectEqual('\n', w.buffered()[w.end - 1]);
        try std.testing.expectEqualDeep(o, try Order.read(w.buffered()[0 .. w.end - 1]));
    }
    try std.testing.expectError(error.Unknown, Order.read("look 0"));
    try std.testing.expectError(error.Short, Order.read("close"));
    try std.testing.expectError(error.TooLong, Order.read("paste 0"));
    try std.testing.expectError(error.Unknown, Order.read("arrange five 0 0"));
}

test "states are read as they were written" {
    var ids: Ids = .{};
    for (1..40) |i| ids.add(@intCast(i));
    try std.testing.expectEqual(32, ids.n);
    const all = [_]State{
        .{ .ask = .{ .seq = 3, .kind = .power, .x = -5, .y = 900 } },
        .{ .ring = .{ .seq = 9, .x = 10, .y = -20, .at = 6, .grab = true, .open = false, .appear = 80, .fade = 120, .linger = 65535, .items = .{ .copy, .none, .move, .clipboard, .cut, .mute, .undo, .launcher } } },
        .{ .ring = .{ .seq = 10, .x = 0, .y = 0, .at = null, .grab = false, .open = true, .appear = 0, .fade = 0, .linger = 0 } },
        .{ .menu = .{ .seq = 4, .id = 12, .x = -30, .y = 24 } },
        .{ .corner = 7 },
        .{ .tabs = .{ .x = 8, .y = 8, .w = 604, .active = 2, .ids = ids } },
        .{ .switcher = .{ .at = 1, .ids = ids } },
        .{ .stack = ids },
        .{ .games = ids },
        .{ .window = .{ .id = 5, .focused = true, .here = false, .minimized = true, .x = -8, .y = 38, .w = 604, .h = 750, .ident = "4f2a", .app_id = "org.example.App", .title = "題名\tのつづき" } },
        .{ .window = .{ .id = 6, .focused = false, .here = true, .minimized = false, .x = 0, .y = 0, .w = 0, .h = 0, .app_id = "", .title = "" } },
    };
    for (all) |s| {
        var buf: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try s.write(&w);
        const got = try State.read(w.buffered()[0 .. w.end - 1]);
        switch (s) {
            .tabs => |t| {
                try std.testing.expectEqualSlices(u32, t.ids.items(), got.tabs.ids.items());
                try std.testing.expectEqual(t.active, got.tabs.active);
            },
            .switcher => |t| try std.testing.expectEqualSlices(u32, t.ids.items(), got.switcher.ids.items()),
            else => try std.testing.expectEqualDeep(s, got),
        }
    }
    try std.testing.expectError(error.Short, State.read("ask\t1"));
    try std.testing.expectError(error.Unknown, State.read("look\t7"));
}

test "a state ends at the empty line" {
    try std.testing.expectEqual(null, stateEnd("corner\t7\n"));
    try std.testing.expectEqual(10, stateEnd("corner\t7\n\nask"));
    try std.testing.expectEqual(1, stateEnd("\ncorner"));
}
