const std = @import("std");
const linux = std.os.linux;

const max_clients = 16;

const Client = struct { fd: i32, buf: [256]u8 = undefined, len: usize = 0 };

pub const Server = struct {
    gpa: std.mem.Allocator,
    fd: i32,
    addr: linux.sockaddr.un,
    clients: std.ArrayList(Client) = .empty,
    fds: [max_clients + 2]linux.pollfd = undefined,
    fd_n: usize = 0,
    last: std.ArrayList(u8) = .empty,

    pub fn init(gpa: std.mem.Allocator, dir: ?[*:0]const u8, display: ?[*:0]const u8) !Server {
        var self: Server = .{ .gpa = gpa, .fd = -1, .addr = .{ .path = @splat(0) } };
        _ = try std.fmt.bufPrint(self.addr.path[0 .. self.addr.path.len - 1], "{s}/tamamo-wm-{s}.sock", .{ dir orelse return error.NoRuntimeDir, display orelse "wayland-0" });
        const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
        if (linux.errno(rc) != .SUCCESS) return error.Socket;
        self.fd = @intCast(rc);
        _ = linux.unlink(@ptrCast(&self.addr.path));
        if (linux.errno(linux.bind(self.fd, @ptrCast(&self.addr), @sizeOf(linux.sockaddr.un))) != .SUCCESS) return error.Bind;
        if (linux.errno(linux.listen(self.fd, 8)) != .SUCCESS) return error.Listen;
        return self;
    }

    pub fn deinit(self: *Server) void {
        for (self.clients.items) |c| _ = linux.close(c.fd);
        self.clients.deinit(self.gpa);
        self.last.deinit(self.gpa);
        _ = linux.close(self.fd);
        _ = linux.unlink(@ptrCast(&self.addr.path));
    }

    pub fn wait(self: *Server, display: i32, timeout: i32) bool {
        self.fds[0] = .{ .fd = display, .events = linux.POLL.IN, .revents = 0 };
        self.fds[1] = .{ .fd = self.fd, .events = linux.POLL.IN, .revents = 0 };
        for (self.clients.items, 2..) |c, i| self.fds[i] = .{ .fd = c.fd, .events = linux.POLL.IN, .revents = 0 };
        self.fd_n = self.clients.items.len + 2;
        const rc = linux.poll(&self.fds, @intCast(self.fd_n), timeout);
        if (linux.errno(rc) != .SUCCESS) {
            self.fd_n = 0;
            return false;
        }
        return self.fds[0].revents != 0;
    }

    pub fn read(self: *Server, comptime handle: fn ([]const u8) void) void {
        if (self.fd_n == 0) return;
        for (self.fds[2..self.fd_n]) |p| {
            if (p.revents == 0) continue;
            const i = for (self.clients.items, 0..) |c, k| {
                if (c.fd == p.fd) break k;
            } else continue;
            if (!self.readClient(&self.clients.items[i], handle)) self.drop(i);
        }
        if (self.fds[1].revents != 0) self.accept();
        self.fd_n = 0;
    }

    fn readClient(_: *Server, c: *Client, comptime handle: fn ([]const u8) void) bool {
        const rc = linux.read(c.fd, c.buf[c.len..].ptr, c.buf.len - c.len);
        switch (linux.errno(rc)) {
            .SUCCESS => if (rc == 0) return false,
            .AGAIN, .INTR => return true,
            else => return false,
        }
        c.len += rc;
        while (std.mem.indexOfScalar(u8, c.buf[0..c.len], '\n')) |end| {
            handle(c.buf[0..end]);
            std.mem.copyForwards(u8, &c.buf, c.buf[end + 1 .. c.len]);
            c.len -= end + 1;
        }
        return c.len < c.buf.len;
    }

    fn accept(self: *Server) void {
        const rc = linux.accept4(self.fd, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: i32 = @intCast(rc);
        if (self.clients.items.len >= max_clients) {
            _ = linux.close(fd);
            return;
        }
        _ = send(fd, self.last.items);
        self.clients.append(self.gpa, .{ .fd = fd }) catch {
            _ = linux.close(fd);
        };
    }

    fn drop(self: *Server, i: usize) void {
        _ = linux.close(self.clients.items[i].fd);
        _ = self.clients.orderedRemove(i);
    }

    pub fn publish(self: *Server, text: []const u8) void {
        if (std.mem.eql(u8, text, self.last.items)) return;
        self.last.clearRetainingCapacity();
        self.last.appendSlice(self.gpa, text) catch return;
        var i = self.clients.items.len;
        while (i > 0) {
            i -= 1;
            if (!send(self.clients.items[i].fd, text)) self.drop(i);
        }
    }

    fn send(fd: i32, text: []const u8) bool {
        if (text.len == 0) return true;
        const rc = linux.sendto(fd, text.ptr, text.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0);
        return linux.errno(rc) == .SUCCESS and rc == text.len;
    }
};
