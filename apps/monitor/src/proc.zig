const std = @import("std");
const linux = std.os.linux;

pub const Stat = struct { ppid: i32, state: u8, ticks: u64, start: u64, comm: []const u8 };

pub fn parseStat(text: []const u8) ?Stat {
    const a = std.mem.indexOfScalar(u8, text, '(') orelse return null;
    const b = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    if (b <= a or b + 2 >= text.len) return null;
    var it = std.mem.tokenizeScalar(u8, text[b + 2 ..], ' ');
    var out: Stat = .{ .ppid = 0, .state = '?', .ticks = 0, .start = 0, .comm = text[a + 1 .. b] };
    var i: usize = 3;
    while (it.next()) |f| : (i += 1) switch (i) {
        3 => out.state = f[0],
        4 => out.ppid = std.fmt.parseInt(i32, f, 10) catch return null,
        14, 15 => out.ticks += std.fmt.parseInt(u64, f, 10) catch return null,
        22 => {
            out.start = std.fmt.parseInt(u64, std.mem.trim(u8, f, "\n"), 10) catch return null;
            return out;
        },
        else => {},
    };
    return null;
}

pub fn flatpakId(cgroup: []const u8) ?[]const u8 {
    const key = "app-flatpak-";
    const i = std.mem.indexOf(u8, cgroup, key) orelse return null;
    const rest = cgroup[i + key.len ..];
    const end = std.mem.indexOf(u8, rest, ".scope") orelse return null;
    const dash = std.mem.lastIndexOfScalar(u8, rest[0..end], '-') orelse return null;
    return rest[0..dash];
}

pub fn read(path: []const u8, buf: []u8) ?[]u8 {
    var z: [256:0]u8 = undefined;
    if (path.len >= z.len) return null;
    @memcpy(z[0..path.len], path);
    z[path.len] = 0;
    const rc = linux.open(&z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const got = linux.read(fd, buf[n..].ptr, buf.len - n);
        switch (linux.errno(got)) {
            .SUCCESS => if (got == 0) break,
            .INTR => continue,
            else => return null,
        }
        n += got;
    }
    return buf[0..n];
}

pub fn numberAfter(text: []const u8, key: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        if (!std.mem.startsWith(u8, l, key)) continue;
        var it = std.mem.tokenizeAny(u8, l[key.len..], " \t");
        return std.fmt.parseInt(u64, it.next() orelse return null, 10) catch null;
    }
    return null;
}

pub const Cpu = struct { busy: u64 = 0, all: u64 = 0 };

pub fn cpus(text: []const u8, out: []Cpu) usize {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |l| {
        if (!std.mem.startsWith(u8, l, "cpu") or n == out.len) break;
        var it = std.mem.tokenizeScalar(u8, l, ' ');
        _ = it.next();
        var c: Cpu = .{};
        for (0..8) |i| {
            const v = std.fmt.parseInt(u64, it.next() orelse break, 10) catch break;
            c.all += v;
            if (i != 3 and i != 4) c.busy += v;
        }
        out[n] = c;
        n += 1;
    }
    return n;
}

pub fn network(text: []const u8) [2]u64 {
    var sum = [2]u64{ 0, 0 };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        const colon = std.mem.indexOfScalar(u8, l, ':') orelse continue;
        const name = std.mem.trim(u8, l[0..colon], " ");
        const skip = for ([_][]const u8{ "lo", "tailscale", "veth", "docker", "podman", "br-", "virbr", "tun", "wg" }) |p| {
            if (std.mem.startsWith(u8, name, p)) break true;
        } else false;
        if (skip) continue;
        var it = std.mem.tokenizeScalar(u8, l[colon + 1 ..], ' ');
        var i: usize = 0;
        while (it.next()) |f| : (i += 1) {
            if (i == 0 or i == 8) sum[i / 8] += std.fmt.parseInt(u64, f, 10) catch 0;
        }
    }
    return sum;
}

pub fn wholeDisk(name: []const u8) bool {
    for ([_][]const u8{ "loop", "ram", "zram", "dm-", "md", "sr", "fd" }) |p| if (std.mem.startsWith(u8, name, p)) return false;
    if (std.mem.startsWith(u8, name, "nvme") or std.mem.startsWith(u8, name, "mmcblk")) return std.mem.indexOfScalarPos(u8, name, 4, 'p') == null;
    return !std.ascii.isDigit(name[name.len - 1]);
}

pub fn disks(text: []const u8) [2]u64 {
    var sum = [2]u64{ 0, 0 };
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        var it = std.mem.tokenizeScalar(u8, l, ' ');
        _ = it.next();
        _ = it.next();
        const name = it.next() orelse continue;
        if (!wholeDisk(name)) continue;
        var i: usize = 0;
        while (it.next()) |f| : (i += 1) {
            if (i == 2) sum[0] += (std.fmt.parseInt(u64, f, 10) catch 0) * 512;
            if (i == 6) sum[1] += (std.fmt.parseInt(u64, f, 10) catch 0) * 512;
        }
    }
    return sum;
}

test "stat with odd names" {
    const s = parseStat("48174 (a) b (c)) R 4813 48136 48136 0 -1 4194304 91 0 0 0 7 5 0 0 20 0 1 0 1374743 236453888 494\n").?;
    try std.testing.expectEqualStrings("a) b (c)", s.comm);
    try std.testing.expectEqual(@as(i32, 4813), s.ppid);
    try std.testing.expectEqual(@as(u64, 12), s.ticks);
    try std.testing.expectEqual(@as(u64, 1374743), s.start);
}

test "flatpak ids" {
    try std.testing.expectEqualStrings("one.ablaze.floorp", flatpakId("0::/user.slice/app.slice/app-flatpak-one.ablaze.floorp-3821.scope\n").?);
    try std.testing.expect(flatpakId("0::/user.slice/session-3.scope") == null);
}

test "disks and network" {
    try std.testing.expect(wholeDisk("nvme0n1"));
    try std.testing.expect(!wholeDisk("nvme0n1p3"));
    try std.testing.expect(wholeDisk("vda"));
    try std.testing.expect(!wholeDisk("sda1"));
    const n = network("  lo: 5 0 0 0 0 0 0 0 5 0\n  ens2: 100 1 0 0 0 0 0 0 40 2 0\n");
    try std.testing.expectEqual([2]u64{ 100, 40 }, n);
    const d = disks(" 253 0 vda 10 0 4 1 2 0 6 1 0 0 0\n 253 1 vda1 10 0 4 1 2 0 6 1 0 0 0\n");
    try std.testing.expectEqual([2]u64{ 2048, 3072 }, d);
}
