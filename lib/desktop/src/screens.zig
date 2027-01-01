const std = @import("std");
const config = @import("tamamo_config");

pub const file = "screens.zon";

pub const Turn = enum { normal, @"90", @"180", @"270" };

pub const Saved = struct {
    name: []const u8,
    about: []const u8 = "",
    on: bool = true,
    width: i32 = 0,
    height: i32 = 0,
    hz: f64 = 0,
    x: i32 = 0,
    y: i32 = 0,
    scale: f64 = 1,
    turn: Turn = .normal,
    vrr: bool = false,
};

pub const File = struct {
    main: []const u8 = "",
    screens: []const Saved = &.{},
};

pub fn load(a: std.mem.Allocator, io: std.Io) File {
    return config.load(File, a, io, file);
}

pub fn save(a: std.mem.Allocator, io: std.Io, all: File) !void {
    return config.save(File, a, io, file, all);
}

fn withoutPort(name: []const u8) []const u8 {
    if (!std.mem.endsWith(u8, name, ")")) return name;
    const at = std.mem.findLast(u8, name, " (") orelse return name;
    return name[0..at];
}

pub fn find(want: []const u8, names: []const []const u8) ?usize {
    if (want.len == 0) return null;
    for (names, 0..) |n, i| if (std.mem.eql(u8, n, want)) return i;
    for (names, 0..) |n, i| if (std.mem.eql(u8, withoutPort(n), withoutPort(want))) return i;
    return null;
}

pub fn mainDisplay(comptime c: type, want: []const u8) c.SDL_DisplayID {
    var count: c_int = 0;
    const ids = c.SDL_GetDisplays(&count) orelse return 0;
    defer c.SDL_free(ids);
    var names: [16][]const u8 = undefined;
    const n: usize = @min(names.len, @as(usize, @intCast(count)));
    for (ids[0..n], names[0..n]) |id, *name| name.* = if (c.SDL_GetDisplayName(id)) |text| std.mem.span(text) else "";
    return if (find(want, names[0..n])) |i| ids[i] else c.SDL_GetPrimaryDisplay();
}

test "the main screen is found again on another port" {
    const t = std.testing;
    const names = [_][]const u8{ "BOE 0x0A9D (eDP-1)", "Dell U2720Q A1 (DP-2)", "Dell U2720Q A1 (DP-3)" };
    try t.expectEqual(2, find("Dell U2720Q A1 (DP-3)", &names));
    try t.expectEqual(1, find("Dell U2720Q A1 (HDMI-A-1)", &names));
    try t.expectEqual(null, find("LG 27GL850 (DP-2)", &names));
    try t.expectEqual(null, find("", &names));
}
