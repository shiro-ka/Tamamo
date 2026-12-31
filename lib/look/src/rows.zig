const std = @import("std");
const dvui = @import("dvui");
const look = @import("look.zig");

pub const height = 47;
const cell_pad = 17;

pub fn words(text: []const u8) void {
    var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .gravity_y = 0.5, .background = false, .padding = .{ .w = 18 } });
    tl.addText(text, .{});
    tl.deinit();
}

pub fn row(idx: usize) *dvui.BoxWidget {
    return dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .expand = .horizontal, .min_size_content = .{ .h = height } });
}

pub fn choose(label: []const u8, idx: usize, entries: []const []const u8, choice: *usize) bool {
    if (entries.len == 0) return false;
    if (choice.* >= entries.len) choice.* = 0;
    var r = row(idx);
    defer r.deinit();
    words(label);
    const width = r.data().contentRect().w;
    if (entries.len > 1 and entries.len <= 3 and dvui.themeGet().font_body.textSize(label).w + segmentsWidth(entries) + 30 < width) return segments(entries, choice);
    return pickFrom(@src(), entries, choice, .{ .gravity_y = 0.5, .min_size_content = .{ .w = @min(220, width * 0.45) } });
}

pub fn pickFrom(src: std.lang.SourceLocation, entries: []const []const u8, choice: *usize, opts: dvui.Options) bool {
    return dvui.dropdown(src, entries, .{ .choice = choice }, .{}, (dvui.Options{ .margin = .{}, .padding = .{ .x = 12, .y = 6, .w = 8, .h = 6 }, .border = .all(1), .color_border = .{ .color = look.line }, .style = .content }).override(opts));
}

fn segmentsWidth(entries: []const []const u8) f32 {
    const f = look.font(15);
    var w: f32 = 0;
    for (entries) |e| w += @ceil(f.textSize(e).w) + 2 * cell_pad;
    return w;
}

fn segments(entries: []const []const u8, choice: *usize) bool {
    const f = look.font(15);
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_y = 0.5, .min_size_content = .{ .w = segmentsWidth(entries), .h = 30 } });
    defer box.deinit();
    const rs = box.data().contentRectScale();
    const middle = look.Pen.middle(rs);
    const whole = rs.r.w / rs.s / 2;
    middle.stroke(&look.pointed(whole - 0.5, 14.5), 1, look.line, true);
    var x: f32 = 0;
    var from: f32 = 0;
    var width: f32 = 0;
    for (entries, 0..) |e, i| {
        const w = @ceil(f.textSize(e).w) + 2 * cell_pad;
        if (i == choice.*) {
            from = x;
            width = w;
        }
        x += w;
    }
    const id = box.data().id;
    const at = slideTo(id, "at", from);
    const wide = slideTo(id, "wide", width);
    middle.moved(at + wide / 2 - whole, 0).fill(&look.pointed(wide / 2, 15), look.plate);
    var changed = false;
    for (entries, 0..) |e, i| {
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .background = false, .margin = .{}, .padding = .{}, .min_size_content = .{ .w = @ceil(f.textSize(e).w) + 2 * cell_pad, .h = 30 } });
        bw.processEvents();
        const lit = look.glide(bw.data().id, "lit", if (look.aimed(&bw)) 1 else 0, 0.15);
        const on = look.glide(bw.data().id, "on", if (i == choice.*) 1 else 0, 0.15);
        dvui.labelNoFmt(@src(), e, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{}, .font = f, .color_text = .{ .color = look.dim.lerp(look.ink, lit).lerp(look.plate_ink, on) } });
        if (bw.clicked() and i != choice.*) {
            choice.* = i;
            changed = true;
        }
        bw.deinit();
    }
    return changed;
}

const Slide = struct { from: f32, to: f32, t: f32 };

fn slideTo(id: dvui.Id, name: []const u8, target: f32) f32 {
    var s = dvui.dataGet(null, id, name, Slide) orelse Slide{ .from = target, .to = target, .t = 1 };
    if (look.still) s = .{ .from = target, .to = target, .t = 1 };
    const now = s.from + (s.to - s.from) * look.easeOut(s.t);
    if (s.to != target) s = .{ .from = now, .to = target, .t = 0 };
    if (s.t < 1) {
        s.t = @min(1, s.t + @min(dvui.secondsSinceLastFrame(), 0.05) / 0.26);
        dvui.refresh(null, @src(), id);
    }
    dvui.dataSet(null, id, name, s);
    return s.from + (s.to - s.from) * look.easeOut(s.t);
}

pub fn check(label: []const u8, idx: usize, value: *bool) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = idx, .expand = .horizontal, .background = false, .margin = .{}, .padding = .{}, .min_size_content = .{ .h = height }, .role = .check_box });
    defer bw.deinit();
    bw.processEvents();
    const click = bw.clicked();
    if (click) value.* = !value.*;
    var r = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer r.deinit();
    words(label);
    const place = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 51.3, .h = 22 }, .gravity_y = 0.5 }).contentRectScale();
    const id = bw.data().id;
    const lit = look.glide(id, "lit", if (look.aimed(&bw)) 1 else 0, 0.15);
    look.toggle(.middle(place), slideTo(id, "on", if (value.*) 1 else 0), lit);
    return click;
}

pub fn widthOf(text: []const u8) f32 {
    return @ceil(dvui.themeGet().font_body.textSize(text).w);
}

pub fn slide(label: []const u8, idx: usize, comptime fmt: []const u8, value: *f32, min: f32, max: f32, step: f32) bool {
    var r = row(idx);
    defer r.deinit();
    words(label);
    var part = std.math.clamp((value.* - min) / (max - min), 0, 1);
    const width = r.data().contentRect().w;
    const moved = look.kit.slider(@src(), &part, step / (max - min), &.{}, true, .{ .gravity_y = 0.5, .min_size_content = .{ .w = std.math.clamp(width * 0.36, 90, 220), .h = 24 } });
    const old = value.*;
    if (moved) value.* = std.math.clamp(@round((min + part * (max - min)) / step) * step, min, max);
    var buf: [48]u8 = undefined;
    var wide: f32 = 74;
    for ([_]f32{ min, max }) |v| wide = @max(wide, widthOf(std.fmt.bufPrint(&buf, fmt, .{v}) catch ""));
    dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, fmt, .{value.*}) catch "", .{ .align_x = 1 }, .{ .gravity_y = 0.5, .padding = .{ .x = 14 }, .min_size_content = .{ .w = wide } });
    return value.* != old;
}
