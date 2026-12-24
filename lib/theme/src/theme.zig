const std = @import("std");
const dvui = @import("dvui");
const tokens = @import("tokens.zig");

pub const Tokens = tokens.Tokens(dvui.Color);

pub var current: Tokens = undefined;

var arena_state: std.heap.ArenaAllocator = undefined;

pub fn load(gpa: std.mem.Allocator, io: std.Io) !Tokens {
    arena_state = .init(std.heap.page_allocator);
    current = try tokens.load(Tokens, gpa, arena_state.allocator(), io);
    return current;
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

var applied: ?struct { tokens: Tokens, font: []const u8 } = null;

pub fn apply(win: *dvui.Window, io: std.Io) !Tokens {
    if (applied == null) {
        keepEnviron(io);
        const t = try load(win.gpa, io);
        applied = .{ .tokens = t, .font = try mapFile(t.font_path) };
    }
    const a = applied.?;
    try dvui.addFont(a.tokens.font_family, a.font, null);
    win.themeSet(build(a.tokens));
    return a.tokens;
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
