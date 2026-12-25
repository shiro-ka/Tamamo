const std = @import("std");
const tray = @import("tray.zig");
const linux = std.os.linux;
const Sd = tray.Sd;
const Bus = tray.Bus;
const Msg = tray.Msg;
const Err = tray.Err;
const Text = tray.Text;

const service = "org.freedesktop.PolicyKit1";
const authority = "/org/freedesktop/PolicyKit1/Authority";
const authority_iface = "org.freedesktop.PolicyKit1.Authority";
const agent_iface = "org.freedesktop.PolicyKit1.AuthenticationAgent";
const agent_path = "/org/tamamo/PolicyKit1/AuthenticationAgent";
const helper_socket = "/run/polkit/agent-helper.socket";
const helper_program = "/usr/lib/polkit-1/polkit-agent-helper-1";
const max_tries = 3;

const Extra = struct {
    open_system: *const fn (*?*Bus) callconv(.c) c_int,
    reply_error: *const fn (*Msg, *const Err) callconv(.c) c_int,
    ref: *const fn (*Msg) callconv(.c) ?*Msg,

    fn load() ?Extra {
        const lib = std.c.dlopen("libsystemd.so.0", .{ .NOW = true }) orelse return null;
        var out: Extra = undefined;
        inline for (.{ .{ "open_system", "sd_bus_open_system" }, .{ "reply_error", "sd_bus_reply_method_error" }, .{ "ref", "sd_bus_message_ref" } }) |t|
            @field(out, t[0]) = @ptrCast(@alignCast(std.c.dlsym(lib, t[1]) orelse return null));
        return out;
    }
};

const Asked = struct { msg: *Msg, message: Text(600), cookie: Text(256), uid: u32 };

pub const View = struct { on: bool = false, message: Text(600) = .{}, user: Text(64) = .{}, own: bool = true, checking: bool = false, wrong: bool = false, serial: u32 = 0 };

pub const Agent = struct {
    gpa: std.mem.Allocator,
    sd: Sd,
    extra: Extra,
    bus: *Bus,
    wake: *const fn () void,
    pipe: [2]c_int = .{ -1, -1 },
    mutex: std.c.pthread_mutex_t = .{},
    view: View = .{},
    secret: [512]u8 = @splat(0),
    secret_n: usize = 0,
    has_secret: bool = false,
    stop: bool = false,

    asked: std.ArrayList(Asked) = .empty,
    helper: i32 = -1,
    child: i32 = 0,
    wants: bool = false,
    registered: bool = false,
    tries: u32 = 0,
    line: [1024]u8 = undefined,
    line_n: usize = 0,

    pub fn start(gpa: std.mem.Allocator, wake: *const fn () void) ?*Agent {
        const sd = Sd.load() orelse return null;
        const extra = Extra.load() orelse return null;
        var bus: ?*Bus = null;
        if (extra.open_system(&bus) < 0) return null;
        const self = gpa.create(Agent) catch return null;
        self.* = .{ .gpa = gpa, .sd = sd, .extra = extra, .bus = bus.?, .wake = wake };
        _ = linux.mlock(&self.secret, self.secret.len);
        if (std.c.pipe(&self.pipe) != 0) return null;
        if (sd.add_object(self.bus, null, agent_path, &onCall, self) < 0) return null;
        _ = sd.add_match(self.bus, null, "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.freedesktop.PolicyKit1'", &onOwner, self);
        self.registered = self.register();
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
        t.detach();
        return self;
    }

    fn onOwner(msg: ?*Msg, data: ?*anyopaque, _: ?*Err) callconv(.c) c_int {
        const self: *Agent = @ptrCast(@alignCast(data));
        const m = msg orelse return 0;
        for (0..2) |_| _ = self.readText(m) orelse return 0;
        const owner = self.readText(m) orelse return 0;
        if (owner.len > 0) self.registered = false;
        return 0;
    }

    fn register(self: *Agent) bool {
        const sd = &self.sd;
        const session = std.c.getenv("XDG_SESSION_ID") orelse return false;
        var m: ?*Msg = null;
        if (sd.new_method_call(self.bus, &m, service, authority, authority_iface, "RegisterAuthenticationAgent") < 0) return false;
        defer _ = sd.unref(m);
        const c = m.?;
        _ = sd.open_container(c, 'r', "sa{sv}");
        _ = sd.append_basic(c, 's', "unix-session");
        _ = sd.open_container(c, 'a', "{sv}");
        _ = sd.open_container(c, 'e', "sv");
        _ = sd.append_basic(c, 's', "session-id");
        _ = sd.open_container(c, 'v', "s");
        _ = sd.append_basic(c, 's', session);
        for (0..4) |_| _ = sd.close_container(c);
        _ = sd.append_basic(c, 's', std.c.getenv("LANG") orelse "C");
        _ = sd.append_basic(c, 's', agent_path);
        var err: Err = .{};
        defer sd.error_free(&err);
        var r: ?*Msg = null;
        defer _ = sd.unref(r);
        if (sd.call(self.bus, c, 3 * std.time.us_per_s, &err, &r) >= 0) return true;
        std.debug.print("polkit: {s}\n", .{err.message orelse "?"});
        return false;
    }

    fn lock(self: *Agent) void {
        _ = std.c.pthread_mutex_lock(&self.mutex);
    }

    fn unlock(self: *Agent) void {
        _ = std.c.pthread_mutex_unlock(&self.mutex);
    }

    pub fn look(self: *Agent) View {
        self.lock();
        defer self.unlock();
        return self.view;
    }

    fn poke(self: *Agent) void {
        const b = [1]u8{1};
        _ = std.c.write(self.pipe[1], &b, 1);
    }

    pub fn submit(self: *Agent, text: []const u8) void {
        self.lock();
        self.secret_n = @min(text.len, self.secret.len);
        @memcpy(self.secret[0..self.secret_n], text[0..self.secret_n]);
        self.has_secret = true;
        self.view.checking = true;
        self.view.wrong = false;
        self.unlock();
        self.poke();
    }

    pub fn cancel(self: *Agent) void {
        self.lock();
        self.stop = true;
        self.unlock();
        self.poke();
    }

    fn readText(self: *Agent, m: *Msg) ?[]const u8 {
        var s: ?[*:0]const u8 = null;
        if (self.sd.read_basic(m, 's', @ptrCast(&s)) <= 0) return null;
        return std.mem.span(s.?);
    }

    fn onCall(msg: ?*Msg, data: ?*anyopaque, _: ?*Err) callconv(.c) c_int {
        const self: *Agent = @ptrCast(@alignCast(data));
        const m = msg orelse return 0;
        const sd = &self.sd;
        if (sd.is_call(m, agent_iface, "BeginAuthentication") > 0) {
            const a = self.parse(m) orelse return -22;
            self.asked.append(self.gpa, a) catch return -12;
            if (self.asked.items.len == 1) self.begin(true);
            return 1;
        }
        if (sd.is_call(m, agent_iface, "CancelAuthentication") > 0) {
            const cookie = self.readText(m) orelse return -22;
            for (self.asked.items, 0..) |a, i| if (std.mem.eql(u8, a.cookie.get(), cookie)) {
                self.finish(i, false);
                break;
            };
            var r: ?*Msg = null;
            if (sd.new_return(m, &r) < 0) return -12;
            defer _ = sd.unref(r);
            _ = sd.send(self.bus, r.?, null);
            return 1;
        }
        return 0;
    }

    fn parse(self: *Agent, m: *Msg) ?Asked {
        const sd = &self.sd;
        var a: Asked = .{ .msg = m, .message = .{}, .cookie = .{}, .uid = std.math.maxInt(u32) };
        _ = self.readText(m) orelse return null;
        a.message.set(self.readText(m) orelse return null);
        _ = self.readText(m) orelse return null;
        if (sd.skip(m, "a{ss}") < 0) return null;
        const cookie = self.readText(m) orelse return null;
        if (cookie.len > 256) return null;
        a.cookie.set(cookie);
        const me = std.c.getuid();
        if (sd.enter(m, 'a', "(sa{sv})") <= 0) return null;
        while (sd.enter(m, 'r', "sa{sv}") > 0) {
            const kind = self.readText(m) orelse return null;
            const is_user = std.mem.eql(u8, kind, "unix-user");
            if (sd.enter(m, 'a', "{sv}") < 0) return null;
            while (sd.enter(m, 'e', "sv") > 0) {
                const key = self.readText(m) orelse return null;
                if (is_user and std.mem.eql(u8, key, "uid")) {
                    var uid: u32 = 0;
                    if (sd.enter(m, 'v', "u") <= 0 or sd.read_basic(m, 'u', &uid) <= 0) return null;
                    _ = sd.exit(m);
                    if (uid == me or a.uid == std.math.maxInt(u32)) a.uid = uid;
                } else _ = sd.skip(m, "v");
                _ = sd.exit(m);
            }
            _ = sd.exit(m);
            _ = sd.exit(m);
        }
        _ = sd.exit(m);
        if (a.uid == std.math.maxInt(u32)) return null;
        a.msg = self.extra.ref(m) orelse return null;
        return a;
    }

    fn begin(self: *Agent, first: bool) void {
        const a = &self.asked.items[0];
        if (first) self.tries = 0;
        self.wants = false;
        self.line_n = 0;
        const who = std.c.getpwuid(a.uid);
        const name = if (who) |p| p.name else null;
        self.lock();
        if (first) {
            self.wipe();
            self.stop = false;
            self.view = .{ .on = true, .message = a.message, .own = a.uid == std.c.getuid(), .serial = self.view.serial +% 1 };
            if (name) |n| self.view.user.set(std.mem.span(n));
        }
        self.unlock();
        self.wake();
        if (name == null or !self.open(name.?, a.cookie.get())) self.finish(0, false);
    }

    fn wipe(self: *Agent) void {
        std.crypto.secureZero(u8, &self.secret);
        self.secret_n = 0;
        self.has_secret = false;
    }

    fn send(self: *Agent, bytes: []const u8) bool {
        const rc = linux.sendto(self.helper, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL, null, 0);
        return linux.errno(rc) == .SUCCESS and rc == bytes.len;
    }

    fn open(self: *Agent, name: [*:0]const u8, cookie: []const u8) bool {
        self.close();
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(rc) != .SUCCESS) return false;
        self.helper = @intCast(rc);
        var addr: linux.sockaddr.un = .{ .path = @splat(0) };
        @memcpy(addr.path[0..helper_socket.len], helper_socket);
        if (linux.errno(linux.connect(self.helper, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) == .SUCCESS) {
            if (!self.send(std.mem.span(name)) or !self.send("\n")) return false;
        } else if (!self.spawn(name)) return false;
        return self.send(cookie) and self.send("\n");
    }

    fn spawn(self: *Agent, name: [*:0]const u8) bool {
        self.close();
        var fds: [2]i32 = undefined;
        if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &fds)) != .SUCCESS) return false;
        const argv = [_:null]?[*:0]const u8{ helper_program, name, null };
        const pid = std.c.fork();
        if (pid < 0) {
            for (fds) |fd| _ = linux.close(fd);
            return false;
        }
        if (pid == 0) {
            _ = linux.dup2(fds[1], 0);
            _ = linux.dup2(fds[1], 1);
            _ = std.c.execve(helper_program, &argv, std.c.environ);
            std.c._exit(127);
        }
        _ = linux.close(fds[1]);
        self.helper = fds[0];
        self.child = pid;
        return true;
    }

    fn close(self: *Agent) void {
        if (self.helper >= 0) _ = linux.close(self.helper);
        self.helper = -1;
        if (self.child > 0) if (std.Thread.spawn(.{}, reap, .{self.child})) |t| t.detach() else |_| {};
        self.child = 0;
    }

    fn reap(pid: i32) void {
        var status: c_int = 0;
        _ = std.c.waitpid(pid, &status, 0);
    }

    fn finish(self: *Agent, i: usize, ok: bool) void {
        const a = self.asked.orderedRemove(i);
        defer _ = self.sd.unref(a.msg);
        if (ok) {
            var r: ?*Msg = null;
            if (self.sd.new_return(a.msg, &r) >= 0) {
                defer _ = self.sd.unref(r);
                _ = self.sd.send(self.bus, r.?, null);
            }
        } else _ = self.extra.reply_error(a.msg, &.{ .name = "org.freedesktop.PolicyKit1.Error.Cancelled", .message = "Cancelled" });
        if (i != 0) return;
        self.close();
        self.lock();
        self.wipe();
        self.stop = false;
        self.view.on = false;
        self.unlock();
        self.wake();
        if (self.asked.items.len > 0) self.begin(true);
    }

    fn answer(self: *Agent) void {
        self.lock();
        const go = self.wants and self.has_secret;
        var ok = true;
        if (go) {
            ok = self.send(self.secret[0..self.secret_n]) and self.send("\n");
            self.wipe();
            self.wants = false;
        }
        self.unlock();
        if (!ok) self.failed();
    }

    fn failed(self: *Agent) void {
        self.close();
        self.tries += 1;
        if (self.tries >= max_tries) return self.finish(0, false);
        self.lock();
        self.view.checking = false;
        self.view.wrong = true;
        self.unlock();
        self.begin(false);
    }

    fn onLine(self: *Agent, line: []const u8) void {
        if (std.mem.startsWith(u8, line, "PAM_PROMPT_ECHO_OFF ")) {
            self.wants = true;
            self.answer();
        } else if (std.mem.startsWith(u8, line, "PAM_PROMPT_ECHO_ON ")) {
            _ = self.send("\n");
        } else if (std.mem.startsWith(u8, line, "SUCCESS")) {
            self.finish(0, true);
        } else if (std.mem.startsWith(u8, line, "FAILURE")) {
            self.failed();
        }
    }

    fn listen(self: *Agent) void {
        const rc = linux.read(self.helper, self.line[self.line_n..].ptr, self.line.len - self.line_n);
        if (linux.errno(rc) == .INTR) return;
        if (linux.errno(rc) != .SUCCESS or rc == 0) return self.failed();
        self.line_n += rc;
        const was = self.helper;
        while (std.mem.indexOfScalar(u8, self.line[0..self.line_n], '\n')) |end| {
            var one: [1024]u8 = undefined;
            @memcpy(one[0..end], self.line[0..end]);
            std.mem.copyForwards(u8, &self.line, self.line[end + 1 .. self.line_n]);
            self.line_n -= end + 1;
            self.onLine(one[0..end]);
            if (self.helper != was) return;
        }
        if (self.line_n == self.line.len) self.line_n = 0;
    }

    fn run(self: *Agent) void {
        while (true) {
            while (self.sd.process(self.bus, null) > 0) {}
            if (!self.registered and self.register()) {
                self.registered = true;
                continue;
            }
            _ = self.sd.flush(self.bus);
            var fds = [3]linux.pollfd{
                .{ .fd = self.sd.get_fd(self.bus), .events = @intCast(self.sd.get_events(self.bus)), .revents = 0 },
                .{ .fd = self.pipe[0], .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = self.helper, .events = linux.POLL.IN, .revents = 0 },
            };
            _ = linux.poll(&fds, 3, if (self.registered) -1 else 3000);
            if (fds[0].revents & (linux.POLL.HUP | linux.POLL.ERR) != 0) return;
            if (fds[1].revents != 0) {
                var b: [16]u8 = undefined;
                _ = std.c.read(self.pipe[0], &b, b.len);
                self.lock();
                const stop = self.stop;
                self.unlock();
                if (self.asked.items.len > 0) {
                    if (stop) {
                        self.finish(0, false);
                        continue;
                    }
                    self.answer();
                }
            }
            if (fds[2].revents != 0 and self.helper >= 0 and self.helper == fds[2].fd) self.listen();
        }
    }
};
