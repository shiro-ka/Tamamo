const std = @import("std");
const c = @import("c");
const tokens = @import("tamamo_tokens");
const config = @import("tamamo_config");
const gltf = @import("gltf.zig");
const layer = @import("tamamo_wl");
const visible = @import("visible.zig");
const looks = @import("look.zig");
const desktop = @import("tamamo_desktop");

var wake_type: u32 = 0;

fn wakeLoop() void {
    var e = std.mem.zeroes(c.SDL_Event);
    e.type = wake_type;
    _ = c.SDL_PushEvent(&e);
}

const GL_COLOR_BUFFER_BIT = 0x4000;
const GL_DEPTH_BUFFER_BIT = 0x0100;
const GL_DEPTH_TEST = 0x0B71;
const GL_SCISSOR_TEST = 0x0C11;
const GL_TRIANGLES = 0x0004;
const GL_POINTS = 0x0000;
const GL_BLEND = 0x0BE2;
const GL_LESS = 0x0201;
const GL_LEQUAL = 0x0203;
const GL_SRC_ALPHA = 0x0302;
const GL_ONE = 1;
const GL_FLOAT = 0x1406;
const GL_ARRAY_BUFFER = 0x8892;
const GL_STATIC_DRAW = 0x88E4;
const GL_VERTEX_SHADER = 0x8B31;
const GL_FRAGMENT_SHADER = 0x8B30;
const GL_COMPILE_STATUS = 0x8B81;
const GL_LINK_STATUS = 0x8B82;

const Gl = struct {
    glViewport: *const fn (i32, i32, i32, i32) callconv(.c) void,
    glClearColor: *const fn (f32, f32, f32, f32) callconv(.c) void,
    glClear: *const fn (u32) callconv(.c) void,
    glEnable: *const fn (u32) callconv(.c) void,
    glDisable: *const fn (u32) callconv(.c) void,
    glScissor: *const fn (i32, i32, i32, i32) callconv(.c) void,
    glCreateShader: *const fn (u32) callconv(.c) u32,
    glShaderSource: *const fn (u32, i32, [*]const [*:0]const u8, ?*const i32) callconv(.c) void,
    glCompileShader: *const fn (u32) callconv(.c) void,
    glGetShaderiv: *const fn (u32, u32, *i32) callconv(.c) void,
    glGetShaderInfoLog: *const fn (u32, i32, ?*i32, [*]u8) callconv(.c) void,
    glCreateProgram: *const fn () callconv(.c) u32,
    glAttachShader: *const fn (u32, u32) callconv(.c) void,
    glLinkProgram: *const fn (u32) callconv(.c) void,
    glGetProgramiv: *const fn (u32, u32, *i32) callconv(.c) void,
    glGetProgramInfoLog: *const fn (u32, i32, ?*i32, [*]u8) callconv(.c) void,
    glUseProgram: *const fn (u32) callconv(.c) void,
    glGenBuffers: *const fn (i32, *u32) callconv(.c) void,
    glBindBuffer: *const fn (u32, u32) callconv(.c) void,
    glBufferData: *const fn (u32, isize, ?*const anyopaque, u32) callconv(.c) void,
    glDeleteBuffers: *const fn (i32, *const u32) callconv(.c) void,
    glDeleteVertexArrays: *const fn (i32, *const u32) callconv(.c) void,
    glGenVertexArrays: *const fn (i32, *u32) callconv(.c) void,
    glBindVertexArray: *const fn (u32) callconv(.c) void,
    glVertexAttribPointer: *const fn (u32, i32, u32, u8, i32, ?*const anyopaque) callconv(.c) void,
    glEnableVertexAttribArray: *const fn (u32) callconv(.c) void,
    glGetUniformLocation: *const fn (u32, [*:0]const u8) callconv(.c) i32,
    glDeleteProgram: *const fn (u32) callconv(.c) void,
    glDeleteShader: *const fn (u32) callconv(.c) void,
    glBlendFunc: *const fn (u32, u32) callconv(.c) void,
    glDepthFunc: *const fn (u32) callconv(.c) void,
    glDepthMask: *const fn (u8) callconv(.c) void,
    glUniform1f: *const fn (i32, f32) callconv(.c) void,
    glUniform3f: *const fn (i32, f32, f32, f32) callconv(.c) void,
    glUniform4f: *const fn (i32, f32, f32, f32, f32) callconv(.c) void,
    glUniformMatrix4fv: *const fn (i32, i32, u8, *const [16]f32) callconv(.c) void,
    glDrawArrays: *const fn (u32, i32, i32) callconv(.c) void,
};

var gl: Gl = undefined;

fn loadGl() !void {
    inline for (@typeInfo(Gl).@"struct".field_names) |name| {
        const proc = c.SDL_GL_GetProcAddress(name) orelse {
            std.debug.print("GL の関数が見つからない: {s}\n", .{name});
            return error.GlLoad;
        };
        @field(gl, name) = @ptrCast(proc);
    }
}

fn compile(kind: u32, src: [*:0]const u8) !u32 {
    const sh = gl.glCreateShader(kind);
    const srcs = [_][*:0]const u8{src};
    gl.glShaderSource(sh, 1, &srcs, null);
    gl.glCompileShader(sh);
    var ok: i32 = 0;
    gl.glGetShaderiv(sh, GL_COMPILE_STATUS, &ok);
    if (ok == 0) {
        var buf: [2048]u8 = undefined;
        var len: i32 = 0;
        gl.glGetShaderInfoLog(sh, buf.len, &len, &buf);
        std.debug.print("シェーダーの組み立てに失敗:\n{s}\n", .{buf[0..@intCast(len)]});
        return error.Shader;
    }
    return sh;
}

fn makeProgram(vertex: [*:0]const u8, fragment: [*:0]const u8) !u32 {
    const prog = gl.glCreateProgram();
    errdefer gl.glDeleteProgram(prog);
    for ([_]u32{ GL_VERTEX_SHADER, GL_FRAGMENT_SHADER }, [_][*:0]const u8{ vertex, fragment }) |kind, src| {
        const sh = try compile(kind, src);
        gl.glAttachShader(prog, sh);
        gl.glDeleteShader(sh);
    }
    gl.glLinkProgram(prog);
    var ok: i32 = 0;
    gl.glGetProgramiv(prog, GL_LINK_STATUS, &ok);
    if (ok == 0) {
        var buf: [2048]u8 = undefined;
        var len: i32 = 0;
        gl.glGetProgramInfoLog(prog, buf.len, &len, &buf);
        std.debug.print("シェーダーのつなぎに失敗:\n{s}\n", .{buf[0..@intCast(len)]});
        return error.Shader;
    }
    return prog;
}

const Program = struct {
    id: u32,
    viewproj: i32,
    fish: i32,
    swim: i32,
    dot: i32,
    cam: i32,
    water: i32,
    view: i32,
    time: i32,

    fn init(vertex: [*:0]const u8, fragment: [*:0]const u8) !Program {
        var p: Program = undefined;
        p.id = try makeProgram(vertex, fragment);
        inline for (@typeInfo(Program).@"struct".field_names) |name| {
            if (comptime !std.mem.eql(u8, name, "id")) @field(p, name) = gl.glGetUniformLocation(p.id, "u_" ++ name);
        }
        return p;
    }
};

const Scene = struct {
    name: looks.Name,
    look: looks.Look,
    solid: Program,
    back: ?Program = null,
    dot: ?Program = null,
    dots: Mesh = .{ .vao = 0, .count = 0 },

    fn init(gpa: std.mem.Allocator, name: looks.Name) !Scene {
        const look = looks.of(name);
        var s: Scene = .{ .name = name, .look = look, .solid = try .init(looks.vertex, look.solid) };
        errdefer s.deinit();
        if (look.back) |src| s.back = try .init(looks.back_vertex, src);
        if (look.dots > 0) {
            s.dot = try .init(looks.vertex, looks.dot);
            const verts = try buildDots(gpa, look.dots);
            defer gpa.free(verts);
            s.dots = upload(verts);
        }
        return s;
    }

    fn deinit(self: *Scene) void {
        gl.glDeleteProgram(self.solid.id);
        if (self.back) |p| gl.glDeleteProgram(p.id);
        if (self.dot) |p| gl.glDeleteProgram(p.id);
        if (self.dots.vao != 0) free(self.dots);
    }
};

fn buildDots(gpa: std.mem.Allocator, n: u32) ![]Vertex {
    const verts = try gpa.alloc(Vertex, n);
    var prng = std.Random.DefaultPrng.init(11);
    const rnd = prng.random();
    for (verts) |*v| v.* = .{
        .pos = .{ (rnd.float(f32) * 2 - 1) * (half_x + 7), rnd.float(f32) * 9 - 3, rnd.float(f32) * 14 - 10 },
        .col = .{ 0.45, 0.8, 0.85 },
    };
    return verts;
}

fn wantedLook(gpa: std.mem.Allocator, io: std.Io) looks.Name {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return desktop.load(arena.allocator(), io).tank.look;
}

const Vertex = gltf.Vertex;

const ring_x = [_]f32{ 0.42, 0.25, 0.0, -0.25, -0.42 };
const ring_h = [_]f32{ 0.10, 0.17, 0.19, 0.13, 0.05 };
const ring_w = [_]f32{ 0.06, 0.09, 0.10, 0.07, 0.03 };
const sides = 6;

fn fishColor(y: f32) [3]f32 {
    const back = [3]f32{ 0.95, 0.45, 0.25 };
    const belly = [3]f32{ 1.0, 0.85, 0.7 };
    const t = std.math.clamp(0.5 + y * 2.5, 0.0, 1.0);
    return .{ belly[0] + (back[0] - belly[0]) * t, belly[1] + (back[1] - belly[1]) * t, belly[2] + (back[2] - belly[2]) * t };
}

fn ringPoint(r: usize, k: usize) [3]f32 {
    const a = @as(f32, @floatFromInt(k)) * std.math.tau / sides;
    return .{ ring_x[r], @cos(a) * ring_h[r], @sin(a) * ring_w[r] };
}

fn pushTri(list: *std.ArrayList(Vertex), gpa: std.mem.Allocator, a: [3]f32, b: [3]f32, d: [3]f32) !void {
    for ([_][3]f32{ a, b, d }) |p| try list.append(gpa, .{ .pos = p, .col = fishColor(p[1]) });
}

fn buildFish(gpa: std.mem.Allocator) !std.ArrayList(Vertex) {
    var list: std.ArrayList(Vertex) = .empty;
    const nose = [3]f32{ 0.55, 0.0, 0.0 };
    for (0..sides) |k| {
        try pushTri(&list, gpa, nose, ringPoint(0, k), ringPoint(0, (k + 1) % sides));
    }
    for (0..ring_x.len - 1) |r| {
        for (0..sides) |k| {
            const a = ringPoint(r, k);
            const b = ringPoint(r, (k + 1) % sides);
            const d = ringPoint(r + 1, k);
            const e = ringPoint(r + 1, (k + 1) % sides);
            try pushTri(&list, gpa, a, d, b);
            try pushTri(&list, gpa, b, d, e);
        }
    }
    const tail_root = [3]f32{ -0.42, 0.0, 0.0 };
    try pushTri(&list, gpa, tail_root, .{ -0.68, 0.2, 0.0 }, .{ -0.6, 0.0, 0.0 });
    try pushTri(&list, gpa, tail_root, .{ -0.6, 0.0, 0.0 }, .{ -0.68, -0.2, 0.0 });
    try pushTri(&list, gpa, .{ 0.1, 0.18, 0.0 }, .{ -0.12, 0.3, 0.0 }, .{ -0.18, 0.13, 0.0 });
    return list;
}

fn buildFloor(gpa: std.mem.Allocator) !std.ArrayList(Vertex) {
    var list: std.ArrayList(Vertex) = .empty;
    const sand = [3]f32{ 0.55, 0.5, 0.38 };
    const y: f32 = -3.0;
    const nx = 24;
    const nz = 8;
    const size_x: f32 = 72.0;
    const size_z: f32 = 24.0;
    var prng = std.Random.DefaultPrng.init(7);
    const rnd = prng.random();
    var heights: [nx + 1][nz + 1]f32 = undefined;
    for (&heights) |*row| {
        for (row) |*h| h.* = y + rnd.float(f32) * 0.35;
    }
    for (0..nx) |i| {
        for (0..nz) |j| {
            const x0 = -size_x / 2 + size_x * @as(f32, @floatFromInt(i)) / nx;
            const x1 = -size_x / 2 + size_x * @as(f32, @floatFromInt(i + 1)) / nx;
            const z0 = -size_z / 2 + size_z * @as(f32, @floatFromInt(j)) / nz;
            const z1 = -size_z / 2 + size_z * @as(f32, @floatFromInt(j + 1)) / nz;
            const a = [3]f32{ x0, heights[i][j], z0 };
            const b = [3]f32{ x1, heights[i + 1][j], z0 };
            const d = [3]f32{ x0, heights[i][j + 1], z1 };
            const e = [3]f32{ x1, heights[i + 1][j + 1], z1 };
            for ([_][3]f32{ a, d, b, b, d, e }) |p| try list.append(gpa, .{ .pos = p, .col = sand });
        }
    }
    return list;
}

const Mesh = struct { vao: u32, vbo: u32 = 0, count: i32 };

fn free(m: Mesh) void {
    gl.glDeleteBuffers(1, &m.vbo);
    gl.glDeleteVertexArrays(1, &m.vao);
}

fn upload(verts: []const Vertex) Mesh {
    var vao: u32 = 0;
    var vbo: u32 = 0;
    gl.glGenVertexArrays(1, &vao);
    gl.glBindVertexArray(vao);
    gl.glGenBuffers(1, &vbo);
    gl.glBindBuffer(GL_ARRAY_BUFFER, vbo);
    gl.glBufferData(GL_ARRAY_BUFFER, @intCast(verts.len * @sizeOf(Vertex)), verts.ptr, GL_STATIC_DRAW);
    gl.glVertexAttribPointer(0, 3, GL_FLOAT, 0, @sizeOf(Vertex), @ptrFromInt(@offsetOf(Vertex, "pos")));
    gl.glEnableVertexAttribArray(0);
    gl.glVertexAttribPointer(1, 3, GL_FLOAT, 0, @sizeOf(Vertex), @ptrFromInt(@offsetOf(Vertex, "col")));
    gl.glEnableVertexAttribArray(1);
    return .{ .vao = vao, .vbo = vbo, .count = @intCast(verts.len) };
}

fn perspective(fovy: f32, aspect: f32, near: f32, far: f32) [16]f32 {
    const f = 1.0 / @tan(fovy / 2.0);
    return .{
        f / aspect, 0, 0,                               0,
        0,          f, 0,                               0,
        0,          0, (far + near) / (near - far),     -1,
        0,          0, 2.0 * far * near / (near - far), 0,
    };
}

fn translateZ(z: f32, y: f32) [16]f32 {
    return .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -y, -z, 1 };
}

fn mul(a: [16]f32, b: [16]f32) [16]f32 {
    var r: [16]f32 = undefined;
    for (0..4) |col| {
        for (0..4) |row| {
            var sum: f32 = 0;
            for (0..4) |k| sum += a[k * 4 + row] * b[col * 4 + k];
            r[col * 4 + row] = sum;
        }
    }
    return r;
}

var half_x: f32 = 6.0;
const bounds_min = [3]f32{ -6.0, -2.3, -6.0 };
const bounds_max = [3]f32{ 6.0, 2.5, 2.0 };

const Fish = struct {
    pos: [3]f32,
    heading: f32,
    target: [3]f32,
    speed: f32,
    phase: f32,
    scale: f32,
    retarget_in: f32,

    fn pickTarget(self: *Fish, rnd: std.Random) void {
        self.target[0] = (rnd.float(f32) * 2.0 - 1.0) * half_x;
        for (1..3) |i| self.target[i] = bounds_min[i] + rnd.float(f32) * (bounds_max[i] - bounds_min[i]);
        self.retarget_in = 4.0 + rnd.float(f32) * 6.0;
    }

    fn update(self: *Fish, dt: f32, rnd: std.Random) void {
        self.retarget_in -= dt;
        const dx = self.target[0] - self.pos[0];
        const dz = self.target[2] - self.pos[2];
        if (self.retarget_in <= 0 or dx * dx + dz * dz < 0.5) self.pickTarget(rnd);
        const want = std.math.atan2(dz, dx);
        var diff = want - self.heading;
        while (diff > std.math.pi) diff -= std.math.tau;
        while (diff < -std.math.pi) diff += std.math.tau;
        self.heading += std.math.clamp(diff, -0.8 * dt, 0.8 * dt);
        self.pos[0] += @cos(self.heading) * self.speed * dt;
        self.pos[2] += @sin(self.heading) * self.speed * dt;
        self.pos[1] += std.math.clamp(self.target[1] - self.pos[1], -0.2, 0.2) * dt;
        self.phase = @mod(self.phase + dt * (3.0 + self.speed * 6.0), std.math.tau);
    }
};

fn loadModel(gpa: std.mem.Allocator) ?[]Vertex {
    const path = std.c.getenv("TANK_MODEL") orelse return null;
    var size: usize = 0;
    const data = c.SDL_LoadFile(path, &size) orelse {
        std.debug.print("モデルを開けない: {s}: {s}\n", .{ path, c.SDL_GetError() });
        return null;
    };
    defer c.SDL_free(data);
    const bytes = @as([*]const u8, @ptrCast(data))[0..size];
    return gltf.load(gpa, bytes) catch |err| {
        std.debug.print("モデルを読めない: {s}: {s}\n", .{ path, @errorName(err) });
        return null;
    };
}

fn envInt(name: [*:0]const u8, default: u32) u32 {
    const v = std.c.getenv(name) orelse return default;
    return std.fmt.parseInt(u32, std.mem.span(v), 10) catch default;
}

fn cpuNs() u64 {
    var ru: std.c.rusage = undefined;
    _ = std.c.getrusage(0, &ru);
    const u: u64 = @intCast(ru.utime.sec * 1_000_000_000 + ru.utime.usec * 1000);
    const s: u64 = @intCast(ru.stime.sec * 1_000_000_000 + ru.stime.usec * 1000);
    return u + s;
}

fn ev(x: anytype) u32 {
    return @intCast(x);
}

fn unit(v: u8) f32 {
    return @as(f32, @floatFromInt(v)) / 255.0;
}

const max_walls = 8;

const Wall = struct {
    win: *c.SDL_Window,
    surf: ?layer.Surface = null,
    drawn_at: u64 = 0,
    rect: visible.Rect,
    shown: Shown = .{},
    bare: Shown = .{},
    veiled: bool = false,
    trail: Marks = .{},
    told_at: u64 = 0,
    full: bool = true,
    ready: bool = false,

    fn logicalWidth(self: *const Wall) i32 {
        return self.rect.x1 - self.rect.x0;
    }
};

const Walls = struct {
    items: [max_walls]Wall = undefined,
    len: usize = 0,
    span: visible.Rect = .{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 },

    fn slice(self: *Walls) []Wall {
        return self.items[0..self.len];
    }

    fn updateSpan(self: *Walls) void {
        if (self.len == 0) return;
        var b = self.items[0].rect;
        for (self.items[1..self.len]) |w| {
            b.x0 = @min(b.x0, w.rect.x0);
            b.y0 = @min(b.y0, w.rect.y0);
            b.x1 = @max(b.x1, w.rect.x1);
            b.y1 = @max(b.y1, w.rect.y1);
        }
        self.span = b;
        const aspect = @as(f32, @floatFromInt(b.x1 - b.x0)) / @as(f32, @floatFromInt(@max(b.y1 - b.y0, 1)));
        half_x = @max(6.0, 3.75 * aspect);
    }

    fn create(self: *Walls, shell: ?*layer.Shell) !void {
        self.len = 0;
        const sh = shell orelse {
            const win = c.SDL_CreateWindow("Tamamo Tank", 960, 600, c.SDL_WINDOW_OPENGL | c.SDL_WINDOW_RESIZABLE) orelse return error.Sdl;
            self.items[0] = .{ .win = win, .rect = .{ .x0 = 0, .y0 = 0, .x1 = 960, .y1 = 600 } };
            self.len = 1;
            self.updateSpan();
            return;
        };
        var count: c_int = 0;
        const ids = c.SDL_GetDisplays(&count) orelse return error.Sdl;
        defer c.SDL_free(ids);
        for (ids[0..@intCast(count)]) |id| {
            if (self.len == max_walls) break;
            var b: c.SDL_Rect = undefined;
            if (!c.SDL_GetDisplayBounds(id, &b)) continue;
            const output = c.SDL_GetPointerProperty(c.SDL_GetDisplayProperties(id), c.SDL_PROP_DISPLAY_WAYLAND_WL_OUTPUT_POINTER, null) orelse continue;
            const win = wallWindow(b.w, b.h) orelse return error.Sdl;
            const surface = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(win), c.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null) orelse {
                c.SDL_DestroyWindow(win);
                return error.Sdl;
            };
            const w = &self.items[self.len];
            w.* = .{ .win = win, .surf = @as(layer.Surface, undefined), .rect = .{ .x0 = b.x, .y0 = b.y, .x1 = b.x + b.w, .y1 = b.y + b.h } };
            if (!sh.wrap(surface, .{ .layer = if (onTamamo()) .background else .bottom, .namespace = "tamamo-tank", .output = output, .click_through = true }, &w.surf.?)) {
                c.SDL_DestroyWindow(win);
                continue;
            }
            self.len += 1;
        }
        self.updateSpan();
    }

    fn destroy(self: *Walls) void {
        for (self.slice()) |*w| {
            if (w.surf) |*s| s.destroy();
            c.SDL_DestroyWindow(w.win);
        }
        self.len = 0;
    }
};

fn onTamamo() bool {
    const name = std.c.getenv("XDG_CURRENT_DESKTOP") orelse return false;
    return std.mem.indexOf(u8, std.mem.span(name), "tamamo") != null;
}

fn wallWindow(w: c_int, h: c_int) ?*c.SDL_Window {
    const props = c.SDL_CreateProperties();
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN, true);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_OPENGL_BOOLEAN, true);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_HIGH_PIXEL_DENSITY_BOOLEAN, true);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, w);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, h);
    _ = c.SDL_SetStringProperty(props, c.SDL_PROP_WINDOW_CREATE_TITLE_STRING, "Tamamo Tank");
    return c.SDL_CreateWindowWithProperties(props);
}

fn prepareGl(walls: *Walls, ctx: c.SDL_GLContext) void {
    for (walls.slice()) |w| {
        if (!c.SDL_GL_MakeCurrent(w.win, ctx)) std.debug.print("SDL_GL_MakeCurrent: {s}\n", .{c.SDL_GetError()});
        _ = c.SDL_GL_SetSwapInterval(0);
    }
}

const max_marks = 64;
const max_spots = 6;
const grid = 32;
const Marks = struct {
    rects: [max_marks]visible.Rect = undefined,
    len: usize = 0,

    fn add(self: *Marks, r: visible.Rect) bool {
        if (r.empty()) return true;
        if (self.len == max_marks) return false;
        self.rects[self.len] = r;
        self.len += 1;
        return true;
    }
};

var swapPart: ?*const fn (?*anyopaque, ?*anyopaque, [*]const c_int, c_int) callconv(.c) c_uint = null;

fn findSwap() void {
    for ([_][*:0]const u8{ "eglSwapBuffersWithDamageKHR", "eglSwapBuffersWithDamageEXT" }) |name| if (c.SDL_EGL_GetProcAddress(name)) |f| {
        swapPart = @ptrCast(f);
        return;
    };
}

fn swap(win: *c.SDL_Window, marks: ?*const Marks, scale: f32, w: i32, h: i32) void {
    const m = marks orelse {
        _ = c.SDL_GL_SwapWindow(win);
        return;
    };
    const f = swapPart orelse {
        _ = c.SDL_GL_SwapWindow(win);
        return;
    };
    var flat: [max_marks * 4]c_int = undefined;
    var n: usize = 0;
    for (m.rects[0..m.len]) |b| {
        const x0 = std.math.clamp(@as(i32, @intFromFloat(@floor(@as(f32, @floatFromInt(b.x0)) * scale))), 0, w);
        const x1 = std.math.clamp(@as(i32, @intFromFloat(@ceil(@as(f32, @floatFromInt(b.x1)) * scale))), 0, w);
        const y0 = std.math.clamp(@as(i32, @intFromFloat(@floor(@as(f32, @floatFromInt(b.y0)) * scale))), 0, h);
        const y1 = std.math.clamp(@as(i32, @intFromFloat(@ceil(@as(f32, @floatFromInt(b.y1)) * scale))), 0, h);
        if (x1 <= x0 or y1 <= y0) continue;
        flat[n * 4 ..][0..4].* = .{ x0, h - y1, x1 - x0, y1 - y0 };
        n += 1;
    }
    if (n == 0) flat[0..4].* = .{ 0, 0, 1, 1 };
    if (f(c.SDL_EGL_GetCurrentDisplay(), c.SDL_EGL_GetWindowSurface(win), &flat, @intCast(@max(n, 1))) == 0) {
        swapPart = null;
        _ = c.SDL_GL_SwapWindow(win);
    }
}

fn fishMarks(fishes: []const Fish, viewproj: [16]f32, w: f32, h: f32) ?Marks {
    var out: Marks = .{};
    for (fishes) |f| {
        const reach = 0.85 * f.scale;
        const along = (0.72 * @abs(@cos(f.heading)) + 0.24 * @abs(@sin(f.heading))) * f.scale;
        const tall = 0.32 * f.scale;
        const depth = viewproj[3] * f.pos[0] + viewproj[7] * f.pos[1] + viewproj[11] * f.pos[2] + viewproj[15];
        if (depth <= reach + 0.1) return null;
        const x = (viewproj[0] * f.pos[0] + viewproj[4] * f.pos[1] + viewproj[8] * f.pos[2] + viewproj[12]) / depth;
        const y = (viewproj[1] * f.pos[0] + viewproj[5] * f.pos[1] + viewproj[9] * f.pos[2] + viewproj[13]) / depth;
        const rx = (@abs(viewproj[0]) * along) / (depth - reach) * w / 2 + 2;
        const ry = (@abs(viewproj[5]) * tall) / (depth - reach) * h / 2 + 2;
        const cx = (x + 1) / 2 * w;
        const cy = (1 - y) / 2 * h;
        if (cx + rx < 0 or cx - rx > w or cy + ry < 0 or cy - ry > h) continue;
        if (!out.add(.{ .x0 = @intFromFloat(@floor(cx - rx)), .x1 = @intFromFloat(@ceil(cx + rx)), .y0 = @intFromFloat(@floor(cy - ry)), .y1 = @intFromFloat(@ceil(cy + ry)) })) return null;
    }
    return out;
}

fn changed(wall: *Wall, fishes: []const Fish, viewproj: [16]f32, now: u64) ?Marks {
    var out: Marks = .{};
    if (!wall.veiled or !behind) for (wall.bare.rects[0..wall.bare.len]) |b| if (!out.add(b)) return null;
    if (!wall.veiled) return out;
    const w: f32 = @floatFromInt(wall.logicalWidth());
    const h: f32 = @floatFromInt(wall.rect.y1 - wall.rect.y0);
    const here = fishMarks(fishes, viewproj, w, h) orelse return null;
    defer wall.trail = here;
    if (now - wall.told_at > std.time.ns_per_s) {
        wall.told_at = now;
        return null;
    }
    var spots: visible.Region = .{};
    for ([_]*const Marks{ &wall.trail, &here }) |m| for (m.rects[0..m.len]) |b| {
        spots.rects[spots.len] = .{ .x0 = @divFloor(b.x0, grid) * grid, .y0 = @divFloor(b.y0, grid) * grid, .x1 = (@divFloor(b.x1, grid) + 1) * grid, .y1 = (@divFloor(b.y1, grid) + 1) * grid };
        spots.len += 1;
    };
    spots.reduce(max_spots);
    for (spots.rects[0..spots.len]) |b| if (!out.add(b)) return null;
    return out;
}

fn cropFor(r: visible.Rect, span: visible.Rect) [16]f32 {
    const bw: f32 = @floatFromInt(span.x1 - span.x0);
    const bh: f32 = @floatFromInt(span.y1 - span.y0);
    const sx = bw / @as(f32, @floatFromInt(@max(r.x1 - r.x0, 1)));
    const sy = bh / @as(f32, @floatFromInt(@max(r.y1 - r.y0, 1)));
    const cx = @as(f32, @floatFromInt(r.x0 + r.x1 - span.x0 - span.x1)) / bw;
    const cy = -@as(f32, @floatFromInt(r.y0 + r.y1 - span.y0 - span.y1)) / bh;
    return .{ sx, 0, 0, 0, 0, sy, 0, 0, 0, 0, 1, 0, -sx * cx, -sy * cy, 0, 1 };
}

const Flags = struct {
    running: bool = true,
    paused: bool = false,
    rebuild: bool = false,
};

pub fn main(init: std.process.Init) !void {
    var gpa_state: std.heap.DebugAllocator(.{}) = .init;
    const gpa = gpa_state.allocator();

    const fps = @max(1, envInt("TANK_FPS", 30));
    const fish_count = envInt("TANK_FISH", 12);

    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "wayland,x11");
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_ALLOW_SCREENSAVER, "1");
    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) {
        std.debug.print("SDL_Init: {s}\n", .{c.SDL_GetError()});
        return error.Sdl;
    }
    defer c.SDL_Quit();

    _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_PROFILE_MASK, c.SDL_GL_CONTEXT_PROFILE_ES);
    _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    _ = c.SDL_GL_SetAttribute(c.SDL_GL_CONTEXT_MINOR_VERSION, 0);
    _ = c.SDL_GL_SetAttribute(c.SDL_GL_DEPTH_SIZE, 24);
    const samples = @min(envInt("TANK_SAMPLES", 4), 8);
    if (samples > 0) {
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_MULTISAMPLEBUFFERS, 1);
        _ = c.SDL_GL_SetAttribute(c.SDL_GL_MULTISAMPLESAMPLES, @intCast(samples));
    }

    if (!c.SDL_GL_LoadLibrary(null)) {
        std.debug.print("SDL_GL_LoadLibrary: {s}\n", .{c.SDL_GetError()});
        return error.Sdl;
    }
    defer c.SDL_GL_UnloadLibrary();

    var shell: layer.Shell = undefined;
    const wants_window = std.c.getenv("TANK_WINDOW") != null;
    const display = c.SDL_GetPointerProperty(c.SDL_GetGlobalProperties(), c.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null);
    const as_wall = !wants_window and display != null and shell.connect(display.?);
    const shell_ptr: ?*layer.Shell = if (as_wall) &shell else null;

    var walls: Walls = .{};
    walls.create(shell_ptr) catch {
        std.debug.print("SDL_CreateWindow: {s}\n", .{c.SDL_GetError()});
        return error.Sdl;
    };
    defer walls.destroy();
    if (walls.len == 0) {
        std.debug.print("壁紙にできなかった\n", .{});
        return error.Wayland;
    }

    var wins: layer.Windows = .{ .gpa = gpa };
    wake_type = c.SDL_RegisterEvents(1);
    wins.wake = &wakeLoop;
    const tracking = as_wall and wins.connect(&shell);
    const ctx = c.SDL_GL_CreateContext(walls.items[0].win) orelse {
        std.debug.print("SDL_GL_CreateContext: {s}\n", .{c.SDL_GetError()});
        return error.Sdl;
    };
    defer _ = c.SDL_GL_DestroyContext(ctx);
    prepareGl(&walls, ctx);
    try loadGl();
    findSwap();

    var placeholder = try buildFish(gpa);
    defer placeholder.deinit(gpa);
    const loaded = loadModel(gpa);
    defer if (loaded) |m| gpa.free(m);
    const fish_items = loaded orelse placeholder.items;
    var floor_verts = try buildFloor(gpa);
    defer floor_verts.deinit(gpa);
    const fish_mesh = upload(fish_items);
    const floor_mesh = upload(floor_verts.items);

    var prng = std.Random.DefaultPrng.init(@intCast(c.SDL_GetTicksNS()));
    const rnd = prng.random();
    const fishes = try gpa.alloc(Fish, fish_count);
    defer gpa.free(fishes);
    for (fishes) |*f| {
        f.* = .{ .pos = undefined, .heading = rnd.float(f32) * std.math.tau, .target = undefined, .speed = 0.35 + rnd.float(f32) * 0.4, .phase = rnd.float(f32) * 10.0, .scale = 0.7 + rnd.float(f32) * 0.6, .retarget_in = 0 };
        f.pickTarget(rnd);
        f.pos = f.target;
        f.pickTarget(rnd);
    }

    var water = try waterColor(gpa, init.io);
    var scene = try Scene.init(gpa, wantedLook(gpa, init.io));
    defer scene.deinit();
    var empty_vao: u32 = 0;
    gl.glGenVertexArrays(1, &empty_vao);
    const born = c.SDL_GetTicksNS();
    const watcher = config.Watcher.start(gpa, init.io, &.{ "theme.zon", "desktop.zon" }, &struct {
        fn wake() void {}
    }.wake);
    const cam = [3]f32{ 0.0, 0.5, 9.0 };

    const frame_ns: u64 = 1_000_000_000 / fps;
    const stats = std.c.getenv("TANK_DEBUG") != null;
    var flags: Flags = .{};
    var last = c.SDL_GetTicksNS();
    var next_frame = last;
    var stat_start = last;
    var stat_cpu = cpuNs();
    var stat_frames: u32 = 0;
    var stat_paused_ns: u64 = 0;
    var stat_pixels: u64 = 0;
    var shown_pct: f64 = 100;

    std.debug.print("始めた: {s}{s}・画面 {d} 枚・目標 {d}fps・魚 {d} 匹・魚1匹 {d} 三角形\n", .{ if (as_wall) "壁紙" else "ウィンドウ", if (tracking) "(ウィンドウの位置を見る)" else "", walls.len, fps, fish_count, @divExact(fish_mesh.count, 3) });
    printWalls(&walls);

    var drawn_at = last;
    while (flags.running) {
        if (watcher) |w| if (w.take()) {
            water = waterColor(gpa, init.io) catch water;
            const name = wantedLook(gpa, init.io);
            if (name != scene.name and walls.len > 0) {
                _ = c.SDL_GL_MakeCurrent(walls.items[0].win, ctx);
                if (Scene.init(gpa, name)) |next| {
                    scene.deinit();
                    scene = next;
                    wins.changed = true;
                } else |err| std.debug.print("水槽の見た目を変えられない: {}\n", .{err});
            }
        };
        var e: c.SDL_Event = undefined;
        if (flags.paused) {
            const wait_start = c.SDL_GetTicksNS();
            if (!c.SDL_WaitEvent(&e)) continue;
            stat_paused_ns += c.SDL_GetTicksNS() - wait_start;
            handle(&e, &flags, as_wall);
        }
        while (c.SDL_PollEvent(&e)) handle(&e, &flags, as_wall);
        for (walls.slice()) |*w| {
            if (w.surf) |*s| {
                if (s.closed) flags.rebuild = true;
                if (s.ack()) |size| {
                    w.ready = true;
                    _ = c.SDL_SetWindowSize(w.win, @intCast(size[0]), @intCast(size[1]));
                    w.rect.x1 = w.rect.x0 + @as(i32, @intCast(size[0]));
                    w.rect.y1 = w.rect.y0 + @as(i32, @intCast(size[1]));
                    walls.updateSpan();
                    wins.changed = true;
                }
            } else {
                var lw: c_int = 0;
                var lh: c_int = 0;
                _ = c.SDL_GetWindowSize(w.win, &lw, &lh);
                if (lw != w.rect.x1 - w.rect.x0 or lh != w.rect.y1 - w.rect.y0) {
                    w.rect = .{ .x0 = 0, .y0 = 0, .x1 = lw, .y1 = lh };
                    walls.updateSpan();
                }
            }
        }
        if (flags.rebuild) {
            flags.rebuild = false;
            walls.destroy();
            walls.create(shell_ptr) catch {};
            prepareGl(&walls, ctx);
            printWalls(&walls);
            wins.changed = true;
            if (walls.len == 0) {
                flags.paused = true;
                continue;
            }
        }
        wins.pull();
        if (tracking and wins.changed) {
            shown_pct = updateShown(&wins, &walls, &flags.paused);
        }
        if (flags.paused or !flags.running) {
            last = c.SDL_GetTicksNS();
            next_frame = last;
            continue;
        }

        const now = c.SDL_GetTicksNS();
        const dt = @min(@as(f32, @floatFromInt(now - last)) / 1e9, 0.1);
        last = now;
        for (fishes) |*f| f.update(dt, rnd);

        const span = walls.span;
        const span_aspect = @as(f32, @floatFromInt(span.x1 - span.x0)) / @as(f32, @floatFromInt(@max(span.y1 - span.y0, 1)));
        const base = mul(perspective(0.9, span_aspect, 0.1, 60.0), translateZ(cam[2], cam[1]));

        for (walls.slice()) |*wall| {
            if (wall.surf) |*s| if (!wall.ready or (s.frame != null and now - wall.drawn_at < std.time.ns_per_s)) continue;
            const whole = wall.full or !tracking;
            if (!whole and wall.shown.len == 0) continue;
            wall.full = false;
            _ = c.SDL_GL_MakeCurrent(wall.win, ctx);
            gl.glEnable(GL_DEPTH_TEST);

            var w: c_int = 0;
            var h: c_int = 0;
            _ = c.SDL_GetWindowSizeInPixels(wall.win, &w, &h);
            gl.glViewport(0, 0, w, h);
            const crop = cropFor(wall.rect, span);
            const viewproj = mul(crop, base);
            const deep = [3]f32{ water[0] * scene.look.depth, water[1] * scene.look.depth, water[2] * scene.look.depth };
            const seconds = @as(f32, @floatFromInt((now - born) / std.time.ns_per_ms)) / 1000;
            gl.glClearColor(deep[0], deep[1], deep[2], 1.0);

            const passes = if (whole) 1 else wall.shown.len;
            if (whole) gl.glDisable(GL_SCISSOR_TEST) else gl.glEnable(GL_SCISSOR_TEST);
            const scale = @as(f32, @floatFromInt(w)) / @as(f32, @floatFromInt(@max(wall.logicalWidth(), 1)));
            for (0..passes) |pass| {
                if (!whole) {
                    const b = wall.shown.rects[pass];
                    const px0: i32 = @intFromFloat(@floor(@as(f32, @floatFromInt(b.x0)) * scale));
                    const px1: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(b.x1)) * scale));
                    const py0: i32 = @intFromFloat(@floor(@as(f32, @floatFromInt(b.y0)) * scale));
                    const py1: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(b.y1)) * scale));
                    gl.glScissor(px0, h - py1, px1 - px0, py1 - py0);
                }
                gl.glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
                stat_pixels += if (whole) @as(u64, @intCast(w)) * @as(u64, @intCast(h)) else @intCast(wall.shown.rects[pass].area());

                const p = scene.solid;
                gl.glUseProgram(p.id);
                gl.glUniformMatrix4fv(p.viewproj, 1, 0, &viewproj);
                gl.glUniform3f(p.cam, cam[0], cam[1], cam[2]);
                gl.glUniform3f(p.water, deep[0], deep[1], deep[2]);
                gl.glBindVertexArray(floor_mesh.vao);
                gl.glUniform4f(p.fish, 0, 0, 0, 0);
                gl.glUniform4f(p.swim, 0, 1, 0, 1);
                gl.glDrawArrays(GL_TRIANGLES, 0, floor_mesh.count);

                gl.glBindVertexArray(fish_mesh.vao);
                for (fishes) |f| {
                    gl.glUniform4f(p.fish, f.pos[0], f.pos[1], f.pos[2], f.heading);
                    gl.glUniform4f(p.swim, f.phase, f.scale, 0.12, 0);
                    gl.glDrawArrays(GL_TRIANGLES, 0, fish_mesh.count);
                }

                if (scene.back) |b| {
                    gl.glUseProgram(b.id);
                    gl.glUniform3f(b.water, deep[0], deep[1], deep[2]);
                    gl.glUniform4f(b.view, 1 / crop[0], 1 / crop[5], -crop[12] / crop[0], -crop[13] / crop[5]);
                    gl.glUniform1f(b.time, seconds);
                    gl.glDepthFunc(GL_LEQUAL);
                    gl.glBindVertexArray(empty_vao);
                    gl.glDrawArrays(GL_TRIANGLES, 0, 3);
                    gl.glDepthFunc(GL_LESS);
                }

                if (scene.dot) |d| {
                    gl.glUseProgram(d.id);
                    gl.glUniformMatrix4fv(d.viewproj, 1, 0, &viewproj);
                    gl.glUniform3f(d.cam, cam[0], cam[1], cam[2]);
                    gl.glUniform1f(d.dot, @as(f32, @floatFromInt(h)) * crop[5] * 0.043);
                    gl.glUniform4f(d.fish, @sin(seconds * 0.05) * 0.5, @sin(seconds * 0.11) * 0.12, 0, 0);
                    gl.glUniform4f(d.swim, 0, 1, 0, 0);
                    gl.glEnable(GL_BLEND);
                    gl.glBlendFunc(GL_SRC_ALPHA, GL_ONE);
                    gl.glDepthMask(0);
                    gl.glBindVertexArray(scene.dots.vao);
                    gl.glDrawArrays(GL_POINTS, 0, scene.dots.count);
                    gl.glDepthMask(1);
                    gl.glDisable(GL_BLEND);
                }
            }
            const late = if (wall.surf) |*s| s.frame != null else false;
            if (wall.surf) |*s| s.askFrame();
            const marks: ?Marks = if (whole) null else changed(wall, fishes, viewproj, now);
            if (whole) wall.told_at = 0;
            swap(wall.win, if (marks) |*m| m else null, scale, w, h);
            wall.drawn_at = now;
            if (!late) drawn_at = now;
        }
        if (drawn_at == now) stat_frames += 1;

        const after = c.SDL_GetTicksNS();
        if (stats and after - stat_start >= 5_000_000_000) {
            const wall_ns = after - stat_start;
            const cpu = cpuNs();
            const cpu_pct = @as(f64, @floatFromInt(cpu - stat_cpu)) / @as(f64, @floatFromInt(wall_ns)) * 100.0;
            const active_s = @as(f64, @floatFromInt(wall_ns - @min(wall_ns, stat_paused_ns))) / 1e9;
            std.debug.print("5秒: 描いた {d} 回 ({d:.1}fps)・CPU {d:.1}%・止めていた {d:.1}秒・見えている {d:.0}%・1回に描いたピクセル {d}万\n", .{
                stat_frames,
                if (active_s > 0) @as(f64, @floatFromInt(stat_frames)) / active_s else 0,
                cpu_pct,
                @as(f64, @floatFromInt(stat_paused_ns)) / 1e9,
                shown_pct,
                if (stat_frames > 0) stat_pixels / stat_frames / 10000 else 0,
            });
            stat_pixels = 0;
            stat_start = after;
            stat_cpu = cpu;
            stat_frames = 0;
            stat_paused_ns = 0;
        }

        next_frame += if (after - drawn_at > std.time.ns_per_s) std.time.ns_per_s / 4 else if (behind) 3 * frame_ns else frame_ns;
        if (next_frame > after) {
            c.SDL_DelayPrecise(next_frame - after);
        } else {
            next_frame = after;
        }
    }
}

fn printWalls(walls: *Walls) void {
    for (walls.slice(), 0..) |w, i| std.debug.print("画面 {d}: {d},{d} {d}x{d}\n", .{ i, w.rect.x0, w.rect.y0, w.rect.x1 - w.rect.x0, w.rect.y1 - w.rect.y0 });
}

const max_passes = 8;

const Shown = struct {
    rects: [max_passes]visible.Rect = undefined,
    len: usize = 0,
};

fn waterColor(gpa: std.mem.Allocator, io: std.Io) ![3]f32 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const w = (try tokens.load(tokens.Tokens(tokens.Rgba), gpa, arena.allocator(), io)).water;
    return .{ unit(w.r), unit(w.g), unit(w.b) };
}

fn sheer(w: anytype) bool {
    return std.mem.eql(u8, std.mem.sliceTo(&w.app_id, 0), "tamamo-settings");
}

fn keep(out: *Shown, from: visible.Region, r: visible.Rect) void {
    var region = from;
    if (region.overflow) {
        out.rects[0] = r;
        out.len = 1;
    } else {
        region.reduce(max_passes);
        @memcpy(out.rects[0..region.len], region.rects[0..region.len]);
        out.len = region.len;
    }
    for (out.rects[0..out.len]) |*b| {
        b.x0 -= r.x0;
        b.x1 -= r.x0;
        b.y0 -= r.y0;
        b.y1 -= r.y0;
    }
}

var behind = false;

fn updateShown(wins: *layer.Windows, walls: *Walls, paused: *bool) f64 {
    var total: i64 = 0;
    var seen: i64 = 0;
    var bare: i64 = 0;
    for (walls.slice()) |*wall| {
        const r = wall.rect;
        var region = visible.Region.init(r);
        if (!wins.show_desktop) {
            for (wins.list.items) |w| {
                if (w.minimized or w.w == 0 or w.helper() or !w.onDesktop(wins.current) or sheer(w)) continue;
                region.subtract(.{ .x0 = w.x, .y0 = w.y, .x1 = w.x + @as(i32, @intCast(w.w)), .y1 = w.y + @as(i32, @intCast(w.h)) });
            }
        }
        const area = if (region.overflow) r.area() else region.area();
        var open = region;
        if (!wins.show_desktop) for (wins.list.items) |w| {
            if (w.minimized or w.w == 0 or !sheer(w) or !w.onDesktop(wins.current)) continue;
            open.subtract(.{ .x0 = w.x, .y0 = w.y, .x1 = w.x + @as(i32, @intCast(w.w)), .y1 = w.y + @as(i32, @intCast(w.h)) });
        };
        bare += if (open.overflow) r.area() else open.area();
        total += r.area();
        seen += area;
        wall.full = true;
        wall.shown = .{};
        wall.bare = .{};
        wall.veiled = (if (open.overflow) 0 else open.area()) < area;
        if (area == 0) continue;
        keep(&wall.shown, region, r);
        if (open.overflow or open.len > 0) keep(&wall.bare, open, r);
    }
    wins.changed = false;
    if (std.c.getenv("TANK_DEBUG") != null) {
        for (wins.list.items) |w| std.debug.print("ウィンドウ {d},{d} {d}x{d} 状態 0x{x} {s} 今のデスクトップ {}\n", .{ w.x, w.y, w.w, w.h, w.flags, std.mem.sliceTo(&w.app_id, 0), w.onDesktop(wins.current) });
    }
    paused.* = seen == 0;
    behind = bare * 8 < total;
    return if (total > 0) @as(f64, @floatFromInt(seen)) / @as(f64, @floatFromInt(total)) * 100.0 else 0;
}

fn handle(e: *const c.SDL_Event, flags: *Flags, as_wall: bool) void {
    const t = e.type;
    if (t == ev(c.SDL_EVENT_QUIT) or t == ev(c.SDL_EVENT_WINDOW_CLOSE_REQUESTED)) {
        flags.running = false;
    } else if (t == ev(c.SDL_EVENT_DISPLAY_ADDED) or t == ev(c.SDL_EVENT_DISPLAY_REMOVED) or t == ev(c.SDL_EVENT_DISPLAY_MOVED)) {
        if (as_wall) flags.rebuild = true;
    } else if (as_wall) {
        return;
    } else if (t == ev(c.SDL_EVENT_WINDOW_OCCLUDED) or t == ev(c.SDL_EVENT_WINDOW_MINIMIZED) or t == ev(c.SDL_EVENT_WINDOW_HIDDEN)) {
        flags.paused = true;
    } else if (t == ev(c.SDL_EVENT_WINDOW_EXPOSED) or t == ev(c.SDL_EVENT_WINDOW_RESTORED) or t == ev(c.SDL_EVENT_WINDOW_SHOWN)) {
        flags.paused = false;
    }
}
