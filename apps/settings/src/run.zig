const std = @import("std");
const dvui = @import("dvui");
const linux = std.os.linux;

pub var gpa: std.mem.Allocator = undefined;
pub var io: std.Io = undefined;
pub var window: ?*dvui.Window = null;

var mutex: std.c.pthread_mutex_t = .{};
var kicked: std.atomic.Value(u32) = .init(0);
var away: std.atomic.Value(bool) = .init(false);
var busy: std.atomic.Value(u32) = .init(0);
var current: std.atomic.Value(usize) = .init(0);
var message_buf: [400]u8 = undefined;
var message_len: usize = 0;

fn lock() void {
    _ = std.c.pthread_mutex_lock(&mutex);
}

fn unlock() void {
    _ = std.c.pthread_mutex_unlock(&mutex);
}

pub fn nowNs() i128 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}

pub fn nap(ms: u64) void {
    var ts: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&ts, null);
}

pub const Source = struct {
    argv: []const []const u8,
    text: []const u8 = "",
    ok: bool = false,
    ran: bool = false,
    generation: u64 = 0,
};

pub const Feed = struct {
    sources: []Source,
    every_ms: u64 = 2000,

    pub fn take(self: *Feed, arena: std.mem.Allocator, i: usize, seen: *u64) ?[]const u8 {
        lock();
        defer unlock();
        const s = &self.sources[i];
        if (s.generation == seen.*) return null;
        seen.* = s.generation;
        return arena.dupe(u8, s.text) catch null;
    }

    pub fn state(self: *Feed, i: usize) enum { waiting, ok, failed } {
        lock();
        defer unlock();
        const s = &self.sources[i];
        if (!s.ran) return .waiting;
        return if (s.ok) .ok else .failed;
    }
};

var feeds: []const ?*Feed = &.{};

pub fn start(all: []const ?*Feed) void {
    feeds = all;
    const t = std.Thread.spawn(.{}, loop, .{}) catch return;
    t.detach();
}

pub fn show(page: usize) void {
    current.store(page, .release);
    kick();
}

pub fn kick() void {
    _ = kicked.fetchAdd(1, .release);
    io.futexWake(u32, &kicked.raw, 1);
}

pub fn focus(on: bool) void {
    if (away.swap(!on, .acq_rel) and on) kick();
}

pub fn working() bool {
    return busy.load(.acquire) > 0;
}

fn wake() void {
    if (window) |w| dvui.refresh(w, @src(), null);
}

fn loop() void {
    while (true) {
        const seen = kicked.load(.acquire);
        const page = current.load(.acquire);
        var wait: ?u64 = null;
        if (feeds[page]) |f| {
            wait = f.every_ms;
            for (f.sources) |*s| {
                const got = capture(s.argv);
                lock();
                const same = s.ran and s.ok == got.ok and std.mem.eql(u8, s.text, got.text);
                if (!same) {
                    gpa.free(s.text);
                    s.text = got.text;
                    s.ok = got.ok;
                    s.ran = true;
                    s.generation += 1;
                }
                unlock();
                if (same) gpa.free(got.text) else wake();
                if (current.load(.acquire) != page) break;
            }
        }
        const ms = (wait orelse {
            io.futexWaitUncancelable(u32, &kicked.raw, seen);
            continue;
        }) * @as(u64, if (away.load(.acquire)) 8 else 1);
        io.futexWaitTimeout(u32, &kicked.raw, seen, .{ .duration = .{ .raw = .fromMilliseconds(@intCast(ms)), .clock = .awake } }) catch {};
    }
}

pub const Got = struct { ok: bool, text: []const u8 };

pub fn capture(argv: []const []const u8) Got {
    const r = std.process.run(gpa, io, .{ .argv = argv, .stdout_limit = .limited(8 << 20), .timeout = .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } } }) catch return .{ .ok = false, .text = "" };
    gpa.free(r.stderr);
    return .{ .ok = r.term == .exited and r.term.exited == 0, .text = r.stdout };
}

pub const Made = struct { list: []const []const u8, remove: []const []const u8 };
pub const Once = struct { text: []const u8, otherwise: []const u8 };
const Step = struct { argv: []const []const u8, input: ?[]const u8 = null, may_fail: bool = false, once: ?Once = null, otherwise: ?[]const u8 = null, made: ?Made = null, tries: u8 = 1 };

const Job = struct {
    arena: std.heap.ArenaAllocator,
    steps: []Step,
    then: ?*const fn (bool) void,
};

pub fn launch(argv: []const []const u8) void {
    const child = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch |err| return say(@errorName(err));
    (std.Thread.spawn(.{}, reap, .{child}) catch return).detach();
}

pub fn reap(child: std.process.Child) void {
    var c = child;
    _ = c.wait(io) catch {};
}

pub fn act(argv: []const []const u8) void {
    steps(&.{.{ .argv = argv }}, null);
}

pub fn steps(todo: []const Step, then: ?*const fn (bool) void) void {
    const job = gpa.create(Job) catch return;
    job.* = .{ .arena = .init(gpa), .steps = &.{}, .then = then };
    fill(job, todo) catch {
        job.arena.deinit();
        gpa.destroy(job);
        return;
    };
    _ = busy.fetchAdd(1, .acq_rel);
    const t = std.Thread.spawn(.{}, work, .{job}) catch {
        _ = busy.fetchSub(1, .acq_rel);
        job.arena.deinit();
        gpa.destroy(job);
        return;
    };
    t.detach();
}

fn fill(job: *Job, todo: []const Step) !void {
    const a = job.arena.allocator();
    job.steps = try a.alloc(Step, todo.len);
    for (todo, job.steps) |from, *to| {
        to.* = .{ .argv = try copy(a, from.argv), .input = if (from.input) |t| try a.dupe(u8, t) else null, .may_fail = from.may_fail, .once = from.once, .otherwise = from.otherwise, .made = from.made, .tries = from.tries };
    }
}

fn copy(a: std.mem.Allocator, argv: []const []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, argv.len);
    for (argv, out) |x, *y| y.* = try a.dupe(u8, x);
    return out;
}

fn work(job: *Job) void {
    var ok = true;
    for (job.steps) |s| {
        const had: ?Got = if (s.made) |m| capture(m.list) else null;
        const done = for (1..@as(usize, s.tries) + 1) |n| {
            var step = s;
            step.may_fail = s.may_fail or n < s.tries;
            if (runStep(job.arena.allocator(), step)) break true;
            if (n < s.tries) nap(300);
        } else false;
        if (s.input) |t| std.crypto.secureZero(u8, @constCast(t));
        if (had) |h| {
            if (!done and h.ok) removeNew(job.arena.allocator(), s.made.?, h.text);
            gpa.free(h.text);
        }
        if (!done and !s.may_fail) {
            ok = false;
            break;
        }
    }
    if (job.then) |f| f(ok);
    job.arena.deinit();
    gpa.destroy(job);
    _ = busy.fetchSub(1, .acq_rel);
    kick();
    wake();
}

fn removeNew(a: std.mem.Allocator, m: Made, had: []const u8) void {
    const now = capture(m.list);
    defer gpa.free(now.text);
    if (!now.ok) return;
    var lines = std.mem.tokenizeScalar(u8, now.text, '\n');
    while (lines.next()) |line| {
        if (hasLine(had, line)) continue;
        const argv = std.mem.concat(a, []const u8, &.{ m.remove, &.{line} }) catch return;
        gpa.free(capture(argv).text);
    }
}

fn hasLine(text: []const u8, line: []const u8) bool {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |l| if (std.mem.eql(u8, l, line)) return true;
    return false;
}

fn runStep(a: std.mem.Allocator, s: Step) bool {
    var child = std.process.spawn(io, .{
        .argv = s.argv,
        .stdin = if (s.input != null) .pipe else .ignore,
        .stdout = if (s.once != null) .pipe else .ignore,
        .stderr = .pipe,
    }) catch |err| {
        say(@errorName(err));
        return false;
    };
    if (s.input) |t| {
        const fd = child.stdin.?.handle;
        var rest = t;
        while (rest.len > 0) {
            const rc = linux.write(fd, rest.ptr, rest.len);
            if (linux.errno(rc) != .SUCCESS) break;
            rest = rest[rc..];
        }
        child.stdin.?.close(io);
        child.stdin = null;
    }
    const from = if (s.once != null) child.stdout.?.handle else child.stderr.?.handle;
    var out: std.ArrayList(u8) = .empty;
    var buf: [1024]u8 = undefined;
    while (true) {
        const rc = linux.read(from, &buf, buf.len);
        switch (linux.errno(rc)) {
            .SUCCESS => if (rc == 0) break,
            .INTR => continue,
            else => break,
        }
        if (out.items.len < 4096) out.appendSlice(a, buf[0..rc]) catch break;
        if (s.once) |o| if (std.mem.count(u8, out.items, o.text) > 1) {
            child.kill(io);
            say(o.otherwise);
            return false;
        };
    }
    if (s.once != null) {
        out.clearRetainingCapacity();
        out.appendSlice(a, "つながりませんでした。\n") catch {};
        const start_n = out.items.len;
        while (out.items.len < 4096) {
            const rc = linux.read(child.stderr.?.handle, &buf, buf.len);
            if (linux.errno(rc) == .INTR) continue;
            if (linux.errno(rc) != .SUCCESS or rc == 0) break;
            out.appendSlice(a, buf[0..rc]) catch break;
        }
        if (std.mem.startsWith(u8, out.items[start_n..], "Error: ")) out.replaceRangeAssumeCapacity(start_n, "Error: ".len, "");
    }
    const term = child.wait(io) catch return false;
    if (term == .exited and term.exited == 0) return true;
    if (!s.may_fail) {
        const text = s.otherwise orelse std.mem.trim(u8, out.items, " \r\n\t");
        if (text.len > 0) say(text);
    }
    return false;
}

pub fn say(text: []const u8) void {
    lock();
    defer unlock();
    var n = @min(text.len, message_buf.len);
    while (n > 0 and n < text.len and text[n] & 0xC0 == 0x80) n -= 1;
    @memcpy(message_buf[0..n], text[0..n]);
    message_len = n;
}

pub fn message(out: []u8) []const u8 {
    lock();
    defer unlock();
    const n = @min(out.len, message_len);
    @memcpy(out[0..n], message_buf[0..n]);
    return out[0..n];
}

pub fn get(v: std.json.Value, key: []const u8) std.json.Value {
    return if (v == .object) v.object.get(key) orelse .null else .null;
}

pub fn str(v: std.json.Value) []const u8 {
    return if (v == .string) v.string else "";
}

pub fn int(v: std.json.Value) i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(@round(f)),
        .string => |t| std.fmt.parseInt(i64, t, 10) catch 0,
        else => 0,
    };
}

pub fn num(v: std.json.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => 0,
    };
}

pub fn yes(v: std.json.Value) bool {
    return v == .bool and v.bool;
}

pub fn list(v: std.json.Value) []const std.json.Value {
    return if (v == .array) v.array.items else &.{};
}

test "only what the failed step made is removed" {
    const t = std.testing;
    gpa = t.allocator;
    io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(file);
    const list_file = try std.fs.path.join(t.allocator, &.{ file, "list" });
    defer t.allocator.free(list_file);
    const gone_file = try std.fs.path.join(t.allocator, &.{ file, "gone" });
    defer t.allocator.free(gone_file);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "list", .data = "old-vpn\nold-wifi\nnew-wifi\n" });
    var ar: std.heap.ArenaAllocator = .init(t.allocator);
    defer ar.deinit();
    removeNew(ar.allocator(), .{ .list = &.{ "cat", list_file }, .remove = &.{ "sh", "-c", "echo \"$1\" >>\"$0\"", gone_file } }, "old-wifi\nold-vpn\n");
    const gone = try tmp.dir.readFileAlloc(t.io, "gone", t.allocator, .limited(1000));
    defer t.allocator.free(gone);
    try t.expectEqualStrings("new-wifi\n", gone);
}
