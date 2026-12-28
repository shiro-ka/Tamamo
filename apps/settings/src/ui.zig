const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const look = @import("tamamo_look");
const theme = &tamamo_theme.current;

pub var page_name: []const u8 = "";

pub fn fine() dvui.Font {
    return look.font(13);
}

pub fn heading(text: []const u8, idx: usize) void {
    if (idx == 0 and std.mem.eql(u8, text, page_name)) return;
    title(text, idx, if (idx == 0) 0 else 24);
}

pub fn title(text: []const u8, idx: usize, above: f32) void {
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = idx, .expand = .horizontal, .margin = .{ .y = above, .h = 2 } });
    defer box.deinit();
    {
        var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .margin = .{ .h = 7 } });
        defer line.deinit();
        const mark = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 9, .h = 9 }, .gravity_y = 0.5 });
        look.Pen.middle(mark.contentRectScale()).diamond(0, 0, 4.24, look.accent);
        dvui.labelNoFmt(@src(), text, .{}, .{ .padding = .{ .x = 9 }, .gravity_y = 0.5, .font = look.font(14), .color_text = .{ .color = look.accent } });
    }
    const rule = dvui.spacer(@src(), .{ .expand = .horizontal, .min_size_content = .{ .h = 3 } }).contentRectScale();
    const p: look.Pen = .{ .x = rule.r.x, .y = @floor(rule.r.y + rule.r.h / 2) + 0.5, .s = rule.s };
    const w = rule.r.w / rule.s;
    p.stroke(&.{ .{ 0, 0 }, .{ w, 0 } }, 1 / p.s, look.line, false);
    p.dot(1.5, 0, 1.5, look.dim);
    p.dot(w - 1.5, 0, 1.5, look.dim);
}

pub fn note(text: []const u8, idx: usize) void {
    var tl = dvui.textLayout(@src(), .{}, .{ .id_extra = idx, .expand = .horizontal, .background = false, .padding = .{}, .margin = .{ .y = 4, .h = 8 }, .font = look.font(13.5), .color_text = .{ .color = look.dim } });
    tl.addText(text, .{});
    tl.deinit();
}

const row_height = 47;

fn words(text: []const u8) void {
    var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .gravity_y = 0.5, .background = false, .padding = .{ .w = 18 } });
    tl.addText(text, .{});
    tl.deinit();
}

fn row(idx: usize) *dvui.BoxWidget {
    return dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .expand = .horizontal, .min_size_content = .{ .h = row_height } });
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

const cell_pad = 17;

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
        const lit = look.glide(bw.data().id, "lit", if (bw.hovered() or bw.focused()) 1 else 0, 0.15);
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
    bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = idx, .expand = .horizontal, .background = false, .margin = .{}, .padding = .{}, .min_size_content = .{ .h = row_height }, .role = .check_box });
    defer bw.deinit();
    bw.processEvents();
    const click = bw.clicked();
    if (click) value.* = !value.*;
    var r = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer r.deinit();
    words(label);
    const place = dvui.spacer(@src(), .{ .min_size_content = .{ .w = 51.3, .h = 22 }, .gravity_y = 0.5 }).contentRectScale();
    const id = bw.data().id;
    const lit = look.glide(id, "lit", if (bw.hovered() or bw.focused()) 1 else 0, 0.15);
    look.toggle(.middle(place), slideTo(id, "on", if (value.*) 1 else 0), lit);
    return click;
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
    const lit = look.glide(id, "lit", if (bw.hovered() or bw.focused()) 1 else 0, 0.15);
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

fn widthOf(text: []const u8) f32 {
    return @ceil(dvui.themeGet().font_body.textSize(text).w);
}

pub fn slide(label: []const u8, idx: usize, comptime fmt: []const u8, value: *f32, min: f32, max: f32, step: f32) bool {
    var r = row(idx);
    defer r.deinit();
    words(label);
    var part = std.math.clamp((value.* - min) / (max - min), 0, 1);
    const width = r.data().contentRect().w;
    const moved = track(@src(), &part, step / (max - min), .{ .gravity_y = 0.5, .min_size_content = .{ .w = std.math.clamp(width * 0.36, 90, 220), .h = 24 } });
    const old = value.*;
    if (moved) value.* = std.math.clamp(@round((min + part * (max - min)) / step) * step, min, max);
    var buf: [48]u8 = undefined;
    var wide: f32 = 74;
    for ([_]f32{ min, max }) |v| wide = @max(wide, widthOf(std.fmt.bufPrint(&buf, fmt, .{v}) catch ""));
    dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, fmt, .{value.*}) catch "", .{ .align_x = 1 }, .{ .gravity_y = 0.5, .padding = .{ .x = 14 }, .min_size_content = .{ .w = wide } });
    return value.* != old;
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
    const moved = slider(@src(), &part, 1 / last, marks[0..stops.len], on, .{ .gravity_y = 0.5, .min_size_content = .{ .w = @max(80, width), .h = 24 } });
    var buf: [16]u8 = undefined;
    dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, "{d}", .{value}) catch "", .{ .align_x = 1 }, .{ .gravity_y = 0.5, .padding = .{ .x = 10 }, .min_size_content = .{ .w = 36 } });
    if (!moved) return null;
    const i: usize = @round(part * last);
    return if (marks[i] and stops[i] != value) stops[i] else null;
}

pub fn track(src: std.lang.SourceLocation, part: *f32, step: f32, opts: dvui.Options) bool {
    return slider(src, part, step, &.{}, true, opts);
}

fn slider(src: std.lang.SourceLocation, part: *f32, step: f32, marks: []const bool, on: bool, opts: dvui.Options) bool {
    var b = dvui.box(src, .{ .dir = .horizontal }, (dvui.Options{ .role = .slider, .min_size_content = .{ .w = 120, .h = 24 } }).override(opts));
    defer b.deinit();
    const id = b.data().id;
    if (on) dvui.tabIndexSet(id, opts.tab_index, b.data().rectScale().r);
    const rs = b.data().contentRectScale();
    const from = rs.r.x + 10 * rs.s;
    const len = @max(1, rs.r.w - 20 * rs.s);
    var over = false;
    var moved = false;
    for (dvui.events()) |*e| {
        if (!on and !dvui.captured(id) or !dvui.eventMatch(e, .{ .id = id, .r = rs.r })) continue;
        switch (e.evt) {
            .mouse => |m| {
                var at: ?f32 = null;
                if (m.action == .focus) {
                    e.handle(@src(), b.data());
                    dvui.focusWidget(id, null, e.num);
                } else if (m.action == .press and m.button.pointer()) {
                    dvui.captureMouse(b.data(), e.num);
                    e.handle(@src(), b.data());
                    at = m.p.x;
                } else if (m.action == .release and m.button.pointer() and dvui.captured(id)) {
                    dvui.captureMouse(null, e.num);
                    dvui.dragEnd(m.button);
                    e.handle(@src(), b.data());
                } else if (m.action == .motion and dvui.captured(id)) {
                    e.handle(@src(), b.data());
                    at = m.p.x;
                } else if (m.action == .position) over = true;
                if (at) |x| if (on) {
                    part.* = std.math.clamp((x - from) / len, 0, 1);
                    moved = true;
                };
            },
            .key => |k| if (on and (k.action == .down or k.action == .repeat)) {
                const by: f32 = switch (k.code) {
                    .left => -step,
                    .right => step,
                    else => continue,
                };
                e.handle(@src(), b.data());
                part.* = std.math.clamp(part.* + by, 0, 1);
                moved = true;
            },
            else => {},
        }
    }
    const lit = look.glide(id, "lit", if (over or dvui.captured(id) or dvui.focusedWidgetId() == id) 1 else 0, 0.16);
    const p: look.Pen = .{ .x = from, .y = rs.r.y + rs.r.h / 2, .s = rs.s };
    const w = len / rs.s;
    const x = w * part.*;
    p.stroke(&.{ .{ -10, 0 }, .{ w + 10, 0 } }, 2, look.line, false);
    if (x > -9) p.stroke(&.{ .{ -10, 0 }, .{ x, 0 } }, 2, look.accent, false);
    for (marks, 0..) |m, i| {
        const at = w * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(marks.len - 1));
        p.stroke(&.{ .{ at, -3 }, .{ at, 3 } }, 2, if (m) look.off else look.line, false);
    }
    p.diamond(x, 0, 13 + 4 * lit, look.line.lerp(.{ .r = 255, .g = 255, .b = 255, .a = 80 }, lit));
    p.diamond(x, 0, 9.2, look.ink);
    return moved;
}
