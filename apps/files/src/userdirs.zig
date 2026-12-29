const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Label = struct {
    path: []const u8,
    name: []const u8,
    rank: usize,
};

const names = [_]struct { key: []const u8, name: []const u8 }{
    .{ .key = "DESKTOP", .name = "デスクトップ" },
    .{ .key = "DOCUMENTS", .name = "ドキュメント" },
    .{ .key = "DOWNLOAD", .name = "ダウンロード" },
    .{ .key = "MUSIC", .name = "音楽" },
    .{ .key = "PICTURES", .name = "画像" },
    .{ .key = "VIDEOS", .name = "ビデオ" },
    .{ .key = "PROJECTS", .name = "プロジェクト" },
    .{ .key = "TEMPLATES", .name = "テンプレート" },
    .{ .key = "PUBLICSHARE", .name = "公開" },
};

pub fn parse(gpa: Allocator, text: []const u8, home: []const u8) ![]Label {
    var labels: std.ArrayList(Label) = .empty;
    errdefer {
        for (labels.items) |label| gpa.free(label.path);
        labels.deinit(gpa);
    }

    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const rest = std.mem.cutPrefix(u8, line, "XDG_") orelse continue;
        const eq = std.mem.findScalar(u8, rest, '=') orelse continue;
        const key = std.mem.cutSuffix(u8, rest[0..eq], "_DIR") orelse continue;
        const rank = lookup(key) orelse continue;

        const quoted = rest[eq + 1 ..];
        if (quoted.len < 2 or quoted[0] != '"' or quoted[quoted.len - 1] != '"') continue;
        const value = quoted[1 .. quoted.len - 1];

        const path = if (std.mem.cutPrefix(u8, value, "$HOME")) |tail| blk: {
            const trimmed = std.mem.trimEnd(u8, tail, "/");
            if (trimmed.len == 0) continue;
            break :blk try std.mem.concat(gpa, u8, &.{ home, trimmed });
        } else if (std.mem.startsWith(u8, value, "/"))
            try gpa.dupe(u8, std.mem.trimEnd(u8, value, "/"))
        else
            continue;
        try labels.append(gpa, .{ .path = path, .name = names[rank].name, .rank = rank });
    }
    return labels.toOwnedSlice(gpa);
}

pub fn lookup(key: []const u8) ?usize {
    for (names, 0..) |entry, i| {
        if (std.mem.eql(u8, entry.key, key)) return i;
    }
    return null;
}

pub fn find(labels: []const Label, path: []const u8) ?Label {
    for (labels) |label| {
        if (std.mem.eql(u8, label.path, path)) return label;
    }
    return null;
}

pub const Root = struct {
    path: []const u8,
    name: []const u8,
};

fn rootOf(roots: []const Root, path: []const u8) ?Root {
    var best: ?Root = null;
    for (roots) |root| {
        const rest = std.mem.cutPrefix(u8, path, root.path) orelse continue;
        if (rest.len > 0 and rest[0] != '/') continue;
        if (best == null or root.path.len > best.?.path.len) best = root;
    }
    return best;
}

pub fn steps(gpa: Allocator, labels: []const Label, roots: []const Root, path: []const u8) ![]Root {
    var out: std.ArrayList(Root) = .empty;
    errdefer out.deinit(gpa);
    const root = rootOf(roots, path);
    try out.append(gpa, root orelse .{ .path = "/", .name = "/" });
    var parts = std.mem.tokenizeScalar(u8, path[if (root) |r| r.path.len else 0..], '/');
    while (parts.next()) |part| {
        const here = path[0 .. @intFromPtr(part.ptr) - @intFromPtr(path.ptr) + part.len];
        try out.append(gpa, .{ .path = here, .name = if (find(labels, here)) |l| l.name else part });
    }
    return out.toOwnedSlice(gpa);
}

pub fn displayPath(gpa: Allocator, labels: []const Label, roots: []const Root, path: []const u8) ![]u8 {
    if (rootOf(roots, path) == null) return gpa.dupe(u8, path);
    const list = try steps(gpa, labels, roots, path);
    defer gpa.free(list);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (list, 0..) |s, i| {
        if (i > 0) try out.appendSlice(gpa, " / ");
        try out.appendSlice(gpa, s.name);
    }
    return out.toOwnedSlice(gpa);
}

test parse {
    const gpa = std.testing.allocator;
    const labels = try parse(gpa,
        \\# This file is written by xdg-user-dirs-update
        \\XDG_DESKTOP_DIR="$HOME/Desktop"
        \\XDG_DOWNLOAD_DIR="$HOME/Downloads"
        \\XDG_TEMPLATES_DIR="$HOME/"
        \\XDG_PICTURES_DIR="$HOME/Pictures/"
        \\XDG_UNKNOWN_DIR="$HOME/Unknown"
        \\XDG_MUSIC_DIR="/mnt/music"
        \\
    , "/home/tester");
    defer {
        for (labels) |label| gpa.free(label.path);
        gpa.free(labels);
    }
    try std.testing.expectEqual(4, labels.len);
    try std.testing.expectEqualStrings("音楽", find(labels, "/mnt/music").?.name);
    try std.testing.expectEqualStrings("ダウンロード", find(labels, "/home/tester/Downloads").?.name);
    try std.testing.expectEqualStrings("画像", find(labels, "/home/tester/Pictures").?.name);
    try std.testing.expect(find(labels, "/home/tester/Desktop").?.rank < find(labels, "/home/tester/Downloads").?.rank);
    try std.testing.expectEqual(null, find(labels, "/home/tester"));
}

test displayPath {
    const gpa = std.testing.allocator;
    const labels = [_]Label{.{ .path = "/home/tester/Downloads", .name = "ダウンロード", .rank = 2 }};
    const cases = [_]struct { path: []const u8, want: []const u8 }{
        .{ .path = "/home/tester", .want = "ホーム" },
        .{ .path = "/home/tester/Downloads", .want = "ホーム / ダウンロード" },
        .{ .path = "/home/tester/Downloads/zig", .want = "ホーム / ダウンロード / zig" },
        .{ .path = "/home/tester/App", .want = "ホーム / App" },
        .{ .path = "/home/testerx", .want = "/home/testerx" },
        .{ .path = "/usr/share", .want = "/usr/share" },
        .{ .path = "/run/media/tester/USB", .want = "USB" },
        .{ .path = "/run/media/tester/USB/写真", .want = "USB / 写真" },
        .{ .path = "/run/media/tester/USB2", .want = "/run/media/tester/USB2" },
        .{ .path = "/home/tester/mnt/in", .want = "中 / in" },
    };
    const roots = [_]Root{
        .{ .path = "/home/tester", .name = "ホーム" },
        .{ .path = "/run/media/tester/USB", .name = "USB" },
        .{ .path = "/home/tester/mnt", .name = "中" },
    };
    for (cases) |case| {
        const got = try displayPath(gpa, &labels, &roots, case.path);
        defer gpa.free(got);
        try std.testing.expectEqualStrings(case.want, got);
    }
}

test steps {
    const gpa = std.testing.allocator;
    const labels = [_]Label{.{ .path = "/home/tester/Pictures", .name = "画像", .rank = 4 }};
    const roots = [_]Root{.{ .path = "/home/tester", .name = "ホーム" }};
    const cases = [_]struct { path: []const u8, want: []const Root }{
        .{ .path = "/home/tester", .want = &.{.{ .path = "/home/tester", .name = "ホーム" }} },
        .{ .path = "/home/tester/Pictures/2026", .want = &.{ .{ .path = "/home/tester", .name = "ホーム" }, .{ .path = "/home/tester/Pictures", .name = "画像" }, .{ .path = "/home/tester/Pictures/2026", .name = "2026" } } },
        .{ .path = "/usr/share", .want = &.{ .{ .path = "/", .name = "/" }, .{ .path = "/usr", .name = "usr" }, .{ .path = "/usr/share", .name = "share" } } },
        .{ .path = "/", .want = &.{.{ .path = "/", .name = "/" }} },
    };
    for (cases) |case| {
        const got = try steps(gpa, &labels, &roots, case.path);
        defer gpa.free(got);
        try std.testing.expectEqual(case.want.len, got.len);
        for (case.want, got) |w, g| {
            try std.testing.expectEqualStrings(w.path, g.path);
            try std.testing.expectEqualStrings(w.name, g.name);
        }
    }
}
