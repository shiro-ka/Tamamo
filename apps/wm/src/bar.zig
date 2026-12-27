const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const wp = wayland.client.wp;
const river = wayland.client.river;
const tokens = @import("tamamo_tokens");
const Kit = @import("frame.zig").Kit;
const skin = @import("skin.zig");
const orbits = @import("orbits.zig");
const linux = std.os.linux;

pub const height = 24;
const button_w = 28;
const reach = 4.5;
const ground = tokens.Rgba{ .r = 0x0c, .g = 0x0e, .b = 0x13 };
const plate = tokens.Rgba{ .r = 0xec, .g = 0xea, .b = 0xe5 };
const plate_ink = tokens.Rgba{ .r = 0x14, .g = 0x15, .b = 0x1a };
const lit = tokens.Rgba{ .r = 0xf3, .g = 0xf2, .b = 0xee };

pub const Button = enum { close, maximize, minimize };

pub const Look = struct {
    w: i32,
    scale: i32,
    radius: i32,
    focused: bool,
    maximized: bool,
    can_maximize: bool,
    can_minimize: bool,
    hover: ?Button = null,
    down: bool = false,
    ground: ?tokens.Rgba = null,
    orbit: ?usize = null,
    size: f32,
    generation: u32,

    fn buttons(self: Look) [3]?Button {
        return .{ .close, if (self.can_maximize) .maximize else null, if (self.can_minimize) .minimize else null };
    }

    fn buttonsWidth(self: Look) i32 {
        var n: i32 = 0;
        for (self.buttons()) |b| n += @intFromBool(b != null);
        return n * button_w;
    }
};

pub fn buttonAt(look: Look, x: i32, y: i32) ?Button {
    if (y < 0 or y >= height) return null;
    var right = look.w;
    for (look.buttons()) |b| {
        const button = b orelse continue;
        if (x < right and x >= right - button_w) return button;
        right -= button_w;
    }
    return null;
}

const Lib = struct {
    surface: *const fn ([*]u8, c_int, c_int, c_int, c_int) callconv(.c) ?*anyopaque,
    surface_flush: *const fn (*anyopaque) callconv(.c) void,
    surface_destroy: *const fn (*anyopaque) callconv(.c) void,
    create: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    destroy: *const fn (*anyopaque) callconv(.c) void,
    scale: *const fn (*anyopaque, f64, f64) callconv(.c) void,
    source: *const fn (*anyopaque, f64, f64, f64, f64) callconv(.c) void,
    arc: *const fn (*anyopaque, f64, f64, f64, f64, f64) callconv(.c) void,
    move_to: *const fn (*anyopaque, f64, f64) callconv(.c) void,
    line_to: *const fn (*anyopaque, f64, f64) callconv(.c) void,
    rectangle: *const fn (*anyopaque, f64, f64, f64, f64) callconv(.c) void,
    close_path: *const fn (*anyopaque) callconv(.c) void,
    line_width: *const fn (*anyopaque, f64) callconv(.c) void,
    line_cap: *const fn (*anyopaque, c_int) callconv(.c) void,
    fill: *const fn (*anyopaque) callconv(.c) void,
    stroke: *const fn (*anyopaque) callconv(.c) void,
    clip: *const fn (*anyopaque) callconv(.c) void,
    new_path: *const fn (*anyopaque) callconv(.c) void,
    linear: *const fn (f64, f64, f64, f64) callconv(.c) ?*anyopaque,
    stop: *const fn (*anyopaque, f64, f64, f64, f64, f64) callconv(.c) void,
    pattern: *const fn (*anyopaque, *anyopaque) callconv(.c) void,
    pattern_free: *const fn (*anyopaque) callconv(.c) void,
    layout: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    layout_show: *const fn (*anyopaque, *anyopaque) callconv(.c) void,
    layout_text: *const fn (*anyopaque, [*]const u8, c_int) callconv(.c) void,
    layout_font: *const fn (*anyopaque, *anyopaque) callconv(.c) void,
    layout_width: *const fn (*anyopaque, c_int) callconv(.c) void,
    layout_ellipsize: *const fn (*anyopaque, c_int) callconv(.c) void,
    layout_single: *const fn (*anyopaque, c_int) callconv(.c) void,
    layout_size: *const fn (*anyopaque, ?*c_int, ?*c_int) callconv(.c) void,
    font: *const fn () callconv(.c) ?*anyopaque,
    font_family: *const fn (*anyopaque, [*:0]const u8) callconv(.c) void,
    font_size: *const fn (*anyopaque, f64) callconv(.c) void,
    font_free: *const fn (*anyopaque) callconv(.c) void,
    unref: *const fn (*anyopaque) callconv(.c) void,
};

var lib: ?Lib = null;
var tried = false;
var family_buf: [128:0]u8 = @splat(0);

pub fn setFamily(name: []const u8) void {
    const n = @min(name.len, family_buf.len);
    @memcpy(family_buf[0..n], name[0..n]);
    family_buf[n] = 0;
}

pub fn ready() bool {
    return load() != null;
}

fn load() ?*const Lib {
    if (tried) return if (lib) |*l| l else null;
    tried = true;
    const cairo = std.c.dlopen("libcairo.so.2", .{ .NOW = true }) orelse return null;
    const pango = std.c.dlopen("libpangocairo-1.0.so.0", .{ .NOW = true }) orelse return null;
    var l: Lib = undefined;
    inline for (.{
        .{ "surface", "cairo_image_surface_create_for_data" },
        .{ "surface_flush", "cairo_surface_flush" },
        .{ "surface_destroy", "cairo_surface_destroy" },
        .{ "create", "cairo_create" },
        .{ "destroy", "cairo_destroy" },
        .{ "scale", "cairo_scale" },
        .{ "source", "cairo_set_source_rgba" },
        .{ "arc", "cairo_arc" },
        .{ "move_to", "cairo_move_to" },
        .{ "line_to", "cairo_line_to" },
        .{ "rectangle", "cairo_rectangle" },
        .{ "close_path", "cairo_close_path" },
        .{ "line_width", "cairo_set_line_width" },
        .{ "line_cap", "cairo_set_line_cap" },
        .{ "fill", "cairo_fill" },
        .{ "stroke", "cairo_stroke" },
        .{ "clip", "cairo_clip" },
        .{ "new_path", "cairo_new_path" },
        .{ "linear", "cairo_pattern_create_linear" },
        .{ "stop", "cairo_pattern_add_color_stop_rgba" },
        .{ "pattern", "cairo_set_source" },
        .{ "pattern_free", "cairo_pattern_destroy" },
    }) |t| @field(l, t[0]) = @ptrCast(@alignCast(std.c.dlsym(cairo, t[1]) orelse return null));
    inline for (.{
        .{ "layout", "pango_cairo_create_layout" },
        .{ "layout_show", "pango_cairo_show_layout" },
        .{ "layout_text", "pango_layout_set_text" },
        .{ "layout_font", "pango_layout_set_font_description" },
        .{ "layout_width", "pango_layout_set_width" },
        .{ "layout_ellipsize", "pango_layout_set_ellipsize" },
        .{ "layout_single", "pango_layout_set_single_paragraph_mode" },
        .{ "layout_size", "pango_layout_get_pixel_size" },
        .{ "font", "pango_font_description_new" },
        .{ "font_family", "pango_font_description_set_family" },
        .{ "font_size", "pango_font_description_set_absolute_size" },
        .{ "font_free", "pango_font_description_free" },
        .{ "unref", "g_object_unref" },
    }) |t| @field(l, t[0]) = @ptrCast(@alignCast(std.c.dlsym(pango, t[1]) orelse return null));
    lib = l;
    return &lib.?;
}

fn ink(l: *const Lib, c: *anyopaque, color: tokens.Rgba) void {
    l.source(c, part(color.r), part(color.g), part(color.b), part(color.a));
}

fn part(v: u8) f64 {
    return @as(f64, @floatFromInt(v)) / 255;
}

const orbit_fade = 80;
const orbit_least = 200;

fn orbit(l: *const Lib, c: *anyopaque, index: usize, from: f64, w: f64, part_of: f64) void {
    if (w - from < orbit_least) return;
    const o = orbits.all[index % orbits.all.len];
    l.line_width(c, 1);
    for (o.arcs) |a| {
        const p = l.linear(from, 0, from + orbit_fade, 0) orelse return;
        defer l.pattern_free(p);
        l.stop(p, 0, part(lit.r), part(lit.g), part(lit.b), 0);
        l.stop(p, 1, part(lit.r), part(lit.g), part(lit.b), a[3] * part_of);
        l.pattern(c, p);
        const reach_angle = std.math.asin(@min(1, w / a[2]));
        l.new_path(c);
        const middle: f64 = if (a[1] < 0) std.math.pi / 2.0 else -std.math.pi / 2.0;
        l.arc(c, w + a[0], a[1], a[2], middle - reach_angle, middle + reach_angle);
        l.stroke(c);
    }
    for (o.dots) |d| {
        const x = w + d[0];
        const shown = std.math.clamp((x - from) / orbit_fade, 0, 1);
        l.source(c, part(lit.r), part(lit.g), part(lit.b), d[3] * part_of * shown);
        l.new_path(c);
        l.arc(c, x, d[1], d[2], 0, 2 * std.math.pi);
        l.fill(c);
    }
}

fn mix(a: tokens.Rgba, b: tokens.Rgba, t: f32) tokens.Rgba {
    const one = struct {
        fn one(x: u8, y: u8, k: f32) u8 {
            return @intFromFloat(@round(@as(f32, @floatFromInt(x)) * (1 - k) + @as(f32, @floatFromInt(y)) * k));
        }
    }.one;
    return .{ .r = one(a.r, b.r, t), .g = one(a.g, b.g, t), .b = one(a.b, b.b, t) };
}

fn paint(data: []u8, look: Look, title: []const u8) !void {
    const l = load() orelse return error.NoCairo;
    const s = look.scale;
    const surface = l.surface(data.ptr, 0, look.w * s, height * s, look.w * s * 4) orelse return error.NoCairo;
    defer l.surface_destroy(surface);
    const c = l.create(surface) orelse return error.NoCairo;
    defer l.destroy(c);
    l.scale(c, @floatFromInt(s), @floatFromInt(s));
    const w: f64 = @floatFromInt(look.w);
    const h: f64 = height;
    const r: f64 = @floatFromInt(look.radius);
    const pi = std.math.pi;
    if (r > 0) {
        l.arc(c, r, r, r, pi, 1.5 * pi);
        l.arc(c, w - r, r, r, 1.5 * pi, 2 * pi);
        l.line_to(c, w, h);
        l.line_to(c, 0, h);
        l.close_path(c);
        l.clip(c);
    }
    const base = look.ground orelse ground;
    const bright = skin.contrast(plate_ink, base) > skin.contrast(lit, base);
    const strong = if (bright) plate_ink else lit;
    var fade: f32 = 0.5;
    while (fade > 0.2 and skin.contrast(mix(strong, base, fade), base) < 2.5) fade -= 0.1;
    const text = if (look.focused) strong else mix(strong, base, fade);
    ink(l, c, base);
    l.rectangle(c, 0, 0, w, h);
    l.fill(c);

    var right = w;
    for (look.buttons()) |b| {
        const button = b orelse continue;
        const x = right - button_w;
        right = x;
        const cx = @floor(x + @as(f64, button_w) / 2) + 0.5;
        const cy = @floor(h / 2) + 0.5;
        const over = look.hover == button;
        if (over) {
            ink(l, c, if (bright) plate_ink else plate);
            l.arc(c, cx, cy, @min(h / 2 - 1, 12) - @as(f64, if (look.down) 1 else 0), 0, 2 * pi);
            l.fill(c);
        }
        ink(l, c, if (over) (if (bright) lit else plate_ink) else text);
        l.line_width(c, 1);
        const m: f64 = @floor(reach);
        const ends = [4][2]f64{ .{ -m, -m }, .{ m, -m }, .{ m, m }, .{ -m, m } };
        switch (button) {
            .close => for ([_][2]usize{ .{ 0, 2 }, .{ 1, 3 } }) |e| {
                l.move_to(c, cx + ends[e[0]][0], cy + ends[e[0]][1]);
                l.line_to(c, cx + ends[e[1]][0], cy + ends[e[1]][1]);
            },
            .maximize => l.rectangle(c, cx - m, cy - m, 2 * m, 2 * m),
            .minimize => {
                l.move_to(c, cx - m, cy);
                l.line_to(c, cx + m, cy);
            },
        }
        l.stroke(c);
        if (button == .minimize) {
            for ([_]f64{ -m, m }) |dx| {
                l.arc(c, cx + dx, cy, 1.5, 0, 2 * pi);
                l.fill(c);
            }
        } else for (ends) |e| {
            l.arc(c, cx + e[0], cy + e[1], 1.5, 0, 2 * pi);
            l.fill(c);
        }
    }

    const room = right - 12 - 6;
    if (room < 20 or title.len == 0) return l.surface_flush(surface);
    const layout = l.layout(c) orelse return;
    defer l.unref(layout);
    const font = l.font() orelse return;
    defer l.font_free(font);
    l.font_family(font, &family_buf);
    l.font_size(font, @min(look.size, @round(h * 0.56)) * 1024);
    l.layout_font(layout, font);
    l.layout_single(layout, 1);
    l.layout_width(layout, @intFromFloat(room * 1024));
    l.layout_ellipsize(layout, 3);
    l.layout_text(layout, title.ptr, @intCast(title.len));
    var tw: c_int = 0;
    var th: c_int = 0;
    l.layout_size(layout, &tw, &th);
    if (look.orbit) |i| orbit(l, c, i, 12 + @as(f64, @floatFromInt(tw)) + 14, w, if (look.focused) 1 else 0.55);
    ink(l, c, text);
    l.move_to(c, 12, @round((h - @as(f64, @floatFromInt(th))) / 2));
    l.layout_show(c, layout);
    l.surface_flush(surface);
}

pub const Bar = struct {
    kit: *Kit,
    root: *wl.Surface,
    deco: *river.DecorationV1,
    view: *wp.Viewport,
    buffer: ?*wl.Buffer = null,
    look: ?Look = null,
    words: u64 = 0,

    pub fn create(kit: *Kit, window: *river.WindowV1) !Bar {
        const root = try kit.compositor.createSurface();
        return .{ .kit = kit, .root = root, .deco = try window.getDecorationAbove(root), .view = try kit.views.getViewport(root) };
    }

    pub fn destroy(self: *Bar) void {
        self.view.destroy();
        self.deco.destroy();
        self.root.destroy();
        if (self.buffer) |b| b.destroy();
    }

    pub fn update(self: *Bar, look: Look, title: []const u8) !void {
        const words = std.hash.Wyhash.hash(0, title);
        if (self.look) |old| if (std.meta.eql(old, look) and words == self.words) return;
        if (look.w < 1) return;
        const stride: usize = @intCast(look.w * look.scale * 4);
        const size = stride * @as(usize, @intCast(height * look.scale));
        const rc = linux.memfd_create("tamamo-bar", linux.MFD.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.OutOfMemory;
        const fd: i32 = @intCast(rc);
        defer _ = linux.close(fd);
        if (linux.errno(linux.ftruncate(fd, @intCast(size))) != .SUCCESS) return error.OutOfMemory;
        const map = try std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        defer std.posix.munmap(map);
        try paint(map[0..size], look, if (std.unicode.utf8ValidateSlice(title)) title else "");
        const pool = try self.kit.shm.createPool(fd, @intCast(size));
        defer pool.destroy();
        const buffer = try pool.createBuffer(0, look.w * look.scale, height * look.scale, @intCast(stride), .argb8888);
        self.root.attach(buffer, 0, 0);
        self.root.damageBuffer(0, 0, std.math.maxInt(i32), std.math.maxInt(i32));
        self.view.setDestination(look.w, height);
        self.deco.setOffset(0, -height);
        self.deco.syncNextCommit();
        self.root.commit();
        if (self.buffer) |b| b.destroy();
        self.buffer = buffer;
        self.look = look;
        self.words = words;
    }
};

const sample: Look = .{
    .w = 200,
    .scale = 1,
    .radius = 5,
    .focused = true,
    .maximized = false,
    .can_maximize = true,
    .can_minimize = true,
    .size = 14,
    .generation = 0,
};

test "buttons sit at the end of the bar" {
    const t = std.testing;
    try t.expectEqual(.close, buttonAt(sample, 199, 5));
    try t.expectEqual(.close, buttonAt(sample, 172, 5));
    try t.expectEqual(.maximize, buttonAt(sample, 171, 5));
    try t.expectEqual(.minimize, buttonAt(sample, 117, 5));
    try t.expectEqual(null, buttonAt(sample, 115, 5));
    try t.expectEqual(null, buttonAt(sample, 200, 5));
    var only = sample;
    only.can_maximize = false;
    only.can_minimize = false;
    try t.expectEqual(.close, buttonAt(only, 173, 5));
    try t.expectEqual(null, buttonAt(only, 160, 5));
}
