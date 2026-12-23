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
        return .{ .fd = fd, .pid = pid };
    }

    fn buildEnv(arena: std.mem.Allocator, set: []const [:0]const u8) ![:null]?[*:0]const u8 {
        var list: std.ArrayList(?[*:0]const u8) = .empty;
        var i: usize = 0;
        outer: while (environ[i]) |e| : (i += 1) {
            const text = std.mem.span(e);
            const eq = std.mem.indexOfScalar(u8, text, '=') orelse continue;
            for (set) |s| if (std.mem.startsWith(u8, s, text[0 .. eq + 1])) continue :outer;
            try list.append(arena, e);
        }
        for (set) |s| try list.append(arena, s.ptr);
        return list.toOwnedSliceSentinel(arena, null);
    }

    pub fn write(self: Pty, bytes: []const u8) void {
        var rest = bytes;
        while (rest.len > 0) {
            const rc = linux.write(self.fd, rest.ptr, rest.len);
            switch (linux.errno(rc)) {
                .SUCCESS => rest = rest[rc..],
                .INTR => {},
                else => return,
            }
        }
    }

    pub fn read(self: Pty, buf: []u8) usize {
        while (true) {
            const rc = linux.read(self.fd, buf.ptr, buf.len);
            switch (linux.errno(rc)) {
                .SUCCESS => return rc,
                .INTR => {},
                else => return 0,
            }
        }
    }

    pub fn resize(self: Pty, size: Size) void {
        const ws: Winsize = .{ .row = size.rows, .col = size.cols, .xpixel = size.width, .ypixel = size.height };
        _ = linux.ioctl(self.fd, linux.T.IOCSWINSZ, @intFromPtr(&ws));
    }

    pub fn hangup(self: Pty) void {
        self.terminate();
        self.close();
    }

    pub fn terminate(self: Pty) void {
        _ = std.c.kill(self.pid, .HUP);
    }

    pub fn close(self: Pty) void {
        _ = linux.close(self.fd);
    }
};

test "起動して出力を読む" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const p: Pty = try .spawn(arena_state.allocator(), &.{ "sh", "-c", "stty size; pwd; echo $TERM" }, "/tmp", &.{"TERM=xterm-256color"}, .{ .cols = 91, .rows = 17 });
    var buf: [512]u8 = undefined;
    var n: usize = 0;
    while (true) {
        const got = p.read(buf[n..]);
        if (got == 0) break;
        n += got;
    }
    try std.testing.expectEqualStrings("17 91\r\n/tmp\r\nxterm-256color\r\n", buf[0..n]);
}

test "送った文字が届く" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const p: Pty = try .spawn(arena_state.allocator(), &.{ "sh", "-c", "stty -echo; echo go; read x; echo got:$x" }, null, &.{}, .{ .cols = 80, .rows = 24 });
    var buf: [512]u8 = undefined;
    var n: usize = 0;
    while (std.mem.indexOf(u8, buf[0..n], "go\r\n") == null) n += p.read(buf[n..]);
    p.write("あ\n");
    while (true) {
        const got = p.read(buf[n..]);
        if (got == 0) break;
        n += got;
    }
    try std.testing.expect(std.mem.endsWith(u8, buf[0..n], "got:あ\r\n"));
}
