const std = @import("std");
const dvui = @import("dvui");
const config = @import("tamamo_config");
const shelf = @import("tamamo_shelf");
const pins = @import("tamamo_pins");
const icons = @import("tamamo_icons");
const run = @import("run.zig");
const look = @import("tamamo_look");
const ui = @import("ui.zig");

const name_labels = [_][]const u8{ "ログイン名", "表示用の名前" };

const Row = struct { id: []const u8, name: []const u8, icon: ?icons.Icon };

var finder: icons.Finder = undefined;
var apps: []pins.Pin = &.{};
var ready = false;
var memory: std.heap.ArenaAllocator = undefined;
var saved: shelf.Saved = .{};
var shown: []Row = &.{};
var read_at: i128 = 0;

fn read() void {
    _ = memory.reset(.retain_capacity);
    const a = memory.allocator();
    saved = config.load(shelf.Saved, a, dvui.io, shelf.file);
    read_at = dvui.frameTimeNS();
    var out: std.ArrayList(Row) = .empty;
    for (saved.hidden) |id| for (apps) |app| {
        if (!std.mem.eql(u8, app.id, id)) continue;
        out.append(a, .{ .id = id, .name = if (app.name.len > 0) app.name else id, .icon = finder.find(app.icon, app.id) }) catch return;
        break;
    };
    shown = out.items;
}

fn write(back: ?[]const u8, name: ?shelf.Name) void {
    var arena: std.heap.ArenaAllocator = .init(memory.child_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var now = config.loadOr(shelf.Saved, a, dvui.io, shelf.file, saved);
    if (name) |n| now.name = n;
    if (back) |id| now.hidden = shelf.setHidden(a, now.hidden, id, false) catch return;
    config.save(shelf.Saved, a, dvui.io, shelf.file, now) catch run.say("設定を保存できませんでした");
    read();
    dvui.refresh(null, @src(), null);
}

pub fn frame(gpa: std.mem.Allocator) void {
    if (!ready) {
        memory = .init(gpa);
        finder = .init(gpa, dvui.io);
        apps = pins.listApps(gpa, dvui.io, finder.home);
        ready = true;
        read();
    } else if (dvui.frameTimeNS() - read_at > std.time.ns_per_s) read();

    ui.heading("左下の名前", 0);
    var at: usize = @backingInt(saved.name);
    if (ui.choose("出す名前", 2, &name_labels, &at)) return write(null, @fromBackingInt(@intCast(at)));

    ui.heading("一覧から隠したアプリ", 3);
    if (shown.len == 0) return ui.note("隠したアプリはありません。起動メニューで、アプリごとのメニューから隠せます。", 4);
    for (shown, 0..) |app, i| if (hidden(app, i)) return write(app.id, null);
    ui.note("隠しているあいだも、起動メニューの検索では見つかります。", 5);
}

fn hidden(app: Row, i: usize) bool {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .min_size_content = .{ .h = 47 } });
    defer row.deinit();
    const place = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 28, .h = 28 }, .gravity_y = 0.5, .margin = .{ .w = 12 } }).contentRectScale();
    if (app.icon) |ic| dvui.renderImage(switch (ic) {
        .image => |bytes| .{ .imageFile = .{ .bytes = bytes, .name = "icon" } },
        .pixels => |p| .{ .pixelsPMA = .{ .rgba = @ptrCast(p.rgba), .width = p.width, .height = p.height, .invalidation = .bytes } },
    }, place, .{}) catch {};
    const back = dvui.button(@src(), "戻す", .{ .draw_focus = false }, .{ .gravity_x = 1, .gravity_y = 0.5, .padding = .{ .x = 14, .y = 6, .w = 14, .h = 6 }, .margin = .{} });
    dvui.labelNoFmt(@src(), app.name, .{ .ellipsize = true }, .{ .gravity_y = 0.5, .padding = .{}, .color_text = .{ .color = look.ink } });
    return back;
}
