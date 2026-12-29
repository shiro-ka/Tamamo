const std = @import("std");
const preview = @import("preview.zig");

pub fn fourcc(comptime s: *const [4]u8) u32 {
    return @as(u32, s[0]) | @as(u32, s[1]) << 8 | @as(u32, s[2]) << 16 | @as(u32, s[3]) << 24;
}

const Device = opaque {};
const Bo = opaque {};
const Ptr = ?*anyopaque;

const Gbm = struct {
    gbm_create_device: *const fn (c_int) callconv(.c) ?*Device,
    gbm_device_destroy: *const fn (*Device) callconv(.c) void,
    gbm_bo_create: *const fn (*Device, u32, u32, u32, u32) callconv(.c) ?*Bo,
    gbm_bo_create_with_modifiers2: *const fn (*Device, u32, u32, u32, [*]const u64, c_uint, u32) callconv(.c) ?*Bo,
    gbm_bo_destroy: *const fn (*Bo) callconv(.c) void,
    gbm_bo_get_modifier: *const fn (*Bo) callconv(.c) u64,
    gbm_bo_get_plane_count: *const fn (*Bo) callconv(.c) c_int,
    gbm_bo_get_fd_for_plane: *const fn (*Bo, c_int) callconv(.c) c_int,
    gbm_bo_get_stride_for_plane: *const fn (*Bo, c_int) callconv(.c) u32,
    gbm_bo_get_offset: *const fn (*Bo, c_int) callconv(.c) u32,
};

const Egl = struct {
    eglGetProcAddress: *const fn ([*:0]const u8) callconv(.c) Ptr,
    eglGetPlatformDisplay: *const fn (u32, Ptr, ?[*]const isize) callconv(.c) Ptr,
    eglInitialize: *const fn (Ptr, ?*i32, ?*i32) callconv(.c) u32,
    eglTerminate: *const fn (Ptr) callconv(.c) u32,
    eglBindAPI: *const fn (u32) callconv(.c) u32,
    eglCreateContext: *const fn (Ptr, Ptr, Ptr, [*]const i32) callconv(.c) Ptr,
    eglDestroyContext: *const fn (Ptr, Ptr) callconv(.c) u32,
    eglMakeCurrent: *const fn (Ptr, Ptr, Ptr, Ptr) callconv(.c) u32,
};

const Gl = struct {
    glCreateShader: *const fn (u32) callconv(.c) u32,
    glShaderSource: *const fn (u32, i32, [*]const [*:0]const u8, ?[*]const i32) callconv(.c) void,
    glCompileShader: *const fn (u32) callconv(.c) void,
    glDeleteShader: *const fn (u32) callconv(.c) void,
    glCreateProgram: *const fn () callconv(.c) u32,
    glAttachShader: *const fn (u32, u32) callconv(.c) void,
    glBindAttribLocation: *const fn (u32, u32, [*:0]const u8) callconv(.c) void,
    glLinkProgram: *const fn (u32) callconv(.c) void,
    glGetProgramiv: *const fn (u32, u32, *i32) callconv(.c) void,
    glUseProgram: *const fn (u32) callconv(.c) void,
    glGetUniformLocation: *const fn (u32, [*:0]const u8) callconv(.c) i32,
    glUniform2f: *const fn (i32, f32, f32) callconv(.c) void,
    glGenTextures: *const fn (i32, *u32) callconv(.c) void,
    glDeleteTextures: *const fn (i32, *const u32) callconv(.c) void,
    glBindTexture: *const fn (u32, u32) callconv(.c) void,
    glTexParameteri: *const fn (u32, u32, i32) callconv(.c) void,
    glTexImage2D: *const fn (u32, i32, i32, i32, i32, i32, u32, u32, Ptr) callconv(.c) void,
    glGenFramebuffers: *const fn (i32, *u32) callconv(.c) void,
    glBindFramebuffer: *const fn (u32, u32) callconv(.c) void,
    glFramebufferTexture2D: *const fn (u32, u32, u32, u32, i32) callconv(.c) void,
    glCheckFramebufferStatus: *const fn (u32) callconv(.c) u32,
    glViewport: *const fn (i32, i32, i32, i32) callconv(.c) void,
    glDisable: *const fn (u32) callconv(.c) void,
    glVertexAttribPointer: *const fn (u32, i32, u32, u8, i32, Ptr) callconv(.c) void,
    glEnableVertexAttribArray: *const fn (u32) callconv(.c) void,
    glDrawArrays: *const fn (u32, i32, i32) callconv(.c) void,
    glReadPixels: *const fn (i32, i32, i32, i32, u32, u32, [*]u8) callconv(.c) void,
    glGetError: *const fn () callconv(.c) u32,
};

var gbm: Gbm = undefined;
var egl: Egl = undefined;
var gl: Gl = undefined;
var eglCreateImage: *const fn (Ptr, Ptr, u32, Ptr, [*]const i32) callconv(.c) Ptr = undefined;
var eglDestroyImage: *const fn (Ptr, Ptr) callconv(.c) u32 = undefined;
var imageToTexture: *const fn (u32, Ptr) callconv(.c) void = undefined;

fn fill(comptime T: type, out: *T, name: [*:0]const u8) bool {
    const so = std.c.dlopen(name, .{ .NOW = true }) orelse return false;
    inline for (@typeInfo(T).@"struct".field_names) |n| @field(out, n) = @ptrCast(@alignCast(std.c.dlsym(so, n) orelse return false));
    return true;
}

fn proc(out: anytype, name: [*:0]const u8) bool {
    out.* = @ptrCast(egl.eglGetProcAddress(name) orelse return false);
    return true;
}

const external = 0x8D65;
const corners = [_]f32{ -1, -1, 3, -1, -1, 3 };
const most_taps = 16;
const above = "attribute vec2 at; void main() { gl_Position = vec4(at, 0.0, 1.0); }";
const shrink =
    \\#extension GL_OES_EGL_image_external : require
    \\precision highp float;
    \\uniform samplerExternalOES big;
    \\uniform vec2 size;
    \\uniform vec2 taps;
    \\void main() {
    \\    vec2 base = floor(gl_FragCoord.xy);
    \\    vec4 sum = vec4(0.0);
    \\    for (int y = 0; y < 16; y++) {
    \\        if (float(y) >= taps.y) break;
    \\        for (int x = 0; x < 16; x++) {
    \\            if (float(x) >= taps.x) break;
    \\            sum += texture2D(big, (base + (vec2(float(x), float(y)) + 0.5) / taps) / size);
    \\        }
    \\    }
    \\    gl_FragColor = sum / (taps.x * taps.y);
    \\}
;

pub const Gpu = struct {
    fd: c_int,
    device: *Device,
    display: Ptr,
    context: Ptr,
    size_at: i32,
    taps_at: i32,
    canvas: u32 = 0,
    canvas_size: [2]u32 = .{ 0, 0 },
    frame: u32 = 0,

    pub fn open(dev: u64) ?Gpu {
        if (!fill(Gbm, &gbm, "libgbm.so.1") or !fill(Egl, &egl, "libEGL.so.1") or !fill(Gl, &gl, "libGLESv2.so.2")) return null;
        if (!proc(&eglCreateImage, "eglCreateImageKHR") or !proc(&eglDestroyImage, "eglDestroyImageKHR") or !proc(&imageToTexture, "glEGLImageTargetTexture2DOES")) return null;
        const fd = openNode(dev) orelse return null;
        const device = gbm.gbm_create_device(fd) orelse {
            _ = std.c.close(fd);
            return null;
        };
        var self: Gpu = .{ .fd = fd, .device = device, .display = null, .context = null, .size_at = 0, .taps_at = 0 };
        if (self.prepare()) return self;
        self.close();
        return null;
    }

    fn prepare(self: *Gpu) bool {
        self.display = egl.eglGetPlatformDisplay(0x31D7, self.device, null) orelse return false;
        if (egl.eglInitialize(self.display, null, null) == 0) return false;
        _ = egl.eglBindAPI(0x30A0);
        self.context = egl.eglCreateContext(self.display, null, null, &.{ 0x3098, 2, 0x3038 }) orelse return false;
        if (egl.eglMakeCurrent(self.display, null, null, self.context) == 0) return false;
        const program = gl.glCreateProgram();
        for ([_]u32{ 0x8B31, 0x8B30 }, [_][*:0]const u8{ above, shrink }) |kind, text| {
            const s = gl.glCreateShader(kind);
            gl.glShaderSource(s, 1, &.{text}, null);
            gl.glCompileShader(s);
            gl.glAttachShader(program, s);
            gl.glDeleteShader(s);
        }
        gl.glBindAttribLocation(program, 0, "at");
        gl.glLinkProgram(program);
        var ok: i32 = 0;
        gl.glGetProgramiv(program, 0x8B82, &ok);
        if (ok == 0) return false;
        gl.glUseProgram(program);
        self.size_at = gl.glGetUniformLocation(program, "size");
        self.taps_at = gl.glGetUniformLocation(program, "taps");
        gl.glDisable(0x0BE2);
        gl.glDisable(0x0BD0);
        gl.glEnableVertexAttribArray(0);
        gl.glVertexAttribPointer(0, 2, 0x1406, 0, 0, @constCast(&corners));
        gl.glGenFramebuffers(1, &self.frame);
        gl.glGenTextures(1, &self.canvas);
        return true;
    }

    pub fn close(self: *Gpu) void {
        if (self.display != null) {
            _ = egl.eglMakeCurrent(self.display, null, null, null);
            if (self.context != null) _ = egl.eglDestroyContext(self.display, self.context);
            _ = egl.eglTerminate(self.display);
        }
        gbm.gbm_device_destroy(self.device);
        _ = std.c.close(self.fd);
    }

    fn aim(self: *Gpu, w: u32, h: u32) bool {
        gl.glBindFramebuffer(0x8D40, self.frame);
        gl.glViewport(0, 0, @intCast(w), @intCast(h));
        if (self.canvas_size[0] == w and self.canvas_size[1] == h) return true;
        gl.glBindTexture(0x0DE1, self.canvas);
        gl.glTexImage2D(0x0DE1, 0, 0x1908, @intCast(w), @intCast(h), 0, 0x1908, 0x1401, null);
        gl.glTexParameteri(0x0DE1, 0x2801, 0x2600);
        gl.glFramebufferTexture2D(0x8D40, 0x8CE0, 0x0DE1, self.canvas, 0);
        self.canvas_size = .{ w, h };
        return gl.glCheckFramebufferStatus(0x8D40) == 0x8CD5;
    }
};

fn openNode(dev: u64) ?c_int {
    const linux = std.os.linux;
    const major = (dev >> 8 & 0xfff) | (dev >> 32 & ~@as(u64, 0xfff));
    const minor = (dev & 0xff) | (dev >> 12 & ~@as(u64, 0xff));
    var buf: [96]u8 = undefined;
    for (128..192) |n| {
        const mine = std.fmt.bufPrintSentinel(&buf, "/sys/dev/char/{d}:{d}/device/drm/renderD{d}", .{ major, minor, n }, 0) catch return null;
        if (linux.errno(linux.access(mine, 0)) != .SUCCESS) continue;
        const node = std.fmt.bufPrintSentinel(&buf, "/dev/dri/renderD{d}", .{n}, 0) catch return null;
        const rc = linux.open(node, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        return if (linux.errno(rc) == .SUCCESS) @intCast(rc) else null;
    }
    return null;
}

const no_modifier = 0x00ffffffffffffff;

pub const Plane = struct { fd: c_int = -1, offset: u32 = 0, stride: u32 = 0 };

pub const Picture = struct {
    bo: *Bo,
    w: u32,
    h: u32,
    modifier: u64,
    planes: [4]Plane = @splat(.{}),
    plane_n: usize = 0,
    image: Ptr = null,
    texture: u32 = 0,

    pub fn make(g: *Gpu, w: u32, h: u32, format: u32, modifiers: []const u64) ?Picture {
        var good: [64]u64 = undefined;
        var n: usize = 0;
        for (modifiers) |m| if (m != no_modifier) {
            good[n] = m;
            n += 1;
        };
        const rendering = 4;
        const bo = (if (n > 0) gbm.gbm_bo_create_with_modifiers2(g.device, w, h, format, &good, @intCast(n), rendering) else gbm.gbm_bo_create(g.device, w, h, format, rendering)) orelse return null;
        var self: Picture = .{ .bo = bo, .w = w, .h = h, .modifier = if (n > 0) gbm.gbm_bo_get_modifier(bo) else no_modifier };
        if (self.bind(g, format)) return self;
        self.free(g);
        return null;
    }

    fn bind(self: *Picture, g: *Gpu, format: u32) bool {
        const count = gbm.gbm_bo_get_plane_count(self.bo);
        if (count < 1 or count > 4) return false;
        const keys = [4][5]i32{ .{ 0x3272, 0x3273, 0x3274, 0x3443, 0x3444 }, .{ 0x3275, 0x3276, 0x3277, 0x3445, 0x3446 }, .{ 0x3278, 0x3279, 0x327A, 0x3447, 0x3448 }, .{ 0x3440, 0x3441, 0x3442, 0x3449, 0x344A } };
        var list: [7 + 4 * 10]i32 = undefined;
        list[0..6].* = .{ 0x3057, @intCast(self.w), 0x3056, @intCast(self.h), 0x3271, @bitCast(format) };
        var n: usize = 6;
        for (keys[0..@intCast(count)], 0..) |k, i| {
            const at: c_int = @intCast(i);
            const p: Plane = .{ .fd = gbm.gbm_bo_get_fd_for_plane(self.bo, at), .offset = gbm.gbm_bo_get_offset(self.bo, at), .stride = gbm.gbm_bo_get_stride_for_plane(self.bo, at) };
            if (p.fd < 0) return false;
            self.planes[i] = p;
            self.plane_n = i + 1;
            list[n..][0..6].* = .{ k[0], p.fd, k[1], @intCast(p.offset), k[2], @intCast(p.stride) };
            n += 6;
            if (self.modifier == no_modifier) continue;
            list[n..][0..4].* = .{ k[3], @bitCast(@as(u32, @truncate(self.modifier))), k[4], @bitCast(@as(u32, @intCast(self.modifier >> 32))) };
            n += 4;
        }
        list[n] = 0x3038;
        self.image = eglCreateImage(g.display, null, 0x3270, null, &list) orelse return false;
        gl.glGenTextures(1, &self.texture);
        gl.glBindTexture(external, self.texture);
        for ([_][2]u32{ .{ 0x2801, 0x2601 }, .{ 0x2800, 0x2601 }, .{ 0x2802, 0x812F }, .{ 0x2803, 0x812F } }) |p| gl.glTexParameteri(external, p[0], @intCast(p[1]));
        for (0..8) |_| if (gl.glGetError() == 0) break;
        imageToTexture(external, self.image);
        return gl.glGetError() == 0;
    }

    pub fn free(self: *Picture, g: *Gpu) void {
        if (self.texture != 0) gl.glDeleteTextures(1, &self.texture);
        if (self.image != null) _ = eglDestroyImage(g.display, self.image);
        for (self.planes[0..self.plane_n]) |p| _ = std.c.close(p.fd);
        gbm.gbm_bo_destroy(self.bo);
    }

    pub fn small(self: *Picture, g: *Gpu, size: [2]u32) ?preview.Thumb {
        const w, const h = size;
        if (!g.aim(w, h)) return null;
        gl.glUniform2f(g.size_at, @floatFromInt(w), @floatFromInt(h));
        gl.glUniform2f(g.taps_at, taps(self.w, w), taps(self.h, h));
        gl.glBindTexture(external, self.texture);
        gl.glDrawArrays(4, 0, 3);
        const out = std.heap.c_allocator.alloc(u8, @as(usize, w) * h * 4) catch return null;
        gl.glReadPixels(0, 0, @intCast(w), @intCast(h), 0x1908, 0x1401, out.ptr);
        if (gl.glGetError() == 0) return .{ .pixels = out, .w = w, .h = h };
        std.heap.c_allocator.free(out);
        return null;
    }
};

fn taps(from: u32, to: u32) f32 {
    const step = @as(f32, @floatFromInt(from)) / @as(f32, @floatFromInt(to));
    return std.math.clamp(@ceil(step / 2), 1, most_taps);
}

test taps {
    try std.testing.expectEqual(1, taps(100, 100));
    try std.testing.expectEqual(1, taps(200, 100));
    try std.testing.expectEqual(3, taps(500, 100));
    try std.testing.expectEqual(12, taps(1440, 60));
    try std.testing.expectEqual(16, taps(2160, 40));
}
