const std = @import("std");
const dvui = @import("dvui");
const layer = @import("tamamo_wl");
const hud = @import("tamamo_look");
const pins = @import("tamamo_pins");
const shelf = @import("tamamo_shelf");
const config = @import("tamamo_config");
const patch = @import("tamamo_patch");
const art = @import("tamamo_orbit");
const preview = @import("preview.zig");
const media = @import("media.zig");
const main = @import("main.zig");

const sdl = dvui.backend.c;
const Rect = dvui.Rect;
const Color = dvui.Color;
const Spot = hud.Spot;

const row_h = 74;
const rows = 3;
const body_h = 226;
const icon_y = 25;
const label_y = 54;
const line_h = 31;
const left_w = 290;
const shot_h = 60;
const shot_w = 112;
const shot_gap = 12;
const name_h = 25;
const icon = 36;
const plate_w = 31;
const plate_h = 26.5;
const board_h = 210;
const board_tip = 46;
const bend = 80;
const veil = Color{ .r = 7, .g = 10, .b = 15 };

const Sel = union(enum) { none, item: usize, inner: usize, win: usize, act: usize };
const Sheet = enum { none, power, leave };
const acts = [_]usize{ 1, 3, 4 };
const act_w = 88;
const sheet_tip = 26;
const Aim = union(enum) { before: usize, onto: usize };
const Held = struct { place: shelf.Place, id: ?[]const u8, from: dvui.Point.Physical, now: dvui.Point.Physical, moving: bool = false };
const Fade = struct {
    on: bool = false,
    since: i128 = 0,
    from: f32 = 0,

    fn turn(self: *Fade, on: bool) void {
        if (self.on == on) return;
        const from = self.at();
        self.* = .{ .on = on, .from = from, .since = main.nowNs() };
    }

    fn at(self: *const Fade) f32 {
        const to: f32 = if (self.on) 1 else 0;
        if (!main.moving() or self.since == 0) return to;
        const ms = main.motionMs() * @as(f32, if (self.on) 1.2 else 0.85);
        const t = @as(f32, @floatFromInt(main.nowNs() - self.since)) / (ms * std.time.ns_per_ms);
        if (t >= 1) return to;
        dvui.refresh(null, @src(), null);
        return self.from + (to - self.from) * hud.easeOut(t);
    }
};

const Plate = struct { sel: Sel = .none, since: i128 = 0 };

var store: std.heap.ArenaAllocator = undefined;
var ready = false;
var active = false;
var saved: shelf.Saved = .{};
var items: []const shelf.Item = &.{};
var found: []const shelf.Item = &.{};
var query: [128]u8 = @splat(0);
var asked: [128]u8 = @splat(0);
var folder: ?usize = null;
var folder_name: [64]u8 = @splat(0);
var sel: Sel = .none;
var plates: [4]Plate = @splat(.{});
var scroll: f32 = 0;
var goal: usize = 0;
var held: ?Held = null;
var pushed_at: i128 = 0;
var focus = true;
var typed_at: i128 = 0;
var still: i128 = 0;
var shots: [preview.max]u32 = undefined;
var shot_n: usize = 0;
var thumbs: [preview.max]?preview.Thumb = @splat(null);
var came: [preview.max]i128 = @splat(0);
var asked_at: i128 = 0;
const Kept = struct { id: u32, thumb: preview.Thumb };
var kept: [preview.max]?Kept = @splat(null);
var user: []const u8 = "";
var song: ?media.Song = null;
var sheet: Sheet = .none;
var sheet_shown: Sheet = .power;
var sheet_fade: Fade = .{};
var folder_shown: usize = 0;
var folder_fade: Fade = .{};
var parting = false;
var mouse: dvui.Point.Physical = .{};

pub fn open(wins: *layer.Windows, window: *sdl.SDL_Window) void {
    if (active) return;
    active = true;
    if (ready) store.deinit();
    store = .init(main.gpa);
    ready = true;
    const a = store.allocator();
    saved = config.load(shelf.Saved, a, main.io, shelf.file);
    query = @splat(0);
    asked = @splat(0);
    folder = null;
    sel = .none;
    plates = @splat(.{});
    scroll = 0;
    goal = 0;
    held = null;
    focus = true;
    user = userName(a) orelse "";
    const fresh = saved.order == null;
    sort();
    if (fresh) keep();
    askShots(wins);
    sheet = .none;
    sheet_fade = .{};
    folder_fade = .{};
    parting = false;
    media.start(main.io, &main.wakeLoop);
    density = @max(0.5, sdl.SDL_GetWindowPixelDensity(window));
    if (!main.moving()) return;
    const display = sdl.SDL_GetPointerProperty(sdl.SDL_GetGlobalProperties(), sdl.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return;
    const surface = sdl.SDL_GetPointerProperty(sdl.SDL_GetWindowProperties(window), sdl.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null) orelse return;
    water.patch = patch.Patch.start(std.heap.c_allocator, display, surface, wait_ms, water.draw);
    orbit.patch = patch.Patch.start(std.heap.c_allocator, display, surface, wait_ms, orbit.draw);
}

fn userName(a: std.mem.Allocator) ?[]const u8 {
    const p = std.c.getpwuid(std.c.getuid()) orelse return null;
    if (saved.name == .full) if (p.gecos) |g| {
        const name = std.mem.sliceTo(std.mem.span(g), ',');
        if (name.len > 0) return a.dupe(u8, name) catch null;
    };
    return a.dupe(u8, std.mem.span(p.name orelse return null)) catch null;
}

const wait_ms = 80;
var density: f32 = 1;
var water: Moving = .{ .draw = &art.water };
var orbit: Moving = .{ .draw = &art.wide };

const Moving = struct {
    draw: *const fn (patch.Paint) void,
    patch: ?*patch.Patch = null,
    live: bool = false,
    pixels: []u32 = &.{},
    drawn: ?patch.Paint = null,

    fn show(self: *Moving, place: patch.Place, now: i128) void {
        self.live = place.shown and self.patch != null;
        if (self.patch) |p| if (p.swap(place)) dvui.refresh(null, @src(), null);
        if (!self.live) self.byHand(place, now - @mod(now, wait_ms * std.time.ns_per_ms));
    }

    fn byHand(self: *Moving, place: patch.Place, now: i128) void {
        const w: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(place.w)) * place.density));
        const h: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(place.h)) * place.density));
        const a = std.heap.c_allocator;
        const n = @as(usize, w) * h;
        if (self.pixels.len != n) {
            a.free(self.pixels);
            self.pixels = &.{};
            self.drawn = null;
            self.pixels = a.alloc(u32, n) catch return;
        }
        const want: patch.Paint = .{ .pixels = self.pixels, .w = w, .h = h, .cx = place.cx, .cy = place.cy, .scale = place.scale, .now = now };
        if (self.drawn == null or !std.meta.eql(self.drawn.?, want)) {
            @memset(self.pixels, 0);
            self.draw(want);
            for (self.pixels) |*p| p.* = (p.* & 0xff00ff00) | ((p.* & 0xff) << 16) | ((p.* >> 16) & 0xff);
            self.drawn = want;
        }
        const r: Rect.Physical = .{ .x = @as(f32, @floatFromInt(place.x)) * place.density, .y = @as(f32, @floatFromInt(place.y)) * place.density, .w = @floatFromInt(w), .h = @floatFromInt(h) };
        dvui.renderImage(.{ .pixelsPMA = .{ .rgba = @ptrCast(self.pixels), .width = w, .height = h, .interpolation = .nearest, .invalidation = .bytes } }, .{ .r = r, .s = place.scale }, .{}) catch {};
    }

    fn stop(self: *Moving) void {
        if (self.patch) |p| p.stop();
        std.heap.c_allocator.free(self.pixels);
        self.* = .{ .draw = self.draw };
    }
};

fn placed(l: Layout, r: Rect, cx: f32, cy: f32, shown: bool) patch.Place {
    const box = l.phys(r);
    const mid = l.rs.pointToPhysical(.{ .x = cx, .y = cy });
    const x = @floor(box.x / density);
    const y = @floor(box.y / density);
    return .{
        .x = @intFromFloat(x),
        .y = @intFromFloat(y),
        .w = @intFromFloat(@max(1, @ceil((box.x + box.w) / density) - x)),
        .h = @intFromFloat(@max(1, @ceil((box.y + box.h) / density) - y)),
        .cx = mid.x - x * density,
        .cy = mid.y - y * density,
        .density = density,
        .scale = l.rs.s,
        .shown = shown,
    };
}

fn orbitAt(l: Layout) dvui.Point {
    return .{ .x = l.x + l.w - 206, .y = l.body + body_h + 52 };
}

fn quiet() bool {
    return main.settled() and !parting and held == null and main.app_menu == null and scroll == @as(f32, @floatFromInt(goal)) * row_h;
}

fn waterPlace(l: Layout) patch.Place {
    return placed(l, .{ .x = l.x + bend, .y = l.line + 2, .w = l.w - 2 * bend, .h = 23 }, l.x + bend, l.line + 13.5, quiet());
}

fn orbitPlace(l: Layout) patch.Place {
    const o = orbitAt(l);
    const top = l.line + 26;
    const right = @min(o.x + art.reach, l.x + l.w + 20);
    var place = placed(l, .{ .x = o.x - art.reach, .y = top, .w = right - o.x + art.reach, .h = l.body + body_h + 18 - top }, o.x, o.y, quiet() and !folderSeen());
    for (0..cells().len) |i| {
        const r = l.cellRect(i);
        if (r.y + r.h <= l.grid.y or r.y >= l.grid.y + l.grid.h or r.x + r.w < o.x - art.reach) continue;
        const plate = plateAt(.{ .item = i }) != null;
        const half_w: f32 = if (plate) plate_w + 1 else icon / 2 + 1;
        const half_h: f32 = if (plate) plate_h + 1 else icon / 2 + 1;
        const c = l.phys(.{ .x = r.x + r.w / 2 - half_w, .y = r.y + icon_y - half_h, .w = 2 * half_w, .h = 2 * half_h });
        place.cover(c.x, c.y, c.x + c.w, c.y + c.h);
        const w = @min(r.w - 8, dvui.themeGet().font_body.withSize(12).textSize(labelOf(cells()[i])).w) + 4;
        const t = l.phys(.{ .x = r.x + (r.w - w) / 2, .y = r.y + label_y, .w = w, .h = 16 });
        place.cover(t.x, t.y, t.x + t.w, t.y + t.h);
    }
    return place;
}

fn ticking() void {
    if (main.moving() and !(water.live and (orbit.live or folderSeen()))) dvui.timer(dvui.parentGet().data().id, wait_ms * 1000);
}

pub fn settleLines() bool {
    if (parting or !(water.live or orbit.live)) return false;
    parting = true;
    return true;
}

pub fn close() void {
    if (!active) return;
    active = false;
    saveName();
    folder = null;
    media.stop(main.io);
    if (song) |old| old.free();
    song = null;
    water.stop();
    orbit.stop();
    for (&kept) |*k| if (k.*) |old| {
        old.thumb.free();
        k.* = null;
    };
    for (&thumbs, shots, &kept) |*t, id, *k| if (t.*) |thumb| {
        k.* = .{ .id = id, .thumb = thumb };
        t.* = null;
    };
    shot_n = 0;
    held = null;
    if (main.previews) |p| p.request(&.{}, false);
}

pub fn hide(id: []const u8) void {
    saveName();
    keep();
    saved.hidden = shelf.setHidden(store.allocator(), saved.hidden, id, true) catch return;
    write();
    const inside = if (folder) |f| if (f < items.len) items[f].apps else null else null;
    sort();
    folder = shelf.folderOf(items, inside orelse &.{});
    pick(.none);
}

fn sort() void {
    const a = store.allocator();
    var ids: std.ArrayList([]const u8) = .empty;
    for (main.apps orelse &.{}) |p| ids.append(a, p.id) catch return;
    items = shelf.arrange(a, saved, ids.items) catch return;
}

fn keep() void {
    const a = store.allocator();
    saved = config.loadOr(shelf.Saved, a, main.io, shelf.file, saved);
    saved.order = shelf.weave(a, saved.order orelse &.{}, items) catch return;
    write();
}

fn write() void {
    var arena: std.heap.ArenaAllocator = .init(main.gpa);
    defer arena.deinit();
    config.save(shelf.Saved, arena.allocator(), main.io, shelf.file, saved) catch main.warn("起動メニューの設定を保存できませんでした", "ディスクの空きを確かめてください");
}

fn pinOf(id: []const u8) ?pins.Pin {
    for (main.apps orelse &.{}) |p| if (std.mem.eql(u8, p.id, id)) return p;
    return null;
}

fn labelOf(it: shelf.Item) []const u8 {
    const id = it.app orelse return it.name;
    const p = pinOf(id) orelse return id;
    return if (p.name.len > 0) p.name else id;
}

fn askShots(wins: *layer.Windows) void {
    var targets: [preview.max]preview.Target = undefined;
    shot_n = 0;
    for ([_]bool{ true, false }) |focused| for (wins.list.items) |w| {
        if (shot_n == preview.max or w.skipTaskbar() or w.active() != focused) continue;
        targets[shot_n] = .{ .w = shot_w * 2, .h = shot_h * 2 };
        const u = w.uuidText();
        @memcpy(targets[shot_n].uuid[0..u.len], u);
        shots[shot_n] = w.id;
        came[shot_n] = 0;
        for (&kept) |*k| if (k.*) |old| if (old.id == w.id) {
            thumbs[shot_n] = old.thumb;
            k.* = null;
        };
        shot_n += 1;
    };
    asked_at = main.nowNs();
    if (main.previews) |p| p.request(targets[0..shot_n], true);
}

fn grown() f32 {
    return std.math.clamp(@import("tamamo_theme").current.font_size / 17, 0.8, 1.5);
}

fn enlarged(src: std.lang.SourceLocation, l: Layout, comptime inside: fn (Layout) void) void {
    var k = grown();
    const whole = dvui.windowRect();
    var box = dvui.scale(src, .{ .scale = &k }, .{ .rect = .{ .w = whole.w, .h = whole.h } });
    defer box.deinit();
    inside(l);
}

const Layout = struct {
    rs: dvui.RectScale,
    x: f32,
    w: f32,
    line: f32,
    body: f32,
    grid: Rect,
    cols: usize,
    cell: f32,
    shots_x: f32,

    fn make(bi: usize) Layout {
        const area = main.areaOf(bi);
        const k = grown();
        const x = @as(f32, @floatFromInt(area[0])) / k;
        const w = @as(f32, @floatFromInt(area[2])) / k;
        const bottom = @as(f32, @floatFromInt(area[1] + area[3])) / k;
        var l: Layout = undefined;
        l.rs = dvui.windowRectScale();
        l.rs.s *= k;
        l.x = x + 28;
        l.w = w - 52;
        l.body = bottom - 18 - body_h;
        l.line = l.body - line_h;
        const gx = l.x + left_w + 26;
        l.grid = .{ .x = gx, .y = l.body, .w = l.x + l.w - 14 - gx, .h = rows * row_h };
        l.cols = @max(1, @as(usize, @trunc(l.grid.w / 106)));
        l.cell = l.grid.w / @as(f32, @floatFromInt(l.cols));
        const n: f32 = @floatFromInt(shot_n);
        l.shots_x = l.x + @max(0, (l.w - n * shot_w - (n - 1) * shot_gap) / 2);
        return l;
    }

    fn phys(l: Layout, r: Rect) Rect.Physical {
        return l.rs.rectToPhysical(r);
    }

    fn pen(l: Layout, x: f32, y: f32) hud.Pen {
        const p = l.rs.pointToPhysical(.{ .x = x, .y = y });
        return .{ .x = p.x, .y = p.y, .s = l.rs.s };
    }

    fn cellRect(l: Layout, i: usize) Rect {
        const c: f32 = @floatFromInt(i % l.cols);
        const r: f32 = @floatFromInt(i / l.cols);
        return .{ .x = l.grid.x + c * l.cell, .y = l.grid.y + r * row_h - scroll, .w = l.cell, .h = row_h };
    }

    fn shotRect(l: Layout, i: usize) Rect {
        const f: f32 = @floatFromInt(i);
        return .{ .x = l.shots_x + f * (shot_w + shot_gap), .y = l.line - name_h - shot_h, .w = shot_w, .h = shot_h };
    }

    fn folderCols(l: Layout, n: usize) usize {
        const most: usize = @trunc(@max(2, (l.grid.w - 2 * board_tip - 24) / 92));
        return std.math.clamp((n + 1) / 2, 2, most);
    }

    fn folderRect(l: Layout, at: usize) Rect {
        const n = items[at].apps.len;
        const cols = l.folderCols(n);
        const down = @max(2, (n + cols - 1) / cols);
        const w = @as(f32, @floatFromInt(cols)) * 92 + 2 * board_tip + 24;
        const h = board_h + @as(f32, @floatFromInt(down - 2)) * row_h;
        const c = l.cellRect(at);
        return .{ .x = std.math.clamp(c.x + c.w / 2 - w / 2, l.grid.x - 8, @max(l.grid.x - 8, l.grid.x + l.grid.w + 8 - w)), .y = l.body + 6 + board_h - h, .w = w, .h = h };
    }

    fn innerRect(l: Layout, at: usize, i: usize) Rect {
        const f = l.folderRect(at);
        const cols = l.folderCols(items[at].apps.len);
        const c: f32 = @floatFromInt(i % cols);
        const r: f32 = @floatFromInt(i / cols);
        const low: f32 = if (items[at].apps.len <= cols) row_h / 2 - 8 else 0;
        return .{ .x = f.x + board_tip + 12 + c * 92, .y = f.y + 40 + low + r * row_h, .w = 92, .h = row_h };
    }
};

fn cells() []const shelf.Item {
    return if (query[0] != 0) found else items;
}

fn rowCount(l: Layout) usize {
    return (cells().len + l.cols - 1) / l.cols;
}

fn step(l: Layout, by: i32) void {
    const last = rowCount(l) -| rows;
    goal = @intCast(std.math.clamp(@as(i64, @intCast(goal)) + by, 0, @as(i64, @intCast(last))));
    dvui.refresh(null, @src(), null);
}

fn show(l: Layout, i: usize) void {
    const r = i / l.cols;
    if (r < goal) goal = r;
    if (r >= goal + rows) goal = r + 1 - rows;
}

fn same(a: Sel, b: Sel) bool {
    return std.meta.eql(a, b);
}

fn pick(s: Sel) void {
    if (same(s, sel)) return;
    const now = main.nowNs();
    std.mem.copyBackwards(Plate, plates[1..], plates[0 .. plates.len - 1]);
    plates[0] = .{ .sel = sel, .since = now };
    sel = s;
    sel_since = now;
    dvui.refresh(null, @src(), null);
}
var sel_since: i128 = 0;

const plate_ns = 200 * std.time.ns_per_ms;

fn plateAt(s: Sel) ?[2]f32 {
    if (s == .none or s == .win) return null;
    const now = main.nowNs();
    if (same(s, sel)) {
        if (!main.moving()) return .{ 1, 1 };
        const t: f32 = @min(1, @as(f32, @floatFromInt(now - sel_since)) / plate_ns);
        if (t < 1) dvui.refresh(null, @src(), null);
        const u = t - 1;
        return .{ 0.62 + 0.38 * (1 + u * u * (2.2 * u + 1.2)), @min(1, t * 2.2) };
    }
    if (!main.moving()) return null;
    for (plates) |p| if (same(p.sel, s)) {
        const t: f32 = @as(f32, @floatFromInt(now - p.since)) / plate_ns;
        if (t >= 1) return null;
        dvui.refresh(null, @src(), null);
        return .{ 1 - 0.38 * t, 1 - t };
    };
    return null;
}

fn hit(l: Layout, p: dvui.Point.Physical) Sel {
    if (folder) |f| if (f < items.len and items[f].isFolder()) {
        for (0..items[f].apps.len) |i| if (l.phys(l.innerRect(f, i)).contains(p)) return .{ .inner = i };
        return .none;
    };
    for (0..shot_n) |i| {
        var r = l.shotRect(i);
        r.h += name_h;
        if (l.phys(r).contains(p)) return .{ .win = i };
    }
    if (l.phys(l.grid).contains(p)) for (0..cells().len) |i| if (l.phys(l.cellRect(i)).contains(p)) return .{ .item = i };
    return .none;
}

fn aim(l: Layout, p: dvui.Point.Physical, h: Held) ?Aim {
    var near = l.phys(l.grid);
    near.y -= 20 * l.rs.s;
    near.h += 50 * l.rs.s;
    if (!near.contains(p)) return null;
    for (0..items.len) |i| {
        const r = l.phys(l.cellRect(i));
        if (!r.contains(p)) continue;
        const f = (p.x - r.x) / r.w;
        const inside = h.place.inside != null;
        if (h.id != null and f > 0.28 and f < 0.72 and i != h.place.at) return .{ .onto = i };
        if (inside and i == h.place.at) return null;
        return .{ .before = if (f > 0.5) i + 1 else i };
    }
    return .{ .before = items.len };
}

fn activate(wins: *layer.Windows, bi: usize, s: Sel) bool {
    switch (s) {
        .none => return true,
        .act => |i| return main.choosePower(wins, i),
        .win => |i| {
            if (i < shot_n) if (wins.withId(shots[i])) |w| w.activate();
            return false;
        },
        .inner => |i| {
            const f = folder orelse return true;
            if (f >= items.len or i >= items[f].apps.len) return true;
            return start(wins, bi, items[f].apps[i]);
        },
        .item => |i| {
            if (i >= cells().len) return true;
            const it = cells()[i];
            if (it.app) |id| return start(wins, bi, id);
            openFolder(i);
            return true;
        },
    }
}

fn start(wins: *layer.Windows, bi: usize, id: []const u8) bool {
    const p = pinOf(id) orelse return true;
    main.launchAt(wins, main.middleOf(bi), p);
    return false;
}

fn openFolder(i: usize) void {
    folder = i;
    folder_name = @splat(0);
    const n = @min(items[i].name.len, folder_name.len - 1);
    @memcpy(folder_name[0..n], items[i].name[0..n]);
    opened_at = main.nowNs();
    focus = true;
    pick(.none);
}

fn closeFolder() void {
    saveName();
    folder = null;
    focus = true;
    pick(.none);
}

fn saveName() void {
    const f = folder orelse return;
    const name = std.mem.sliceTo(&folder_name, 0);
    if (f >= items.len or !items[f].isFolder() or name.len == 0 or std.mem.eql(u8, name, items[f].name)) return;
    const a = store.allocator();
    items = shelf.rename(a, items, f, a.dupe(u8, name) catch return) catch return;
    keep();
}

fn stayed(l: Layout, h: Held) bool {
    const far = h.from.diff(h.now);
    if (h.place.inside != null or std.math.hypot(far.x, far.y) > 40 * l.rs.s) return false;
    const to = aim(l, h.now, h) orelse return true;
    return to == .before and (to.before == h.place.at or to.before == h.place.at + 1);
}

fn drop(l: Layout, h: Held) void {
    const to = aim(l, h.now, h) orelse return;
    const a = store.allocator();
    saveName();
    folder = null;
    folder_fade = .{};
    focus = true;
    items = (switch (to) {
        .before => |i| shelf.move(a, items, h.place, i),
        .onto => |i| shelf.join(a, items, h.place, i, "フォルダー"),
    }) catch return;
    keep();
}

fn go(l: Layout, dx: i32, dy: i32) void {
    if (folder) |f| {
        const n = items[f].apps.len;
        const at: i64 = if (sel == .inner) @intCast(sel.inner) else -1;
        const next = if (at < 0) 0 else std.math.clamp(at + dx + dy * @as(i64, @intCast(l.folderCols(n))), 0, @as(i64, @intCast(n)) - 1);
        return pick(.{ .inner = @intCast(next) });
    }
    const n = cells().len;
    switch (sel) {
        .none, .inner, .act => if (dy < 0 and shot_n > 0) pick(.{ .win = 0 }) else if (n > 0) pick(.{ .item = goal * l.cols }),
        .win => |i| {
            if (dx != 0) return pick(.{ .win = @intCast(std.math.clamp(@as(i64, @intCast(i)) + dx, 0, @as(i64, @intCast(shot_n)) - 1)) });
            if (dy < 0 or n == 0) return;
            const r = l.shotRect(i);
            const c = std.math.clamp(@divFloor(r.x + r.w / 2 - l.grid.x, l.cell), 0, @as(f32, @floatFromInt(l.cols - 1)));
            pick(.{ .item = @min(n - 1, goal * l.cols + @as(usize, @trunc(c))) });
        },
        .item => |i| {
            if (dy < 0 and i < l.cols) {
                if (shot_n == 0) return;
                const r = l.cellRect(i);
                const c = @divFloor(r.x + r.w / 2 - l.shots_x, shot_w + shot_gap);
                return pick(.{ .win = @trunc(std.math.clamp(c, 0, @as(f32, @floatFromInt(shot_n - 1)))) });
            }
            const step_by = @as(i64, dx) + @as(i64, dy) * @as(i64, @intCast(l.cols));
            const to: usize = @intCast(std.math.clamp(@as(i64, @intCast(i)) + step_by, 0, @as(i64, @intCast(n)) - 1));
            if (dy > 0 and to / l.cols == i / l.cols) return;
            pick(.{ .item = to });
            show(l, to);
        },
    }
}

fn openSheet(s: Sheet) void {
    main.openPower(false);
    sheet = if (sheet == s) .none else s;
    if (sheet != .none and sheet != sheet_shown) sheet_fade = .{};
    if (sheet != .none) sheet_shown = sheet;
    sheet_fade.turn(sheet != .none);
    pick(.none);
    if (sheet == .leave) main.power_armed = 2;
    dvui.refresh(null, @src(), null);
}

fn sheetActs() []const usize {
    return switch (sheet_shown) {
        .none => &.{},
        .power => &acts,
        .leave => &.{2},
    };
}

fn sheetRect(l: Layout) Rect {
    const n: f32 = @floatFromInt(sheetActs().len);
    const b = buttonRect(l, if (sheet_shown == .leave) .leave else .power);
    const w = n * act_w + 2 * sheet_tip;
    return .{ .x = @max(l.x, b.x + b.w / 2 - w / 2), .y = b.y - 98, .w = w, .h = 90 };
}

fn actRect(l: Layout, i: usize) Rect {
    const r = sheetRect(l);
    return .{ .x = r.x + sheet_tip + @as(f32, @floatFromInt(i)) * act_w, .y = r.y + 8, .w = act_w, .h = row_h };
}

fn sheetInput(l: Layout, wins: *layer.Windows) bool {
    const list = sheetActs();
    var on = true;
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .key => |k| {
                if (k.action == .up) continue;
                if (k.action == .repeat and once(k.code)) {
                    e.handled = true;
                    continue;
                }
                const at: ?usize = if (sel == .act) std.mem.findScalar(usize, list, sel.act) else null;
                switch (k.code) {
                    .escape => openSheet(sheet),
                    .left => pickAct(list[if (at) |a| a -| 1 else 0]),
                    .right => pickAct(list[if (at) |a| @min(a + 1, list.len - 1) else 0]),
                    .up, .down => {},
                    .enter, .kp_enter => on = activate(wins, 0, sel) and on,
                    else => continue,
                }
                e.handled = true;
            },
            .mouse => |m| {
                var over: ?usize = null;
                for (list, 0..) |a, i| if (l.phys(actRect(l, i)).contains(m.p)) {
                    over = a;
                };
                switch (m.action) {
                    .motion => {
                        mouse = m.p;
                        if (over) |a| pickAct(a);
                        continue;
                    },
                    .press => if (m.button == .left) {
                        if (over) |a| on = activate(wins, 0, .{ .act = a }) and on else if (!l.phys(sheetRect(l)).contains(m.p)) openSheet(sheet);
                    },
                    else => {},
                }
                e.handled = true;
            },
            else => {},
        }
        if (sheet == .none or !on) break;
    }
    return on;
}

fn pickAct(a: usize) void {
    if (sheet == .power and main.power_armed != a) main.power_armed = null;
    pick(.{ .act = a });
}

fn drawSheet(l: Layout) void {
    const t = sheet_fade.at();
    if (t <= 0) return;
    const r = sheetRect(l);
    board(l.pen(r.x, r.y + 10 * (1 - t)), r.w, r.h, sheet_tip, t);
    const before = dvui.alpha(t);
    defer dvui.alphaSet(before);
    for (sheetActs(), 0..) |a, i| {
        const c = actRect(l, i);
        const y = c.y + 10 * (1 - t);
        const p = l.pen(c.x + c.w / 2, y + icon_y);
        const lit = plateAt(.{ .act = a });
        if (lit) |v| p.scaled(v[0]).fill(&hud.pointed(plate_w, plate_h), hud.plate.opacity(v[1]));
        actIcon(p, a, if (lit) |v| hud.ink.lerp(hud.plate_ink, @min(1, v[1])) else hud.ink);
        const armed = if (sheet == .none) sheet_shown == .leave else main.power_armed == a;
        text(l, if (armed and sheet == .power) "もう一度押す" else main.power_items[a].label, dvui.themeGet().font_body.withSize(12), .{ .x = c.x, .y = y + label_y, .w = c.w, .h = 17 }, true, if (armed) hud.accent else hud.ink);
    }
}

pub fn actIcon(at: hud.Pen, which: usize, color: Color) void {
    const p = at.scaled(27.0 / 24.0);
    const deg = std.math.degreesToRadians;
    switch (which) {
        0 => lockIcon(p, color),
        1 => {
            p.arc(0, 0, 8, deg(13.7), deg(256.3), 1.7, color);
            p.arc(4, -4, 7, deg(57.4), deg(212.6), 1.7, color);
        },
        2 => leaveIcon(p, color),
        3 => {
            p.arc(0, 0, 7.6, 0, deg(300.0), 1.7, color);
            p.stroke(&.{ .{ -0.6, -5.8 }, .{ 3.8, -6.6 }, .{ 2.3, -10.8 } }, 1.7, color, false);
        },
        else => powerIcon(p, color),
    }
}

fn lockIcon(p: hud.Pen, color: Color) void {
    p.stroke(&.{ .{ -6, -1 }, .{ -6, 8 }, .{ 6, 8 }, .{ 6, -1 } }, 1.7, color, true);
    p.stroke(&.{ .{ -3.5, -1 }, .{ -3.5, -4 } }, 1.7, color, false);
    p.stroke(&.{ .{ 3.5, -1 }, .{ 3.5, -4 } }, 1.7, color, false);
    p.arc(0, -4, 3.5, -std.math.pi, 0, 1.7, color);
}

fn powerIcon(p: hud.Pen, color: Color) void {
    p.stroke(&.{ .{ 0, -9 }, .{ 0, 0 } }, 1.7, color, false);
    p.arc(0, 0.6, 7.6, -std.math.pi * 0.27, std.math.pi * 1.27, 1.7, color);
}

fn leaveIcon(p: hud.Pen, color: Color) void {
    p.stroke(&.{ .{ 2, -5 }, .{ 2, -8 }, .{ -8, -8 }, .{ -8, 8 }, .{ 2, 8 }, .{ 2, 5 } }, 1.7, color, false);
    p.stroke(&.{ .{ -3, 0 }, .{ 9, 0 } }, 1.7, color, false);
    p.stroke(&.{ .{ 5.5, -3.5 }, .{ 9, 0 }, .{ 5.5, 3.5 } }, 1.7, color, false);
}

fn board(p: hud.Pen, w: f32, h: f32, tip: f32, t: f32) void {
    const shape = [_]Spot{ .{ tip, 0 }, .{ 0, h / 2 }, .{ tip, h }, .{ w - tip, h }, .{ w, h / 2 }, .{ w - tip, 0 } };
    p.fill(&shape, (Color{ .r = 8, .g = 9, .b = 11, .a = 255 }).opacity(0.62 * t));
    p.fill(&shape, (Color{ .r = 255, .g = 255, .b = 255, .a = 255 }).opacity(0.13 * t));
}

const Knob = enum { play, next };

fn knobRect(l: Layout, k: Knob) Rect {
    return .{ .x = l.x + left_w - (if (k == .play) @as(f32, 62) else 32), .y = l.body + row_h + row_h / 2 - 17, .w = 30, .h = 34 };
}

fn knobAt(l: Layout, p: dvui.Point.Physical) ?Knob {
    if (song == null) return null;
    for (std.enums.values(Knob)) |k| if (l.phys(knobRect(l, k)).contains(p)) return k;
    return null;
}

fn player(l: Layout) void {
    media.take(main.io, &song);
    const s = song orelse return;
    const clear = 1 - 2 * sheet_fade.at();
    if (clear <= 0) return;
    const before = dvui.alpha(clear);
    defer dvui.alphaSet(before);
    const y = l.body + row_h + row_h / 2 - 21;
    const box = l.phys(.{ .x = l.x, .y = y, .w = 42, .h = 42 });
    const shown = if (s.cover) |bytes| if (dvui.renderImage(.{ .imageFile = .{ .bytes = bytes, .name = "cover", .invalidation = .bytes } }, .{ .r = box, .s = l.rs.s }, .{ .corners = .all(5) })) |_| true else |_| false else false;
    if (!shown) {
        box.fill(.round(5 * l.rs.s), .{ .color = .{ .color = Color{ .r = 255, .g = 255, .b = 255, .a = 28 } } });
        const p = l.pen(l.x + 21, y + 21);
        p.stroke(&.{ .{ -4, 7 }, .{ -4, -8 }, .{ 7, -10 }, .{ 7, 5 } }, 1.6, hud.dim, false);
        p.dot(-6.5, 7, 3, hud.dim);
        p.dot(4.5, 5, 3, hud.dim);
    }
    const w = left_w - 52 - 70;
    const font = dvui.themeGet().font_body;
    if (s.artist.len == 0) text(l, s.title, font.withSize(13), .{ .x = l.x + 52, .y = y, .w = w, .h = 42 }, false, hud.ink) else {
        text(l, s.title, font.withSize(13), .{ .x = l.x + 52, .y = y + 2, .w = w, .h = 19 }, false, hud.ink);
        text(l, s.artist, font.withSize(12), .{ .x = l.x + 52, .y = y + 21, .w = w, .h = 19 }, false, hud.dim);
    }
    for (std.enums.values(Knob)) |k| {
        const r = knobRect(l, k);
        if (l.phys(r).contains(mouse) and held == null and sheet == .none) l.phys(r).fill(.round(6 * l.rs.s), .{ .color = .{ .color = Color{ .r = 255, .g = 255, .b = 255, .a = 28 } } });
        const p = l.pen(r.x + 7, r.y + 9);
        switch (k) {
            .play => if (s.playing) {
                p.fill(&.{ .{ 3, 2 }, .{ 3, 14 }, .{ 7, 14 }, .{ 7, 2 } }, hud.ink);
                p.fill(&.{ .{ 9, 2 }, .{ 9, 14 }, .{ 13, 14 }, .{ 13, 2 } }, hud.ink);
            } else p.fill(&.{ .{ 3, 1 }, .{ 3, 15 }, .{ 14, 8 } }, hud.ink),
            .next => {
                p.fill(&.{ .{ 2, 2 }, .{ 2, 14 }, .{ 10, 8 } }, hud.ink);
                p.fill(&.{ .{ 11, 2 }, .{ 11, 14 }, .{ 14, 14 }, .{ 14, 2 } }, hud.ink);
            },
        }
    }
}

fn once(code: dvui.enums.Key) bool {
    return code == .enter or code == .kp_enter or code == .escape;
}

fn keys(l: Layout, wins: *layer.Windows, bi: usize) bool {
    var on = true;
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key or e.evt.key.action == .up) continue;
        if (e.evt.key.action == .repeat and once(e.evt.key.code)) {
            e.handled = true;
            continue;
        }
        switch (e.evt.key.code) {
            .escape => {
                if (folder != null) closeFolder() else if (query[0] != 0) {
                    query = @splat(0);
                    focus = true;
                } else on = false;
            },
            .enter, .kp_enter => {
                if (folder != null and sel != .inner) closeFolder() else on = activate(wins, bi, sel) and on;
            },
            .up => go(l, 0, -1),
            .down => go(l, 0, 1),
            .left, .right => |c| {
                if (query[0] != 0 or (folder != null and sel == .none)) continue;
                go(l, if (c == .left) -1 else 1, 0);
            },
            else => continue,
        }
        e.handled = true;
    }
    return on;
}

fn clicks(l: Layout, wins: *layer.Windows, bi: usize) bool {
    var on = true;
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .mouse) continue;
        const m = e.evt.mouse;
        switch (m.action) {
            .motion => {
                mouse = m.p;
                if (held) |*h| {
                    h.now = m.p;
                    const far = h.from.diff(m.p);
                    if (query[0] == 0 and !h.moving and std.math.hypot(far.x, far.y) > 14 * l.rs.s) {
                        h.moving = true;
                        pick(.none);
                    }
                    if (h.moving) dvui.refresh(null, @src(), null);
                } else {
                    const s = hit(l, m.p);
                    if (s != .none or query[0] == 0) pick(s);
                }
            },
            .wheel_y => |v| step(l, if (v > 0) -1 else 1),
            .press => {
                if (m.button == .left) if (knobAt(l, m.p)) |k| {
                    pins.launch(main.io, .{ .id = "tamamo-key", .path = "", .exec = if (k == .play) "/usr/libexec/tamamo-key play" else "/usr/libexec/tamamo-key next" });
                    e.handled = true;
                    focus = true;
                    continue;
                };
                const s = hit(l, m.p);
                if (m.button == .right) {
                    const id = idOf(s) orelse continue;
                    const at = m.p.toNatural();
                    main.app_menu = .{ .app = pinOf(id) orelse continue, .at = .{ at.x, at.y } };
                } else if (m.button == .left) {
                    if (s == .none and folder != null) {
                        if (main.nowNs() - opened_at < 400 * std.time.ns_per_ms) {} else if (!l.phys(l.folderRect(folder.?)).contains(m.p)) closeFolder() else continue;
                    } else if (s == .none and m.p.y < l.phys(.{ .y = l.line, .h = 1 }).y) {
                        on = false;
                    } else if (s == .none) continue else held = .{ .place = placeOf(s), .id = idOf(s), .from = m.p, .now = m.p };
                } else continue;
            },
            .release => {
                if (m.button != .left) continue;
                const h = held orelse continue;
                held = null;
                if (h.moving) {
                    if (!overFolder(l, h.now) and !stayed(l, h)) drop(l, h);
                } else on = activate(wins, bi, hit(l, h.from)) and on;
                dvui.refresh(null, @src(), null);
            },
            else => continue,
        }
        if (m.action != .motion) e.handled = true;
    }
    return on;
}

fn idOf(s: Sel) ?[]const u8 {
    return switch (s) {
        .item => |i| cells()[i].app,
        .inner => |i| items[folder orelse return null].apps[i],
        else => null,
    };
}

fn placeOf(s: Sel) shelf.Place {
    return switch (s) {
        .item => |i| .{ .at = i },
        .inner => |i| .{ .at = folder.?, .inside = i },
        else => .{ .at = std.math.maxInt(usize) },
    };
}

fn text(l: Layout, str: []const u8, font: dvui.Font, r: Rect, middle: bool, color: Color) void {
    var end: usize = str.len;
    var size = font.textSizeEx(str, .{ .max_width = r.w, .end_idx = &end });
    var buf: [256]u8 = undefined;
    var shown = str[0..end];
    if (end < str.len) {
        const dots = font.textSize("…").w;
        _ = font.textSizeEx(str, .{ .max_width = @max(0, r.w - dots), .end_idx = &end });
        shown = std.fmt.bufPrint(&buf, "{s}…", .{str[0..@min(end, 240)]}) catch str[0..end];
        size = font.textSize(shown);
    }
    const x = if (middle) r.x + @max(0, (r.w - size.w) / 2) else r.x;
    dvui.renderText(.{ .font = font, .text = shown, .rs = .{ .r = l.phys(.{ .x = x, .y = r.y + (r.h - size.h) / 2, .w = size.w + 1, .h = size.h }), .s = l.rs.s }, .color = color }) catch {};
}

fn drawIcon(l: Layout, id: []const u8, r: Rect) void {
    const p = pinOf(id) orelse return;
    const ic = main.finder.find(p.icon, p.id) orelse main.finder.find("application-x-executable", "") orelse return;
    dvui.renderImage(main.iconSource(ic), .{ .r = l.phys(r), .s = l.rs.s }, .{}) catch {};
}

fn drawFolder(l: Layout, it: shelf.Item, r: Rect, lit: bool) void {
    l.phys(r).fill(.round(8 * l.rs.s), .{ .color = .{ .color = if (lit) hud.accent else Color{ .r = 255, .g = 255, .b = 255, .a = 36 } } });
    const each = (r.w - 9) / 2;
    for (it.apps[0..@min(4, it.apps.len)], 0..) |id, i| {
        const x: f32 = @floatFromInt(i % 2);
        const y: f32 = @floatFromInt(i / 2);
        drawIcon(l, id, .{ .x = r.x + 3 + x * (each + 3), .y = r.y + 3 + y * (each + 3), .w = each, .h = each });
    }
}

fn drawCell(l: Layout, it: shelf.Item, r: Rect, s: Sel, lit: bool, dim: f32) void {
    const cx = r.x + r.w / 2;
    const before = dvui.alpha(dim);
    defer dvui.alphaSet(before);
    if (plateAt(s)) |v| {
        const p = l.pen(cx, r.y + icon_y).scaled(v[0]);
        p.fill(&hud.pointed(plate_w, plate_h), hud.plate.opacity(v[1]));
    }
    const box: Rect = .{ .x = cx - icon / 2, .y = r.y + icon_y - icon / 2, .w = icon, .h = icon };
    if (it.app) |id| {
        if (lit) l.phys(box.outsetAll(4)).stroke(.round(8 * l.rs.s), .{ .thickness = 2 * l.rs.s, .color = .{ .color = hud.accent } });
        drawIcon(l, id, box);
    } else drawFolder(l, it, box, lit);
    text(l, labelOf(it), dvui.themeGet().font_body.withSize(12), .{ .x = r.x + 4, .y = r.y + label_y, .w = r.w - 8, .h = 17 }, true, hud.ink);
}

fn shade(l: Layout, holes: []const Rect, y0: f32, y1: f32, a: f32) void {
    if (y1 <= y0) return;
    var cut = y1;
    for (holes) |h| {
        const p = l.phys(h);
        for ([_]f32{ @round(p.y), @round(p.y + p.h) }) |edge| if (edge > y0 and edge < cut) {
            cut = edge;
        };
    }
    var x = l.rs.r.x;
    const right = l.rs.r.x + l.rs.r.w;
    while (x < right) {
        var end = right;
        var next = right;
        for (holes) |h| {
            const p = l.phys(h);
            if (@round(p.y) > y0 or @round(p.y + p.h) < cut or @round(p.x) < x or @round(p.x) >= end) continue;
            end = @round(p.x);
            next = @round(p.x + p.w);
        }
        (Rect.Physical{ .x = x, .y = y0, .w = end - x, .h = cut - y0 }).fill(.all(0), .{ .color = .{ .color = veil.opacity(a) }, .fade = 0 });
        x = next;
    }
    shade(l, holes, cut, y1, a);
}

fn background(l: Layout, holes: []const Rect) void {
    const from = @floor(l.phys(.{ .y = if (shot_n > 0) l.line - name_h - shot_h / 2 else l.line - 52, .h = 1 }).y);
    const reach = @round(50 * l.rs.s);
    var y = from;
    while (y < from + reach) : (y += 1) {
        const t = (y - from) / reach;
        shade(l, holes, y, y + 1, if (t < 0.64) t / 0.64 * 0.79 else 0.79 + (t - 0.64) / 0.36 * 0.11);
    }
    shade(l, holes, y, l.rs.r.y + l.rs.r.h, 0.9);
}

fn line(l: Layout, now: i128) void {
    water.show(waterPlace(l), now);
    const ink = Color{ .r = 243, .g = 242, .b = 238, .a = 255 };
    const p = l.pen(l.x, l.line + 13.5);
    p.stroke(&.{ .{ bend, 0 }, .{ l.w - bend, 0 } }, 1, ink.opacity(0.4), false);
    for ([_]f32{ 1, -1 }) |way| {
        const q = if (way > 0) p else p.moved(l.w, 0);
        q.stroke(&.{ .{ 14 * way, 7 }, .{ 72 * way, 7 }, .{ bend * way, 0 } }, 1, ink.opacity(0.5), false);
        q.stroke(&.{ .{ 36 * way, 3.5 }, .{ 68 * way, 3.5 } }, 1, ink.opacity(0.22), false);
        q.dot(14 * way, 7, 2.4, ink.opacity(0.7));
    }
}

const come_ms = 120;
const give_up = std.time.ns_per_s;

fn windowsRow(l: Layout, wins: *layer.Windows) void {
    const now_ns = main.nowNs();
    if (main.previews) |pv| for (0..shot_n) |i| if (pv.take(i)) |t| {
        if (thumbs[i]) |old| old.free() else came[i] = now_ns;
        thumbs[i] = t;
    };
    for (0..shot_n) |i| {
        const w = wins.withId(shots[i]) orelse continue;
        const r = l.shotRect(i);
        const p = l.phys(r);
        const round: dvui.CornerRect.Physical = .round(5 * l.rs.s);
        p.fill(round, .{ .color = .{ .color = hud.bg } });
        if (thumbs[i]) |t| {
            const tw: f32 = @floatFromInt(t.w);
            const th: f32 = @floatFromInt(t.h);
            const k = @min(r.w / tw, r.h / th);
            const box: Rect = .{ .x = r.x + (r.w - tw * k) / 2, .y = r.y + (r.h - th * k) / 2, .w = tw * k, .h = th * k };
            const past: f32 = @floatFromInt(@divTrunc(now_ns - came[i], std.time.ns_per_ms));
            const seen = if (came[i] == 0 or !main.moving()) 1 else @min(1, past / come_ms);
            if (seen < 1) dvui.refresh(null, @src(), null);
            const before = dvui.alpha(seen);
            defer dvui.alphaSet(before);
            dvui.renderImage(.{ .pixelsPMA = .{ .rgba = @ptrCast(t.pixels), .width = t.w, .height = t.h, .invalidation = .ptr } }, .{ .r = l.phys(box), .s = l.rs.s }, .{ .corners = .all(5) }) catch {};
        } else if (now_ns - asked_at < give_up) {
            dvui.timer(dvui.parentGet().data().id.update("shots"), @intCast(@divTrunc(asked_at + give_up - now_ns, 1000) + 1));
        } else if (main.matcher.lookup(w.appIdText())) |pin| drawIcon(l, pin.id, .{ .x = r.x + r.w / 2 - 16, .y = r.y + r.h / 2 - 16, .w = 32, .h = 32 });
        const now = w.active();
        const on = same(sel, .{ .win = i });
        const edge: Color = if (on) hud.plate else if (now) hud.accent else Color{ .r = 255, .g = 255, .b = 255, .a = 56 };
        p.stroke(round, .{ .thickness = (if (on or now) @as(f32, 2) else 1) * l.rs.s, .color = .{ .color = edge } });
        const font = dvui.themeGet().font_body.withSize(12);
        const title = if (w.titleText().len > 0) w.titleText() else w.appIdText();
        const has = main.matcher.lookup(w.appIdText());
        const space: f32 = if (has != null) 20 else 0;
        const tw = @min(r.w - space, font.textSize(title).w);
        const x = r.x + (r.w - tw - space) / 2;
        if (has) |pin| drawIcon(l, pin.id, .{ .x = x, .y = r.y + r.h + 6, .w = 14, .h = 14 });
        text(l, title, font, .{ .x = x + space, .y = r.y + r.h, .w = tw + 1, .h = name_h }, false, hud.ink);
    }
}

fn grid(l: Layout) void {
    const old = dvui.clip(l.phys(.{ .x = l.grid.x - 4, .y = l.grid.y, .w = l.grid.w + 8, .h = l.grid.h }));
    const away = held != null and held.?.moving and !overFolder(l, held.?.now);
    const back = 1 - 0.8 * openness(away);
    const to: ?Aim = if (held) |h| if (h.moving and !overFolder(l, h.now)) aim(l, h.now, h) else null else null;
    for (cells(), 0..) |it, i| {
        const r = l.cellRect(i);
        if (r.y + r.h < l.grid.y or r.y > l.grid.y + l.grid.h) continue;
        const lit = if (to) |a| a == .onto and a.onto == i else false;
        const gone = if (held) |h| h.moving and h.place.inside == null and h.place.at == i else false;
        drawCell(l, it, r, .{ .item = i }, lit, if (gone) 0.25 else back);
    }
    if (to) |a| if (a == .before) {
        const n = a.before;
        const last = n > 0 and (n == items.len or (n % l.cols == 0 and l.phys(l.cellRect(n - 1)).contains(held.?.now)));
        const c = l.cellRect(if (last) n - 1 else n);
        l.phys(.{ .x = (if (last) c.x + c.w else c.x) - 1.5, .y = c.y + 4, .w = 3, .h = 56 }).fill(.all(0), .{ .color = .{ .color = hud.accent } });
    };
    dvui.clipSet(old);
    const all = rowCount(l);
    if (all > rows) {
        const h = l.grid.h - 28;
        const n: f32 = @floatFromInt(all);
        l.phys(.{ .x = l.grid.x + l.grid.w + 10, .y = l.grid.y + 14 + h * scroll / (n * row_h), .w = 2, .h = h * rows / n }).fill(.all(0), .{ .color = .{ .color = Color{ .r = 255, .g = 255, .b = 255, .a = 89 } } });
    }
    if (query[0] != 0 and found.len == 0) text(l, "見つかりませんでした", dvui.themeGet().font_body, .{ .x = l.grid.x + 8, .y = l.grid.y + 20, .w = 300, .h = 28 }, false, hud.dim);
}

fn overFolder(l: Layout, p: dvui.Point.Physical) bool {
    const f = folder orelse return false;
    return l.phys(l.folderRect(f)).contains(p);
}

var opened_at: i128 = 0;

fn openness(away: bool) f32 {
    return if (away) 0 else folder_fade.at();
}

fn folderSeen() bool {
    return folder != null or folder_fade.at() > 0;
}

fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn folderBox(l: Layout) void {
    const t = openness(false);
    if (t <= 0) return;
    const f = folder orelse folder_shown;
    if (held) |h| if (h.moving and !overFolder(l, h.now)) return;
    const r = l.folderRect(f);
    board(l.pen(r.x, r.y), r.w, r.h, board_tip, t);
    const from = l.cellRect(f);
    for (items[f].apps, 0..) |id, i| {
        const gone = if (held) |h| h.moving and h.place.inside == i else false;
        const at = l.innerRect(f, i);
        const now: Rect = .{ .x = mix(from.x + (from.w - at.w) / 2, at.x, t), .y = mix(from.y, at.y, t), .w = at.w, .h = at.h };
        drawCell(l, .{ .app = id }, now, .{ .inner = i }, false, if (gone) 0.25 else t);
    }
    const font = dvui.themeGet().font_body.withSize(14);
    if (main.app_menu != null or folder == null) return text(l, std.mem.sliceTo(&folder_name, 0), font, nameRect(l, f), true, hud.dim.opacity(t));
    const te = dvui.textEntry(@src(), .{ .text = .{ .buffer = folder_name[0 .. folder_name.len - 1] } }, .{ .rect = nameRect(l, f), .margin = .{}, .padding = .{ .x = @max(8, (nameRect(l, f).w - font.textSize(std.mem.sliceTo(&folder_name, 0)).w) / 2), .y = 3, .w = 4, .h = 3 }, .border = .{}, .background = false, .font = font, .color_text = .{ .color = hud.dim } });
    te.deinit();
}

fn nameRect(l: Layout, at: usize) Rect {
    const r = l.folderRect(at);
    const w = std.math.clamp(dvui.themeGet().font_body.withSize(14).textSize(std.mem.sliceTo(&folder_name, 0)).w + 22, 70, r.w - 2 * board_tip);
    return .{ .x = r.x + (r.w - w) / 2, .y = r.y + 11, .w = w, .h = 25 };
}

fn search(l: Layout) void {
    const y = l.body + row_h / 2 - 23;
    const p = l.pen(l.x, y);
    p.fill(&.{ .{ 14, 2 }, .{ 2, 44 }, .{ left_w - 14, 44 }, .{ left_w - 2, 2 } }, Color{ .r = 255, .g = 255, .b = 255, .a = 23 });
    p.stroke(&.{ .{ 14, 2 }, .{ 2, 44 } }, 1.2, hud.accent, false);
    const glass = Color{ .r = 255, .g = 255, .b = 255, .a = 115 };
    p.arc(left_w - 28, 21.5, 5.5, 0, std.math.tau, 1.4, glass);
    p.stroke(&.{ .{ left_w - 24.1, 25.4 }, .{ left_w - 20.1, 29.4 } }, 1.4, glass, false);
    const font = dvui.themeGet().font_body.withSize(19);
    const h = @ceil(font.textHeight());
    var te: dvui.TextEntryWidget = undefined;
    te.init(@src(), .{ .text = .{ .buffer = query[0 .. query.len - 1] } }, .{ .rect = .{ .x = l.x + 24, .y = y + @round((46 - h) / 2), .w = left_w - 66, .h = h }, .margin = .{}, .padding = .{}, .border = .{}, .background = false, .font = font, .color_text = .{ .color = hud.ink } });
    te.processEvents();
    te.drawBeforeText();
    te.textLayout.addText(te.getText(), te.data().options.strip());
    te.textLayout.addTextDone(te.data().options.strip());
    if (dvui.focusedWidgetId() == te.data().id) {
        const half = 550 * std.time.ns_per_ms;
        const now = main.nowNs();
        const on = @mod(@divFloor(now - typed_at, half), 2) == 0;
        dvui.clipSet(te.prevClip);
        var at = te.textLayout.cursor_rect;
        at.w = 1;
        if (on) te.textLayout.screenRectScale(at).r.fill(.all(0), .{ .color = .{ .color = hud.accent } });
        dvui.timer(te.data().id, @intCast(@divTrunc(half - @mod(now - typed_at, half), std.time.ns_per_us) + 1000));
    }
    dvui.clipSet(te.prevClip);
    if (focus or (folder == null and main.app_menu == null and dvui.focusedWidgetId() != te.data().id)) {
        dvui.focusWidget(te.data().id, null, null);
        focus = false;
    }
    te.deinit();
    if (std.mem.eql(u8, &asked, &query)) return;
    asked = query;
    if (query[0] != 0) closeFolder();
    if (sheet != .none) openSheet(sheet);
    typed_at = main.nowNs();
    look();
    goal = 0;
    scroll = 0;
    pick(if (query[0] != 0 and found.len > 0) .{ .item = 0 } else .none);
}

fn look() void {
    const a = store.allocator();
    const q = std.mem.sliceTo(&query, 0);
    var out: std.ArrayList(shelf.Item) = .empty;
    for ([_]main.Match{ .name, .role }) |kind| for (main.apps orelse &.{}) |app| {
        if (main.matchOf(app, q) == kind) out.append(a, .{ .app = app.id }) catch return;
    };
    found = out.items;
}

const Button = enum { power, lock, leave, settings };

fn person(l: Layout) void {
    const y = l.body + 2 * row_h + row_h / 2 - 19;
    const p = l.pen(l.x + 19, y + 19).scaled(30.0 / 36.0);
    p.arc(0, 0, 17, 0, std.math.tau, 1.6, hud.ink);
    p.arc(0, -4, 5.5, 0, std.math.tau, 1.6, hud.ink);
    p.arc(0, 14, 11, std.math.pi * 1.08, std.math.pi * 1.92, 1.6, hud.ink);
    text(l, user, dvui.themeGet().font_body.withSize(15), .{ .x = l.x + 44, .y = y, .w = left_w - 44 - 148, .h = 38 }, false, hud.ink);
}

fn buttonRect(l: Layout, b: Button) Rect {
    const i: f32 = @floatFromInt(@backingInt(b));
    return .{ .x = l.x + left_w - 144 + i * 36, .y = l.body + 2 * row_h + row_h / 2 - 18, .w = 36, .h = 36 };
}

fn pressed(l: Layout) ?Button {
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .mouse) continue;
        if (e.evt.mouse.action != .press or e.evt.mouse.button != .left) continue;
        for (std.enums.values(Button)) |b| if (l.phys(buttonRect(l, b)).contains(e.evt.mouse.p)) {
            e.handled = true;
            return b;
        };
    }
    return null;
}

fn buttons(l: Layout) void {
    for (std.enums.values(Button)) |b| {
        const r = buttonRect(l, b);
        const box = l.phys(r);
        const over = box.contains(mouse) and held == null;
        if (over) box.fill(.round(6 * l.rs.s), .{ .color = .{ .color = Color{ .r = 255, .g = 255, .b = 255, .a = 28 } } });
        const p = l.pen(r.x + 18, r.y + 18).scaled(21.0 / 24.0);
        const c = hud.ink;
        switch (b) {
            .power => powerIcon(p, c),
            .lock => lockIcon(p, c),
            .leave => leaveIcon(p, c),
            .settings => {
                p.stroke(&.{ .{ -9, -4 }, .{ 0, -4 } }, 1.7, c, false);
                p.stroke(&.{ .{ 6, -4 }, .{ 9, -4 } }, 1.7, c, false);
                p.stroke(&.{ .{ -9, 4 }, .{ -6, 4 } }, 1.7, c, false);
                p.stroke(&.{ .{ 0, 4 }, .{ 9, 4 } }, 1.7, c, false);
                p.arc(3, -4, 3, 0, std.math.tau, 1.7, c);
                p.arc(-3, 4, 3, 0, std.math.tau, 1.7, c);
            },
        }
    }
}

fn ghost(l: Layout) void {
    const h = held orelse return;
    if (!h.moving) return;
    const p = l.rs.pointFromPhysical(h.now);
    const box: Rect = .{ .x = p.x - 24, .y = p.y - 24, .w = 48, .h = 48 };
    if (h.id) |id| drawIcon(l, id, box) else if (h.place.at < items.len) drawFolder(l, items[h.place.at], box, false);
    const g = l.phys(l.grid);
    const near: i32 = if (h.now.x < g.x or h.now.x > g.x + g.w or overFolder(l, h.now)) 0 else if (h.now.y < g.y + 14 * l.rs.s) -1 else if (h.now.y > g.y + g.h - 14 * l.rs.s) 1 else 0;
    const now = main.nowNs();
    if (near == 0) {
        pushed_at = now;
        return;
    }
    if (now - pushed_at > 550 * std.time.ns_per_ms) {
        pushed_at = now;
        step(l, near);
    }
    dvui.refresh(null, @src(), null);
}

fn glide() void {
    const to: f32 = @as(f32, @floatFromInt(goal)) * row_h;
    if (scroll == to) return;
    if (!main.moving()) {
        scroll = to;
        return;
    }
    const part = 1 - @exp(-18 * @min(dvui.secondsSinceLastFrame(), 0.05));
    scroll += (to - scroll) * part;
    if (@abs(to - scroll) < 0.5) scroll = to;
    dvui.refresh(null, @src(), null);
}

pub fn frame(wins: *layer.Windows, bi: usize) bool {
    const l = Layout.make(bi);
    if (folder) |f| if (f >= items.len or !items[f].isFolder()) {
        folder = null;
    };
    if (folder) |f| folder_shown = f;
    folder_fade.turn(folder != null);
    if (folder_shown >= items.len or !items[folder_shown].isFolder()) folder_fade = .{};
    const menu = main.app_menu != null;
    var on = true;
    const chosen = if (menu) null else pressed(l);
    if (!menu and sheet != .none) {
        if (chosen == null) on = sheetInput(l, wins) and on;
    } else if (!menu) {
        on = keys(l, wins, bi) and on;
        on = clicks(l, wins, bi) and on;
    }
    goal = @min(goal, rowCount(l) -| rows);
    glide();
    var holes: [16]Rect = undefined;
    const plates_now = main.platesOf(bi, &holes);
    for (holes[0..plates_now.len]) |*h| h.* = h.scale(1 / grown(), Rect);
    background(l, holes[0..plates_now.len]);
    const now = if (main.moving()) patch.clock(.MONOTONIC) else 0;
    {
        const old = dvui.clip(l.phys(.{ .x = 0, .y = l.line + 16, .w = l.rs.r.w / l.rs.s, .h = 400 }));
        defer dvui.clipSet(old);
        const p = l.pen(orbitAt(l).x, orbitAt(l).y);
        hud.ornament(p);
        if (!folderSeen()) still = now;
        orbit.show(orbitPlace(l), still);
    }
    windowsRow(l, wins);
    line(l, now);
    grid(l);
    player(l);
    person(l);
    buttons(l);
    enlarged(@src(), l, search);
    enlarged(@src(), l, folderBox);
    drawSheet(l);
    ghost(l);
    ticking();
    if (menu) return main.appMenuFrame(wins) and on;
    if (chosen) |b| switch (b) {
        .power => openSheet(.power),
        .leave => openSheet(.leave),
        .lock => {
            on = main.choosePower(wins, 0);
        },
        .settings => {
            main.launchAt(wins, main.middleOf(bi), .{ .id = "tamamo-settings", .path = "", .exec = "tamamo-settings" });
            on = false;
        },
    };
    return on;
}
