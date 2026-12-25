const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const layer = @import("tamamo_wl");
const popup = @import("tamamo_popup");
const area = @import("area.zig");

const c = dvui.backend.c;
const linux = std.os.linux;
const Rect = area.Rect;
const Physical = dvui.Rect.Physical;

pub const panic = std.debug.FullPanic(std.debug.defaultPanic);

const Mode = enum { area, window, screen };
const Screen = struct { rect: Rect, picture: area.Picture, output: *anyopaque, popup: ?*popup.Popup = null, texture: ?dvui.Texture = null, bar: Physical = .{} };

const max_screens = 8;
const reach = 10;
const left = 3;
const unsaved = 4;
const lock_now = 2 | 4;

var gpa: std.mem.Allocator = undefined;
var io: std.Io = undefined;
var wake_type: u32 = 0;
var screens: [max_screens]Screen = undefined;
var screen_n: usize = 0;
var windows: std.ArrayList(Rect) = .empty;
var active_window: ?usize = null;
var lock_fd: ?i32 = null;
var mode: Mode = .area;
var chosen: Rect = .{};
var over: [2]f32 = .{ 0, 0 };
var at_window: ?usize = null;
var at_screen: usize = 0;
var grab: ?area.Grab = null;
var fresh = false;
var state: enum { asking, take, leave } = .asking;

fn wake() void {
    var e: c.SDL_Event = std.mem.zeroes(c.SDL_Event);
    e.type = wake_type;
    _ = c.SDL_PushEvent(&e);
}

pub fn main(init: std.process.Init) !u8 {
    gpa = init.gpa;
    io = init.io;
    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.next();
    const word = args.next() orelse return 2;
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "wayland");
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_ALLOW_SCREENSAVER, "1");
    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.Sdl;
    const display = c.SDL_GetPointerProperty(c.SDL_GetGlobalProperties(), c.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return error.NoWayland;
    wake_type = c.SDL_RegisterEvents(1);
    var shell: layer.Shell = undefined;
    if (!shell.connect(display)) return error.NoShell;
    var wins: layer.Windows = .{ .gpa = gpa };
    if (wins.connect(&shell)) readWindows(&wins);
    if (std.mem.eql(u8, word, "--focused")) return printFocused(&wins);
    if (!alone()) return left;

    try takePictures();
    if (screen_n == 0) return error.NoScreen;
    remember();
    var mx: f32 = 0;
    var my: f32 = 0;
    _ = c.SDL_GetGlobalMouseState(&mx, &my);
    at_screen = screenAt(mx, my) orelse 0;
    if (!fits(chosen)) chosen = middle(screens[at_screen].rect);
    for (screens[0..screen_n], 0..) |*s, i| {
        s.popup = popup.Popup.create(gpa, io, &shell, .{ .layer = .overlay, .namespace = "tamamo-shot", .output = s.output, .keyboard = 1 }, &wake, false, 300 + i) orelse return error.NoSurface;
    }
    try ask();
    for (screens[0..screen_n]) |*s| if (s.popup) |p| p.destroy(gpa);
    _ = c.SDL_PumpEvents();
    if (state != .take) return left;
    store();
    const target = targetNow() orelse return 1;
    if (lock_fd) |fd| _ = linux.close(fd);
    save(word, target) catch |err| {
        std.log.err("save: {}", .{err});
        std.Io.Dir.cwd().deleteFile(io, word) catch {};
        return unsaved;
    };
    return 0;
}

fn alone() bool {
    var buf: [200]u8 = undefined;
    const dir = std.mem.span(std.c.getenv("XDG_RUNTIME_DIR") orelse return true);
    const path = std.fmt.bufPrintSentinel(&buf, "{s}/tamamo-shot.lock", .{dir}, 0) catch return true;
    const rc = linux.open(path, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, 0o600);
    if (linux.errno(rc) != .SUCCESS) return true;
    lock_fd = @intCast(rc);
    return linux.errno(linux.syscall2(.flock, rc, lock_now)) == .SUCCESS;
}

fn readWindows(wins: *layer.Windows) void {
    for (0..40) |_| {
        wins.pull();
        if (wins.online) break;
        io.sleep(.fromMilliseconds(5), .awake) catch {};
    }
    for (wins.list.items) |w| if (w.here and !w.minimized and w.w > 0 and w.h > 0) {
        if (w.active()) active_window = windows.items.len;
        windows.append(gpa, .{ .x = @floatFromInt(w.x), .y = @floatFromInt(w.y), .w = @floatFromInt(w.w), .h = @floatFromInt(w.h) }) catch return;
    };
}

fn printFocused(wins: *layer.Windows) !u8 {
    for (wins.list.items) |w| if (w.active() and w.here and !w.minimized) {
        var buf: [80]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "{d},{d} {d}x{d}\n", .{ w.x, w.y, w.w, w.h });
        _ = linux.write(1, text.ptr, text.len);
        return 0;
    };
    return 1;
}

fn takePictures() !void {
    var count: c_int = 0;
    const ids = c.SDL_GetDisplays(&count) orelse return;
    defer c.SDL_free(ids);
    var children: [max_screens]std.process.Child = undefined;
    var rects: [max_screens]Rect = undefined;
    var outputs: [max_screens]*anyopaque = undefined;
    var n: usize = 0;
    for (ids[0..@intCast(count)]) |id| {
        if (n == max_screens) break;
        var b: c.SDL_Rect = undefined;
        if (!c.SDL_GetDisplayBounds(id, &b) or b.w <= 0 or b.h <= 0) continue;
        outputs[n] = c.SDL_GetPointerProperty(c.SDL_GetDisplayProperties(id), c.SDL_PROP_DISPLAY_WAYLAND_WL_OUTPUT_POINTER, null) orelse continue;
        var buf: [80]u8 = undefined;
        const spot = try std.fmt.bufPrint(&buf, "{d},{d} {d}x{d}", .{ b.x, b.y, b.w, b.h });
        children[n] = try std.process.spawn(io, .{ .argv = &.{ "grim", "-t", "ppm", "-g", spot, "-" }, .stdin = .ignore, .stdout = .pipe, .stderr = .ignore });
        rects[n] = .{ .x = @floatFromInt(b.x), .y = @floatFromInt(b.y), .w = @floatFromInt(b.w), .h = @floatFromInt(b.h) };
        n += 1;
    }
    for (children[0..n], rects[0..n], outputs[0..n]) |*child, r, output| {
        var from = child.stdout.?.readerStreaming(io, &.{});
        const bytes = from.interface.allocRemaining(gpa, .limited(1 << 29)) catch "";
        _ = child.wait(io) catch {};
        var picture = readPpm(bytes) orelse continue;
        gpa.free(bytes);
        picture.place = r;
        screens[screen_n] = .{ .rect = r, .picture = picture, .output = output };
        screen_n += 1;
    }
}

fn readPpm(bytes: []const u8) ?area.Picture {
    var it = std.mem.tokenizeAny(u8, bytes[0..@min(bytes.len, 64)], " \n");
    if (!std.mem.eql(u8, it.next() orelse return null, "P6")) return null;
    const w = std.fmt.parseInt(usize, it.next() orelse return null, 10) catch return null;
    const h = std.fmt.parseInt(usize, it.next() orelse return null, 10) catch return null;
    if (!std.mem.eql(u8, it.next() orelse return null, "255")) return null;
    const body = bytes[it.index + 1 ..];
    if (body.len < w * h * 3) return null;
    const out = gpa.alloc([4]u8, w * h) catch return null;
    for (out, 0..) |*p, i| p.* = .{ body[i * 3], body[i * 3 + 1], body[i * 3 + 2], 255 };
    return .{ .place = .{}, .w = w, .h = h, .pixels = out };
}

fn middle(r: Rect) Rect {
    return .{ .x = @round(r.x + r.w / 4), .y = @round(r.y + r.h / 4), .w = @round(r.w / 2), .h = @round(r.h / 2) };
}

fn fits(r: Rect) bool {
    if (r.w < 4 or r.h < 4) return false;
    var seen: f32 = 0;
    for (screens[0..screen_n]) |s| if (s.rect.meet(r)) |m| {
        seen += m.w * m.h;
    };
    return seen > r.w * r.h * 0.95;
}

fn screenAt(x: f32, y: f32) ?usize {
    for (screens[0..screen_n], 0..) |s, i| if (s.rect.contains(x, y)) return i;
    return null;
}

fn windowAt(x: f32, y: f32) ?usize {
    if (active_window) |i| {
        const r = windows.items[i];
        const s = screens[screenAt(x, y) orelse at_screen].rect;
        if (r.contains(x, y) and r.w * r.h > s.w * s.h * 0.8) return i;
    }
    var best: ?usize = null;
    for (windows.items, 0..) |r, i| if (r.contains(x, y)) {
        if (best == null or r.w * r.h < windows.items[best.?].w * windows.items[best.?].h) best = i;
    };
    return best;
}

fn whole() Rect {
    var all = screens[0].rect;
    for (screens[1..screen_n]) |s| {
        const right = @max(all.x + all.w, s.rect.x + s.rect.w);
        const bottom = @max(all.y + all.h, s.rect.y + s.rect.h);
        all.x = @min(all.x, s.rect.x);
        all.y = @min(all.y, s.rect.y);
        all.w = right - all.x;
        all.h = bottom - all.y;
    }
    return all;
}

fn targetNow() ?Rect {
    return switch (mode) {
        .area => if (chosen.w >= 1 and chosen.h >= 1) chosen else null,
        .window => if (at_window) |i| windows.items[i] else null,
        .screen => screens[at_screen].rect,
    };
}

fn ask() !void {
    while (state == .asking) {
        var events: [64]c.SDL_Event = undefined;
        var n: usize = 0;
        while (n < events.len and c.SDL_PollEvent(&events[n])) n += 1;
        const now = c.SDL_GetTicksNS();
        var wait: u32 = std.math.maxInt(u32);
        for (screens[0..screen_n], 0..) |*s, i| {
            const p = s.popup.?;
            if (p.surf.closed) return;
            if (p.surf.ack()) |size| _ = c.SDL_SetWindowSize(p.window, @intCast(size[0]), @intCast(size[1]));
            try p.win.begin(now);
            for (events[0..n]) |*e| {
                if (e.type == c.SDL_EVENT_QUIT) return;
                if (c.SDL_GetWindowFromEvent(e) == p.window) _ = try p.back.addEvent(&p.win, e.*);
            }
            frame(s, i);
            wait = @min(wait, p.win.waitTime(try p.win.end(.{})));
        }
        if (state != .asking) return;
        if (n > 0) {
            for (screens[0..screen_n]) |*s| dvui.refresh(&s.popup.?.win, @src(), null);
            continue;
        }
        _ = c.SDL_WaitEventTimeout(null, if (wait == std.math.maxInt(u32)) -1 else @intCast(@min(1000, wait / 1000 + 1)));
    }
}

fn frame(s: *Screen, index: usize) void {
    const k = dvui.windowNaturalScale();
    const full = dvui.windowRectPixels();
    var all = dvui.overlay(@src(), .{ .expand = .both });
    defer all.deinit();
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |m| onMouse(s, index, e, m, k),
            .key => |ke| if (ke.action == .down and onKey(ke)) {
                e.handled = true;
            },
            else => {},
        }
    }
    if (s.texture == null) s.texture = dvui.Texture.fromPixelsPMA(@ptrCast(s.picture.pixels), @intCast(s.picture.w), @intCast(s.picture.h), .linear) catch null;
    if (s.texture) |t| dvui.renderTexture(t, .{ .r = full, .s = 1 }, .{}) catch {};
    const target = targetNow();
    shade(s, target, full, k);
    if (target) |t| if (t.meet(s.rect) != null) outline(s, t, k);
    if (index == at_bar and grab == null) toolbar(s);
    cursor(s, index);
}

var at_bar: usize = 0;

fn local(s: *const Screen, r: Rect, k: f32) Physical {
    return .{ .x = (r.x - s.rect.x) * k, .y = (r.y - s.rect.y) * k, .w = r.w * k, .h = r.h * k };
}

fn shade(s: *const Screen, target: ?Rect, full: Physical, k: f32) void {
    const veil = tamamo_theme.current.veil;
    const part = if (target) |t| t.meet(s.rect) else null;
    const hole = if (part) |p| local(s, p, k) else return full.fill(.{}, .{ .color = .{ .color = veil } });
    for ([_]Physical{
        .{ .x = 0, .y = 0, .w = full.w, .h = hole.y },
        .{ .x = 0, .y = hole.y + hole.h, .w = full.w, .h = full.h - hole.y - hole.h },
        .{ .x = 0, .y = hole.y, .w = hole.x, .h = hole.h },
        .{ .x = hole.x + hole.w, .y = hole.y, .w = full.w - hole.x - hole.w, .h = hole.h },
    }) |r| if (r.w > 0 and r.h > 0) r.fill(.{}, .{ .color = .{ .color = veil } });
}

fn outline(s: *const Screen, t: Rect, k: f32) void {
    const accent = tamamo_theme.current.accent;
    const r = local(s, t, k);
    r.stroke(.{}, .{ .thickness = 2 * k, .color = .{ .color = accent } });
    if (mode == .area) for ([_]f32{ 0, 0.5, 1 }) |fx| for ([_]f32{ 0, 0.5, 1 }) |fy| {
        if (fx == 0.5 and fy == 0.5) continue;
        const d = 10 * k;
        const dot: Physical = .{ .x = r.x + r.w * fx - d / 2, .y = r.y + r.h * fy - d / 2, .w = d, .h = d };
        dot.fill(.all(d / 2), .{ .color = .{ .color = accent } });
    };
    if (s.rect.contains(t.x, t.y) or at_bar < screen_n and &screens[at_bar] == s) {
        var scale: f32 = 0;
        for (screens[0..screen_n]) |x| if (x.rect.meet(t) != null) {
            scale = @max(scale, x.picture.scale());
        };
        var buf: [40]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d:.0} × {d:.0}", .{ @round(t.w * scale), @round(t.h * scale) }) catch return;
        const x = std.math.clamp(t.x - s.rect.x, 4, @max(4, s.rect.w - 140));
        const y = if (t.y - s.rect.y > 34) t.y - s.rect.y - 32 else @max(4, t.y - s.rect.y + 8);
        var box = dvui.box(@src(), .{}, .{ .rect = .{ .x = x, .y = y, .w = 130, .h = 26 }, .background = true, .style = .window, .corners = .all(tamamo_theme.current.radius.part) });
        defer box.deinit();
        dvui.labelNoFmt(@src(), text, .{ .align_x = 0.5, .align_y = 0.5 }, .{ .expand = .both, .padding = .{}, .font = tamamo_theme.ui.small() });
    }
}

fn toolbar(s: *Screen) void {
    const space = tamamo_theme.current.space;
    var column = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 0.5, .gravity_y = 1, .margin = .{ .h = 28 }, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .padding = .all(space.card) });
    defer {
        s.bar = column.data().borderRectScale().r;
        column.deinit();
    }
    if (tamamo_theme.ui.choice(@src(), "範囲", mode == .area)) setMode(.area);
    if (tamamo_theme.ui.choice(@src(), "ウィンドウ", mode == .window)) setMode(.window);
    if (tamamo_theme.ui.choice(@src(), "画面", mode == .screen)) setMode(.screen);
    _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 16 } });
    if (dvui.button(@src(), "撮る", .{ .draw_focus = false }, .{ .style = .highlight, .gravity_y = 0.5, .margin = .{ .x = space.gap, .w = space.gap }, .padding = .{ .x = 16, .y = 6, .w = 16, .h = 6 } })) take();
    if (dvui.button(@src(), "やめる", .{ .draw_focus = false }, .{ .gravity_y = 0.5, .margin = .{ .x = space.gap, .w = space.gap } })) state = .leave;
}

fn setMode(m: Mode) void {
    mode = m;
    at_screen = screenAt(over[0], over[1]) orelse at_screen;
    at_window = if (m == .window) windowAt(over[0], over[1]) orelse (if (windows.items.len > 0) 0 else null) else null;
}

fn take() void {
    if (targetNow() != null) state = .take;
}

fn onKey(k: dvui.Event.Key) bool {
    switch (k.code) {
        .escape => state = .leave,
        .enter, .kp_enter, .space => take(),
        .s => setMode(.area),
        .w => setMode(.window),
        .c => if (k.mod.control()) take() else setMode(.screen),
        else => return false,
    }
    return true;
}

fn onMouse(s: *Screen, index: usize, e: *dvui.Event, m: dvui.Event.Mouse, k: f32) void {
    const x = m.p.x / k + s.rect.x;
    const y = m.p.y / k + s.rect.y;
    const on_bar = grab == null and index == at_bar and s.bar.contains(m.p);
    switch (m.action) {
        .motion => {
            over = .{ x, y };
            if (grab) |g| {
                e.handled = true;
                if (fresh) {
                    chosen = Rect.between(g.from[0], g.from[1], x, y).meet(whole()) orelse chosen;
                } else chosen = g.moved(x, y, whole());
                return;
            }
            if (on_bar) return;
            if (screenAt(x, y)) |i| at_bar = i;
            if (mode == .window) at_window = windowAt(x, y) orelse at_window;
            if (mode == .screen) at_screen = screenAt(x, y) orelse at_screen;
        },
        .press => {
            if (on_bar or m.button != .left) return;
            e.handled = true;
            switch (mode) {
                .area => {
                    const side = area.sideAt(chosen, x, y, reach);
                    fresh = side == null;
                    grab = .{ .side = side orelse .{ 1, 1 }, .from = .{ x, y }, .was = chosen };
                },
                .window, .screen => take(),
            }
        },
        .release => if (m.button == .left) if (grab) |g| {
            e.handled = true;
            if (fresh and (chosen.w < 4 or chosen.h < 4)) chosen = g.was;
            grab = null;
        },
        else => {},
    }
}

fn cursor(s: *const Screen, index: usize) void {
    if (index != (screenAt(over[0], over[1]) orelse index)) return;
    _ = s;
    if (mode != .area) return;
    const side = if (grab) |g| (if (fresh) null else g.side) else area.sideAt(chosen, over[0], over[1], reach);
    const v = side orelse return dvui.cursorSet(.crosshair);
    dvui.cursorSet(if (v[0] == 0 and v[1] == 0) .arrow_all else if (v[0] == 0) .arrow_n_s else if (v[1] == 0) .arrow_w_e else if (v[0] == v[1]) .arrow_nw_se else .arrow_ne_sw);
}

fn save(path: []const u8, target: Rect) !void {
    var pictures: [max_screens]area.Picture = undefined;
    for (screens[0..screen_n], pictures[0..screen_n]) |s, *p| p.* = s.picture;
    const got = try area.cut(gpa, pictures[0..screen_n], target);
    var png: std.Io.Writer.Allocating = .init(gpa);
    try dvui.PNGEncoder.writeWithResolution(&png.writer, std.mem.sliceAsBytes(got.pixels), @intCast(got.w), @intCast(got.h), 0);
    if (!std.mem.endsWith(u8, png.written(), "IEND\xaeB`\x82")) return error.Encode;
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, png.written());
}

fn statePath(buf: []u8) ?[]const u8 {
    if (std.c.getenv("XDG_STATE_HOME")) |p| if (p[0] == '/') return std.fmt.bufPrint(buf, "{s}/tamamo-shot", .{p}) catch null;
    return std.fmt.bufPrint(buf, "{s}/.local/state/tamamo-shot", .{std.c.getenv("HOME") orelse return null}) catch null;
}

fn remember() void {
    var buf: [300]u8 = undefined;
    const text = std.Io.Dir.cwd().readFileAlloc(io, statePath(&buf) orelse return, gpa, .limited(200)) catch return;
    defer gpa.free(text);
    var it = std.mem.tokenizeAny(u8, text, " \n");
    mode = std.meta.stringToEnum(Mode, it.next() orelse return) orelse return;
    var r: Rect = .{};
    inline for (.{ &r.x, &r.y, &r.w, &r.h }) |v| v.* = std.fmt.parseFloat(f32, it.next() orelse return) catch return;
    if (std.math.isFinite(r.x + r.y + r.w + r.h)) chosen = r;
}

fn store() void {
    var buf: [300]u8 = undefined;
    const path = statePath(&buf) orelse return;
    var text: [160]u8 = undefined;
    const line = std.fmt.bufPrint(&text, "{s} {d:.0} {d:.0} {d:.0} {d:.0}\n", .{ @tagName(mode), chosen.x, chosen.y, chosen.w, chosen.h }) catch return;
    if (std.fs.path.dirname(path)) |d| std.Io.Dir.cwd().createDirPath(io, d) catch {};
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = line }) catch {};
}
