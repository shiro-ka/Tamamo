const std = @import("std");
const gpu = @import("gpu.zig");
const preview = @import("preview.zig");

const Proxy = opaque {};
const Display = opaque {};
const Array = extern struct { size: usize, alloc: usize, data: ?[*]align(4) const u8 };
const Interface = extern struct {
    name: [*:0]const u8,
    version: c_int,
    method_count: c_int,
    methods: ?[*]const Message,
    event_count: c_int,
    events: ?[*]const Message,
};
const Message = extern struct { name: [*:0]const u8, signature: [*:0]const u8, types: [*]const ?*const Interface };
const Arg = extern union { i: i32, u: u32, s: ?[*:0]const u8, o: ?*anyopaque, h: c_int, n: u32 };

const Lib = struct {
    wl_display_connect: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    wl_display_disconnect: *const fn (*Display) callconv(.c) void,
    wl_display_get_fd: *const fn (*Display) callconv(.c) c_int,
    wl_display_roundtrip: *const fn (*Display) callconv(.c) c_int,
    wl_display_prepare_read: *const fn (*Display) callconv(.c) c_int,
    wl_display_read_events: *const fn (*Display) callconv(.c) c_int,
    wl_display_cancel_read: *const fn (*Display) callconv(.c) void,
    wl_display_dispatch_pending: *const fn (*Display) callconv(.c) c_int,
    wl_display_flush: *const fn (*Display) callconv(.c) c_int,
    wl_proxy_marshal_array_flags: *const fn (*Proxy, u32, ?*const Interface, u32, u32, [*]Arg) callconv(.c) ?*Proxy,
    wl_proxy_add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    wl_proxy_get_version: *const fn (*Proxy) callconv(.c) u32,
    wl_registry_interface: *const Interface,
    wl_shm_interface: *const Interface,
    wl_shm_pool_interface: *const Interface,
    wl_buffer_interface: *const Interface,
};
var lib: Lib = undefined;

fn load() bool {
    const so = std.c.dlopen("libwayland-client.so.0", .{ .NOW = true }) orelse return false;
    inline for (@typeInfo(Lib).@"struct".field_names) |name| @field(lib, name) = @ptrCast(@alignCast(std.c.dlsym(so, name) orelse return false));
    return true;
}

const none = [_]?*const Interface{ null, null, null, null, null, null };

fn plain(comptime name: [:0]const u8, comptime signature: [:0]const u8) Message {
    return .{ .name = name, .signature = signature, .types = &none };
}

const handle_interface: Interface = .{
    .name = "ext_foreign_toplevel_handle_v1",
    .version = 1,
    .method_count = 1,
    .methods = &[_]Message{plain("destroy", "")},
    .event_count = 5,
    .events = &[_]Message{ plain("closed", ""), plain("done", ""), plain("title", "s"), plain("app_id", "s"), plain("identifier", "s") },
};
const list_interface: Interface = .{
    .name = "ext_foreign_toplevel_list_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{ plain("stop", ""), plain("destroy", "") },
    .event_count = 2,
    .events = &[_]Message{ .{ .name = "toplevel", .signature = "n", .types = &[_]?*const Interface{&handle_interface} }, plain("finished", "") },
};
const source_interface: Interface = .{
    .name = "ext_image_capture_source_v1",
    .version = 1,
    .method_count = 1,
    .methods = &[_]Message{plain("destroy", "")},
    .event_count = 0,
    .events = null,
};
const sources_interface: Interface = .{
    .name = "ext_foreign_toplevel_image_capture_source_manager_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{ .{ .name = "create_source", .signature = "no", .types = &[_]?*const Interface{ &source_interface, &handle_interface } }, plain("destroy", "") },
    .event_count = 0,
    .events = null,
};
const frame_interface: Interface = .{
    .name = "ext_image_copy_capture_frame_v1",
    .version = 1,
    .method_count = 4,
    .methods = &[_]Message{ plain("destroy", ""), .{ .name = "attach_buffer", .signature = "o", .types = &none }, plain("damage_buffer", "iiii"), plain("capture", "") },
    .event_count = 5,
    .events = &[_]Message{ plain("transform", "u"), plain("damage", "iiii"), plain("presentation_time", "uuu"), plain("ready", ""), plain("failed", "u") },
};
const session_interface: Interface = .{
    .name = "ext_image_copy_capture_session_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]Message{ .{ .name = "create_frame", .signature = "n", .types = &[_]?*const Interface{&frame_interface} }, plain("destroy", "") },
    .event_count = 6,
    .events = &[_]Message{ plain("buffer_size", "uu"), plain("shm_format", "u"), plain("dmabuf_device", "a"), plain("dmabuf_format", "ua"), plain("done", ""), plain("stopped", "") },
};
const copies_interface: Interface = .{
    .name = "ext_image_copy_capture_manager_v1",
    .version = 1,
    .method_count = 3,
    .methods = &[_]Message{ .{ .name = "create_session", .signature = "nou", .types = &[_]?*const Interface{ &session_interface, &source_interface, null } }, .{ .name = "create_pointer_cursor_session", .signature = "noo", .types = &none }, plain("destroy", "") },
    .event_count = 0,
    .events = null,
};
const params_interface: Interface = .{
    .name = "zwp_linux_buffer_params_v1",
    .version = 3,
    .method_count = 4,
    .methods = &[_]Message{ plain("destroy", ""), plain("add", "huuuuu"), plain("create", "iiuu"), plain("create_immed", "2niiuu") },
    .event_count = 2,
    .events = &[_]Message{ .{ .name = "created", .signature = "n", .types = &none }, plain("failed", "") },
};
const dmabuf_interface: Interface = .{
    .name = "zwp_linux_dmabuf_v1",
    .version = 3,
    .method_count = 2,
    .methods = &[_]Message{ plain("destroy", ""), .{ .name = "create_params", .signature = "n", .types = &[_]?*const Interface{&params_interface} } },
    .event_count = 2,
    .events = &[_]Message{ plain("format", "u"), plain("modifier", "3uuu") },
};

fn call(p: *Proxy, op: u32, made: ?*const Interface, args: []const Arg) ?*Proxy {
    var buf: [8]Arg = undefined;
    @memcpy(buf[0..args.len], args);
    return lib.wl_proxy_marshal_array_flags(p, op, made, lib.wl_proxy_get_version(p), 0, &buf);
}

fn drop(p: ?*Proxy, op: u32) void {
    const x = p orelse return;
    var args = [_]Arg{.{ .u = 0 }};
    _ = lib.wl_proxy_marshal_array_flags(x, op, null, lib.wl_proxy_get_version(x), 1, &args);
}

fn clock() i128 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}

const ms = std.time.ns_per_ms;
const crash_name = "tamamo-panel-gpu";

fn runtimePath(buf: *[160]u8, name: []const u8) ?[:0]const u8 {
    const dir = std.mem.span(std.c.getenv("XDG_RUNTIME_DIR") orelse return null);
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, name }, 0) catch null;
}

fn exists(name: []const u8) bool {
    var buf: [160]u8 = undefined;
    return std.c.access(runtimePath(&buf, name) orelse return false, 0) == 0;
}

fn mark(on: bool) void {
    const linux = std.os.linux;
    var buf: [160]u8 = undefined;
    const path = runtimePath(&buf, crash_name) orelse return;
    if (!on) {
        _ = linux.unlink(path);
        return;
    }
    const rc = linux.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .CLOEXEC = true }, 0o600);
    if (linux.errno(rc) == .SUCCESS) _ = linux.close(@intCast(rc));
}
const xrgb = gpu.fourcc("XR24");
const argb = gpu.fourcc("AR24");

const Handle = struct {
    owner: *Line,
    proxy: *Proxy,
    id: [48]u8 = @splat(0),
    len: usize = 0,

    const listener = [_]*const anyopaque{ @ptrCast(&closed), @ptrCast(&quiet), @ptrCast(&words), @ptrCast(&words), @ptrCast(&identifier) };

    fn closed(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self: *Handle = @ptrCast(@alignCast(data.?));
        const line = self.owner;
        for (&line.views) |*v| if (v.* != null and v.*.?.handle == self) v.*.?.end();
        for (line.handles.items, 0..) |h, i| if (h == self) {
            _ = line.handles.swapRemove(i);
            break;
        };
        drop(self.proxy, 0);
        std.heap.c_allocator.destroy(self);
    }

    fn quiet(_: ?*anyopaque, _: *Proxy) callconv(.c) void {}
    fn words(_: ?*anyopaque, _: *Proxy, _: [*:0]const u8) callconv(.c) void {}

    fn identifier(data: ?*anyopaque, _: *Proxy, text: [*:0]const u8) callconv(.c) void {
        const self: *Handle = @ptrCast(@alignCast(data.?));
        const t = std.mem.span(text);
        self.len = @min(t.len, self.id.len);
        @memcpy(self.id[0..self.len], t[0..self.len]);
    }
};

const Shm = struct {
    memory: []align(std.heap.page_size_min) u8,
    buffer: *Proxy,
    format: u32,
    w: u32,
    h: u32,
};

const widest = 8192;
const largest = 8192 * 4320;

fn drawable(w: u32, h: u32) bool {
    return w > 0 and h > 0 and w <= widest and h <= widest and @as(u64, w) * h <= largest;
}

const View = struct {
    owner: *Line,
    slot: usize,
    target: preview.Target,
    handle: ?*Handle = null,
    source: ?*Proxy = null,
    session: ?*Proxy = null,
    frame: ?*Proxy = null,
    fresh: bool = true,
    known: bool = false,
    w: u32 = 0,
    h: u32 = 0,
    shm_format: ?u32 = null,
    device: u64 = 0,
    format: u32 = 0,
    modifiers: [64]u64 = undefined,
    modifier_n: usize = 0,
    picture: ?gpu.Picture = null,
    picture_buffer: ?*Proxy = null,
    shm: ?Shm = null,
    due: i128 = 0,
    asked: i128 = 0,
    misses: u32 = 0,

    const session_listener = [_]*const anyopaque{ @ptrCast(&bufferSize), @ptrCast(&shmFormat), @ptrCast(&dmabufDevice), @ptrCast(&dmabufFormat), @ptrCast(&constraints), @ptrCast(&stopped) };
    const frame_listener = [_]*const anyopaque{ @ptrCast(&transform), @ptrCast(&damage), @ptrCast(&presented), @ptrCast(&ready), @ptrCast(&failed) };

    fn me(data: ?*anyopaque) *View {
        return @ptrCast(@alignCast(data.?));
    }

    fn open(self: *View) void {
        const line = self.owner;
        const id = std.mem.sliceTo(&self.target.uuid, 0);
        self.handle = for (line.handles.items) |h| {
            if (h.len > 0 and std.mem.eql(u8, h.id[0..h.len], id)) break h;
        } else return;
        self.source = call(line.sources.?, 0, &source_interface, &.{ .{ .n = 0 }, .{ .o = self.handle.?.proxy } });
        self.session = call(line.copies.?, 0, &session_interface, &.{ .{ .n = 0 }, .{ .o = self.source orelse return }, .{ .u = 0 } });
        if (self.session) |s| _ = lib.wl_proxy_add_listener(s, &session_listener, self);
    }

    fn end(self: *View) void {
        drop(self.frame, 0);
        drop(self.session, 1);
        drop(self.source, 0);
        self.frame = null;
        self.session = null;
        self.source = null;
        self.handle = null;
        self.known = false;
        self.release();
    }

    fn release(self: *View) void {
        drop(self.picture_buffer, 0);
        self.picture_buffer = null;
        if (self.picture) |*p| p.free(&self.owner.gpu.?);
        self.picture = null;
        if (self.shm) |s| {
            drop(s.buffer, 0);
            std.posix.munmap(s.memory);
        }
        self.shm = null;
    }

    fn begin(self: *View) void {
        if (!self.fresh) return;
        self.fresh = false;
        self.shm_format = null;
        self.modifier_n = 0;
        self.format = 0;
        self.device = 0;
    }

    fn bufferSize(data: ?*anyopaque, _: *Proxy, w: u32, h: u32) callconv(.c) void {
        const self = me(data);
        self.begin();
        self.w = w;
        self.h = h;
    }

    fn shmFormat(data: ?*anyopaque, _: *Proxy, format: u32) callconv(.c) void {
        const self = me(data);
        self.begin();
        if (self.shm_format == null and kindOf(format) != null) self.shm_format = format;
    }

    fn dmabufDevice(data: ?*anyopaque, _: *Proxy, device: *const Array) callconv(.c) void {
        const self = me(data);
        self.begin();
        if (device.size == 8) @memcpy(std.mem.asBytes(&self.device), device.data.?[0..8]);
    }

    fn dmabufFormat(data: ?*anyopaque, _: *Proxy, format: u32, modifiers: *const Array) callconv(.c) void {
        const self = me(data);
        self.begin();
        if (self.format != 0 or (format != xrgb and format != argb)) return;
        self.format = format;
        self.modifier_n = @min(modifiers.size / 8, self.modifiers.len);
        if (self.modifier_n > 0) @memcpy(std.mem.sliceAsBytes(self.modifiers[0..self.modifier_n]), modifiers.data.?[0 .. self.modifier_n * 8]);
    }

    fn constraints(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self = me(data);
        self.fresh = true;
        self.known = drawable(self.w, self.h);
        if (self.frame == null) self.release();
    }

    fn stopped(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        me(data).end();
    }

    fn fits(self: *View) bool {
        if (self.picture) |p| return p.w == self.w and p.h == self.h;
        if (self.shm) |s| return s.w == self.w and s.h == self.h and s.format == self.shm_format;
        return false;
    }

    fn make(self: *View) bool {
        self.release();
        const line = self.owner;
        if (line.useGpu(self)) |g| if (gpu.Picture.make(g, self.w, self.h, self.format, self.modifiers[0..self.modifier_n])) |p| {
            const params = call(line.dmabuf.?, 1, &params_interface, &.{.{ .n = 0 }}) orelse return false;
            for (p.planes[0..p.plane_n], 0..) |x, i| _ = call(params, 1, null, &.{ .{ .h = x.fd }, .{ .u = @intCast(i) }, .{ .u = x.offset }, .{ .u = x.stride }, .{ .u = @intCast(p.modifier >> 32) }, .{ .u = @truncate(p.modifier) } });
            self.picture_buffer = call(params, 3, lib.wl_buffer_interface, &.{ .{ .n = 0 }, .{ .i = @intCast(self.w) }, .{ .i = @intCast(self.h) }, .{ .u = self.format }, .{ .u = 0 } });
            drop(params, 0);
            self.picture = p;
            return self.picture_buffer != null;
        };
        return self.makeShm();
    }

    fn makeShm(self: *View) bool {
        const format = self.shm_format orelse return false;
        const shm = self.owner.shm orelse return false;
        const size = @as(usize, self.w) * self.h * 4;
        if (size > std.math.maxInt(i32)) return false;
        const fd = std.c.memfd_create("tamamo-live", 1);
        if (fd < 0) return false;
        defer _ = std.c.close(fd);
        if (std.c.ftruncate(fd, @intCast(size)) != 0) return false;
        const memory = std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0) catch return false;
        const pool = call(shm, 0, lib.wl_shm_pool_interface, &.{ .{ .n = 0 }, .{ .h = fd }, .{ .i = @intCast(size) } });
        const buffer = if (pool) |p| call(p, 0, lib.wl_buffer_interface, &.{ .{ .n = 0 }, .{ .i = 0 }, .{ .i = @intCast(self.w) }, .{ .i = @intCast(self.h) }, .{ .i = @intCast(self.w * 4) }, .{ .u = format } }) else null;
        drop(pool, 1);
        if (buffer) |b| {
            self.shm = .{ .memory = memory, .buffer = b, .format = format, .w = self.w, .h = self.h };
            return true;
        }
        std.posix.munmap(memory);
        return false;
    }

    fn take(self: *View, now: i128) void {
        const session = self.session orelse return;
        if (!self.known or self.frame != null or now < self.due) return;
        if (!self.fits() and !self.make()) return self.miss(now);
        const frame = call(session, 0, &frame_interface, &.{.{ .n = 0 }}) orelse return;
        _ = lib.wl_proxy_add_listener(frame, &frame_listener, self);
        self.frame = frame;
        self.asked = now;
        _ = call(frame, 1, null, &.{.{ .o = self.picture_buffer orelse self.shm.?.buffer }});
        _ = call(frame, 2, null, &.{ .{ .i = 0 }, .{ .i = 0 }, .{ .i = @intCast(self.w) }, .{ .i = @intCast(self.h) } });
        _ = call(frame, 3, null, &.{});
    }

    fn miss(self: *View, now: i128) void {
        self.misses += 1;
        self.due = now + @as(i128, @min(1000, 50 * self.misses)) * ms;
        if (self.misses == 4 and self.owner.gpu != null) self.owner.slow = true;
    }

    fn transform(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}
    fn damage(_: ?*anyopaque, _: *Proxy, _: i32, _: i32, _: i32, _: i32) callconv(.c) void {}
    fn presented(_: ?*anyopaque, _: *Proxy, _: u32, _: u32, _: u32) callconv(.c) void {}

    fn ready(data: ?*anyopaque, _: *Proxy) callconv(.c) void {
        const self = me(data);
        drop(self.frame, 0);
        self.frame = null;
        const now = clock();
        const thumb = if (self.picture) |*p|
            p.small(&self.owner.gpu.?, preview.fit(p.w, p.h, self.target.w, self.target.h))
        else if (self.shm) |s|
            preview.scale(s.memory, s.w, s.h, s.w * 4, kindOf(s.format).?, self.target.w, self.target.h)
        else
            null;
        if (thumb == null or !self.fits()) self.release();
        const t = thumb orelse return self.miss(now);
        self.misses = 0;
        self.due = @max(now, self.asked + @as(i128, if (self.picture != null) 33 else 100) * ms);
        self.owner.all.put(self.slot, self.owner.gen, t);
        self.owner.news = true;
    }

    fn failed(data: ?*anyopaque, _: *Proxy, reason: u32) callconv(.c) void {
        const self = me(data);
        drop(self.frame, 0);
        self.frame = null;
        if (reason == 2) return self.end();
        self.release();
        const now = clock();
        if (reason == 1) self.due = now + 50 * ms else self.miss(now);
    }
};

fn kindOf(format: u32) ?u32 {
    return switch (format) {
        0 => 6,
        1 => 4,
        gpu.fourcc("AB24") => 18,
        gpu.fourcc("XB24") => 16,
        else => null,
    };
}

pub const Line = struct {
    all: *preview.Previews,
    display: *Display,
    shm: ?*Proxy = null,
    list: ?*Proxy = null,
    sources: ?*Proxy = null,
    copies: ?*Proxy = null,
    dmabuf: ?*Proxy = null,
    handles: std.ArrayList(*Handle) = .empty,
    views: [preview.max]?View = @splat(null),
    gpu: ?gpu.Gpu = null,
    gpu_tried: bool = false,
    slow: bool,
    gen: u64 = 0,
    marked: bool = false,
    news: bool = false,
    told: i128 = 0,
    lock_name: []const u8,
    locked: bool = false,
    looked: i128 = 0,

    const registry_listener = [_]*const anyopaque{ @ptrCast(&global), @ptrCast(&gone) };
    const list_listener = [_]*const anyopaque{ @ptrCast(&toplevel), @ptrCast(&finished) };
    const dmabuf_listener = [_]*const anyopaque{ @ptrCast(&oneFormat), @ptrCast(&oneModifier) };

    fn global(data: ?*anyopaque, registry: *Proxy, name: u32, id: [*:0]const u8, version: u32) callconv(.c) void {
        const self: *Line = @ptrCast(@alignCast(data.?));
        const is = std.mem.span(id);
        const wants = .{ .{ "shm", lib.wl_shm_interface, 1 }, .{ "list", &list_interface, 1 }, .{ "sources", &sources_interface, 1 }, .{ "copies", &copies_interface, 1 }, .{ "dmabuf", &dmabuf_interface, 3 } };
        inline for (wants) |want| if (std.mem.eql(u8, is, std.mem.span(want[1].name)) and version >= want[2]) {
            var args = [_]Arg{ .{ .u = name }, .{ .s = want[1].name }, .{ .u = want[2] }, .{ .n = 0 } };
            @field(self, want[0]) = lib.wl_proxy_marshal_array_flags(registry, 0, want[1], want[2], 0, &args);
        };
    }

    fn gone(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}
    fn finished(_: ?*anyopaque, _: *Proxy) callconv(.c) void {}
    fn oneFormat(_: ?*anyopaque, _: *Proxy, _: u32) callconv(.c) void {}
    fn oneModifier(_: ?*anyopaque, _: *Proxy, _: u32, _: u32, _: u32) callconv(.c) void {}

    fn toplevel(data: ?*anyopaque, _: *Proxy, proxy: *Proxy) callconv(.c) void {
        const self: *Line = @ptrCast(@alignCast(data.?));
        const h = std.heap.c_allocator.create(Handle) catch return;
        h.* = .{ .owner = self, .proxy = proxy };
        self.handles.append(std.heap.c_allocator, h) catch return std.heap.c_allocator.destroy(h);
        _ = lib.wl_proxy_add_listener(proxy, &Handle.listener, h);
    }

    fn useGpu(self: *Line, v: *const View) ?*gpu.Gpu {
        if (self.slow or self.dmabuf == null or v.format == 0 or v.device == 0) return null;
        if (!self.marked) {
            self.marked = true;
            mark(true);
        }
        if (!self.gpu_tried) {
            self.gpu_tried = true;
            self.gpu = gpu.Gpu.open(v.device);
        }
        return if (self.gpu) |*g| g else null;
    }

    fn change(self: *Line) void {
        for (&self.views) |*v| if (v.*) |*x| {
            x.end();
            v.* = null;
        };
        var targets: [preview.max]preview.Target = undefined;
        const n, self.gen = self.all.wanted(&targets);
        for (targets[0..n], self.views[0..n], 0..) |t, *v, i| {
            v.* = .{ .owner = self, .slot = i, .target = t };
            v.*.?.open();
        }
        if (n == 0) self.unmark();
    }

    fn unmark(self: *Line) void {
        if (self.marked) mark(false);
        self.marked = false;
    }

    fn serve(self: *Line) void {
        var args = [_]Arg{.{ .n = 0 }};
        const registry = lib.wl_proxy_marshal_array_flags(@ptrCast(self.display), 1, lib.wl_registry_interface, 1, 0, &args) orelse return;
        _ = lib.wl_proxy_add_listener(registry, &registry_listener, self);
        if (lib.wl_display_roundtrip(self.display) < 0) return;
        if (self.dmabuf) |d| _ = lib.wl_proxy_add_listener(d, &dmabuf_listener, self);
        _ = lib.wl_proxy_add_listener(self.list orelse return, &list_listener, self);
        if (self.sources == null or self.copies == null) return;
        if (lib.wl_display_roundtrip(self.display) < 0) return;
        if (lib.wl_display_roundtrip(self.display) < 0) return;
        self.change();
        while (true) {
            var due: ?i128 = null;
            const now = clock();
            if (now - self.looked > std.time.ns_per_s) {
                self.looked = now;
                self.locked = self.lock_name.len > 0 and exists(self.lock_name);
            }
            if (self.news) {
                if (now - self.told >= 33 * ms) {
                    self.news = false;
                    self.told = now;
                    self.all.wake();
                } else due = self.told + 33 * ms;
            }
            for (&self.views) |*v| if (v.*) |*x| {
                if (self.locked) {
                    if (x.session != null) due = @min(due orelse now + std.time.ns_per_s, now + std.time.ns_per_s);
                    continue;
                }
                x.take(now);
                if (x.session != null and x.known and x.frame == null) due = @min(due orelse x.due, x.due);
            };
            while (lib.wl_display_prepare_read(self.display) != 0) if (lib.wl_display_dispatch_pending(self.display) < 0) return;
            _ = lib.wl_display_flush(self.display);
            var fds = [_]std.posix.pollfd{
                .{ .fd = lib.wl_display_get_fd(self.display), .events = std.posix.POLL.IN, .revents = 0 },
                .{ .fd = self.all.pipe[0], .events = std.posix.POLL.IN, .revents = 0 },
            };
            const wait: i32 = if (due) |d| @intCast(std.math.clamp(@divTrunc(d - clock() + ms - 1, ms), 0, 1000)) else -1;
            _ = std.posix.poll(&fds, wait) catch 0;
            if (fds[0].revents != 0) {
                if (lib.wl_display_read_events(self.display) < 0) return;
            } else lib.wl_display_cancel_read(self.display);
            if (lib.wl_display_dispatch_pending(self.display) < 0) return;
            if (fds[1].revents != 0) {
                var b: [64]u8 = undefined;
                _ = std.c.read(self.all.pipe[0], &b, b.len);
                self.change();
            }
        }
    }

    fn finish(self: *Line) void {
        for (&self.views) |*v| if (v.*) |*x| x.end();
        for (self.handles.items) |h| std.heap.c_allocator.destroy(h);
        self.handles.deinit(std.heap.c_allocator);
        if (self.gpu) |*g| g.close();
        self.unmark();
        lib.wl_display_disconnect(self.display);
    }
};

pub fn run(all: *preview.Previews) void {
    if (!load()) return;
    var lock_buf: [96]u8 = undefined;
    const lock_name = std.fmt.bufPrint(&lock_buf, "tamamo-wm-{s}.locked", .{std.mem.span(std.c.getenv("WAYLAND_DISPLAY") orelse "wayland-0")}) catch "";
    var slow = exists(crash_name);
    if (slow) std.log.warn("the last preview on the GPU did not end well, using the CPU", .{});
    for (0..4) |_| {
        const display = lib.wl_display_connect(null) orelse return;
        var line: Line = .{ .all = all, .display = display, .slow = slow, .lock_name = lock_name };
        line.serve();
        slow = true;
        line.finish();
    }
}

test "a window of an absurd size is not drawn" {
    const t = std.testing;
    try t.expect(drawable(1920, 1080));
    try t.expect(drawable(7680, 4320));
    try t.expect(!drawable(0, 1080));
    try t.expect(!drawable(8193, 1));
    try t.expect(!drawable(8192, 8192));
    try t.expect(!drawable(std.math.maxInt(u32), std.math.maxInt(u32)));
}
