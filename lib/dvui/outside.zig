const std = @import("std");

const Outside = @This();
const gpa = std.heap.c_allocator;

pub const Glyph = struct { advance: f32 = 0, left: f32 = 0, top: f32 = 0, w: u32 = 0, h: u32 = 0, colored: bool = false, pixels: []u8 = &.{} };

glyphs: std.AutoHashMapUnmanaged(u32, Glyph) = .empty,

const Extents = extern struct { x: f64, y: f64, w: f64, h: f64, ax: f64, ay: f64 };

const Lib = struct {
    surface_create: *const fn (c_int, c_int, c_int) callconv(.c) ?*anyopaque,
    surface_flush: *const fn (*anyopaque) callconv(.c) void,
    surface_data: *const fn (*anyopaque) callconv(.c) ?[*]u8,
    surface_stride: *const fn (*anyopaque) callconv(.c) c_int,
    surface_destroy: *const fn (*anyopaque) callconv(.c) void,
    create: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    destroy: *const fn (*anyopaque) callconv(.c) void,
    select: *const fn (*anyopaque, [*:0]const u8, c_int, c_int) callconv(.c) void,
    set_size: *const fn (*anyopaque, f64) callconv(.c) void,
    extents: *const fn (*anyopaque, [*:0]const u8, *Extents) callconv(.c) void,
    move_to: *const fn (*anyopaque, f64, f64) callconv(.c) void,
    source: *const fn (*anyopaque, f64, f64, f64) callconv(.c) void,
    show: *const fn (*anyopaque, [*:0]const u8) callconv(.c) void,
    pattern: *const fn () callconv(.c) ?*anyopaque,
    pattern_destroy: *const fn (*anyopaque) callconv(.c) void,
    add_charset: *const fn (*anyopaque, [*:0]const u8, *anyopaque) callconv(.c) c_int,
    add_string: *const fn (*anyopaque, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    charset: *const fn () callconv(.c) ?*anyopaque,
    charset_add: *const fn (*anyopaque, u32) callconv(.c) c_int,
    charset_has: *const fn (*anyopaque, u32) callconv(.c) c_int,
    charset_destroy: *const fn (*anyopaque) callconv(.c) void,
    substitute: *const fn (?*anyopaque, *anyopaque, c_int) callconv(.c) c_int,
    defaults: *const fn (*anyopaque) callconv(.c) void,
    match: *const fn (?*anyopaque, *anyopaque, *c_int) callconv(.c) ?*anyopaque,
    get_string: *const fn (*anyopaque, [*:0]const u8, c_int, *?[*:0]const u8) callconv(.c) c_int,
    get_bool: *const fn (*anyopaque, [*:0]const u8, c_int, *c_int) callconv(.c) c_int,
    get_charset: *const fn (*anyopaque, [*:0]const u8, c_int, *?*anyopaque) callconv(.c) c_int,
};

var lib: ?Lib = null;
var tried = false;

fn load() ?*const Lib {
    if (tried) return if (lib) |*l| l else null;
    tried = true;
    const cairo = std.c.dlopen("libcairo.so.2", .{ .NOW = true }) orelse return null;
    const fc = std.c.dlopen("libfontconfig.so.1", .{ .NOW = true }) orelse return null;
    var l: Lib = undefined;
    inline for (.{
        .{ "surface_create", "cairo_image_surface_create" },
        .{ "surface_flush", "cairo_surface_flush" },
        .{ "surface_data", "cairo_image_surface_get_data" },
        .{ "surface_stride", "cairo_image_surface_get_stride" },
        .{ "surface_destroy", "cairo_surface_destroy" },
        .{ "create", "cairo_create" },
        .{ "destroy", "cairo_destroy" },
        .{ "select", "cairo_select_font_face" },
        .{ "set_size", "cairo_set_font_size" },
        .{ "extents", "cairo_text_extents" },
        .{ "move_to", "cairo_move_to" },
        .{ "source", "cairo_set_source_rgb" },
        .{ "show", "cairo_show_text" },
    }) |t| @field(l, t[0]) = @ptrCast(@alignCast(std.c.dlsym(cairo, t[1]) orelse return null));
    inline for (.{
        .{ "pattern", "FcPatternCreate" },
        .{ "pattern_destroy", "FcPatternDestroy" },
        .{ "add_charset", "FcPatternAddCharSet" },
        .{ "add_string", "FcPatternAddString" },
        .{ "charset", "FcCharSetCreate" },
        .{ "charset_add", "FcCharSetAddChar" },
        .{ "charset_has", "FcCharSetHasChar" },
        .{ "charset_destroy", "FcCharSetDestroy" },
        .{ "substitute", "FcConfigSubstitute" },
        .{ "defaults", "FcDefaultSubstitute" },
        .{ "match", "FcFontMatch" },
        .{ "get_string", "FcPatternGetString" },
        .{ "get_bool", "FcPatternGetBool" },
        .{ "get_charset", "FcPatternGetCharSet" },
    }) |t| @field(l, t[0]) = @ptrCast(@alignCast(std.c.dlsym(fc, t[1]) orelse return null));
    lib = l;
    return &lib.?;
}

pub fn deinit(self: *Outside) void {
    var it = self.glyphs.valueIterator();
    while (it.next()) |g| gpa.free(g.pixels);
    self.glyphs.deinit(gpa);
}

fn joins(cp: u32) bool {
    return switch (cp) {
        0x200D, 0xFE00...0xFE0F, 0x1F3FB...0x1F3FF, 0xE0020...0xE007F => true,
        else => false,
    };
}

fn pictures(cp: u32) bool {
    return switch (cp) {
        0x2600...0x27BF, 0x2B00...0x2BFF, 0x1F000...0x1FAFF => true,
        else => false,
    };
}

pub fn get(self: *Outside, cp: u32, px: f32) ?Glyph {
    if (cp == 0xFFFD or cp < 0x80) return null;
    if (self.glyphs.get(cp)) |g| return g;
    const g = if (joins(cp)) Glyph{} else draw(cp, px) orelse return null;
    self.glyphs.put(gpa, cp, g) catch {
        gpa.free(g.pixels);
        return null;
    };
    return g;
}

const Found = struct { family: [128:0]u8, colored: bool };

fn find(l: *const Lib, cp: u32) ?Found {
    const cs = l.charset() orelse return null;
    defer l.charset_destroy(cs);
    _ = l.charset_add(cs, cp);
    const p = l.pattern() orelse return null;
    defer l.pattern_destroy(p);
    if (pictures(cp)) _ = l.add_string(p, "family", "emoji");
    _ = l.add_charset(p, "charset", cs);
    _ = l.substitute(null, p, 0);
    l.defaults(p);
    var result: c_int = 0;
    const m = l.match(null, p, &result) orelse return null;
    defer l.pattern_destroy(m);
    var has: ?*anyopaque = null;
    if (l.get_charset(m, "charset", 0, &has) != 0 or l.charset_has(has orelse return null, cp) == 0) return null;
    var name: ?[*:0]const u8 = null;
    if (l.get_string(m, "family", 0, &name) != 0) return null;
    const text = std.mem.span(name orelse return null);
    var out: Found = .{ .family = @splat(0), .colored = false };
    if (text.len > out.family.len) return null;
    @memcpy(out.family[0..text.len], text);
    var color: c_int = 0;
    if (l.get_bool(m, "color", 0, &color) == 0) out.colored = color == 1;
    return out;
}

fn draw(cp: u32, px: f32) ?Glyph {
    const l = load() orelse return null;
    const font = find(l, cp) orelse return null;
    var text: [5]u8 = @splat(0);
    _ = std.unicode.utf8Encode(@intCast(cp), text[0..4]) catch return null;
    const str: [*:0]const u8 = @ptrCast(&text);
    const side: u32 = @intFromFloat(@ceil(px * 3) + 4);
    const surface = l.surface_create(0, @intCast(side), @intCast(side)) orelse return null;
    defer l.surface_destroy(surface);
    const cr = l.create(surface) orelse return null;
    defer l.destroy(cr);
    l.select(cr, &font.family, 0, 0);
    l.set_size(cr, px);
    var e: Extents = undefined;
    l.extents(cr, str, &e);
    if (e.ax <= 0) return null;
    const ox = @ceil(px);
    const oy = @ceil(px * 2);
    l.move_to(cr, ox, oy);
    l.source(cr, 1, 1, 1);
    l.show(cr, str);
    l.surface_flush(surface);
    const data = l.surface_data(surface) orelse return null;
    const stride: usize = @intCast(l.surface_stride(surface));
    var x0: usize = side;
    var y0: usize = side;
    var x1: usize = 0;
    var y1: usize = 0;
    for (0..side) |y| for (0..side) |x| if (data[y * stride + x * 4 + 3] != 0) {
        x0 = @min(x0, x);
        y0 = @min(y0, y);
        x1 = @max(x1, x + 1);
        y1 = @max(y1, y + 1);
    };
    if (x1 <= x0) return .{ .advance = @floatCast(e.ax) };
    const w = x1 - x0;
    const h = y1 - y0;
    const pixels = gpa.alloc(u8, w * h * 4) catch return null;
    for (0..h) |y| @memcpy(pixels[y * w * 4 ..][0 .. w * 4], data[(y0 + y) * stride + x0 * 4 ..][0 .. w * 4]);
    return .{
        .advance = @floatCast(@round(e.ax)),
        .left = @as(f32, @floatFromInt(x0)) - ox,
        .top = oy - @as(f32, @floatFromInt(y0)),
        .w = @intCast(w),
        .h = @intCast(h),
        .colored = font.colored,
        .pixels = pixels,
    };
}
