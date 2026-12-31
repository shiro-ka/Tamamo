const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const hud = @import("tamamo_look");
const prefs = @import("prefs.zig");
const kit = hud.kit;
const sdl = dvui.backend.c;

const width = 460;
const row_h = 44;
const height: f32 = kit.head_height + 24 + 2 * kit.section_h + 24 + 6 * row_h + 22;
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
    const w: c_int = @round(width * @max(1, hud.big()));
    const h: c_int = @round(height);
    const handle = win.backend.impl.window;
    _ = sdl.SDL_SetWindowTitle(handle, "ターミナルの設定");
    _ = sdl.SDL_SetWindowSize(handle, w, h);
    _ = sdl.SDL_SetWindowMinimumSize(handle, w, h);
    _ = sdl.SDL_SetWindowMaximumSize(handle, w, h);
    hud.frame.fixed = true;
    kit.dress(win);
}

fn line(idx: usize, name: []const u8) *dvui.BoxWidget {
    const box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .expand = .horizontal, .min_size_content = .{ .h = row_h } });
    dvui.labelNoFmt(@src(), name, .{}, .{ .padding = .{}, .expand = .horizontal, .gravity_y = 0.5, .font = hud.font(15), .color_text = .{ .color = hud.ink } });
    return box;
}

fn slide(idx: usize, name: []const u8, part: *f32, step: f32, text: []const u8) bool {
    const box = line(idx, name);
    defer box.deinit();
    const moved = kit.slider(@src(), part, step, &.{}, true, .{ .gravity_y = 0.5, .min_size_content = .{ .w = 190, .h = 24 } });
    dvui.labelNoFmt(@src(), text, .{ .align_x = 1 }, .{ .padding = .{}, .gravity_y = 0.5, .min_size_content = .{ .w = 58 }, .font = hud.font(15), .color_text = .{ .color = hud.ink } });
    return moved;
}

fn pair(idx: usize, name: []const u8, names: [2][]const u8, on: bool) ?bool {
    const box = line(idx, name);
    defer box.deinit();
    const picked = kit.choose(@src(), &names, if (on) 0 else 1, .{ .margin = .{} }) orelse return null;
    return picked == 0;
}

pub fn frame() !dvui.App.Result {
    const gpa = dvui.currentWindow().gpa;
    const all = kit.begin(@src());
    defer kit.end(all);
    kit.title(.gear, "ターミナルの設定");
    var close = tamamo_theme.app.wantsClose();
    for (dvui.events()) |*e| {
        if (!e.handled and e.evt == .key and e.evt.key.action == .down and e.evt.key.code == .escape) close = true;
    }
    if (close) return .close;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var now = prefs.wanted(a);
    const before = now;
    {
        var page = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .padding = .{ .x = 26, .y = 12, .w = 26, .h = 12 } });
        defer page.deinit();
        kit.section("見た目", 0, 0);
        {
            var part = @as(f32, @floatFromInt(@min(100, now.see_through))) / 100;
            const text = try std.fmt.allocPrint(a, "{d} %", .{now.see_through});
            if (slide(0, "透け具合", &part, 0.05, text)) now.see_through = @round(@round(part * 20) * 5);
        }
        {
            const span = prefs.max_font - prefs.min_font;
            var part = std.math.clamp((@as(f32, @floatFromInt(now.font_size)) - prefs.min_font) / span, 0, 1);
            const text = try std.fmt.allocPrint(a, "{d}", .{now.font_size});
            if (slide(1, "文字の大きさ", &part, 1 / span, text)) now.font_size = @round(prefs.min_font + std.math.clamp(part, 0, 1) * span);
        }
        {
            const box = line(5, "カーソルの形");
            defer box.deinit();
            if (kit.choose(@src(), &.{ "線", "四角", "下線" }, @backingInt(now.cursor), .{ .margin = .{} })) |i| now.cursor = @fromBackingInt(@intCast(i));
        }
        kit.section("操作", 1, 24);
        {
            const box = line(2, "副のボタンを押すと");
            defer box.deinit();
            if (kit.choose(@src(), &.{ "メニュー", "貼り付け" }, @backingInt(now.menu_button), .{ .margin = .{} })) |i| now.menu_button = @fromBackingInt(@intCast(i));
        }
        if (pair(3, "処理の途中で閉じるとき", .{ "聞く", "そのまま閉じる" }, now.ask_close)) |on| now.ask_close = on;
        if (pair(4, "長い処理が終わったとき", .{ "知らせる", "知らせない" }, now.tell_done)) |on| now.tell_done = on;
        if (prefs.unsaved) dvui.labelNoFmt(@src(), "保存できませんでした", .{}, .{ .padding = .{}, .font = hud.font(13), .style = .err });
    }
    if (!std.meta.eql(now, before)) _ = prefs.change(gpa, now, .on);
    prefs.keep(gpa, live_ns);
    return .ok;
}

pub fn deinit(win: *dvui.Window) void {
    prefs.keep(win.gpa, null);
}
