const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const hud = @import("tamamo_look");
const prefs = @import("prefs.zig");
const kit = hud.kit;
const rows = hud.rows;
const sdl = dvui.backend.c;

const width = 540;
const edge: dvui.Rect = .{ .x = 26, .y = 12, .w = 26, .h = 12 };
const between = 24;
const row_n = 6;
const live_ns = 150 * std.time.ns_per_ms;

pub fn open() void {
    tamamo_theme.app.launch(&.{ "/proc/self/exe", "--settings" }) catch {};
}

fn lockPath(buf: []u8) ?[:0]const u8 {
    const dir = std.c.getenv("XDG_RUNTIME_DIR") orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/tamamo-term-settings", .{std.mem.span(dir)}, 0) catch null;
}

pub fn takeOver() void {
    const linux = std.os.linux;
    var buf: [256]u8 = undefined;
    const path = lockPath(&buf) orelse return;
    const rc = linux.open(path, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, 0o600);
    if (linux.errno(rc) != .SUCCESS) return;
    const fd: linux.fd_t = @intCast(rc);
    for (0..40) |i| {
        if (linux.errno(linux.flock(fd, 2 | 4)) == .SUCCESS) break;
        var text: [16]u8 = undefined;
        const n = linux.pread(fd, &text, text.len, 0);
        if (i == 0 and linux.errno(n) == .SUCCESS) if (std.fmt.parseInt(linux.pid_t, std.mem.trim(u8, text[0..n], " \n"), 10)) |pid| {
            if (pid > 1) _ = linux.kill(pid, .TERM);
        } else |_| {};
        _ = std.c.nanosleep(&.{ .sec = 0, .nsec = 25 * std.time.ns_per_ms }, null);
    }
    var text: [16]u8 = undefined;
    const mine = std.fmt.bufPrint(&text, "{d}\n", .{linux.getpid()}) catch return;
    _ = linux.ftruncate(fd, 0);
    _ = linux.pwrite(fd, mine.ptr, mine.len, 0);
}

pub fn init(win: *dvui.Window) !void {
    try tamamo_theme.open(win);
    tamamo_theme.app.start(dvui.io);
    _ = sdl.SDL_SetWindowTitle(win.backend.impl.window, "ターミナルの設定");
    fit(win);
    hud.frame.fixed = true;
    kit.dress(win);
}

var fitted: f32 = 0;

fn fit(win: *dvui.Window) void {
    if (fitted == hud.big()) return;
    fitted = hud.big();
    const w: c_int = @round(width * @max(1, fitted));
    const h: c_int = @round(kit.head_height + edge.y + 2 * kit.sectionHeight() + between + row_n * rows.height + 20 * fitted + edge.h);
    const handle = win.backend.impl.window;
    _ = sdl.SDL_SetWindowMinimumSize(handle, 0, 0);
    _ = sdl.SDL_SetWindowMaximumSize(handle, 0, 0);
    _ = sdl.SDL_SetWindowSize(handle, w, h);
    _ = sdl.SDL_SetWindowMinimumSize(handle, w, h);
    _ = sdl.SDL_SetWindowMaximumSize(handle, w, h);
}

fn choose(label: []const u8, idx: usize, names: []const []const u8, value: anytype) void {
    const T = @TypeOf(value.*);
    var at: usize = if (T == bool) @intFromBool(!value.*) else @backingInt(value.*);
    if (rows.choose(label, idx, names, &at)) value.* = if (T == bool) at == 0 else @fromBackingInt(@intCast(at));
}

pub fn frame() !dvui.App.Result {
    const gpa = dvui.currentWindow().gpa;
    const all = kit.begin(@src());
    defer kit.end(all);
    fit(dvui.currentWindow());
    kit.title(.gear, "ターミナルの設定");
    var close = tamamo_theme.app.wantsClose();
    for (dvui.events()) |*e| {
        if (!e.handled and e.evt == .key and e.evt.key.action == .down and e.evt.key.code == .escape) close = true;
    }
    if (close) return .close;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var now = prefs.wanted(arena.allocator());
    const before = now;
    {
        var page = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .padding = edge });
        defer page.deinit();
        kit.section("見た目", 0, 0);
        var clear: f32 = @floatFromInt(@min(100, now.see_through));
        if (rows.slide("透け具合", 0, "{d:.0} %", &clear, 0, 100, 5)) now.see_through = @round(clear);
        var letters = std.math.clamp(@as(f32, @floatFromInt(now.font_size)), prefs.min_font, prefs.max_font);
        if (rows.slide("文字の大きさ", 1, "{d:.0}", &letters, prefs.min_font, prefs.max_font, 1)) now.font_size = @round(letters);
        choose("カーソルの形", 2, &.{ "線", "四角", "下線" }, &now.cursor);
        kit.section("操作", 1, between);
        choose("副のボタンを押すと", 3, &.{ "メニュー", "貼り付け" }, &now.menu_button);
        choose("処理の途中で閉じるとき", 4, &.{ "聞く", "そのまま閉じる" }, &now.ask_close);
        choose("長い処理が終わったとき", 5, &.{ "知らせる", "知らせない" }, &now.tell_done);
        if (prefs.unsaved) dvui.labelNoFmt(@src(), "保存できませんでした", .{}, .{ .padding = .{}, .font = hud.font(13), .style = .err });
    }
    if (!std.meta.eql(now, before)) _ = prefs.change(gpa, now, .on);
    prefs.keep(gpa, live_ns);
    return .ok;
}

pub fn deinit(win: *dvui.Window) void {
    prefs.keep(win.gpa, null);
}
