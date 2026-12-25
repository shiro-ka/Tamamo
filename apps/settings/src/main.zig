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

const sdl = dvui.backend.c;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 860, .h = 680 },
        .title = "設定",
        .org = "shiro-ka",
        .app = "tamamo-settings",
    } },
    .initFn = init,
    .frameFn = frame,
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
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_APP_ID, "tamamo-settings");
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_DRIVER, "wayland,x11");
    const desktop = if (std.c.getenv("XDG_CURRENT_DESKTOP")) |d| std.mem.span(d) else "";
    if (std.mem.indexOf(u8, desktop, "GNOME") == null) _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_WAYLAND_ALLOW_LIBDECOR, "0");
    return dvui.App.main(main_init);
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
    run.start(&.{ &screens.feed, &sound.feed, &network.feed, &bluetooth.feed, null, null, null, null, null });
    run.show(@backingInt(page));
}

fn openPanelSettings() void {
    run.launch(&.{ "setsid", "-f", "tamamo-panel-settings" });
}

fn side() void {
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .vertical, .background = true, .style = .content, .min_size_content = .{ .w = 170 }, .padding = .all(tamamo_theme.current.space.card + 2) });
    defer box.deinit();
    for (std.enums.values(Page), 0..) |p, i| {
        const on = p == page;
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .expand = .horizontal, .style = if (on) .highlight else .content, .background = on, .margin = .{ .h = 2 }, .padding = .{ .x = 12, .y = 9, .w = 12, .h = 9 }, .corners = .all(tamamo_theme.current.radius.control) });
        bw.processEvents();
        bw.drawBackground();
        dvui.labelNoFmt(@src(), p.label(), .{}, bw.style().strip().override(.{ .gravity_y = 0.5, .padding = .{} }));
        const click = bw.clicked();
        bw.deinit();
        if (!click) continue;
        if (p == .panel) {
            openPanelSettings();
            continue;
        }
        ring.leave();
        page = p;
        run.say("");
        run.show(i);
    }
}

fn frame() !dvui.App.Result {
    _ = tamamo_theme.follow();
    const closing = tamamo_theme.app.wantsClose();
    screens.tick();
    run.focus(sdl.SDL_GetWindowFlags(dvui.currentWindow().backend.impl.window) & sdl.SDL_WINDOW_INPUT_FOCUS != 0);
    var all = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both, .background = true, .style = .window });
    defer all.deinit();
    side();
    var scroll = dvui.scrollArea(@src(), .{}, .{ .id_extra = @backingInt(page), .expand = .both, .background = false });
    defer scroll.deinit();
    var body = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .padding = .all(tamamo_theme.current.space.page) });
    defer body.deinit();
    var buf: [400]u8 = undefined;
    const message = run.message(&buf);
    if (message.len > 0) {
        var c = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = true, .style = .err, .corners = .all(tamamo_theme.current.radius.card), .padding = .all(tamamo_theme.current.space.card + 2), .margin = .{ .h = 12 } });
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
        .panel => {},
    }
    return if (closing) .close else .ok;
}

test {
    _ = screens;
    _ = run;
    _ = @import("kde_screens.zig");
    _ = network;
}
