const std = @import("std");
const dvui = @import("dvui");
const look = @import("tamamo_look");

const Color = dvui.Color;
const Spot = look.Spot;

pub const Glyph = enum { home, desk, doc, down, music, image, video, code, tmpl, share, trash, drive, zip, file, folder, back, fwd, search, list, grid };

const drawings = blk: {
    var out: [std.enums.values(Glyph).len][]const u8 = undefined;
    for (std.enums.values(Glyph), &out) |g, *o| o.* = @embedFile("icons/" ++ @tagName(g) ++ ".svg");
    break :blk out;
};
var ready: [drawings.len]?[]const u8 = @splat(null);

pub fn glyph(src: std.lang.SourceLocation, which: Glyph, size: f32, color: Color, opts: dvui.Options) void {
    const i = @backingInt(which);
    const bytes = ready[i] orelse made: {
        const tvg = dvui.svgToTvg(std.heap.c_allocator, drawings[i]) catch return;
        ready[i] = tvg;
        break :made tvg;
    };
    dvui.icon(src, @tagName(which), bytes, .{ .fill_color = .{ .color = color } }, (dvui.Options{ .min_size_content = .all(size), .padding = .{}, .margin = .{}, .gravity_y = 0.5 }).override(opts));
}

pub fn white(part: f32) Color {
    return (Color{ .r = 255, .g = 255, .b = 255, .a = 255 }).opacity(part);
}

pub fn hexagon(r: f32) [6]Spot {
    var out: [6]Spot = undefined;
    for (&out, 0..) |*p, i| {
        const a = -std.math.tau * @as(f32, @floatFromInt(i)) / 6;
        p.* = .{ r * @cos(a), r * @sin(a) };
    }
    return out;
}

pub fn wide(w: f32, h: f32, tip: f32) [6]Spot {
    return .{ .{ -w + tip, -h }, .{ -w, 0 }, .{ -w + tip, h }, .{ w - tip, h }, .{ w, 0 }, .{ w - tip, -h } };
}

fn corner(rs: dvui.RectScale) look.Pen {
    return .{ .x = rs.r.x, .y = rs.r.y, .s = rs.s };
}

fn hair(p: look.Pen) f32 {
    return @max(1, @round(p.s)) / p.s;
}

pub fn row(wd: *dvui.WidgetData, on: bool, hovered: bool) void {
    if (!on and !hovered) return;
    const rs = wd.borderRectScale();
    rs.r.fill(.all(0), .{ .color = .{ .color = white(if (on) 0.12 else 0.05) } });
    if (!on) return;
    var edge = rs.r;
    edge.w = @max(1, @round(2 * rs.s));
    edge.fill(.all(0), .{ .color = .{ .color = look.accent } });
}

pub fn small(src: std.lang.SourceLocation, which: Glyph, name: []const u8, on: bool, size: dvui.Size, icon: f32) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(src, .{ .draw_focus = false }, .{ .background = false, .margin = .{}, .padding = .{}, .min_size_content = size, .gravity_y = 0.5, .label = .{ .text = name } });
    defer bw.deinit();
    if (on) bw.processEvents();
    if (on and (bw.hovered() or bw.focused())) bw.data().borderRectScale().r.fill(.all(4 * bw.data().borderRectScale().s), .{ .color = .{ .color = white(0.08) }, .fade = 1 });
    glyph(@src(), which, icon, look.ink.opacity(if (on) 1 else 0.28), .{ .gravity_x = 0.5 });
    return on and bw.clicked();
}

pub fn plus(src: std.lang.SourceLocation, name: []const u8) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(src, .{ .draw_focus = false }, .{ .background = false, .margin = .{}, .padding = .{}, .min_size_content = .all(30), .gravity_y = 0.5, .label = .{ .text = name } });
    defer bw.deinit();
    bw.processEvents();
    const rs = bw.data().borderRectScale();
    look.frame.solid(rs.r);
    const lit = bw.hovered() or bw.focused();
    if (lit) rs.r.fill(.all(4 * rs.s), .{ .color = .{ .color = white(0.08) }, .fade = 1 });
    const p = look.Pen.middle(rs);
    const c = if (lit) look.ink else look.dim;
    p.stroke(&.{ .{ -6, 0 }, .{ 6, 0 } }, 1.2, c, false);
    p.stroke(&.{ .{ 0, -6 }, .{ 0, 6 } }, 1.2, c, false);
    return bw.clicked();
}

pub var last_tab: dvui.Rect.Physical = .{};

pub const TabHit = enum { none, pick, close };

pub fn tab(idx: usize, name: []const u8, which: Glyph, on: bool, alone: bool, width: f32) TabHit {
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .min_size_content = .{ .w = width - 17, .h = 32 }, .max_size_content = .width(width - 17), .padding = .{ .x = 11, .w = 6 }, .margin = .{ .w = 4 }, .gravity_y = 0.5, .role = .tab, .label = .{ .text = name } });
    defer box.deinit();
    const rs = box.data().borderRectScale();
    last_tab = rs.r;
    if (!alone) look.frame.solid(rs.r);
    var hovered = false;
    if (!alone) {
        const mouse = dvui.currentWindow().mouse_pt;
        hovered = rs.r.contains(mouse);
        if (on or hovered) rs.r.fill(.all(4 * rs.s), .{ .color = .{ .color = white(if (on) 0.12 else 0.05) }, .fade = 1 });
    }
    glyph(@src(), which, 17, if (on) look.accent else look.dim, .{ .margin = .{ .w = 9 } });
    var hit: TabHit = .none;
    if (!alone and width > 60) {
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .background = false, .margin = .{}, .padding = .{}, .min_size_content = .all(20), .gravity_x = 1, .gravity_y = 0.5, .label = .{ .text = "タブを閉じる" } });
        defer bw.deinit();
        bw.processEvents();
        if (on or hovered or bw.focused()) {
            const p = look.Pen.middle(bw.data().contentRectScale());
            const lit = bw.hovered() or bw.focused();
            if (lit) p.dot(0, 0, 10, white(0.14));
            const c = look.ink.opacity(if (lit) 1 else 0.75);
            p.stroke(&.{ .{ -3.4, -3.4 }, .{ 3.4, 3.4 } }, 1.1, c, false);
            p.stroke(&.{ .{ 3.4, -3.4 }, .{ -3.4, 3.4 } }, 1.1, c, false);
        }
        if (bw.clicked()) hit = .close;
    }
    dvui.labelNoFmt(@src(), name, .{}, .{ .padding = .{}, .expand = .horizontal, .gravity_y = 0.5, .font = look.font(14), .color_text = .{ .color = if (on or hovered) look.ink else look.dim } });
    if (hit == .none and !alone and dvui.clicked(box.data(), .{ .hover_cursor = null })) hit = .pick;
    return hit;
}

pub const Crumb = struct { name: []const u8, path: []const u8, glyph: Glyph };
pub const CrumbHit = union(enum) { none, go: usize, edit };

const link = 12;
const hive = 28;

fn crumbWidth(c: Crumb) f32 {
    return hive + 5 + @ceil(look.font(15).textSize(c.name).w) + 5;
}

pub fn foldCount(widths: []const f32, room: f32) usize {
    if (widths.len < 3) return 0;
    var total: f32 = -link;
    for (widths) |w| total += w + link;
    if (total <= room) return 0;
    total += hive + link;
    for (1..widths.len - 1) |f| {
        total -= widths[f] + link;
        if (total <= room) return f;
    }
    return widths.len - 2;
}

var folded_open = false;

fn cell(p: look.Pen, which: ?Glyph, now: bool, lit: f32) void {
    const shape = hexagon(14);
    p.fill(&shape, if (now) look.accent else look.bg.lerp(look.plate, lit));
    p.stroke(&shape, 1, if (now) look.accent else look.ink.opacity(0.45 + 0.55 * lit), true);
    const color = if (now) look.bg else look.dim.lerp(look.plate_ink, lit);
    if (which) |g| {
        glyph(@src(), g, 15, color, .{ .gravity_x = 0.5 });
    } else for ([_]f32{ -4, 0, 4 }) |y| p.stroke(&.{ .{ -5, y }, .{ 5, y } }, 1.4, color, false);
}

fn crumb(src: std.lang.SourceLocation, idx: usize, name: []const u8, which: Glyph, now: bool, room: f32, opts: dvui.Options) bool {
    const text = @min(@ceil(look.font(15).textSize(name).w), @max(20, room - hive - 10));
    var bw: dvui.ButtonWidget = undefined;
    bw.init(src, .{ .draw_focus = false }, (dvui.Options{ .id_extra = idx, .background = false, .margin = .{}, .padding = .{ .w = 5 }, .min_size_content = .{ .w = hive + 5 + text, .h = 34 }, .max_size_content = .width(hive + 5 + text), .gravity_y = 0.5, .label = .{ .text = name } }).override(opts));
    defer bw.deinit();
    bw.processEvents();
    const lit = bw.hovered() or bw.focused();
    var inner = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer inner.deinit();
    {
        var spot = dvui.box(@src(), .{}, .{ .min_size_content = .all(hive), .gravity_y = 0.5 });
        defer spot.deinit();
        cell(.middle(spot.data().contentRectScale()), which, now, if (lit and !now) 1 else 0);
    }
    dvui.labelNoFmt(@src(), name, .{}, .{ .padding = .{ .x = 5 }, .expand = .horizontal, .gravity_y = 0.5, .font = look.font(15), .color_text = .{ .color = if (now or lit) look.ink else look.dim } });
    return bw.clicked();
}

fn joint(idx: usize) void {
    const rs = dvui.spacer(@src(), .{ .id_extra = idx, .min_size_content = .{ .w = link, .h = 1 }, .gravity_y = 0.5 }).contentRectScale();
    const p = level(rs);
    p.stroke(&.{ .{ 1, 0 }, .{ link - 1, 0 } }, hair(p), look.ink.opacity(0.45), false);
}

fn level(rs: dvui.RectScale) look.Pen {
    return .{ .x = rs.r.x, .y = @floor(rs.r.y + rs.r.h / 2) + 0.5, .s = rs.s };
}

pub fn crumbs(list: []const Crumb) CrumbHit {
    var hit: CrumbHit = .none;
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .gravity_y = 0.5, .min_size_content = .{ .h = 34 } });
    defer box.deinit();
    const room = box.data().contentRect().w;
    var widths: [128]f32 = undefined;
    const shown = list[0..@min(list.len, widths.len)];
    for (shown, widths[0..shown.len]) |c, *w| w.* = crumbWidth(c);
    const fold = if (room > 0) foldCount(widths[0..shown.len], room - 6) else 0;
    if (fold == 0) folded_open = false;
    var used: f32 = 0;
    for (shown, 0..) |c, i| {
        if (i > 1 and i <= fold) continue;
        if (i > 0) {
            joint(i);
            used += link;
        }
        if (fold > 0 and i == 1) {
            const mine = folded(shown[1 .. fold + 1]);
            if (mine) |k| hit = .{ .go = k + 1 };
            used += hive;
            continue;
        }
        const last = i + 1 == shown.len;
        if (crumb(@src(), i, c.name, c.glyph, last, if (last) room - used else 460, .{})) hit = if (last) .edit else .{ .go = i };
        used += widths[i];
    }
    var rest = dvui.box(@src(), .{}, .{ .expand = .both });
    defer rest.deinit();
    const p = level(rest.data().contentRectScale());
    const w = rest.data().contentRect().w;
    if (w > 30) p.stroke(&.{ .{ 4, 0 }, .{ w, 0 } }, hair(p), look.ink.opacity(0.13), false);
    if (dvui.clicked(rest.data(), .{ .hover_cursor = .ibeam })) hit = .edit;
    return hit;
}

fn folded(list: []const Crumb) ?usize {
    var chosen: ?usize = null;
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .background = false, .margin = .{}, .padding = .{}, .min_size_content = .all(hive), .gravity_y = 0.5, .label = .{ .text = "たたんだフォルダー" } });
    bw.processEvents();
    const rs = bw.data().contentRectScale();
    const lit = bw.hovered() or bw.focused() or folded_open;
    cell(.middle(rs), null, false, if (lit) 1 else 0);
    if (bw.clicked()) folded_open = !folded_open;
    bw.deinit();

    if (!folded_open) return null;
    const at = rs.r.toNatural();
    var width: f32 = 128;
    for (list) |c| width = @max(width, @min(crumbWidth(c), 340));
    const n: f32 = @floatFromInt(list.len);
    const spot: dvui.Rect = .{ .x = at.x + at.w / 2 - 28, .y = at.y + at.h + 1, .w = width + 24, .h = 8 + 24 + n * 34 + (n - 1) * 6 };
    const outer: dvui.Rect.Natural = .{ .x = spot.x, .y = spot.y, .w = spot.w, .h = spot.h };
    for (dvui.events()) |*e| switch (e.evt) {
        .mouse => |me| if (me.action == .press and !rs.r.contains(me.p) and !outer.contains(me.p.toNatural())) {
            folded_open = false;
        },
        .key => |k| if (!e.handled and k.action == .down and k.code == .escape) {
            e.handled = true;
            folded_open = false;
        },
        else => {},
    };
    if (!folded_open or @import("tamamo_theme").app.lostFocus()) {
        folded_open = false;
        dvui.refresh(null, @src(), null);
        return null;
    }
    var float: dvui.FloatingWidget = undefined;
    float.init(@src(), .{}, .{ .rect = spot });
    defer float.deinit();
    var bubble = dvui.box(@src(), .{}, .{ .expand = .both, .margin = .{ .y = 8 }, .padding = .{ .x = 13, .y = 11, .w = 9, .h = 11 }, .corners = .all(9), .border = .all(1), .color_border = .{ .color = white(0.23) }, .background = true, .color_fill = .{ .color = look.bg } });
    defer bubble.deinit();
    const top = corner(bubble.data().borderRectScale());
    top.fill(&.{ .{ 28, -6 }, .{ 21, 1.5 }, .{ 35, 1.5 } }, look.bg);
    top.stroke(&.{ .{ 21.5, 0.5 }, .{ 28, -6 }, .{ 34.5, 0.5 } }, 1, white(0.23), false);
    for (list, 0..) |c, i| {
        if (i > 0) {
            var p = corner(dvui.spacer(@src(), .{ .id_extra = i, .min_size_content = .{ .w = hive, .h = 6 } }).contentRectScale());
            p.x = @floor(p.x + hive / 2 * p.s) + 0.5;
            p.stroke(&.{ .{ 0, -4 }, .{ 0, 10 } }, hair(p), look.ink.opacity(0.45), false);
        }
        if (crumb(@src(), i, c.name, c.glyph, false, 340, .{ .gravity_y = 0 })) {
            chosen = i;
            folded_open = false;
        }
    }
    return chosen;
}

pub fn heading(text: []const u8, idx: usize) void {
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .min_size_content = .{ .h = 24 }, .margin = .{ .y = if (idx == 0) 0 else 10, .h = if (idx == 0) 4 else 0 } });
    defer line.deinit();
    const mark = dvui.spacer(@src(), .{ .min_size_content = .all(9), .gravity_y = 0.5 });
    look.Pen.middle(mark.contentRectScale()).diamond(0, 0, 4.24, look.accent);
    dvui.labelNoFmt(@src(), text, .{}, .{ .padding = .{ .x = 7 }, .gravity_y = 0.5, .font = look.font(13), .color_text = .{ .color = look.accent } });
}

pub fn place(src: std.lang.SourceLocation, idx: usize, name: []const u8, which: Glyph, on: bool) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(src, .{ .draw_focus = false }, .{ .id_extra = idx, .background = false, .expand = .horizontal, .margin = .{ .y = 2 }, .padding = .{ .x = 14, .w = 12 }, .min_size_content = .{ .h = 33 }, .label = .{ .text = name } });
    defer bw.deinit();
    bw.processEvents();
    const rs = bw.data().borderRectScale();
    const lit = bw.hovered() or bw.focused();
    if (on or lit) look.Pen.middle(rs).fill(&wide(rs.r.w / rs.s / 2, 16.5, 9), if (on) look.plate else white(0.07));
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer line.deinit();
    glyph(@src(), which, 19, if (on) look.plate_ink else look.dim, .{ .margin = .{ .w = 11 } });
    dvui.labelNoFmt(@src(), name, .{}, .{ .padding = .{}, .expand = .horizontal, .gravity_y = 0.5, .font = look.font(14.5), .color_text = .{ .color = if (on) look.plate_ink else look.ink } });
    return bw.clicked();
}

pub fn upright(wd: *dvui.WidgetData) void {
    const rs = wd.borderRectScale();
    var line = rs.r;
    line.w = @max(1, @round(rs.s));
    line.x += rs.r.w - line.w;
    line.y += 4 * rs.s;
    line.h -= 20 * rs.s;
    line.fill(.all(0), .{ .color = .{ .color = look.line } });
}

pub fn views(grid: bool) ?bool {
    var box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .gravity_y = 0.5, .margin = .{ .x = 8 }, .min_size_content = .{ .w = 92, .h = 30 } });
    defer box.deinit();
    const middle = look.Pen.middle(box.data().contentRectScale());
    middle.stroke(&look.pointed(45.5, 14.5), 1, look.line, true);
    const at = look.glide(box.data().id, "at", if (grid) 1 else 0, 0.16);
    middle.moved(-23 + 46 * look.easeOut(at), 0).fill(&look.pointed(23, 15), look.plate);
    var chosen: ?bool = null;
    for ([_]Glyph{ .list, .grid }, [_]bool{ false, true }, [_][]const u8{ "一覧で表示", "アイコンで表示" }, 0..) |g, v, name, i| {
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .background = false, .margin = .{}, .padding = .{}, .min_size_content = .{ .w = 46, .h = 30 }, .label = .{ .text = name } });
        defer bw.deinit();
        bw.processEvents();
        glyph(@src(), g, 18, if (v == grid) look.plate_ink else if (bw.hovered() or bw.focused()) look.ink else look.dim, .{ .gravity_x = 0.5 });
        if (bw.clicked() and v != grid) chosen = v;
    }
    return chosen;
}

pub fn filterBack(wd: *dvui.WidgetData) void {
    const rs = wd.borderRectScale();
    const p = corner(rs);
    const w = rs.r.w / rs.s;
    const h = rs.r.h / rs.s;
    p.fill(&.{ .{ 12, 0 }, .{ 0, h }, .{ w - 12, h }, .{ w, 0 } }, white(0.09));
    p.stroke(&.{ .{ 0, h }, .{ 12, 0 } }, 1.6, look.accent, false);
}

pub fn shadow(wd: *dvui.WidgetData, on: bool, hovered: bool) void {
    if (!on and !hovered) return;
    const rs = wd.borderRectScale();
    const w = rs.r.w / rs.s / 2;
    const h = rs.r.h / rs.s / 2;
    look.Pen.middle(rs).fill(&wide(w, h, h * 0.577), white(if (on) 0.17 else 0.05));
}

const column = [_]usize{ 2, 3, 2, 3, 2, 3, 2 };
const side = 20;

const Cell = struct { x: f32, y: f32, faint: f32 };

const cells = blk: {
    var out: [17]Cell = undefined;
    var n: usize = 0;
    for (column, 0..) |count, c| for (0..count) |k| {
        const from: f32 = @floatFromInt(c);
        const t = @as(f32, @floatFromInt(k)) + if (c % 2 == 0) 0.5 else 0.0;
        const away = 1 - from / (@as(f32, column.len) + 0.4);
        out[n] = .{ .x = -4 - side * 0.5 - from * 1.5 * side, .y = -t * side * @sqrt(3.0), .faint = away * (1 - t * 0.14) };
        n += 1;
    };
    break :blk out;
};

pub fn hexes(rs: dvui.RectScale, part: f32, strength: f32) void {
    const p: look.Pen = .{ .x = rs.r.x + rs.r.w, .y = rs.r.y + rs.r.h, .s = rs.s };
    const shape = hexagon(side * 0.885);
    const m = part * cells.len;
    for (cells, 0..) |c, k| {
        const g = std.math.clamp((m - @as(f32, @floatFromInt(k))) * 4, 0, 1) * strength;
        const last = k + 1 == cells.len and g > 0;
        const alpha = c.faint * 0.22 * (1 - g) + 0.62 * g * @as(f32, if (last) 1.5 else 1);
        p.moved(c.x, c.y).stroke(&shape, 1 + 0.3 * g, (if (last) look.accent else look.ink).opacity(@min(1, alpha)), true);
    }
}

test "only as many folders are folded as needed, from the side of the home" {
    const t = std.testing;
    try t.expectEqual(0, foldCount(&.{ 80, 80 }, 10));
    const five = [_]f32{ 80, 100, 100, 100, 100 };
    try t.expectEqual(0, foldCount(&five, 528));
    try t.expectEqual(1, foldCount(&five, 527));
    try t.expectEqual(1, foldCount(&five, 456));
    try t.expectEqual(2, foldCount(&five, 455));
    try t.expectEqual(2, foldCount(&five, 344));
    try t.expectEqual(3, foldCount(&five, 343));
    try t.expectEqual(3, foldCount(&five, 0));
}

test "the cells are lit from the right column, from the bottom up" {
    for (cells[0 .. cells.len - 1], cells[1..]) |a, b| {
        try std.testing.expect(b.x < a.x or (b.x == a.x and b.y < a.y));
    }
}
