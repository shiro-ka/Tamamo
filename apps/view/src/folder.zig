const std = @import("std");
const Io = std.Io;

const kinds = [_][2][]const u8{
    .{ ".png", "image/png" },      .{ ".jpg", "image/jpeg" },    .{ ".jpeg", "image/jpeg" }, .{ ".webp", "image/webp" },
    .{ ".gif", "image/gif" },      .{ ".avif", "image/avif" },   .{ ".heic", "image/heic" }, .{ ".heif", "image/heif" },
    .{ ".jxl", "image/jxl" },      .{ ".svg", "image/svg+xml" }, .{ ".bmp", "image/bmp" },   .{ ".tif", "image/tiff" },
    .{ ".tiff", "image/tiff" },    .{ ".ico", "image/x-icon" },  .{ ".apng", "image/apng" }, .{ ".qoi", "image/qoi" },
};

fn kindOf(name: []const u8) ?[]const u8 {
    const ext = std.fs.path.extension(name);
    for (kinds) |x| if (std.ascii.eqlIgnoreCase(ext, x[0])) return x[1];
    return null;
}

pub fn isPdf(io: Io, path: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".pdf")) return true;
    var file = Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    defer file.close(io);
    var head: [5]u8 = undefined;
    const rc = std.os.linux.read(file.handle, &head, head.len);
    return rc == head.len and std.mem.eql(u8, &head, "%PDF-");
}

pub fn absolute(gpa: std.mem.Allocator, io: Io, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) return std.fs.path.resolve(gpa, &.{path});
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try std.process.currentPath(io, &buf);
    return std.fs.path.resolve(gpa, &.{ buf[0..n], path });
}

pub const List = struct {
    names: std.ArrayList([]u8) = .empty,

    pub fn load(self: *List, gpa: std.mem.Allocator, io: Io, path: []const u8) !void {
        const dir_path = std.fs.path.dirname(path) orelse "/";
        for (self.names.items) |n| gpa.free(n);
        self.names.clearRetainingCapacity();
        if (kindOf(path) == null) return;
        var dir = try Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |e| {
            if (e.kind == .directory or e.name[0] == '.' or kindOf(e.name) == null) continue;
            const full = try std.fs.path.join(gpa, &.{ dir_path, e.name });
            errdefer gpa.free(full);
            try self.names.append(gpa, full);
        }
        std.mem.sort([]u8, self.names.items, {}, struct {
            fn less(_: void, a: []u8, b: []u8) bool {
                return naturalLess(a, b);
            }
        }.less);
    }

    pub fn clear(self: *List, gpa: std.mem.Allocator) void {
        for (self.names.items) |n| gpa.free(n);
        self.names.deinit(gpa);
        self.names = .empty;
    }

    pub fn placeOf(self: *const List, path: []const u8) usize {
        for (self.names.items, 0..) |n, i| if (!naturalLess(n, path)) return i;
        return self.names.items.len;
    }

    pub fn beside(self: *const List, path: []const u8, d: i32) ?[]const u8 {
        if (self.names.items.len == 0) return null;
        const at: i64 = @intCast(self.placeOf(path));
        const last: i64 = @as(i64, @intCast(self.names.items.len)) - 1;
        const listed = at <= last and std.mem.eql(u8, self.names.items[@intCast(at)], path);
        const next = self.names.items[@intCast(std.math.clamp(if (listed or d < 0) at + d else at + d - 1, 0, last))];
        return if (std.mem.eql(u8, next, path)) null else next;
    }
};

pub fn copyImage(io: Io, path: []const u8) !void {
    const mime = kindOf(path) orelse return error.UnknownKind;
    var child = try std.process.spawn(io, .{ .argv = &.{ "sh", "-c", "exec wl-copy -t \"$1\" <\"$2\"", "sh", mime, path }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) return error.CopyFailed;
}

fn naturalLess(a: []const u8, b: []const u8) bool {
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
    try std.testing.expect(naturalLess("p2.jpg", "p10.jpg"));
    try std.testing.expect(!naturalLess("p10.jpg", "p2.jpg"));
}

test "a file that is not listed still has neighbours" {
    const t = std.testing;
    var list: List = .{};
    defer list.names.deinit(t.allocator);
    for ([_][]const u8{ "/a/1.png", "/a/3.png", "/a/10.png" }) |n| try list.names.append(t.allocator, @constCast(n));
    try t.expectEqualStrings("/a/3.png", list.beside("/a/2.png", 1).?);
    try t.expectEqualStrings("/a/1.png", list.beside("/a/2.png", -1).?);
    try t.expectEqualStrings("/a/10.png", list.beside("/a/2.png", 1_000_000).?);
    try t.expectEqualStrings("/a/10.png", list.beside("/a/20.png", -1).?);
    try t.expectEqualStrings("/a/10.png", list.beside("/a/3.png", 1).?);
    try t.expectEqual(null, list.beside("/a/1.png", -1));
    try t.expectEqual(null, list.beside("/a/10.png", 1));
}
