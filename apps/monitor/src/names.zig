const std = @import("std");
const proc = @import("proc.zig");

var known: std.StringHashMapUnmanaged([]const u8) = .empty;

fn nameIn(text: []const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    var on = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const l = std.mem.trim(u8, raw, " \r");
        if (l.len > 0 and l[0] == '[') {
            on = std.mem.eql(u8, l, "[Desktop Entry]");
            continue;
        }
        if (!on) continue;
        if (std.mem.startsWith(u8, l, "Name[ja]=")) return l["Name[ja]=".len..];
        if (std.mem.startsWith(u8, l, "Name=")) best = l["Name=".len..];
    }
    return best;
}

pub fn of(gpa: std.mem.Allocator, id: []const u8) []const u8 {
    if (known.get(id)) |n| return n;
    const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "/";
    var found: []const u8 = id;
    var path: [250]u8 = undefined;
    var buf: [1 << 15]u8 = undefined;
    for ([_][]const u8{ "/.local/share/applications", "/.local/share/flatpak/exports/share/applications" }) |d| {
        const p = std.fmt.bufPrint(&path, "{s}{s}/{s}.desktop", .{ home, d, id }) catch continue;
        if (nameIn(proc.read(p, &buf) orelse continue)) |n| found = n;
    }
    if (found.ptr == id.ptr) for ([_][]const u8{ "/var/lib/flatpak/exports/share/applications", "/usr/share/applications" }) |d| {
        const p = std.fmt.bufPrint(&path, "{s}/{s}.desktop", .{ d, id }) catch continue;
        if (nameIn(proc.read(p, &buf) orelse continue)) |n| {
            found = n;
            break;
        }
    };
    const key = gpa.dupe(u8, id) catch return id;
    const value = gpa.dupe(u8, if (std.unicode.utf8ValidateSlice(found)) found else id) catch return id;
    known.put(gpa, key, value) catch return id;
    return value;
}

test "names" {
    try std.testing.expectEqualStrings("設定", nameIn("[Desktop Entry]\nName=Settings\nName[ja]=設定\n[Desktop Action x]\nName=No\n").?);
}
