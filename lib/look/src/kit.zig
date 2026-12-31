const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const look = @import("look.zig");

const Color = dvui.Color;
const Spot = look.Spot;

pub const head_height = 44;

pub const Glyph = enum { home, desk, doc, down, music, image, video, code, tmpl, share, trash, drive, zip, file, folder, back, fwd, search, list, grid, term, chart, store, plus, minus, turn, up, below, cross, gear };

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

pub fn wide(w: f32, h: f32, tip: f32) [6]Spot {
    return .{ .{ -w + tip, -h }, .{ -w, 0 }, .{ -w + tip, h }, .{ w - tip, h }, .{ w, 0 }, .{ w - tip, -h } };
}

pub fn corner(rs: dvui.RectScale) look.Pen {
    return .{ .x = rs.r.x, .y = rs.r.y, .s = rs.s };
}

pub fn hair(p: look.Pen) f32 {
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
    if (on and look.aimed(&bw)) bw.data().borderRectScale().r.fill(.all(4 * bw.data().borderRectScale().s), .{ .color = .{ .color = white(0.08) }, .fade = 1 });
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
    const lit = look.aimed(&bw);
    if (lit) rs.r.fill(.all(4 * rs.s), .{ .color = .{ .color = white(0.08) }, .fade = 1 });
    const p = look.Pen.middle(rs);
    const c = if (lit) look.ink else look.dim;
    p.stroke(&.{ .{ -6, 0 }, .{ 6, 0 } }, 1.2, c, false);
    p.stroke(&.{ .{ 0, -6 }, .{ 0, 6 } }, 1.2, c, false);
    return bw.clicked();
}

var last_tab: dvui.Rect.Physical = .{};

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
        if (on or hovered or look.keyed(bw.data().id)) {
            const p = look.Pen.middle(bw.data().contentRectScale());
            const lit = look.aimed(&bw);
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

pub fn filterBack(wd: *dvui.WidgetData) void {
    const rs = wd.borderRectScale();
    const p = corner(rs);
    const w = rs.r.w / rs.s;
    const h = rs.r.h / rs.s;
    p.fill(&.{ .{ 12, 0 }, .{ 0, h }, .{ w - 12, h }, .{ w, 0 } }, white(0.09));
    p.stroke(&.{ .{ 0, h }, .{ 12, 0 } }, 1.6, look.accent, false);
}

pub fn dress(win: *dvui.Window) void {
    look.wear(win);
    look.readMotion();
    look.frame.open(win);
}

pub fn begin(src: std.lang.SourceLocation) *dvui.BoxWidget {
    return over(src, look.bg.opacity(0.95));
}

pub fn over(src: std.lang.SourceLocation, back: Color) *dvui.BoxWidget {
    if (tamamo_theme.follow()) look.wear(dvui.currentWindow());
    look.frame.begin();
    return dvui.box(src, .{ .dir = .vertical }, .{ .expand = .both, .background = true, .color_fill = .{ .color = back } });
}

pub fn end(all: *dvui.BoxWidget) void {
    all.deinit();
    look.frame.end(head_height);
}

pub fn head(src: std.lang.SourceLocation) *dvui.BoxWidget {
    const bar = dvui.box(src, .{ .dir = .horizontal }, .{ .expand = .horizontal, .min_size_content = .{ .h = head_height }, .padding = .{ .x = 14, .w = 6 } });
    if (look.frame.controls()) look.frame.askClose();
    return bar;
}

pub fn headEnd(bar: *dvui.BoxWidget) void {
    look.frame.menu(bar.data());
    bar.deinit();
}

pub const Strip = struct {
    bar: *dvui.BoxWidget,
    count: usize,
    room: f32,
    middle: ?dvui.Point.Physical = null,

    pub fn begin(src: std.lang.SourceLocation, count: usize) Strip {
        const bar = head(src);
        var self: Strip = .{ .bar = bar, .count = count, .room = bar.data().contentRect().w - 96 - 70 - 34 };
        for (dvui.events()) |*e| {
            if (e.handled or e.evt != .mouse) continue;
            const me = e.evt.mouse;
            if (me.action == .press and me.button == .middle and bar.data().borderRectScale().r.contains(me.p)) self.middle = me.p;
        }
        return self;
    }

    pub fn item(self: *Strip, idx: usize, name: []const u8, which: Glyph, on: bool) TabHit {
        const alone = self.count == 1;
        const width = if (alone) std.math.clamp(look.font(14).textSize(name).w + 46, 60, @max(60, self.room)) else std.math.clamp(self.room / @as(f32, @floatFromInt(self.count)) - 4, 36, 176);
        const hit = tab(idx, name, which, on, alone, width);
        if (!alone) if (self.middle) |m| if (last_tab.contains(m)) return .close;
        return hit;
    }

    pub fn gear(_: *Strip, on: bool, where: *dvui.Rect.Physical) bool {
        var place = dvui.box(@src(), .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .margin = .{ .w = 10 } });
        defer place.deinit();
        where.* = place.data().contentRectScale().r;
        look.frame.solid(where.*);
        if (on) where.fill(.all(4 * place.data().contentRectScale().s), .{ .color = .{ .color = white(0.12) }, .fade = 1 });
        return small(@src(), .gear, "設定", true, .{ .w = 30, .h = 30 }, 18);
    }

    pub fn end(self: *Strip, name: []const u8) bool {
        const more = plus(@src(), name);
        headEnd(self.bar);
        return more;
    }
};

pub fn title(which: Glyph, text: []const u8) void {
    const bar = head(@src());
    defer headEnd(bar);
    glyph(@src(), which, 17, look.accent, .{ .margin = .{ .x = 11, .w = 9 } });
    dvui.labelNoFmt(@src(), text, .{}, .{ .padding = .{ .w = 60 }, .expand = .horizontal, .gravity_y = 0.5, .font = look.font(14), .color_text = .{ .color = look.ink } });
}

pub fn tools(src: std.lang.SourceLocation) *dvui.BoxWidget {
    return dvui.box(src, .{ .dir = .horizontal }, .{ .expand = .horizontal, .min_size_content = .{ .h = 34 }, .padding = .{ .x = 16, .y = 2, .w = 18, .h = 10 } });
}

pub fn act(src: std.lang.SourceLocation, which: Glyph, name: []const u8) bool {
    return small(src, which, name, true, .{ .w = 34, .h = 32 }, 19);
}

fn cellWidth(font: dvui.Font, text: []const u8) f32 {
    return @ceil(font.textSize(text).w) + 32;
}

pub fn choose(src: std.lang.SourceLocation, names: []const []const u8, on: ?usize, opts: dvui.Options) ?usize {
    const font = look.font(14);
    var whole: f32 = 0;
    for (names) |n| whole += cellWidth(font, n);
    var box = dvui.box(src, .{ .dir = .horizontal }, (dvui.Options{ .gravity_y = 0.5, .min_size_content = .{ .w = whole, .h = 30 }, .margin = .{ .x = 4, .w = 4 } }).override(opts));
    defer box.deinit();
    const middle = look.Pen.middle(box.data().contentRectScale());
    middle.stroke(&look.pointed(whole / 2 - 0.5, 14.5), 1, look.line, true);
    if (on) |k| {
        var x: f32 = 0;
        for (names[0..k]) |n| x += cellWidth(font, n);
        const w = cellWidth(font, names[k]);
        middle.moved(x + w / 2 - whole / 2, 0).fill(&look.pointed(w / 2, 15), look.plate);
    }
    var chosen: ?usize = null;
    for (names, 0..) |n, i| {
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .background = false, .margin = .{}, .padding = .{}, .min_size_content = .{ .w = cellWidth(font, n), .h = 30 }, .label = .{ .text = n } });
        defer bw.deinit();
        bw.processEvents();
        const lit = look.aimed(&bw);
        dvui.labelNoFmt(@src(), n, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{}, .font = font, .color_text = .{ .color = if (on == i) look.plate_ink else if (lit) look.ink else look.dim } });
        if (bw.clicked()) chosen = i;
    }
    return chosen;
}

pub const Field = struct { changed: bool, entered: bool, id: dvui.Id, cleared: bool = false };

pub fn field(src: std.lang.SourceLocation, which: ?Glyph, text: []u8, hint: []const u8, width: f32, focus: ?[2]usize, opts: dvui.Options) Field {
    var box = dvui.box(src, .{ .dir = .horizontal }, (dvui.Options{ .gravity_y = 0.5, .margin = .{ .x = 6, .w = 6 }, .padding = .{ .x = 20, .w = 18 }, .min_size_content = .{ .w = width - 38, .h = 32 }, .max_size_content = .width(width - 38) }).override(opts));
    defer box.deinit();
    filterBack(box.data());
    var cleared = false;
    if (std.mem.findScalar(u8, text, 0) == 0) {
        if (which) |g| glyph(@src(), g, 15, look.ink.opacity(0.5), .{ .gravity_x = 1 });
    } else {
        var place = dvui.box(@src(), .{}, .{ .gravity_x = 1, .gravity_y = 0.5 });
        defer place.deinit();
        if (small(@src(), .cross, "消す", true, .{ .w = 18, .h = 20 }, 14)) {
            @memset(text, 0);
            cleared = true;
        }
    }
    var te: dvui.TextEntryWidget = undefined;
    te.init(@src(), .{ .text = .{ .buffer = text[0 .. text.len - 1] } }, .{ .font = look.font(14), .expand = .horizontal, .gravity_y = 0.5, .background = false, .border = .{}, .padding = .{}, .margin = .{}, .min_size_content = .{ .w = 20, .h = 20 } });
    defer te.deinit();
    if (focus) |f| {
        dvui.focusWidget(te.data().id, null, null);
        te.textLayout.selection.start = @min(f[0], te.len);
        te.textLayout.selection.end = @min(f[1], te.len);
        te.textLayout.selection.cursor = te.textLayout.selection.end;
    }
    te.processEvents();
    te.drawBeforeText();
    if (te.len == 0) te.textLayout.addText(hint, .{ .color_text = .{ .color = look.ink.opacity(0.5) } });
    te.textLayout.addText(te.text[0..te.len], te.data().options.strip());
    te.textLayout.addTextDone(te.data().options.strip());
    if (dvui.focusedWidgetId() == te.data().id) te.drawCursor();
    dvui.clipSet(te.prevClip);
    return .{ .changed = te.text_changed or cleared, .entered = te.enter_pressed, .id = te.data().id, .cleared = cleared };
}

pub fn slider(src: std.lang.SourceLocation, part: *f32, step: f32, marks: []const bool, on: bool, opts: dvui.Options) bool {
    var b = dvui.box(src, .{ .dir = .horizontal }, (dvui.Options{ .role = .slider, .min_size_content = .{ .w = 120, .h = 24 } }).override(opts));
    defer b.deinit();
    const id = b.data().id;
    if (on) dvui.tabIndexSet(id, opts.tab_index, b.data().rectScale().r);
    const rs = b.data().contentRectScale();
    const from = rs.r.x + 10 * rs.s;
    const len = @max(1, rs.r.w - 20 * rs.s);
    var above = false;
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
                } else if (m.action == .position) above = true;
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
    const lit = look.glide(id, "lit", if (above or dvui.captured(id) or look.keyed(id)) 1 else 0, 0.16);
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

pub const Sheet = struct {
    float: dvui.FloatingWidget,
    bubble: *dvui.BoxWidget,

    pub fn deinit(self: *Sheet) void {
        self.bubble.deinit();
        self.float.deinit();
    }
};

pub fn sheet(self: *Sheet, src: std.lang.SourceLocation, open: *bool, from: dvui.Rect.Physical, size: dvui.Size) bool {
    const at = from.toNatural();
    const x = @max(8, @min(at.x + at.w / 2 - size.w + 40, dvui.windowRect().w - size.w - 8));
    const spot: dvui.Rect = .{ .x = x, .y = at.y + at.h + 1, .w = size.w, .h = size.h };
    const outer: dvui.Rect.Natural = .{ .x = spot.x, .y = spot.y, .w = spot.w, .h = spot.h };
    for (dvui.events()) |*e| switch (e.evt) {
        .mouse => |me| if (me.action == .press and !from.contains(me.p) and !outer.contains(me.p.toNatural())) {
            open.* = false;
        },
        .key => |ke| if (!e.handled and ke.action == .down and ke.code == .escape) {
            e.handled = true;
            open.* = false;
        },
        else => {},
    };
    if (!open.* or tamamo_theme.app.lostFocus()) {
        open.* = false;
        dvui.refresh(null, @src(), null);
        return false;
    }
    self.float.init(src, .{}, .{ .rect = spot });
    self.bubble = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .margin = .{ .y = 8 }, .padding = .{ .x = 18, .y = 10, .w = 18, .h = 10 }, .corners = .all(9), .border = .all(1), .color_border = .{ .color = white(0.23) }, .background = true, .color_fill = .{ .color = look.bg } });
    const tip = at.x + at.w / 2 - x;
    const top = corner(self.bubble.data().borderRectScale());
    top.fill(&.{ .{ tip, -6 }, .{ tip - 7, 1.5 }, .{ tip + 7, 1.5 } }, look.bg);
    top.stroke(&.{ .{ tip - 6.5, 0.5 }, .{ tip, -6 }, .{ tip + 6.5, 0.5 } }, 1, white(0.23), false);
    return true;
}

pub fn plain() dvui.Options {
    return .{ .gravity_y = 0.5, .margin = .{ .x = 6 }, .padding = .{ .x = 13, .y = 5, .w = 13, .h = 5 }, .font = look.font(14) };
}

pub fn button(src: std.lang.SourceLocation, text: []const u8, main_one: bool, opts: dvui.Options) bool {
    return dvui.button(src, text, .{ .draw_focus = false }, plain().override(.{ .style = if (main_one) .highlight else .control }).override(opts));
}
