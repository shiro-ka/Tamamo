const std = @import("std");
const lib = @import("lib.zig");
const api = &lib.api;

pub const Size = struct { w: f64, h: f64 };
pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };
pub const Want = struct { page: u32, k: f64, x: i32, y: i32, w: i32, h: i32, base: bool, turn: u2, frame: u64 = 0 };

pub const Doc = struct {
    pdf: ?*lib.Document = null,
    image: ?*lib.Pixbuf = null,
    anim: ?*lib.Animation = null,
    iter: ?*lib.Iter = null,
    turned: ?*lib.Pixbuf = null,
    turned_by: u2 = 0,
    sizes: []Size = &.{},

    pub fn open(gpa: std.mem.Allocator, path: [:0]const u8, password: ?[:0]const u8, is_pdf: bool) !Doc {
        var err: ?*lib.GError = null;
        defer if (err) |e| api.g_error_free(e);
        var self: Doc = .{};
        errdefer self.close(gpa);
        if (is_pdf) {
            const secret: ?[*:0]const u8 = if (password) |t| t.ptr else null;
            if (keepLook(path)) |bytes| {
                defer api.g_bytes_unref(bytes);
                self.pdf = api.poppler_document_new_from_bytes(bytes, secret, &err);
            } else {
                const uri = api.g_filename_to_uri(path, null, null) orelse return error.BadFile;
                defer api.g_free(uri);
                self.pdf = api.poppler_document_new_from_file(uri, secret, &err);
            }
            if (self.pdf == null) return if (err != null and err.?.code == 1) error.NeedsPassword else error.BadFile;
            const n: usize = @intCast(@max(0, api.poppler_document_get_n_pages(self.pdf.?)));
            if (n == 0) return error.BadFile;
            self.sizes = try gpa.alloc(Size, n);
            for (self.sizes, 0..) |*s, i| {
                s.* = .{ .w = 595, .h = 842 };
                const page = api.poppler_document_get_page(self.pdf.?, @intCast(i)) orelse continue;
                defer api.g_object_unref(page);
                api.poppler_page_get_size(page, &s.w, &s.h);
            }
            return self;
        }
        const anim = api.gdk_pixbuf_animation_new_from_file(path, &err) orelse return error.BadFile;
        if (api.gdk_pixbuf_animation_is_static_image(anim) != 0) {
            defer api.g_object_unref(anim);
            const still = api.gdk_pixbuf_animation_get_static_image(anim) orelse return error.BadFile;
            self.image = api.gdk_pixbuf_apply_embedded_orientation(still) orelse return error.BadFile;
        } else {
            self.anim = anim;
            self.iter = api.gdk_pixbuf_animation_get_iter(anim, null) orelse return error.BadFile;
            const now = api.gdk_pixbuf_animation_iter_get_pixbuf(self.iter.?) orelse return error.BadFile;
            self.image = @ptrCast(api.g_object_ref(now));
        }
        self.sizes = try gpa.alloc(Size, 1);
        self.sizes[0] = .{ .w = @floatFromInt(api.gdk_pixbuf_get_width(self.image.?)), .h = @floatFromInt(api.gdk_pixbuf_get_height(self.image.?)) };
        return self;
    }

    pub fn close(self: *Doc, gpa: std.mem.Allocator) void {
        if (self.turned) |p| api.g_object_unref(p);
        if (self.image) |p| api.g_object_unref(p);
        if (self.iter) |p| api.g_object_unref(p);
        if (self.anim) |p| api.g_object_unref(p);
        if (self.pdf) |p| api.g_object_unref(p);
        gpa.free(self.sizes);
        self.* = .{};
    }

    pub fn delayMs(self: *const Doc) ?i64 {
        const it = self.iter orelse return null;
        const d = api.gdk_pixbuf_animation_iter_get_delay_time(it);
        return if (d < 0) null else @max(20, d);
    }

    pub fn step(self: *Doc) void {
        const it = self.iter orelse return;
        _ = api.gdk_pixbuf_animation_iter_advance(it, null);
        const now = api.gdk_pixbuf_animation_iter_get_pixbuf(it) orelse return;
        const held: *lib.Pixbuf = @ptrCast(api.g_object_ref(now));
        if (self.image) |p| api.g_object_unref(p);
        self.image = held;
        if (self.turned) |p| api.g_object_unref(p);
        self.turned = null;
    }

    pub fn render(self: *Doc, gpa: std.mem.Allocator, w: Want) ![]u8 {
        const out = try gpa.alloc(u8, @as(usize, @intCast(w.w)) * @as(usize, @intCast(w.h)) * 4);
        errdefer gpa.free(out);
        if (self.pdf) |doc| try self.renderPage(doc, w, out) else try self.renderImage(w, out);
        return out;
    }

    fn renderPage(self: *Doc, doc: *lib.Document, w: Want, out: []u8) !void {
        const surface = api.cairo_image_surface_create(0, w.w, w.h) orelse return error.NoMemory;
        defer api.cairo_surface_destroy(surface);
        const cr = api.cairo_create(surface) orelse return error.NoMemory;
        api.cairo_set_source_rgb(cr, 1, 1, 1);
        api.cairo_paint(cr);
        api.cairo_translate(cr, @floatFromInt(-w.x), @floatFromInt(-w.y));
        api.cairo_scale(cr, w.k, w.k);
        const size = self.sizes[w.page];
        switch (w.turn) {
            0 => {},
            1 => api.cairo_translate(cr, size.h, 0),
            2 => api.cairo_translate(cr, size.w, size.h),
            3 => api.cairo_translate(cr, 0, size.w),
        }
        if (w.turn != 0) api.cairo_rotate(cr, @as(f64, @floatFromInt(w.turn)) * std.math.pi / 2.0);
        if (api.poppler_document_get_page(doc, @intCast(w.page))) |page| {
            defer api.g_object_unref(page);
            api.poppler_page_render(page, cr);
        }
        api.cairo_destroy(cr);
        api.cairo_surface_flush(surface);
        const data = api.cairo_image_surface_get_data(surface) orelse return error.NoMemory;
        const stride: usize = @intCast(api.cairo_image_surface_get_stride(surface));
        const width: usize = @intCast(w.w);
        for (0..@intCast(w.h)) |y| {
            const from = data[y * stride ..][0 .. width * 4];
            const to = out[y * width * 4 ..][0 .. width * 4];
            var x: usize = 0;
            while (x < from.len) : (x += 4) {
                to[x] = from[x + 2];
                to[x + 1] = from[x + 1];
                to[x + 2] = from[x];
                to[x + 3] = from[x + 3];
            }
        }
    }

    fn turnedImage(self: *Doc, turn: u2) !*lib.Pixbuf {
        const image = self.image orelse return error.BadFile;
        if (turn == 0) return image;
        if (self.turned) |p| {
            if (self.turned_by == turn) return p;
            api.g_object_unref(p);
            self.turned = null;
        }
        self.turned = api.gdk_pixbuf_rotate_simple(image, 360 - @as(c_int, turn) * 90) orelse return error.NoMemory;
        self.turned_by = turn;
        return self.turned.?;
    }

    fn renderImage(self: *Doc, w: Want, out: []u8) !void {
        const src = try self.turnedImage(w.turn);
        const alpha = api.gdk_pixbuf_get_has_alpha(src);
        const dst = api.gdk_pixbuf_new(0, alpha, 8, w.w, w.h) orelse return error.NoMemory;
        defer api.g_object_unref(dst);
        const sharp = w.k >= 3 or w.k == 1;
        api.gdk_pixbuf_scale(src, dst, 0, 0, w.w, w.h, @floatFromInt(-w.x), @floatFromInt(-w.y), w.k, w.k, if (sharp) 0 else 2);
        const data = api.gdk_pixbuf_read_pixels(dst) orelse return error.NoMemory;
        const stride: usize = @intCast(api.gdk_pixbuf_get_rowstride(dst));
        const n: usize = @intCast(api.gdk_pixbuf_get_n_channels(dst));
        const width: usize = @intCast(w.w);
        for (0..@intCast(w.h)) |y| {
            const from = data[y * stride ..];
            const to = out[y * width * 4 ..][0 .. width * 4];
            for (0..width) |x| {
                const p = from[x * n ..];
                const q = to[x * 4 ..][0..4];
                const a: u16 = if (n == 4) p[3] else 255;
                q[0] = mul(p[0], a);
                q[1] = mul(p[1], a);
                q[2] = mul(p[2], a);
                q[3] = @intCast(a);
            }
        }
    }

    pub fn find(self: *Doc, gpa: std.mem.Allocator, page_at: u32, text: [:0]const u8, out: *std.ArrayList(Rect)) !void {
        const doc = self.pdf orelse return;
        const page = api.poppler_document_get_page(doc, @intCast(page_at)) orelse return;
        defer api.g_object_unref(page);
        const list = api.poppler_page_find_text(page, text);
        defer api.g_list_free(list);
        const h = self.sizes[page_at].h;
        var it = list;
        while (it) |l| : (it = l.next) {
            const r: *lib.Rectangle = @ptrCast(@alignCast(l.data orelse continue));
            defer api.poppler_rectangle_free(r);
            out.append(gpa, .{ .x = r.x1, .y = h - r.y2, .w = r.x2 - r.x1, .h = r.y2 - r.y1 }) catch continue;
        }
    }

    pub fn selection(self: *Doc, gpa: std.mem.Allocator, page_at: u32, from: [2]f64, to: [2]f64, rects: ?*std.ArrayList(Rect), text: ?*std.ArrayList(u8)) !void {
        const doc = self.pdf orelse return;
        const page = api.poppler_document_get_page(doc, @intCast(page_at)) orelse return;
        defer api.g_object_unref(page);
        var r: lib.Rectangle = .{ .x1 = from[0], .y1 = from[1], .x2 = to[0], .y2 = to[1] };
        if (rects) |list| {
            const region = api.poppler_page_get_selected_region(page, 1, 0, &r) orelse return;
            defer api.cairo_region_destroy(region);
            for (0..@intCast(api.cairo_region_num_rectangles(region))) |i| {
                var q: lib.IntRect = undefined;
                api.cairo_region_get_rectangle(region, @intCast(i), &q);
                try list.append(gpa, .{ .x = @floatFromInt(q.x), .y = @floatFromInt(q.y), .w = @floatFromInt(q.w), .h = @floatFromInt(q.h) });
            }
        }
        if (text) |list| {
            const t = api.poppler_page_get_selected_text(page, 0, &r) orelse return;
            defer api.g_free(t);
            try list.appendSlice(gpa, std.mem.span(t));
        }
    }
};

const rebuild = "/NeedAppearances true";

fn keepLook(path: [:0]const u8) ?*anyopaque {
    const linux = std.os.linux;
    const rc = linux.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    const len = linux.lseek(fd, 0, linux.SEEK.END);
    if (linux.errno(len) != .SUCCESS or len == 0) return null;
    const map = std.posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .PRIVATE }, fd, 0) catch return null;
    defer std.posix.munmap(map);
    if (std.mem.indexOf(u8, map, "/AP") == null) return null;
    var any = false;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, map, at, rebuild)) |i| {
        @memcpy(map[i + rebuild.len - 4 ..][0..4], "null");
        at = i + rebuild.len;
        any = true;
    }
    return if (any) api.g_bytes_new(map.ptr, map.len) else null;
}

fn mul(c: u8, a: u16) u8 {
    return @intCast((@as(u16, c) * a + 127) / 255);
}

pub fn turnSize(s: Size, turn: u2) Size {
    return if (turn % 2 == 1) .{ .w = s.h, .h = s.w } else s;
}

pub fn turnRect(r: Rect, s: Size, turn: u2) Rect {
    return switch (turn) {
        0 => r,
        1 => .{ .x = s.h - r.y - r.h, .y = r.x, .w = r.h, .h = r.w },
        2 => .{ .x = s.w - r.x - r.w, .y = s.h - r.y - r.h, .w = r.w, .h = r.h },
        3 => .{ .x = r.y, .y = s.w - r.x - r.w, .w = r.h, .h = r.w },
    };
}

pub fn unturnPoint(p: [2]f64, s: Size, turn: u2) [2]f64 {
    return switch (turn) {
        0 => p,
        1 => .{ p[1], s.h - p[0] },
        2 => .{ s.w - p[0], s.h - p[1] },
        3 => .{ s.w - p[1], p[0] },
    };
}

test "turning back and forth" {
    const s: Size = .{ .w = 100, .h = 200 };
    for (0..4) |t| {
        const turn: u2 = @intCast(t);
        const r = turnRect(.{ .x = 10, .y = 30, .w = 0, .h = 0 }, s, turn);
        const p = unturnPoint(.{ r.x, r.y }, s, turn);
        try std.testing.expectEqual(@as(f64, 10), p[0]);
        try std.testing.expectEqual(@as(f64, 30), p[1]);
    }
}
