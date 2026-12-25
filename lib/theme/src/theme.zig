const std = @import("std");
const dvui = @import("dvui");
const tokens = @import("tokens.zig");
const config = @import("tamamo_config");

pub const Tokens = tokens.Tokens(dvui.Color);

pub var current: Tokens = undefined;

fn load(gpa: std.mem.Allocator, io: std.Io) !Tokens {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    errdefer arena.deinit();
    return tokens.load(Tokens, gpa, arena.allocator(), io);
}

pub fn build(t: Tokens) dvui.Theme {
    const body: dvui.Font = .find(.{ .family = t.font_family, .size = t.font_size });
    const press = t.tint.lerp(t.text, 0.08);
    return .{
        .name = t.name,
        .dark = true,
        .font_body = body,
        .font_heading = body.withWeight(.bold),
        .font_title = body.withSize(t.font_size + 4).withWeight(.bold),
        .font_mono = body,
        .focus = t.accent,
        .text_select = t.accent_tint,
        .fill = t.panel,
        .fill_hover = t.item,
        .fill_press = t.tint,
        .text = t.text,
        .text_hover = t.text,
        .text_press = t.text,
        .border = t.line_strong,
        .corner = .round(t.corner),
        .control = .{
            .fill = t.item,
            .fill_hover = t.tint,
            .fill_press = press,
            .text = t.text_control,
            .text_hover = t.text,
            .text_press = t.text,
            .border = t.line_weak,
        },
        .window = .{
            .fill = t.bg,
            .text = t.text,
        },
        .highlight = .{
            .fill = t.accent_tint,
            .fill_hover = t.accent_tint.lerp(t.accent, 0.15),
            .fill_press = t.accent_tint.lerp(t.accent, 0.3),
            .text = t.text,
            .border = t.accent,
        },
        .err = .{
            .fill = t.err_tint,
            .text = t.err,
            .border = t.err,
        },
    };
}

var font_bytes: []const u8 = "";
var font_from: []const u8 = "";
var turn: u32 = 0;
var watcher: ?*config.Watcher = null;
var watching: *dvui.Window = undefined;

fn same(a: Tokens, b: Tokens) bool {
    inline for (@typeInfo(Tokens).@"struct".field_names) |name| {
        const x = @field(a, name);
        const y = @field(b, name);
        if (@TypeOf(x) == []const u8) {
            if (!std.mem.eql(u8, x, y)) return false;
        } else if (!std.meta.eql(x, y)) return false;
    }
    return true;
}

pub fn reread(gpa: std.mem.Allocator, io: std.Io) !bool {
    const t = try load(gpa, io);
    if (turn > 0 and same(current, t)) return false;
    if (!std.mem.eql(u8, font_from, t.font_path)) {
        font_bytes = try mapFile(t.font_path);
        font_from = t.font_path;
    }
    current = t;
    turn +%= 1;
    return true;
}

fn wear(win: *dvui.Window) !void {
    for (win.fonts.database.items) |f| {
        if (f.bytes.ptr == font_bytes.ptr) break;
    } else try win.addFont(current.font_family, font_bytes, null);
    win.themeSet(build(current));
}

pub fn apply(win: *dvui.Window, io: std.Io) !void {
    if (turn == 0) {
        keepEnviron(io);
        _ = try reread(win.gpa, io);
    }
    try wear(win);
}

pub fn open(win: *dvui.Window) !void {
    try apply(win, dvui.io);
    watching = win;
    watcher = config.Watcher.start(std.heap.c_allocator, dvui.io, &.{"theme.zon"}, &wake);
}

fn wake() void {
    dvui.refresh(watching, @src(), null);
}

pub fn follow() bool {
    const w = watcher orelse return false;
    if (!w.take()) return false;
    const win = dvui.currentWindow();
    if (!(reread(win.gpa, dvui.io) catch false)) return false;
    wear(win) catch return false;
    return true;
}

fn keepEnviron(io: std.Io) void {
    const now = std.c.environ;
    var n: usize = 0;
    while (now[n] != null) n += 1;
    const own = std.heap.c_allocator.allocSentinel(?[*:0]u8, n, null) catch return;
    var kept: usize = 0;
    outer: for (now[0..n]) |entry| {
        const name = std.mem.sliceTo(std.mem.span(entry.?), '=');
        for ([_][]const u8{ "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID" }) |used| if (std.mem.eql(u8, name, used)) continue :outer;
        own[kept] = entry;
        kept += 1;
    }
    own[kept] = null;
    const threaded: *std.Io.Threaded = @ptrCast(@alignCast(io.userdata));
    threaded.environ.process_environ = .{ .block = .{ .slice = own[0..kept :null] } };
}

fn mapFile(path: []const u8) ![]const u8 {
    const linux = std.os.linux;
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const rc = linux.open(buf[0..path.len :0], .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(rc) != .SUCCESS) return error.FileNotFound;
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);
    const len = linux.lseek(fd, 0, linux.SEEK.END);
    if (linux.errno(len) != .SUCCESS or len == 0) return error.FileNotFound;
    return std.posix.mmap(null, @intCast(len), .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
}

pub fn takeCtrl(code: dvui.enums.Key) bool {
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key) continue;
        const k = e.evt.key;
        if (k.action != .down or k.code != code or !k.mod.control() or k.mod.shift() or k.mod.alt()) continue;
        e.handled = true;
        return true;
    }
    return false;
}

pub const MenuItem = struct { text: []const u8, on: bool = true };

pub var menu_open = false;

pub fn contextMenu(src: std.builtin.SourceLocation, rect: dvui.Rect.Physical, items: []const MenuItem) ?usize {
    const ctx = dvui.context(src, .{ .rect = rect }, .{});
    defer ctx.deinit();
    const left = lostFocus();
    const at = ctx.activePoint();
    menu_open = at != null;
    var menu = dvui.floatingMenu(@src(), .{ .from = dvui.Rect.Natural.fromPoint(at orelse return null) }, .{});
    defer menu.deinit();
    if (left) menu.menu.close_chain(.unintentional);
    const font = dvui.themeGet().font_body.withSize(current.font_size - 2);
    var chosen: ?usize = null;
    for (items, 0..) |item, i| {
        if (!item.on) {
            dvui.labelNoFmt(@src(), item.text, .{}, .{ .id_extra = i, .expand = .horizontal, .font = font, .padding = .all(6), .color_text = .{ .color = current.text_disabled } });
        } else if (dvui.menuItemLabel(@src(), item.text, .{}, .{ .id_extra = i, .expand = .horizontal, .font = font }) != null) {
            chosen = i;
            menu.close();
        }
    }
    return chosen;
}

var armed_key: u64 = 0;
var armed_until: i128 = 0;

pub fn pressTwice(src: std.builtin.SourceLocation, key: []const u8, text: []const u8, again: []const u8, opts: dvui.Options) bool {
    const own = std.hash.Wyhash.hash(src.line, key) | 1;
    const now = dvui.frameTimeNS();
    const armed = armed_key == own and now < armed_until;
    var look = opts;
    if (armed) {
        look.style = .err;
        dvui.timer(dvui.parentGet().extendId(src, opts.idExtra()), @intCast(@divTrunc(armed_until - now, std.time.ns_per_us) + 1));
    }
    if (!dvui.button(src, if (armed) again else text, .{ .draw_focus = false }, look)) return false;
    armed_key = if (armed) 0 else own;
    armed_until = now + 5 * std.time.ns_per_s;
    dvui.refresh(null, @src(), null);
    return armed;
}

pub fn wantsClose() bool {
    return takeCtrl(.q) or takeCtrl(.w);
}

var had_focus = false;

pub fn lostFocus() bool {
    const sdl = dvui.backend.c;
    const has = sdl.SDL_GetWindowFlags(dvui.currentWindow().backend.impl.window) & sdl.SDL_WINDOW_INPUT_FOCUS != 0;
    defer had_focus = has;
    return had_focus and !has;
}

pub var before_exit: ?*const fn () void = null;

pub fn exitWithDisplay() void {
    const sdl = dvui.backend.c;
    const display = sdl.SDL_GetPointerProperty(sdl.SDL_GetGlobalProperties(), sdl.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return;
    const lib = std.c.dlopen("libwayland-client.so.0", .{ .NOW = true }) orelse return;
    const getFd: *const fn (*anyopaque) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "wl_display_get_fd") orelse return));
    const t = std.Thread.spawn(.{}, watchDisplay, .{getFd(display)}) catch return;
    t.detach();
}

fn watchDisplay(fd: i32) void {
    const linux = std.os.linux;
    var p = [_]linux.pollfd{.{ .fd = fd, .events = 0, .revents = 0 }};
    while (p[0].revents == 0) _ = linux.poll(&p, 1, -1);
    if (before_exit) |f| f();
    std.c._exit(0);
}
