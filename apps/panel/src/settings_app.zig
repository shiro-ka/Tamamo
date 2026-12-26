const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const config = @import("config.zig");

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 560, .h = 720 },
        .title = "パネルの設定",
        .org = "shiro-ka",
        .app = "tamamo-panel-settings",
    } },
    .initFn = init,
    .frameFn = frame,
    .deinitFn = deinit,
};

pub fn main(main_init: std.process.Init) !u8 {
    return tamamo_theme.app.main(main_init, "tamamo-panel-settings");
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

var gpa: std.mem.Allocator = undefined;
var home: []const u8 = "/";
var s: config.Settings = .{};

var size: f32 = 0;
var icon_size: f32 = 0;
var tray_icon_size: f32 = 0;
var button_padding: f32 = 0;
var button_spacing: f32 = 0;
var button_radius: f32 = 0;
var button_radius_theme = true;
var float: f32 = 0;
var radius: f32 = 0;
var opacity: f32 = 1;
var hover_delay: f32 = 0;
var preview_size: f32 = 0;
var bg_theme = true;
var bg_hsv: dvui.Color.HSV = .{};
var accent_theme = true;
var accent_hsv: dvui.Color.HSV = .{};
var bg_text: [9]u8 = undefined;
var accent_text: [9]u8 = undefined;
var side: usize = 0;
var indicator: usize = 0;
var screens: usize = 0;
var clock_form: usize = 0;
var clock_way: usize = 0;
var clock_mark: usize = 0;
var clock_date: usize = 0;
var clock_size: f32 = 0;

const side_labels = [_][]const u8{ "左", "右", "上", "下" };
const indicator_labels = [_][]const u8{ "ボタンの背景", "点", "線", "なし" };
const screen_labels = [_][]const u8{ "すべての画面", "メインの画面だけ" };
const clock_form_labels = [_][]const u8{ "24時間", "12時間", "12時間 AM/PM" };
const clock_way_labels = [_][]const u8{ "1行", "縦" };
const clock_mark_labels = [_][]const u8{ "下に小さく", "上に小さく" };
const clock_date_labels = [_][]const u8{ "なし", "12/26", "12/26 土" };

fn fromSettings() void {
    size = @floatFromInt(s.size);
    icon_size = @floatFromInt(s.icon_size);
    tray_icon_size = @floatFromInt(s.tray_icon_size);
    button_padding = @floatFromInt(s.button_padding);
    button_spacing = @floatFromInt(s.button_spacing);
    button_radius_theme = s.button_radius == null;
    button_radius = @floatFromInt(s.button_radius orelse 6);
    float = @floatFromInt(s.float);
    radius = @floatFromInt(s.radius);
    opacity = s.opacity * 100;
    hover_delay = @floatFromInt(s.hover_delay_ms);
    preview_size = @floatFromInt(s.preview_size);
    side = @backingInt(s.side);
    indicator = @backingInt(s.indicator);
    screens = @backingInt(s.screens);
    clock_form = @backingInt(s.clock_form);
    clock_way = @backingInt(s.clock_way);
    clock_mark = @backingInt(s.clock_mark);
    clock_date = @backingInt(s.clock_date);
    clock_size = @floatFromInt(s.clock_size);
    const theme = dvui.themeGet();
    bg_theme = s.background == null;
    bg_hsv = .fromColor(colorOf(s.background) orelse theme.color(.window, .fill));
    accent_theme = s.accent == null;
    accent_hsv = .fromColor(colorOf(s.accent) orelse theme.color(.highlight, .fill));
}

fn colorOf(text: ?[]const u8) ?dvui.Color {
    const v = config.color(text) orelse return null;
    return .{ .r = v[0], .g = v[1], .b = v[2], .a = v[3] };
}

fn hex(buf: *[9]u8, hsv: dvui.Color.HSV) []const u8 {
    const c = hsv.toColor();
    return std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b }) catch "";
}

fn u16Of(v: f32) u16 {
    return @intFromFloat(@round(@max(0, v)));
}

fn toSettings() config.Settings {
    var out = s;
    out.size = u16Of(size);
    out.icon_size = u16Of(icon_size);
    out.tray_icon_size = u16Of(tray_icon_size);
    out.button_padding = u16Of(button_padding);
    out.button_spacing = u16Of(button_spacing);
    out.button_radius = if (button_radius_theme) null else u16Of(button_radius);
    out.float = u16Of(float);
    out.radius = u16Of(radius);
    out.opacity = @round(opacity) / 100;
    out.hover_delay_ms = @intFromFloat(@round(@max(0, hover_delay)));
    out.preview_size = u16Of(preview_size);
    out.side = @fromBackingInt(@intCast(side));
    out.indicator = @fromBackingInt(@intCast(indicator));
    out.screens = @fromBackingInt(@intCast(screens));
    out.clock_form = @fromBackingInt(@intCast(clock_form));
    out.clock_way = @fromBackingInt(@intCast(clock_way));
    out.clock_mark = @fromBackingInt(@intCast(clock_mark));
    out.clock_date = @fromBackingInt(@intCast(clock_date));
    out.clock_size = u16Of(clock_size);
    out.background = if (bg_theme) null else hex(&bg_text, bg_hsv);
    out.accent = if (accent_theme) null else hex(&accent_text, accent_hsv);
    return out;
}

fn save() void {
    var current = config.load(gpa, dvui.io);
    defer current.deinit();
    var next = toSettings();
    next.pins = current.settings.pins;
    config.save(gpa, dvui.io, next) catch {};
}

fn init(win: *dvui.Window) !void {
    gpa = win.gpa;
    try tamamo_theme.open(win);
    tamamo_theme.app.start(dvui.io);
    home = try gpa.dupe(u8, std.mem.span(std.c.getenv("HOME") orelse "/"));
    var loaded = config.load(gpa, dvui.io);
    defer loaded.deinit();
    s = loaded.settings;
    s.pins = null;
    s.background = null;
    s.accent = null;
    if (loaded.settings.background) |b| s.background = try gpa.dupe(u8, b);
    if (loaded.settings.accent) |a| s.accent = try gpa.dupe(u8, a);
    fromSettings();
}

fn deinit(win: *dvui.Window) void {
    _ = win;
}

fn heading(text: []const u8, idx: usize) void {
    dvui.labelNoFmt(@src(), text, .{}, .{ .id_extra = idx, .font = dvui.themeGet().font_heading, .margin = .{ .y = if (idx == 0) 0 else 18, .h = 6 } });
}

fn row(label: []const u8, idx: usize) *dvui.BoxWidget {
    const box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .expand = .horizontal, .margin = .{ .y = 3, .h = 3 } });
    dvui.labelNoFmt(@src(), label, .{}, .{ .gravity_y = 0.5, .min_size_content = .{ .w = 230 }, .max_size_content = .{ .w = 230, .h = 100 } });
    return box;
}

fn slider(label: []const u8, idx: usize, comptime fmt: []const u8, value: *f32, min: f32, max: f32, step: f32) bool {
    var r = row(label, idx);
    defer r.deinit();
    return dvui.sliderEntry(@src(), fmt, .{ .value = value, .min = min, .max = max, .interval = step }, .{ .expand = .horizontal, .gravity_y = 0.5 });
}

fn choose(label: []const u8, idx: usize, entries: []const []const u8, choice: *usize) bool {
    var r = row(label, idx);
    defer r.deinit();
    return dvui.dropdown(@src(), entries, .{ .choice = choice }, .{}, .{ .expand = .horizontal, .gravity_y = 0.5 });
}

fn check(label: []const u8, idx: usize, value: *bool) bool {
    return dvui.checkbox(@src(), value, label, .{ .id_extra = idx, .margin = .{ .y = 3, .h = 3 } });
}

fn colorRow(label: []const u8, idx: usize, custom: *bool, hsv: *dvui.Color.HSV) bool {
    var changed = check(label, idx, custom);
    if (custom.*) {
        if (dvui.colorPicker(@src(), .{ .hsv = hsv, .dir = .horizontal }, .{ .id_extra = idx, .margin = .{ .x = 28, .h = 6 } })) changed = true;
    }
    return changed;
}

fn frame() !dvui.App.Result {
    _ = tamamo_theme.follow();
    const closing = tamamo_theme.app.wantsClose();
    var changed = false;
    {
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = true, .style = .window });
        defer scroll.deinit();
        var body = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .padding = .all(tamamo_theme.current.space.page - 2) });
        defer body.deinit();

        heading("位置と大きさ", 0);
        if (choose("出す位置", 1, &side_labels, &side)) changed = true;
        if (slider("太さ", 2, "{d:.0} px", &size, 24, 128, 1)) changed = true;
        if (slider("画面の縁からの距離", 3, "{d:.0} px", &float, 0, 32, 1)) changed = true;
        if (slider("パネルの角の丸み", 4, "{d:.0} px", &radius, 0, 32, 1)) changed = true;
        if (choose("出す画面", 5, &screen_labels, &screens)) changed = true;

        heading("ボタン", 10);
        if (slider("アイコンの大きさ", 11, "{d:.0} px", &icon_size, 12, 96, 1)) changed = true;
        if (slider("トレイのアイコン", 17, "{d:.0} px", &tray_icon_size, 12, 48, 1)) changed = true;
        if (slider("ボタンの内側の余白", 12, "{d:.0} px", &button_padding, 0, 24, 1)) changed = true;
        if (slider("ボタンの間隔", 13, "{d:.0} px", &button_spacing, 0, 32, 1)) changed = true;
        {
            var flag = !button_radius_theme;
            if (check("ボタンの角の丸みを指定する", 14, &flag)) {
                button_radius_theme = !flag;
                changed = true;
            }
            if (!button_radius_theme and slider("ボタンの角の丸み", 15, "{d:.0} px", &button_radius, 0, 48, 1)) changed = true;
        }
        if (choose("動いているアプリの印", 16, &indicator_labels, &indicator)) changed = true;

        heading("色", 20);
        {
            var custom = !bg_theme;
            if (colorRow("背景の色を指定する", 21, &custom, &bg_hsv)) changed = true;
            bg_theme = !custom;
        }
        if (slider("背景の不透明度", 22, "{d:.0} %", &opacity, 10, 100, 5)) changed = true;
        {
            var custom = !accent_theme;
            if (colorRow("強調の色を指定する", 23, &custom, &accent_hsv)) changed = true;
            accent_theme = !custom;
        }

        heading("表示するもの", 30);
        if (check("アプリの起動ボタン", 31, &s.launcher)) changed = true;
        if (check("トレイ", 32, &s.tray)) changed = true;
        if (check("並べ方を選ぶボタン", 37, &s.arrange)) changed = true;
        if (slider("題名が出るまで", 34, "{d:.0} ミリ秒", &hover_delay, 0, 2000, 50)) changed = true;
        if (check("ホバーでウィンドウの中身を出す", 35, &s.preview)) changed = true;
        if (s.preview and slider("中身の大きさ", 36, "{d:.0} px", &preview_size, 120, 480, 10)) changed = true;

        heading("時計", 40);
        if (check("時計を出す", 33, &s.clock)) changed = true;
        if (s.clock) {
            const upright = side < 2;
            if (choose("形式", 41, &clock_form_labels, &clock_form)) changed = true;
            if (check("頭の0を付ける", 42, &s.clock_zero)) changed = true;
            if (upright and choose("並べ方", 43, &clock_way_labels, &clock_way)) changed = true;
            if (upright and clock_form == 2 and choose("AM/PM の出し方", 44, &clock_mark_labels, &clock_mark)) changed = true;
            if (choose("日付", 45, &clock_date_labels, &clock_date)) changed = true;
            if (slider("時計の文字の大きさ", 46, "{d:.0}", &clock_size, 8, 24, 1)) changed = true;
        }

        if (tamamo_theme.ui.pressTwice(@src(), "", "すべて最初の値に戻す", "もう一度押すと戻す", .{ .margin = .{ .y = 24 } })) {
            s = .{};
            fromSettings();
            changed = true;
        }
    }
    if (changed) save();
    return if (closing) .close else .ok;
}
