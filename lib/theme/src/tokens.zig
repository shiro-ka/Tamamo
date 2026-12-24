const std = @import("std");

pub const Rgba = struct { r: u8, g: u8, b: u8, a: u8 = 255 };

pub fn Tokens(comptime Color: type) type {
    return struct {
        name: []const u8,
        bg: Color,
        panel: Color,
        item: Color,
        tint: Color,
        text: Color,
        text_control: Color,
        text_note: Color,
        text_disabled: Color,
        accent: Color,
        accent_tint: Color,
        err: Color,
        err_tint: Color,
        line_weak: Color,
        line_strong: Color,
        hover: Color,
        field: Color,
        water: Color,
        font_family: []const u8,
        font_path: []const u8,
        font_size: f32,
        corner: f32,
    };
}

const default_source = @embedFile("default.zon");

fn parse(comptime T: type, gpa: std.mem.Allocator, arena: std.mem.Allocator, source: [:0]const u8, path: []const u8) !T {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(T, .{
        .gpa = gpa,
        .arena = arena,
        .source = source,
        .diagnostics = &diagnostics,
    }) catch |err| {
        if (err == error.ParseZon) diagnostics.log(path);
        return err;
    };
}

fn readUserFile(comptime T: type, gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io) ?T {
    var paths: [3][]const u8 = undefined;
    var n: usize = 0;
    if (std.c.getenv("XDG_CONFIG_HOME")) |p| {
        paths[n] = std.fs.path.join(arena, &.{ std.mem.span(p), "tamamo/theme.zon" }) catch return null;
        n += 1;
    } else if (std.c.getenv("HOME")) |p| {
        paths[n] = std.fs.path.join(arena, &.{ std.mem.span(p), ".config/tamamo/theme.zon" }) catch return null;
        n += 1;
    }
    paths[n] = "/usr/share/tamamo/theme.zon";
    n += 1;
    for (paths[0..n]) |path| {
        const bytes = std.Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(1 << 16), .of(u8), 0) catch continue;
        var out = parse(T, gpa, arena, default_source, "default.zon") catch return null;
        var diagnostics: std.zon.parse.Diagnostics = undefined;
        std.zon.parse.updateFromSlice(T, &out, .{ .gpa = gpa, .arena = arena, .source = bytes, .diagnostics = &diagnostics, .ignore_unknown_fields = true }) catch |err| {
            if (err == error.ParseZon) diagnostics.log(path);
            continue;
        };
        return out;
    }
    return null;
}

pub fn load(comptime T: type, gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io) !T {
    return readUserFile(T, gpa, arena, io) orelse try parse(T, gpa, arena, default_source, "default.zon");
}
