const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const look = @import("tamamo_look");
const rows = look.rows;
const theme = &tamamo_theme.current;

pub const choose = rows.choose;
pub const pickFrom = rows.pickFrom;
pub const check = rows.check;
pub const slide = rows.slide;
const row = rows.row;
const words = rows.words;
const widthOf = rows.widthOf;

pub var page_name: []const u8 = "";

pub fn fine() dvui.Font {
    return look.font(13);
}

pub fn heading(text: []const u8, idx: usize) void {
    if (idx == 0 and std.mem.eql(u8, text, page_name)) return;
    look.kit.section(text, idx, if (idx == 0) 0 else 24);
}

pub fn note(text: []const u8, idx: usize) void {
    var tl = dvui.textLayout(@src(), .{}, .{ .id_extra = idx, .expand = .horizontal, .background = false, .padding = .{}, .margin = .{ .y = 4, .h = 8 }, .font = look.font(13.5), .color_text = .{ .color = look.dim } });
    tl.addText(text, .{});
    tl.deinit();
}

pub fn pick(label: []const u8, on: bool) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .expand = .horizontal, .background = false, .margin = .{ .h = 6 }, .padding = .{}, .role = .radio_button });
    defer bw.deinit();
    bw.processEvents();
    var r = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
    defer r.deinit();
    const p = look.Pen.middle(dvui.spacer(@src(), .{ .min_size_content = .{ .w = 18, .h = 18 }, .gravity_y = 0.5, .margin = .{ .w = 10 } }).contentRectScale());
    const id = bw.data().id;
    const lit = look.glide(id, "lit", if (look.aimed(&bw)) 1 else 0, 0.15);
    const t = look.glide(id, "on", if (on) 1 else 0, 0.16);
    const q = 8;
    p.stroke(&.{ .{ 0, -q }, .{ -q, 0 }, .{ 0, q }, .{ q, 0 } }, 1.7, look.off.lerp(look.off_lit, lit).lerp(look.accent, t), true);
    if (t > 0) p.diamond(0, 0, 4.5, look.accent.opacity(t));
    words(label);
    return bw.clicked();
}

pub fn card(idx: usize) *dvui.BoxWidget {
    return dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = idx, .expand = .horizontal, .background = true, .color_fill = .{ .color = .{ .r = 255, .g = 255, .b = 255, .a = 8 } }, .border = .all(1), .color_border = .{ .color = .{ .r = 255, .g = 255, .b = 255, .a = 26 } }, .corners = .all(3), .padding = .{ .x = 14, .y = 10, .w = 14, .h = 10 }, .margin = .{ .y = 4, .h = 4 } });
}

pub fn small(idx: usize) dvui.Options {
    return .{ .id_extra = idx, .gravity_y = 0.5, .padding = .{ .x = 10, .y = 5, .w = 10, .h = 5 }, .margin = .{ .x = theme.space.part, .w = theme.space.part } };
}

pub fn notches(label: []const u8, idx: usize, stops: []const f32, value: f32, range: [2]f32, on: bool) ?f32 {
    var r = row(idx);
    defer r.deinit();
    const before = dvui.alpha(if (on) 1 else 0.32);
    defer dvui.alphaSet(before);
    dvui.labelNoFmt(@src(), label, .{}, .{ .gravity_y = 0.5, .padding = .{ .w = 14 }, .min_size_content = .{ .w = 92 } });
    const last: f32 = @floatFromInt(stops.len - 1);
    var part: f32 = for (stops, 0..) |s, i| {
        if (s >= value - 0.001) break @as(f32, @floatFromInt(i)) / last;
    } else 1;
    var marks: [16]bool = undefined;
    for (stops, marks[0..stops.len]) |s, *m| m.* = s >= range[0] - 0.001 and s <= range[1] + 0.001;
    const width = r.data().contentRect().w - @max(92, widthOf(label)) - 14 - 46;
    const moved = look.kit.slider(@src(), &part, 1 / last, marks[0..stops.len], on, .{ .gravity_y = 0.5, .min_size_content = .{ .w = @max(80, width), .h = 24 } });
    var buf: [16]u8 = undefined;
    dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, "{d}", .{value}) catch "", .{ .align_x = 1 }, .{ .gravity_y = 0.5, .padding = .{ .x = 10 }, .min_size_content = .{ .w = 36 } });
    if (!moved) return null;
    const i: usize = @round(part * last);
    return if (marks[i] and stops[i] != value) stops[i] else null;
}

pub fn track(src: std.lang.SourceLocation, part: *f32, step: f32, opts: dvui.Options) bool {
    return look.kit.slider(src, part, step, &.{}, true, opts);
}
