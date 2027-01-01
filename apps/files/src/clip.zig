const std = @import("std");
const testing = std.testing;
const portal = @import("portal.zig");
const fileUri = @import("thumbs.zig").fileUri;
const percentDecode = @import("fileops.zig").percentDecode;

pub const uris = "text/uri-list";
pub const gnome = "x-special/gnome-copied-files";
pub const kde = "application/x-kde-cutselection";
pub const texts = [_][:0]const u8{ "text/plain;charset=utf-8", "text/plain", "UTF8_STRING" };
pub const mark = "application/x-tamamo-clipboard";

pub const Data = struct {
    list: []u8,
    marked: []u8,
    plain: []u8,
    cut: bool,
    grant: ?portal.Grant = null,

    pub fn make(gpa: std.mem.Allocator, dir: []const u8, names: []const []const u8, cut: bool) !Data {
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(gpa);
        var marked: std.ArrayList(u8) = .empty;
        defer marked.deinit(gpa);
        var plain: std.ArrayList(u8) = .empty;
        defer plain.deinit(gpa);
        try marked.appendSlice(gpa, if (cut) "cut" else "copy");
        for (names, 0..) |name, i| {
            const full = try std.fs.path.join(gpa, &.{ dir, name });
            defer gpa.free(full);
            const uri = try fileUri(gpa, full);
            defer gpa.free(uri);
            try list.print(gpa, "{s}\r\n", .{uri});
            try marked.print(gpa, "\n{s}", .{uri});
            try plain.print(gpa, "{s}{s}", .{ if (i == 0) "" else "\n", full });
        }
        const a = try list.toOwnedSlice(gpa);
        errdefer gpa.free(a);
        const b = try marked.toOwnedSlice(gpa);
        errdefer gpa.free(b);
        return .{ .list = a, .marked = b, .plain = try plain.toOwnedSlice(gpa), .cut = cut };
    }

    pub fn get(self: *const Data, mime: []const u8) ?[]const u8 {
        if (std.mem.eql(u8, mime, uris)) return self.list;
        if (std.mem.eql(u8, mime, portal.mime)) return if (self.grant) |*g| g.key() else null;
        if (std.mem.eql(u8, mime, gnome)) return self.marked;
        if (std.mem.eql(u8, mime, kde)) return if (self.cut) "1" else "0";
        for (texts) |t| if (std.mem.eql(u8, mime, t)) return self.plain;
        return null;
    }

    pub fn deinit(self: Data, gpa: std.mem.Allocator) void {
        gpa.free(self.list);
        gpa.free(self.marked);
        gpa.free(self.plain);
        if (self.grant) |*g| g.close();
    }
};

pub fn freePaths(gpa: std.mem.Allocator, paths: [][]u8) void {
    for (paths) |p| gpa.free(p);
    gpa.free(paths);
}

pub fn parse(gpa: std.mem.Allocator, text: []const u8) ![][]u8 {
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |p| gpa.free(p);
        out.deinit(gpa);
    }
    var lines = std.mem.tokenizeAny(u8, text, "\r\n\x00");
    while (lines.next()) |line| {
        const scheme = "file://";
        if (!std.ascii.startsWithIgnoreCase(line, scheme)) continue;
        const rest = line[scheme.len..];
        const slash = std.mem.findScalar(u8, rest, '/') orelse continue;
        if (slash != 0 and !std.mem.eql(u8, rest[0..slash], "localhost")) continue;
        const path = try percentDecode(gpa, rest[slash..]);
        const trimmed = std.mem.trimEnd(u8, path, "/");
        if (trimmed.len == 0 or std.mem.findScalar(u8, path, 0) != null) {
            gpa.free(path);
            continue;
        }
        defer gpa.free(path);
        const own = try gpa.dupe(u8, trimmed);
        errdefer gpa.free(own);
        try out.append(gpa, own);
    }
    return out.toOwnedSlice(gpa);
}

pub fn isCut(from_gnome: ?[]const u8, from_kde: ?[]const u8) bool {
    if (from_kde) |t| if (t.len > 0) return t[0] == '1';
    const t = from_gnome orelse return false;
    return std.mem.eql(u8, std.mem.sliceTo(t, '\n'), "cut");
}

test "what is placed reads back" {
    const gpa = testing.allocator;
    const d = try Data.make(gpa, "/home/a b", &.{ "写真 1%.png", "#x" }, true);
    defer d.deinit(gpa);
    for ([_][]const u8{ uris, gnome }) |mime| {
        const got = try parse(gpa, d.get(mime).?);
        defer freePaths(gpa, got);
        try testing.expectEqual(@as(usize, 2), got.len);
        try testing.expectEqualStrings("/home/a b/写真 1%.png", got[0]);
        try testing.expectEqualStrings("/home/a b/#x", got[1]);
    }
    try testing.expectEqualStrings("/home/a b/写真 1%.png\n/home/a b/#x", d.get("text/plain").?);
    try testing.expect(isCut(d.get(gnome), null));
    try testing.expect(isCut(null, d.get(kde)));
    try testing.expect(d.get("image/png") == null);
}

test "lists from other apps" {
    const gpa = testing.allocator;
    const got = try parse(gpa, "# note\r\nfile://localhost/a/\r\nhttps://example.com/b\r\nfile://other/c\r\nfile:///\r\nfile:///d%00e\r\nfile:///f%20g");
    defer freePaths(gpa, got);
    try testing.expectEqual(@as(usize, 2), got.len);
    try testing.expectEqualStrings("/a", got[0]);
    try testing.expectEqualStrings("/f g", got[1]);
    try testing.expect(!isCut("copy\nfile:///a", "0"));
    try testing.expect(!isCut(null, null));
}
