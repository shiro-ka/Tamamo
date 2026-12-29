const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const config = @import("tamamo_panel");
const shared = @import("tamamo_config");
const run = @import("run.zig");
const look = @import("tamamo_look");
const ui = @import("ui.zig");
const board = @import("board.zig");

var gpa: std.mem.Allocator = undefined;
var ready = false;
var s: config.Settings = .{};
var base: config.Loaded = undefined;

var size: f32 = 0;
var icon_size: f32 = 0;
var tray_icon_size: f32 = 0;
var button_padding: f32 = 0;
var button_spacing: f32 = 0;
var button_radius: f32 = 0;
var button_radius_theme = true;
var float: f32 = 0;
var radius: f32 = 0;
var plate_gap: f32 = 0;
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
var apps_from: usize = 0;
var clock_form: usize = 0;
var clock_way: usize = 0;
var clock_mark: usize = 0;
var clock_date: usize = 0;
var clock_size: f32 = 0;

const side_labels = [_][]const u8{ "左", "右", "上", "下" };
const indicator_labels = [_][]const u8{ "ひし形", "ボタンの背景", "点", "線", "なし" };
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
    plate_gap = @floatFromInt(s.plate_gap);
    opacity = s.opacity * 100;
    hover_delay = @floatFromInt(s.hover_delay_ms);
    preview_size = @floatFromInt(s.preview_size);
    side = @backingInt(s.side);
    indicator = @backingInt(s.indicator);
    screens = @backingInt(s.screens);
    apps_from = @backingInt(s.apps_from);
    clock_form = @backingInt(s.clock_form);
    clock_way = @backingInt(s.clock_way);
    clock_mark = @backingInt(s.clock_mark);
    clock_date = @backingInt(s.clock_date);
    clock_size = @floatFromInt(s.clock_size);
    bg_theme = s.background == null;
    bg_hsv = .fromColor(colorOf(s.background) orelse look.bg);
    accent_theme = s.accent == null;
    accent_hsv = .fromColor(colorOf(s.accent) orelse look.plate);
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
    return @round(@max(0, v));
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
    out.plate_gap = u16Of(plate_gap);
    out.opacity = @round(opacity) / 100;
    out.hover_delay_ms = @round(@max(0, hover_delay));
    out.preview_size = u16Of(preview_size);
    out.side = @fromBackingInt(@intCast(side));
    out.indicator = @fromBackingInt(@intCast(indicator));
    out.screens = @fromBackingInt(@intCast(screens));
    out.apps_from = @fromBackingInt(@intCast(apps_from));
    out.clock_form = @fromBackingInt(@intCast(clock_form));
    out.clock_way = @fromBackingInt(@intCast(clock_way));
    out.clock_mark = @fromBackingInt(@intCast(clock_mark));
    out.clock_date = @fromBackingInt(@intCast(clock_date));
    out.clock_size = u16Of(clock_size);
    out.background = if (bg_theme) null else hex(&bg_text, bg_hsv);
    out.accent = if (accent_theme) null else hex(&accent_text, accent_hsv);
    board.store(&out);
    return out;
}

fn save() void {
    var current = config.load(gpa, dvui.io);
    defer current.deinit();
    const theirs = current.settings;
    var mine = toSettings();
    mine.pins = base.settings.pins;
    const next = shared.merge(config.Settings, base.settings, mine, theirs);
    var only_pins = theirs;
    only_pins.pins = base.settings.pins;
    const moved = !shared.same(config.Settings, base.settings, only_pins);
    board.follow(gpa, theirs);
    config.save(gpa, dvui.io, next) catch return run.say("設定を保存できませんでした");
    if (moved) take(next) catch {};
    base.deinit();
    base = config.load(gpa, dvui.io);
}

fn take(from: config.Settings) !void {
    s = from;
    board.open(gpa, from);
    s.pins = null;
    s.panels = null;
    s.background = null;
    s.accent = null;
    if (from.background) |b| s.background = try gpa.dupe(u8, b);
    if (from.accent) |a| s.accent = try gpa.dupe(u8, a);
    fromSettings();
}

fn load(allocator: std.mem.Allocator) !void {
    if (ready) return;
    gpa = allocator;
    base = config.load(gpa, dvui.io);
    try take(base.settings);
    ready = true;
}

fn colorRow(label: []const u8, idx: usize, custom: *bool, hsv: *dvui.Color.HSV) bool {
    var changed = ui.check(label, idx, custom);
    if (custom.*) {
        if (dvui.colorPicker(@src(), .{ .hsv = hsv, .dir = .horizontal }, .{ .id_extra = idx, .margin = .{ .x = 28, .h = 6 } })) changed = true;
    }
    return changed;
}

pub fn frame(allocator: std.mem.Allocator) void {
    load(allocator) catch return;
    var changed = false;
    {
        if (board.frame(toSettings())) changed = true;

        ui.heading("位置と大きさ", 1);
        if (ui.choose("出す位置", 1, &side_labels, &side)) changed = true;
        if (ui.slide("太さ", 2, "{d:.0} px", &size, 24, 128, 1)) changed = true;
        if (ui.slide("画面の縁からの距離", 3, "{d:.0} px", &float, 0, 32, 1)) changed = true;
        if (ui.slide("パネルの角の丸み", 4, "{d:.0} px", &radius, 0, 32, 1)) changed = true;
        if (ui.slide("パネルの間", 6, "{d:.0} px", &plate_gap, 0, 32, 1)) changed = true;
        if (ui.choose("アプリの位置", 7, if (side < 2) &.{ "上から", "中央" } else &.{ "左から", "中央" }, &apps_from)) changed = true;
        if (ui.choose("出す画面", 5, &screen_labels, &screens)) changed = true;

        ui.heading("ボタン", 10);
        if (ui.slide("アイコンの大きさ", 11, "{d:.0} px", &icon_size, 12, 96, 1)) changed = true;
        if (ui.slide("トレイのアイコン", 17, "{d:.0} px", &tray_icon_size, 12, 48, 1)) changed = true;
        if (ui.slide("ボタンの内側の余白", 12, "{d:.0} px", &button_padding, 0, 24, 1)) changed = true;
        if (ui.slide("ボタンの間隔", 13, "{d:.0} px", &button_spacing, 0, 32, 1)) changed = true;
        {
            var flag = !button_radius_theme;
            if (ui.check("ボタンの角の丸みを指定する", 14, &flag)) {
                button_radius_theme = !flag;
                changed = true;
            }
            if (!button_radius_theme and ui.slide("ボタンの角の丸み", 15, "{d:.0} px", &button_radius, 0, 48, 1)) changed = true;
        }
        if (ui.choose("動いているアプリの印", 16, &indicator_labels, &indicator)) changed = true;

        ui.heading("色", 20);
        {
            var custom = !bg_theme;
            if (colorRow("背景の色を指定する", 21, &custom, &bg_hsv)) changed = true;
            bg_theme = !custom;
        }
        if (ui.slide("背景の不透明度", 22, "{d:.0} %", &opacity, 0, 100, 5)) changed = true;
        {
            var custom = !accent_theme;
            if (colorRow("強調の色を指定する", 23, &custom, &accent_hsv)) changed = true;
            accent_theme = !custom;
        }

        ui.heading("ホバー", 30);
        if (ui.slide("題名が出るまで", 34, "{d:.0} ミリ秒", &hover_delay, 0, 2000, 50)) changed = true;
        if (ui.check("ホバーでウィンドウの中身を出す", 35, &s.preview)) changed = true;
        if (s.preview and ui.slide("中身の大きさ", 36, "{d:.0} px", &preview_size, 120, 480, 10)) changed = true;

        ui.heading("時計", 40);
        const upright = side < 2;
        if (ui.choose("形式", 41, &clock_form_labels, &clock_form)) changed = true;
        if (ui.check("頭の0を付ける", 42, &s.clock_zero)) changed = true;
        if (upright and ui.choose("並べ方", 43, &clock_way_labels, &clock_way)) changed = true;
        if (upright and clock_form == 2 and ui.choose("AM/PM の出し方", 44, &clock_mark_labels, &clock_mark)) changed = true;
        if (ui.choose("日付", 45, &clock_date_labels, &clock_date)) changed = true;
        if (ui.slide("時計の文字の大きさ", 46, "{d:.0}", &clock_size, 8, 24, 1)) changed = true;

        if (tamamo_theme.ui.pressTwice(@src(), "", "すべて最初の値に戻す", "もう一度押すと戻す", .{ .margin = .{ .y = 24 } })) {
            s = .{};
            fromSettings();
            board.reset(s);
            changed = true;
        }
    }
    if (changed) save();
}
