const std = @import("std");
const files = @import("file.zig");
const linux = std.os.linux;
const Io = std.Io;

const magic = "TMDRAFT1";
const end = ".draft";
const lock_end = ".lock";
const exclusive_no_wait = 2 | 4;

pub const Head = struct { path: []const u8 = "", form: files.Form = .{}, stamp: ?files.Stamp = null };

fn put(comptime T: type, out: *std.ArrayList(u8), gpa: std.mem.Allocator, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try out.appendSlice(gpa, &b);
}

const Reader = struct {
    rest: []const u8,

    fn take(self: *Reader, n: usize) ![]const u8 {
        if (n > self.rest.len) return error.BadDraft;
        defer self.rest = self.rest[n..];
        return self.rest[0..n];
    }

    fn int(self: *Reader, comptime T: type) !T {
        return std.mem.readInt(T, (try self.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
};

fn pack(gpa: std.mem.Allocator, head: Head, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, magic);
    try put(u32, &out, gpa, @intCast(head.path.len));
    try out.appendSlice(gpa, head.path);
    try put(u8, &out, gpa, @backingInt(head.form.code));
    try put(u8, &out, gpa, @intFromBool(head.form.crlf));
    try put(u8, &out, gpa, @intFromBool(head.form.mixed));
    try put(u8, &out, gpa, @intFromBool(head.stamp != null));
    const s: files.Stamp = head.stamp orelse .{};
    try put(i64, &out, gpa, s.sec);
    try put(u32, &out, gpa, s.nsec);
    try put(u64, &out, gpa, s.size);
    try out.appendSlice(gpa, text);
    return out.toOwnedSlice(gpa);
}

fn unpack(bytes: []const u8) !struct { Head, []const u8 } {
    var r: Reader = .{ .rest = bytes };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadDraft;
    var head: Head = .{};
    head.path = try r.take(try r.int(u32));
    head.form.code = std.enums.fromInt(files.Code, try r.int(u8)) orelse return error.BadDraft;
    head.form.crlf = try r.int(u8) != 0;
    head.form.mixed = try r.int(u8) != 0;
    const known = try r.int(u8) != 0;
    const stamp: files.Stamp = .{ .sec = try r.int(i64), .nsec = try r.int(u32), .size = try r.int(u64) };
    if (known) head.stamp = stamp;
    if (!std.unicode.utf8ValidateSlice(r.rest)) return error.BadDraft;
    return .{ head, r.rest };
}

pub fn folder(gpa: std.mem.Allocator) ![]u8 {
    if (std.c.getenv("XDG_STATE_HOME")) |d| if (d[0] == '/') return std.fs.path.join(gpa, &.{ std.mem.span(d), "tamamo-edit" });
    return std.fs.path.join(gpa, &.{ std.mem.span(std.c.getenv("HOME") orelse return error.NoHome), ".local/state/tamamo-edit" });
}

fn lockFile(gpa: std.mem.Allocator, dir: []const u8, id: []const u8, create: bool) !i32 {
    const p = try std.mem.concatWithSentinel(gpa, u8, &.{ dir, "/", id, lock_end }, 0);
    defer gpa.free(p);
    const rc = linux.open(p, .{ .ACCMODE = .RDWR, .CREAT = create, .CLOEXEC = true }, 0o600);
    if (linux.errno(rc) != .SUCCESS) return error.NoLock;
    const fd: i32 = @intCast(rc);
    errdefer _ = linux.close(fd);
    if (linux.errno(linux.flock(fd, exclusive_no_wait)) != .SUCCESS) return error.InUse;
    return fd;
}

fn removeBoth(gpa: std.mem.Allocator, dir: []const u8, id: []const u8) void {
    for ([_][]const u8{ end, lock_end }) |e| {
        const p = std.mem.concatWithSentinel(gpa, u8, &.{ dir, "/", id, e }, 0) catch return;
        defer gpa.free(p);
        _ = linux.unlink(p);
    }
}

pub const Keeper = struct {
    gpa: std.mem.Allocator,
    io: Io,
    dir: []const u8,
    id: []const u8,
    lock: ?i32 = null,

    pub fn init(gpa: std.mem.Allocator, io: Io, dir: []const u8, id: []const u8) !Keeper {
        const own = try gpa.dupe(u8, dir);
        errdefer gpa.free(own);
        return .{ .gpa = gpa, .io = io, .dir = own, .id = try gpa.dupe(u8, id) };
    }

    pub fn deinit(self: *Keeper) void {
        self.drop();
        self.gpa.free(self.dir);
        self.gpa.free(self.id);
    }

    pub fn write(self: *Keeper, head: Head, text: []const u8) !void {
        const gpa = self.gpa;
        if (self.lock == null) {
            try Io.Dir.cwd().createDirPath(self.io, self.dir);
            const z = try gpa.dupeSentinel(u8, self.dir, 0);
            defer gpa.free(z);
            _ = linux.chmod(z, 0o700);
            self.lock = try lockFile(gpa, self.dir, self.id, true);
        }
        const bytes = try pack(gpa, head, text);
        defer gpa.free(bytes);
        const real = try std.mem.concatWithSentinel(gpa, u8, &.{ self.dir, "/", self.id, end }, 0);
        defer gpa.free(real);
        const tmp = try std.mem.concatWithSentinel(gpa, u8, &.{ self.dir, "/", self.id, ".new" }, 0);
        defer gpa.free(tmp);
        const rc = linux.open(tmp, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o600);
        if (linux.errno(rc) != .SUCCESS) return error.WriteFailed;
        errdefer _ = linux.unlink(tmp);
        {
            const fd: i32 = @intCast(rc);
            defer _ = linux.close(fd);
            try files.writeAll(fd, bytes);
        }
        if (linux.errno(linux.rename(tmp, real)) != .SUCCESS) return error.WriteFailed;
    }

    pub fn drop(self: *Keeper) void {
        const fd = self.lock orelse return;
        removeBoth(self.gpa, self.dir, self.id);
        _ = linux.close(fd);
        self.lock = null;
    }
};

pub const Found = struct {
    gpa: std.mem.Allocator,
    dir: []const u8,
    id: []const u8,
    bytes: []const u8,
    head: Head,
    text: []const u8,
    lock: i32,

    pub fn remove(self: *Found) void {
        removeBoth(self.gpa, self.dir, self.id);
    }

    pub fn deinit(self: *Found) void {
        _ = linux.close(self.lock);
        self.gpa.free(self.dir);
        self.gpa.free(self.id);
        self.gpa.free(self.bytes);
    }
};

pub fn find(gpa: std.mem.Allocator, io: Io, dir: []const u8, path: ?[]const u8) ?Found {
    var d = Io.Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch return null;
    defer d.close(io);
    var best: ?Found = null;
    var best_ns: i96 = 0;
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (!std.mem.endsWith(u8, e.name, end)) continue;
        const st = d.statFile(io, e.name, .{}) catch continue;
        if (best != null and st.mtime.nanoseconds <= best_ns) continue;
        var got = readOne(gpa, io, d, dir, e.name) catch continue;
        if (path) |p| if (!std.mem.eql(u8, p, got.head.path)) {
            got.deinit();
            continue;
        };
        if (best) |*b| b.deinit();
        best = got;
        best_ns = st.mtime.nanoseconds;
    }
    return best;
}

fn readOne(gpa: std.mem.Allocator, io: Io, d: Io.Dir, dir: []const u8, name: []const u8) !Found {
    const id = try gpa.dupe(u8, name[0 .. name.len - end.len]);
    errdefer gpa.free(id);
    const lock = try lockFile(gpa, dir, id, true);
    errdefer _ = linux.close(lock);
    const bytes = try d.readFileAlloc(io, name, gpa, .limited(files.limit + (1 << 20)));
    errdefer gpa.free(bytes);
    const head, const text = try unpack(bytes);
    return .{ .gpa = gpa, .dir = try gpa.dupe(u8, dir), .id = id, .bytes = bytes, .head = head, .text = text, .lock = lock };
}

test "a draft comes back only after its writer is gone" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(t.io, ".", t.allocator);
    defer t.allocator.free(base);
    const dir = try std.fs.path.join(t.allocator, &.{ base, "state" });
    defer t.allocator.free(dir);
    var k: Keeper = try .init(t.allocator, t.io, dir, "1-2");
    defer k.deinit();
    const head: Head = .{ .path = "/home/a/メモ.txt", .form = .{ .code = .sjis, .crlf = true }, .stamp = .{ .sec = 5, .nsec = 6, .size = 7 } };
    try k.write(head, "書きかけ\n");
    try k.write(head, "書きかけ2\n");
    try t.expect(find(t.allocator, t.io, dir, null) == null);
    _ = linux.close(k.lock.?);
    k.lock = null;
    try t.expect(find(t.allocator, t.io, dir, "/home/a/other") == null);
    var got = find(t.allocator, t.io, dir, "/home/a/メモ.txt").?;
    try t.expectEqualStrings("書きかけ2\n", got.text);
    try t.expectEqualDeep(head, got.head);
    try t.expect(find(t.allocator, t.io, dir, null) == null);
    got.remove();
    got.deinit();
    try t.expect(find(t.allocator, t.io, dir, null) == null);
}

test "a broken draft is skipped" {
    try std.testing.expectError(error.BadDraft, unpack("TMDRAFT1\xff\xff\xff\xff"));
    try std.testing.expectError(error.BadDraft, unpack("x"));
}
