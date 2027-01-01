const std = @import("std");
const dvui = @import("dvui");
const look = @import("tamamo_look");
const config = @import("tamamo_panel");
const desktop = @import("tamamo_desktop");
const icons = @import("tamamo_icons");
const pins = @import("tamamo_pins");
const arrange = @import("arrange.zig");
const ui = @import("ui.zig");
const plates = config.plates;
const Part = plates.Part;
const c = dvui.backend.c;

var board: arrange.Board = .{};
var changed_once = false;
var kept: plates.Set = .{};
var finder: icons.Finder = undefined;
var apps: []pins.Pin = &.{};
var ready = false;

pub fn open(gpa: std.mem.Allocator, s: config.Settings) void {
    if (!ready) {
        finder = .init(gpa, dvui.io);
        ready = true;
    }
    apps = pins.load(gpa, dvui.io, finder.home, s.pins);
    s.arrangement(&kept);
    const before = board;
    board.read(&kept);
    board.keepChoice(&before);
    changed_once = s.panels != null;
}

pub fn follow(gpa: std.mem.Allocator, s: config.Settings) void {
    const ids = s.pins orelse return;
    var at: usize = 0;
    for (ids) |id| {
        if (at < apps.len and std.mem.eql(u8, apps[at].id, id)) at += 1 else break;
    } else if (at == apps.len) return;
    gpa.free(apps);
    apps = pins.load(gpa, dvui.io, finder.home, ids);
}

pub fn reset(s: config.Settings) void {
    s.arrangement(&kept);
    board.read(&kept);
    changed_once = false;
}

pub fn store(out: *config.Settings) void {
    if (!changed_once) return;
    board.write(&kept);
    out.panels = kept.all();
    out.launcher = board.has(.launcher);
    out.tray = board.has(.tray);
    out.arrange = board.has(.arrange);
    out.clock = board.has(.clock);
}

fn name(part: Part) []const u8 {
    return switch (part) {
        .launcher => "起動",
        .apps => "アプリ",
        .tray => "トレイ",
        .arrange => "並べ方",
        .notes => "通知",
        .clock => "時計",
        .date => "日付",
        .space => "空き",
    };
}

fn screenLength(s: config.Settings) i32 {
    var count: c_int = 0;
    const ids = c.SDL_GetDisplays(&count) orelse return 1080;
    defer c.SDL_free(ids);
    const first = desktop.screens.mainDisplay(c, desktop.screens.load(dvui.currentWindow().arena(), dvui.io).main);
    var out: i32 = std.math.maxInt(i32);
    for (ids[0..@intCast(count)]) |id| {
        if (s.screens == .primary and id != first) continue;
        var r: c.SDL_Rect = undefined;
        if (c.SDL_GetDisplayBounds(id, &r)) out = @min(out, if (s.vertical()) r.h else r.w);
    }
    return if (out == std.math.maxInt(i32)) 1080 else out;
}

const Rect = dvui.Rect.Physical;
const Seen = struct { r: Rect, plate: usize, item: ?usize };
const Chip = struct { r: Rect, part: Part };
var seen: [plates.most_plates * 5]Seen = undefined;
var seen_n: usize = 0;
var chips: [9]Chip = undefined;
var chip_n: usize = 0;
var stage: struct { r: Rect = .{}, u: f32 = 1, up: bool = true, lead: f32 = 0 } = .{};
var hand: ?struct { from: arrange.From, tap: [2]?usize, start: dvui.Point.Physical, at: dvui.Point.Physical, on: bool = false } = null;

fn plan(room: arrange.Room) plates.Layout {
    var set: plates.Set = .{};
    var all = board;
    if (changed_once) all.fit(room);
    all.write(&set);
    set.shorten(room.total, room.gap, room.least);
    return plates.lay(set.all(), room.total, room.gap, room.least);
}

fn partOf(from: arrange.From) ?Part {
    return switch (from) {
        .chip => |p| p,
        .item => |x| board.list[x[0]].parts[x[1]].part,
        .plate => |i| if (board.list[i].n == 1) board.list[i].parts[0].part else null,
    };
}

fn aim(p: dvui.Point.Physical, from: arrange.From, room: arrange.Room) arrange.To {
    const near = 30 * dvui.windowNaturalScale();
    if (!stage.r.outsetAll(near).contains(p)) return .out;
    const at = (if (stage.up) p.y - stage.r.y else p.x - stage.r.x) / stage.u - stage.lead;
    const now = plan(room);
    const spots = now.plates[0..now.n];
    if (partOf(from) != null) for (spots, 0..) |s, i| {
        if (board.list[i].blank() or (from == .plate and from.plate == i)) continue;
        if (at < s.at + 0.12 or at > s.at + s.length - 0.12) continue;
        var k: usize = 0;
        for (s.parts[0..s.n], 0..) |b, j| if (at - s.at > b.at + b.length / 2) {
            k = j + 1;
        };
        return .{ .into = .{ i, k } };
    };
    for (spots, 0..) |s, i| if (at < s.at + s.length / 2) return .{ .at = i };
    return .{ .at = spots.len };
}

fn events(owner: *dvui.WidgetData, room: arrange.Room) bool {
    var changed = false;
    for (dvui.events()) |*e| {
        if (e.evt != .mouse) continue;
        const m = e.evt.mouse;
        if (m.action == .press and m.button.pointer()) {
            if (!dvui.eventMatchSimple(e, owner)) continue;
            hand = null;
            for (chips[0..chip_n]) |x| if (x.r.contains(m.p)) {
                hand = .{ .from = .{ .chip = x.part }, .tap = .{ null, null }, .start = m.p, .at = m.p };
            };
            var k = seen_n;
            while (hand == null and k > 0) {
                k -= 1;
                const x = seen[k];
                if (!x.r.contains(m.p) or x.plate >= board.n) continue;
                const many = board.list[x.plate].n > 1;
                hand = .{ .from = if (many and x.item != null) .{ .item = .{ x.plate, x.item.? } } else .{ .plate = x.plate }, .tap = .{ x.plate, x.item }, .start = m.p, .at = m.p };
            }
            if (hand == null) continue;
            dvui.captureMouse(owner, e.num);
            e.handle(@src(), owner);
            continue;
        }
        const h = if (hand) |*x| x else continue;
        if (!dvui.captured(owner.id)) {
            hand = null;
            continue;
        }
        if (m.action == .motion) {
            h.at = m.p;
            const far = 6 * dvui.windowNaturalScale();
            if (@abs(m.p.x - h.start.x) + @abs(m.p.y - h.start.y) > far) h.on = true;
            e.handle(@src(), owner);
        } else if (m.action == .release and m.button.pointer()) {
            e.handle(@src(), owner);
            dvui.captureMouse(null, e.num);
            const done = h.*;
            hand = null;
            if (!done.on) {
                if (done.tap[0]) |i| {
                    board.plate = i;
                    board.item = done.tap[1];
                }
            } else if (board.drop(done.from, aim(m.p, done.from, room), room)) changed = true;
        }
        dvui.refresh(null, @src(), owner.id);
    }
    return changed;
}

fn image(id: []const u8, fallback: []const u8, px: f32) bool {
    const ic = finder.find(id, fallback) orelse return false;
    const size: dvui.Size = .all(px);
    _ = dvui.image(@src(), .{ .source = switch (ic) {
        .image => |bytes| .{ .imageFile = .{ .bytes = bytes, .name = "icon" } },
        .pixels => |p| .{ .pixelsPMA = .{ .rgba = @ptrCast(p.rgba), .width = p.width, .height = p.height, .invalidation = .bytes } },
    }, .shrink = .ratio }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .min_size_content = size, .max_size_content = .size(size) });
    return true;
}

fn words(text: []const u8, u: f32, color: dvui.Color) void {
    dvui.labelNoFmt(@src(), text, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{}, .font = look.font(@max(8.5, u * 0.29)), .color_text = .{ .color = color } });
}

extern "c" fn time(t: ?*i64) i64;
extern "c" fn localtime_r(t: *const i64, out: *[14]c_int) ?*anyopaque;

fn picture(part: Part, rs: dvui.RectScale, u: f32, s: config.Settings) void {
    const p = look.Pen.middle(rs).scaled(u / 48);
    var buf: [16]u8 = undefined;
    switch (part) {
        .space => {},
        .launcher => if (!image("start-here-kde", "start-here", u / 2)) words("≡", u, look.ink),
        .apps => if (apps.len == 0 or !image(apps[0].icon, apps[0].id, u / 2)) words("A", u, look.ink),
        .tray => words("JA", u, look.accent),
        .notes => dvui.icon(@src(), "通知", dvui.entypo.bell, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{}, .min_size_content = .all(u / 3), .color_text = .{ .color = look.ink } }),
        .arrange => for ([_][4]f32{ .{ -9, -7, 10, 14 }, .{ 3, -7, 6, 6 }, .{ 3, 1, 6, 6 } }) |r| {
            p.fill(&.{ .{ r[0], r[1] }, .{ r[0], r[1] + r[3] }, .{ r[0] + r[2], r[1] + r[3] }, .{ r[0] + r[2], r[1] } }, look.ink);
        },
        .clock, .date => {
            var now = time(null);
            var tm: [14]c_int = undefined;
            if (localtime_r(&now, &tm) == null) return;
            const text = if (part == .clock) std.fmt.bufPrint(&buf, "{d:0>2}:{d:0>2}", .{ @as(u32, @intCast(tm[2])), @as(u32, @intCast(tm[1])) }) else std.fmt.bufPrint(&buf, "{d}/{d}", .{ @as(u32, @intCast(tm[4] + 1)), @as(u32, @intCast(tm[3])) });
            words(text catch "", u * @min(1, @as(f32, @floatFromInt(s.clock_size)) / 13), look.ink);
        },
    }
}

fn dashes(r: Rect, s: f32, color: dvui.Color) void {
    const p: look.Pen = .{ .x = r.x, .y = r.y, .s = s };
    const w = r.w / s;
    const h = r.h / s;
    for ([_][4]f32{ .{ 0, 0, w, 0 }, .{ w, 0, w, h }, .{ 0, h, w, h }, .{ 0, 0, 0, h } }) |l| {
        const long = @max(l[2] - l[0], l[3] - l[1]);
        if (long <= 0) continue;
        const dx = (l[2] - l[0]) / long;
        const dy = (l[3] - l[1]) / long;
        var x: f32 = 0;
        while (x < long) : (x += 6) {
            const to = @min(long, x + 3);
            p.stroke(&.{ .{ l[0] + dx * x, l[1] + dy * x }, .{ l[0] + dx * to, l[1] + dy * to } }, 1, color, false);
        }
    }
}

fn firstChar(text: []const u8) []const u8 {
    if (text.len == 0) return text;
    return text[0..@min(text.len, std.unicode.utf8ByteSequenceLength(text[0]) catch 1)];
}

fn appsIn(length: f32, u: f32, s: config.Settings) void {
    const up = s.vertical();
    const room: usize = @intFromFloat(@max(1, length + plates.slack));
    const all = apps.len <= room;
    const n = if (all) apps.len else room - 1;
    const cells = n + @as(usize, if (all) 0 else 1);
    const lead = if (s.apps_from == .middle) @max(0, (length - @as(f32, @floatFromInt(cells))) / 2) else 0;
    for (0..cells) |i| {
        const x = u * (lead + @as(f32, @floatFromInt(i)));
        var box = dvui.overlay(@src(), .{ .id_extra = i, .rect = if (up) .{ .y = x, .w = u, .h = u } else .{ .x = x, .w = u, .h = u } });
        defer box.deinit();
        if (i < n) {
            if (!image(apps[i].icon, apps[i].id, u / 2)) words(firstChar(apps[i].name), u, look.ink);
        } else look.Pen.middle(box.data().contentRectScale()).scaled(u / 48).stroke(&look.more(s.side), 2, look.ink, false);
    }
}

const wide_stage = 72;

fn drawStage(s: config.Settings, room: arrange.Room) void {
    const up = s.vertical();
    const scale = dvui.windowNaturalScale();
    const span: f32 = if (up) std.math.clamp(dvui.windowRect().h - 130, 380, 675) else dvui.parentGet().data().contentRect().w;
    const lead = 1.0 / 6.0;
    const u = @min(36, span / (room.total + 2 * lead));
    const long = u * (room.total + 2 * lead);
    const size: dvui.Size = if (up) .{ .w = wide_stage, .h = long } else .{ .w = long, .h = wide_stage };
    var box = dvui.overlay(@src(), .{ .min_size_content = size, .max_size_content = .size(size), .background = true, .color_fill = .{ .color = .{ .r = 0x0b, .g = 0x2a, .b = 0x37 } }, .border = .all(1), .color_border = .{ .color = look.line }, .corners = .all(4), .margin = if (up) .{ .w = 32 } else .{ .h = 18 } });
    defer box.deinit();
    const rs = box.data().contentRectScale();
    stage = .{ .r = rs.r, .u = u * scale, .up = up, .lead = lead };
    const side = (wide_stage - u) / 2;
    const now = plan(room);
    const target: ?arrange.To = if (hand) |h| if (h.on) aim(h.at, h.from, room) else null else null;
    seen_n = 0;
    for (now.plates[0..now.n], 0..) |spot, i| {
        const p = &board.list[i];
        const at = (spot.at + lead) * u;
        const r: dvui.Rect = if (up) .{ .x = side, .y = at, .w = u, .h = spot.length * u } else .{ .x = at, .y = side, .w = spot.length * u, .h = u };
        const into = if (target) |x| x == .into and x.into[0] == i else false;
        var plate = dvui.overlay(@src(), .{ .id_extra = i, .rect = r, .background = !p.blank(), .color_fill = .{ .color = if (into) .{ .r = 0x1d, .g = 0x35, .b = 0x50 } else look.bg }, .corners = .all(@min(u * 0.21, @min(r.w, r.h) / 2)) });
        defer plate.deinit();
        const pr = plate.data().contentRectScale();
        if (seen_n < seen.len) {
            seen[seen_n] = .{ .r = pr.r, .plate = i, .item = null };
            seen_n += 1;
        }
        if (p.blank()) dashes(pr.r, scale, look.off);
        for (p.parts[0..p.n], spot.parts[0..p.n], 0..) |it, in, j| {
            const x = in.at * u;
            const l = in.length * u;
            var here = dvui.overlay(@src(), .{ .id_extra = j, .rect = if (up) .{ .y = x, .w = u, .h = l } else .{ .x = x, .w = l, .h = u } });
            defer here.deinit();
            const hr = here.data().contentRectScale();
            if (seen_n < seen.len) {
                seen[seen_n] = .{ .r = hr.r, .plate = i, .item = j };
                seen_n += 1;
            }
            if (board.plate == i and board.item == j) {
                const old = dvui.clip(hr.r);
                defer dvui.clipSet(old);
                pr.r.fill(.round(@min(u * 0.21 * scale, @min(pr.r.w, pr.r.h) / 2)), .{ .color = .{ .color = look.accent.opacity(0.16) } });
            }
            if (it.part == .space) dashes(hr.r.insetAll(2 * scale), scale, look.off);
            if (it.part == .apps) appsIn(in.length, u, s) else picture(it.part, hr, u, s);
        }
        if (board.plate == i) {
            const out = pr.r.outsetAll(3 * scale);
            out.stroke(.round(@min(u * 0.21 * scale, @min(pr.r.w, pr.r.h) / 2) + 3 * scale), .{ .thickness = 2 * scale, .color = .{ .color = look.accent } });
        }
    }
    const to = target orelse return;
    const line: f32 = switch (to) {
        .out => return,
        .into => |x| blk: {
            const spot = now.plates[x[0]];
            break :blk spot.at + if (x[1] < spot.n) spot.parts[x[1]].at else spot.parts[spot.n - 1].at + spot.parts[spot.n - 1].length;
        },
        .at => |i| if (i < now.n) now.plates[i].at - room.gap / 2 else if (now.n > 0) now.plates[now.n - 1].at + now.plates[now.n - 1].length + room.gap / 2 else 0,
    };
    const y = (line + lead) * u * scale;
    const trim = if (to == .into) side * scale else 4 * scale;
    const w = (wide_stage * scale) - 2 * trim;
    (if (up) Rect{ .x = rs.r.x + trim, .y = rs.r.y + y - 1.5 * scale, .w = w, .h = 3 * scale } else Rect{ .x = rs.r.x + y - 1.5 * scale, .y = rs.r.y + trim, .w = 3 * scale, .h = w }).fill(.square, .{ .color = .{ .color = look.accent } });
}

fn controls(what: []const u8, idx: usize, fill: bool, length: f32, only: bool, range: [2]f32, hint: []const u8, above: f32) struct { flip: bool, length: ?f32 } {
    look.kit.section(what, idx, above);
    var on = fill;
    const flip = ui.check("いっぱいに広げる", idx + 1, &on);
    const moved = ui.notches(if (fill) "広げる割合" else if (stage.up) "高さ" else "長さ", idx + 2, &plates.stops, if (fill) @max(1, length) else length, range, !(fill and only));
    ui.note(if (fill and only) "広げるものが1つだけなので、余りを全部使います。" else if (fill) "広げるものどうしで、この割合で余りを分けます。" else hint, idx + 3);
    return .{ .flip = flip, .length = moved };
}

fn onlyFill(part: bool) bool {
    var n: usize = 0;
    if (part) {
        const p = board.chosen() orelse return false;
        for (p.parts[0..p.n]) |it| {
            if (it.fill) n += 1;
        }
    } else for (board.list[0..board.n]) |*p| {
        if (p.fill) n += 1;
    }
    return n == 1;
}

fn drawChips(s: config.Settings) void {
    const parts = [_]Part{ .launcher, .apps, .tray, .arrange, .notes, .clock, .date, .space };
    const w = 92;
    const h = 60;
    const gap = 8;
    const wide = dvui.parentGet().data().contentRect().w;
    const cols: usize = @intFromFloat(@max(1, @floor((wide + gap) / (w + gap))));
    var n: usize = 0;
    for (parts) |p| if (p == .space or !board.has(p)) {
        n += 1;
    };
    const rows = (n + cols - 1) / cols;
    var box = dvui.overlay(@src(), .{ .margin = .{ .y = 10 }, .expand = .horizontal, .min_size_content = .{ .h = @as(f32, @floatFromInt(rows)) * (h + gap) - gap } });
    defer box.deinit();
    chip_n = 0;
    for (parts) |p| {
        if (p != .space and board.has(p)) continue;
        const at: dvui.Rect = .{ .x = @as(f32, @floatFromInt(chip_n % cols)) * (w + gap), .y = @as(f32, @floatFromInt(chip_n / cols)) * (h + gap), .w = w, .h = h };
        var chip = dvui.overlay(@src(), .{ .id_extra = chip_n, .rect = at, .corners = .all(6), .border = if (p == .space) .{} else .all(1), .color_border = .{ .color = look.line } });
        defer chip.deinit();
        const rs = chip.data().contentRectScale();
        if (p == .space) dashes(rs.r.insetAll(rs.s), rs.s, look.off);
        {
            var top = dvui.overlay(@src(), .{ .rect = .{ .y = 4, .w = w, .h = 30 } });
            defer top.deinit();
            picture(p, top.data().contentRectScale(), 40, s);
        }
        dvui.labelNoFmt(@src(), name(p), .{}, .{ .gravity_x = 0.5, .gravity_y = 1, .padding = .{ .h = 5 }, .font = look.font(13), .color_text = .{ .color = look.dim } });
        chips[chip_n] = .{ .r = chip.data().borderRectScale().r, .part = p };
        chip_n += 1;
    }
}

fn follows(s: config.Settings) void {
    const at = .{ board.plate, board.item };
    s.arrangement(&kept);
    board.read(&kept);
    board.plate = at[0];
    board.item = at[1];
}

pub fn frame(s: config.Settings) bool {
    const room: arrange.Room = .{ .total = s.units(screenLength(s)), .gap = s.gap(), .least = s.least() };
    var changed = false;
    if (!changed_once) follows(s);
    const up = s.vertical();
    var all = dvui.box(@src(), .{ .dir = if (up) .horizontal else .vertical }, .{ .expand = .horizontal });
    defer all.deinit();
    if (events(all.data(), room)) changed = true;
    drawStage(s, room);
    {
        var right = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
        defer right.deinit();
        var above: f32 = 0;
        if (board.chosen()) |p| {
            const got = controls(if (p.blank()) "空き" else "パネル", 100, p.fill, board.shown(room), onlyFill(false), board.plateRange(room), if (up) "パネルの横幅の何倍か、です。" else "パネルの太さの何倍か、です。", 0);
            if (got.flip and board.fillPlate(room)) changed = true;
            if (got.length) |l| if (board.setPlate(l, room)) {
                changed = true;
            };
            above = 16;
        }
        if (board.chosenItem()) |it| {
            var buf: [64]u8 = undefined;
            const got = controls(std.fmt.bufPrint(&buf, "部品: {s}", .{name(it.part)}) catch "", 110, it.fill, it.length, onlyFill(true), board.itemRange(room), if (up) "パネルに入り切らなくなったら、パネルも一緒に高くなります。" else "パネルに入り切らなくなったら、パネルも一緒に長くなります。", above);
            if (got.flip and board.fillItem(room)) changed = true;
            if (got.length) |l| if (board.setItem(l, room)) {
                changed = true;
            };
            above = 16;
        }
        look.kit.section("使っていない部品", 120, above);
        drawChips(s);
    }
    if (hand) |h| if (h.on) {
        const u = 40 * dvui.windowNaturalScale();
        const r: Rect = .{ .x = h.at.x - u / 2, .y = h.at.y - u / 2, .w = u, .h = u };
        const at = all.data().contentRectScale().rectFromPhysical(r);
        var ghost = dvui.overlay(@src(), .{ .rect = at, .background = true, .color_fill = .{ .color = look.bg }, .border = .all(1), .color_border = .{ .color = look.accent }, .corners = .all(8) });
        defer ghost.deinit();
        const part = partOf(h.from);
        if (part == null) words("パネル", 40, look.dim) else if (part == .space) words("空き", 40, look.dim) else picture(part.?, ghost.data().contentRectScale(), 40, s);
    };
    if (changed) {
        changed_once = true;
        dvui.refresh(null, @src(), null);
    }
    return changed;
}
