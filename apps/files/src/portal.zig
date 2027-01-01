const std = @import("std");

pub const mime = "application/vnd.portal.filetransfer";

const Bus = opaque {};
const Msg = opaque {};
const Err = extern struct { name: ?[*:0]const u8 = null, message: ?[*:0]const u8 = null, need_free: c_int = 0 };

const Sd = struct {
    open_user: *const fn (*?*Bus) callconv(.c) c_int,
    close: *const fn (*Bus) callconv(.c) ?*Bus,
    new_method_call: *const fn (*Bus, *?*Msg, [*:0]const u8, [*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    append_basic: *const fn (*Msg, u8, *const anyopaque) callconv(.c) c_int,
    open_container: *const fn (*Msg, u8, [*:0]const u8) callconv(.c) c_int,
    close_container: *const fn (*Msg) callconv(.c) c_int,
    read_basic: *const fn (*Msg, u8, *anyopaque) callconv(.c) c_int,
    call: *const fn (*Bus, *Msg, u64, *Err, *?*Msg) callconv(.c) c_int,
    unref: *const fn (?*Msg) callconv(.c) ?*Msg,
    error_free: *const fn (*Err) callconv(.c) void,
};

var loaded: ?Sd = null;

fn load() ?*const Sd {
    if (loaded == null) {
        const lib = std.c.dlopen("libsystemd.so.0", .{ .NOW = true }) orelse return null;
        var out: Sd = undefined;
        inline for (.{
            .{ "open_user", "sd_bus_open_user" },
            .{ "close", "sd_bus_flush_close_unref" },
            .{ "new_method_call", "sd_bus_message_new_method_call" },
            .{ "append_basic", "sd_bus_message_append_basic" },
            .{ "open_container", "sd_bus_message_open_container" },
            .{ "close_container", "sd_bus_message_close_container" },
            .{ "read_basic", "sd_bus_message_read_basic" },
            .{ "call", "sd_bus_call" },
            .{ "unref", "sd_bus_message_unref" },
            .{ "error_free", "sd_bus_error_free" },
        }) |t| @field(out, t[0]) = @ptrCast(@alignCast(std.c.dlsym(lib, t[1]) orelse return null));
        loaded = out;
    }
    return &loaded.?;
}

const per_call = 16;
const most = 500;
const patience = 400 * std.time.ns_per_ms;

pub const Grant = struct {
    bus: *Bus,
    buf: [128]u8 = undefined,
    len: usize = 0,
    io: std.Io,
    until: i128,

    pub fn open(gpa: std.mem.Allocator, io: std.Io, dir: []const u8, names: []const []const u8) ?Grant {
        if (names.len == 0 or names.len > most) return null;
        const until = now(io) + patience;
        const sd = load() orelse return null;
        var writable = true;
        for (names) |name| {
            const full = std.fs.path.joinZ(gpa, &.{ dir, name }) catch return null;
            defer gpa.free(full);
            const about = std.Io.Dir.cwd().statFile(io, full, .{ .follow_symlinks = false }) catch return null;
            if (about.kind != .file) return null;
            if (std.c.access(full, std.posix.W_OK) != 0) writable = false;
        }
        var bus: ?*Bus = null;
        if (sd.open_user(&bus) < 0) return null;
        var out: Grant = .{ .bus = bus orelse return null, .io = io, .until = until };
        out.begin(sd, writable) catch {
            out.close();
            return null;
        };
        var rest = names;
        while (rest.len > 0) {
            const n = @min(rest.len, per_call);
            out.add(gpa, sd, dir, rest[0..n]) catch break;
            rest = rest[n..];
        }
        if (rest.len > 0) {
            out.close();
            return null;
        }
        return out;
    }

    pub fn key(self: *const Grant) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn close(self: *const Grant) void {
        const sd = load() orelse return;
        _ = sd.close(self.bus);
    }

    fn begin(self: *Grant, sd: *const Sd, writable: bool) !void {
        const m = try self.message(sd, "StartTransfer");
        defer _ = sd.unref(m);
        try ok(sd.open_container(m, 'a', "{sv}"));
        for ([_][*:0]const u8{ "writable", "autostop" }, [_]c_int{ @intFromBool(writable), 0 }) |name, value| {
            try ok(sd.open_container(m, 'e', "sv"));
            try ok(sd.append_basic(m, 's', name));
            try ok(sd.open_container(m, 'v', "b"));
            try ok(sd.append_basic(m, 'b', &value));
            try ok(sd.close_container(m));
            try ok(sd.close_container(m));
        }
        try ok(sd.close_container(m));
        const reply = try self.ask(sd, m);
        defer _ = sd.unref(reply);
        var text: [*:0]const u8 = "";
        try ok(sd.read_basic(reply, 's', @ptrCast(&text)));
        const got = std.mem.span(text);
        if (got.len == 0 or got.len >= self.buf.len) return error.Portal;
        @memcpy(self.buf[0..got.len], got);
        self.buf[got.len] = 0;
        self.len = got.len;
    }

    fn add(self: *Grant, gpa: std.mem.Allocator, sd: *const Sd, dir: []const u8, names: []const []const u8) !void {
        const m = try self.message(sd, "AddFiles");
        defer _ = sd.unref(m);
        try ok(sd.append_basic(m, 's', &self.buf));
        try ok(sd.open_container(m, 'a', "h"));
        for (names) |name| {
            const full = try std.fs.path.joinZ(gpa, &.{ dir, name });
            defer gpa.free(full);
            const fd = std.c.open(full, .{ .PATH = true, .CLOEXEC = true });
            if (fd < 0) return error.Portal;
            defer _ = std.c.close(fd);
            try ok(sd.append_basic(m, 'h', &fd));
        }
        try ok(sd.close_container(m));
        try ok(sd.open_container(m, 'a', "{sv}"));
        try ok(sd.close_container(m));
        _ = sd.unref(try self.ask(sd, m));
    }

    fn message(self: *Grant, sd: *const Sd, method: [*:0]const u8) !*Msg {
        var m: ?*Msg = null;
        try ok(sd.new_method_call(self.bus, &m, "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents", "org.freedesktop.portal.FileTransfer", method));
        return m orelse error.Portal;
    }

    fn ask(self: *Grant, sd: *const Sd, m: *Msg) !*Msg {
        var err: Err = .{};
        defer sd.error_free(&err);
        var reply: ?*Msg = null;
        const left = @divTrunc(self.until - now(self.io), std.time.ns_per_us);
        if (left <= 0) return error.Portal;
        try ok(sd.call(self.bus, m, @intCast(left), &err, &reply));
        return reply orelse error.Portal;
    }
};

fn ok(r: c_int) !void {
    if (r < 0) return error.Portal;
}

fn now(io: std.Io) i128 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}
