const std = @import("std");

const launchers = [_][]const u8{ "steam", "steamwebhelper", "com.valvesoftware.Steam" };

pub fn slurp(gpa: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, path: []const u8) ?[]u8 {
    if ((dir.statFile(io, path, .{}) catch return null).kind != .file) return null;
    const f = dir.openFile(io, path, .{}) catch return null;
    defer f.close(io);
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    var chunk: [4096]u8 = undefined;
    while (all.items.len < 1 << 20) {
        const n = std.os.linux.read(f.handle, &chunk, chunk.len);
        if (std.os.linux.errno(n) != .SUCCESS) return null;
        if (n == 0) break;
        all.appendSlice(gpa, chunk[0..n]) catch return null;
    }
    return all.toOwnedSlice(gpa) catch null;
}

pub fn check(gpa: std.mem.Allocator, io: std.Io, app_id: []const u8, pid: i32) bool {
    if (isLauncher(app_id)) return false;
    if (namedLikeGame(app_id)) return true;
    if (pid > 0) {
        var path: [48]u8 = undefined;
        const root = std.Io.Dir.cwd();
        if (slurp(gpa, io, root, std.fmt.bufPrint(&path, "/proc/{d}/environ", .{pid}) catch return false)) |env| {
            defer gpa.free(env);
            if (startedBySteam(env)) return true;
        }
        if (slurp(gpa, io, root, std.fmt.bufPrint(&path, "/proc/{d}/cgroup", .{pid}) catch return false)) |group| {
            defer gpa.free(group);
            if (flatpakOf(group)) |id| if (!isLauncher(id) and listedAsGame(gpa, io, id)) return true;
        }
    }
    return listedAsGame(gpa, io, app_id);
}

fn isLauncher(id: []const u8) bool {
    for (launchers) |l| if (std.ascii.eqlIgnoreCase(id, l)) return true;
    return false;
}

fn namedLikeGame(app_id: []const u8) bool {
    return std.mem.startsWith(u8, app_id, "steam_app_") or std.ascii.eqlIgnoreCase(app_id, "gamescope") or std.ascii.endsWithIgnoreCase(app_id, ".exe");
}

fn startedBySteam(env: []const u8) bool {
    var it = std.mem.splitScalar(u8, env, 0);
    while (it.next()) |line| for ([_][]const u8{ "SteamAppId=", "SteamGameId=" }) |key| {
        if (!std.mem.startsWith(u8, line, key)) continue;
        const id = line[key.len..];
        if (id.len > 0 and !std.mem.eql(u8, id, "0")) return true;
    };
    return false;
}

fn flatpakOf(group: []const u8) ?[]const u8 {
    const key = "app-flatpak-";
    const from = (std.mem.findLast(u8, group, key) orelse return null) + key.len;
    const end = std.mem.findPos(u8, group, from, ".scope") orelse return null;
    const dash = std.mem.findScalarLast(u8, group[from..end], '-') orelse return null;
    return group[from..][0..dash];
}

fn listedAsGame(gpa: std.mem.Allocator, io: std.Io, id: []const u8) bool {
    if (id.len == 0 or std.mem.findScalar(u8, id, '/') != null) return false;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (std.c.getenv("XDG_DATA_HOME")) |home| {
        if (inEntry(gpa, io, std.fmt.bufPrint(&buf, "{s}/applications/{s}.desktop", .{ home, id }) catch return false)) |is| return is;
    } else if (std.c.getenv("HOME")) |home| {
        if (inEntry(gpa, io, std.fmt.bufPrint(&buf, "{s}/.local/share/applications/{s}.desktop", .{ home, id }) catch return false)) |is| return is;
    }
    const dirs = if (std.c.getenv("XDG_DATA_DIRS")) |d| std.mem.span(d) else "/usr/local/share:/usr/share";
    var it = std.mem.tokenizeScalar(u8, dirs, ':');
    while (it.next()) |dir| {
        if (inEntry(gpa, io, std.fmt.bufPrint(&buf, "{s}/applications/{s}.desktop", .{ dir, id }) catch return false)) |is| return is;
    }
    return false;
}

fn inEntry(gpa: std.mem.Allocator, io: std.Io, path: []const u8) ?bool {
    const text = slurp(gpa, io, std.Io.Dir.cwd(), path) orelse return null;
    defer gpa.free(text);
    return hasGame(text);
}

fn hasGame(entry: []const u8) bool {
    var lines = std.mem.splitScalar(u8, entry, '\n');
    while (lines.next()) |line| {
        const key = "Categories=";
        if (!std.mem.startsWith(u8, line, key)) continue;
        var it = std.mem.tokenizeAny(u8, line[key.len..], "; \r");
        while (it.next()) |c| if (std.mem.eql(u8, c, "Game")) return true;
        return false;
    }
    return false;
}

test "names that only games have" {
    for ([_][]const u8{ "steam_app_1366800", "steam_app_default", "gamescope", "infalsus.exe", "Setup.EXE" }) |id| try std.testing.expect(namedLikeGame(id));
    for ([_][]const u8{ "", "steam", "mpv", "one.ablaze.floorp", "exe", "org.kde.konsole" }) |id| try std.testing.expect(!namedLikeGame(id));
}

test "what steam starts carries its number" {
    try std.testing.expect(startedBySteam("HOME=/a\x00SteamAppId=2868840\x00"));
    try std.testing.expect(startedBySteam("SteamGameId=1\x00"));
    try std.testing.expect(!startedBySteam("HOME=/a\x00SteamAppId=0\x00SteamGameId=\x00MySteamAppId=3\x00"));
}

test "the flatpak a process belongs to" {
    try std.testing.expectEqualStrings("org.prismlauncher.PrismLauncher", flatpakOf("0::/user.slice/app.slice/app-flatpak-org.prismlauncher.PrismLauncher-1234.scope\n").?);
    try std.testing.expectEqual(null, flatpakOf("0::/user.slice/app.slice/app-river-1.scope\n"));
}

test "the kind written in the desktop file" {
    try std.testing.expect(hasGame("[Desktop Entry]\nName=a\nCategories=Game;ArcadeGame;\n"));
    try std.testing.expect(!hasGame("Categories=ArcadeGames;Network;\n"));
    try std.testing.expect(!hasGame("Name=Game\n"));
}
