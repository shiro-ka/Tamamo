const std = @import("std");

pub const Rgba = struct { r: u8, g: u8, b: u8, a: u8 = 255 };

pub const Radius = struct { part: f32 = 4, control: f32 = 6, card: f32 = 8, chip: f32 = 12 };
pub const Space = struct { gap: f32 = 2, part: f32 = 4, card: f32 = 8, edge: f32 = 8, page: f32 = 20 };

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
        water: Color,
        font_family: []const u8,
        font_path: []const u8,
        font_size: f32,
        corner: ?f32 = null,
        radius: Radius = .{},
        space: Space = .{},
        code: struct {
            string: Color = rgb(Color, 0x9f, 0xd3, 0x9a, 255),
            number: Color = rgb(Color, 0xf0, 0xb0, 0x7c, 255),
            type: Color = rgb(Color, 0xc4, 0xaf, 0xf0, 255),
            call: Color = rgb(Color, 0x8e, 0xbb, 0xff, 255),
        } = .{},
        hit: Color = rgb(Color, 255, 200, 0, 255),
        hit_now: Color = rgb(Color, 255, 140, 0, 255),
        veil: Color = rgb(Color, 0, 0, 0, 110),
    };
}

fn rgb(comptime Color: type, r: u8, g: u8, b: u8, a: u8) Color {
    return .{ .r = r, .g = g, .b = b, .a = a };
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
    const own = if (std.c.getenv("XDG_CONFIG_HOME")) |p| if (p[0] == '/') p else null else null;
    if (own) |p| {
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
        if (out.corner) |c| if (out.radius.control == (Radius{}).control) {
            out.radius.control = c;
        };
        return out;
    }
    return null;
}

pub fn load(comptime T: type, gpa: std.mem.Allocator, arena: std.mem.Allocator, io: std.Io) !T {
    return readUserFile(T, gpa, arena, io) orelse try parse(T, gpa, arena, default_source, "default.zon");
}

pub fn withFontSize(a: std.mem.Allocator, text: []const u8, size: u8) ![]const u8 {
    const key = ".font_size";
    var from: usize = 0;
    while (std.mem.findPos(u8, text, from, key)) |at| : (from = at + key.len) {
        const line = if (std.mem.findScalarLast(u8, text[0..at], '\n')) |n| n + 1 else 0;
        if (std.mem.find(u8, text[line..at], "//") != null) continue;
        const end = std.mem.findAnyPos(u8, text, at, ",}\n") orelse text.len;
        return a.print("{s}{s} = {d}{s}", .{ text[0..at], key, size, text[end..] });
    }
    const open = std.mem.find(u8, text, ".{") orelse return a.print(".{{ {s} = {d} }}\n", .{ key, size });
    return a.print("{s}\n    {s} = {d},{s}", .{ text[0 .. open + 2], key, size, text[open + 2 ..] });
}

test "only the size of the letters is rewritten" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(".{ .font_size = 20 }\n", try withFontSize(a, "", 20));
    for ([_][]const u8{ "", ".{}", ".{ .corner = 3 }", ".{ .font_size = 14, .corner = 3 }", ".{\n    // .font_size = 9,\n    .corner = 3,\n}", ".{ .corner = 3, .font_size = 14.5 }" }) |before| {
        const text = try withFontSize(a, before, 21);
        var theme = try parse(Sample, t.allocator, a, default_source, "default.zon");
        var diagnostics: std.zon.parse.Diagnostics = undefined;
        try std.zon.parse.updateFromSlice(Sample, &theme, .{ .diagnostics = &diagnostics, .gpa = t.allocator, .arena = a, .source = try a.dupeSentinel(u8, text, 0), .ignore_unknown_fields = true });
        try t.expectEqual(21, theme.font_size);
        if (std.mem.find(u8, before, "corner") != null) try t.expectEqual(3, theme.corner.?);
    }
}

const Sample = Tokens(Rgba);

fn over(top: Rgba, under: Rgba) [3]f64 {
    const a = @as(f64, @floatFromInt(top.a)) / 255;
    var out: [3]f64 = undefined;
    for (&out, [3]u8{ top.r, top.g, top.b }, [3]u8{ under.r, under.g, under.b }) |*o, t, u| {
        o.* = (@as(f64, @floatFromInt(t)) * a + @as(f64, @floatFromInt(u)) * (1 - a)) / 255;
    }
    return out;
}

fn light(c: [3]f64) f64 {
    var l: f64 = 0;
    for (c, [3]f64{ 0.2126, 0.7152, 0.0722 }) |v, w| l += w * if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
    return l;
}

pub fn contrast(top: Rgba, under: Rgba) f64 {
    const a = light(over(top, under));
    const b = light(over(under, under));
    return (@max(a, b) + 0.05) / (@min(a, b) + 0.05);
}

const allowed = [_][2][]const u8{ .{ "err", "err_tint" }, .{ "line_strong", "bg" }, .{ "line_strong", "panel" } };

pub const Low = struct { top: []const u8, under: []const u8, got: f64, need: f64 };

pub fn lows(t: Tokens(Rgba), out: []Low) []Low {
    const Pair = struct { []const u8, []const u8, f64 };
    const pairs = [_]Pair{
        .{ "text", "bg", 4.5 },           .{ "text", "panel", 4.5 },
        .{ "text", "item", 4.5 },         .{ "text", "tint", 4.5 },
        .{ "text", "accent_tint", 4.5 },  .{ "text_control", "item", 4.5 },
        .{ "text_control", "bg", 4.5 },   .{ "text_note", "bg", 4.5 },
        .{ "text_note", "panel", 4.5 },   .{ "text_disabled", "bg", 3 },
        .{ "text_disabled", "panel", 3 }, .{ "err", "bg", 4.5 },
        .{ "err", "err_tint", 4.5 },      .{ "accent", "bg", 3 },
        .{ "accent", "panel", 3 },        .{ "line_strong", "bg", 3 },
        .{ "line_strong", "panel", 3 },
    };
    var n: usize = 0;
    inline for (pairs) |p| {
        const got = contrast(@field(t, p[0]), @field(t, p[1]));
        if (got < p[2] and n < out.len) {
            out[n] = .{ .top = p[0], .under = p[1], .got = got, .need = p[2] };
            n += 1;
        }
    }
    return out[0..n];
}

test "contrast of the loaded theme" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const theme = try parse(Sample, t.allocator, arena.allocator(), default_source, "default.zon");
    try t.expectApproxEqAbs(21, contrast(.{ .r = 255, .g = 255, .b = 255 }, .{ .r = 0, .g = 0, .b = 0 }), 0.01);
    var buf: [32]Low = undefined;
    for (lows(theme, &buf)) |l| {
        const known = for (allowed) |a| {
            if (std.mem.eql(u8, a[0], l.top) and std.mem.eql(u8, a[1], l.under)) break true;
        } else false;
        if (known) continue;
        std.debug.print("{s} / {s}: {d:.2} < {d}\n", .{ l.top, l.under, l.got, l.need });
        return error.HardToRead;
    }
}

test "a theme file changes only what it names" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = try parse(Sample, t.allocator, a, default_source, "default.zon");
    var theme = try parse(Sample, t.allocator, a, default_source, "default.zon");
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    try std.zon.parse.updateFromSlice(Sample, &theme, .{ .diagnostics = &diagnostics, .gpa = t.allocator, .arena = a, .source = ".{ .code = .{ .number = .{ .r = 1, .g = 2, .b = 3 } }, .radius = .{ .card = 1 } }", .ignore_unknown_fields = true });
    try t.expectEqual(1, theme.code.number.r);
    try t.expectEqual(0x9f, theme.code.string.r);
    try t.expectEqual(1, theme.radius.card);
    try t.expectEqual(6, theme.radius.control);
    try t.expectEqual(plain.bg, theme.bg);
}
