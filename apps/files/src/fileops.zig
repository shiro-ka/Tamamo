const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;

pub const Error = error{ BadName, AlreadyExists, IntoItself, Unsupported, Canceled };

pub const Progress = struct {
    total: std.atomic.Value(u64) = .init(0),
    done: std.atomic.Value(u64) = .init(0),
    cancel: std.atomic.Value(bool) = .init(false),

    fn add(self: *Progress, n: u64) void {
        _ = self.done.fetchAdd(n, .monotonic);
    }

    fn check(self: *Progress) !void {
        if (self.cancel.load(.monotonic)) return error.Canceled;
    }
};

pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 255) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    return std.mem.indexOfAny(u8, name, "/\x00") == null;
}

pub fn exists(io: Io, dir: Dir, name: []const u8) bool {
    _ = dir.statFile(io, name, .{ .follow_symlinks = false }) catch return false;
    return true;
}

pub fn makeFolder(io: Io, dir: Dir, name: []const u8) !void {
    if (!validName(name)) return error.BadName;
    dir.createDir(io, name, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => return error.AlreadyExists,
        else => return err,
    };
}

pub fn makeFile(io: Io, dir: Dir, name: []const u8) !void {
    if (!validName(name)) return error.BadName;
    const file = dir.createFile(io, name, .{ .exclusive = true }) catch |err| switch (err) {
        error.PathAlreadyExists => return error.AlreadyExists,
        else => return err,
    };
    file.close(io);
}

pub fn renameEntry(io: Io, dir: Dir, old: []const u8, new: []const u8) !void {
    if (!validName(new)) return error.BadName;
    if (std.mem.eql(u8, old, new)) return;
    if (exists(io, dir, new)) return error.AlreadyExists;
    try dir.rename(old, dir, new, io);
}

pub fn splitExt(name: []const u8, is_dir: bool) struct { []const u8, []const u8 } {
    if (is_dir) return .{ name, "" };
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return .{ name, "" };
    if (dot == 0) return .{ name, "" };
    return .{ name[0..dot], name[dot..] };
}

pub fn freeName(gpa: std.mem.Allocator, io: Io, dir: Dir, name: []const u8, is_dir: bool) ![]u8 {
    if (!exists(io, dir, name)) return gpa.dupe(u8, name);
    const stem, const ext = splitExt(name, is_dir);
    var k: usize = 1;
    while (k < 10000) : (k += 1) {
        const candidate = if (k == 1)
            try std.fmt.allocPrint(gpa, "{s} (コピー){s}", .{ stem, ext })
        else
            try std.fmt.allocPrint(gpa, "{s} (コピー {d}){s}", .{ stem, k, ext });
        if (!exists(io, dir, candidate)) return candidate;
        gpa.free(candidate);
    }
    return error.AlreadyExists;
}

pub const Tally = struct {
    bytes: std.atomic.Value(u64) = .init(0),
    files: std.atomic.Value(u64) = .init(0),
    dirs: std.atomic.Value(u64) = .init(0),
    cancel: std.atomic.Value(bool) = .init(false),
};

pub fn tally(io: Io, dir: Dir, name: []const u8, depth: usize, t: *Tally) Error!void {
    if (t.cancel.load(.monotonic)) return error.Canceled;
    if (depth > 256) return;
    const st = dir.statFile(io, name, .{ .follow_symlinks = false }) catch return;
    if (st.kind != .directory) {
        if (depth > 0) _ = t.files.fetchAdd(1, .monotonic);
        if (st.kind == .file) _ = t.bytes.fetchAdd(st.size, .monotonic);
        return;
    }
    if (depth > 0) _ = t.dirs.fetchAdd(1, .monotonic);
    var sub = dir.openDir(io, name, .{ .iterate = true }) catch return;
    defer sub.close(io);
    var it = sub.iterate();
    while (it.next(io) catch null) |entry| try tally(io, sub, entry.name, depth + 1, t);
}

pub fn ownerName(passwd: []const u8, uid: u32) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, passwd, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, ':');
        const name = fields.next() orelse continue;
        _ = fields.next() orelse continue;
        const id = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        if (id == uid) return name;
    }
    return null;
}

pub fn accessText(mode: u32, shift: u5) []const u8 {
    const bits = (mode >> shift) & 0o7;
    const r = bits & 0o4 != 0;
    const w = bits & 0o2 != 0;
    if (r and w) return "読み書きできる";
    if (r) return "読むだけ";
    if (w) return "書くだけ";
    return "できない";
}

pub fn measure(io: Io, dir: Dir, name: []const u8, depth: usize) !u64 {
    if (depth > 256) return error.Unsupported;
    const st = try dir.statFile(io, name, .{ .follow_symlinks = false });
    if (st.kind != .directory) return if (st.kind == .file) st.size else 0;
    var sub = try dir.openDir(io, name, .{ .iterate = true });
    defer sub.close(io);
    var total: u64 = 0;
    var it = sub.iterate();
    while (try it.next(io)) |entry| total += try measure(io, sub, entry.name, depth + 1);
    return total;
}

fn copyFileData(io: Io, src_dir: Dir, src_name: []const u8, dst_dir: Dir, dst_name: []const u8, permissions: Dir.Permissions, mtime: Io.Timestamp, progress: ?*Progress) !void {
    var src = try src_dir.openFile(io, src_name, .{});
    defer src.close(io);
    var dst = try dst_dir.createFile(io, dst_name, .{ .exclusive = true, .permissions = permissions });
    defer dst.close(io);
    var buf: [256 * 1024]u8 = undefined;
    while (true) {
        if (progress) |p| try p.check();
        const n = src.readStreaming(io, &.{&buf}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) break;
        try dst.writeStreamingAll(io, buf[0..n]);
        if (progress) |p| p.add(n);
    }
    try dst.setTimestamps(io, .{ .modify_timestamp = .{ .new = mtime } });
}

fn copyTree(io: Io, src_dir: Dir, src_name: []const u8, dst_dir: Dir, dst_name: []const u8, depth: usize, progress: ?*Progress) !void {
    if (depth > 256) return error.Unsupported;
    if (progress) |p| try p.check();
    const st = try src_dir.statFile(io, src_name, .{ .follow_symlinks = false });
    switch (st.kind) {
        .directory => {
            try dst_dir.createDir(io, dst_name, .default_dir);
            var src = try src_dir.openDir(io, src_name, .{ .iterate = true });
            defer src.close(io);
            var dst = try dst_dir.openDir(io, dst_name, .{});
            defer dst.close(io);
            var it = src.iterate();
            while (try it.next(io)) |entry| try copyTree(io, src, entry.name, dst, entry.name, depth + 1, progress);
        },
        .sym_link => {
            var buf: [std.fs.max_path_bytes]u8 = undefined;
            const n = try src_dir.readLink(io, src_name, &buf);
            try dst_dir.symLink(io, buf[0..n], dst_name, .{});
        },
        .file => try copyFileData(io, src_dir, src_name, dst_dir, dst_name, st.permissions, st.mtime, progress),
        else => return error.Unsupported,
    }
}

pub fn isInside(parent: []const u8, child: []const u8) bool {
    if (std.mem.eql(u8, parent, child)) return true;
    return child.len > parent.len and std.mem.startsWith(u8, child, parent) and child[parent.len] == '/';
}

pub fn copyInto(gpa: std.mem.Allocator, io: Io, src_dir: Dir, name: []const u8, dst_dir: Dir, is_dir: bool, progress: ?*Progress) ![]u8 {
    const dst_name = try freeName(gpa, io, dst_dir, std.fs.path.basename(name), is_dir);
    errdefer gpa.free(dst_name);
    copyTree(io, src_dir, name, dst_dir, dst_name, 0, progress) catch |err| {
        dst_dir.deleteTree(io, dst_name) catch {};
        return err;
    };
    return dst_name;
}

pub fn moveInto(gpa: std.mem.Allocator, io: Io, src_dir: Dir, name: []const u8, dst_dir: Dir, is_dir: bool, progress: ?*Progress) ![]u8 {
    const dst_name = try freeName(gpa, io, dst_dir, std.fs.path.basename(name), is_dir);
    errdefer gpa.free(dst_name);
    src_dir.rename(name, dst_dir, dst_name, io) catch |err| switch (err) {
        error.CrossDevice => {
            copyTree(io, src_dir, name, dst_dir, dst_name, 0, progress) catch |copy_err| {
                dst_dir.deleteTree(io, dst_name) catch {};
                return copy_err;
            };
            try src_dir.deleteTree(io, name);
        },
        else => return err,
    };
    return dst_name;
}

fn percentEncode(w: *Io.Writer, path: []const u8) !void {
    for (path) |b| {
        const plain = std.ascii.isAlphanumeric(b) or b == '/' or b == '-' or b == '_' or b == '.' or b == '~';
        if (plain) try w.writeByte(b) else try w.print("%{X:0>2}", .{b});
    }
}

pub fn trash(gpa: std.mem.Allocator, io: Io, dir: Dir, dir_path: []const u8, name: []const u8, trash_dir: Dir, topdir: ?[]const u8, date: []const u8) !void {
    try trash_dir.createDirPath(io, "files");
    try trash_dir.createDirPath(io, "info");
    var files = try trash_dir.openDir(io, "files", .{});
    defer files.close(io);
    var info = try trash_dir.openDir(io, "info", .{});
    defer info.close(io);

    const full = try std.fs.path.join(gpa, &.{ dir_path, name });
    defer gpa.free(full);
    var body: Io.Writer.Allocating = .init(gpa);
    defer body.deinit();
    try body.writer.writeAll("[Trash Info]\nPath=");
    try percentEncode(&body.writer, if (topdir) |top| relativeTo(top, full) else full);
    try body.writer.print("\nDeletionDate={s}\n", .{date});

    var k: usize = 1;
    while (k < 10000) : (k += 1) {
        const trash_name = if (k == 1) try gpa.dupe(u8, name) else try std.fmt.allocPrint(gpa, "{s}.{d}", .{ name, k });
        defer gpa.free(trash_name);
        const info_name = try std.fmt.allocPrint(gpa, "{s}.trashinfo", .{trash_name});
        defer gpa.free(info_name);
        if (exists(io, files, trash_name)) continue;
        var f = info.createFile(io, info_name, .{ .exclusive = true }) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
        f.writeStreamingAll(io, body.written()) catch |err| {
            f.close(io);
            info.deleteFile(io, info_name) catch {};
            return err;
        };
        f.close(io);
        dir.rename(name, files, trash_name, io) catch |err| {
            info.deleteFile(io, info_name) catch {};
            return err;
        };
        return;
    }
    return error.AlreadyExists;
}

pub const TrashItem = struct {
    name: []u8,
    orig_path: []u8,
    date: []u8,
    is_dir: bool,

    pub fn deinit(self: TrashItem, gpa: std.mem.Allocator) void {
        gpa.free(self.name);
        gpa.free(self.orig_path);
        gpa.free(self.date);
    }
};

pub fn percentDecode(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '%' and i + 2 < text.len) {
            if (std.fmt.parseInt(u8, text[i + 1 .. i + 3], 16)) |b| {
                try out.append(gpa, b);
                i += 2;
                continue;
            } else |_| {}
        }
        try out.append(gpa, text[i]);
    }
    return out.toOwnedSlice(gpa);
}

fn infoName(gpa: std.mem.Allocator, name: []const u8) ![]u8 {
    return std.fmt.allocPrint(gpa, "{s}.trashinfo", .{name});
}

fn readInfo(gpa: std.mem.Allocator, io: Io, info: Dir, name: []const u8, orig_path: *[]u8, date: *[]u8) !void {
    const file_name = try infoName(gpa, name);
    defer gpa.free(file_name);
    const text = try info.readFileAlloc(io, file_name, gpa, .limited(1 << 16));
    defer gpa.free(text);
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Path=")) {
            const decoded = try percentDecode(gpa, line["Path=".len..]);
            gpa.free(orig_path.*);
            orig_path.* = decoded;
        } else if (std.mem.startsWith(u8, line, "DeletionDate=")) {
            const value = try gpa.dupe(u8, line["DeletionDate=".len..]);
            gpa.free(date.*);
            date.* = value;
        }
    }
}

fn newerFirst(_: void, a: TrashItem, b: TrashItem) bool {
    return std.mem.order(u8, a.date, b.date) == .gt;
}

pub fn listTrash(gpa: std.mem.Allocator, io: Io, trash_dir: Dir, topdir: ?[]const u8) ![]TrashItem {
    var items: std.ArrayList(TrashItem) = .empty;
    errdefer {
        for (items.items) |item| item.deinit(gpa);
        items.deinit(gpa);
    }
    var files = trash_dir.openDir(io, "files", .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return items.toOwnedSlice(gpa),
        else => return err,
    };
    defer files.close(io);
    var info = trash_dir.openDir(io, "info", .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    defer if (info) |*d| d.close(io);
    var it = files.iterate();
    while (try it.next(io)) |entry| {
        var item: TrashItem = .{
            .name = try gpa.dupe(u8, entry.name),
            .orig_path = try gpa.dupe(u8, ""),
            .date = try gpa.dupe(u8, ""),
            .is_dir = entry.kind == .directory,
        };
        errdefer item.deinit(gpa);
        if (info) |d| readInfo(gpa, io, d, entry.name, &item.orig_path, &item.date) catch {};
        if (topdir) |top| if (item.orig_path.len > 0 and !std.fs.path.isAbsolute(item.orig_path)) {
            const joined = try std.fs.path.join(gpa, &.{ top, item.orig_path });
            gpa.free(item.orig_path);
            item.orig_path = joined;
        };
        try items.append(gpa, item);
    }
    std.mem.sort(TrashItem, items.items, {}, newerFirst);
    return items.toOwnedSlice(gpa);
}

pub fn restore(gpa: std.mem.Allocator, io: Io, trash_dir: Dir, name: []const u8, orig_path: []const u8) !void {
    if (orig_path.len == 0) return error.FileNotFound;
    const parent = std.fs.path.dirname(orig_path) orelse return error.BadName;
    const base = std.fs.path.basename(orig_path);
    if (!validName(base)) return error.BadName;
    var dst = try Dir.cwd().createDirPathOpen(io, parent, .{});
    defer dst.close(io);
    if (exists(io, dst, base)) return error.AlreadyExists;
    var files = try trash_dir.openDir(io, "files", .{});
    defer files.close(io);
    files.rename(name, dst, base, io) catch |err| switch (err) {
        error.CrossDevice => {
            copyTree(io, files, name, dst, base, 0, null) catch |copy_err| {
                dst.deleteTree(io, base) catch {};
                return copy_err;
            };
            try files.deleteTree(io, name);
        },
        else => return err,
    };
    const file_name = try infoName(gpa, name);
    defer gpa.free(file_name);
    var info = trash_dir.openDir(io, "info", .{}) catch return;
    defer info.close(io);
    info.deleteFile(io, file_name) catch {};
}

pub fn deleteForever(gpa: std.mem.Allocator, io: Io, trash_dir: Dir, name: []const u8) !void {
    if (!validName(name)) return error.BadName;
    var files = try trash_dir.openDir(io, "files", .{});
    defer files.close(io);
    try files.deleteTree(io, name);
    const file_name = try infoName(gpa, name);
    defer gpa.free(file_name);
    var info = trash_dir.openDir(io, "info", .{}) catch return;
    defer info.close(io);
    info.deleteFile(io, file_name) catch {};
}

fn relativeTo(top: []const u8, full: []const u8) []const u8 {
    if (std.mem.eql(u8, top, "/")) return full[1..];
    return full[top.len + 1 ..];
}

pub const DevId = struct { major: u32, minor: u32 };

pub fn devOf(path: []const u8) !DevId {
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    var stx: std.os.linux.Statx = undefined;
    const rc = std.os.linux.statx(std.os.linux.AT.FDCWD, &buf, 0, .{ .TYPE = true }, &stx);
    if (std.os.linux.errno(rc) != .SUCCESS) return error.FileNotFound;
    return .{ .major = stx.dev_major, .minor = stx.dev_minor };
}

fn sameDev(a: DevId, b: DevId) bool {
    return a.major == b.major and a.minor == b.minor;
}

pub fn realPath(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    var in: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= in.len) return error.NameTooLong;
    @memcpy(in[0..path.len], path);
    in[path.len] = 0;
    var out: [std.fs.max_path_bytes]u8 = undefined;
    const r = std.c.realpath(&in, &out) orelse return error.FileNotFound;
    return gpa.dupe(u8, std.mem.span(r));
}

pub fn topDir(gpa: std.mem.Allocator, real: []const u8) ![]u8 {
    const dev = try devOf(real);
    var top = real;
    while (std.fs.path.dirname(top)) |parent| {
        const pdev = devOf(parent) catch break;
        if (!sameDev(pdev, dev)) break;
        top = parent;
    }
    return gpa.dupe(u8, top);
}

pub fn sameDevice(a: []const u8, b: []const u8) bool {
    const da = devOf(a) catch return false;
    const db = devOf(b) catch return false;
    return sameDev(da, db);
}

pub fn topTrash(gpa: std.mem.Allocator, io: Io, top: []const u8, uid: u32, create: bool) !?[]u8 {
    const shared = try std.fs.path.join(gpa, &.{ top, ".Trash" });
    defer gpa.free(shared);
    if (Dir.cwd().statFile(io, shared, .{ .follow_symlinks = false })) |st| {
        if (st.kind == .directory and st.permissions.toMode() & 0o1000 != 0) {
            var uid_buf: [16]u8 = undefined;
            const uid_text = std.fmt.bufPrint(&uid_buf, "{d}", .{uid}) catch unreachable;
            const path = try std.fs.path.join(gpa, &.{ shared, uid_text });
            errdefer gpa.free(path);
            if (create) {
                try Dir.cwd().createDirPath(io, path);
                return path;
            }
            if (exists(io, Dir.cwd(), path)) return path;
            gpa.free(path);
        }
    } else |_| {}
    const own_name = try std.fmt.allocPrint(gpa, ".Trash-{d}", .{uid});
    defer gpa.free(own_name);
    const own = try std.fs.path.join(gpa, &.{ top, own_name });
    errdefer gpa.free(own);
    if (Dir.cwd().statFile(io, own, .{ .follow_symlinks = false })) |st| {
        if (st.kind == .directory) return own;
        return error.Unsupported;
    } else |_| {}
    if (!create) {
        gpa.free(own);
        return null;
    }
    var top_dir = try Dir.cwd().openDir(io, top, .{});
    defer top_dir.close(io);
    try top_dir.createDir(io, own_name, .fromMode(0o700));
    return own;
}

pub fn diskMounts(gpa: std.mem.Allocator, io: Io) ![][]u8 {
    var file = try Dir.cwd().openFile(io, "/proc/self/mountinfo", .{});
    defer file.close(io);
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(gpa);
    var chunk: [4096]u8 = undefined;
    while (raw.items.len < 1 << 20) {
        const n = file.readStreaming(io, &.{&chunk}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        if (n == 0) break;
        try raw.appendSlice(gpa, chunk[0..n]);
    }
    const text = raw.items;
    var list: std.ArrayList([]u8) = .empty;
    errdefer {
        for (list.items) |m| gpa.free(m);
        list.deinit(gpa);
    }
    const disk_types = [_][]const u8{ "ext2", "ext3", "ext4", "btrfs", "xfs", "vfat", "exfat", "ntfs", "ntfs3", "fuseblk", "f2fs" };
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const sep = std.mem.indexOf(u8, line, " - ") orelse continue;
        var head = std.mem.tokenizeScalar(u8, line[0..sep], ' ');
        var i: usize = 0;
        var mount_point: []const u8 = "";
        while (head.next()) |field| : (i += 1) {
            if (i == 4) mount_point = field;
        }
        var tail = std.mem.tokenizeScalar(u8, line[sep + 3 ..], ' ');
        const fstype = tail.next() orelse continue;
        var is_disk = false;
        for (disk_types) |t| {
            if (std.mem.eql(u8, t, fstype)) is_disk = true;
        }
        if (!is_disk or mount_point.len == 0) continue;
        const decoded = try unescapeMount(gpa, mount_point);
        try list.append(gpa, decoded);
    }
    return list.toOwnedSlice(gpa);
}

fn unescapeMount(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\\' and i + 3 < text.len) {
            if (std.fmt.parseInt(u8, text[i + 1 .. i + 4], 8)) |b| {
                try out.append(gpa, b);
                i += 3;
                continue;
            } else |_| {}
        }
        try out.append(gpa, text[i]);
    }
    return out.toOwnedSlice(gpa);
}

const testing = std.testing;

fn writeTestFile(dir: Dir, name: []const u8, data: []const u8) !void {
    try dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
}

fn readTestFile(dir: Dir, name: []const u8) ![]u8 {
    return dir.readFileAlloc(testing.io, name, testing.allocator, .limited(1 << 16));
}

test "名前の確かめ" {
    try testing.expect(validName("メモ.txt"));
    try testing.expect(!validName(""));
    try testing.expect(!validName(".."));
    try testing.expect(!validName("a/b"));
}

test "新しいフォルダと名前の変更" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try makeFolder(testing.io, tmp.dir, "新しいフォルダ");
    try testing.expectError(error.AlreadyExists, makeFolder(testing.io, tmp.dir, "新しいフォルダ"));
    try writeTestFile(tmp.dir, "a.txt", "A");
    try testing.expectError(error.AlreadyExists, renameEntry(testing.io, tmp.dir, "a.txt", "新しいフォルダ"));
    try renameEntry(testing.io, tmp.dir, "a.txt", "b.txt");
    try testing.expect(!exists(testing.io, tmp.dir, "a.txt"));
    const data = try readTestFile(tmp.dir, "b.txt");
    defer testing.allocator.free(data);
    try testing.expectEqualStrings("A", data);
}

test "同じ場所に貼るとコピーの名前が付く" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTestFile(tmp.dir, "写真.png", "x");
    const n1 = try copyInto(testing.allocator, testing.io, tmp.dir, "写真.png", tmp.dir, false, null);
    defer testing.allocator.free(n1);
    try testing.expectEqualStrings("写真 (コピー).png", n1);
    const n2 = try copyInto(testing.allocator, testing.io, tmp.dir, "写真.png", tmp.dir, false, null);
    defer testing.allocator.free(n2);
    try testing.expectEqualStrings("写真 (コピー 2).png", n2);
}

test "フォルダを中身ごとコピーと移動" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "src/sub");
    try writeTestFile(tmp.dir, "src/sub/f.txt", "中身");
    try tmp.dir.symLink(testing.io, "sub/f.txt", "src/link", .{});
    try tmp.dir.createDir(testing.io, "dst", .default_dir);
    var src = try tmp.dir.openDir(testing.io, ".", .{});
    defer src.close(testing.io);
    var dst = try tmp.dir.openDir(testing.io, "dst", .{});
    defer dst.close(testing.io);

    const copied = try copyInto(testing.allocator, testing.io, src, "src", dst, true, null);
    defer testing.allocator.free(copied);
    const data = try readTestFile(dst, "src/sub/f.txt");
    defer testing.allocator.free(data);
    try testing.expectEqualStrings("中身", data);
    var buf: [64]u8 = undefined;
    const n = try dst.readLink(testing.io, "src/link", &buf);
    try testing.expectEqualStrings("sub/f.txt", buf[0..n]);

    const moved = try moveInto(testing.allocator, testing.io, src, "src", dst, true, null);
    defer testing.allocator.free(moved);
    try testing.expectEqualStrings("src (コピー)", moved);
    try testing.expect(!exists(testing.io, tmp.dir, "src"));
}

test "中に入れようとしているかの判定" {
    try testing.expect(isInside("/home/a", "/home/a/b"));
    try testing.expect(isInside("/home/a", "/home/a"));
    try testing.expect(!isInside("/home/a", "/home/ab"));
}

test "ゴミ箱に入れる" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTestFile(tmp.dir, "メモ 1.txt", "x");
    try writeTestFile(tmp.dir, "other", "y");
    try tmp.dir.createDir(testing.io, "Trash", .default_dir);
    var trash_dir = try tmp.dir.openDir(testing.io, "Trash", .{});
    defer trash_dir.close(testing.io);

    try trash(testing.allocator, testing.io, tmp.dir, "/home/u", "メモ 1.txt", trash_dir, null, "2026-12-08T13:00:00");
    try testing.expect(!exists(testing.io, tmp.dir, "メモ 1.txt"));
    try testing.expect(exists(testing.io, trash_dir, "files/メモ 1.txt"));
    const info = try readTestFile(trash_dir, "info/メモ 1.txt.trashinfo");
    defer testing.allocator.free(info);
    try testing.expectEqualStrings("[Trash Info]\nPath=/home/u/%E3%83%A1%E3%83%A2%201.txt\nDeletionDate=2026-12-08T13:00:00\n", info);

    try writeTestFile(tmp.dir, "メモ 1.txt", "z");
    try trash(testing.allocator, testing.io, tmp.dir, "/home/u", "メモ 1.txt", trash_dir, null, "2026-12-08T13:00:01");
    try testing.expect(exists(testing.io, trash_dir, "files/メモ 1.txt.2"));
    try testing.expect(exists(testing.io, trash_dir, "info/メモ 1.txt.2.trashinfo"));
}

test "ゴミ箱の一覧と元に戻す・完全に消す" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const gpa = testing.allocator;
    const base = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    defer gpa.free(base);
    try tmp.dir.createDirPath(testing.io, "home/sub");
    try writeTestFile(tmp.dir, "home/sub/メモ 1.txt", "x");
    try writeTestFile(tmp.dir, "home/b.txt", "y");
    try tmp.dir.createDir(testing.io, "Trash", .default_dir);
    var trash_dir = try tmp.dir.openDir(testing.io, "Trash", .{});
    defer trash_dir.close(testing.io);
    var sub = try tmp.dir.openDir(testing.io, "home/sub", .{});
    defer sub.close(testing.io);
    var home = try tmp.dir.openDir(testing.io, "home", .{});
    defer home.close(testing.io);
    const sub_path = try std.fmt.allocPrint(gpa, "{s}/home/sub", .{base});
    defer gpa.free(sub_path);
    const home_path = try std.fmt.allocPrint(gpa, "{s}/home", .{base});
    defer gpa.free(home_path);

    try trash(gpa, testing.io, sub, sub_path, "メモ 1.txt", trash_dir, null, "2026-12-08T10:00:00");
    try trash(gpa, testing.io, home, home_path, "b.txt", trash_dir, null, "2026-12-08T11:00:00");
    try tmp.dir.deleteDir(testing.io, "home/sub");

    const items = try listTrash(gpa, testing.io, trash_dir, null);
    defer {
        for (items) |item| item.deinit(gpa);
        gpa.free(items);
    }
    try testing.expectEqual(@as(usize, 2), items.len);
    try testing.expectEqualStrings("b.txt", items[0].name);
    try testing.expectEqualStrings("メモ 1.txt", items[1].name);
    try testing.expect(std.mem.endsWith(u8, items[1].orig_path, "/home/sub/メモ 1.txt"));

    try restore(gpa, testing.io, trash_dir, items[1].name, items[1].orig_path);
    const data = try readTestFile(tmp.dir, "home/sub/メモ 1.txt");
    defer gpa.free(data);
    try testing.expectEqualStrings("x", data);
    try testing.expect(!exists(testing.io, trash_dir, "info/メモ 1.txt.trashinfo"));

    try writeTestFile(tmp.dir, "home/b.txt", "new");
    try testing.expectError(error.AlreadyExists, restore(gpa, testing.io, trash_dir, items[0].name, items[0].orig_path));
    try deleteForever(gpa, testing.io, trash_dir, items[0].name);
    try testing.expect(!exists(testing.io, trash_dir, "files/b.txt"));
    try testing.expect(!exists(testing.io, trash_dir, "info/b.txt.trashinfo"));
}

test "コピーの進み具合を数える" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "a/b");
    try writeTestFile(tmp.dir, "a/one", "12345");
    try writeTestFile(tmp.dir, "a/b/two", "678");
    try testing.expectEqual(@as(u64, 8), try measure(testing.io, tmp.dir, "a", 0));
    var progress: Progress = .{};
    const name = try copyInto(testing.allocator, testing.io, tmp.dir, "a", tmp.dir, true, &progress);
    defer testing.allocator.free(name);
    try testing.expectEqual(@as(u64, 8), progress.done.load(.monotonic));

    var stopped: Progress = .{};
    stopped.cancel.store(true, .monotonic);
    try testing.expectError(error.Canceled, copyInto(testing.allocator, testing.io, tmp.dir, "a", tmp.dir, true, &stopped));
    try testing.expect(!exists(testing.io, tmp.dir, "a (コピー 2)"));
}

test "コピーは元の更新日時を引き継ぐ" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTestFile(tmp.dir, "a.txt", "x");
    const old: Io.Timestamp = .fromNanoseconds(1_600_000_000 * std.time.ns_per_s);
    try tmp.dir.setTimestamps(testing.io, "a.txt", .{ .modify_timestamp = .{ .new = old } });
    const n = try copyInto(testing.allocator, testing.io, tmp.dir, "a.txt", tmp.dir, false, null);
    defer testing.allocator.free(n);
    const st = try tmp.dir.statFile(testing.io, n, .{});
    try testing.expectEqual(old.toSeconds(), st.mtime.toSeconds());
}

test "ドライブのゴミ箱は元の場所をドライブからの相対で書く" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeTestFile(tmp.dir, "a.txt", "x");
    try tmp.dir.createDirPath(testing.io, ".Trash-1000");
    var trash_dir = try tmp.dir.openDir(testing.io, ".Trash-1000", .{});
    defer trash_dir.close(testing.io);
    try trash(gpa, testing.io, tmp.dir, "/run/media/u/USB/写真", "a.txt", trash_dir, "/run/media/u/USB", "2026-12-08T10:00:00");
    const info = try trash_dir.readFileAlloc(testing.io, "info/a.txt.trashinfo", gpa, .limited(1 << 16));
    defer gpa.free(info);
    try testing.expect(std.mem.indexOf(u8, info, "Path=%E5%86%99%E7%9C%9F/a.txt\n") != null);
    const items = try listTrash(gpa, testing.io, trash_dir, "/run/media/u/USB");
    defer {
        for (items) |item| item.deinit(gpa);
        gpa.free(items);
    }
    try testing.expectEqualStrings("/run/media/u/USB/写真/a.txt", items[0].orig_path);
}

test "新しいファイル" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try makeFile(testing.io, tmp.dir, "a.txt");
    try testing.expect(exists(testing.io, tmp.dir, "a.txt"));
    try testing.expectError(error.AlreadyExists, makeFile(testing.io, tmp.dir, "a.txt"));
    try testing.expectError(error.BadName, makeFile(testing.io, tmp.dir, "a/b"));
}

test "フォルダの中身を数える" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "top/sub/deep");
    try writeTestFile(tmp.dir, "top/a.txt", "12345");
    try writeTestFile(tmp.dir, "top/sub/b.txt", "123");
    try tmp.dir.symLink(testing.io, "a.txt", "top/link", .{});
    var t: Tally = .{};
    try tally(testing.io, tmp.dir, "top", 0, &t);
    try testing.expectEqual(@as(u64, 8), t.bytes.load(.monotonic));
    try testing.expectEqual(@as(u64, 3), t.files.load(.monotonic));
    try testing.expectEqual(@as(u64, 2), t.dirs.load(.monotonic));

    var f: Tally = .{};
    try tally(testing.io, tmp.dir, "top/a.txt", 0, &f);
    try testing.expectEqual(@as(u64, 5), f.bytes.load(.monotonic));
    try testing.expectEqual(@as(u64, 0), f.files.load(.monotonic));

    var stopped: Tally = .{};
    stopped.cancel.store(true, .monotonic);
    try testing.expectError(error.Canceled, tally(testing.io, tmp.dir, "top", 0, &stopped));
}

test "持ち主の名前と権限の文字" {
    const passwd = "root:x:0:0::/root:/bin/bash\nshiro:x:1000:1000::/home/shiro:/bin/bash\n";
    try testing.expectEqualStrings("shiro", ownerName(passwd, 1000).?);
    try testing.expectEqualStrings("root", ownerName(passwd, 0).?);
    try testing.expect(ownerName(passwd, 5) == null);
    try testing.expectEqualStrings("読み書きできる", accessText(0o644, 6));
    try testing.expectEqualStrings("読むだけ", accessText(0o644, 3));
    try testing.expectEqualStrings("できない", accessText(0o640, 0));
}

test "mountinfo を読める" {
    const mounts = try diskMounts(testing.allocator, testing.io);
    defer {
        for (mounts) |m| testing.allocator.free(m);
        testing.allocator.free(mounts);
    }
    try testing.expect(mounts.len > 0);
}

test "mountinfo の空白の書き方を戻す" {
    const out = try unescapeMount(testing.allocator, "/run/media/u/MY\\040USB");
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("/run/media/u/MY USB", out);
}

pub fn naturalLess(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (std.ascii.isDigit(a[i]) and std.ascii.isDigit(b[j])) {
            const si = i;
            const sj = j;
            while (i < a.len and std.ascii.isDigit(a[i])) i += 1;
            while (j < b.len and std.ascii.isDigit(b[j])) j += 1;
            const na = std.mem.trimStart(u8, a[si..i], "0");
            const nb = std.mem.trimStart(u8, b[sj..j], "0");
            if (na.len != nb.len) return na.len < nb.len;
            switch (std.mem.order(u8, na, nb)) {
                .lt => return true,
                .gt => return false,
                .eq => {},
            }
            continue;
        }
        const ca = std.ascii.toLower(a[i]);
        const cb = std.ascii.toLower(b[j]);
        if (ca != cb) return ca < cb;
        i += 1;
        j += 1;
    }
    if (a.len - i != b.len - j) return a.len - i < b.len - j;
    return std.mem.lessThan(u8, a, b);
}

test naturalLess {
    try std.testing.expect(naturalLess("file2.txt", "file10.txt"));
    try std.testing.expect(!naturalLess("file10.txt", "file2.txt"));
    try std.testing.expect(naturalLess("a", "B"));
    try std.testing.expect(naturalLess("x02", "x3"));
    try std.testing.expect(naturalLess("abc", "abcd"));
    try std.testing.expect(naturalLess("File", "file"));
    try std.testing.expect(!naturalLess("file", "file"));
}
