const std = @import("std");
const dvui = @import("dvui");
const layer = @import("tamamo_wl");
const tamamo_theme = @import("tamamo_theme");
const desktop = @import("tamamo_desktop");
const pam = @import("pam.zig");
const secrets = @import("tamamo_secret");

const SDLBackend = dvui.backend;
const c = SDLBackend.c;
const linux = std.os.linux;

const opened = 42;
const refused = 43;
const max_screens = 8;

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn time(out: ?*i64) i64;
extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

const Screen = struct { window: *c.SDL_Window, renderer: *c.SDL_Renderer, back: SDLBackend, win: dvui.Window, surf: layer.LockSurface };

var gpa: std.mem.Allocator = undefined;
var io: std.Io = undefined;
var screens: [max_screens]*Screen = undefined;
var screen_n: usize = 0;
var secret: secrets.Field(c) = .{};
var asked: [512:0]u8 align(4096) = @splat(0);
var asked_n: usize = 0;
var state: std.atomic.Value(u8) = .init(0);
var wake_type: u32 = 0;
var user: [*:0]const u8 = "";

const State = enum(u8) { typing, checking, wrong, broken, ok };

fn stateNow() State {
    return @fromBackingInt(@intCast(state.load(.acquire)));
}

pub fn main(init: std.process.Init) !u8 {
    gpa = init.gpa;
    io = init.io;
    var pipe: [2]i32 = undefined;
    if (linux.errno(linux.pipe2(&pipe, .{ .CLOEXEC = true })) != .SUCCESS) return 1;
    const watcher = std.c.fork();
    if (watcher < 0) return 1;
    if (watcher > 0) {
        _ = linux.close(pipe[1]);
        if (heard(pipe[0], patience_ms)) return 0;
        _ = std.c.kill(-watcher, .KILL);
        _ = std.c.kill(watcher, .KILL);
        return 1;
    }
    _ = std.c.setsid();
    _ = linux.close(pipe[0]);
    var told = false;
    var fast: u32 = 0;
    while (true) {
        const began = seconds();
        var ready: [2]i32 = undefined;
        if (linux.errno(linux.pipe2(&ready, .{ .CLOEXEC = true })) != .SUCCESS) return 1;
        const child = std.c.fork();
        if (child < 0) return 1;
        if (child == 0) {
            _ = linux.close(ready[0]);
            _ = linux.prctl(@backingInt(linux.PR.SET_DUMPABLE), 0, 0, 0, 0);
            const code = show(ready[1]) catch 1;
            std.c._exit(code);
        }
        _ = linux.close(ready[1]);
        const locked = heard(ready[0], -1);
        _ = linux.close(ready[0]);
        if (locked and !told) {
            told = true;
            _ = linux.write(pipe[1], "1", 1);
        }
        var status: c_int = 0;
        while (std.c.waitpid(child, &status, 0) < 0) {}
        const code = if (status & 0x7f == 0) (status >> 8) & 0xff else -1;
        if (code == opened) return 0;
        if (code == refused) {
            if (!told) _ = linux.write(pipe[1], "1", 1);
            return 0;
        }
        if (!told) return 1;
        light(true);
        fast = if (seconds() - began < 5) fast + 1 else 0;
        if (fast >= 3) {
            if (standIn()) return 0;
            fast = 0;
            io.sleep(.fromMilliseconds(1000), .awake) catch {};
        }
        io.sleep(.fromMilliseconds(200), .awake) catch {};
    }
}

const patience_ms = 4000;
const most_offs = 3;
const relight_s = 4;

fn heard(fd: i32, ms: i32) bool {
    var p = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
    while (true) {
        const rc = linux.poll(&p, 1, ms);
        if (linux.errno(rc) == .INTR) continue;
        if (linux.errno(rc) != .SUCCESS or rc == 0) return false;
        var byte: [1]u8 = undefined;
        const n = linux.read(fd, &byte, 1);
        if (linux.errno(n) == .INTR) continue;
        return linux.errno(n) == .SUCCESS and n == 1;
    }
}

fn standIn() bool {
    const child = std.c.fork();
    if (child < 0) return false;
    if (child == 0) {
        const argv = [_:null]?[*:0]const u8{ "/usr/bin/swaylock", "-c", "0a293d", null };
        _ = std.c.execve("/usr/bin/swaylock", &argv, std.c.environ);
        std.c._exit(1);
    }
    var status: c_int = 0;
    while (std.c.waitpid(child, &status, 0) < 0) {}
    return status == 0;
}

fn light(on: bool) void {
    const middle = std.c.fork();
    if (middle < 0) return;
    if (middle == 0) {
        if (std.c.fork() == 0) {
            const up = [_:null]?[*:0]const u8{ "/usr/libexec/tamamo-key", "wake", null };
            const down = [_:null]?[*:0]const u8{ "/usr/bin/wlopm", "--off", "*", null };
            const argv: [*:null]const ?[*:0]const u8 = if (on) &up else &down;
            _ = std.c.execve(argv[0].?, argv, std.c.environ);
        }
        std.c._exit(0);
    }
    var status: c_int = 0;
    while (std.c.waitpid(middle, &status, 0) < 0) {}
}

fn darkAfter() u32 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return @as(u32, desktop.load(arena.allocator(), io).idle.locked_screen_off_minutes) * 60_000;
}

fn seconds() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return ts.sec;
}

fn wake() void {
    var e: c.SDL_Event = std.mem.zeroes(c.SDL_Event);
    e.type = wake_type;
    _ = c.SDL_PushEvent(&e);
}

fn show(ready: i32) !u8 {
    secret.lockMemory();
    _ = linux.mlock(@ptrCast(&asked), asked.len);
    user = (std.c.getpwuid(std.c.getuid()) orelse return error.NoUser).name orelse return error.NoUser;
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "wayland");
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_ALLOW_SCREENSAVER, "1");
    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.Sdl;
    const display = c.SDL_GetPointerProperty(c.SDL_GetGlobalProperties(), c.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return error.NoWayland;
    wake_type = c.SDL_RegisterEvents(1);
    var lock: layer.Lock = undefined;
    if (!lock.start(display, &wake)) return error.NoLock;
    try addScreens(&lock);
    var told = false;
    var untouched: layer.Untouched = .{};
    var dark = false;
    var off_at: ?i64 = null;
    var offs: u8 = 0;
    var lit_at: ?i64 = null;
    while (true) {
        if (lock.finished) return refused;
        if (lock.locked and !told) {
            told = true;
            _ = linux.write(ready, "1", 1);
            const ms = darkAfter();
            if (ms > 0) _ = untouched.start(display, ms, &wake);
        }
        if (untouched.now != dark) {
            dark = untouched.now;
            off_at = null;
            offs = 0;
            light(!dark);
            lit_at = if (dark) null else seconds();
        }
        if (off_at) |at| if (seconds() >= at) {
            off_at = null;
            offs += 1;
            light(false);
        };
        const nstime = c.SDL_GetTicksNS();
        for (screens[0..screen_n]) |s| {
            if (s.surf.ack()) |size| _ = c.SDL_SetWindowSize(s.window, @intCast(size[0]), @intCast(size[1]));
            try s.win.begin(nstime);
            draw();
            _ = try s.win.end(.{});
        }
        if (stateNow() == .ok and lock.locked) {
            if (dark) light(true);
            return if (lock.unlock()) opened else 1;
        }
        var e: c.SDL_Event = undefined;
        if (!c.SDL_WaitEventTimeout(&e, if (off_at != null) 500 else if (dark) -1 else untilNextMinute())) {
            if (stateNow() == .wrong or stateNow() == .broken) state.store(@backingInt(State.typing), .release);
            continue;
        }
        var changed = false;
        while (true) {
            if (e.type == c.SDL_EVENT_QUIT) return 1;
            if (e.type == c.SDL_EVENT_DISPLAY_ADDED or e.type == c.SDL_EVENT_DISPLAY_REMOVED) changed = true;
            if (e.type == c.SDL_EVENT_KEY_DOWN) {
                if (lit_at) |at| if (seconds() - at >= relight_s) {
                    lit_at = seconds();
                    light(true);
                };
                onKey(&e.key);
            }
            if (!c.SDL_PollEvent(&e)) break;
        }
        if (changed) {
            dropScreens();
            try addScreens(&lock);
            if (dark and offs < most_offs) off_at = seconds() + 3;
        }
    }
}

fn untilNextMinute() i32 {
    if (stateNow() == .wrong or stateNow() == .broken) return 2500;
    return @intCast((60 - @mod(time(null), 60)) * 1000 + 50);
}

fn onKey(k: *const c.SDL_KeyboardEvent) void {
    if (stateNow() == .checking or stateNow() == .ok) return;
    switch (secret.press(k)) {
        .enter => ask(),
        .cancel => clear(),
        .changed => state.store(@backingInt(State.typing), .release),
        .none => {},
    }
}

fn clear() void {
    secret.clear();
    state.store(@backingInt(State.typing), .release);
}

fn ask() void {
    if (secret.n == 0) return;
    asked_n = secret.n;
    @memcpy(asked[0..asked_n], secret.text());
    asked[asked_n] = 0;
    clear();
    state.store(@backingInt(State.checking), .release);
    const t = std.Thread.spawn(.{}, judge, .{}) catch {
        state.store(@backingInt(State.broken), .release);
        return;
    };
    t.detach();
}

fn judge() void {
    const result = pam.check(user, asked[0..asked_n :0]);
    std.crypto.secureZero(u8, &asked);
    state.store(@backingInt(@as(State, switch (result) {
        .ok => .ok,
        .wrong => .wrong,
        .broken => .broken,
    })), .release);
    wake();
}

fn addScreens(lock: *layer.Lock) !void {
    var count: c_int = 0;
    const ids = c.SDL_GetDisplays(&count) orelse return;
    defer c.SDL_free(ids);
    for (ids[0..@intCast(count)], 0..) |id, i| {
        if (screen_n == max_screens) break;
        const output = c.SDL_GetPointerProperty(c.SDL_GetDisplayProperties(id), c.SDL_PROP_DISPLAY_WAYLAND_WL_OUTPUT_POINTER, null) orelse continue;
        screens[screen_n] = addScreen(lock, output, i) catch continue;
        screen_n += 1;
    }
    if (count > 0 and screen_n == 0) return error.NoSurface;
}

fn addScreen(lock: *layer.Lock, output: *anyopaque, i: usize) !*Screen {
    const s = try gpa.create(Screen);
    errdefer gpa.destroy(s);
    const props = c.SDL_CreateProperties();
    defer c.SDL_DestroyProperties(props);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_WAYLAND_SURFACE_ROLE_CUSTOM_BOOLEAN, true);
    _ = c.SDL_SetBooleanProperty(props, c.SDL_PROP_WINDOW_CREATE_HIGH_PIXEL_DENSITY_BOOLEAN, true);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, 640);
    _ = c.SDL_SetNumberProperty(props, c.SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, 480);
    s.window = c.SDL_CreateWindowWithProperties(props) orelse return error.Sdl;
    errdefer c.SDL_DestroyWindow(s.window);
    const surface = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(s.window), c.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null) orelse return error.Sdl;
    if (!lock.wrap(surface, output, &s.surf)) return error.NoSurface;
    errdefer s.surf.destroy();
    if (s.surf.ack()) |size| _ = c.SDL_SetWindowSize(s.window, @intCast(size[0]), @intCast(size[1]));
    s.renderer = c.SDL_CreateRenderer(s.window, null) orelse return error.Sdl;
    const pma = c.SDL_ComposeCustomBlendMode(c.SDL_BLENDFACTOR_ONE, c.SDL_BLENDFACTOR_ONE_MINUS_SRC_ALPHA, c.SDL_BLENDOPERATION_ADD, c.SDL_BLENDFACTOR_ONE, c.SDL_BLENDFACTOR_ONE_MINUS_SRC_ALPHA, c.SDL_BLENDOPERATION_ADD);
    _ = c.SDL_SetRenderDrawBlendMode(s.renderer, pma);
    s.back = SDLBackend.init(io, s.window, s.renderer);
    s.win = try dvui.Window.init(@src(), gpa, s.back.backend(), .{ .id_extra = i });
    s.win.begin(s.win.frame_time_ns) catch {};
    tamamo_theme.apply(&s.win, io) catch {};
    _ = s.win.end(.{}) catch {};
    return s;
}

fn dropScreens() void {
    for (screens[0..screen_n]) |s| {
        s.win.deinit();
        s.back.deinit();
        c.SDL_DestroyRenderer(s.renderer);
        s.surf.destroy();
        c.SDL_DestroyWindow(s.window);
        gpa.destroy(s);
    }
    screen_n = 0;
}

const days = [_][]const u8{ "日", "月", "火", "水", "木", "金", "土" };

fn draw() void {
    const t = dvui.themeGet();
    var all = dvui.box(@src(), .{}, .{ .expand = .both, .background = true, .color_fill = .{ .color = tamamo_theme.current.water }, .corners = .all(0) });
    defer all.deinit();
    var column = dvui.box(@src(), .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5 });
    defer column.deinit();
    const at = time(null);
    var tm: Tm = undefined;
    _ = localtime_r(&at, &tm);
    var buf: [64]u8 = undefined;
    dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, "{d}:{d:0>2}", .{ @as(u32, @intCast(tm.hour)), @as(u32, @intCast(tm.min)) }) catch "", .{ .align_x = 0.5 }, .{ .gravity_x = 0.5, .padding = .{}, .min_size_content = .{ .w = 420 }, .font = t.font_body.withWeight(.bold).withSize(tamamo_theme.current.font_size * 5.25) });
    dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, "{d}月{d}日({s})", .{ @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)), days[@intCast(tm.wday)] }) catch "", .{ .align_x = 0.5 }, .{ .gravity_x = 0.5, .padding = .{}, .margin = .{ .h = 36 }, .font = t.font_body.withSize(tamamo_theme.current.font_size + 2) });
    {
        var field = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 0.5, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .min_size_content = .{ .w = 300, .h = 44 }, .max_size_content = .{ .w = 300, .h = 44 } });
        defer field.deinit();
        const n = secret.count();
        if (n == 0 or stateNow() == .checking) {
            dvui.labelNoFmt(@src(), if (stateNow() == .checking) "確かめています" else "パスワード", .{ .align_x = 0.5 }, .{ .expand = .horizontal, .gravity_y = 0.5, .padding = .{}, .font = t.font_body.withSize(tamamo_theme.current.font_size - 1) });
        } else {
            const shown = @min(n, 20);
            var dots = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 0.5, .gravity_y = 0.5 });
            defer dots.deinit();
            for (0..shown) |i| _ = dvui.spacer(@src(), .{ .id_extra = i, .min_size_content = .{ .w = 8, .h = 8 }, .margin = .{ .x = 3, .w = 3 }, .background = true, .corners = .all(4), .color_fill = .{ .color = t.color(.window, .text) } });
        }
    }
    const message = switch (stateNow()) {
        .wrong => "パスワードが違います",
        .broken => "確かめられませんでした。もう一度試してください",
        else => if (c.SDL_GetModState() & c.SDL_KMOD_CAPS != 0) "Caps Lock が入っています" else " ",
    };
    dvui.labelNoFmt(@src(), message, .{ .align_x = 0.5 }, .{ .gravity_x = 0.5, .margin = .{ .y = 12 }, .padding = .{}, .min_size_content = .{ .w = 420 }, .font = t.font_body.withSize(tamamo_theme.current.font_size - 1) });
}
