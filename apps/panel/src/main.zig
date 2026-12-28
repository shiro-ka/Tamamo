const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const layer = @import("tamamo_wl");
const link = @import("tamamo_link");
const icons = @import("tamamo_icons");
const pins = @import("tamamo_pins");
const hud = @import("tamamo_look");
const Order = @import("order.zig").Order;
const popup = @import("tamamo_popup");
const tray_mod = @import("tray.zig");
const desktop = @import("tamamo_desktop");
const timer_mod = @import("timer.zig");
const ring = @import("tamamo_ring");
const clip = @import("clip.zig");
const polkit = @import("polkit.zig");
const secrets = @import("tamamo_secret");
const config = @import("tamamo_panel");
const plates = config.plates;
const clock = @import("clock.zig");
const time = clock.time;
const preview = @import("preview.zig");
const notify = @import("notify.zig");
const SDLBackend = dvui.backend;
const c = SDLBackend.c;

const gap = 6;
var set: config.Settings = .{};
var loaded: ?config.Loaded = null;
var watcher: ?*config.Watcher = null;

fn edge() i32 {
    return @as(i32, set.size) + set.float;
}

fn rgba(text: ?[]const u8) ?dvui.Color {
    const v = config.color(text) orelse return null;
    return .{ .r = v[0], .g = v[1], .b = v[2], .a = v[3] };
}

fn alongRect(r: dvui.Rect.Physical) f32 {
    const scale = dvui.windowNaturalScale();
    return (if (set.vertical()) (r.y + r.h / 2) / scale else (r.x + r.w / 2) / scale) + @as(f32, @floatFromInt(set.float));
}

fn unit() f32 {
    return @floatFromInt(@max(1, set.size));
}

fn lane(at: f32, length: f32) dvui.Rect {
    return if (set.vertical()) .{ .y = at, .w = unit(), .h = length } else .{ .x = at, .w = length, .h = unit() };
}

fn buttonCorners() dvui.CornerRect {
    return .round(if (set.button_radius) |x| @floatFromInt(x) else tamamo_theme.current.radius.control);
}

fn screenPoint(bi: usize, pos: f32) [2]i32 {
    const b = bars[bi].bounds;
    const p: i32 = @intFromFloat(pos);
    return switch (set.side) {
        .right => .{ b.x + b.w - @divTrunc(edge(), 2), b.y + p },
        .left => .{ b.x + @divTrunc(edge(), 2), b.y + p },
        .top => .{ b.x + p, b.y + @divTrunc(edge(), 2) },
        .bottom => .{ b.x + p, b.y + b.h - @divTrunc(edge(), 2) },
    };
}

fn placeBox(pos: f32, opts: dvui.Options) dvui.Options {
    const screen = dvui.windowRect();
    const away: f32 = @floatFromInt(edge() + gap);
    var o = opts;
    var m: dvui.Rect = .{};
    if (set.vertical()) {
        o.gravity_x = if (set.side == .right) 1 else 0;
        if (set.side == .right) m.w = away else m.x = away;
        if (pos > screen.h / 2) {
            o.gravity_y = 1;
            m.h = @max(0, screen.h - pos - 20);
        } else {
            o.gravity_y = 0;
            m.y = @max(4, pos - 20);
        }
    } else {
        o.gravity_y = if (set.side == .bottom) 1 else 0;
        if (set.side == .bottom) m.h = away else m.y = away;
        if (pos > screen.w / 2) {
            o.gravity_x = 1;
            m.w = @max(0, screen.w - pos - 20);
        } else {
            o.gravity_x = 0;
            m.x = @max(4, pos - 20);
        }
    }
    o.margin = m;
    return o;
}

var gpa: std.mem.Allocator = undefined;
var io: std.Io = undefined;
var home: []const u8 = "/";
var wake_type: u32 = 0;
var finder: icons.Finder = undefined;
var pinned: []pins.Pin = &.{};
var matcher: pins.Matcher = undefined;

const Key = struct {
    buf: [128]u8 = undefined,
    len: usize = 0,

    fn of(src: []const u8) Key {
        var k: Key = .{};
        k.len = @min(src.len, k.buf.len);
        @memcpy(k.buf[0..k.len], src[0..k.len]);
        return k;
    }

    fn text(self: *const Key) []const u8 {
        return self.buf[0..self.len];
    }

    fn eql(self: *const Key, other: []const u8) bool {
        return std.mem.eql(u8, self.text(), other);
    }
};

const Shot = struct {
    uuid: [48:0]u8 = @splat(0),
    title: [160]u8 = undefined,
    title_len: usize = 0,
    tw: u32 = 0,
    th: u32 = 0,
    pw: u32 = 0,
    ph: u32 = 0,
};
const Tooltip = struct {
    bar: usize,
    key: Key,
    label: [160]u8,
    label_len: usize,
    y: f32,
    w: u32,
    h: u32,
    shots: [preview.max]Shot = undefined,
    shot_n: usize = 0,
};
const shot_gap = 6;
const item_gap = 4;
const close_size = 20;
const tip_grace_ns = 350 * std.time.ns_per_ms;
var held: ?Tooltip = null;
var held_seen = false;
var tip_inside = false;
var tip_left_ns: i128 = 0;

fn nowNs() i128 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.BOOTTIME, &ts);
    return @as(i128, ts.sec) * std.time.ns_per_s + ts.nsec;
}
const Menu = struct { bar: usize, key: Key, y: f32, at: ?[2]f32 = null, one: ?u32 = null, output: ?*anyopaque = null, blank: bool = false };
const Fold = struct { bar: usize, kind: Kind, y: f32, n: usize, pinned: bool, left: i128 = 0 };
const Kind = enum { apps, tray };
const TrayMenu = struct { bar: usize, item: tray_mod.Address, y: f32, after: u64 };
const Want = union(enum) {
    none,
    tooltip: Tooltip,
    menu: Menu,
    fold: Fold,
    launcher: usize,
    history: usize,
    arranging: usize,
    tray_menu: TrayMenu,
    switcher: usize,
    ring: RingAt,
    clips: usize,
    asking: struct { bar: usize, serial: u32 },
    quitting: usize,
};

const RingAt = struct { seq: u32, bar: usize, x: i32, y: i32, grab: bool };

var ring_now: ?RingAt = null;
var ring_born: i128 = 0;
var ring_left: i128 = 0;
var ring_moving = false;
var want: Want = .none;
var shown: Want = .none;
var popup_win: ?*popup.Popup = null;
var menu: ?Menu = null;
var fold: ?Fold = null;
var order: Order = undefined;
var windows: *layer.Windows = undefined;
var grab: ?struct { key: Key, bar: usize, at: [2]f32, active: bool = false, in_fold: bool } = null;
var launcher: ?usize = null;
var power_view = false;
var apps_stamp: u64 = 0;
var switch_bar: ?usize = null;
var switch_since: i128 = 0;
const switch_delay_ns = 120 * std.time.ns_per_ms;
var power_at: usize = 0;
var power_armed: ?usize = null;

const PowerItem = struct { label: []const u8, armed: ?[]const u8 = null, verb: []const u8 };
const power_items = [_]PowerItem{
    .{ .label = "ロック", .verb = "lock" },
    .{ .label = "スリープ", .verb = "suspend" },
    .{ .label = "ログアウト", .armed = "もう一度押すとログアウト", .verb = "logout" },
    .{ .label = "再起動", .armed = "もう一度押すと再起動", .verb = "reboot" },
    .{ .label = "電源を切る", .armed = "もう一度押すと電源を切る", .verb = "poweroff" },
};
var history: ?usize = null;
var history_pos: f32 = 0;
var arranging: ?usize = null;
var arrange_pos: f32 = 0;
var apps: ?[]pins.Pin = null;
var query_buf: [128]u8 = @splat(0);
var app_menu: ?struct { app: pins.Pin, at: [2]f32 } = null;
var tray: ?*tray_mod.Tray = null;
var previews: ?*preview.Previews = null;
var center: ?*notify.Center = null;
var cards: [notify.max_notes]Card = undefined;
var card_n: usize = 0;
var cards_gen: u64 = 0;
var cards_dirty = false;
var cards_after: i128 = 0;
var popup_after: i128 = 0;
const again_ns = 300 * std.time.ns_per_ms;
var notes_win: ?*popup.Popup = null;

const quit_wait = 2500 * std.time.ns_per_ms;
var quitting: ?struct { item: usize, since: i128, told: bool = false } = null;
var agent: ?*polkit.Agent = null;
var ask_view: polkit.View = .{};
var ask_bar: usize = 0;
var password: secrets.Field(c) = .{};
var clips: ?*clip.Clips = null;
var clip_set: desktop.Clipboard = .{};
var notes_set: desktop.Notifications = .{};
var clip_bar: ?usize = null;
var clip_at: usize = 0;
var clip_query: [128]u8 = @splat(0);
var timer: timer_mod.Timer = .{};
var timer_win: ?*popup.Popup = null;
var timer_at: [2]i32 = .{ 0, 0 };
var timer_from: [2]i32 = .{ 0, 0 };
var timer_ghost: ?*popup.Popup = null;
var ghost_frames: u32 = 0;
var ghost_until: i128 = 0;

const tab_pull = 8;
var tab_press: ?struct { id: u32, at: dvui.Point.Physical } = null;
const TabBar = struct { p: *popup.Popup, bar: usize, x: i32, y: i32, w: u32 };
var tab_bars: [layer.max_tabs]TabBar = undefined;
var tab_n: usize = 0;
var notes_inside = false;
var notes_ns: i64 = 0;

const card_w = 340;
const card_icon = 32;
const card_gap = 8;
const card_lines = 4;

const Card = struct {
    note: notify.Note,
    lines: [card_lines][2]u16 = undefined,
    line_n: usize = 0,
    h: f32 = 0,
};
var thumbs: [preview.max]?preview.Thumb = @splat(null);
var tray_items: [tray_mod.max_items]tray_mod.Item = undefined;
var tray_n: usize = 0;
var tray_gen: u64 = 0;
var tray_menu: ?TrayMenu = null;
var launcher_pos: f32 = 0;

fn syncTray() bool {
    const t = tray orelse return false;
    t.lock();
    defer t.unlock();
    if (t.generation == tray_gen) return false;
    tray_gen = t.generation;
    for (tray_items[0..tray_n]) |it| if (it.pixels) |p| gpa.free(p);
    tray_n = t.item_n;
    for (t.items[0..t.item_n], 0..) |it, i| {
        tray_items[i] = it;
        tray_items[i].pixels = if (it.pixels) |p| (gpa.dupe(u8, p) catch null) else null;
    }
    return true;
}

fn trayIcon(it: *const tray_mod.Item) ?icons.Icon {
    if (it.pixels) |p| return .{ .pixels = .{ .rgba = p, .width = it.width, .height = it.height } };
    const name = it.icon_name.get();
    if (name.len == 0) return null;
    if (it.theme_path.len > 0) {
        var buf: [512]u8 = undefined;
        for ([_][]const u8{ ".png", ".svg" }) |ext| {
            const path = std.fmt.bufPrint(&buf, "{s}/{s}{s}", .{ it.theme_path.get(), name, ext }) catch continue;
            if (finder.find(path, "")) |ic| return ic;
        }
    }
    return finder.find(name, "");
}

const max_bars = 8;
const Bar = struct {
    p: *popup.Popup,
    display: c.SDL_DisplayID,
    bounds: c.SDL_Rect,
    output: ?*anyopaque,
    tip: ?Tooltip = null,
    hover_key: Key = .{},
    hover_since: i128 = 0,
    apps_at: f32 = 0,
    apps_n: usize = 0,
    apps_folded: bool = false,
    tray_shown: usize = 0,
    region: [plates.most_plates][4]i32 = @splat(.{ 0, 0, 0, 0 }),
    region_n: usize = std.math.maxInt(usize),
};
var bars: [max_bars]Bar = undefined;
var bar_n: usize = 0;

fn barOf(w: *const layer.Window) usize {
    if (bar_n <= 1 or w.w == 0) return 0;
    const cx = w.x + @as(i32, @intCast(w.w / 2));
    const cy = w.y + @as(i32, @intCast(w.h / 2));
    return barAt(cx, cy);
}

fn barAt(cx: i32, cy: i32) usize {
    for (bars[0..bar_n], 0..) |b, i| {
        const r = b.bounds;
        if (cx >= r.x and cx < r.x + r.w and cy >= r.y and cy < r.y + r.h) return i;
    }
    return 0;
}

fn middleOf(bi: usize) [2]i32 {
    const r = bars[bi].bounds;
    return .{ r.x + @divTrunc(r.w, 2), r.y + @divTrunc(r.h, 2) };
}

fn launchAt(wins: *layer.Windows, at: [2]i32, pin: pins.Pin) void {
    wins.send(.{ .screen = .{ .x = at[0], .y = at[1] } });
    pins.launch(io, pin);
}

const max_group_windows = 64;
const Group = struct {
    pin: ?*const pins.Pin = null,
    app_id: []const u8 = "",
    wins: [max_group_windows]*layer.Window = undefined,
    n: usize = 0,

    fn add(self: *Group, w: *layer.Window) void {
        if (self.n < max_group_windows) {
            self.wins[self.n] = w;
            self.n += 1;
        }
    }

    fn key(self: *const Group) []const u8 {
        if (self.pin) |p| return p.id;
        if (self.app_id.len == 0 and self.n > 0) return self.wins[0].uuidText();
        return self.app_id;
    }

    fn activeIndex(self: *const Group) ?usize {
        for (self.wins[0..self.n], 0..) |w, i| if (w.active()) return i;
        return null;
    }

    fn name(self: *const Group) []const u8 {
        if (self.pin) |p| if (p.name.len > 0) return p.name;
        if (matcher.lookup(self.app_id)) |p| if (p.name.len > 0) return p.name;
        return self.app_id;
    }

    fn desktop(self: *const Group) ?pins.Pin {
        if (self.pin) |p| return p.*;
        return matcher.lookup(self.app_id);
    }

    fn click(self: *Group, wins: *layer.Windows, bi: usize) void {
        if (self.n == 0) {
            if (self.pin) |p| launchAt(wins, middleOf(bi), p.*);
            return;
        }
        if (self.activeIndex()) |i| {
            if (self.n == 1) self.wins[0].minimize() else self.wins[(i + 1) % self.n].activate();
        } else self.wins[0].activate();
    }
};

fn firstChar(text: []const u8) []const u8 {
    if (text.len == 0) return "?";
    const n = std.unicode.utf8ByteSequenceLength(text[0]) catch 1;
    return text[0..@min(n, text.len)];
}

const ButtonResult = struct { click: bool, right: bool, hovered: bool, y: f32, id: dvui.Id };

fn cell(bw: *dvui.ButtonWidget, src: std.lang.SourceLocation, id: usize, r: dvui.Rect) void {
    bw.init(src, .{ .draw_focus = false }, .{ .id_extra = id, .rect = r, .background = false, .margin = .{}, .padding = .{}, .style = .control });
}

fn backing(rs: dvui.RectScale, color: dvui.Color) void {
    const side: f32 = @floatFromInt(set.icon_size + 2 * set.button_padding);
    const space: f32 = @floatFromInt(set.button_spacing);
    const w = @min(side, unit() - 4, rs.r.w / rs.s - space) * rs.s;
    const h = @min(side, unit() - 4, rs.r.h / rs.s - space) * rs.s;
    if (w <= 0 or h <= 0) return;
    (dvui.Rect.Physical{ .x = rs.r.x + (rs.r.w - w) / 2, .y = rs.r.y + (rs.r.h - h) / 2, .w = w, .h = h }).fill(buttonCorners().scale(rs.s, dvui.CornerRect.Physical), .{ .color = .{ .color = color } });
}

fn opened(bw: *dvui.ButtonWidget, on: bool) void {
    if (on) backing(bw.data().contentRectScale(), hud.stone);
}

fn edgeMarks(rs: dvui.RectScale, n: usize, active: bool) void {
    const accent = rgba(set.accent) orelse hud.accent;
    const color = if (active) accent else if (set.accent != null) accent.opacity(0.7) else hud.dim;
    const away = unit() / 2 - 4;
    const k = rs.r.w / rs.s / 2;
    const l = rs.r.h / rs.s / 2;
    const mid: hud.Pen = .middle(rs);
    const p = switch (set.side) {
        .right => mid.moved(@min(away, k), 0),
        .left => mid.moved(-@min(away, k), 0),
        .top => mid.moved(0, -@min(away, l)),
        .bottom => mid.moved(0, @min(away, l)),
    };
    const x: f32 = if (set.vertical()) 0 else 1;
    const y = 1 - x;
    switch (set.indicator) {
        .background, .none => {},
        .diamond, .dot => for (0..@min(n, 2)) |i| {
            const off: f32 = if (n < 2) 0 else if (i == 0) -5 else 5;
            if (set.indicator == .diamond) p.diamond(x * off, y * off, 2.8, color) else p.dot(x * off, y * off, 2, color);
        },
        .line => p.stroke(&.{ .{ -8 * x, -8 * y }, .{ 8 * x, 8 * y } }, 3, color, false),
    }
}

fn plateUnder(rs: dvui.RectScale) void {
    const k = unit() / 48;
    const p = hud.Pen.middle(rs).scaled(k);
    p.fill(&hud.pointed(@min(21, rs.r.w / rs.s / k / 2), @min(17, rs.r.h / rs.s / k / 2)), rgba(set.accent) orelse hud.plate);
}

fn appMark(rs: dvui.RectScale, n: usize, active: bool) void {
    if (set.indicator == .diamond) return if (active) plateUnder(rs) else if (n > 0) edgeMarks(rs, n, false);
    if (active) backing(rs, rgba(set.accent) orelse dvui.themeGet().color(.highlight, .fill)) else if (n > 0 and set.indicator == .background) backing(rs, dvui.themeGet().color(.control, .fill));
    if (n > 0) edgeMarks(rs, n, active);
}

fn picked(ic: icons.Icon, px: f32) void {
    const size: dvui.Size = .all(px);
    _ = dvui.image(@src(), .{ .source = iconSource(ic), .shrink = .ratio }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .min_size_content = size, .max_size_content = .size(size) });
}

fn appCell(g: *const Group, r: dvui.Rect, bi: usize, origin: [2]f32) ButtonResult {
    const first: ?*layer.Window = if (g.n > 0) g.wins[0] else null;
    const icon = if (g.pin) |p| finder.find(p.icon, p.id) else iconOf(first.?);
    const active = g.activeIndex() != null;
    var bw: dvui.ButtonWidget = undefined;
    cell(&bw, @src(), @truncate(std.hash.Wyhash.hash(0, g.key())), r);
    var right = false;
    for (dvui.events()) |*e| {
        if (e.evt != .mouse or !bw.matchEvent(e)) continue;
        const m = e.evt.mouse;
        if (m.action == .press and m.button == .right) {
            e.handle(@src(), bw.data());
            right = true;
        } else if (m.action == .press and m.button.pointer()) {
            grab = .{ .key = .of(g.key()), .bar = bi, .at = onScreen(m.p, origin), .in_fold = dvui.currentWindow() != &bars[bi].p.win };
        } else if (m.action == .release and m.button.pointer()) grab = null;
    }
    bw.processEvents();
    const rs = bw.data().contentRectScale();
    appMark(rs, g.n, active);
    const px = @min(@as(f32, @floatFromInt(set.icon_size)), @min(r.w, r.h));
    if (icon) |ic| picked(ic, px) else {
        const title = if (g.pin) |p| p.name else if (first.?.titleText().len > 0) first.?.titleText() else first.?.appIdText();
        dvui.labelNoFmt(@src(), firstChar(title), .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{}, .color_text = if (active and set.indicator == .diamond) .{ .color = hud.plate_ink } else null });
    }
    const out: ButtonResult = .{ .click = bw.clicked(), .right = right, .hovered = bw.hovered(), .y = alongRect(bw.data().borderRectScale().r), .id = bw.data().id };
    bw.deinit();
    return out;
}

fn onScreen(p: dvui.Point.Physical, origin: [2]f32) [2]f32 {
    const scale = dvui.windowNaturalScale();
    return .{ p.x / scale + origin[0], p.y / scale + origin[1] };
}

fn barOrigin(bi: usize) [2]f32 {
    const b = bars[bi].bounds;
    const f: f32 = @floatFromInt(set.float);
    const w: f32 = @floatFromInt(b.w);
    const h: f32 = @floatFromInt(b.h);
    return switch (set.side) {
        .right => .{ w - f - unit(), f },
        .bottom => .{ f, h - f - unit() },
        .left, .top => .{ f, f },
    };
}

fn dragEvents(bi: usize, origin: [2]f32) void {
    const g = if (grab) |*x| x else return;
    if (g.bar != bi) return;
    for (dvui.events()) |*e| {
        if (e.evt != .mouse) continue;
        const m = e.evt.mouse;
        if (m.action == .motion) {
            const at = onScreen(m.p, origin);
            if (!g.active and @abs(at[0] - g.at[0]) + @abs(at[1] - g.at[1]) > 8) {
                g.active = true;
                held = null;
            }
            if (g.active) dragTo(bi, at);
        } else if (m.action == .release and m.button.pointer()) {
            if (g.active) {
                e.handled = true;
                dvui.captureMouse(null, e.num);
                savePins(null);
                if (fold) |*f| if (!f.pinned) {
                    f.left = nowNs();
                };
            }
            grab = null;
            return;
        }
    }
}

fn dragTo(bi: usize, at: [2]f32) void {
    const b = &bars[bi];
    var buf: [64]Group = undefined;
    const groups = buildGroups(windows, bi, &buf);
    const from = for (groups, 0..) |*g, i| {
        if (grab.?.key.eql(g.key())) break i;
    } else return;
    const shown_n = @min(b.apps_n, groups.len);
    const folded = b.apps_folded and groups.len > shown_n;
    const u = unit();
    var to: ?usize = null;
    if (fold) |f| if (f.kind == .apps and f.bar == bi and folded) {
        const spot = foldSpot(f, groups.len - shown_n);
        const x = at[0] - spot.r.x - fold_pad;
        const y = at[1] - spot.r.y - fold_pad;
        if (x >= 0 and y >= 0 and x < spot.r.w - 2 * fold_pad and y < spot.r.h - 2 * fold_pad) {
            const c2: usize = @intFromFloat(x / spot.pitch);
            const r2: usize = @intFromFloat(y / spot.pitch);
            to = @min(shown_n + r2 * spot.cols + @min(c2, spot.cols - 1), groups.len - 1);
        }
    };
    const o = barOrigin(bi);
    const cross = if (set.vertical()) at[0] - o[0] else at[1] - o[1];
    const along = (if (set.vertical()) at[1] - o[1] else at[0] - o[0]) - b.apps_at;
    if (to == null and cross > -u / 4 and cross < u * 1.25 and along > -u) {
        const k: usize = @intFromFloat(@max(0, along) / u);
        if (k < shown_n) to = k else if (folded) {
            if (k == shown_n) {
                if (fold == null) fold = .{ .bar = bi, .kind = .apps, .y = b.apps_at + (@as(f32, @floatFromInt(k)) + 0.5) * u + @as(f32, @floatFromInt(set.float)), .n = groups.len - shown_n, .pinned = false };
                to = @max(from, shown_n);
            }
        } else if (along < u * @as(f32, @floatFromInt(groups.len + 1))) to = groups.len - 1;
    }
    const target = to orelse return;
    if (target == from) return;
    if (order.move(grab.?.key.text(), groups[target].key())) refreshAll();
}

fn refreshAll() void {
    for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
    if (popup_win) |p| dvui.refresh(&p.win, @src(), null);
}

fn syncOrder() void {
    var keep: [256][]const u8 = undefined;
    var n: usize = 0;
    for (pinned) |p| {
        if (n == 128) break;
        keep[n] = p.id;
        n += 1;
    }
    const own = n;
    for (windows.list.items) |w| {
        if (n == keep.len) break;
        if (w.skipTaskbar()) continue;
        const id = w.appIdText();
        const has = for (pinned) |p| {
            if (matcher.matches(p, id)) break true;
        } else false;
        if (has) continue;
        keep[n] = if (id.len > 0) id else w.uuidText();
        n += 1;
    }
    order.sync(keep[0..own], keep[own..n]);
}

fn placeInOrder(key: []const u8) usize {
    return order.find(key) orelse std.math.maxInt(usize);
}

fn buildGroups(wins: *layer.Windows, bi: usize, out: []Group) []Group {
    var n: usize = 0;
    for (pinned) |*p| {
        if (n == out.len) break;
        out[n] = .{ .pin = p };
        n += 1;
    }
    for (wins.list.items) |w| {
        if (w.skipTaskbar() or !w.onDesktop(wins.current) or barOf(w) != bi) continue;
        const app_id = w.appIdText();
        const found = for (out[0..n]) |*g| {
            if (g.pin) |p| {
                if (matcher.matches(p.*, app_id)) break g;
            } else if (app_id.len > 0 and std.mem.eql(u8, g.app_id, app_id)) break g;
        } else null;
        if (found) |g| {
            g.add(w);
        } else if (n < out.len) {
            out[n] = .{ .app_id = app_id };
            out[n].add(w);
            n += 1;
        }
    }
    std.mem.sort(Group, out[0..n], {}, struct {
        fn before(_: void, a: Group, b: Group) bool {
            return placeInOrder(a.key()) < placeInOrder(b.key());
        }
    }.before);
    return out[0..n];
}

fn iconOf(w: *const layer.Window) ?icons.Icon {
    if (finder.find(w.iconNameText(), w.appIdText())) |ic| return ic;
    const p = matcher.lookup(w.appIdText()) orelse return null;
    return finder.find(p.icon, p.id);
}

fn findGroup(groups: []Group, key: *const Key) ?*Group {
    for (groups) |*g| if (key.eql(g.key())) return g;
    return null;
}

fn tooltipLabel(g: *const Group, out: *[160]u8) usize {
    const text = if (g.n == 1 and g.wins[0].titleText().len > 0)
        std.fmt.bufPrint(out, "{s}", .{g.wins[0].titleText()}) catch out[0..out.len]
    else if (g.n > 1)
        std.fmt.bufPrint(out, "{s} ({d})", .{ g.name(), g.n }) catch out[0..out.len]
    else
        std.fmt.bufPrint(out, "{s}", .{g.name()}) catch out[0..out.len];
    return text.len;
}

fn wakeLoop() void {
    var e: c.SDL_Event = std.mem.zeroes(c.SDL_Event);
    e.type = wake_type;
    _ = c.SDL_PushEvent(&e);
}

fn frame(wins: *layer.Windows, bi: usize) void {
    const b = &bars[bi];
    if (bi == 0) {
        layoutCards();
        if (grab == null or !grab.?.active) syncOrder();
    }
    dragEvents(bi, barOrigin(bi));
    var root = dvui.overlay(@src(), .{ .expand = .both });
    defer root.deinit();
    b.tip = null;
    b.apps_n = 0;
    b.apps_folded = false;

    const least = set.least();
    const total = set.units(if (set.vertical()) b.bounds.h else b.bounds.w);
    var spread: plates.Set = .{};
    set.arrangement(&spread);
    if (center == null or center.?.past_n == 0) spread.without(.notes);
    if (set.panels == null) spread.widen(.tray, plates.fits(@as(f32, @floatFromInt(trayCount())) / 2));
    spread.shorten(total, set.gap(), least);
    const plan = plates.lay(spread.all(), total, set.gap(), least);
    const fill = (rgba(set.background) orelse hud.bg).opacity(std.math.clamp(set.opacity, 0, 1));
    const u = unit();
    var hovered_any = false;
    var region: [plates.most_plates][4]i32 = undefined;
    var region_n: usize = 0;
    for (spread.all(), plan.plates[0..plan.n], 0..) |plate, spot, i| {
        if (plate.parts.len == 0) continue;
        const r = lane(@round(spot.at * u), @round(spot.length * u));
        region[region_n] = .{ @intFromFloat(r.x), @intFromFloat(r.y), @intFromFloat(r.w), @intFromFloat(r.h) };
        region_n += 1;
        var box = dvui.overlay(@src(), .{ .id_extra = i, .rect = r, .background = true, .color_fill = .{ .color = fill }, .corners = .all(@min(@as(f32, @floatFromInt(set.radius)), @min(r.w, r.h) / 2)) });
        defer box.deinit();
        for (plate.parts, spot.parts[0..spot.n], 0..) |it, in, j| {
            const at = lane(in.at * u, in.length * u);
            if (switch (it.part) {
                .launcher => launcherButton(wins, bi, at),
                .apps => appsPart(wins, bi, at, spot.at * u + in.at * u),
                .tray => trayPart(b, bi, at),
                .arrange => arrangeButton(bi, at),
                .notes => bellButton(bi, at),
                .clock, .date => blk: {
                    var here = dvui.overlay(@src(), .{ .id_extra = j, .rect = at });
                    defer here.deinit();
                    if (it.part == .clock) clock.show(set, here.data().id) else clock.showDate(set, here.data().id);
                    break :blk false;
                },
                .space => false,
            }) hovered_any = true;
        }
    }
    if (!hovered_any) b.hover_key = .{};
    if (region_n != b.region_n or !std.mem.eql([4]i32, region[0..region_n], b.region[0..region_n])) {
        b.p.surf.takeClicks(region[0..region_n]);
        @memcpy(b.region[0..region_n], region[0..region_n]);
        b.region_n = region_n;
    }
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .mouse) continue;
        const at = e.evt.mouse;
        if (at.button != .right or at.action != .press) continue;
        e.handled = true;
        closeMenus();
        menu = .{ .bar = bi, .key = .{}, .y = alongRect(.{ .x = at.p.x, .y = at.p.y }), .blank = true };
    }
}

fn closeMenus() void {
    menu = null;
    fold = null;
    launcher = null;
    tray_menu = null;
    history = null;
    arranging = null;
    clip_bar = null;
}

fn appsPart(wins: *layer.Windows, bi: usize, at: dvui.Rect, start: f32) bool {
    const b = &bars[bi];
    var buf: [64]Group = undefined;
    const groups = buildGroups(wins, bi, &buf);
    const u = unit();
    const room: usize = @intFromFloat(@max(1, (if (set.vertical()) at.h else at.w) / u + plates.slack));
    b.apps_folded = groups.len > room;
    b.apps_n = if (b.apps_folded) room - 1 else groups.len;
    b.apps_at = start;
    var hovered_any = false;
    for (groups[0..b.apps_n], 0..) |*g, i| {
        const r = appCell(g, cellAt(at, u, i), bi, barOrigin(bi));
        if (r.click) {
            closeMenus();
            g.click(wins, bi);
        }
        if (r.right) {
            closeMenus();
            menu = .{ .bar = bi, .key = .of(g.key()), .y = r.y };
        }
        var label: [160]u8 = undefined;
        if (r.hovered) {
            const len = tooltipLabel(g, &label);
            if (hover(b, bi, g.key(), r, label[0..len], g)) hovered_any = true;
        }
        if (held) |h| if (h.bar == bi and h.key.eql(g.key())) {
            held_seen = true;
            if (!r.hovered) {
                const len = tooltipLabel(g, &label);
                const t = makeTip(bi, h.key.text(), h.y, label[0..len], g);
                held = if (t.shot_n > 0) t else null;
            }
        };
    }
    if (b.apps_folded) {
        const active = for (groups[b.apps_n..]) |*g| {
            if (g.activeIndex() != null) break true;
        } else false;
        if (foldCell(b, bi, .apps, cellAt(at, u, b.apps_n), groups.len - b.apps_n, active)) hovered_any = true;
    } else dropFold(bi, .apps);
    return hovered_any;
}

fn cellAt(at: dvui.Rect, step: f32, i: usize) dvui.Rect {
    const x = step * @as(f32, @floatFromInt(i));
    return if (set.vertical()) .{ .x = at.x, .y = at.y + x, .w = at.w, .h = step } else .{ .x = at.x + x, .y = at.y, .w = step, .h = at.h };
}

const fold_pad = 5;
const FoldSpot = struct { r: dvui.Rect, cols: usize, pitch: f32 };

fn foldSpot(f: Fold, n: usize) FoldSpot {
    const b = bars[f.bar].bounds;
    const pitch: f32 = switch (f.kind) {
        .apps => @max(24, unit() - 4),
        .tray => @as(f32, @floatFromInt(set.tray_icon_size)) + 16,
    };
    const cols: usize = @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(@max(1, n))))));
    const rows = (@max(1, n) + cols - 1) / cols;
    const w = @as(f32, @floatFromInt(cols)) * pitch + 2 * fold_pad;
    const h = @as(f32, @floatFromInt(rows)) * pitch + 2 * fold_pad;
    const sw: f32 = @floatFromInt(b.w);
    const sh: f32 = @floatFromInt(b.h);
    const away: f32 = @floatFromInt(edge() + gap);
    const lead = @round(f.y - pitch / 2 - fold_pad);
    return .{ .cols = cols, .pitch = pitch, .r = switch (set.side) {
        .right => .{ .x = sw - away - w, .y = @max(4, @min(lead, sh - h - 4)), .w = w, .h = h },
        .left => .{ .x = away, .y = @max(4, @min(lead, sh - h - 4)), .w = w, .h = h },
        .top => .{ .x = @max(4, @min(lead, sw - w - 4)), .y = away, .w = w, .h = h },
        .bottom => .{ .x = @max(4, @min(lead, sw - w - 4)), .y = sh - away - h, .w = w, .h = h },
    } };
}

fn dropFold(bi: usize, kind: Kind) void {
    if (fold) |f| if (f.bar == bi and f.kind == kind) {
        fold = null;
    };
}

fn foldCell(b: *Bar, bi: usize, kind: Kind, r: dvui.Rect, n: usize, active: bool) bool {
    var bw: dvui.ButtonWidget = undefined;
    cell(&bw, @src(), @backingInt(kind), r);
    defer bw.deinit();
    bw.processEvents();
    const rs = bw.data().contentRectScale();
    const y = alongRect(rs.r);
    if (fold) |*f| if (f.bar == bi and f.kind == kind) {
        f.n = n;
        f.y = y;
    };
    const mine = if (fold) |f| f.bar == bi and f.kind == kind else false;
    const plated = active and set.indicator == .diamond;
    if (active) appMark(rs, 1, true) else opened(&bw, mine);
    const k = @min(1, @min(r.w, r.h) / 24);
    const p = hud.Pen.middle(rs).scaled(k);
    const spots: [3]hud.Spot = switch (set.side) {
        .right => .{ .{ 2, -5 }, .{ -3, 0 }, .{ 2, 5 } },
        .left => .{ .{ -2, -5 }, .{ 3, 0 }, .{ -2, 5 } },
        .bottom => .{ .{ -5, 2 }, .{ 0, -3 }, .{ 5, 2 } },
        .top => .{ .{ -5, -2 }, .{ 0, 3 }, .{ 5, -2 } },
    };
    p.stroke(&spots, 2, if (plated) hud.plate_ink else hud.ink, false);
    if (bw.clicked()) {
        const was = mine and fold.?.pinned;
        closeMenus();
        if (!was) fold = .{ .bar = bi, .kind = kind, .y = y, .n = n, .pinned = true };
        return true;
    }
    if (!bw.hovered()) {
        if (mine and !fold.?.pinned and fold.?.left == 0) fold.?.left = nowNs();
        return false;
    }
    if (menu != null or launcher != null or tray_menu != null or history != null or arranging != null or clip_bar != null) return false;
    if (mine) {
        fold.?.left = 0;
        return true;
    }
    if (fold) |f| if (f.pinned) return false;
    const key = if (kind == .apps) "fold:apps" else "fold:tray";
    const now = dvui.frameTimeNS();
    if (!b.hover_key.eql(key)) {
        b.hover_key = .of(key);
        b.hover_since = now;
    }
    const left_ns = @as(i128, set.hover_delay_ms) * std.time.ns_per_ms - (now - b.hover_since);
    if (left_ns > 0) dvui.timer(bw.data().id, @intCast(@divTrunc(left_ns, std.time.ns_per_us) + 1)) else fold = .{ .bar = bi, .kind = kind, .y = y, .n = n, .pinned = false };
    return true;
}

fn foldFrame(wins: *layer.Windows, shape: Fold) bool {
    const f = fold orelse return false;
    var buf: [64]Group = undefined;
    const b = &bars[f.bar];
    const spot = foldSpot(shape, shape.n);
    const origin: [2]f32 = if (shape.pinned) .{ 0, 0 } else .{ spot.r.x, spot.r.y };
    dragEvents(f.bar, origin);
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var keep = true;
    var box = dvui.overlay(@src(), .{ .rect = .{ .x = spot.r.x - origin[0], .y = spot.r.y - origin[1], .w = spot.r.w, .h = spot.r.h }, .background = true, .color_fill = .{ .color = hud.bg }, .border = .all(1), .color_border = .{ .color = hud.line }, .corners = .all(@floatFromInt(set.radius)), .padding = .all(fold_pad - 1) });
    const inside = box.data().borderRectScale().r;
    switch (f.kind) {
        .apps => {
            const groups = buildGroups(wins, f.bar, &buf);
            if (b.apps_n < groups.len) for (groups[b.apps_n..], 0..) |*g, i| {
                const at = foldCellRect(spot, i);
                const r = appCell(g, at, f.bar, origin);
                if (r.click) {
                    g.click(wins, f.bar);
                    keep = false;
                }
                if (r.right) {
                    keep = false;
                    menu = .{ .bar = f.bar, .key = .of(g.key()), .y = f.y, .at = .{ spot.r.x + at.x + at.w / 2, spot.r.y + at.y + at.h / 2 } };
                }
            };
        },
        .tray => {
            var i: usize = 0;
            for (tray_items[0..tray_n], 0..) |*it, k| {
                if (it.passive) continue;
                defer i += 1;
                if (i < b.tray_shown) continue;
                const r = trayCell(it, k, foldCellRect(spot, i - b.tray_shown), f.bar, f.y);
                if (r.click or r.right) keep = false;
            }
        },
    }
    box.deinit();
    if (f.pinned and leftMenu(inside)) keep = false;
    return keep;
}

fn foldCellRect(spot: FoldSpot, i: usize) dvui.Rect {
    return .{ .x = @as(f32, @floatFromInt(i % spot.cols)) * spot.pitch, .y = @as(f32, @floatFromInt(i / spot.cols)) * spot.pitch, .w = spot.pitch, .h = spot.pitch };
}

fn hover(b: *Bar, bi: usize, key: []const u8, r: ButtonResult, label: []const u8, g: ?*const Group) bool {
    if (menu != null or launcher != null or tray_menu != null or history != null or arranging != null) return false;
    if (grab) |x| if (x.active) return false;
    if (fold) |f| if (f.pinned) return false;
    const now = dvui.frameTimeNS();
    if (!b.hover_key.eql(key)) {
        b.hover_key = .of(key);
        b.hover_since = now;
    }
    const left_ns = @as(i128, set.hover_delay_ms) * std.time.ns_per_ms - (now - b.hover_since);
    if (left_ns > 0 and !(held != null and held.?.bar == bi and held.?.key.eql(key))) {
        dvui.timer(r.id, @intCast(@divTrunc(left_ns, std.time.ns_per_us) + 1));
        return true;
    }
    b.tip = makeTip(bi, key, r.y, label, g);
    return true;
}

fn makeTip(bi: usize, key: []const u8, y: f32, label: []const u8, g: ?*const Group) Tooltip {
    var t: Tooltip = .{ .bar = bi, .key = .of(key), .label = undefined, .label_len = @min(label.len, 160), .y = y, .w = 0, .h = 0 };
    @memcpy(t.label[0..t.label_len], label[0..t.label_len]);
    const size = dvui.themeGet().font_body.textSize(t.label[0..t.label_len]);
    t.w = @ceil(@min(size.w, 480) + 20);
    t.h = @ceil(size.h + 12);
    if (set.preview and previews != null) if (g) |grp| addShots(&t, grp, bars[bi].bounds, size.h);
    return t;
}

fn shotPad() u32 {
    return @intFromFloat(@max(0, tamamo_theme.current.space.card));
}

fn itemPad() u32 {
    return @intFromFloat(@max(0, tamamo_theme.current.space.part));
}

fn addShots(t: *Tooltip, g: *const Group, bounds: c.SDL_Rect, line_h: f32) void {
    const ps: u32 = @max(48, set.preview_size);
    const box_h = ps * 3 / 4;
    const scale = dvui.windowNaturalScale();
    const title_h: u32 = @max(close_size, @as(u32, @ceil(line_h)));
    const room: i64 = if (set.vertical()) bounds.h else bounds.w;
    var used: i64 = 2 * shotPad();
    var w: u32 = 0;
    var h: u32 = 0;
    for (g.wins[0..g.n]) |win| {
        if (t.shot_n == preview.max) break;
        const d = preview.fit(win.w, win.h, ps, box_h);
        const item_w = ps + 2 * itemPad();
        const item_h = title_h + shot_gap + d[1] + 2 * itemPad();
        const along: i64 = if (set.vertical()) item_h else item_w;
        const extra: i64 = if (t.shot_n == 0) along else along + item_gap;
        if (used + extra > room) break;
        used += extra;
        var s: Shot = .{ .tw = d[0], .th = d[1] };
        s.pw = @intFromFloat(@ceil(@as(f32, @floatFromInt(d[0])) * scale));
        s.ph = @intFromFloat(@ceil(@as(f32, @floatFromInt(d[1])) * scale));
        const u = win.uuidText();
        @memcpy(s.uuid[0..u.len], u);
        const title = if (win.titleText().len > 0) win.titleText() else g.name();
        s.title_len = @min(title.len, s.title.len);
        @memcpy(s.title[0..s.title_len], title[0..s.title_len]);
        t.shots[t.shot_n] = s;
        t.shot_n += 1;
        if (set.vertical()) {
            w = @max(w, item_w);
            h += item_h + (if (t.shot_n > 1) @as(u32, item_gap) else 0);
        } else {
            w += item_w + (if (t.shot_n > 1) @as(u32, item_gap) else 0);
            h = @max(h, item_h);
        }
    }
    if (t.shot_n == 0) return;
    t.w = w + 2 * shotPad();
    t.h = h + 2 * shotPad();
}

fn sameShots(a: *const Tooltip, b: *const Tooltip) bool {
    if (a.shot_n != b.shot_n) return false;
    for (a.shots[0..a.shot_n], b.shots[0..b.shot_n]) |x, y| {
        if (!std.mem.eql(u8, std.mem.sliceTo(&x.uuid, 0), std.mem.sliceTo(&y.uuid, 0))) return false;
        if (x.tw != y.tw or x.th != y.th or x.pw != y.pw) return false;
        if (!std.mem.eql(u8, x.title[0..x.title_len], y.title[0..y.title_len])) return false;
    }
    return true;
}

fn requestShots(w: Want) void {
    for (&thumbs) |*th| if (th.*) |old| {
        old.free();
        th.* = null;
    };
    const pv = previews orelse return;
    var targets: [preview.max]preview.Target = undefined;
    var n: usize = 0;
    if (w == .tooltip) {
        for (w.tooltip.shots[0..w.tooltip.shot_n]) |s| {
            targets[n] = .{ .uuid = s.uuid, .w = s.pw, .h = s.ph };
            n += 1;
        }
    }
    pv.request(targets[0..n]);
}

fn trayCount() usize {
    var n: usize = 0;
    for (tray_items[0..tray_n]) |it| {
        if (!it.passive) n += 1;
    }
    return n;
}

fn trayPart(b: *Bar, bi: usize, at: dvui.Rect) bool {
    var n: usize = 0;
    for (tray_items[0..tray_n]) |it| {
        if (!it.passive) n += 1;
    }
    const step = unit() / 2;
    const length = if (set.vertical()) at.h else at.w;
    const room: usize = @intFromFloat(@max(1, length / step + plates.slack));
    const folded = n > room;
    b.tray_shown = if (folded) room - 1 else n;
    const used = step * @as(f32, @floatFromInt(@min(n, room)));
    var from = at;
    if (set.vertical()) from.y += (length - used) / 2 else from.x += (length - used) / 2;
    var hovered_any = false;
    var i: usize = 0;
    for (tray_items[0..tray_n], 0..) |*it, k| {
        if (it.passive) continue;
        defer i += 1;
        if (i >= b.tray_shown) continue;
        const r = trayCell(it, k, cellAt(from, step, i), bi, null);
        if (r.hovered) {
            var key_buf: [128]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buf, "tray:{s}", .{it.key()}) catch "tray";
            const label = if (it.title.len > 0) it.title.get() else it.service.get();
            if (hover(b, bi, key, r, label, null)) hovered_any = true;
        }
    }
    if (folded) {
        if (foldCell(b, bi, .tray, cellAt(from, step, b.tray_shown), n - b.tray_shown, false)) hovered_any = true;
    } else dropFold(bi, .tray);
    return hovered_any;
}

fn trayCell(it: *tray_mod.Item, i: usize, at: dvui.Rect, bi: usize, pos: ?f32) ButtonResult {
    var bw: dvui.ButtonWidget = undefined;
    cell(&bw, @src(), i, at);
    var right = false;
    var middle = false;
    for (dvui.events()) |*e| {
        if (!bw.matchEvent(e)) continue;
        if (e.evt == .mouse and e.evt.mouse.action == .press) {
            if (e.evt.mouse.button == .right) {
                e.handle(@src(), bw.data());
                right = true;
            } else if (e.evt.mouse.button == .middle) {
                e.handle(@src(), bw.data());
                middle = true;
            }
        }
    }
    bw.processEvents();
    opened(&bw, if (tray_menu) |m| m.bar == bi and m.item.eql(&it.address()) else false);
    if (trayIcon(it)) |ic| picked(ic, @min(@as(f32, @floatFromInt(set.tray_icon_size)), @min(at.w, at.h) - 2)) else {
        dvui.labelNoFmt(@src(), firstChar(it.title.get()), .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{} });
    }
    const y = pos orelse alongRect(bw.data().borderRectScale().r);
    const r: ButtonResult = .{ .click = bw.clicked(), .right = right, .hovered = bw.hovered(), .y = y, .id = bw.data().id };
    bw.deinit();
    const pt = screenPoint(bi, y);
    const t = tray orelse return r;
    const has_menu = it.menu.len > 0;
    if (r.click or right) {
        closeMenus();
        if (has_menu and (right or it.item_is_menu)) {
            tray_menu = .{ .bar = bi, .item = it.address(), .y = y, .after = t.menu_generation };
            t.openMenu(it.address());
        } else if (right) t.context(it.address(), pt[0], pt[1]) else t.activate(it.address(), pt[0], pt[1]);
    }
    if (middle) t.secondary(it.address(), pt[0], pt[1]);
    return r;
}

fn trayMenuFrame(m: TrayMenu) bool {
    const t = tray orelse return false;
    var entries: [tray_mod.max_entries]tray_mod.MenuEntry = undefined;
    t.lock();
    const n = t.entry_n;
    @memcpy(entries[0..n], t.entries[0..n]);
    t.unlock();

    var keep = true;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, placeBox(m.y, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .all(tamamo_theme.current.space.part), .min_size_content = .{ .w = 160 } }));
    for (entries[0..n], 0..) |e, i| {
        if (e.separator) {
            const first = for (entries[0..i]) |p| {
                if (!p.separator) break false;
            } else true;
            const last = for (entries[i + 1 .. n]) |p| {
                if (!p.separator) break false;
            } else true;
            if (first or last or entries[i - 1].separator) continue;
            _ = dvui.separator(@src(), .{ .id_extra = i, .expand = .horizontal, .margin = .{ .y = 4, .h = 4 } });
            continue;
        }
        var label_buf: [200]u8 = undefined;
        const indent = "      ";
        const mark: []const u8 = if (e.toggle) |on| (if (on) "✓ " else "   ") else "";
        const label = std.fmt.bufPrint(&label_buf, "{s}{s}{s}", .{ indent[0..@min(indent.len, @as(usize, e.depth) * 3)], mark, e.label.get() }) catch e.label.get();
        if (!e.enabled) {
            dvui.labelNoFmt(@src(), label, .{}, .{ .id_extra = i, .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 }, .color_text = .{ .color = tamamo_theme.current.text_disabled } });
            continue;
        }
        if (menuItem(label, i)) {
            t.clickMenu(m.item, e.id);
            keep = false;
        }
    }
    if (n == 0) dvui.labelNoFmt(@src(), "(空)", .{}, .{ .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 } });
    const inside = box.data().borderRectScale().r;
    box.deinit();
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |mm| if (mm.action == .press and !inside.contains(mm.p)) {
                keep = false;
            },
            .key => |k| if (k.action == .down and k.code == .escape) {
                keep = false;
            },
            else => {},
        }
    }
    return keep;
}

fn sameWant(a: Want, b: Want) bool {
    return switch (a) {
        .none => b == .none,
        .tooltip => |t| b == .tooltip and t.bar == b.tooltip.bar and t.key.eql(b.tooltip.key.text()) and t.y == b.tooltip.y and std.mem.eql(u8, t.label[0..t.label_len], b.tooltip.label[0..b.tooltip.label_len]) and sameShots(&t, &b.tooltip),
        .menu => |m| b == .menu and m.bar == b.menu.bar and m.key.eql(b.menu.key.text()) and m.y == b.menu.y and m.blank == b.menu.blank and std.meta.eql(m.at, b.menu.at),
        .fold => |f| b == .fold and f.bar == b.fold.bar and f.kind == b.fold.kind and f.y == b.fold.y and f.n == b.fold.n and f.pinned == b.fold.pinned,
        .launcher => |l| b == .launcher and b.launcher == l,
        .history => |l| b == .history and b.history == l,
        .arranging => |l| b == .arranging and b.arranging == l,
        .switcher => |l| b == .switcher and b.switcher == l,
        .ring => |r| b == .ring and std.meta.eql(r, b.ring),
        .clips => |l| b == .clips and b.clips == l,
        .asking => |x| b == .asking and std.meta.eql(x, b.asking),
        .quitting => |l| b == .quitting and b.quitting == l,
        .tray_menu => |m| b == .tray_menu and m.bar == b.tray_menu.bar and m.item.eql(&b.tray_menu.item) and m.after == b.tray_menu.after,
    };
}

var motion_ms: i32 = 0;
var popup_soft = false;
var leaving: [4]?*popup.Popup = @splat(null);

fn openPopup(shell: *layer.Shell, opts: layer.SurfaceOptions, id: usize) ?*popup.Popup {
    var o = opts;
    o.see_through = popup_soft;
    const p = popup.Popup.create(gpa, io, shell, o, &wakeLoop, true, id) orelse return null;
    if (!popup_soft) return p;
    p.enter(nowNs(), switch (want) {
        .asking, .quitting, .switcher, .clips => .{ 0, 12 },
        .menu => |m| if (m.at != null) .{ 0, -8 } else fromPanel(),
        else => fromPanel(),
    });
    return p;
}

fn fromPanel() [2]i32 {
    return switch (set.side) {
        .right => .{ 12, 0 },
        .left => .{ -12, 0 },
        .top => .{ 0, -12 },
        .bottom => .{ 0, 12 },
    };
}

extern "c" fn malloc_trim(pad: usize) c_int;
const trim_wait = 3 * std.time.ns_per_s;
var trim_at: i128 = 0;

fn drop(p: *popup.Popup) void {
    p.destroy(gpa);
    trim_at = nowNs() + trim_wait;
}

fn giveBack() ?i128 {
    if (trim_at == 0) return null;
    const rest = trim_at - nowNs();
    if (rest > 0) return rest;
    trim_at = 0;
    _ = malloc_trim(0);
    return null;
}

fn letGo(p: *popup.Popup) void {
    const free = for (&leaving) |*x| {
        if (x.* == null) break x;
    } else return drop(p);
    free.* = p;
    p.leave(nowNs());
}

fn stepMotion() bool {
    const now = nowNs();
    var on = false;
    for ([_]?*popup.Popup{ popup_win, notes_win }) |x| if (x) |p| if (p.step(now, motion_ms)) {
        on = true;
    };
    for (&leaving) |*x| if (x.*) |p| if (p.step(now, @divTrunc(motion_ms * 2, 3))) {
        on = true;
    } else {
        drop(p);
        x.* = null;
    };
    return on;
}

fn syncPopup(shell: *layer.Shell) void {
    if (sameWant(want, shown) or nowNs() < popup_after) return;
    popup_soft = motion_ms > 0 and shell.fades != null and std.meta.activeTag(want) != std.meta.activeTag(shown) and want != .ring;
    if (popup_win) |p| if (popup_soft and shown != .ring) letGo(p) else drop(p);
    popup_win = null;
    if (shown == .fold) if (grab) |g| if (g.in_fold) {
        grab = null;
    };
    const had_shots = shown == .tooltip and shown.tooltip.shot_n > 0;
    shown = want;
    tip_inside = false;
    if (tip_left_ns == 0 and held != null) tip_left_ns = nowNs();
    if (had_shots or (want == .tooltip and want.tooltip.shot_n > 0)) requestShots(want);
    switch (want) {
        .none => {},
        .tooltip => |t| {
            const bounds = bars[t.bar].bounds;
            const away = edge() + gap;
            const pos: i32 = @intFromFloat(t.y);
            const A = layer.Anchor;
            var anchor: u32 = 0;
            var margin: [4]i32 = .{ 0, 0, 0, 0 };
            if (set.vertical()) {
                const top = std.math.clamp(pos - @as(i32, @intCast(t.h / 2)), 0, @max(0, bounds.h - @as(i32, @intCast(t.h))));
                anchor = A.top | (if (set.side == .right) A.right else A.left);
                margin = if (set.side == .right) .{ top, away, 0, 0 } else .{ top, 0, 0, away };
            } else {
                const left = std.math.clamp(pos - @as(i32, @intCast(t.w / 2)), 0, @max(0, bounds.w - @as(i32, @intCast(t.w))));
                anchor = A.left | (if (set.side == .bottom) A.bottom else A.top);
                margin = if (set.side == .bottom) .{ 0, 0, away, left } else .{ away, 0, 0, left };
            }
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-tooltip",
                .output = bars[t.bar].output,
                .anchor = anchor,
                .width = t.w,
                .height = t.h,
                .click_through = t.shot_n == 0,
                .margin = margin,
            }, 100);
        },
        .menu => |m| {
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-menu",
                .output = m.output orelse bars[m.bar].output,
                .keyboard = 1,
            }, 101);
        },
        .fold => |f| {
            const o = foldSpot(f, f.n).r;
            popup_win = openPopup(shell, if (f.pinned) .{
                .layer = .overlay,
                .namespace = "tamamo-panel-fold",
                .output = bars[f.bar].output,
                .keyboard = 1,
            } else .{
                .layer = .overlay,
                .namespace = "tamamo-panel-fold",
                .output = bars[f.bar].output,
                .anchor = layer.Anchor.top | layer.Anchor.left,
                .width = @intFromFloat(o.w),
                .height = @intFromFloat(o.h),
                .margin = .{ @intFromFloat(o.y), 0, 0, @intFromFloat(o.x) },
            }, 114);
        },
        .tray_menu => |m| {
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-traymenu",
                .output = bars[m.bar].output,
                .keyboard = 1,
            }, 103);
        },
        .ring => |r| {
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-ring",
                .output = bars[@min(r.bar, bar_n - 1)].output,
                .keyboard = if (r.grab) 1 else 0,
                .click_through = true,
            }, 107);
        },
        .quitting => |bi| {
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-quit",
                .output = bars[bi].output,
                .anchor = layer.Anchor.bottom,
                .width = 480,
                .height = 142,
                .margin = .{ 0, 0, if (set.side == .bottom) edge() + 24 else 24, 0 },
            }, 112);
        },
        .asking => |x| {
            password.clear();
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-password",
                .output = bars[x.bar].output,
                .keyboard = 1,
            }, 111);
        },
        .clips => |bi| {
            clip_query = @splat(0);
            clip_at = 0;
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-clipboard",
                .output = bars[bi].output,
                .keyboard = 1,
            }, 110);
        },
        .switcher => |bi| {
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-switcher",
                .output = bars[@min(bi, bar_n - 1)].output,
                .click_through = true,
            }, 106);
        },
        .history => |bi| {
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-history",
                .output = bars[bi].output,
                .keyboard = 1,
            }, 105);
        },
        .arranging => |bi| {
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-arrange",
                .output = bars[bi].output,
                .keyboard = 1,
            }, 113);
        },
        .launcher => |bi| {
            query_buf = @splat(0);
            app_menu = null;
            const stamp = pins.appsStamp(home);
            if (apps != null and stamp != apps_stamp) finder = .init(gpa, io);
            if (apps == null or stamp != apps_stamp) apps = pins.listApps(gpa, io, home);
            apps_stamp = stamp;
            popup_win = openPopup(shell, .{
                .layer = .overlay,
                .namespace = "tamamo-panel-launcher",
                .output = bars[bi].output,
                .keyboard = 1,
            }, 102);
        },
    }
    if (popup_win != null or want == .none) return;
    shown = .none;
    popup_after = nowNs() + again_ns;
}

fn wrapBody(card: *Card, font: dvui.Font, width: f32) void {
    const text = card.note.body.get();
    var i: usize = 0;
    card.line_n = 0;
    while (i < text.len and card.line_n < card_lines) {
        if (text[i] == '\n' or text[i] == ' ') {
            i += 1;
            continue;
        }
        const rest = text[i..];
        const stop = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
        var end: usize = stop;
        _ = font.textSizeEx(rest[0..stop], .{ .max_width = width, .end_idx = &end });
        if (end == 0) end = std.unicode.utf8ByteSequenceLength(rest[0]) catch 1;
        if (end < stop and rest[end] < 0x80 and rest[end] != ' ') if (std.mem.findScalarLast(u8, rest[0..end], ' ')) |sp| if (sp > 0) {
            end = sp;
        };
        if (card.line_n == card_lines - 1) end = stop;
        card.lines[card.line_n] = .{ @intCast(i), @intCast(i + end) };
        card.line_n += 1;
        i += end;
    }
}

fn cardPad() f32 {
    return @max(1, tamamo_theme.current.space.card + 4);
}

fn noteFonts() [2]dvui.Font {
    const body = dvui.themeGet().font_body;
    return .{ body.withWeight(.bold).withSize(body.size - 1), tamamo_theme.ui.small() };
}

fn layoutCards() void {
    const cc = center orelse return;
    cc.lock();
    defer cc.unlock();
    if (cc.generation == cards_gen) return;
    cards_gen = cc.generation;
    cards_dirty = true;
    card_n = cc.note_n;
    const fonts = noteFonts();
    for (cc.notes[0..card_n], cards[0..card_n]) |n, *card| {
        card.* = .{ .note = n };
        wrapBody(card, fonts[1], card_w - 2 * cardPad() - card_icon - 10 - 30);
        const text_h = @ceil(fonts[0].textHeight()) + 4 + @ceil(fonts[1].textHeight()) * @as(f32, @floatFromInt(card.line_n));
        card.h = 2 * cardPad() + @max(card_icon, text_h + @as(f32, if (n.value != null) 10 else 0)) + @as(f32, if (n.action_n > 0) 48 else 0);
    }
}

fn syncNotes(shell: *layer.Shell) void {
    if (!cards_dirty or nowNs() < cards_after) return;
    cards_dirty = false;
    const soft = motion_ms > 0 and shell.fades != null and (notes_win == null or card_n == 0);
    if (notes_win) |p| if (soft) letGo(p) else drop(p);
    notes_win = null;
    notes_inside = false;
    if (card_n == 0) return;
    var h: f32 = -card_gap;
    for (cards[0..card_n]) |card| h += card.h + card_gap;
    const A = layer.Anchor;
    const at = notes_set.corner;
    const up = at == .top_left or at == .top_right;
    const on_left = at == .top_left or at == .bottom_left;
    const near = struct {
        fn near(side: config.Side) i32 {
            return if (set.side == side) edge() + 12 else 12;
        }
    }.near;
    notes_win = popup.Popup.create(gpa, io, shell, .{
        .layer = .overlay,
        .namespace = "tamamo-notify",
        .output = bars[0].output,
        .anchor = @as(u32, if (up) A.top else A.bottom) | @as(u32, if (on_left) A.left else A.right),
        .width = card_w,
        .height = @ceil(h),
        .margin = .{ near(.top), near(.right), near(.bottom), near(.left) },
        .see_through = soft,
    }, &wakeLoop, true, 104);
    if (notes_win) |p| {
        if (soft) p.enter(nowNs(), .{ if (on_left) -20 else 20, 0 });
        return;
    }
    cards_dirty = true;
    cards_after = nowNs() + again_ns;
}

fn noteIcon(n: *const notify.Note) ?icons.Icon {
    const raw = n.icon.get();
    const name = if (std.mem.startsWith(u8, raw, "file://")) path: {
        const copy = dvui.currentWindow().arena().dupe(u8, raw["file://".len..]) catch break :path "";
        break :path std.Uri.percentDecodeInPlace(copy);
    } else raw;
    if (name.len > 0) if (finder.find(name, n.desktop.get())) |ic| return ic;
    if (n.desktop.len > 0) if (finder.find(n.desktop.get(), n.desktop.get())) |ic| return ic;
    if (n.app.len > 0) if (finder.find(n.app.get(), n.app.get())) |ic| return ic;
    return finder.find("dialog-information", "") orelse finder.find("preferences-desktop-notification", "");
}

fn notesFrame() void {
    const cc = center orelse return;
    const fonts = noteFonts();
    var column = dvui.box(@src(), .{}, .{ .expand = .both });
    defer column.deinit();
    for (cards[0..card_n], 0..) |*card, i| {
        const n = &card.note;
        var box = dvui.box(@src(), .{}, .{
            .id_extra = n.id,
            .expand = .horizontal,
            .min_size_content = .{ .w = 0, .h = card.h - 2 * cardPad() },
            .max_size_content = .height(card.h - 2 * cardPad()),
            .margin = .{ .y = if (i == 0) 0 else card_gap },
            .padding = .all(cardPad() - 1),
            .background = true,
            .style = .window,
            .border = .all(1),
            .color_border = .{ .color = if (n.critical) dvui.themeGet().err.border orelse dvui.themeGet().focus else dvui.themeGet().border },
            .corners = .all(tamamo_theme.current.radius.card),
        });
        defer box.deinit();
        {
            var top = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            defer top.deinit();
            if (n.image_w > 0) {
                const size: dvui.Size = .all(card_icon);
                const px = n.image[0 .. n.image_w * n.image_h * 4];
                _ = dvui.image(@src(), .{ .source = .{ .pixelsPMA = .{ .rgba = @ptrCast(px), .width = n.image_w, .height = n.image_h, .invalidation = .always } }, .shrink = .ratio }, .{ .min_size_content = size, .max_size_content = .size(size), .margin = .{ .w = 10 } });
            } else if (noteIcon(n)) |ic| {
                const size: dvui.Size = .all(card_icon);
                _ = dvui.image(@src(), .{ .source = iconSource(ic), .shrink = .ratio }, .{ .min_size_content = size, .max_size_content = .size(size), .margin = .{ .w = 10 } });
            }
            if (dvui.buttonIcon(@src(), "閉じる", dvui.entypo.cross, .{}, .{}, .{ .gravity_x = 1, .min_size_content = .all(12), .padding = .all(tamamo_theme.current.space.part), .margin = .{} })) cc.close(n.id, .dismissed);
            var texts = dvui.box(@src(), .{}, .{ .expand = .horizontal });
            defer texts.deinit();
            dvui.labelNoFmt(@src(), n.summary.get(), .{}, .{ .font = fonts[0], .padding = .{}, .margin = .{ .h = 4 }, .expand = .horizontal });
            if (n.value) |v| {
                var line = dvui.box(@src(), .{}, .{ .expand = .horizontal, .min_size_content = .{ .w = 0, .h = 6 }, .background = true, .color_fill = .{ .color = dvui.themeGet().color(.control, .fill) }, .corners = .all(3) });
                defer line.deinit();
                var part = line.data().contentRectScale().r;
                part.w = part.w * @as(f32, @floatFromInt(v)) / 100;
                if (v > 0) part.fill(.all(3 * line.data().contentRectScale().s), .{ .color = .{ .color = dvui.themeGet().focus } });
            }
            for (card.lines[0..card.line_n], 0..) |l, k| dvui.labelNoFmt(@src(), n.body.get()[l[0]..l[1]], .{}, .{ .id_extra = k, .font = fonts[1], .padding = .{}, .expand = .horizontal });
        }
        if (n.action_n > 0) {
            var row = dvui.box(@src(), .{ .dir = .horizontal, .equal_space = true }, .{ .expand = .horizontal, .margin = .{ .y = 8 } });
            defer row.deinit();
            for (n.actions[0..n.action_n], 0..) |a, k| {
                if (dvui.button(@src(), a.label.get(), .{}, .{ .id_extra = k, .font = fonts[1], .expand = .horizontal, .padding = .{ .x = 8, .y = 4, .w = 8, .h = 4 }, .margin = .{ .x = if (k == 0) 0 else 6 } })) cc.invoke(n.id, a.key.get());
            }
        }
        if (dvui.clicked(box.data(), .{})) {
            if (n.clickable) cc.invoke(n.id, "default") else cc.close(n.id, .dismissed);
        }
    }
}

fn findWindow(wins: *layer.Windows, uuid: []const u8) ?*layer.Window {
    for (wins.list.items) |w| if (std.mem.eql(u8, w.uuidText(), uuid)) return w;
    return null;
}

fn tooltipFrame(t: *const Tooltip, wins: *layer.Windows) void {
    if (t.shot_n == 0) {
        var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .{ .x = 9, .y = 5, .w = 9, .h = 5 } });
        defer box.deinit();
        dvui.labelNoFmt(@src(), t.label[0..t.label_len], .{}, .{ .padding = .{}, .gravity_y = 0.5 });
        return;
    }
    if (previews) |pv| for (0..t.shot_n) |i| if (pv.take(i)) |nt| {
        if (thumbs[i]) |old| old.free();
        thumbs[i] = nt;
    };
    const dir: dvui.enums.Direction = if (set.vertical()) .vertical else .horizontal;
    var box = dvui.box(@src(), .{ .dir = dir }, .{ .expand = .both, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .all(@floatFromInt(shotPad())) });
    defer box.deinit();
    const ps: f32 = @floatFromInt(@max(48, set.preview_size));
    for (t.shots[0..t.shot_n], 0..) |s, i| {
        const m: dvui.Rect = if (i == 0) .{} else if (set.vertical()) .{ .y = item_gap } else .{ .x = item_gap };
        var item: dvui.ButtonWidget = undefined;
        item.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .margin = m, .padding = .all(@floatFromInt(itemPad())), .corners = .all(tamamo_theme.current.radius.control), .style = .window, .background = true, .min_size_content = .{ .w = ps }, .max_size_content = .{ .w = ps, .h = 10000 } });
        item.processHover();
        item.drawBackground();
        var vbox = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
        var closed = false;
        {
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .min_size_content = .{ .h = close_size } });
            defer row.deinit();
            dvui.labelNoFmt(@src(), s.title[0..s.title_len], .{}, .{ .padding = .{}, .gravity_y = 0.5, .max_size_content = .{ .w = ps - close_size - 4, .h = 1000 } });
            if (dvui.buttonIcon(@src(), "閉じる", dvui.entypo.cross, .{ .draw_focus = false }, .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .margin = .{}, .padding = .all(tamamo_theme.current.space.part - 1), .corners = .all(tamamo_theme.current.radius.part), .min_size_content = .{ .w = close_size - 6, .h = close_size - 6 } })) closed = true;
        }
        const size: dvui.Size = .{ .w = @floatFromInt(s.tw), .h = @floatFromInt(s.th) };
        const opts: dvui.Options = .{ .margin = .{ .y = shot_gap }, .gravity_x = 0.5, .min_size_content = size, .max_size_content = .size(size) };
        if (thumbs[i]) |th| {
            _ = dvui.image(@src(), .{ .source = .{ .pixelsPMA = .{ .rgba = @ptrCast(th.pixels), .width = th.w, .height = th.h, .invalidation = .always } }, .shrink = .ratio }, opts);
        } else {
            var o = opts;
            o.background = true;
            o.style = .control;
            o.corners = .all(tamamo_theme.current.radius.part);
            var ph = dvui.box(@src(), .{}, o);
            ph.deinit();
        }
        vbox.deinit();
        item.processEvents();
        const clicked = item.clicked();
        item.deinit();
        const uuid = std.mem.sliceTo(&s.uuid, 0);
        if (closed) {
            if (findWindow(wins, uuid)) |w| w.close();
        } else if (clicked) {
            if (findWindow(wins, uuid)) |w| w.activate();
            held = null;
            for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
        }
    }
}

const arrange_pictures = [_]struct { []const u8, []const [4]f32, link.Shape }{
    .{ "左右に2つ", &.{ .{ 0, 0, 0.5, 1 }, .{ 0.5, 0, 0.5, 1 } }, .two },
    .{ "1つを大きく", &.{ .{ 0, 0, 0.6, 1 }, .{ 0.6, 0, 0.4, 0.5 }, .{ 0.6, 0.5, 0.4, 0.5 } }, .main },
    .{ "3つ並べる", &.{ .{ 0, 0, 1.0 / 3.0, 1 }, .{ 1.0 / 3.0, 0, 1.0 / 3.0, 1 }, .{ 2.0 / 3.0, 0, 1.0 / 3.0, 1 } }, .three },
    .{ "4つに分ける", &.{ .{ 0, 0, 0.5, 0.5 }, .{ 0.5, 0, 0.5, 0.5 }, .{ 0, 0.5, 0.5, 0.5 }, .{ 0.5, 0.5, 0.5, 0.5 } }, .four },
};

fn picture(r: dvui.Rect.Physical, spots: []const [4]f32, space: f32, color: dvui.Color) void {
    for (spots) |p| (dvui.Rect.Physical{ .x = r.x + p[0] * (r.w + space), .y = r.y + p[1] * (r.h + space), .w = p[2] * (r.w + space) - space, .h = p[3] * (r.h + space) - space }).fill(.round(space), .{ .color = .{ .color = color } });
}

fn arrangeButton(bi: usize, at: dvui.Rect) bool {
    const open = arranging == bi;
    var bw: dvui.ButtonWidget = undefined;
    cell(&bw, @src(), 0, at);
    defer bw.deinit();
    bw.processEvents();
    opened(&bw, open);
    const rs = bw.data().contentRectScale();
    const w = 18 * rs.s;
    const h = 14 * rs.s;
    picture(.{ .x = rs.r.x + (rs.r.w - w) / 2, .y = rs.r.y + (rs.r.h - h) / 2, .w = w, .h = h }, arrange_pictures[1][1], 2 * rs.s, hud.ink);
    arrange_pos = alongRect(rs.r);
    if (bw.clicked()) {
        closeMenus();
        arranging = if (open) null else bi;
    }
    return false;
}

fn arrangeFrame(wins: *layer.Windows, bi: usize) bool {
    var keep = true;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, placeBox(arrange_pos, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .padding = .all(tamamo_theme.current.space.card) }));
    for (0..2) |line| {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = line });
        defer row.deinit();
        for (arrange_pictures[line * 2 ..][0..2], line * 2..) |it, i| {
            var bw: dvui.ButtonWidget = undefined;
            bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .style = .control, .background = false, .margin = .all(2), .padding = .all(tamamo_theme.current.space.part + 6), .corners = .all(tamamo_theme.current.radius.control) });
            bw.processEvents();
            bw.drawBackground();
            {
                var column = dvui.box(@src(), .{}, .{});
                defer column.deinit();
                var spot = dvui.box(@src(), .{}, .{ .gravity_x = 0.5, .min_size_content = .{ .w = 96, .h = 60 }, .margin = .{ .h = 8 } });
                const rs = spot.data().contentRectScale();
                spot.deinit();
                picture(rs.r, it[1], 4 * rs.s, if (bw.hovered()) dvui.themeGet().focus else dvui.themeGet().color(.control, .text).opacity(0.4));
                dvui.labelNoFmt(@src(), it[0], .{ .align_x = 0.5 }, .{ .gravity_x = 0.5, .padding = .{}, .min_size_content = .{ .w = 110 }, .font = tamamo_theme.ui.fine() });
            }
            const click = bw.clicked();
            bw.deinit();
            if (click) {
                const o = bars[bi].bounds;
                wins.send(.{ .arrange = .{ .shape = it[2], .x = o.x + @divTrunc(o.w, 2), .y = o.y + @divTrunc(o.h, 2) } });
                keep = false;
            }
        }
    }
    const inside = box.data().borderRectScale().r;
    box.deinit();
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |m| if (m.action == .press and !inside.contains(m.p)) {
                keep = false;
            },
            .key => |k| if (k.action == .down and k.code == .escape) {
                keep = false;
            },
            else => {},
        }
    }
    return keep;
}

fn menuItem(label: []const u8, idx: usize) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = idx, .expand = .horizontal, .style = .control, .background = false, .margin = .{}, .padding = .{ .x = 10, .y = 6, .w = 10, .h = 6 }, .corners = .all(tamamo_theme.current.radius.part) });
    bw.processEvents();
    bw.drawBackground();
    dvui.labelNoFmt(@src(), label, .{}, bw.style().strip().override(.{ .gravity_x = 0, .gravity_y = 0.5, .max_size_content = .{ .w = 360, .h = 1000 } }));
    const click = bw.clicked();
    bw.deinit();
    return click;
}

fn iconSource(ic: icons.Icon) dvui.ImageSource {
    return switch (ic) {
        .image => |bytes| .{ .imageFile = .{ .bytes = bytes, .name = "icon" } },
        .pixels => |p| .{ .pixelsPMA = .{ .rgba = @ptrCast(p.rgba), .width = p.width, .height = p.height, .invalidation = .bytes } },
    };
}

extern "c" fn readlink(path: [*:0]const u8, buf: [*]u8, size: usize) isize;

fn openSettings(wins: *layer.Windows, bi: usize) void {
    var buf: [512]u8 = undefined;
    var exec: []const u8 = "tamamo-settings panel";
    const n = readlink("/proc/self/exe", &buf, buf.len - 32);
    if (n > 0) {
        const dir = std.fs.path.dirname(buf[0..@intCast(n)]) orelse "";
        var out: [560]u8 = undefined;
        if (std.fmt.bufPrint(&out, "{s}/tamamo-settings panel", .{dir})) |p| {
            @memcpy(buf[0..p.len], p);
            exec = buf[0..p.len];
        } else |_| {}
    }
    launchAt(wins, middleOf(bi), .{ .id = "tamamo-settings", .path = "", .exec = exec });
}

fn launcherButton(wins: *layer.Windows, bi: usize, at: dvui.Rect) bool {
    const open = launcher == bi;
    var bw: dvui.ButtonWidget = undefined;
    cell(&bw, @src(), 0, at);
    defer bw.deinit();
    for (dvui.events()) |*e| {
        if (!bw.matchEvent(e)) continue;
        if (e.evt == .mouse and e.evt.mouse.button == .right and e.evt.mouse.action == .press) {
            e.handle(@src(), bw.data());
            openSettings(wins, bi);
        }
    }
    bw.processEvents();
    opened(&bw, open);
    if (finder.find("start-here-kde", "") orelse finder.find("start-here", "") orelse finder.find("application-menu", "")) |ic| {
        picked(ic, @min(@as(f32, @floatFromInt(set.icon_size)), @min(at.w, at.h)));
    } else dvui.labelNoFmt(@src(), "≡", .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{} });
    launcher_pos = alongRect(bw.data().borderRectScale().r);
    if (bw.clicked()) {
        closeMenus();
        openPower(false);
        launcher = if (open) null else bi;
    }
    return false;
}

fn appRow(app: pins.Pin, idx: usize, first: bool) bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = idx, .expand = .horizontal, .style = if (first) .highlight else .control, .background = first, .margin = .{}, .padding = .{ .x = 8, .y = 5, .w = 8, .h = 5 }, .corners = .all(tamamo_theme.current.radius.part) });
    if (app_menu == null) {
        for (dvui.events()) |*e| {
            if (e.handled or e.evt != .mouse or e.evt.mouse.button != .right or e.evt.mouse.action != .press) continue;
            if (!bw.matchEvent(e)) continue;
            e.handle(@src(), bw.data());
            const at = e.evt.mouse.p.toNatural();
            app_menu = .{ .app = app, .at = .{ at.x, at.y } };
        }
        bw.processEvents();
    }
    bw.drawBackground();
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        const size: dvui.Size = .{ .w = @floatFromInt(set.icon_size), .h = @floatFromInt(set.icon_size) };
        if (if (bw.data().visible()) finder.find(app.icon, app.id) orelse finder.find("application-x-executable", "") else null) |ic| {
            _ = dvui.image(@src(), .{ .source = iconSource(ic), .shrink = .ratio }, .{ .gravity_y = 0.5, .min_size_content = size, .max_size_content = .size(size), .margin = .{ .w = 10 } });
        } else {
            _ = dvui.spacer(@src(), .{ .min_size_content = size, .margin = .{ .w = 10 } });
        }
        const label = if (app.name.len > 0) app.name else app.id;
        var texts = dvui.box(@src(), .{}, .{ .expand = .horizontal, .gravity_y = 0.5 });
        defer texts.deinit();
        dvui.labelNoFmt(@src(), label, .{}, bw.style().strip().override(.{ .expand = .horizontal, .padding = .{} }));
        if (app.role.len > 0 and !std.ascii.eqlIgnoreCase(app.role, label)) {
            const before = dvui.alpha(0.65);
            defer dvui.alphaSet(before);
            dvui.labelNoFmt(@src(), app.role, .{}, bw.style().strip().override(.{ .expand = .horizontal, .padding = .{}, .font = tamamo_theme.ui.fine() }));
        }
    }
    const click = bw.clicked();
    bw.deinit();
    return click;
}

const Match = enum { name, role, none };

fn matchOf(app: pins.Pin, q: []const u8) Match {
    if (q.len == 0) return .name;
    if (std.ascii.findIgnoreCase(app.name, q) != null or std.ascii.findIgnoreCase(app.id, q) != null) return .name;
    for ([_][]const u8{ app.role, app.words, app.plain_name, app.plain_kind }) |text| if (std.ascii.findIgnoreCase(text, q) != null) return .role;
    return .none;
}

fn bellButton(bi: usize, at: dvui.Rect) bool {
    const cc = center orelse return false;
    const open = history == bi;
    var bw: dvui.ButtonWidget = undefined;
    cell(&bw, @src(), 0, at);
    defer bw.deinit();
    bw.processEvents();
    opened(&bw, open);
    const r = bw.data().borderRectScale().r;
    dvui.icon(@src(), "通知", dvui.entypo.bell, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .min_size_content = .all(16) });
    if (cc.unseen > 0) {
        const d = 7 * bw.data().borderRectScale().s;
        (dvui.Rect.Physical{ .x = r.x + r.w * 0.5 + d * 0.6, .y = r.y + r.h * 0.5 - d * 1.4, .w = d, .h = d }).fill(.round(d / 2), .{ .color = .{ .color = dvui.themeGet().focus } });
    }
    history_pos = alongRect(r);
    if (bw.clicked()) {
        closeMenus();
        history = if (open) null else bi;
        cc.unseen = 0;
    }
    return false;
}

fn ago(buf: []u8, at: i64) []const u8 {
    const s = @max(0, time(null) - at);
    if (s < 60) return "たった今";
    if (s < 3600) return std.fmt.bufPrint(buf, "{d}分前", .{@as(u64, @intCast(@divTrunc(s, 60)))}) catch "";
    if (s < 86400) return std.fmt.bufPrint(buf, "{d}時間前", .{@as(u64, @intCast(@divTrunc(s, 3600)))}) catch "";
    return std.fmt.bufPrint(buf, "{d}日前", .{@as(u64, @intCast(@divTrunc(s, 86400)))}) catch "";
}

fn historyFrame() bool {
    const cc = center orelse return false;
    var keep = true;
    const fonts = noteFonts();
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, placeBox(history_pos, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .padding = .all(tamamo_theme.current.space.card), .min_size_content = .{ .w = 360, .h = 460 }, .max_size_content = .{ .w = 360, .h = 460 } }));
    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .h = 6 } });
        defer head.deinit();
        if (tamamo_theme.ui.pressTwice(@src(), "", "全部消す", "もう一度押すと消す", .{ .font = fonts[1], .gravity_x = 1, .padding = .{ .x = 8, .y = 3, .w = 8, .h = 3 } })) {
            cc.forget();
            keep = false;
        }
        dvui.labelNoFmt(@src(), "過ぎた通知", .{}, .{ .font = fonts[0], .expand = .horizontal, .gravity_y = 0.5, .padding = .{ .x = 4 } });
    }
    {
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both });
        defer scroll.deinit();
        cc.lock();
        defer cc.unlock();
        cc.unseen = 0;
        var i = cc.past_n;
        while (i > 0) {
            i -= 1;
            const n = &cc.past[i];
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .background = true, .style = .control, .corners = .all(tamamo_theme.current.radius.control), .padding = .all(tamamo_theme.current.space.card), .margin = .{ .x = 2, .y = 2, .w = 4, .h = 4 } });
            defer row.deinit();
            const name: notify.Note = .{ .app = n.app, .icon = n.icon, .desktop = n.desktop };
            if (noteIcon(&name)) |ic| {
                const size: dvui.Size = .all(24);
                _ = dvui.image(@src(), .{ .source = iconSource(ic), .shrink = .ratio }, .{ .min_size_content = size, .max_size_content = .size(size), .margin = .{ .w = 8 } });
            }
            var texts = dvui.box(@src(), .{}, .{ .expand = .horizontal });
            defer texts.deinit();
            {
                var top = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
                defer top.deinit();
                var buf: [32]u8 = undefined;
                dvui.labelNoFmt(@src(), ago(&buf, n.at), .{}, .{ .font = tamamo_theme.ui.fine(), .gravity_x = 1, .gravity_y = 0.5, .padding = .{ .x = 6 } });
                dvui.labelNoFmt(@src(), n.summary.get(), .{}, .{ .font = tamamo_theme.ui.small().withWeight(.bold), .expand = .horizontal, .padding = .{} });
            }
            if (n.body.len > 0) {
                var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .background = false, .padding = .{}, .margin = .{ .y = 2 }, .font = tamamo_theme.ui.fine() });
                tl.addText(n.body.get(), .{});
                tl.deinit();
            }
        }
    }
    const inside = box.data().borderRectScale().r;
    box.deinit();
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |m| if (m.action == .press and !inside.contains(m.p)) {
                keep = false;
            },
            .key => |k| if (k.action == .down and k.code == .escape) {
                keep = false;
            },
            else => {},
        }
    }
    return keep;
}

var power_icon: ?icons.Icon = null;

fn powerIcon() ?icons.Icon {
    if (power_icon) |ic| return ic;
    const svg = finder.svg orelse return null;
    const col = dvui.themeGet().color(.window, .text);
    var buf: [320]u8 = undefined;
    const text = std.fmt.bufPrint(&buf,
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><g fill="none" stroke="#{x:0>2}{x:0>2}{x:0>2}" stroke-width="2" stroke-linecap="round"><path d="M12 3v8"/><path d="M7.5 6.2a8 8 0 1 0 9 0"/></g></svg>
    , .{ col.r, col.g, col.b }) catch return null;
    power_icon = svg.render(gpa, text);
    return power_icon;
}

fn powerButton() bool {
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .control, .background = false, .margin = .{ .x = 6 }, .padding = .all(tamamo_theme.current.space.part + 1), .corners = .all(tamamo_theme.current.radius.part) });
    bw.processEvents();
    bw.drawBackground();
    const size: dvui.Size = .all(22);
    if (powerIcon()) |ic| {
        _ = dvui.image(@src(), .{ .source = iconSource(ic), .shrink = .ratio }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .min_size_content = size, .max_size_content = .size(size) });
    } else dvui.icon(@src(), "電源", dvui.entypo.power_plug, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .min_size_content = size });
    const click = bw.clicked();
    bw.deinit();
    return click;
}

fn openPower(on: bool) void {
    power_view = on;
    power_at = 0;
    power_armed = null;
}

const switch_rows = 10;

fn switcherFrame(wins: *layer.Windows) void {
    const sw = &wins.switcher;
    const ids = sw.ids.items();
    if (ids.len == 0) return;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .padding = .all(tamamo_theme.current.space.card), .min_size_content = .{ .w = 480 }, .max_size_content = .{ .w = 480, .h = 10000 } });
    defer box.deinit();
    const first = @min(sw.at -| (switch_rows / 2), ids.len -| switch_rows);
    for (ids[first..@min(ids.len, first + switch_rows)], first..) |id, i| {
        const w = wins.withId(id) orelse continue;
        const on = i == sw.at;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .background = on, .style = if (on) .highlight else .window, .corners = .all(tamamo_theme.current.radius.control), .padding = .{ .x = 10, .y = 8, .w = 10, .h = 8 } });
        defer row.deinit();
        const size: dvui.Size = .all(28);
        if (iconOf(w)) |ic| {
            _ = dvui.image(@src(), .{ .source = iconSource(ic), .shrink = .ratio }, .{ .gravity_y = 0.5, .min_size_content = size, .max_size_content = .size(size), .margin = .{ .w = 12 } });
        } else dvui.labelNoFmt(@src(), firstChar(w.titleText()), .{ .align_x = 0.5 }, .{ .gravity_y = 0.5, .padding = .{}, .min_size_content = size, .margin = .{ .w = 12 } });
        const title = if (w.titleText().len > 0) w.titleText() else w.appIdText();
        dvui.labelNoFmt(@src(), title, .{}, .{ .gravity_y = 0.5, .padding = .{}, .max_size_content = .{ .w = 410, .h = 1000 }, .style = if (on) .highlight else .window });
    }
}

const RingLook = struct { label: []const u8, icon: []const u8 };

fn ringLook(item: link.Item) ?RingLook {
    const e = dvui.entypo;
    return switch (item) {
        .none => null,
        .copy => .{ .label = "コピー", .icon = e.copy },
        .paste => .{ .label = "貼り付け", .icon = e.clipboard },
        .cut => .{ .label = "切り取り", .icon = e.scissors },
        .undo => .{ .label = "元に戻す", .icon = e.ccw },
        .screenshot => .{ .label = "スクショ", .icon = e.crop },
        .close => .{ .label = "閉じる", .icon = e.cross },
        .mute => .{ .label = "ミュート", .icon = e.sound_mute },
        .launcher => .{ .label = "起動メニュー", .icon = e.grid },
        .clipboard => .{ .label = "コピー履歴", .icon = e.archive },
        .move => .{ .label = "動かす", .icon = e.hand },
    };
}

fn disc(center_at: dvui.Point.Physical, radius: f32, color: dvui.Color, line: ?dvui.Color, s: f32) void {
    var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
    defer path.deinit();
    path.addArc(center_at, radius, 2 * std.math.pi, 0, true);
    path.build().fillConvex(.{ .color = .{ .color = color }, .fade = 1 });
    if (line) |l| path.build().stroke(.{ .thickness = s, .color = .{ .color = l }, .closed = true });
}

fn ringFrame(wins: *layer.Windows, r: RingAt) void {
    const now = wins.ring orelse return;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    const rs = over.data().contentRectScale();
    const o = bars[r.bar].bounds;
    const mid: dvui.Point = .{ .x = @floatFromInt(r.x - o.x), .y = @floatFromInt(r.y - o.y) };
    const cp: dvui.Point.Physical = .{ .x = rs.r.x + mid.x * rs.s, .y = rs.r.y + mid.y * rs.s };
    if (now.seq != r.seq) return;
    if (ring_born == 0) ring_born = nowNs();
    const came = progress(ring_born, now.appear);
    const ease = 1 - std.math.pow(f32, 1 - came, 3);
    ring_moving = came < 1 or ring_left != 0;
    var rest = ease;
    var kept = ease;
    if (ring_left != 0) {
        rest = ease * (1 - progress(ring_left, now.fade));
        kept = if (now.at != null) ease * (1 - progress(ring_left + @as(i128, now.linger) * std.time.ns_per_ms, now.fade)) else rest;
        if (rest <= 0 and kept <= 0) {
            ring_now = null;
            return;
        }
    }
    const k = (0.8 + 0.2 * ease) * rs.s;
    const t = dvui.themeGet();
    const text = t.color(.window, .text);
    dvui.alphaSet(rest);
    disc(cp, 124 * k, t.color(.window, .fill), t.color(.window, .border), rs.s);
    var label: []const u8 = "";
    for (now.items, 0..) |item, i| {
        const look = ringLook(item) orelse continue;
        const angle = @as(f32, @floatFromInt(i)) * std.math.pi / 4.0;
        const p: dvui.Point.Physical = .{ .x = cp.x + @sin(angle) * 90 * k, .y = cp.y - @cos(angle) * 90 * k };
        const on = now.at == i;
        dvui.alphaSet(if (on) kept else rest);
        if (on) {
            label = look.label;
            disc(p, 27 * k, t.color(.highlight, .fill), null, rs.s);
        }
        const size = 22 * k;
        const col = if (on) t.color(.highlight, .text) else text;
        dvui.renderIcon(look.label, look.icon, .{ .r = .{ .x = p.x - size / 2, .y = p.y - size / 2, .w = size, .h = size }, .s = rs.s }, .{}, .{ .fill_color = .{ .color = col }, .stroke_color = .{ .color = col } }) catch {};
    }
    dvui.alphaSet(rest);
    if (label.len > 0) dvui.labelNoFmt(@src(), label, .{ .align_x = 0.5, .align_y = 0.5 }, .{ .rect = .{ .x = mid.x - 60, .y = mid.y - 16, .w = 120, .h = 32 }, .padding = .{}, .font = t.font_body.withWeight(.bold).withSize(12) });
    dvui.alphaSet(1);
}

fn deskArea() [4]i32 {
    const o = bars[0].bounds;
    const e = edge();
    return switch (set.side) {
        .left => .{ e, 0, o.w - e, o.h },
        .right => .{ 0, 0, o.w - e, o.h },
        .top => .{ 0, e, o.w, o.h - e },
        .bottom => .{ 0, 0, o.w, o.h - e },
    };
}

fn loadWidgets() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const all = desktop.load(arena.allocator(), io);
    timer.set = all.timer;
    clip_set = all.clipboard;
    const moves = switch (all.windows.motion) {
        .desktop => ring.desktopMoves(arena.allocator(), io),
        .on => true,
        .off => false,
    };
    motion_ms = if (moves) @min(all.windows.glide_ms, 1000) else 0;
    if (notes_set.corner != all.notifications.corner) cards_dirty = true;
    notes_set = all.notifications;
    if (center) |n| {
        n.show.store(notes_set.show, .release);
        n.default_ms.store(@as(u32, notes_set.seconds) * 1000, .release);
    }
    if (clips) |k| k.keep = @max(1, clip_set.max_items);
    if (clips) |k| {
        k.on.store(clip_set.on, .release);
        k.refill.store(clip_set.keep_after_close, .release);
        if (!clip_set.on) k.forget(null);
    }
}

fn saveWidgets() void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const d = deskArea();
    timer.set.x = desktop.partOf(timer_at[0] - d[0], d[2], timer_mod.size);
    timer.set.y = desktop.partOf(timer_at[1] - d[1], d[3], timer_mod.size);
    var all = desktop.load(arena.allocator(), io);
    all.timer = timer.set;
    desktop.save(arena.allocator(), io, all) catch {};
}

fn syncTimer(shell: *layer.Shell, wins: *const layer.Windows) void {
    if (!timer.set.on or wins.remote == null) {
        if (timer_win) |p| p.destroy(gpa);
        timer_win = null;
        return;
    }
    if (timer.grab != null or timer_ghost != null) return;
    const d = deskArea();
    const at: [2]i32 = .{ d[0] + desktop.placed(timer.set.x, d[2], timer_mod.size), d[1] + desktop.placed(timer.set.y, d[3], timer_mod.size) };
    if (timer_win) |p| {
        if (!std.meta.eql(at, timer_at)) p.surf.place(at[0], at[1], timer_mod.size, timer_mod.size);
        timer_at = at;
        return;
    }
    timer_at = at;
    const A = layer.Anchor;
    timer_win = popup.Popup.create(gpa, io, shell, .{
        .layer = .bottom,
        .namespace = "tamamo-panel-timer",
        .output = bars[0].output,
        .anchor = A.top | A.left,
        .width = timer_mod.size,
        .height = timer_mod.size,
        .margin = .{ at[1], 0, 0, at[0] },
    }, &wakeLoop, true, 108);
}

fn timerHidden(wins: *const layer.Windows) bool {
    const o = bars[0].bounds;
    const x = o.x + timer_at[0];
    const y = o.y + timer_at[1];
    for (wins.list.items) |w| {
        if (!w.here or w.minimized) continue;
        if (w.x <= x and w.y <= y and w.x + @as(i32, @intCast(w.w)) >= x + timer_mod.size and w.y + @as(i32, @intCast(w.h)) >= y + timer_mod.size) return true;
    }
    return false;
}

fn ringTimer() void {
    var buf: [160]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "notify-send -u critical -t 10000 -a タイマー -i alarm-symbolic 時間です {d}分たちました", .{@divTrunc(timer.whole + 30 * std.time.ns_per_s, 60 * std.time.ns_per_s)}) catch return;
    pins.launch(io, .{ .id = "timer", .path = "", .exec = text });
    if (timer.set.sound) pins.launch(io, .{ .id = "timer", .path = "", .exec = "pw-play /usr/share/sounds/freedesktop/stereo/alarm-clock-elapsed.oga" });
}

fn clipRow(it: *const clip.Item, idx: usize, on: bool) enum { none, choose, remove } {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = it.id, .expand = .horizontal, .background = true, .style = if (on) .highlight else .control, .corners = .all(tamamo_theme.current.radius.control), .margin = .{ .y = 2, .h = 2, .w = 4 } });
    defer row.deinit();
    if (dvui.buttonIcon(@src(), "消す", dvui.entypo.cross, .{ .draw_focus = false }, .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .all(11), .padding = .all(tamamo_theme.current.space.part + 2), .margin = .{ .w = 4 }, .background = false, .style = if (on) .highlight else .control })) return .remove;
    var bw: dvui.ButtonWidget = undefined;
    bw.init(@src(), .{ .draw_focus = false }, .{ .expand = .horizontal, .background = false, .style = if (on) .highlight else .control, .margin = .{}, .padding = .{ .x = 10, .y = 8, .w = 6, .h = 8 }, .corners = .all(tamamo_theme.current.radius.control) });
    bw.processEvents();
    bw.drawBackground();
    const font = tamamo_theme.ui.small();
    if (it.text()) |t| {
        const trimmed = std.mem.trim(u8, t, " \t\r\n");
        var lines = std.mem.splitScalar(u8, trimmed, '\n');
        var column = dvui.box(@src(), .{}, .{ .expand = .horizontal });
        defer column.deinit();
        var n: usize = 0;
        while (lines.next()) |line| : (n += 1) {
            if (n == 3) break;
            const raw = std.mem.trim(u8, line, " \t\r");
            const shown_line = if (std.mem.startsWith(u8, raw, "file://")) path: {
                const copy = dvui.currentWindow().arena().dupe(u8, raw["file://".len..]) catch break :path raw;
                break :path std.Uri.percentDecodeInPlace(copy);
            } else raw;
            var end = @min(shown_line.len, 240);
            while (end > 0 and end < shown_line.len and shown_line[end] & 0xC0 == 0x80) end -= 1;
            if (std.unicode.utf8ValidateSlice(shown_line[0..end])) dvui.labelNoFmt(@src(), shown_line[0..end], .{}, .{ .id_extra = n, .padding = .{}, .font = font, .expand = .horizontal, .style = if (on) .highlight else .control });
        }
    } else if (it.image()) |bytes| {
        var name: [32]u8 = undefined;
        const source: dvui.ImageSource = .{ .imageFile = .{ .bytes = bytes, .name = std.fmt.bufPrint(&name, "clip{d}", .{it.id}) catch "clip" } };
        const real = dvui.imageSize(source) catch dvui.Size{ .w = 1, .h = 1 };
        const part = @min(1, @min(380 / @max(1, real.w), 90 / @max(1, real.h)));
        const size: dvui.Size = .{ .w = real.w * part, .h = real.h * part };
        _ = dvui.image(@src(), .{ .source = source, .shrink = .ratio }, .{ .min_size_content = size, .max_size_content = .size(size) });
    }
    const click = bw.clicked();
    bw.deinit();
    _ = idx;
    return if (click) .choose else .none;
}

fn clipsFrame() bool {
    const k = clips orelse return false;
    var keep = true;
    var chosen: ?u64 = null;
    var removed: ?u64 = null;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var step: i32 = 0;
    var enter = false;
    var delete = false;
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key or e.evt.key.action == .up) continue;
        switch (e.evt.key.code) {
            .up => step -= 1,
            .down => step += 1,
            .enter, .kp_enter => enter = true,
            .delete => delete = true,
            .escape => keep = false,
            else => continue,
        }
        e.handled = true;
    }
    const fonts = noteFonts();
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .padding = .all(tamamo_theme.current.space.card), .min_size_content = .{ .w = 460, .h = 480 }, .max_size_content = .{ .w = 460, .h = 480 } });
    var forget = false;
    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .h = 6 } });
        defer head.deinit();
        forget = tamamo_theme.ui.pressTwice(@src(), "", "全部消す", "もう一度押すと消す", .{ .font = fonts[1], .gravity_x = 1, .gravity_y = 0.5, .padding = .{ .x = 8, .y = 5, .w = 8, .h = 5 } });
        var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = clip_query[0 .. clip_query.len - 1] }, .placeholder = "コピーしたものから探す" }, .{ .expand = .horizontal });
        if (dvui.firstFrame(te.data().id)) dvui.focusWidget(te.data().id, null, null);
        if (te.text_changed) clip_at = 0;
        te.deinit();
    }
    const q = std.mem.sliceTo(&clip_query, 0);
    {
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = false });
        defer scroll.deinit();
        k.lock();
        defer k.unlock();
        var total: usize = 0;
        for (k.items.items) |*it| {
            if (clipFits(it, q)) total += 1;
        }
        if (total == 0) dvui.labelNoFmt(@src(), if (q.len > 0) "見つかりません" else "まだ何もコピーしていません", .{}, .{ .gravity_x = 0.5, .margin = .{ .y = 20 } });
        if (total > 0) clip_at = @intCast(std.math.clamp(@as(i64, @intCast(clip_at)) + step, 0, @as(i64, @intCast(total - 1))));
        var i: usize = 0;
        for (k.items.items) |*it| {
            if (!clipFits(it, q)) continue;
            const on = i == clip_at;
            var holder = dvui.box(@src(), .{}, .{ .id_extra = it.id, .expand = .horizontal });
            switch (clipRow(it, i, on)) {
                .none => {},
                .choose => chosen = it.id,
                .remove => removed = it.id,
            }
            if (on and step != 0) dvui.scrollTo(.{ .screen_rect = holder.data().rectScale().r });
            holder.deinit();
            if (on and enter) chosen = it.id;
            if (on and delete) removed = it.id;
            i += 1;
        }
    }
    const inside = box.data().borderRectScale().r;
    box.deinit();
    for (dvui.events()) |*e| {
        if (!e.handled and e.evt == .mouse and e.evt.mouse.action == .press and !inside.contains(e.evt.mouse.p)) keep = false;
    }
    if (forget) k.forget(null);
    if (removed) |id| k.forget(id);
    if (chosen) |id| {
        k.choose(id);
        keep = false;
    }
    return keep;
}

fn askKey(k: *const c.SDL_KeyboardEvent) void {
    if (ask_view.checking) {
        if (k.key == c.SDLK_ESCAPE) agent.?.cancel();
        return;
    }
    switch (password.press(k)) {
        .enter => sendPassword(),
        .cancel => agent.?.cancel(),
        else => {},
    }
}

fn sendPassword() void {
    if (password.n == 0 or ask_view.checking) return;
    agent.?.submit(password.text());
    password.clear();
}

fn askFrame() void {
    const t = dvui.themeGet();
    const fonts = noteFonts();
    var over = dvui.overlay(@src(), .{ .expand = .both, .background = true, .color_fill = .{ .color = tamamo_theme.current.veil } });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .padding = .all(tamamo_theme.current.space.page), .min_size_content = .{ .w = 400 }, .max_size_content = .{ .w = 400, .h = 1000 } });
    defer box.deinit();
    dvui.labelNoFmt(@src(), "パスワードが必要です", .{}, .{ .font = dvui.themeGet().font_heading.withSize(dvui.themeGet().font_heading.size + 1), .padding = .{}, .margin = .{ .h = 8 } });
    {
        var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .background = false, .padding = .{}, .margin = .{ .h = 12 }, .font = fonts[1] });
        defer tl.deinit();
        tl.addText(ask_view.message.get(), .{});
    }
    if (!ask_view.own) {
        var buf: [96]u8 = undefined;
        dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, "{s} のパスワード", .{ask_view.user.get()}) catch "", .{}, .{ .font = fonts[1], .padding = .{}, .margin = .{ .h = 6 } });
    }
    {
        var field = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = true, .style = .content, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .{ .x = 12, .w = 12 }, .min_size_content = .{ .h = 38 }, .max_size_content = .{ .w = 1000, .h = 38 }, .color_border = .{ .color = t.focus } });
        defer field.deinit();
        const count = password.count();
        if (count == 0 or ask_view.checking) {
            dvui.labelNoFmt(@src(), if (ask_view.checking) "確かめています" else "パスワード", .{}, .{ .gravity_y = 0.5, .padding = .{}, .font = fonts[1] });
        } else for (0..@min(count, 24)) |i| {
            _ = dvui.spacer(@src(), .{ .id_extra = i, .gravity_y = 0.5, .min_size_content = .{ .w = 8, .h = 8 }, .margin = .{ .w = 6 }, .background = true, .corners = .all(4), .color_fill = .{ .color = t.color(.window, .text) } });
        }
    }
    const note = if (ask_view.wrong) "パスワードが違います" else if (c.SDL_GetModState() & c.SDL_KMOD_CAPS != 0) "Caps Lock が入っています" else " ";
    dvui.labelNoFmt(@src(), note, .{}, .{ .font = fonts[1], .padding = .{}, .margin = .{ .y = 6, .h = 8 } });
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1 });
    defer line.deinit();
    const look: dvui.Options = .{ .padding = .{ .x = 16, .y = 7, .w = 16, .h = 7 }, .margin = .{ .x = 8 }, .corners = .all(tamamo_theme.current.radius.control) };
    if (dvui.button(@src(), "やめる", .{ .draw_focus = false }, look)) agent.?.cancel();
    if (dvui.button(@src(), "OK", .{ .draw_focus = false }, look.override(.{ .style = .highlight }))) sendPassword();
}

fn clipFits(it: *const clip.Item, q: []const u8) bool {
    if (q.len == 0) return true;
    return std.ascii.findIgnoreCase(it.text() orelse return false, q) != null;
}

fn dropTabs(from: usize) void {
    for (tab_bars[from..tab_n]) |b| b.p.destroy(gpa);
    tab_n = from;
}

fn syncTabs(shell: *layer.Shell, wins: *layer.Windows) void {
    for (wins.tabs[0..wins.tabs_n], 0..) |t, i| {
        const bar = barAt(t.x, t.y);
        const o = bars[bar].bounds;
        if (i < tab_n) {
            const b = &tab_bars[i];
            if (b.bar == bar) {
                if (b.x != t.x or b.y != t.y or b.w != t.w) b.p.surf.place(t.x - o.x, t.y - o.y, t.w, link.tab_height);
                b.x = t.x;
                b.y = t.y;
                b.w = t.w;
                continue;
            }
            dropTabs(i);
        }
        const A = layer.Anchor;
        const p = popup.Popup.create(gpa, io, shell, .{
            .layer = .bottom,
            .namespace = "tamamo-panel-tabs",
            .output = bars[bar].output,
            .anchor = A.top | A.left,
            .width = t.w,
            .height = link.tab_height,
            .margin = .{ t.y - o.y, 0, 0, t.x - o.x },
        }, &wakeLoop, true, 200 + i) orelse return;
        tab_bars[tab_n] = .{ .p = p, .bar = bar, .x = t.x, .y = t.y, .w = t.w };
        tab_n += 1;
    }
    if (tab_n > wins.tabs_n) dropTabs(wins.tabs_n);
}

fn tabsFrame(wins: *layer.Windows, t: *const link.Tabs) void {
    const ids = t.ids.items();
    if (ids.len == 0) return;
    const active = std.mem.findScalar(u32, ids, t.active) orelse 0;
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .mouse or e.evt.mouse.action != .wheel_y) continue;
        const next = if (e.evt.mouse.action.wheel_y > 0) active -| 1 else @min(active + 1, ids.len - 1);
        if (next != active) if (wins.withId(ids[next])) |w| w.activate();
        e.handled = true;
    }
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer line.deinit();
    const space = 4;
    const each = @min(240, (@as(f32, @floatFromInt(t.w)) - space * @as(f32, @floatFromInt(ids.len - 1))) / @as(f32, @floatFromInt(ids.len)));
    for (ids, 0..) |id, i| {
        const w = wins.withId(id) orelse continue;
        const on = i == active;
        var tab = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = id, .rect = .{ .x = @as(f32, @floatFromInt(i)) * (each + space), .w = each, .h = link.tab_height }, .background = true, .style = if (on) .highlight else .control, .corners = .all(@min(wins.corner, link.tab_height / 2)) });
        defer tab.deinit();
        for (dvui.events()) |*e| {
            if (e.handled or e.evt != .mouse) continue;
            const m = e.evt.mouse;
            if (m.action == .release) tab_press = null;
            if (m.action == .motion) if (tab_press) |was| if (was.id == id and @max(@abs(m.p.x - was.at.x), @abs(m.p.y - was.at.y)) > tab_pull) {
                tab_press = null;
                dvui.captureMouse(null, e.num);
                e.handled = true;
                w.drag();
                continue;
            };
            if (m.action != .press or !tab.data().borderRectScale().r.contains(m.p)) continue;
            if (m.button == .left) tab_press = .{ .id = id, .at = m.p };
            if (m.button != .middle) continue;
            e.handled = true;
            w.close();
        }
        if (each >= 90 and dvui.buttonIcon(@src(), "閉じる", dvui.entypo.cross, .{ .draw_focus = false }, .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .all(11), .padding = .all(tamamo_theme.current.space.part + 1), .margin = .{ .w = 4 }, .background = false, .style = if (on) .highlight else .control })) w.close();
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .expand = .both, .background = false, .style = if (on) .highlight else .control, .margin = .{}, .padding = .{ .x = 8, .w = 4 }, .corners = .all(@min(wins.corner, link.tab_height / 2)) });
        bw.processEvents();
        bw.drawBackground();
        {
            var inner = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
            defer inner.deinit();
            const size: dvui.Size = .all(18);
            if (iconOf(w)) |ic| {
                _ = dvui.image(@src(), .{ .source = iconSource(ic), .shrink = .ratio }, .{ .gravity_y = 0.5, .min_size_content = size, .max_size_content = .size(size), .margin = .{ .w = 7 } });
            } else dvui.labelNoFmt(@src(), firstChar(w.titleText()), .{ .align_x = 0.5 }, .{ .gravity_y = 0.5, .padding = .{}, .min_size_content = size, .margin = .{ .w = 7 } });
            const title = if (w.titleText().len > 0) w.titleText() else w.appIdText();
            if (each >= 70) dvui.labelNoFmt(@src(), title, .{}, .{ .gravity_y = 0.5, .padding = .{}, .font = tamamo_theme.ui.fine(), .style = if (on) .highlight else .control });
        }
        const click = bw.clicked();
        bw.deinit();
        if (click and !on) w.activate();
    }
}

fn followRing(r: link.Ring) void {
    if (r.open) {
        if (ring_now) |now| if (now.seq == r.seq) return;
        ring_now = .{ .seq = r.seq, .bar = barAt(r.x, r.y), .x = r.x, .y = r.y, .grab = r.grab };
        ring_born = 0;
        ring_left = 0;
        return;
    }
    const now = ring_now orelse return;
    if (now.seq != r.seq or ring_left != 0) return;
    const shot = r.at != null and r.items[r.at.?] == .screenshot;
    if (ring_born == 0 or r.fade == 0 or shot) {
        ring_now = null;
        return;
    }
    ring_left = nowNs();
    if (r.grab) if (popup_win) |p| p.surf.releaseKeyboard();
}

fn progress(since: i128, ms: i32) f32 {
    if (ms <= 0) return 1;
    const gone: f32 = @floatFromInt(@divTrunc(nowNs() - since, std.time.ns_per_us));
    return std.math.clamp(gone / (@as(f32, @floatFromInt(ms)) * 1000), 0, 1);
}

fn displayAt(x: i32, y: i32) ?struct { c.SDL_Rect, ?*anyopaque } {
    var count: c_int = 0;
    const ids = c.SDL_GetDisplays(&count) orelse return null;
    defer c.SDL_free(ids);
    for (ids[0..@intCast(count)]) |id| {
        var r: c.SDL_Rect = undefined;
        if (!c.SDL_GetDisplayBounds(id, &r) or x < r.x or x >= r.x + r.w or y < r.y or y >= r.y + r.h) continue;
        return .{ r, c.SDL_GetPointerProperty(c.SDL_GetDisplayProperties(id), c.SDL_PROP_DISPLAY_WAYLAND_WL_OUTPUT_POINTER, null) orelse return null };
    }
    return null;
}

fn openBarMenu(wins: *layer.Windows) void {
    const m = wins.menu;
    wins.menu_waiting = false;
    const bi = barOf(wins.withId(m.id) orelse return);
    var buf: [64]Group = undefined;
    for (buildGroups(wins, bi, &buf)) |*g| for (g.wins[0..g.n]) |w| if (w.id == m.id) {
        const o, const output = displayAt(m.x, m.y) orelse .{ bars[bi].bounds, bars[bi].output };
        closeMenus();
        menu = .{ .bar = bi, .key = .of(g.key()), .y = 0, .at = .{ @floatFromInt(m.x - o.x), @floatFromInt(m.y - o.y) }, .one = m.id, .output = output };
        return;
    };
}

fn answer(wins: *layer.Windows) void {
    if (wins.ring) |r| followRing(r) else ring_now = null;
    ask_bar = barAt(wins.ask.x, wins.ask.y);
    if (wins.switcher.ids.n == 0) {
        switch_since = 0;
        switch_bar = null;
    } else if (switch_since == 0) switch_since = nowNs();
    if (wins.menu_waiting) openBarMenu(wins);
    if (!wins.ask_waiting) return;
    wins.ask_waiting = false;
    if (wins.ask.kind == .clipboard) {
        const shown_now = clip_bar != null;
        closeMenus();
        if (clips != null and clip_set.on) clip_bar = if (shown_now) null else barAt(wins.ask.x, wins.ask.y);
        return;
    }
    const wants_power = wins.ask.kind == .power;
    const open = launcher != null and power_view == wants_power;
    closeMenus();
    openPower(wants_power);
    launcher = if (open) null else barAt(wins.ask.x, wins.ask.y);
}

fn choosePower(wins: *layer.Windows, i: usize) bool {
    const it = power_items[i];
    power_at = i;
    if (it.armed != null and power_armed != i) {
        power_armed = i;
        return true;
    }
    if (wins.remote != null and it.armed != null and !wins.online) {
        warn("ウィンドウの一覧を読めないので、始められませんでした", "少し待ってから、もう一度選んでください");
        return false;
    }
    if (wins.remote != null and it.armed != null and wins.list.items.len > 0) {
        for (wins.list.items) |w| w.close();
        quitting = .{ .item = i, .since = nowNs() };
        return false;
    }
    finishQuit(wins, i);
    return false;
}

fn warn(title: []const u8, body: []const u8) void {
    const child = std.process.spawn(io, .{ .argv = &.{ "notify-send", "-a", "Tamamo", "-u", "critical", title, body }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch return;
    (std.Thread.spawn(.{}, reap, .{child}) catch return).detach();
}

fn reap(child: std.process.Child) void {
    var own = child;
    _ = own.wait(io) catch {};
}

fn finishQuit(wins: *layer.Windows, i: usize) void {
    const it = power_items[i];
    quitting = null;
    if (wins.remote != null and std.mem.eql(u8, it.verb, "logout")) return wins.send(.logout);
    var buf: [64]u8 = undefined;
    const exec = std.fmt.bufPrint(&buf, "/usr/libexec/tamamo-key {s}", .{it.verb}) catch return;
    pins.launch(io, .{ .id = "tamamo-key", .path = "", .exec = exec });
}

fn stepQuit(wins: *layer.Windows) ?i128 {
    const q = &(quitting orelse return null);
    if (wins.remote != null and !wins.online) {
        quitting = null;
        warn("途中でやめました", "開いているアプリが残っているか分からなくなりました。もう一度選んでください");
        return null;
    }
    if (wins.list.items.len == 0) {
        finishQuit(wins, q.item);
        return null;
    }
    if (q.told) return null;
    const left = q.since + quit_wait - nowNs();
    if (left > 0) return left;
    q.told = true;
    wins.list.items[wins.list.items.len - 1].activate();
    return null;
}

fn quitFrame(wins: *layer.Windows) void {
    const q = quitting orelse return;
    const it = power_items[q.item];
    const fonts = noteFonts();
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.card), .padding = .{ .x = 16, .y = 12, .w = 16, .h = 12 } });
    defer box.deinit();
    dvui.labelNoFmt(@src(), "まだ開いているアプリがあります", .{}, .{ .font = fonts[0], .padding = .{} });
    var names: std.Io.Writer.Allocating = .init(dvui.currentWindow().arena());
    for (wins.list.items, 0..) |w, i| {
        if (i > 0) names.writer.writeAll("、") catch {};
        names.writer.writeAll(if (w.titleText().len > 0) w.titleText() else w.appIdText()) catch {};
    }
    dvui.labelNoFmt(@src(), names.written(), .{}, .{ .font = fonts[1], .expand = .horizontal, .padding = .{}, .margin = .{ .y = 4, .h = 10 } });
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1 });
    defer line.deinit();
    const look: dvui.Options = .{ .font = fonts[1], .padding = .{ .x = 14, .y = 6, .w = 14, .h = 6 }, .margin = .{ .x = 8 }, .corners = .all(tamamo_theme.current.radius.control) };
    var buf: [96]u8 = undefined;
    const go = dvui.button(@src(), std.fmt.bufPrint(&buf, "保存せずに{s}", .{it.label}) catch it.label, .{ .draw_focus = false }, look.override(.{ .style = .err }));
    if (dvui.button(@src(), "やめる", .{ .draw_focus = false }, look)) quitting = null else if (go) finishQuit(wins, q.item);
}

fn powerFrame(wins: *layer.Windows) bool {
    var keep = true;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key or e.evt.key.action != .down) continue;
        const last = power_items.len - 1;
        switch (e.evt.key.code) {
            .up => power_at = if (power_at == 0) last else power_at - 1,
            .down => power_at = if (power_at == last) 0 else power_at + 1,
            .enter, .kp_enter => {
                e.handled = true;
                if (!choosePower(wins, power_at)) keep = false;
                continue;
            },
            .escape => {
                keep = false;
                continue;
            },
            else => continue,
        }
        power_armed = null;
        e.handled = true;
    }
    var box = dvui.box(@src(), .{ .dir = .vertical }, placeBox(launcher_pos, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .all(tamamo_theme.current.space.part + 2), .min_size_content = .{ .w = 260 } }));
    for (power_items, 0..) |it, i| {
        const armed = power_armed == i;
        const on = power_at == i;
        var bw: dvui.ButtonWidget = undefined;
        bw.init(@src(), .{ .draw_focus = false }, .{ .id_extra = i, .expand = .horizontal, .style = if (armed) .err else if (on) .highlight else .control, .background = on or armed, .margin = .{}, .padding = .{ .x = 10, .y = 8, .w = 10, .h = 8 }, .corners = .all(tamamo_theme.current.radius.part) });
        bw.processEvents();
        bw.drawBackground();
        dvui.labelNoFmt(@src(), if (armed) it.armed.? else it.label, .{}, bw.style().strip().override(.{ .gravity_x = 0, .gravity_y = 0.5, .padding = .{} }));
        const click = bw.clicked();
        bw.deinit();
        if (click and !choosePower(wins, i)) keep = false;
    }
    const inside = box.data().borderRectScale().r;
    box.deinit();
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .mouse) continue;
        const m = e.evt.mouse;
        if (m.action == .press and !inside.contains(m.p)) keep = false;
    }
    return keep;
}

fn launcherFrame(wins: *layer.Windows) bool {
    if (power_view) return powerFrame(wins);
    var keep = true;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, placeBox(launcher_pos, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .all(tamamo_theme.current.space.part + 2), .min_size_content = .{ .w = 340, .h = 520 }, .max_size_content = .{ .w = 340, .h = 520 } }));

    var head = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .h = 6 } });
    const power = powerButton();
    var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = query_buf[0 .. query_buf.len - 1] }, .placeholder = "アプリを探す" }, .{ .expand = .horizontal });
    if (dvui.firstFrame(te.data().id)) dvui.focusWidget(te.data().id, null, null);
    const entered = te.enter_pressed;
    const q = te.getText();
    te.deinit();
    head.deinit();
    if (power) openPower(true);

    var first: ?pins.Pin = null;
    {
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both });
        defer scroll.deinit();
        var idx: usize = 0;
        for ([_]Match{ .name, .role }) |kind| for (apps orelse &.{}) |app| {
            if (matchOf(app, q) != kind) continue;
            const is_first = first == null;
            if (is_first) first = app;
            if (appRow(app, idx, is_first and q.len > 0)) {
                launchAt(wins, middleOf(launcher orelse 0), app);
                keep = false;
            }
            idx += 1;
        };
    }
    if (entered) {
        if (first) |app| launchAt(wins, middleOf(launcher orelse 0), app);
        keep = false;
    }
    const inside = box.data().borderRectScale().r;
    box.deinit();
    if (app_menu != null) return appMenuFrame(wins) and keep;

    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |m| if (m.action == .press and !inside.contains(m.p)) {
                keep = false;
            },
            .key => |k| if (k.action == .down and k.code == .escape) {
                keep = false;
            },
            else => {},
        }
    }
    return keep;
}

fn appMenuFrame(wins: *layer.Windows) bool {
    const m = app_menu.?;
    var keep = true;
    var box = dvui.box(@src(), .{ .dir = .vertical }, placeAt(m.at, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .all(tamamo_theme.current.space.part), .min_size_content = .{ .w = 160 } }));
    if (menuItem("起動", 0)) {
        launchAt(wins, middleOf(launcher orelse 0), m.app);
        app_menu = null;
        keep = false;
    }
    const on = isPinned(m.app.id);
    if (menuItem(if (on) "ピン留めを外す" else "ピン留めする", 1)) {
        setPinned(m.app, !on);
        app_menu = null;
    }
    const inside = box.data().borderRectScale().r;
    box.deinit();
    if (leftMenu(inside)) app_menu = null;
    if (app_menu == null) dvui.refresh(null, @src(), null);
    return keep;
}

fn isPinned(id: []const u8) bool {
    for (pinned) |p| if (std.mem.eql(u8, p.id, id)) return true;
    return false;
}

fn setPinned(d: pins.Pin, pin_it: bool) void {
    if (pin_it == isPinned(d.id)) return;
    var next: std.ArrayList(pins.Pin) = .empty;
    for (pinned) |p| if (!std.mem.eql(u8, p.id, d.id)) next.append(gpa, p) catch return;
    if (pin_it) next.append(gpa, d) catch return;
    const slice = next.toOwnedSlice(gpa) catch return;
    gpa.free(pinned);
    pinned = slice;
    for (windows.list.items) |w| {
        if (w.skipTaskbar() or w.appIdText().len == 0 or !matcher.matches(d, w.appIdText())) continue;
        if (pin_it) order.rename(w.appIdText(), d.id) else order.rename(d.id, w.appIdText());
        break;
    }
    savePins(if (pin_it) null else d.id);
    syncOrder();
    refreshAll();
}

fn samePins(a: ?[]const []const u8, b: ?[]const []const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    if (a.?.len != b.?.len) return false;
    for (a.?, b.?) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn savePins(gone: ?[]const u8) void {
    std.mem.sort(pins.Pin, pinned, {}, struct {
        fn before(_: void, a: pins.Pin, b: pins.Pin) bool {
            return placeInOrder(a.id) < placeInOrder(b.id);
        }
    }.before);
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(gpa);
    for (pinned) |p| ids.append(gpa, p.id) catch return;
    if (set.pins) |all| for (all) |id| {
        if (isPinned(id) or (gone != null and std.mem.eql(u8, id, gone.?))) continue;
        ids.append(gpa, id) catch return;
    };
    if (set.pins) |all| if (all.len == ids.items.len) {
        for (all, ids.items) |a, b| {
            if (!std.mem.eql(u8, a, b)) break;
        } else return;
    };
    var next_set = set;
    next_set.pins = ids.items;
    config.save(gpa, io, next_set) catch {};
}

fn menuLook(y: f32, at: ?[2]f32, opts: dvui.Options) dvui.Options {
    return if (at) |p| placeAt(p, opts) else placeBox(y, opts);
}

var menu_height: f32 = 0;

fn placeAt(at: [2]f32, opts: dvui.Options) dvui.Options {
    const screen = dvui.windowRect();
    var o = opts;
    o.gravity_x = 0;
    const low = at[1] > screen.h * 0.6;
    const most = @max(4, screen.h - menu_height - 4);
    o.gravity_y = if (low) 1 else 0;
    o.margin = .{ .x = @max(4, @min(at[0], screen.w - 240)), .y = if (low) 0 else @min(at[1], most), .h = if (low) std.math.clamp(screen.h - at[1], 4, most) else 0 };
    return o;
}

fn blankFrame(wins: *layer.Windows, m: *const Menu) bool {
    var keep = true;
    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, placeBox(m.y, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .all(tamamo_theme.current.space.part), .min_size_content = .{ .w = 160 } }));
    if (menuItem("パネルの設定", 0)) {
        openSettings(wins, m.bar);
        keep = false;
    }
    if (menuItem("設定", 1)) {
        launchAt(wins, middleOf(m.bar), .{ .id = "tamamo-settings", .path = "", .exec = "tamamo-settings" });
        keep = false;
    }
    if (menuItem("Tamamo Monitor", 2)) {
        launchAt(wins, middleOf(m.bar), .{ .id = "tamamo-monitor", .path = "", .exec = "tamamo-monitor" });
        keep = false;
    }
    _ = dvui.separator(@src(), .{ .expand = .horizontal, .margin = .{ .y = 4, .h = 4 } });
    if (menuItem("電源", 3)) {
        openPower(true);
        launcher = m.bar;
        keep = false;
    }
    const inside = box.data().borderRectScale().r;
    box.deinit();
    return keep and !leftMenu(inside);
}

fn leftMenu(inside: dvui.Rect.Physical) bool {
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |m| if (m.action == .press and !inside.contains(m.p)) return true,
            .key => |k| if (k.action == .down and k.code == .escape) return true,
            else => {},
        }
    }
    return false;
}

fn menuFrame(wins: *layer.Windows, m: *const Menu) bool {
    if (m.blank) return blankFrame(wins, m);
    var keep = true;
    var buf: [64]Group = undefined;
    const groups = buildGroups(wins, m.bar, &buf);
    const g = findGroup(groups, &m.key) orelse return false;

    var over = dvui.overlay(@src(), .{ .expand = .both });
    defer over.deinit();
    var box = dvui.box(@src(), .{ .dir = .vertical }, menuLook(m.y, m.at, .{ .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .all(tamamo_theme.current.space.part), .min_size_content = .{ .w = 160 } }));

    var idx: usize = 0;
    if (g.n > 1) {
        const long = g.n > 12;
        const scroll = if (long) dvui.scrollArea(@src(), .{}, .{ .background = false, .min_size_content = .{ .h = dvui.windowRect().h * 0.5 }, .max_size_content = .{ .w = 400, .h = dvui.windowRect().h * 0.5 } }) else null;
        defer if (scroll) |x| x.deinit();
        for (g.wins[0..g.n]) |w| {
            const title = if (w.titleText().len > 0) w.titleText() else w.appIdText();
            if (menuItem(title, idx)) {
                w.activate();
                keep = false;
            }
            idx += 1;
        }
    }
    if (g.n > 1) _ = dvui.separator(@src(), .{ .expand = .horizontal, .margin = .{ .y = 4, .h = 4 } });
    if (g.desktop()) |d| {
        if (menuItem(if (g.n > 0) "新しいウィンドウ" else "起動", idx)) {
            const own = if (m.one) |id| wins.withId(id) else null;
            launchAt(wins, if (own) |w| .{ w.x + @as(i32, @intCast(w.w / 2)), w.y + @as(i32, @intCast(w.h / 2)) } else middleOf(m.bar), d);
            keep = false;
        }
        idx += 1;
        if (menuItem(if (g.pin != null) "ピン留めを外す" else "ピン留めする", idx)) {
            setPinned(d, g.pin == null);
            keep = false;
        }
        idx += 1;
    }
    if (g.n > 0) {
        if (menuItem(if (g.n > 1 and m.one == null) "すべて閉じる" else "閉じる", idx)) {
            for (g.wins[0..g.n]) |w| if (m.one == null or m.one == w.id) w.close();
            keep = false;
        }
    }
    const inside = box.data().borderRectScale().r;
    const id = box.data().id;
    const margin = box.data().options.marginGet();
    box.deinit();
    if (m.at != null) if (dvui.minSizeGet(id)) |whole| {
        const tall = whole.h - margin.y - margin.h;
        if (@abs(tall - menu_height) > 1) {
            menu_height = tall;
            dvui.refresh(null, @src(), null);
        }
    };

    for (dvui.events()) |*e| {
        if (e.handled) continue;
        switch (e.evt) {
            .mouse => |me| if (me.action == .press and !inside.contains(me.p)) {
                keep = false;
            },
            .key => |k| if (k.action == .down and k.code == .escape) {
                keep = false;
            },
            else => {},
        }
    }
    return keep;
}

fn currentWant() Want {
    if (agent) |a| {
        ask_view = a.look();
        if (ask_view.on) {
            held = null;
            return .{ .asking = .{ .bar = @min(ask_bar, bar_n - 1), .serial = ask_view.serial } };
        }
        if (password.n > 0) password.clear();
    }
    if (quitting) |q| if (q.told) {
        held = null;
        return .{ .quitting = @min(ask_bar, bar_n - 1) };
    };
    if (ring_now) |r| {
        held = null;
        return .{ .ring = r };
    }
    if (switch_bar) |l| {
        held = null;
        return .{ .switcher = l };
    }
    if (tray_menu) |m| {
        if (tray) |t| {
            t.lock();
            const ready = t.menu_generation > m.after and t.menu_item.eql(&m.item);
            const here = for (t.items[0..t.item_n]) |*it| {
                if (it.address().eql(&m.item)) break true;
            } else false;
            t.unlock();
            if (!here) {
                tray_menu = null;
                return .none;
            }
            held = null;
            if (ready) return .{ .tray_menu = m };
        }
        return .none;
    }
    if (launcher != null or menu != null or history != null or arranging != null or clip_bar != null) held = null;
    if (fold) |*f| {
        held = null;
        const dragging = if (grab) |g| g.active else false;
        if (f.pinned or dragging or f.left == 0) return .{ .fold = f.* };
        const now = nowNs();
        if (shown == .fold and tip_inside) f.left = now;
        const other = for (bars[0..bar_n]) |b| {
            if (b.tip != null) break true;
        } else false;
        if (!other and now - f.left < tip_grace_ns) return .{ .fold = f.* };
        fold = null;
    }
    if (clip_bar) |l| return .{ .clips = l };
    if (history) |l| return .{ .history = l };
    if (arranging) |l| return .{ .arranging = l };
    if (launcher) |l| return .{ .launcher = l };
    if (menu) |m| return .{ .menu = m };
    for (bars[0..bar_n]) |b| if (b.tip) |t| {
        held = if (t.shot_n > 0) t else null;
        tip_left_ns = 0;
        return .{ .tooltip = t };
    };
    const h = held orelse return .none;
    if (!held_seen) {
        held = null;
        return .none;
    }
    if (tip_inside) return .{ .tooltip = h };
    const now = nowNs();
    if (tip_left_ns == 0) tip_left_ns = now;
    if (now - tip_left_ns < tip_grace_ns) return .{ .tooltip = h };
    held = null;
    return .none;
}

fn createBars(shell: *layer.Shell) void {
    bar_n = 0;
    var count: c_int = 0;
    const ids = c.SDL_GetDisplays(&count) orelse return;
    defer c.SDL_free(ids);
    const primary = c.SDL_GetPrimaryDisplay();
    for (ids[0..@intCast(count)]) |id| {
        if (bar_n == max_bars) break;
        if (set.screens == .primary and id != primary) continue;
        var r: c.SDL_Rect = undefined;
        if (!c.SDL_GetDisplayBounds(id, &r)) continue;
        const output = c.SDL_GetPointerProperty(c.SDL_GetDisplayProperties(id), c.SDL_PROP_DISPLAY_WAYLAND_WL_OUTPUT_POINTER, null) orelse continue;
        const p = popup.Popup.create(gpa, io, shell, barShape(output), &wakeLoop, true, bar_n) orelse continue;
        bars[bar_n] = .{ .p = p, .display = id, .bounds = r, .output = output };
        bar_n += 1;
    }
}

fn barShape(output: ?*anyopaque) layer.SurfaceOptions {
    const A = layer.Anchor;
    const f: i32 = set.float;
    return .{
        .layer = .top,
        .namespace = "tamamo-panel",
        .output = output,
        .anchor = switch (set.side) {
            .right => A.top | A.bottom | A.right,
            .left => A.top | A.bottom | A.left,
            .top => A.left | A.right | A.top,
            .bottom => A.left | A.right | A.bottom,
        },
        .exclusive = set.size,
        .width = if (set.vertical()) set.size else 0,
        .height = if (set.vertical()) 0 else set.size,
        .margin = .{ f, f, f, f },
    };
}

fn reshapeBars() void {
    closeMenus();
    if (notes_win) |p| p.destroy(gpa);
    notes_win = null;
    cards_dirty = true;
    grab = null;
    for (bars[0..bar_n]) |*b| {
        b.p.surf.reshape(barShape(b.output));
        b.tip = null;
        b.region_n = std.math.maxInt(usize);
        dvui.refresh(&b.p.win, @src(), null);
    }
}

fn destroyAll() void {
    for (&leaving) |*x| {
        if (x.*) |p| p.destroy(gpa);
        x.* = null;
    }
    if (timer_ghost) |p| p.destroy(gpa);
    timer_ghost = null;
    timer.grab = null;
    if (timer_win) |p| p.destroy(gpa);
    timer_win = null;
    dropTabs(0);
    if (notes_win) |p| p.destroy(gpa);
    notes_win = null;
    cards_dirty = true;
    if (popup_win) |p| p.destroy(gpa);
    popup_win = null;
    shown = .none;
    want = .none;
    closeMenus();
    grab = null;
    ring_now = null;
    switch_bar = null;
    switch_since = 0;
    for (bars[0..bar_n]) |b| b.p.destroy(gpa);
    bar_n = 0;
}

fn displaysMoved() bool {
    for (bars[0..bar_n]) |b| {
        var r: c.SDL_Rect = undefined;
        if (c.SDL_GetDisplayBounds(b.display, &r) and !std.meta.eql(r, b.bounds)) return true;
    }
    return false;
}

fn isDisplayEvent(t: u32) bool {
    return t == c.SDL_EVENT_DISPLAY_ADDED or t == c.SDL_EVENT_DISPLAY_REMOVED or t == c.SDL_EVENT_DISPLAY_MOVED or t == c.SDL_EVENT_DISPLAY_DESKTOP_MODE_CHANGED;
}

pub fn main(init: std.process.Init) !void {
    gpa = init.gpa;
    io = init.io;
    _ = std.os.linux.prctl(@backingInt(std.os.linux.PR.SET_DUMPABLE), 0, 0, 0, 0);
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_DRIVER, "wayland,x11");
    _ = c.SDL_SetHint(c.SDL_HINT_VIDEO_ALLOW_SCREENSAVER, "1");
    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) {
        std.debug.print("SDL_Init: {s}\n", .{c.SDL_GetError()});
        return error.Sdl;
    }
    defer c.SDL_Quit();

    const display = c.SDL_GetPointerProperty(c.SDL_GetGlobalProperties(), c.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return error.NoWayland;
    var shell: layer.Shell = undefined;
    if (!shell.connect(display)) return error.NoLayerShell;
    tamamo_theme.app.start(io);
    wake_type = c.SDL_RegisterEvents(1);
    var wins: layer.Windows = .{ .gpa = gpa };
    wins.wake = &wakeLoop;
    _ = wins.connect(&shell);
    windows = &wins;
    order = .{ .gpa = gpa };

    finder = icons.Finder.init(gpa, init.io);
    home = finder.home;
    loaded = config.load(gpa, init.io);
    set = loaded.?.settings;
    pinned = pins.load(gpa, init.io, home, set.pins);
    loadWidgets();
    if (wins.remote != null) {
        password.lockMemory();
        agent = polkit.Agent.start(gpa, &wakeLoop);
    }
    if (wins.remote != null) clips = clip.Clips.start(gpa, @max(1, clip_set.max_items), &wakeLoop);
    if (clips) |k| {
        k.on.store(clip_set.on, .release);
        k.refill.store(clip_set.keep_after_close, .release);
    }
    watcher = config.watch(gpa, init.io, &wakeLoop);
    matcher = .{ .gpa = gpa, .io = init.io, .home = home };
    if (wins.remote == null) previews = preview.Previews.start(gpa, init.io, &wakeLoop) else center = notify.Center.start(gpa, init.io, &wakeLoop);
    loadWidgets();
    tray = tray_mod.Tray.start(gpa, init.io, &wakeLoop);

    var events: [256]c.SDL_Event = undefined;
    var interrupted = false;
    var rebuild = true;
    defer destroyAll();
    while (true) {
        if (rebuild) {
            destroyAll();
            createBars(&shell);
            if (bar_n > 0) {
                syncTabs(&shell, &wins);
                syncTimer(&shell, &wins);
            }
            rebuild = false;
            interrupted = false;
        }
        if (bar_n == 0) {
            _ = c.SDL_WaitEventTimeout(null, 1000);
            var e: c.SDL_Event = undefined;
            while (c.SDL_PollEvent(&e)) if (e.type == c.SDL_EVENT_QUIT) std.c._exit(0);
            rebuild = true;
            continue;
        }

        const nstime = bars[0].p.win.beginWait(interrupted);
        var n: usize = 0;
        while (n < events.len and c.SDL_PollEvent(&events[n])) n += 1;
        for (events[0..n]) |*e| {
            if (isDisplayEvent(e.type)) rebuild = true;
            if (e.type == c.SDL_EVENT_QUIT) std.c._exit(0);
            if (notes_win) |p| if (c.SDL_GetWindowFromEvent(e) == p.window) {
                if (e.type == c.SDL_EVENT_WINDOW_MOUSE_ENTER) notes_inside = true;
                if (e.type == c.SDL_EVENT_WINDOW_MOUSE_LEAVE) notes_inside = false;
            };
            if (popup_win) |p| if (c.SDL_GetWindowFromEvent(e) == p.window) {
                if (e.type == c.SDL_EVENT_WINDOW_MOUSE_ENTER) tip_inside = true;
                if (e.type == c.SDL_EVENT_WINDOW_MOUSE_LEAVE) {
                    tip_inside = false;
                    tip_left_ns = nowNs();
                }
            };
        }

        if (rebuild) continue;

        if (watcher) |w| if (w.take()) {
            loadWidgets();
            const next = config.load(gpa, io);
            const same = config.sameLook(gpa, set, next.settings);
            const moved = next.settings.screens != set.screens;
            if (!samePins(set.pins, next.settings.pins)) {
                gpa.free(pinned);
                pinned = pins.load(gpa, io, home, next.settings.pins);
            }
            if (loaded) |*old| old.deinit();
            loaded = next;
            set = next.settings;
            const dressed = tamamo_theme.reread(gpa, io) catch false;
            if (dressed) {
                wins.send(.@"reload-windows");
                power_icon = null;
                cards_gen -%= 1;
            }
            if (moved or dressed) {
                rebuild = true;
                continue;
            }
            if (!same) reshapeBars();
            for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
        };
        if (syncTray()) {
            for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
        }
        const pw = popup_win;
        var wait: u32 = std.math.maxInt(u32);
        held_seen = false;
        for (bars[0..bar_n], 0..) |*b, bi| {
            if (b.p.surf.ack()) |size| _ = c.SDL_SetWindowSize(b.p.window, @intCast(size[0]), @intCast(size[1]));
            try b.p.win.begin(nstime);
            for (events[0..n]) |*e| {
                const target = c.SDL_GetWindowFromEvent(e);
                if (target == b.p.window or (target == null and bi == 0)) _ = try b.p.back.addEvent(&b.p.win, e.*);
            }
            frame(&wins, bi);
            const end_micros = try b.p.win.end(.{});
            wait = @min(wait, b.p.win.waitTime(end_micros));
        }
        if (center) |cc| {
            const now = nowNs();
            const next = cc.tick(if (notes_ns == 0) 0 else @intCast(now - notes_ns), notes_inside);
            notes_ns = @intCast(now);
            if (next) |left| if (!notes_inside) {
                wait = @min(wait, @as(u32, @intCast(std.math.clamp(@divTrunc(left, std.time.ns_per_us) + 1000, 0, std.math.maxInt(u32)))));
            };
        }
        if (notes_win) |p| {
            if (p.surf.ack()) |size| _ = c.SDL_SetWindowSize(p.window, @intCast(size[0]), @intCast(size[1]));
            try p.win.begin(nstime);
            for (events[0..n]) |*e| {
                if (c.SDL_GetWindowFromEvent(e) == p.window) _ = try p.back.addEvent(&p.win, e.*);
            }
            notesFrame();
            const nend = try p.win.end(.{});
            wait = @min(wait, p.win.waitTime(nend));
        }
        if (giveBack()) |left| wait = @min(wait, @as(u32, @intCast(@divTrunc(left, std.time.ns_per_us) + 1000)));
        if (stepQuit(&wins)) |left| wait = @min(wait, @as(u32, @intCast(@divTrunc(left, std.time.ns_per_us) + 1000)));
        if (timer.finished(nowNs())) ringTimer();
        if (timer.nextTick(nowNs())) |left| {
            const until = if (timerHidden(&wins)) @min(timer.ends - nowNs(), 20 * std.time.ns_per_s) else left;
            wait = @min(wait, @as(u32, @intCast(std.math.clamp(@divTrunc(until, std.time.ns_per_us) + 1000, 0, std.math.maxInt(u32) - 1))));
        }
        if (timer_win) |p| {
            if (p.surf.ack()) |size| _ = c.SDL_SetWindowSize(p.window, @intCast(size[0]), @intCast(size[1]));
            try p.win.begin(nstime);
            for (events[0..n]) |*e| {
                if (c.SDL_GetWindowFromEvent(e) == p.window) _ = try p.back.addEvent(&p.win, e.*);
            }
            const did = timer.frame(nowNs(), timer_ghost == null or ghost_until != 0 or ghost_frames < 2);
            const tend = try p.win.end(.{});
            wait = @min(wait, p.win.waitTime(tend));
            if (did.grabbed) timer_from = timer_at;
            if (did.moved) |d| if (timer_ghost != null or @abs(d[0]) + @abs(d[1]) > 4) {
                const area = deskArea();
                timer_at[0] = std.math.clamp(timer_from[0] + @as(i32, @round(d[0])), area[0], area[0] + @max(0, area[2] - timer_mod.size));
                timer_at[1] = std.math.clamp(timer_from[1] + @as(i32, @round(d[1])), area[1], area[1] + @max(0, area[3] - timer_mod.size));
                if (timer_ghost == null) {
                    ghost_frames = 0;
                    timer_ghost = popup.Popup.create(gpa, io, &shell, .{
                        .layer = .top,
                        .namespace = "tamamo-panel-timer-move",
                        .output = bars[0].output,
                        .click_through = true,
                    }, &wakeLoop, true, 109);
                }
                ghost_until = 0;
                wait = 0;
            };
            if (did.dropped and timer_ghost != null) {
                p.surf.place(timer_at[0], timer_at[1], timer_mod.size, timer_mod.size);
                ghost_until = nowNs() + 120 * std.time.ns_per_ms;
                saveWidgets();
            }
            if (did.save) saveWidgets();
        }
        if (timer_ghost) |g| {
            if (g.surf.ack()) |size| _ = c.SDL_SetWindowSize(g.window, @intCast(size[0]), @intCast(size[1]));
            try g.win.begin(nstime);
            _ = timer.draw(nowNs(), timer_at);
            _ = try g.win.end(.{});
            ghost_frames +|= 1;
            if (ghost_frames < 3) wait = @min(wait, 8000);
            if (ghost_until != 0) {
                const rest = ghost_until - nowNs();
                if (rest <= 0) {
                    g.destroy(gpa);
                    timer_ghost = null;
                } else wait = @min(wait, @as(u32, @intCast(@divTrunc(rest, std.time.ns_per_us) + 1000)));
            }
        }
        for (tab_bars[0..tab_n], 0..) |b, i| {
            if (i >= wins.tabs_n) break;
            if (b.p.surf.ack()) |size| _ = c.SDL_SetWindowSize(b.p.window, @intCast(size[0]), @intCast(size[1]));
            try b.p.win.begin(nstime);
            for (events[0..n]) |*e| {
                if (c.SDL_GetWindowFromEvent(e) == b.p.window) _ = try b.p.back.addEvent(&b.p.win, e.*);
            }
            tabsFrame(&wins, &wins.tabs[i]);
            const tend = try b.p.win.end(.{});
            wait = @min(wait, b.p.win.waitTime(tend));
        }
        if (cards_dirty) {
            syncNotes(&shell);
            wait = if (cards_dirty) @min(wait, @as(u32, again_ns / std.time.ns_per_us)) else 0;
        }
        if (center) |cc| if (cc.generation != cards_gen) {
            wait = 0;
        };
        if (switch_since != 0 and switch_bar == null) {
            const rest = switch_delay_ns - (nowNs() - switch_since);
            if (rest <= 0) switch_bar = barAt(wins.ask.x, wins.ask.y) else wait = @min(wait, @as(u32, @intCast(@divTrunc(rest, std.time.ns_per_us) + 1000)));
        }
        want = currentWant();
        syncPopup(&shell);
        if (popup_win == null and want != .none) wait = @min(wait, @as(u32, again_ns / std.time.ns_per_us));
        if (held != null and !tip_inside and tip_left_ns != 0) {
            const rest = tip_grace_ns - (nowNs() - tip_left_ns);
            wait = @min(wait, @as(u32, @intCast(std.math.clamp(@divTrunc(rest, std.time.ns_per_us) + 1000, 0, std.math.maxInt(u32)))));
        }

        const dragging = if (grab) |g| g.active else false;
        if (fold) |f| if (!f.pinned and !dragging and f.left != 0 and !tip_inside) {
            const rest = tip_grace_ns - (nowNs() - f.left);
            wait = @min(wait, @as(u32, @intCast(std.math.clamp(@divTrunc(rest, std.time.ns_per_us) + 1000, 0, std.math.maxInt(u32)))));
        };

        if (pw != null and pw == popup_win) {
            const p = pw.?;
            if (p.surf.ack()) |size| _ = c.SDL_SetWindowSize(p.window, @intCast(size[0]), @intCast(size[1]));
            try p.win.begin(nstime);
            for (events[0..n]) |*e| {
                if (shown == .asking and (e.type == c.SDL_EVENT_KEY_DOWN or e.type == c.SDL_EVENT_KEY_UP or e.type == c.SDL_EVENT_TEXT_INPUT)) continue;
                if (c.SDL_GetWindowFromEvent(e) == p.window) _ = try p.back.addEvent(&p.win, e.*);
            }
            if (shown == .asking) for (events[0..n]) |*e| {
                if (e.type == c.SDL_EVENT_KEY_DOWN and c.SDL_GetWindowFromEvent(e) == p.window) askKey(&e.key);
            };
            switch (shown) {
                .tooltip => |*t| tooltipFrame(t, &wins),
                .menu => |*m| if (!menuFrame(&wins, m)) {
                    menu = null;
                    for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
                },
                .fold => |f| if (!foldFrame(&wins, f)) {
                    fold = null;
                    refreshAll();
                },
                .tray_menu => |m| if (!trayMenuFrame(m)) {
                    tray_menu = null;
                    for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
                },
                .arranging => |bi| if (!arrangeFrame(&wins, bi)) {
                    arranging = null;
                    for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
                },
                .history => if (!historyFrame()) {
                    history = null;
                    arranging = null;
                    for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
                },
                .launcher => if (!launcherFrame(&wins)) {
                    launcher = null;
                    for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
                },
                .switcher => switcherFrame(&wins),
                .asking => askFrame(),
                .quitting => quitFrame(&wins),
                .clips => if (!clipsFrame()) {
                    clip_bar = null;
                    for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
                },
                .ring => |r| ringFrame(&wins, r),
                .none => {},
            }
            const pend = try p.win.end(.{});
            wait = @min(wait, p.win.waitTime(pend));
            if (p.surf.closed) {
                closeMenus();
                for (bars[0..bar_n]) |*b| dvui.refresh(&b.p.win, @src(), null);
            }
        } else if (popup_win != null) {
            wait = 0;
        }

        if (stepMotion()) wait = @min(wait, 6000);
        if (ring_moving) {
            ring_moving = false;
            wait = @min(wait, 6000);
        }
        if (rebuild) continue;
        interrupted = try bars[0].p.back.waitEventTimeout(wait);
        wins.pull();
        answer(&wins);
        if (displaysMoved()) rebuild = true;
        if (rebuild or c.SDL_HasEvents(c.SDL_EVENT_DISPLAY_FIRST, c.SDL_EVENT_DISPLAY_LAST)) continue;
        const had = tab_n;
        if (clips) |k| if (k.takePlaced() and clip_set.paste_on_pick) wins.send(.paste);
        syncTabs(&shell, &wins);
        const had_timer = timer_win != null;
        syncTimer(&shell, &wins);
        if (had_timer != (timer_win != null)) wins.changed = true;
        if (tab_n != had) wins.changed = true;
        const changed = wins.changed;
        wins.changed = false;
        if (changed) matcher.due = true;
        for (bars[0..bar_n]) |*b| {
            if (b.p.surf.closed) rebuild = true;
            if (b.p.surf.ack()) |size| {
                _ = c.SDL_SetWindowSize(b.p.window, @intCast(size[0]), @intCast(size[1]));
                dvui.refresh(&b.p.win, @src(), null);
            }
            if (changed) dvui.refresh(&b.p.win, @src(), null);
        }
    }
}
