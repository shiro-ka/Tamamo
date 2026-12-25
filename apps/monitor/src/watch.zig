const std = @import("std");
const dvui = @import("dvui");
const proc = @import("proc.zig");
const gpu = @import("gpu.zig");
const linux = std.os.linux;

pub const history = 120;
pub const max_cores = 256;

pub const Item = struct {
    pid: i32,
    ppid: i32,
    uid: u32,
    state: u8,
    start: u64,
    cpu: f32,
    mem: u64,
    name: []const u8,
    command: []const u8,
    app: []const u8,
};

pub const Now = struct {
    cpu: f32 = 0,
    cores: [max_cores]f32 = @splat(0),
    core_n: usize = 0,
    mem_total: u64 = 0,
    mem_used: u64 = 0,
    swap_total: u64 = 0,
    swap_used: u64 = 0,
    net: [2]f64 = .{ 0, 0 },
    disk: [2]f64 = .{ 0, 0 },
    gpu: ?gpu.Reading = null,
    uptime: u64 = 0,
};

pub const Lines = struct {
    cpu: [history]f32 = @splat(0),
    mem: [history]f32 = @splat(0),
    net: [2][history]f32 = @splat(@splat(0)),
    disk: [2][history]f32 = @splat(@splat(0)),
    gpu: [history]f32 = @splat(0),
};

const Old = struct { start: u64, ticks: u64, pss: u64 = 0, pss_age: u32 = 0, app: []const u8, command: []const u8 };

pub const Watch = struct {
    gpa: std.mem.Allocator,
    win: *dvui.Window,
    mutex: std.c.pthread_mutex_t = .{},
    arenas: [2]std.heap.ArenaAllocator = undefined,
    side: usize = 0,
    items: []Item = &.{},
    now: Now = .{},
    lines: Lines = .{},
    version: u64 = 0,
    away: std.atomic.Value(u32) = .init(0),

    old: std.AutoHashMapUnmanaged(i32, Old) = .empty,
    old_cpus: [max_cores + 1]proc.Cpu = @splat(.{}),
    old_net: [2]u64 = .{ 0, 0 },
    old_disk: [2]u64 = .{ 0, 0 },
    old_ns: i128 = 0,

    pub fn start(self: *Watch) !void {
        for (&self.arenas) |*a| a.* = .init(self.gpa);
        gpu.open();
        const t = try std.Thread.spawn(.{}, loop, .{self});
        t.detach();
    }

    pub fn look(self: *Watch, on: bool) void {
        const next: u32 = @intFromBool(!on);
        if (self.away.swap(next, .acq_rel) != next) dvui.io.futexWake(u32, &self.away.raw, 1);
    }

    pub fn lock(self: *Watch) void {
        _ = std.c.pthread_mutex_lock(&self.mutex);
    }

    pub fn unlock(self: *Watch) void {
        _ = std.c.pthread_mutex_unlock(&self.mutex);
    }

    fn loop(self: *Watch) void {
        while (true) {
            self.take() catch |err| std.log.err("read: {}", .{err});
            dvui.refresh(self.win, @src(), null);
            const away = self.away.load(.acquire);
            const ms: i64 = if (self.version < 2) 400 else if (away == 0) 1500 else 6000;
            dvui.io.futexWaitTimeout(u32, &self.away.raw, away, .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } }) catch {};
        }
    }

    fn take(self: *Watch) !void {
        const arena = &self.arenas[1 - self.side];
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var buf: [1 << 16]u8 = undefined;
        var now: Now = .{};
        const t = nowNs();
        const secs = @as(f64, @floatFromInt(t - self.old_ns)) / 1e9;
        const first = self.old_ns == 0;
        self.old_ns = t;

        var list: [max_cores + 1]proc.Cpu = undefined;
        const n = proc.cpus(proc.read("/proc/stat", &buf) orelse "", &list);
        for (list[0..n], 0..) |c, i| {
            const all = c.all -| self.old_cpus[i].all;
            const busy = c.busy -| self.old_cpus[i].busy;
            const part: f32 = if (all == 0 or first) 0 else @as(f32, @floatFromInt(busy)) / @as(f32, @floatFromInt(all));
            if (i == 0) now.cpu = part else now.cores[i - 1] = part;
            self.old_cpus[i] = c;
        }
        now.core_n = @max(1, n -| 1);
        if (proc.read("/proc/meminfo", &buf)) |m| {
            now.mem_total = (proc.numberAfter(m, "MemTotal:") orelse 0) * 1024;
            now.mem_used = now.mem_total -| (proc.numberAfter(m, "MemAvailable:") orelse 0) * 1024;
            now.swap_total = (proc.numberAfter(m, "SwapTotal:") orelse 0) * 1024;
            now.swap_used = now.swap_total -| (proc.numberAfter(m, "SwapFree:") orelse 0) * 1024;
        }
        const net = proc.network(proc.read("/proc/net/dev", &buf) orelse "");
        const disk = proc.disks(proc.read("/proc/diskstats", &buf) orelse "");
        if (!first and secs > 0) for (0..2) |i| {
            now.net[i] = @as(f64, @floatFromInt(net[i] -| self.old_net[i])) / secs;
            now.disk[i] = @as(f64, @floatFromInt(disk[i] -| self.old_disk[i])) / secs;
        };
        self.old_net = net;
        self.old_disk = disk;
        now.gpu = gpu.read(@intCast(@divTrunc(t, std.time.ns_per_s)));
        if (proc.read("/proc/uptime", &buf)) |u| now.uptime = std.fmt.parseInt(u64, std.mem.sliceTo(u, '.'), 10) catch 0;

        const items = try self.processes(a, secs, first);
        self.lock();
        defer self.unlock();
        self.side = 1 - self.side;
        self.items = items;
        self.now = now;
        self.version += 1;
        if (first) return;
        push(&self.lines.cpu, now.cpu);
        push(&self.lines.mem, if (now.mem_total == 0) 0 else @floatCast(@as(f64, @floatFromInt(now.mem_used)) / @as(f64, @floatFromInt(now.mem_total))));
        for (0..2) |i| {
            push(&self.lines.net[i], @floatCast(now.net[i]));
            push(&self.lines.disk[i], @floatCast(now.disk[i]));
        }
        push(&self.lines.gpu, if (now.gpu) |g| g.busy else 0);
    }

    fn processes(self: *Watch, a: std.mem.Allocator, secs: f64, first: bool) ![]Item {
        var out: std.ArrayList(Item) = .empty;
        const rc = linux.open("/proc", .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true }, 0);
        if (linux.errno(rc) != .SUCCESS) return error.NoProc;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        var seen: std.AutoHashMapUnmanaged(i32, Old) = .empty;
        errdefer seen.deinit(self.gpa);
        var dir_buf: [1 << 15]u8 align(@alignOf(linux.dirent64)) = undefined;
        while (true) {
            const got = linux.getdents64(fd, &dir_buf, dir_buf.len);
            if (linux.errno(got) != .SUCCESS or got == 0) break;
            var at: usize = 0;
            while (at < got) {
                const e: *align(1) linux.dirent64 = @ptrCast(&dir_buf[at]);
                at += e.reclen;
                const name = std.mem.span(@as([*:0]const u8, @ptrCast(&e.name)));
                const pid = std.fmt.parseInt(i32, name, 10) catch continue;
                try self.one(a, pid, secs, first, &seen, &out);
            }
        }
        var it = self.old.iterator();
        while (it.next()) |e| self.freeOld(e.value_ptr.*);
        self.old.deinit(self.gpa);
        self.old = seen;
        return out.items;
    }

    fn freeOld(self: *Watch, o: Old) void {
        self.gpa.free(o.app);
        self.gpa.free(o.command);
    }

    fn one(self: *Watch, a: std.mem.Allocator, pid: i32, secs: f64, first: bool, seen: *std.AutoHashMapUnmanaged(i32, Old), out: *std.ArrayList(Item)) !void {
        var path: [64]u8 = undefined;
        var buf: [4096]u8 = undefined;
        const stat = proc.parseStat(proc.read(try std.fmt.bufPrint(&path, "/proc/{d}/stat", .{pid}), &buf) orelse return) orelse return;
        const comm = try a.dupe(u8, stat.comm);
        var stx: linux.Statx = undefined;
        const dir = try std.fmt.bufPrintSentinel(&path, "/proc/{d}", .{pid}, 0);
        if (linux.errno(linux.statx(linux.AT.FDCWD, dir, 0, .{ .UID = true }, &stx)) != .SUCCESS) return;

        var o: Old = .{ .start = stat.start, .ticks = stat.ticks, .app = &.{}, .command = &.{} };
        var used: u64 = 0;
        if (self.old.get(pid)) |was| if (was.start == stat.start) {
            used = stat.ticks -| was.ticks;
            o = was;
            o.ticks = stat.ticks;
            _ = self.old.remove(pid);
        };
        errdefer self.freeOld(o);
        if (o.pss_age < 3) {
            const cg = proc.read(try std.fmt.bufPrint(&path, "/proc/{d}/cgroup", .{pid}), &buf) orelse "";
            const app = try self.gpa.dupe(u8, proc.flatpakId(cg) orelse "");
            self.gpa.free(o.app);
            o.app = app;
            const cl = proc.read(try std.fmt.bufPrint(&path, "/proc/{d}/cmdline", .{pid}), &buf) orelse "";
            const text = @constCast(std.mem.trimEnd(u8, cl[0..@min(cl.len, 1024)], "\x00"));
            for (text) |*c| if (c.* < 0x20) {
                c.* = ' ';
            };
            const command = try self.gpa.dupe(u8, if (std.unicode.utf8ValidateSlice(text)) text else "");
            self.gpa.free(o.command);
            o.command = command;
        }
        if (o.command.len > 0 and (o.pss == 0 or (o.pss_age +% @as(u32, @intCast(pid))) % 4 == 0)) {
            const roll = proc.read(try std.fmt.bufPrint(&path, "/proc/{d}/smaps_rollup", .{pid}), &buf) orelse "";
            if (proc.numberAfter(roll, "Pss:")) |v| {
                o.pss = v * 1024;
            } else if (proc.read(try std.fmt.bufPrint(&path, "/proc/{d}/status", .{pid}), &buf)) |s| {
                o.pss = ((proc.numberAfter(s, "RssAnon:") orelse 0) + (proc.numberAfter(s, "RssShmem:") orelse 0)) * 1024;
            }
        }
        o.pss_age += 1;
        try out.append(a, try item(a, pid, stx.uid, stat, comm, o, used, secs, first));
        try seen.put(self.gpa, pid, o);
    }
};

fn item(a: std.mem.Allocator, pid: i32, uid: u32, stat: proc.Stat, comm: []const u8, o: Old, used: u64, secs: f64, first: bool) !Item {
    const command = try a.dupe(u8, o.command);
    var name = comm;
    const exe = std.fs.path.basename(std.mem.sliceTo(command, ' '));
    if (comm.len == 15 and std.mem.startsWith(u8, exe, comm)) name = exe;
    return .{
        .pid = pid,
        .ppid = stat.ppid,
        .uid = uid,
        .state = stat.state,
        .start = stat.start,
        .cpu = if (first or secs <= 0) 0 else @floatCast(@as(f64, @floatFromInt(used)) / 100.0 / secs),
        .mem = o.pss,
        .name = if (std.unicode.utf8ValidateSlice(name)) name else "?",
        .command = command,
        .app = try a.dupe(u8, o.app),
    };
}

fn push(line: *[history]f32, v: f32) void {
    std.mem.copyForwards(f32, line[0 .. history - 1], line[1..]);
    line[history - 1] = v;
}

pub fn nowNs() i128 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}
