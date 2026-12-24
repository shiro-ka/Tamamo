const std = @import("std");

pub const Pixbuf = opaque {};
pub const Animation = opaque {};
pub const Iter = opaque {};
pub const Document = opaque {};
pub const Page = opaque {};
pub const Surface = opaque {};
pub const Cairo = opaque {};
pub const Region = opaque {};
pub const GError = extern struct { domain: u32, code: c_int, message: [*:0]const u8 };
pub const GList = extern struct { data: ?*anyopaque, next: ?*GList, prev: ?*GList };
pub const Rectangle = extern struct { x1: f64, y1: f64, x2: f64, y2: f64 };
pub const IntRect = extern struct { x: c_int, y: c_int, w: c_int, h: c_int };

pub const Api = struct {
    gdk_pixbuf_animation_new_from_file: *const fn ([*:0]const u8, *?*GError) callconv(.c) ?*Animation,
    gdk_pixbuf_animation_is_static_image: *const fn (*Animation) callconv(.c) c_int,
    gdk_pixbuf_animation_get_static_image: *const fn (*Animation) callconv(.c) ?*Pixbuf,
    gdk_pixbuf_animation_get_iter: *const fn (*Animation, ?*const anyopaque) callconv(.c) ?*Iter,
    gdk_pixbuf_animation_iter_get_pixbuf: *const fn (*Iter) callconv(.c) ?*Pixbuf,
    gdk_pixbuf_animation_iter_get_delay_time: *const fn (*Iter) callconv(.c) c_int,
    gdk_pixbuf_animation_iter_advance: *const fn (*Iter, ?*const anyopaque) callconv(.c) c_int,
    gdk_pixbuf_apply_embedded_orientation: *const fn (*Pixbuf) callconv(.c) ?*Pixbuf,
    gdk_pixbuf_rotate_simple: *const fn (*Pixbuf, c_int) callconv(.c) ?*Pixbuf,
    gdk_pixbuf_new: *const fn (c_int, c_int, c_int, c_int, c_int) callconv(.c) ?*Pixbuf,
    gdk_pixbuf_scale: *const fn (*Pixbuf, *Pixbuf, c_int, c_int, c_int, c_int, f64, f64, f64, f64, c_int) callconv(.c) void,
    gdk_pixbuf_get_width: *const fn (*Pixbuf) callconv(.c) c_int,
    gdk_pixbuf_get_height: *const fn (*Pixbuf) callconv(.c) c_int,
    gdk_pixbuf_get_rowstride: *const fn (*Pixbuf) callconv(.c) c_int,
    gdk_pixbuf_get_n_channels: *const fn (*Pixbuf) callconv(.c) c_int,
    gdk_pixbuf_get_has_alpha: *const fn (*Pixbuf) callconv(.c) c_int,
    gdk_pixbuf_read_pixels: *const fn (*Pixbuf) callconv(.c) ?[*]const u8,

    g_object_ref: *const fn (*anyopaque) callconv(.c) *anyopaque,
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,
    g_error_free: *const fn (*GError) callconv(.c) void,
    g_free: *const fn (?*anyopaque) callconv(.c) void,
    g_list_free: *const fn (?*GList) callconv(.c) void,
    g_bytes_new: *const fn ([*]const u8, usize) callconv(.c) ?*anyopaque,
    g_bytes_unref: *const fn (*anyopaque) callconv(.c) void,
    g_filename_to_uri: *const fn ([*:0]const u8, ?[*:0]const u8, ?*?*GError) callconv(.c) ?[*:0]u8,

    poppler_document_new_from_file: *const fn ([*:0]const u8, ?[*:0]const u8, *?*GError) callconv(.c) ?*Document,
    poppler_document_new_from_bytes: *const fn (*anyopaque, ?[*:0]const u8, *?*GError) callconv(.c) ?*Document,
    poppler_document_get_n_pages: *const fn (*Document) callconv(.c) c_int,
    poppler_document_get_page: *const fn (*Document, c_int) callconv(.c) ?*Page,
    poppler_page_get_size: *const fn (*Page, *f64, *f64) callconv(.c) void,
    poppler_page_render: *const fn (*Page, *Cairo) callconv(.c) void,
    poppler_page_find_text: *const fn (*Page, [*:0]const u8) callconv(.c) ?*GList,
    poppler_page_get_selected_text: *const fn (*Page, c_int, *Rectangle) callconv(.c) ?[*:0]u8,
    poppler_page_get_selected_region: *const fn (*Page, f64, c_int, *Rectangle) callconv(.c) ?*Region,
    poppler_rectangle_free: *const fn (*Rectangle) callconv(.c) void,

    cairo_image_surface_create: *const fn (c_int, c_int, c_int) callconv(.c) ?*Surface,
    cairo_image_surface_get_data: *const fn (*Surface) callconv(.c) ?[*]const u8,
    cairo_image_surface_get_stride: *const fn (*Surface) callconv(.c) c_int,
    cairo_surface_flush: *const fn (*Surface) callconv(.c) void,
    cairo_surface_destroy: *const fn (*Surface) callconv(.c) void,
    cairo_create: *const fn (*Surface) callconv(.c) ?*Cairo,
    cairo_destroy: *const fn (*Cairo) callconv(.c) void,
    cairo_translate: *const fn (*Cairo, f64, f64) callconv(.c) void,
    cairo_scale: *const fn (*Cairo, f64, f64) callconv(.c) void,
    cairo_rotate: *const fn (*Cairo, f64) callconv(.c) void,
    cairo_set_source_rgb: *const fn (*Cairo, f64, f64, f64) callconv(.c) void,
    cairo_paint: *const fn (*Cairo) callconv(.c) void,
    cairo_region_num_rectangles: *const fn (*Region) callconv(.c) c_int,
    cairo_region_get_rectangle: *const fn (*Region, c_int, *IntRect) callconv(.c) void,
    cairo_region_destroy: *const fn (*Region) callconv(.c) void,
};

const Lib = struct { name: [:0]const u8, prefix: []const u8 };
const libs = [_]Lib{
    .{ .name = "libgdk_pixbuf-2.0.so.0", .prefix = "gdk_" },
    .{ .name = "libgobject-2.0.so.0", .prefix = "g_object_" },
    .{ .name = "libglib-2.0.so.0", .prefix = "g_" },
    .{ .name = "libpoppler-glib.so.8", .prefix = "poppler_" },
    .{ .name = "libcairo.so.2", .prefix = "cairo_" },
};

pub var api: Api = undefined;

pub fn load() !void {
    @setEvalBranchQuota(20000);
    var handles: [libs.len]*anyopaque = undefined;
    for (libs, &handles) |l, *h| h.* = std.c.dlopen(l.name, .{ .NOW = true }) orelse {
        std.log.err("{s} がありません", .{l.name});
        return error.NoLibrary;
    };
    inline for (comptime std.meta.fieldNames(Api)) |name| {
        const at = comptime for (libs, 0..) |l, i| {
            if (std.mem.startsWith(u8, name, l.prefix)) break i;
        } else unreachable;
        const p = std.c.dlsym(handles[at], name) orelse {
            std.log.err("{s} がありません", .{name});
            return error.NoLibrary;
        };
        @field(api, name) = @ptrCast(@alignCast(p));
    }
}
