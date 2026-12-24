const std = @import("std");
const dvui = @import("dvui");
const widgets = @import("tamamo_widgets");
const run = @import("run.zig");
const ui = @import("ui.zig");
const ring = @import("ring.zig");

var set: ?widgets.Settings = null;

fn home() []const u8 {
    return std.mem.span(std.c.getenv("HOME") orelse "/");
}

fn store(gpa: std.mem.Allocator) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var now = widgets.load(arena.allocator(), dvui.io, home());
    now.timer.on = set.?.timer.on;
    now.timer.sound = set.?.timer.sound;
    now.clipboard = set.?.clipboard;
    now.windows = set.?.windows;
    widgets.save(arena.allocator(), dvui.io, home(), now) catch run.say("設定を保存できませんでした");
}

fn size(label: []const u8, idx: usize, value: *u16, min: u16, max: u16) bool {
    var r = ui.row(label, idx);
    defer r.deinit();
    var f: f32 = @floatFromInt(value.*);
    if (!dvui.sliderEntry(@src(), "{d:0.0}", .{ .value = &f, .min = @floatFromInt(min), .max = @floatFromInt(max), .interval = 1 }, .{ .expand = .horizontal, .gravity_y = 0.5 })) return false;
    value.* = @intFromFloat(@round(std.math.clamp(f, @as(f32, @floatFromInt(min)), @as(f32, @floatFromInt(max)))));
    return true;
}

pub fn frame(gpa: std.mem.Allocator) void {
    if (set == null) {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        set = widgets.load(arena.allocator(), dvui.io, home());
    }
    ui.heading("ウィンドウ", 2);
    const w = &set.?.windows;
    var moved = size("枠の太さ", 10, &w.border, 0, 8);
    const most = widgets.Windows.most(w.border);
    w.radius = @min(w.radius, most);
    if (most > 0 and size("角の丸み", 11, &w.radius, 0, most)) moved = true;
    if (size("ウィンドウの間", 12, &w.gap, 0, 32)) moved = true;
    ui.note("丸みの上限は、枠の太さで変わります。中のアプリの角を、枠で隠すためです。0 にすると直角になります。", 2);
    if (moved) {
        store(gpa);
        ring.tell("look 0\n");
    }

    const t = &set.?.timer;
    ui.heading("水槽の前に出すもの", 1);
    if (ui.check("タイマー", 0, &t.on)) store(gpa);
    if (t.on) {
        ui.note("何もない所を押したまま動かすと、場所を変えられます。時間は、ホイールで1分ずつ変わります。", 0);
        if (ui.check("時間が来たら音を鳴らす", 1, &t.sound)) store(gpa);
    }

    const k = &set.?.clipboard;
    ui.heading("クリップボードの履歴", 3);
    if (ui.check("コピーしたものを覚えて、Super+V で選ぶ", 2, &k.on)) store(gpa);
    if (!k.on) return;
    ui.note("電源を切るかログアウトすると消えます。パスワード管理のアプリが秘密の印を付けたものは、覚えません。", 1);
    if (ui.check("選んだら、そのまま貼り付ける", 3, &k.paste)) store(gpa);
    var r = ui.row("覚える数", 4);
    defer r.deinit();
    var f: f32 = @floatFromInt(k.keep);
    if (dvui.sliderEntry(@src(), "{d:0.0}", .{ .value = &f, .min = 10, .max = 200, .interval = 10 }, .{ .expand = .horizontal, .gravity_y = 0.5 })) {
        k.keep = @intFromFloat(@round(std.math.clamp(f, 10, 200)));
        store(gpa);
    }
}
