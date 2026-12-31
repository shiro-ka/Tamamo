const std = @import("std");
const linux = std.os.linux;

const Winsize = extern struct { row: u16, col: u16, xpixel: u16 = 0, ypixel: u16 = 0 };

extern "c" fn forkpty(master: *c_int, name: ?[*]u8, termp: ?*const anyopaque, winp: ?*const Winsize) c_int;
extern "c" fn execvpe(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn chdir(path: [*:0]const u8) c_int;
extern "c" fn _exit(code: c_int) noreturn;
extern "c" var environ: [*:null]?[*:0]u8;

pub const Size = struct { cols: u16, rows: u16, width: u16 = 0, height: u16 = 0 };

pub const Pty = struct {
    fd: c_int,
    pid: c_int,

    pub fn spawn(arena: std.mem.Allocator, argv: []const [:0]const u8, cwd: ?[:0]const u8, set: []const [:0]const u8, size: Size) !Pty {
        const args = try arena.allocSentinel(?[*:0]const u8, argv.len, null);
        for (argv, args) |a, *out| out.* = a.ptr;
        const env = try buildEnv(arena, set);
        const ws: Winsize = .{ .row = size.rows, .col = size.cols, .xpixel = size.width, .ypixel = size.height };
        var fd: c_int = -1;
        const pid = forkpty(&fd, null, null, &ws);
        if (pid < 0) return error.ForkFailed;
        if (pid == 0) {
            var empty: linux.sigset_t = @splat(0);
            _ = linux.sigprocmask(linux.SIG.SETMASK, &empty, null);
            if (cwd) |d| _ = chdir(d.ptr);
            _ = execvpe(args[0].?, args.ptr, env.ptr);
            _exit(127);
        }
        _ = linux.fcntl(fd, linux.F.SETFD, linux.FD_CLOEXEC);
        const flags = linux.fcntl(fd, linux.F.GETFL, 0);
        _ = linux.fcntl(fd, linux.F.SETFL, flags | @as(u32, @bitCast(linux.O{ .NONBLOCK = true })));
        return .{ .fd = fd, .pid = pid };
    }

    fn buildEnv(arena: std.mem.Allocator, set: []const [:0]const u8) ![:null]?[*:0]const u8 {
        var list: std.ArrayList(?[*:0]const u8) = .empty;
        var i: usize = 0;
        outer: while (environ[i]) |e| : (i += 1) {
            const text = std.mem.span(e);
            const eq = std.mem.findScalar(u8, text, '=') orelse continue;
            for (set) |s| if (std.mem.startsWith(u8, s, text[0 .. eq + 1])) continue :outer;
            try list.append(arena, e);
        }
        for (set) |s| try list.append(arena, s.ptr);
        return list.toOwnedSliceSentinel(arena, null);
    }

    pub fn resize(self: Pty, size: Size) void {
        const ws: Winsize = .{ .row = size.rows, .col = size.cols, .xpixel = size.width, .ypixel = size.height };
        _ = linux.ioctl(self.fd, linux.T.IOCSWINSZ, @intFromPtr(&ws));
    }

    pub fn hangup(self: Pty) void {
        self.terminate();
        self.close();
    }

    fn front(self: Pty) ?c_int {
        var got: c_int = 0;
        const ok = linux.errno(linux.ioctl(self.fd, linux.T.IOCGPGRP, @intFromPtr(&got))) == .SUCCESS;
        return if (ok and got > 1) got else null;
    }

    fn job(self: Pty) ?c_int {
        const got = self.front() orelse return null;
        return if (got == self.pid) null else got;
    }

    pub fn running(self: Pty, buf: *Name, of_shell: bool) ?[]const u8 {
        const got = self.front() orelse return null;
        const text = nameOf(got, buf);
        if (got != self.pid) return text;
        if (of_shell) return null;
        for ([_][]const u8{ "sh", "bash", "zsh", "fish", "dash" }) |x| if (std.mem.eql(u8, text, x)) return null;
        return text;
    }

    pub fn terminate(self: Pty) void {
        if (self.job()) |x| _ = std.c.kill(-x, .HUP);
        _ = std.c.kill(self.pid, .HUP);
    }

    pub fn close(self: Pty) void {
        _ = linux.close(self.fd);
    }
};

pub const Name = [32]u8;

fn nameOf(pid: c_int, buf: *Name) []const u8 {
    var path: [32]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/comm", .{pid}, 0) catch return "";
    const fd = linux.open(z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd) != .SUCCESS) return "";
    defer _ = linux.close(@intCast(fd));
    const n = linux.read(@intCast(fd), buf, buf.len);
    return if (linux.errno(n) == .SUCCESS) std.mem.trimEnd(u8, buf[0..n], "\n") else "";
}

fn milliseconds() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(ts.nsec, 1_000_000);
}

pub const Work = struct {
    since: i64,
    took: i64 = 0,
    name: Name = undefined,
    len: usize = 0,

    pub fn text(self: *const Work) []const u8 {
        return self.name[0..self.len];
    }
};

pub const Line = struct {
    pty: Pty,
    gpa: std.mem.Allocator,
    mutex: std.c.pthread_mutex_t = .{},
    waiting: std.ArrayList(u8) = .empty,
    bell: i32 = -1,
    child: i32 = -1,
    look_at: ?i64 = null,
    typed: i64 = 0,
    work: ?Work = null,
    done: ?Work = null,

    const look_ms = 1000;
    const last_words_ms = 300;

    pub fn init(gpa: std.mem.Allocator, p: Pty) Line {
        const bell = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        const child = linux.pidfd_open(p.pid, 0);
        return .{
            .pty = p,
            .gpa = gpa,
            .bell = if (linux.errno(bell) == .SUCCESS) @intCast(bell) else -1,
            .child = if (linux.errno(child) == .SUCCESS) @intCast(child) else -1,
        };
    }

    pub fn deinit(self: *Line) void {
        self.waiting.deinit(self.gpa);
        if (self.bell >= 0) _ = linux.close(self.bell);
        if (self.child >= 0) _ = linux.close(self.child);
        self.pty.close();
    }

    pub fn write(self: *Line, bytes: []const u8) void {
        if (bytes.len == 0) return;
        _ = std.c.pthread_mutex_lock(&self.mutex);
        self.waiting.appendSlice(self.gpa, bytes) catch {};
        _ = std.c.pthread_mutex_unlock(&self.mutex);
        const one: u64 = 1;
        _ = linux.write(self.bell, @ptrCast(&one), 8);
    }

    pub fn takeDone(self: *Line) ?Work {
        _ = std.c.pthread_mutex_lock(&self.mutex);
        defer _ = std.c.pthread_mutex_unlock(&self.mutex);
        defer self.done = null;
        return self.done;
    }

    fn lookStart(self: *Line) void {
        const at = self.look_at orelse return;
        if (milliseconds() < at) return;
        self.look_at = null;
        const pid = self.pty.job() orelse return;
        self.work = .{ .since = self.typed };
        const w = &self.work.?;
        w.len = nameOf(pid, &w.name).len;
    }

    fn lookEnd(self: *Line) void {
        if (self.work == null or self.pty.job() != null) return;
        self.work.?.took = milliseconds() - self.work.?.since;
        _ = std.c.pthread_mutex_lock(&self.mutex);
        self.done = self.work;
        _ = std.c.pthread_mutex_unlock(&self.mutex);
        self.work = null;
    }

    fn send(self: *Line) bool {
        _ = std.c.pthread_mutex_lock(&self.mutex);
        defer _ = std.c.pthread_mutex_unlock(&self.mutex);
        var done: usize = 0;
        while (done < self.waiting.items.len) {
            const rc = linux.write(self.pty.fd, self.waiting.items[done..].ptr, self.waiting.items.len - done);
            switch (linux.errno(rc)) {
                .SUCCESS => done += rc,
                .INTR => {},
                .AGAIN => break,
                else => done = self.waiting.items.len,
            }
        }
        self.waiting.replaceRangeAssumeCapacity(0, done, &.{});
        return self.waiting.items.len > 0;
    }

    pub fn run(self: *Line, buf: []u8, context: anytype, comptime take: fn (@TypeOf(context), []const u8) void) void {
        var gone = false;
        while (true) {
            const more = self.send();
            var fds = [_]linux.pollfd{
                .{ .fd = self.pty.fd, .events = linux.POLL.IN | @as(i16, if (more) linux.POLL.OUT else 0), .revents = 0 },
                .{ .fd = self.bell, .events = linux.POLL.IN, .revents = 0 },
                .{ .fd = if (gone) -1 else self.child, .events = linux.POLL.IN, .revents = 0 },
            };
            const rest: i32 = if (gone) last_words_ms else if (self.look_at) |at| @intCast(std.math.clamp(at - milliseconds(), 0, look_ms)) else -1;
            const rc = linux.poll(&fds, fds.len, rest);
            if (linux.errno(rc) == .INTR) continue;
            if (rc == 0 and gone) break;
            self.lookStart();
            if (fds[1].revents != 0) {
                var n: u64 = 0;
                _ = linux.read(self.bell, @ptrCast(&n), 8);
                self.typed = milliseconds();
                if (self.work == null) self.look_at = self.typed + look_ms;
            }
            if (fds[2].revents != 0) gone = true;
            if (fds[0].revents & ~@as(i16, linux.POLL.OUT) == 0) continue;
            const got = linux.read(self.pty.fd, buf.ptr, buf.len);
            switch (linux.errno(got)) {
                .SUCCESS => {
                    if (got == 0) break;
                    self.lookEnd();
                    take(context, buf[0..got]);
                },
                .INTR, .AGAIN => {},
                else => break,
            }
        }
        _ = std.c.waitpid(self.pty.pid, null, 0);
    }
};

const Heard = struct {
    text: [512]u8 = undefined,
    n: usize = 0,
    line: ?*Line = null,

    fn take(self: *Heard, got: []const u8) void {
        @memcpy(self.text[self.n..][0..got.len], got);
        self.n += got.len;
        if (self.line) |l| if (std.mem.find(u8, self.text[0..self.n], "go\r\n") != null) {
            self.line = null;
            l.write("あ\n");
        };
    }
};

fn listen(argv: []const [:0]const u8, cwd: ?[:0]const u8, env: []const [:0]const u8, size: Size, answer: bool) !Heard {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var line: Line = .init(std.testing.allocator, try .spawn(arena_state.allocator(), argv, cwd, env, size));
    defer line.deinit();
    var heard: Heard = .{ .line = if (answer) &line else null };
    var buf: [256]u8 = undefined;
    line.run(&buf, &heard, Heard.take);
    return heard;
}

test "起動して出力を読む" {
    const got = try listen(&.{ "sh", "-c", "stty size; pwd; echo $TERM" }, "/tmp", &.{"TERM=xterm-256color"}, .{ .cols = 91, .rows = 17 }, false);
    try std.testing.expectEqualStrings("17 91\r\n/tmp\r\nxterm-256color\r\n", got.text[0..got.n]);
}

test "送った文字が届く" {
    const got = try listen(&.{ "sh", "-c", "stty -echo; echo go; read x; echo got:$x" }, null, &.{}, .{ .cols = 80, .rows = 24 }, true);
    try std.testing.expect(std.mem.endsWith(u8, got.text[0..got.n], "got:あ\r\n"));
}

test "裏の処理が残っていても、シェルが終われば終わる" {
    const from = milliseconds();
    const got = try listen(&.{ "sh", "-c", "sleep 5 & echo bye" }, null, &.{}, .{ .cols = 80, .rows = 24 }, false);
    try std.testing.expectEqualStrings("bye\r\n", got.text[0..got.n]);
    try std.testing.expect(milliseconds() - from < 3000);
}

test "読まない相手に長い文を送っても待たない" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var line: Line = .init(std.testing.allocator, try .spawn(arena_state.allocator(), &.{ "sleep", "1" }, null, &.{}, .{ .cols = 80, .rows = 24 }));
    defer line.deinit();
    const from = milliseconds();
    for (0..400) |_| line.write("0123456789012345678901234567890\n");
    try std.testing.expect(milliseconds() - from < 500);
    var heard: struct {
        fn take(_: *@This(), _: []const u8) void {}
    } = .{};
    var buf: [256]u8 = undefined;
    line.run(&buf, &heard, @TypeOf(heard).take);
}
