const std = @import("std");
const entry = @import("tamamo_entry");
const proc = @import("proc.zig");

var known: std.StringHashMapUnmanaged([]const u8) = .empty;

pub fn of(gpa: std.mem.Allocator, id: []const u8) []const u8 {
    if (known.get(id)) |n| return n;
    const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "/";
    var path: [250]u8 = undefined;
    var buf: [1 << 15]u8 = undefined;
    const found = for (entry.folders) |folder| {
        const text = proc.read(entry.pathOf(&path, home, folder, id) orelse continue, &buf) orelse continue;
        const name = entry.parse(text, .current()).name;
        if (name.len > 0 and std.unicode.utf8ValidateSlice(name)) break name;
    } else id;
    const key = gpa.dupe(u8, id) catch return id;
    const value = gpa.dupe(u8, found) catch return id;
    known.put(gpa, key, value) catch return id;
    return value;
}
