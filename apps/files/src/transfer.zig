const std = @import("std");
const fileops = @import("fileops.zig");
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;
const linux = std.os.linux;
const testing = std.testing;

const seek_data = 3;
const seek_hole = 4;

extern "c" fn fstatfs(fd: c_int, out: *[32]u64) c_int;

pub const Report = struct {
    skipped: usize = 0,
    kept: usize = 0,
    example: [256]u8 = undefined,
    example_len: usize = 0,

    pub fn left(self: *const Report) usize {
        return self.skipped + self.kept;
    }

    pub fn exampleName(self: *const Report) []const u8 {
        return self.example[0..self.example_len];
    }

    pub fn note(self: *Report, count: *usize, path: []const u8) void {
        count.* += 1;
        if (self.example_len > 0) return;
        const name = std.fs.path.basename(path);
        self.example_len = @min(name.len, self.example.len);
        @memcpy(self.example[0..self.example_len], name[0..self.example_len]);
    }
};

pub const Options = struct {
    progress: ?*fileops.Progress = null,
    report: ?*Report = null,
};

const Copied = struct {
    path: []const u8,
    kind: File.Kind,
    inode: File.INode,
    nlink: File.NLink,
    size: u64,
    mtime: Io.Timestamp,
    ctime: Io.Timestamp,
    mode: linux.mode_t,

    fn of(path: []const u8, st: File.Stat) Copied {
        return .{ .path = path, .kind = st.kind, .inode = st.inode, .nlink = st.nlink, .size = st.size, .mtime = st.mtime, .ctime = st.ctime, .mode = st.permissions.toMode() };
    }

    fn same(self: Copied, st: File.Stat) bool {
        if (st.kind != self.kind or st.inode != self.inode or st.size != self.size or st.mtime.nanoseconds != self.mtime.nanoseconds) return false;
        return self.nlink > 1 or st.ctime.nanoseconds == self.ctime.nanoseconds;
    }
};

pub fn canSkip(err: anyerror) bool {
    return switch (err) {
        error.Unsupported, error.AccessDenied, error.PermissionDenied, error.FileNotFound, error.NameTooLong, error.BadPathName, error.InvalidUtf8, error.FileTooBig, error.SymLinkLoop, error.OperationUnsupported, error.NotDir, error.IsDir, error.NoDevice => true,
        else => false,
    };
}

fn cPath(buf: *[linux.PATH_MAX]u8, path: []const u8) ![*:0]const u8 {
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    return @ptrCast(buf);
}

pub fn renameNew(io: Io, old_dir: Dir, old: []const u8, new_dir: Dir, new: []const u8) !void {
    var a: [linux.PATH_MAX]u8 = undefined;
    var b: [linux.PATH_MAX]u8 = undefined;
    const from = try cPath(&a, old);
    const to = try cPath(&b, new);
    while (true) switch (linux.errno(linux.renameat2(old_dir.handle, from, new_dir.handle, to, .{ .NOREPLACE = true }))) {
        .SUCCESS => return,
        .INTR => continue,
        .EXIST, .NOTEMPTY => return error.PathAlreadyExists,
        else => {
            if (fileops.exists(io, new_dir, new)) return error.PathAlreadyExists;
            return old_dir.rename(old, new_dir, new, io);
        },
    };
}

fn chmodAt(dir: Dir, path: []const u8, mode: linux.mode_t) bool {
    var buf: [linux.PATH_MAX]u8 = undefined;
    const p = cPath(&buf, path) catch return false;
    return linux.errno(linux.fchmodat(dir.handle, p, mode)) == .SUCCESS;
}

fn asFile(dir: Dir) File {
    return .{ .handle = dir.handle, .flags = .{ .nonblocking = false } };
}

fn syncFd(fd: linux.fd_t) !void {
    while (true) switch (linux.errno(linux.fsync(fd))) {
        .SUCCESS, .INVAL, .NOSYS, .OPNOTSUPP => return,
        .INTR => continue,
        .NOSPC => return error.NoSpaceLeft,
        .DQUOT => return error.DiskQuota,
        else => return error.InputOutput,
    };
}

fn syncDir(io: Io, dir: Dir) !void {
    var own = try dir.openDir(io, ".", .{ .iterate = true });
    defer own.close(io);
    try syncFd(own.handle);
}

fn wantsEach(fd: linux.fd_t) bool {
    var info: [32]u64 = @splat(0);
    if (fstatfs(fd, &info) != 0) return true;
    return switch (info[0]) {
        0x65735546, 0x6969, 0xFF534D42, 0xFE534D42, 0x517B, 0x01021997 => true,
        else => false,
    };
}

pub fn freeSpace(fd: linux.fd_t) ?u64 {
    var info: [32]u64 = @splat(0);
    if (fstatfs(fd, &info) != 0) return null;
    return info[1] *| info[4];
}

fn copyAttributes(from: linux.fd_t, to: linux.fd_t, prefix: []const u8) void {
    var names: [16 * 1024]u8 = undefined;
    const rc = linux.flistxattr(from, &names, names.len);
    if (linux.errno(rc) != .SUCCESS) return;
    var value: [64 * 1024]u8 = undefined;
    var it = std.mem.tokenizeScalar(u8, names[0..rc], 0);
    while (it.next()) |name| {
        if (!std.mem.startsWith(u8, name, prefix)) continue;
        const z: [*:0]const u8 = @ptrCast(name.ptr);
        const n = linux.fgetxattr(from, z, &value, value.len);
        if (linux.errno(n) != .SUCCESS) continue;
        _ = linux.fsetxattr(to, z, &value, n, 0);
    }
}

const Copier = struct {
    arena: std.mem.Allocator,
    io: Io,
    dst_root: Dir,
    options: Options,
    report: *Report,
    moving: bool,
    each: bool,
    root: []const u8,
    buf: []u8,
    copied: std.ArrayList(Copied) = .empty,
    linked: std.AutoHashMapUnmanaged(File.INode, []const u8) = .empty,

    fn check(self: *Copier) !void {
        if (self.options.progress) |p| if (p.cancel.load(.monotonic)) return error.Canceled;
    }

    fn add(self: *Copier, n: u64) void {
        if (self.options.progress) |p| _ = p.done.fetchAdd(n, .monotonic);
    }

    fn finish(self: *Copier, from: linux.fd_t, to: File, st: File.Stat) !void {
        copyAttributes(from, to.handle, "user.");
        to.setPermissions(self.io, st.permissions) catch {};
        copyAttributes(from, to.handle, "system.posix_acl_");
        to.setTimestamps(self.io, .{ .modify_timestamp = .{ .new = st.mtime } }) catch {};
        if (self.each) try syncFd(to.handle);
    }

    fn one(self: *Copier, src: Dir, name: []const u8, dst: Dir, dst_name: []const u8, path: []const u8, dst_path: []const u8, depth: usize) anyerror!void {
        if (depth > 256) return error.Unsupported;
        try self.check();
        const st = try src.statFile(self.io, name, .{ .follow_symlinks = false });
        switch (st.kind) {
            .directory => try self.folder(src, name, dst, dst_name, path, dst_path, depth, st),
            .sym_link => {
                var target: [std.fs.max_path_bytes]u8 = undefined;
                const n = try src.readLink(self.io, name, &target);
                try dst.symLink(self.io, target[0..n], dst_name, .{});
                try self.copied.append(self.arena, .of(path, st));
            },
            .file => try self.file(src, name, dst, dst_name, path, dst_path, st),
            else => return error.Unsupported,
        }
    }

    fn folder(self: *Copier, src: Dir, name: []const u8, dst: Dir, dst_name: []const u8, path: []const u8, dst_path: []const u8, depth: usize, st: File.Stat) !void {
        const io = self.io;
        var from = try src.openDir(io, name, .{ .iterate = true, .follow_symlinks = false });
        defer from.close(io);
        try dst.createDir(io, dst_name, .fromMode(0o700));
        errdefer dst.deleteDir(io, dst_name) catch {};
        var to = try dst.openDir(io, dst_name, .{ .iterate = true });
        defer to.close(io);
        try self.copied.append(self.arena, .of(path, st));
        var it = from.iterate();
        while (try it.next(io)) |entry| {
            const child = try std.fs.path.join(self.arena, &.{ path, entry.name });
            const dst_child = try std.fs.path.join(self.arena, &.{ dst_path, entry.name });
            self.one(from, child[child.len - entry.name.len ..], to, child[child.len - entry.name.len ..], child, dst_child, depth + 1) catch |err| {
                if (!canSkip(err) and err != error.PathAlreadyExists) return err;
                self.report.note(&self.report.skipped, child);
            };
        }
        try self.finish(from.handle, asFile(to), st);
    }

    fn file(self: *Copier, src: Dir, name: []const u8, dst: Dir, dst_name: []const u8, path: []const u8, dst_path: []const u8, seen: File.Stat) !void {
        const io = self.io;
        if (seen.nlink > 1) if (self.linked.get(seen.inode)) |first| {
            if (self.dst_root.hardLink(first, dst, dst_name, io, .{})) |_| {
                self.add(seen.size);
                return self.copied.append(self.arena, .of(path, seen));
            } else |_| {}
        };
        var from = try src.openFile(io, name, .{ .follow_symlinks = false });
        defer from.close(io);
        const st = try from.stat(io);
        if (st.kind != .file) return error.Unsupported;
        var to = try dst.createFile(io, dst_name, .{ .exclusive = true, .permissions = .fromMode(0o600) });
        defer to.close(io);
        errdefer dst.deleteFile(io, dst_name) catch {};
        const written = try self.data(from, to, st.size);
        if ((try to.stat(io)).size != written) return error.InputOutput;
        try self.finish(from.handle, to, st);
        const mark: Copied = .of(path, st);
        if (written == st.size and mark.same(try from.stat(io))) {
            try self.copied.append(self.arena, mark);
            if (st.nlink > 1) try self.linked.put(self.arena, st.inode, dst_path);
        } else if (self.moving) self.report.note(&self.report.kept, path);
    }

    fn data(self: *Copier, from: File, to: File, size: u64) !u64 {
        var at: u64 = 0;
        while (at < size) {
            var end = size;
            const next = linux.lseek(from.handle, @intCast(at), seek_data);
            switch (linux.errno(next)) {
                .SUCCESS => {
                    self.add(@min(next, size) - at);
                    at = @min(next, size);
                    const hole = linux.lseek(from.handle, @intCast(at), seek_hole);
                    if (linux.errno(hole) == .SUCCESS and hole > at) end = @min(hole, size);
                },
                .NXIO => {
                    self.add(size - at);
                    at = size;
                },
                else => {},
            }
            while (at < end) {
                try self.check();
                const n = try from.readPositional(self.io, &.{self.buf[0..@min(self.buf.len, end - at)]}, at);
                if (n == 0) {
                    try to.setLength(self.io, at);
                    return at;
                }
                try to.writePositionalAll(self.io, self.buf[0..n], at);
                at += n;
                self.add(n);
            }
        }
        try to.setLength(self.io, size);
        return size;
    }

    fn removeOriginals(self: *Copier, src: Dir) void {
        const io = self.io;
        var i = self.copied.items.len;
        while (i > 0) {
            i -= 1;
            const c = self.copied.items[i];
            if (c.kind == .directory) {
                src.deleteDir(io, c.path) catch |err| {
                    if (err == error.FileNotFound) continue;
                    if (self.allowInside(src, c.path) and !fails(src.deleteDir(io, c.path))) continue;
                    _ = chmodAt(src, c.path, c.mode);
                    if (self.report.left() == 0) self.report.note(&self.report.kept, c.path);
                };
                continue;
            }
            const st = src.statFile(io, c.path, .{ .follow_symlinks = false }) catch |err| {
                if (err != error.FileNotFound) self.report.note(&self.report.kept, c.path);
                continue;
            };
            if (!c.same(st)) {
                self.report.note(&self.report.kept, c.path);
                continue;
            }
            src.deleteFile(io, c.path) catch |err| {
                if (err == error.FileNotFound) continue;
                if (self.allowInside(src, c.path) and !fails(src.deleteFile(io, c.path))) continue;
                self.report.note(&self.report.kept, c.path);
            };
        }
    }

    fn allowInside(self: *const Copier, src: Dir, path: []const u8) bool {
        const parent = std.fs.path.dirname(path) orelse return false;
        return parent.len >= self.root.len and chmodAt(src, parent, 0o700);
    }
};

fn fails(r: anytype) bool {
    r catch return true;
    return false;
}

pub fn cutName(name: []const u8, len: usize) []const u8 {
    if (name.len <= len) return name;
    var n = len;
    while (n > 0 and name[n] & 0xc0 == 0x80) n -= 1;
    return name[0..n];
}

const Naming = union(enum) { free: bool, exact: []const u8 };

fn build(c: *Copier, src: Dir, name: []const u8, dst: Dir) ![]const u8 {
    var k: usize = 1;
    while (k < 1000) : (k += 1) {
        const base = cutName(std.fs.path.basename(name), 240);
        const part = if (k == 1) try std.fmt.allocPrint(c.arena, "{s}.part", .{base}) else try std.fmt.allocPrint(c.arena, "{s}.part{d}", .{ base, k });
        if (fileops.exists(c.io, dst, part)) continue;
        c.one(src, name, dst, part, name, part, 0) catch |err| {
            if (err == error.PathAlreadyExists) continue;
            removeTree(c.io, dst, part) catch {};
            return err;
        };
        return part;
    }
    return error.AlreadyExists;
}

fn settle(gpa: std.mem.Allocator, io: Io, from: Dir, name: []const u8, dst: Dir, base: []const u8, naming: Naming) ![]u8 {
    var tries: usize = 0;
    while (tries < 100) : (tries += 1) {
        const want = switch (naming) {
            .free => |is_dir| try fileops.freeName(gpa, io, dst, base, is_dir),
            .exact => |n| try gpa.dupe(u8, n),
        };
        errdefer gpa.free(want);
        renameNew(io, from, name, dst, want) catch |err| {
            if (err != error.PathAlreadyExists) return err;
            if (naming == .exact) return error.AlreadyExists;
            gpa.free(want);
            continue;
        };
        return want;
    }
    return error.AlreadyExists;
}

fn copyTo(gpa: std.mem.Allocator, io: Io, src: Dir, name: []const u8, dst: Dir, naming: Naming, moving: bool, options: Options) ![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var own: Report = .{};
    var c: Copier = .{
        .arena = arena.allocator(),
        .io = io,
        .dst_root = dst,
        .options = options,
        .report = options.report orelse &own,
        .moving = moving,
        .each = wantsEach(dst.handle),
        .root = name,
        .buf = try arena.allocator().alloc(u8, 256 * 1024),
    };
    const part = try build(&c, src, name, dst);
    errdefer removeTree(io, dst, part) catch {};
    if (options.progress) |p| p.settling.store(true, .monotonic);
    defer if (options.progress) |p| p.settling.store(false, .monotonic);
    if (!c.each) while (true) switch (linux.errno(linux.syncfs(dst.handle))) {
        .SUCCESS => break,
        .INTR => continue,
        .BADF => {
            var fd = try dst.openDir(io, ".", .{ .iterate = true });
            defer fd.close(io);
            switch (linux.errno(linux.syncfs(fd.handle))) {
                .SUCCESS => break,
                .NOSPC => return error.NoSpaceLeft,
                .DQUOT => return error.DiskQuota,
                else => return error.InputOutput,
            }
        },
        .NOSPC => return error.NoSpaceLeft,
        .DQUOT => return error.DiskQuota,
        else => return error.InputOutput,
    };
    try c.check();
    const made = try settle(gpa, io, dst, part, dst, std.fs.path.basename(name), naming);
    if (moving) {
        if (fails(syncDir(io, dst))) {
            c.report.note(&c.report.kept, name);
            return made;
        }
        if (options.progress) |p| {
            p.settling.store(false, .monotonic);
            p.removing.store(true, .monotonic);
        }
        defer if (options.progress) |p| p.removing.store(false, .monotonic);
        c.removeOriginals(src);
    }
    return made;
}

pub fn copyInto(gpa: std.mem.Allocator, io: Io, src: Dir, name: []const u8, dst: Dir, is_dir: bool, options: Options) ![]u8 {
    return copyTo(gpa, io, src, name, dst, .{ .free = is_dir }, false, options);
}

pub fn moveInto(gpa: std.mem.Allocator, io: Io, src: Dir, name: []const u8, dst: Dir, is_dir: bool, options: Options) ![]u8 {
    return moveTo(gpa, io, src, name, dst, .{ .free = is_dir }, options);
}

pub fn moveExact(gpa: std.mem.Allocator, io: Io, src: Dir, name: []const u8, dst: Dir, new_name: []const u8, options: Options) !void {
    gpa.free(try moveTo(gpa, io, src, name, dst, .{ .exact = new_name }, options));
}

fn moveTo(gpa: std.mem.Allocator, io: Io, src: Dir, name: []const u8, dst: Dir, naming: Naming, options: Options) ![]u8 {
    const base = std.fs.path.basename(name);
    return settle(gpa, io, src, name, dst, base, naming) catch |err| switch (err) {
        error.CrossDevice => {
            const parent = std.fs.path.dirname(name) orelse ".";
            var buf: [linux.PATH_MAX]u8 = undefined;
            if (linux.errno(linux.faccessat(src.handle, try cPath(&buf, parent), linux.W_OK | linux.X_OK, 0)) != .SUCCESS) return error.AccessDenied;
            return copyTo(gpa, io, src, name, dst, naming, true, options);
        },
        error.AccessDenied => {
            const st = try src.statFile(io, name, .{ .follow_symlinks = false });
            const mode = st.permissions.toMode();
            if (st.kind != .directory or mode & 0o200 != 0 or !chmodAt(src, name, mode | 0o700)) return err;
            const made = settle(gpa, io, src, name, dst, base, naming) catch |again| {
                _ = chmodAt(src, name, mode);
                return again;
            };
            _ = chmodAt(dst, made, mode);
            return made;
        },
        else => return err,
    };
}

pub fn removeTree(io: Io, dir: Dir, name: []const u8) !void {
    return removeAt(io, dir, name, 0);
}

fn removeAt(io: Io, dir: Dir, name: []const u8, depth: usize) anyerror!void {
    if (depth > 256) return error.Unsupported;
    const st = dir.statFile(io, name, .{ .follow_symlinks = false }) catch |err| return if (err == error.FileNotFound) {} else err;
    if (st.kind != .directory) return dir.deleteFile(io, name) catch |err| if (err == error.FileNotFound) {} else err;
    if (st.permissions.toMode() & 0o700 != 0o700) _ = chmodAt(dir, name, 0o700);
    var failure: ?anyerror = null;
    {
        var sub = try dir.openDir(io, name, .{ .iterate = true, .follow_symlinks = false });
        defer sub.close(io);
        var again = true;
        while (again) {
            again = false;
            var it = sub.iterate();
            while (try it.next(io)) |entry| {
                var own: [256]u8 = undefined;
                const child = own[0..entry.name.len];
                @memcpy(child, entry.name);
                if (removeAt(io, sub, child, depth + 1)) |_| {
                    again = failure == null;
                } else |err| {
                    failure = failure orelse err;
                }
            }
        }
    }
    if (failure) |err| return err;
    return dir.deleteDir(io, name);
}

const Pair = struct {
    here: testing.TmpDir,
    far: Dir,
    name: [40]u8,
    len: usize,

    fn init() !Pair {
        const io = testing.io;
        var p: Pair = .{ .here = testing.tmpDir(.{ .iterate = true }), .far = undefined, .name = undefined, .len = 0 };
        var seed: [8]u8 = undefined;
        io.random(&seed);
        p.len = (try std.fmt.bufPrint(&p.name, "/dev/shm/tamamo-{x}", .{std.mem.readInt(u64, &seed, .little)})).len;
        try Dir.cwd().createDir(io, p.name[0..p.len], .fromMode(0o700));
        p.far = try Dir.cwd().openDir(io, p.name[0..p.len], .{ .iterate = true });
        return p;
    }

    fn deinit(p: *Pair) void {
        p.far.close(testing.io);
        removeTree(testing.io, Dir.cwd(), p.name[0..p.len]) catch {};
        p.here.cleanup();
    }
};

fn put(dir: Dir, name: []const u8, text: []const u8) !void {
    try dir.writeFile(testing.io, .{ .sub_path = name, .data = text });
}

fn expectText(dir: Dir, name: []const u8, text: []const u8) !void {
    const got = try dir.readFileAlloc(testing.io, name, testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(text, got);
}

fn modeOf(dir: Dir, name: []const u8) !linux.mode_t {
    return (try dir.statFile(testing.io, name, .{ .follow_symlinks = false })).permissions.toMode() & 0o7777;
}

test "moving to another disk keeps modes, times, links and holes" {
    const io = testing.io;
    var p = try Pair.init();
    defer p.deinit();
    try p.here.dir.createDirPath(io, "box/secret");
    try put(p.here.dir, "box/secret/a", "one");
    try put(p.here.dir, "box/run", "two");
    try p.here.dir.hardLink("box/run", p.here.dir, "box/run2", io, .{});
    try p.here.dir.symLink(io, "secret/a", "box/link", .{});
    {
        var f = try p.here.dir.createFile(io, "box/holes", .{});
        defer f.close(io);
        try f.writePositionalAll(io, "end", 8 << 20);
        try f.setLength(io, 16 << 20);
    }
    _ = chmodAt(p.here.dir, "box/run", 0o750);
    _ = chmodAt(p.here.dir, "box/secret", 0o500);
    const before = try p.here.dir.statFile(io, "box/secret", .{});
    var report: Report = .{};
    const made = try moveInto(testing.allocator, io, p.here.dir, "box", p.far, true, .{ .report = &report });
    defer testing.allocator.free(made);
    try testing.expectEqualStrings("box", made);
    try testing.expectEqual(@as(usize, 0), report.left());
    try testing.expect(!fileops.exists(io, p.here.dir, "box"));
    try testing.expect(!fileops.exists(io, p.far, "box.part"));
    try expectText(p.far, "box/secret/a", "one");
    try testing.expectEqual(@as(linux.mode_t, 0o500), try modeOf(p.far, "box/secret"));
    try testing.expectEqual(@as(linux.mode_t, 0o750), try modeOf(p.far, "box/run"));
    const after = try p.far.statFile(io, "box/secret", .{});
    try testing.expectEqual(before.mtime.nanoseconds, after.mtime.nanoseconds);
    const run = try p.far.statFile(io, "box/run", .{});
    try testing.expectEqual(run.inode, (try p.far.statFile(io, "box/run2", .{})).inode);
    const holes = try p.far.statFile(io, "box/holes", .{});
    try testing.expectEqual(@as(u64, 16 << 20), holes.size);
    var link: [64]u8 = undefined;
    try testing.expectEqualStrings("secret/a", link[0..try p.far.readLink(io, "box/link", &link)]);
}

test "what changes while it is copied stays behind" {
    const io = testing.io;
    var p = try Pair.init();
    defer p.deinit();
    try p.here.dir.createDirPath(io, "box/sub");
    try put(p.here.dir, "box/old", "old");
    try put(p.here.dir, "box/edited", "before");
    try put(p.here.dir, "box/sub/x", "x");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var report: Report = .{};
    var c: Copier = .{ .arena = arena.allocator(), .io = io, .dst_root = p.far, .options = .{}, .report = &report, .moving = true, .each = false, .root = "box", .buf = try arena.allocator().alloc(u8, 4096) };
    const part = try build(&c, p.here.dir, "box", p.far);
    const pause: linux.timespec = .{ .sec = 0, .nsec = 20 * std.time.ns_per_ms };
    _ = linux.nanosleep(&pause, null);
    try put(p.here.dir, "box/late", "late");
    try put(p.here.dir, "box/edited", "after!");
    testing.allocator.free(try settle(testing.allocator, io, p.far, part, p.far, "box", .{ .free = true }));
    c.removeOriginals(p.here.dir);
    try expectText(p.here.dir, "box/late", "late");
    try expectText(p.here.dir, "box/edited", "after!");
    try testing.expect(!fileops.exists(io, p.here.dir, "box/old"));
    try testing.expect(!fileops.exists(io, p.here.dir, "box/sub"));
    try expectText(p.far, "box/old", "old");
    try expectText(p.far, "box/edited", "before");
    try testing.expectEqual(@as(usize, 1), report.kept);
    try testing.expectEqualStrings("edited", report.exampleName());
}

test "folders that cannot be written to move as a whole" {
    const io = testing.io;
    var p = try Pair.init();
    defer p.deinit();
    try p.here.dir.createDirPath(io, "w/a/ro");
    try put(p.here.dir, "w/a/ro/z", "z");
    try put(p.here.dir, "w/b", "b");
    _ = chmodAt(p.here.dir, "w/a/ro", 0o555);
    _ = chmodAt(p.here.dir, "w", 0o555);
    var report: Report = .{};
    testing.allocator.free(try moveInto(testing.allocator, io, p.here.dir, "w", p.far, true, .{ .report = &report }));
    try testing.expectEqual(@as(usize, 0), report.left());
    try testing.expect(!fileops.exists(io, p.here.dir, "w"));
    try expectText(p.far, "w/a/ro/z", "z");
    try testing.expectEqual(@as(linux.mode_t, 0o555), try modeOf(p.far, "w"));
    if (linux.getuid() != 0) try testing.expectError(error.AccessDenied, moveInto(testing.allocator, io, p.far, "w/a", p.far, true, .{}));
    _ = chmodAt(p.far, "w", 0o755);
    _ = chmodAt(p.far, "w/a", 0o555);
    testing.allocator.free(try moveInto(testing.allocator, io, p.far, "w/a", p.far, true, .{}));
    try testing.expectEqual(@as(linux.mode_t, 0o555), try modeOf(p.far, "a"));
    try testing.expectEqual(@as(linux.mode_t, 0o555), try modeOf(p.far, "a/ro"));
    try removeTree(io, p.far, "w");
    try removeTree(io, p.far, "a");
    try testing.expect(!fileops.exists(io, p.far, "a"));
}

test "stopping leaves the original and nothing half made" {
    const io = testing.io;
    var p = try Pair.init();
    defer p.deinit();
    try p.here.dir.createDirPath(io, "box/ro");
    try put(p.here.dir, "box/ro/a", "a");
    _ = chmodAt(p.here.dir, "box/ro", 0o555);
    var big = try p.here.dir.createFile(io, "box/big", .{});
    const block: [64 * 1024]u8 = @splat(7);
    for (0..2048) |i| try big.writePositionalAll(io, &block, i * block.len);
    big.close(io);
    var progress: fileops.Progress = .{};
    const Stop = struct {
        fn run(q: *fileops.Progress) void {
            while (q.done.load(.monotonic) < 1 << 20) std.atomic.spinLoopHint();
            q.cancel.store(true, .monotonic);
        }
    };
    const t = try std.Thread.spawn(.{}, Stop.run, .{&progress});
    try testing.expectError(error.Canceled, moveInto(testing.allocator, io, p.here.dir, "box", p.far, true, .{ .progress = &progress }));
    t.join();
    try expectText(p.here.dir, "box/ro/a", "a");
    try testing.expectEqual(@as(u64, 128 << 20), (try p.here.dir.statFile(io, "box/big", .{})).size);
    var it = p.far.iterate();
    try testing.expect((try it.next(io)) == null);
}

test "things that cannot be copied are left out and told" {
    const io = testing.io;
    var p = try Pair.init();
    defer p.deinit();
    try p.here.dir.createDirPath(io, "box");
    try put(p.here.dir, "box/a", "a");
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mknodat(p.here.dir.handle, "box/pipe", linux.S.IFIFO | 0o600, 0)));
    var report: Report = .{};
    testing.allocator.free(try moveInto(testing.allocator, io, p.here.dir, "box", p.far, true, .{ .report = &report }));
    try testing.expectEqual(@as(usize, 1), report.skipped);
    try testing.expectEqualStrings("pipe", report.exampleName());
    try expectText(p.far, "box/a", "a");
    try testing.expect(fileops.exists(io, p.here.dir, "box/pipe"));
    try testing.expect(!fileops.exists(io, p.here.dir, "box/a"));
    try testing.expectError(error.Unsupported, copyInto(testing.allocator, io, p.here.dir, "box/pipe", p.far, false, .{}));
}

test "an existing name is never replaced" {
    const io = testing.io;
    var p = try Pair.init();
    defer p.deinit();
    try put(p.here.dir, "a", "new");
    try put(p.far, "a", "mine");
    try put(p.far, "a.part", "also mine");
    try testing.expectError(error.PathAlreadyExists, renameNew(io, p.far, "a.part", p.far, "a"));
    try testing.expectError(error.AlreadyExists, moveExact(testing.allocator, io, p.here.dir, "a", p.far, "a", .{}));
    const made = try moveInto(testing.allocator, io, p.here.dir, "a", p.far, false, .{});
    defer testing.allocator.free(made);
    try testing.expectEqualStrings("a (コピー)", made);
    try expectText(p.far, "a", "mine");
    try expectText(p.far, "a.part", "also mine");
    try expectText(p.far, made, "new");
}
