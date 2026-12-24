const std = @import("std");
const dvui = @import("dvui");
const widgets = @import("tamamo_widgets");
const run = @import("run.zig");
const ui = @import("ui.zig");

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
    widgets.save(arena.allocator(), dvui.io, home(), now) catch run.say("設定を保存できませんでした");
}

pub fn frame(gpa: std.mem.Allocator) void {
    if (set == null) {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        set = widgets.load(arena.allocator(), dvui.io, home());
    }
    const t = &set.?.timer;
    ui.heading("水槽の前に置くもの", 0);
    if (ui.check("タイマー", 0, &t.on)) store(gpa);
    if (!t.on) return;
    ui.note("何もない所を押したまま動かすと、置く場所を変えられます。時間は、ホイールで1分ずつ変わります。", 0);
    if (ui.check("時間が来たら音を鳴らす", 1, &t.sound)) store(gpa);
}
