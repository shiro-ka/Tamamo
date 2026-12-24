const std = @import("std");

pub const Icon = union(enum) {
    image: []const u8,
    pixels: struct { rgba: []u8, width: u32, height: u32 },
};

pub const raster_size = 48;

const Rect = extern struct { x: f64, y: f64, w: f64, h: f64 };

const Svg = struct {
    new_from_data: *const fn ([*]const u8, usize, ?*anyopaque) callconv(.c) ?*anyopaque,
    render_document: *const fn (*anyopaque, *anyopaque, *const Rect, ?*anyopaque) callconv(.c) c_int,
    unref: *const fn (*anyopaque) callconv(.c) void,
    surface_create: *const fn (c_int, c_int, c_int) callconv(.c) ?*anyopaque,
    create: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    destroy: *const fn (*anyopaque) callconv(.c) void,
    surface_flush: *const fn (*anyopaque) callconv(.c) void,
    surface_data: *const fn (*anyopaque) callconv(.c) ?[*]u8,
    surface_stride: *const fn (*anyopaque) callconv(.c) c_int,
    surface_destroy: *const fn (*anyopaque) callconv(.c) void,

    fn load() ?Svg {
        const rsvg = std.c.dlopen("librsvg-2.so.2", .{ .NOW = true }) orelse return null;
        const gobject = std.c.dlopen("libgobject-2.0.so.0", .{ .NOW = true }) orelse return null;
        const cairo = std.c.dlopen("libcairo.so.2", .{ .NOW = true }) orelse return null;
        var out: Svg = undefined;
        inline for (.{
            .{ rsvg, "new_from_data", "rsvg_handle_new_from_data" },
            .{ rsvg, "render_document", "rsvg_handle_render_document" },
            .{ gobject, "unref", "g_object_unref" },
            .{ cairo, "surface_create", "cairo_image_surface_create" },
            .{ cairo, "create", "cairo_create" },
            .{ cairo, "destroy", "cairo_destroy" },
            .{ cairo, "surface_flush", "cairo_surface_flush" },
            .{ cairo, "surface_data", "cairo_image_surface_get_data" },
            .{ cairo, "surface_stride", "cairo_image_surface_get_stride" },
            .{ cairo, "surface_destroy", "cairo_surface_destroy" },
        }) |t| {
            const p = std.c.dlsym(t[0], t[2]) orelse return null;
            @field(out, t[1]) = @ptrCast(@alignCast(p));
        }
        return out;
    }

    pub fn render(self: Svg, gpa: std.mem.Allocator, svg: []const u8) ?Icon {
        const handle = self.new_from_data(svg.ptr, svg.len, null) orelse return null;
        defer self.unref(handle);
        const surface = self.surface_create(0, raster_size, raster_size) orelse return null;
        defer self.surface_destroy(surface);
        const cr = self.create(surface) orelse return null;
        const ok = self.render_document(handle, cr, &.{ .x = 0, .y = 0, .w = raster_size, .h = raster_size }, null);
        self.destroy(cr);
        if (ok == 0) return null;
        self.surface_flush(surface);
        const data = self.surface_data(surface) orelse return null;
        const stride: usize = @intCast(self.surface_stride(surface));
        const rgba = gpa.alloc(u8, raster_size * raster_size * 4) catch return null;
        for (0..raster_size) |y| for (0..raster_size) |x| {
            const src = data[y * stride + x * 4 ..][0..4];
            const dst = rgba[(y * raster_size + x) * 4 ..][0..4];
            dst.* = .{ src[2], src[1], src[0], src[3] };
        };
        return .{ .pixels = .{ .rgba = rgba, .width = raster_size, .height = raster_size } };
    }
};

const icon_subdirs = [_][]const u8{ "apps/48", "apps/64", "apps/32", "scalable/apps", "48x48/apps", "64x64/apps", "128x128/apps", "256x256/apps", "32x32/apps", "preferences/32" };
const exts = [_][]const u8{ ".svg", ".png" };

pub const Finder = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    theme: []const u8 = "breeze",
    bases: [4][]const u8 = undefined,
    bases_len: usize = 0,
    svg: ?Svg = null,
    cache: std.StringHashMapUnmanaged(?Icon) = .empty,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) Finder {
        const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "/";
        var f: Finder = .{ .gpa = gpa, .io = io, .home = home, .svg = Svg.load() };
        if (f.kdeTheme()) |t| f.theme = t;
        for ([_][]const u8{ ".local/share/icons", ".local/share/flatpak/exports/share/icons" }) |rel| {
            f.bases[f.bases_len] = std.fs.path.join(gpa, &.{ home, rel }) catch continue;
            f.bases_len += 1;
        }
        for ([_][]const u8{ "/var/lib/flatpak/exports/share/icons", "/usr/share/icons" }) |abs| {
            f.bases[f.bases_len] = abs;
            f.bases_len += 1;
        }
        return f;
    }

    pub fn find(self: *Finder, icon_name: []const u8, app_id: []const u8) ?Icon {
        var key_buf: [256]u8 = undefined;
        const key = std.fmt.bufPrint(&key_buf, "{s}|{s}", .{ icon_name, app_id }) catch return null;
        if (self.cache.get(key)) |hit| return hit;
        const found = self.lookup(icon_name, app_id);
        const owned = self.gpa.dupe(u8, key) catch return found;
        self.cache.put(self.gpa, owned, found) catch self.gpa.free(owned);
        return found;
    }

    fn lookup(self: *Finder, icon_name: []const u8, app_id: []const u8) ?Icon {
        if (icon_name.len > 0) if (self.byName(icon_name)) |i| return i;
        if (app_id.len == 0) return null;
        var buf: [256]u8 = undefined;
        if (self.desktopIcon(app_id, &buf)) |name| if (self.byName(name)) |i| return i;
        if (self.byName(app_id)) |i| return i;
        var lower: [128]u8 = undefined;
        if (app_id.len <= lower.len) {
            const l = std.ascii.lowerString(&lower, app_id);
            if (!std.mem.eql(u8, l, app_id)) if (self.byName(l)) |i| return i;
        }
        return null;
    }

    fn byName(self: *Finder, name: []const u8) ?Icon {
        if (std.fs.path.isAbsolute(name)) return self.load(name);
        const bases = self.bases[0..self.bases_len];
        const themes = [_][]const u8{ self.theme, "breeze", "hicolor" };
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        for (themes, 0..) |theme, ti| {
            if (ti > 0 and std.mem.eql(u8, theme, self.theme)) continue;
            for (bases) |base| for (icon_subdirs) |sub| for (exts) |ext| {
                const path = std.fmt.bufPrint(&path_buf, "{s}/{s}/{s}/{s}{s}", .{ base, theme, sub, name, ext }) catch continue;
                if (self.load(path)) |i| return i;
            };
        }
        for (exts) |ext| {
            const path = std.fmt.bufPrint(&path_buf, "/usr/share/pixmaps/{s}{s}", .{ name, ext }) catch continue;
            if (self.load(path)) |i| return i;
        }
        return null;
    }

    fn load(self: *Finder, path: []const u8) ?Icon {
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.gpa, .limited(4 << 20)) catch return null;
        if (std.mem.endsWith(u8, path, ".svg")) {
            defer self.gpa.free(bytes);
            const svg = self.svg orelse return null;
            return svg.render(self.gpa, bytes);
        }
        return .{ .image = bytes };
    }

    fn desktopIcon(self: *Finder, app_id: []const u8, out: []u8) ?[]const u8 {
        const dirs = [_][]const u8{ ".local/share/applications", ".local/share/flatpak/exports/share/applications", "/var/lib/flatpak/exports/share/applications", "/usr/share/applications" };
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        for (dirs) |dir| {
            const path = if (dir[0] == '/')
                std.fmt.bufPrint(&path_buf, "{s}/{s}.desktop", .{ dir, app_id }) catch continue
            else
                std.fmt.bufPrint(&path_buf, "{s}/{s}/{s}.desktop", .{ self.home, dir, app_id }) catch continue;
            const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.gpa, .limited(1 << 16)) catch continue;
            defer self.gpa.free(bytes);
            if (iconLine(bytes)) |v| {
                if (v.len > out.len) return null;
                @memcpy(out[0..v.len], v);
                return out[0..v.len];
            }
        }
        return null;
    }

    fn kdeTheme(self: *Finder) ?[]const u8 {
        const path = std.fs.path.join(self.gpa, &.{ self.home, ".config/kdeglobals" }) catch return null;
        defer self.gpa.free(path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.gpa, .limited(1 << 18)) catch return null;
        defer self.gpa.free(bytes);
        var in_icons = false;
        var it = std.mem.splitScalar(u8, bytes, '\n');
        while (it.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \r\t");
            if (line.len > 0 and line[0] == '[') {
                in_icons = std.mem.eql(u8, line, "[Icons]");
                continue;
            }
            if (in_icons and std.mem.startsWith(u8, line, "Theme=")) return self.gpa.dupe(u8, line["Theme=".len..]) catch null;
        }
        return null;
    }
};

fn iconLine(bytes: []const u8) ?[]const u8 {
    var in_entry = false;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len > 0 and line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (in_entry and std.mem.startsWith(u8, line, "Icon=")) return line["Icon=".len..];
    }
    return null;
}

test "iconLine reads only the main entry" {
    const text = "[Desktop Entry]\nName=Konsole\nIcon=utilities-terminal\n[Desktop Action NewWindow]\nIcon=window-new\n";
    try std.testing.expectEqualStrings("utilities-terminal", iconLine(text).?);
    const later = "[Desktop Action A]\nIcon=a\n[Desktop Entry]\nIcon=b\n";
    try std.testing.expectEqualStrings("b", iconLine(later).?);
    try std.testing.expect(iconLine("[Desktop Entry]\nName=x\n") == null);
}
