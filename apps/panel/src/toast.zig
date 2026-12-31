const std = @import("std");
const dvui = @import("dvui");
const hud = @import("tamamo_look");
const tamamo_theme = @import("tamamo_theme");
const main = @import("main.zig");
const notify = @import("notify.zig");

const Color = dvui.Color;
const Rect = dvui.Rect;

pub const width = 400;
pub const above = 32;
const between = 36;
const side = 48;
const inner = width - 2 * side;
const head = 33;
const foot = 15;
const title_h = 27;
const body_h = 24;
const face_h = 44;
const wide_h = 120;
const button_h = 30;
const face_gap = 8;
const wide_gap = 10;
const bar_gap = 10;
const bar_h = 4;
const button_gap = 10;
const open_ms = 620;
const shut_ms = 260;
const glide_ms = 200;
const body_lines = 4;
const most = 2 * notify.max_notes;

const Look = struct { top: Color, low: Color, on: Color, line: Color };
const calm: Look = .{
    .top = .{ .r = 5, .g = 28, .b = 37, .a = 251 },
    .low = .{ .r = 3, .g = 11, .b = 16, .a = 251 },
    .on = hud.accent,
    .line = .{ .r = 196, .g = 230, .b = 238, .a = 140 },
};
const alarm: Look = .{
    .top = .{ .r = 38, .g = 13, .b = 11, .a = 251 },
    .low = .{ .r = 15, .g = 6, .b = 5, .a = 251 },
    .on = .{ .r = 255, .g = 138, .b = 120, .a = 255 },
    .line = .{ .r = 246, .g = 207, .b = 200, .a = 140 },
};

const Line = struct { from: u16 = 0, to: u16 = 0, cut: bool = false };
const Picture = enum { none, face, wide };

const Slot = struct {
    note: notify.Note,
    title: [2]Line = @splat(.{}),
    title_n: usize = 0,
    body: [body_lines]Line = @splat(.{}),
    body_n: usize = 0,
    picture: Picture = .none,
    h: f32 = 0,
    y: f32 = 0,
    from: f32 = 0,
    moved: i128 = 0,
    born: i128 = 0,
    gone: i128 = 0,
};

var slots: [most]*Slot = undefined;
var slot_n: usize = 0;
var spots: [most][4]i32 = undefined;
var spot_n: usize = std.math.maxInt(usize);

pub fn empty() bool {
    return slot_n == 0;
}

pub fn lively() bool {
    const now = main.nowNs();
    for (slots[0..slot_n]) |s| if (moves(s, now)) return true;
    return false;
}

fn moves(s: *const Slot, now: i128) bool {
    return part(now, s.born, open_ms) < 1 or s.gone != 0 or part(now, s.moved, glide_ms) < 1;
}

pub fn opened() void {
    spot_n = std.math.maxInt(usize);
}

fn tall(px: f32) f32 {
    return @round(px * hud.big());
}

fn titleFont() dvui.Font {
    return hud.font(19);
}

fn bodyFont() dvui.Font {
    return hud.font(16);
}

fn fit(font: dvui.Font, text: []const u8, w: f32) usize {
    var end: usize = text.len;
    _ = font.textSizeEx(text, .{ .max_width = w, .end_idx = &end });
    return end;
}

const clingers = [_][]const u8{ "」", "』", "）", "】", "、", "。", "，", "．", "！", "？", "ー", "っ", "ゃ", "ゅ", "ょ", "ッ", "ャ", "ュ", "ョ", ")", ",", ".", "!", "?" };

fn unclung(text: []const u8, at: usize) usize {
    var end = at;
    for (0..3) |_| {
        const clings = for (clingers) |k| {
            if (std.mem.startsWith(u8, text[end..], k)) break true;
        } else false;
        if (!clings) return end;
        var prev = end;
        while (prev > 0) {
            prev -= 1;
            if (text[prev] & 0xc0 != 0x80) break;
        }
        if (prev == 0) return at;
        end = prev;
    }
    return at;
}

fn wrap(font: dvui.Font, text: []const u8, w: f32, out: []Line) usize {
    var i: usize = 0;
    var n: usize = 0;
    while (i < text.len and n < out.len) {
        if (text[i] == '\n' or text[i] == ' ') {
            i += 1;
            continue;
        }
        const rest = text[i..];
        const stop = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
        var end = fit(font, rest[0..stop], w);
        if (end == 0) end = std.unicode.utf8ByteSequenceLength(rest[0]) catch 1;
        if (end < stop and rest[end] < 0x80 and rest[end] != ' ') if (std.mem.findScalarLast(u8, rest[0..end], ' ')) |sp| if (sp > 0) {
            end = sp;
        };
        if (end < stop) end = unclung(rest[0..stop], end);
        const last = n == out.len - 1 and std.mem.trim(u8, rest[end..], " \n").len > 0;
        if (last) end = fit(font, rest[0..stop], w - font.textSize("…").w);
        out[n] = .{ .from = @intCast(i), .to = @intCast(i + end), .cut = last };
        n += 1;
        i += end;
    }
    return n;
}

fn even(font: dvui.Font, text: []const u8, out: []Line) usize {
    const n = wrap(font, text, inner, out);
    if (n < 2 or out[n - 1].cut or std.mem.findScalar(u8, text, '\n') != null) return n;
    var w: f32 = inner;
    while (w > inner * 0.6) {
        w -= 8;
        var tried: [body_lines]Line = undefined;
        if (wrap(font, text, w, tried[0..@min(tried.len, out.len)]) != n or tried[n - 1].cut) break;
        @memcpy(out[0..n], tried[0..n]);
    }
    return n;
}

fn filed(note: *const notify.Note) bool {
    const name = note.icon.get();
    return std.mem.startsWith(u8, name, "/") or std.mem.startsWith(u8, name, "file://");
}

fn sourceOf(note: *const notify.Note) ?dvui.ImageSource {
    if (note.image_w > 0) return .{ .pixelsPMA = .{ .rgba = @ptrCast(@constCast(note.image[0 .. note.image_w * note.image_h * 4])), .width = note.image_w, .height = note.image_h, .invalidation = .always } };
    if (!filed(note)) return null;
    return main.iconSource(main.noteIcon(note.icon.get(), "", "") orelse return null);
}

fn pictureOf(note: *const notify.Note) Picture {
    const size = (sourceOf(note) orelse return .none).size() catch return .none;
    return if (size.w >= 200 and size.w >= size.h * 1.2) .wide else .face;
}

fn measure(s: *Slot) void {
    const n = &s.note;
    s.title_n = even(titleFont(), n.summary.get(), &s.title);
    s.body_n = even(bodyFont(), n.body.get(), &s.body);
    s.picture = pictureOf(n);
    var h: f32 = head + foot;
    h += tall(title_h) * @as(f32, @floatFromInt(s.title_n));
    h += tall(body_h) * @as(f32, @floatFromInt(s.body_n));
    h += switch (s.picture) {
        .none => 0,
        .face => face_h + face_gap,
        .wide => wide_h + wide_gap,
    };
    if (n.value != null) h += bar_gap + bar_h;
    if (n.action_n > 0) h += button_gap + tall(button_h);
    s.h = @ceil(h);
}

fn span(ms: f32) f32 {
    return ms * main.motionMs() / 180 * std.time.ns_per_ms;
}

fn part(now: i128, since: i128, ms: f32) f32 {
    if (!main.moving() or since == 0) return 1;
    return std.math.clamp(@as(f32, @floatFromInt(now - since)) / span(ms), 0, 1);
}

fn yNow(s: *const Slot, now: i128) f32 {
    return s.from + (s.y - s.from) * hud.easeOut(part(now, s.moved, glide_ms));
}

fn stack(now: i128, bottom: bool, room: f32) void {
    var y: f32 = 0;
    var total: f32 = -between;
    for (slots[0..slot_n]) |s| total += s.h + between;
    if (bottom) y = room - total;
    for (slots[0..slot_n]) |s| {
        if (s.y != y or s.moved == 0) {
            s.from = if (s.moved == 0) y else yNow(s, now);
            s.y = y;
            s.moved = now;
        }
        y += s.h + between;
    }
}

fn remove(i: usize) void {
    main.gpa.destroy(slots[i]);
    std.mem.copyForwards(*Slot, slots[i .. slot_n - 1], slots[i + 1 .. slot_n]);
    slot_n -= 1;
}

fn insert(i: usize, s: *Slot) void {
    std.mem.copyBackwards(*Slot, slots[i + 1 .. slot_n + 1], slots[i..slot_n]);
    slots[i] = s;
    slot_n += 1;
}

pub fn sync(notes: []const notify.Note, bottom: bool) void {
    const now = main.nowNs();
    for (slots[0..slot_n]) |s| {
        const here = for (notes) |*n| {
            if (n.id == s.note.id) break n;
        } else null;
        if (here) |n| {
            if (s.gone != 0) s.born = now;
            s.gone = 0;
            s.note = n.*;
            measure(s);
        } else if (s.gone == 0) s.gone = now;
    }
    for (notes) |*n| {
        const known = for (slots[0..slot_n]) |s| {
            if (s.note.id == n.id) break true;
        } else false;
        if (known) continue;
        while (slot_n == most) {
            const old = for (slots[0..slot_n], 0..) |s, i| {
                if (s.gone != 0) break i;
            } else return;
            remove(old);
        }
        const s = main.gpa.create(Slot) catch return;
        s.* = .{ .note = n.*, .born = now };
        measure(s);
        insert(if (bottom) slot_n else 0, s);
    }
}

fn row(rs: dvui.RectScale, y0: f32, y1: f32, stops: [4]f32, top: Color, low: Color) void {
    const cw = dvui.currentWindow();
    var b = dvui.Triangles.Builder.init(cw.lifo(), 8, 18) catch return;
    defer b.deinit(cw.lifo());
    for (stops, 0..) |x, i| {
        const seen: f32 = if (i == 0 or i == 3) 0 else 1;
        for ([_]f32{ y0, y1 }, [_]Color{ top, low }) |y, color| b.appendVertex(.{ .pos = .{ .x = rs.r.x + x * rs.r.w, .y = y }, .col = .fromColor(color.opacity(seen)) });
    }
    for (0..3) |i| {
        const at: dvui.Vertex.Index = @intCast(2 * i);
        b.appendTriangles(&.{ at, at + 1, at + 3, at, at + 3, at + 2 });
    }
    dvui.renderTriangles(b.build_unowned(), null) catch {};
}

const Mark = enum { sound, mute, mic, light, picture, warn, clock, bell, bluetooth, network };

fn markOf(n: *const notify.Note) ?Mark {
    const icon = n.icon.get();
    const has = struct {
        fn has(text: []const u8, what: []const u8) bool {
            return std.mem.startsWith(u8, text, what);
        }
    }.has;
    if (has(icon, "audio-volume-muted")) return .mute;
    if (has(icon, "audio-volume") or std.mem.eql(u8, n.app.get(), "wireplumber")) return .sound;
    if (has(icon, "microphone")) return .mic;
    if (has(icon, "video-display-brightness")) return .light;
    if (std.mem.find(u8, icon, "bluetooth") != null) return .bluetooth;
    if (has(icon, "network-")) return .network;
    if (has(icon, "alarm")) return .clock;
    if (has(icon, "dialog-error") or has(icon, "dialog-warning")) return .warn;
    if (filed(n) and std.mem.eql(u8, n.app.get(), "Tamamo")) return .picture;
    return null;
}

fn mark(p: hud.Pen, which: Mark, size: f32, color: Color) void {
    const g = p.moved(-size / 2, -size / 2).scaled(size / 24);
    const w = 1.8;
    const deg = std.math.degreesToRadians;
    switch (which) {
        .sound, .mute => {
            g.stroke(&.{ .{ 4, 9 }, .{ 4, 15 }, .{ 8, 15 }, .{ 13, 19 }, .{ 13, 5 }, .{ 8, 9 } }, w, color, true);
            if (which == .sound) {
                g.arc(13.35, 12, 4, deg(-48.6), deg(48.6), w, color);
                g.arc(12.7, 12, 8, deg(-43.4), deg(43.4), w, color);
            } else for ([_]f32{ 1, -1 }) |k| g.stroke(&.{ .{ 16, 12 - 2.8 * k }, .{ 21.6, 12 + 2.8 * k } }, w, color, false);
        },
        .mic => {
            g.arc(12, 7, 3, std.math.pi, std.math.tau, w, color);
            g.arc(12, 11, 3, 0, std.math.pi, w, color);
            g.stroke(&.{ .{ 9, 7 }, .{ 9, 11 } }, w, color, false);
            g.stroke(&.{ .{ 15, 7 }, .{ 15, 11 } }, w, color, false);
            g.arc(12, 11, 6.5, 0, std.math.pi, w, color);
            g.stroke(&.{ .{ 12, 17.5 }, .{ 12, 21 } }, w, color, false);
        },
        .light => {
            g.arc(12, 12, 4, 0, std.math.tau, w, color);
            for (0..8) |i| {
                const a = std.math.tau * @as(f32, @floatFromInt(i)) / 8;
                g.stroke(&.{ .{ 12 + 7 * @cos(a), 12 + 7 * @sin(a) }, .{ 12 + 9.5 * @cos(a), 12 + 9.5 * @sin(a) } }, w, color, false);
            }
        },
        .picture => {
            g.stroke(&.{ .{ 4, 7 }, .{ 7, 7 }, .{ 9, 5 }, .{ 15, 5 }, .{ 17, 7 }, .{ 20, 7 }, .{ 20, 19 }, .{ 4, 19 } }, w, color, true);
            g.arc(12, 13, 3.5, 0, std.math.tau, w, color);
        },
        .warn => {
            g.stroke(&.{ .{ 12, 4 }, .{ 3, 20 }, .{ 21, 20 } }, w, color, true);
            g.stroke(&.{ .{ 12, 10 }, .{ 12, 14.5 } }, w, color, false);
            g.dot(12, 17.3, 1.1, color);
        },
        .clock => {
            g.arc(12, 12, 8.5, 0, std.math.tau, w, color);
            g.stroke(&.{ .{ 12, 7 }, .{ 12, 12 }, .{ 15.5, 14 } }, w, color, false);
        },
        .bell => hud.icon(p, .notes, size, color),
        .bluetooth => hud.icon(p, .bluetooth, size, color),
        .network => hud.icon(p, .network, size, color),
    }
}

fn gem(p: hud.Pen, s: *const Slot, look: Look, k: f32) void {
    if (k <= 0) return;
    const q = p.scaled(k);
    const back = solid: {
        var c = look.top;
        c.a = 255;
        break :solid c;
    };
    q.diamond(0, 0, 28.3, (Color{ .r = 255, .g = 255, .b = 255, .a = 255 }).opacity(0.19));
    q.diamond(0, 0, 26.9, back);
    q.diamond(0, 0, 22.6, look.on);
    q.diamond(0, 0, 21.2, back);
    const n = &s.note;
    if (markOf(n)) |m| return mark(q, m, 18, look.on);
    if (main.noteIcon(if (filed(n)) "" else n.icon.get(), n.desktop.get(), n.app.get())) |ic| {
        const size = 20 * q.s;
        dvui.renderImage(main.iconSource(ic), .{ .r = .{ .x = q.x - size / 2, .y = q.y - size / 2, .w = size, .h = size }, .s = q.s }, .{}) catch {};
    } else mark(q, .bell, 17, look.on);
}

fn centered(rs: dvui.RectScale, y: f32, line_h: f32, font: dvui.Font, text: []const u8, l: Line, color: Color) void {
    const a = dvui.currentWindow().arena();
    const shown = std.fmt.allocPrint(a, "{s}{s}", .{ text[l.from..l.to], if (l.cut) "…" else "" }) catch return;
    const size = font.textSize(shown);
    const x = @round(rs.r.x + rs.r.w / 2 - size.w * rs.s / 2);
    const top = @round(rs.r.y + (y + (line_h - size.h) / 2) * rs.s);
    dvui.renderText(.{ .font = font, .text = shown, .rs = .{ .r = .{ .x = x, .y = top, .w = size.w * rs.s + 2, .h = size.h * rs.s }, .s = rs.s }, .color = color }) catch {};
}

fn drawPicture(rs: dvui.RectScale, s: *const Slot, y: f32) void {
    const source = sourceOf(&s.note) orelse return;
    const size = source.size() catch return;
    const box: dvui.Size = if (s.picture == .wide) .{ .w = inner, .h = wide_h } else .all(face_h);
    var uv: Rect = .{ .w = 1, .h = 1 };
    const want = box.w / box.h;
    const have = size.w / size.h;
    if (have > want) {
        uv.w = want / have;
        uv.x = (1 - uv.w) / 2;
    } else {
        uv.h = have / want;
        uv.y = (1 - uv.h) / 2;
    }
    const at: dvui.Rect.Physical = .{ .x = rs.r.x + (width - box.w) / 2 * rs.s, .y = rs.r.y + y * rs.s, .w = box.w * rs.s, .h = box.h * rs.s };
    dvui.renderImage(source, .{ .r = at, .s = rs.s }, .{ .uv = uv, .corners = .all(if (s.picture == .wide) 0 else face_h / 2) }) catch {};
}

fn plate(src: std.lang.SourceLocation, idx: usize, name: []const u8, r: Rect) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(src, .{ .draw_focus = false }, .{ .id_extra = idx, .rect = r, .padding = .{}, .margin = .{}, .border = .{}, .background = false, .label = .{ .text = name } });
    defer bw.deinit();
    bw.processEvents();
    const on = hud.aimed(&bw);
    const rs = bw.data().rectScale();
    rs.r.fill(.round(4 * rs.s), .{ .color = .{ .color = if (on) hud.plate else (Color{ .r = 255, .g = 255, .b = 255, .a = 18 }) }, .fade = 1 });
    var l: [1]Line = undefined;
    const font = hud.font(15);
    if (wrap(font, name, r.w - 12, &l) > 0) {
        centered(rs, 0, r.h, font, name, l[0], if (on) hud.plate_ink else hud.ink);
    }
    return bw.clicked();
}

fn cross(rs: dvui.RectScale, r: Rect) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .rect = r, .padding = .{}, .margin = .{}, .border = .{}, .background = false, .label = .{ .text = "閉じる" } });
    defer bw.deinit();
    bw.processEvents();
    const p = (hud.Pen{ .x = rs.r.x, .y = rs.r.y, .s = rs.s }).moved(r.x + r.w / 2, r.y + r.h / 2);
    const color = if (hud.aimed(&bw)) hud.ink else hud.dim;
    for ([_]f32{ 1, -1 }) |k| p.stroke(&.{ .{ -4.5, -4.5 * k }, .{ 4.5, 4.5 * k } }, 1.4, color, false);
    return bw.clicked();
}

fn draw(cc: *notify.Center, s: *Slot, now: i128) void {
    const n = &s.note;
    const look = if (n.critical) alarm else calm;
    const y = yNow(s, now) + above;
    var box = dvui.box(@src(), .{}, .{ .id_extra = n.id, .rect = .{ .x = 0, .y = y, .w = width, .h = s.h } });
    defer box.deinit();
    var rs = box.data().rectScale();
    const bottom = @round(rs.r.y + rs.r.h);
    rs.r.y = @round(rs.r.y);
    rs.r.h = bottom - rs.r.y;
    const hair = @max(1, @round(rs.s));
    const open = part(now, s.born, open_ms);
    const shut = if (s.gone == 0) 0 else part(now, s.gone, shut_ms);
    const spread = if (s.gone == 0) hud.easeOut(open / 0.45) else 1 - hud.easeOut((shut - 0.55) / 0.45);
    const fall = if (s.gone == 0) hud.easeOut((open - 0.45) / 0.55) else 1 - 0.96 * hud.easeOut(shut / 0.55);
    if (moves(s, now)) dvui.refresh(null, @src(), null);

    const before = dvui.clipGet();
    defer dvui.clipSet(before);
    const extra = above * rs.s;
    const seen_h = @max(hair, rs.r.h * fall);
    const seen_y = if (s.gone == 0) rs.r.y else rs.r.y + (rs.r.h - seen_h) / 2;
    const lift: f32 = if (fall > 0 and s.gone == 0 or fall >= 1) extra else 0;
    _ = dvui.clip(.{ .x = rs.r.x + rs.r.w / 2 * (1 - spread), .y = seen_y - lift, .w = rs.r.w * spread, .h = seen_h + lift });

    row(rs, rs.r.y, rs.r.y + rs.r.h, .{ 0, 0.12, 0.88, 1 }, look.top, look.low);
    row(rs, rs.r.y, rs.r.y + hair, .{ 0, 0.22, 0.78, 1 }, look.line, look.line);
    row(rs, rs.r.y + rs.r.h - hair, rs.r.y + rs.r.h, .{ 0, 0.22, 0.78, 1 }, look.line, look.line);

    const pop = std.math.clamp((open - 0.48) / 0.52, 0, 1);
    const pen: hud.Pen = .{ .x = rs.r.x + rs.r.w / 2, .y = rs.r.y + hair / 2, .s = rs.s };
    if (s.gone == 0) gem(pen, s, look, if (pop < 0.7) 1.12 * hud.easeOut(pop / 0.7) else 1.12 - 0.12 * (pop - 0.7) / 0.3);

    const alpha = dvui.alpha(hud.easeOut((open - 0.52) / 0.48));
    defer dvui.alphaSet(alpha);
    var at: f32 = head;
    for (s.title[0..s.title_n]) |l| {
        centered(rs, at, tall(title_h), titleFont(), n.summary.get(), l, hud.ink);
        at += tall(title_h);
    }
    for (s.body[0..s.body_n]) |l| {
        centered(rs, at, tall(body_h), bodyFont(), n.body.get(), l, .{ .r = 213, .g = 214, .b = 216, .a = 255 });
        at += tall(body_h);
    }
    if (s.picture != .none) {
        const gap: f32 = if (s.picture == .wide) wide_gap else face_gap;
        drawPicture(rs, s, at + gap);
        at += gap + @as(f32, if (s.picture == .wide) wide_h else face_h);
    }
    if (n.value) |v| {
        const p = (hud.Pen{ .x = rs.r.x, .y = rs.r.y, .s = rs.s }).moved(side, at + bar_gap);
        const bar: dvui.Rect.Physical = .{ .x = p.x, .y = @round(p.y), .w = inner * rs.s, .h = @round(bar_h * rs.s) };
        bar.fill(.all(0), .{ .color = .{ .color = .{ .r = 255, .g = 255, .b = 255, .a = 36 } }, .fade = 0 });
        var filled = bar;
        filled.w = @round(bar.w * @as(f32, @floatFromInt(v)) / 100);
        if (v > 0) filled.fill(.all(0), .{ .color = .{ .color = look.on }, .fade = 0 });
        at += bar_gap + bar_h;
    }
    if (s.gone != 0) return;
    if (n.action_n > 0) {
        const count: f32 = @floatFromInt(n.action_n);
        const w = (inner - 8 * (count - 1)) / count;
        for (n.actions[0..n.action_n], 0..) |a, i| {
            if (plate(@src(), i, a.label.get(), .{ .x = side + (w + 8) * @as(f32, @floatFromInt(i)), .y = at + button_gap, .w = w, .h = tall(button_h) })) cc.invoke(n.id, a.key.get());
        }
    }
    if (box.data().borderRectScale().r.contains(dvui.currentWindow().mouse_pt) and main.notes_inside) {
        if (cross(rs, .{ .x = width - side - 14, .y = 6, .w = 24, .h = 24 })) cc.close(n.id, .dismissed);
    }
    if (dvui.clicked(box.data(), .{})) {
        if (n.clickable) cc.invoke(n.id, "default") else cc.close(n.id, .dismissed);
    }
}

pub fn frame(cc: *notify.Center, bottom: bool, room: f32) ?[]const [4]i32 {
    const now = main.nowNs();
    var i: usize = 0;
    while (i < slot_n) {
        if (slots[i].gone != 0 and part(now, slots[i].gone, shut_ms) >= 1) remove(i) else i += 1;
    }
    stack(now, bottom, room - above);
    var all = dvui.overlay(@src(), .{ .expand = .both });
    defer all.deinit();
    for (slots[0..slot_n]) |s| draw(cc, s, now);
    var fresh: [most][4]i32 = undefined;
    var n: usize = 0;
    for (slots[0..slot_n]) |s| if (s.gone == 0) {
        fresh[n] = .{ 0, @round(s.y + above), width, @round(s.h) };
        n += 1;
    };
    if (n == spot_n and std.mem.eql([4]i32, fresh[0..n], spots[0..n])) return null;
    spots = fresh;
    spot_n = n;
    return spots[0..n];
}

test "a line never starts with a closing mark" {
    const text = "あい」う";
    try std.testing.expectEqual(3, unclung(text, 6));
    try std.testing.expectEqual(9, unclung(text, 9));
    try std.testing.expectEqual(3, unclung("あ」い", 3));
}

test "the mark follows what the sender says" {
    var n: notify.Note = .{};
    try std.testing.expectEqual(null, markOf(&n));
    n.app.set("wireplumber");
    try std.testing.expectEqual(Mark.sound, markOf(&n).?);
    n.icon.set("audio-volume-muted");
    try std.testing.expectEqual(Mark.mute, markOf(&n).?);
    n.icon.set("/home/a/b.png");
    try std.testing.expectEqual(null, markOf(&.{ .icon = n.icon }));
    n.app.set("Tamamo");
    try std.testing.expectEqual(Mark.picture, markOf(&n).?);
}
