const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const run = @import("run.zig");
const screens = @import("screens.zig");
const sound = @import("sound.zig");
const network = @import("network.zig");
const bluetooth = @import("bluetooth.zig");
const ring = @import("ring.zig");
const desk = @import("desk.zig");
const panel = @import("panel.zig");
const menu = @import("menu.zig");
const look = @import("tamamo_look");
const ui = @import("ui.zig");
const orbit = @import("orbit.zig");

const sdl = dvui.backend.c;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 860, .h = 680 },
        .transparent = true,
        .hidden = true,
        .title = "設定",
        .org = "shiro-ka",
        .app = "tamamo-settings",
    } },
    .initFn = init,
    .frameFn = frame,
    .deinitFn = leave,
};

const Page = enum {
    screens,
    sound,
    network,
    bluetooth,
    ring,
    desk,
    power,
    notes,
    panel,
    menu,

    fn label(self: Page) []const u8 {
        return switch (self) {
            .screens => "画面",
            .sound => "音",
            .network => "ネットワーク",
            .bluetooth => "Bluetooth",
            .ring => "リング",
            .desk => "デスクトップ",
            .power => "ロックとスリープ",
            .notes => "通知",
            .panel => "パネル",
            .menu => "起動メニュー",
        };
    }
};

var page: Page = .screens;
var gpa: std.mem.Allocator = undefined;

pub fn main(main_init: std.process.Init) !u8 {
    var args = try main_init.minimal.args.iterateAllocator(main_init.gpa);
    defer args.deinit();
    _ = args.next();
    if (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--restore-screens")) {
            run.gpa = main_init.gpa;
            run.io = main_init.io;
            try screens.restore(main_init.gpa, main_init.io);
            return 0;
        }
        if (std.mem.eql(u8, arg, "--hold-screens")) {
            run.gpa = main_init.gpa;
            run.io = main_init.io;
            const a = main_init.arena.allocator();
            var rest: std.ArrayList([]const u8) = .empty;
            while (args.next()) |x| try rest.append(a, try a.dupe(u8, x));
            try screens.hold(main_init.gpa, rest.items);
            return 0;
        }
        if (std.mem.eql(u8, arg, "--idle")) {
            desk.printIdle(main_init.arena.allocator(), main_init.io);
            return 0;
        }
        if (std.meta.stringToEnum(Page, arg)) |p| page = p;
    }
    return tamamo_theme.app.main(main_init, "tamamo-settings");
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

fn init(win: *dvui.Window) !void {
    gpa = win.gpa;
    try tamamo_theme.open(win);
    tamamo_theme.app.start(dvui.io);
    run.gpa = std.heap.c_allocator;
    run.io = dvui.io;
    run.window = win;
    look.wear(win);
    _ = sdl.SDL_SetWindowBordered(win.backend.impl.window, false);
    _ = sdl.SDL_SetWindowHitTest(win.backend.impl.window, &hitTest, null);
    _ = sdl.SDL_ShowWindow(win.backend.impl.window);
    orbit.open(win.backend.impl.window);
    run.start(&.{ &screens.feed, &sound.feed, &network.feed, &bluetooth.feed, null, null, null, null, null, null });
    run.show(@backingInt(page));
}

fn leave(_: *dvui.Window) void {
    ring.leave();
    std.c._exit(0);
}

const head_height = 69;
const controls_width = 3 * 28 + 2 * 4 + 12 + 6;

var grip: struct { w: f32 = 0, h: f32 = 0, buttons: f32 = 0 } = .{};

fn hitTest(_: ?*sdl.SDL_Window, at: [*c]const sdl.SDL_Point, _: ?*anyopaque) callconv(.c) sdl.SDL_HitTestResult {
    const x: f32 = @floatFromInt(at.*.x);
    const y: f32 = @floatFromInt(at.*.y);
    return if (y < grip.h and x < grip.w - grip.buttons) sdl.SDL_HITTEST_DRAGGABLE else sdl.SDL_HITTEST_NORMAL;
}

fn covered() bool {
    for (dvui.currentWindow().subwindows.stack.items[1..]) |w| if (w.used) return true;
    return false;
}

fn measure() void {
    var w: c_int = 0;
    var h: c_int = 0;
    _ = sdl.SDL_GetWindowSize(dvui.currentWindow().backend.impl.window, &w, &h);
    const k = @as(f32, @floatFromInt(w)) / @max(1, dvui.windowRect().w);
    grip = .{ .w = @floatFromInt(w), .h = if (covered()) 0 else head_height * k, .buttons = controls_width * k };
}

fn flags() sdl.SDL_WindowFlags {
    return sdl.SDL_GetWindowFlags(dvui.currentWindow().backend.impl.window);
}

fn control(which: look.Control, name: []const u8, idx: usize) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = idx, .background = false, .margin = .{ .w = 4 }, .padding = .{}, .min_size_content = .{ .w = 28, .h = 28 }, .gravity_y = 0.5, .label = .{ .text = name } });
    defer bw.deinit();
    bw.processEvents();
    const lit = look.glide(bw.data().id, "lit", if (bw.hovered() or bw.focused()) 1 else 0, 0.18);
    look.control(.middle(bw.data().contentRectScale()), which, look.easeOut(lit));
    return bw.clicked();
}

var closing = false;

fn head(name: []const u8, shown: f32) void {
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .min_size_content = .{ .h = head_height - 28 }, .padding = .{ .x = 24 + shift, .y = 15, .w = 8, .h = 13 } });
    defer box.deinit();
    const place = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 28, .h = 28 }, .gravity_y = 0.5, .margin = .{ .w = 13 } });
    look.icon(.middle(place.contentRectScale()), iconOf(page), 28, look.accent);
    {
        var names = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .gravity_y = 0.5 });
        defer names.deinit();
        dvui.labelNoFmt(@src(), "設定", .{}, .{ .padding = .{}, .font = look.font(13), .color_text = .{ .color = look.accent } });
        dvui.labelNoFmt(@src(), name, .{}, .{ .padding = .{ .y = 1 }, .font = look.font(18), .color_text = .{ .color = look.ink.opacity(shown) } });
    }
    const win = dvui.currentWindow().backend.impl.window;
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .mouse or e.evt.mouse.action != .press or e.evt.mouse.button != .right) continue;
        if (!dvui.eventMatchSimple(e, box.data())) continue;
        e.handle(@src(), box.data());
        var x: f32 = 0;
        var y: f32 = 0;
        _ = sdl.SDL_GetMouseState(&x, &y);
        _ = sdl.SDL_ShowWindowSystemMenu(win, @intFromFloat(x), @intFromFloat(y));
    }
    if (control(.minimize, "最小化", 0)) _ = sdl.SDL_MinimizeWindow(win);
    if (control(.maximize, "最大化", 1)) _ = if (flags() & sdl.SDL_WINDOW_MAXIMIZED != 0) sdl.SDL_RestoreWindow(win) else sdl.SDL_MaximizeWindow(win);
    if (control(.close, "閉じる", 2)) closing = true;
}

fn iconOf(p: Page) look.Icon {
    return switch (p) {
        inline else => |x| @field(look.Icon, @tagName(x)),
    };
}

var left: ?Page = null;
var since: i128 = 0;

fn part(now: i128, delay_ms: i64, ms: i64) f32 {
    if (look.still) return 1;
    const past: f32 = @floatFromInt(@divTrunc(now - since, std.time.ns_per_us));
    return std.math.clamp((past / 1000 - @as(f32, @floatFromInt(delay_ms))) / @as(f32, @floatFromInt(ms)), 0, 1);
}

fn go(to: Page, now: i128) void {
    if (to == page) return;
    if (page == .ring) ring.leave();
    network.stopAsking();
    left = page;
    since = now;
    page = to;
    unsettled = 3;
    run.say("");
    run.show(@backingInt(to));
}

const step = 53;

fn side(now: i128, time: i128) void {
    var area = dvui.scrollArea(@src(), .{ .vertical_bar = .hide, .horizontal_bar = .hide }, .{ .expand = .vertical, .background = false, .min_size_content = .{ .w = 102 }, .max_size_content = .width(102) });
    defer area.deinit();
    var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .padding = .{ .x = 10, .y = 4, .h = 12 }, .min_size_content = .{ .w = 92 } });
    defer column.deinit();
    var pens: [std.enums.values(Page).len]look.Pen = undefined;
    var lit: [pens.len]f32 = undefined;
    var next: ?Page = null;
    for (std.enums.values(Page), 0..) |p, i| {
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .background = false, .margin = .{ .h = step - 44 }, .padding = .{}, .min_size_content = .{ .w = 44, .h = 44 }, .gravity_x = 0.5, .label = .{ .text = p.label() }, .role = .tab });
        bw.processEvents();
        pens[i] = .middle(bw.data().contentRectScale());
        lit[i] = look.glide(bw.data().id, "lit", if (bw.hovered() or bw.focused()) 1 else 0, 0.18);
        if (bw.clicked()) next = p;
        bw.deinit();
    }
    const here = @backingInt(page);
    const before: ?usize = if (left) |l| @backingInt(l) else null;
    const come = look.easeOut(part(now, 0, 240));
    const gone = part(now, 0, 180);
    if (since != 0 and part(now, 0, 380) < 1) dvui.refresh(null, @src(), null);

    var on: [pens.len]f32 = @splat(0);
    if (before) |b| on[b] = 1 - gone * gone;
    on[here] = come;
    for (0..pens.len - 1) |i| {
        const clear = 1 - @max(on[i], on[i + 1]);
        const p = pens[i];
        const x = @floor(p.x) + 0.5;
        const seam: look.Pen = .{ .x = x, .y = p.y, .s = p.s };
        if (clear > 0) seam.stroke(&.{ .{ 0, 20 }, .{ 0, step - 20 } }, @max(1, @round(p.s)) / p.s, look.line.opacity(clear), false);
    }
    const clip = area.data().contentRectScale().r;
    const at = pens[here];
    const settled = since == 0 or part(now, 0, 380) >= 1;
    const view = area.si.viewport;
    const above = view.y <= 0 or at.y - 30 * at.s >= clip.y;
    const under = view.y + view.h >= area.si.virtual_size.h or at.y + 30 * at.s <= clip.y + clip.h;
    const inside = above and under;
    const own_ring = !orbit.ring(at, settled and inside);
    if (settled and !inside and turning() and orbit.apart()) {
        const id = column.data().id;
        if (dvui.timerDoneOrNone(id)) dvui.timer(id, orbit.wait_ms * 1000);
    }
    for (pens, lit, on, 0..) |p, l, o, i| {
        look.resting(p, 1 - o, l);
        if (own_ring or i != here) look.orbits(p, o, time);
        look.picked(p, o);
        const color = look.icon_dim.lerp(.{ .r = 255, .g = 255, .b = 255, .a = 255 }, @max(l, o));
        look.icon(p, iconOf(@fromBackingInt(@intCast(i))), 20, color);
    }
    if (before) |b| if (b != here) {
        const out = part(now, 0, 160);
        look.cursor(pens[b], 1 - out, -6 * out * out);
    };
    const in = look.easeOut(part(now, 50, 300));
    look.cursor(pens[here], if (since == 0) 1 else in, if (since == 0) 0 else -10 * (1 - in));
    if (next) |n| go(n, now);
}

fn turning() bool {
    return desk.moves() and flags() & (sdl.SDL_WINDOW_MINIMIZED | sdl.SDL_WINDOW_OCCLUDED | sdl.SDL_WINDOW_HIDDEN) == 0;
}

var shift: f32 = 0;
var unsettled: u8 = 0;

fn frame() !dvui.App.Result {
    if (tamamo_theme.follow()) look.wear(dvui.currentWindow());
    if (tamamo_theme.app.wantsClose()) closing = true;
    screens.tick();
    run.focus(tamamo_theme.app.focused());
    defer measure();
    const now = dvui.frameTimeNS();
    look.still = !desk.moves();
    const moving = turning();
    const time = if (moving) orbit.now() else 0;
    orbit.begin(moving);
    if (moving and !orbit.apart()) {
        const id = dvui.currentWindow().data().id;
        if (dvui.timerDoneOrNone(id)) dvui.timer(id, orbit.wait_ms * 1000);
    }
    ui.page_name = page.label();

    var all = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .color_fill = .{ .color = look.bg.opacity(0.93) } });
    defer all.deinit();
    const whole = all.data().rectScale();
    const far: look.Pen = .{ .x = whole.r.x + whole.r.w - 25 * whole.s, .y = whole.r.y + 5 * whole.s, .s = whole.s };
    look.ornament(far);
    if (!orbit.drift(far, whole.r)) look.drift(far, time);
    defer orbit.end();
    const come = if (since == 0) 1 else look.easeOut(part(now, 0, 220));
    shift = @max(0, @round((dvui.windowRect().w - 102 - 28 - 34 - 780) / 2));
    head(page.label(), come);
    var below = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .padding = .{ .x = shift } });
    defer below.deinit();
    side(now, time);
    var scroll = dvui.scrollArea(@src(), .{}, .{ .id_extra = @backingInt(page), .expand = .both, .background = false });
    defer scroll.deinit();
    const room = @max(0, dvui.parentGet().data().contentRect().w - 28 - 34 - 780);
    var body = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .padding = .{ .x = 28 + 10 * (1 - come), .y = 6, .w = 34 + room, .h = 28 } });
    defer body.deinit();
    const old = dvui.alpha(if (unsettled > 0) 0 else come);
    if (unsettled > 0) {
        unsettled -= 1;
        dvui.refresh(null, @src(), null);
    }
    defer dvui.alphaSet(old);
    var buf: [400]u8 = undefined;
    const message = run.message(&buf);
    if (message.len > 0) {
        var c = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = true, .style = .err, .corners = .all(3), .padding = .all(10), .margin = .{ .h = 12 } });
        defer c.deinit();
        if (tamamo_theme.ui.cross(@src(), "閉じる", .{ .style = .err })) run.say("");
        var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .background = false, .padding = .{}, .style = .err });
        tl.addText(message, .{});
        tl.deinit();
    }
    switch (page) {
        .screens => screens.frame(gpa),
        .sound => sound.frame(gpa),
        .network => network.frame(gpa),
        .bluetooth => bluetooth.frame(gpa),
        .ring => ring.frame(gpa),
        .desk => desk.frame(gpa),
        .power => desk.powerFrame(gpa),
        .notes => desk.notesFrame(gpa),
        .panel => panel.frame(gpa),
        .menu => menu.frame(gpa),
    }
    return if (closing) .close else .ok;
}

test {
    _ = screens;
    _ = run;
    _ = @import("kde_screens.zig");
    _ = network;
    _ = look;
    _ = panel;
    _ = @import("arrange.zig");
}
