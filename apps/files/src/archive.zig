const std = @import("std");
const fileops = @import("fileops.zig");
const transfer = @import("transfer.zig");
const linux = std.os.linux;
const Io = std.Io;

const tar_exts = [_][]const u8{ ".tar", ".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2", ".tgz", ".txz", ".tzst", ".tbz2", ".tbz" };
const pack_exts = [_][]const u8{ ".zip", ".7z", ".tar", ".tar.gz", ".tar.xz", ".tar.zst", ".tar.bz2", ".tgz", ".txz", ".tzst" };
const other_exts = [_][]const u8{ ".zip", ".7z", ".rar", ".lzh", ".lha", ".cab", ".gz", ".xz", ".bz2", ".zst", ".cbz", ".cbr" };

fn endOf(name: []const u8, exts: []const []const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    for (exts) |ext| {
        if (name.len <= ext.len or !std.ascii.eqlIgnoreCase(name[name.len - ext.len ..], ext)) continue;
        if (best == null or ext.len > best.?.len) best = ext;
    }
    return best;
}

pub fn isArchive(name: []const u8) bool {
    return endOf(name, &tar_exts) != null or endOf(name, &other_exts) != null;
}

pub fn canPack(name: []const u8) bool {
    return endOf(name, &pack_exts) != null;
}

pub fn stem(name: []const u8) []const u8 {
    const ext = endOf(name, &tar_exts) orelse endOf(name, &other_exts) orelse return name;
    return name[0 .. name.len - ext.len];
}

const Result = struct { code: u8, tail: []const u8 };

const low_room = 64 << 20;

fn roomAt(io: Io, path: []const u8) ?u64 {
    var dir = Io.Dir.cwd().openDir(io, path, .{}) catch return null;
    defer dir.close(io);
    return transfer.freeSpace(dir.handle);
}

fn call(gpa: std.mem.Allocator, io: Io, argv: []const []const u8, cwd: []const u8, progress: *fileops.Progress, out: *std.ArrayList(u8)) !Result {
    var child = std.process.spawn(io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch |err| return if (err == error.FileNotFound) error.NoTool else err;
    errdefer child.kill(io);
    var fds = [_]linux.pollfd{
        .{ .fd = child.stdout.?.handle, .events = linux.POLL.IN, .revents = 0 },
        .{ .fd = child.stderr.?.handle, .events = linux.POLL.IN, .revents = 0 },
    };
    var open: usize = fds.len;
    const room = roomAt(io, cwd);
    var buf: [4096]u8 = undefined;
    while (open > 0) {
        if (progress.cancel.load(.monotonic)) return error.Canceled;
        _ = linux.poll(&fds, fds.len, 200);
        if (room) |before| if (roomAt(io, cwd)) |now| if (now < low_room and before -| now > low_room) return error.NoSpaceLeft;
        for (&fds) |*p| {
            if (p.fd < 0 or p.revents == 0) continue;
            const rc = linux.read(p.fd, &buf, buf.len);
            const n = if (linux.errno(rc) == .SUCCESS) rc else 0;
            if (n == 0) {
                p.fd = -1;
                open -= 1;
                continue;
            }
            try out.appendSlice(gpa, buf[0..n]);
            if (out.items.len > 1 << 16) {
                const keep = out.items.len / 2;
                std.mem.copyForwards(u8, out.items[0..keep], out.items[out.items.len - keep ..]);
                out.shrinkRetainingCapacity(keep);
            }
        }
    }
    const term = try child.wait(io);
    return .{ .code = if (term == .exited) term.exited else 255, .tail = out.items };
}

fn failureOf(tail: []const u8, had_password: bool) anyerror {
    if (std.mem.indexOf(u8, tail, "requires a password") != null) return error.NeedsPassword;
    if (std.mem.indexOf(u8, tail, "wrong password") != null) return error.WrongPassword;
    if (std.mem.indexOf(u8, tail, "No space left") != null) return error.NoSpaceLeft;
    if (had_password and std.mem.indexOf(u8, tail, "Archive parsing failed") != null) return error.WrongPassword;
    return error.BadArchive;
}

fn partFolder(gpa: std.mem.Allocator, io: Io, dir: Io.Dir, base: []const u8) ![]u8 {
    var k: usize = 1;
    while (k < 1000) : (k += 1) {
        const short = transfer.cutName(base, 240);
        const name = if (k == 1) try std.fmt.allocPrint(gpa, "{s}.part", .{short}) else try std.fmt.allocPrint(gpa, "{s}.part{d}", .{ short, k });
        if (dir.createDir(io, name, .default_dir)) |_| return name else |err| {
            gpa.free(name);
            if (err != error.PathAlreadyExists) return err;
        }
    }
    return error.AlreadyExists;
}

pub fn extract(gpa: std.mem.Allocator, io: Io, dir_path: []const u8, name: []const u8, password: ?[]const u8, progress: *fileops.Progress) ![]u8 {
    var dir = try Io.Dir.cwd().openDir(io, dir_path, .{});
    defer dir.close(io);
    const tmp = try partFolder(gpa, io, dir, stem(name));
    defer gpa.free(tmp);
    defer transfer.removeTree(io, dir, tmp) catch {};

    const from = try std.fs.path.join(gpa, &.{ dir_path, name });
    defer gpa.free(from);
    const into = try std.fs.path.join(gpa, &.{ dir_path, tmp });
    defer gpa.free(into);
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, &.{ "env", "LC_ALL=C.UTF-8" });
    if (endOf(name, &tar_exts) != null) {
        try argv.appendSlice(gpa, &.{ "tar", "-xf", from });
    } else if (endOf(name, &.{".zst"}) != null) {
        try argv.appendSlice(gpa, &.{ "7z", "x", "-y", "-bd", from });
    } else {
        try argv.appendSlice(gpa, &.{ "unar", "-D", "-f" });
        if (password) |p| try argv.appendSlice(gpa, &.{ "-p", p });
        try argv.appendSlice(gpa, &.{ "-o", into, from });
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const r = try call(gpa, io, argv.items, into, progress, &out);
    if (r.code == 127) return error.NoTool;
    if (r.code != 0) return failureOf(r.tail, password != null);

    var inside = try dir.openDir(io, tmp, .{ .iterate = true });
    defer inside.close(io);
    var only: ?[]u8 = null;
    defer if (only) |o| gpa.free(o);
    var only_dir = false;
    var count: usize = 0;
    var it = inside.iterate();
    while (try it.next(io)) |e| {
        count += 1;
        if (count > 1) break;
        only = try gpa.dupe(u8, e.name);
        only_dir = e.kind == .directory;
    }
    if (count == 0) return error.EmptyArchive;
    if (count == 1) return transfer.moveInto(gpa, io, inside, only.?, dir, only_dir, .{});
    while (true) {
        const made = try fileops.freeName(gpa, io, dir, stem(name), true);
        errdefer gpa.free(made);
        transfer.renameNew(io, dir, tmp, dir, made) catch |err| {
            if (err != error.PathAlreadyExists) return err;
            gpa.free(made);
            continue;
        };
        return made;
    }
}

pub fn pack(gpa: std.mem.Allocator, io: Io, dir_path: []const u8, names: []const []const u8, made: []const u8, progress: *fileops.Progress) ![]u8 {
    if (!fileops.validName(made)) return error.BadName;
    const ext = endOf(made, &pack_exts) orelse return error.UnknownFormat;
    var dir = try Io.Dir.cwd().openDir(io, dir_path, .{});
    defer dir.close(io);
    if (fileops.exists(io, dir, made)) return error.AlreadyExists;
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);
    try argv.appendSlice(gpa, &.{ "env", "LC_ALL=C.UTF-8" });
    const tmp = try partFolder(gpa, io, dir, made);
    defer gpa.free(tmp);
    defer transfer.removeTree(io, dir, tmp) catch {};
    const target = try std.fs.path.join(gpa, &.{ dir_path, tmp, made });
    defer gpa.free(target);
    const zip = std.mem.eql(u8, ext, ".zip");
    if (zip or std.mem.eql(u8, ext, ".7z")) {
        try argv.appendSlice(gpa, &.{ "7z", "a", if (zip) "-tzip" else "-t7z", "-bd", "-snl", "-spd", "--", target });
    } else {
        try argv.appendSlice(gpa, &.{ "tar", "-caf", target, "--" });
    }
    try argv.appendSlice(gpa, names);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const r = try call(gpa, io, argv.items, dir_path, progress, &out);
    if (r.code == 127) return error.NoTool;
    if (r.code != 0) return if (std.mem.indexOf(u8, r.tail, "No space left") != null) error.NoSpaceLeft else error.PackFailed;
    var inside = try dir.openDir(io, tmp, .{});
    defer inside.close(io);
    transfer.renameNew(io, inside, made, dir, made) catch |err| return if (err == error.PathAlreadyExists) error.AlreadyExists else err;
    return gpa.dupe(u8, made);
}

test "archive names" {
    try std.testing.expect(isArchive("a.ZIP"));
    try std.testing.expect(isArchive("a.tar.zst"));
    try std.testing.expect(!isArchive("zip"));
    try std.testing.expect(!isArchive(".zip"));
    try std.testing.expectEqualStrings("a.b", stem("a.b.tar.gz"));
    try std.testing.expectEqualStrings("写真", stem("写真.zip"));
    try std.testing.expect(!canPack("a.rar"));
}
