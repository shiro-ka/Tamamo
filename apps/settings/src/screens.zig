const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const run = @import("run.zig");
const ui = @import("ui.zig");
const kde_screens = @import("kde_screens.zig");
const config = @import("tamamo_config");
const desktop = @import("tamamo_desktop");
const link = @import("tamamo_link");

const linux = std.os.linux;
const c = dvui.backend.c;

var sources = [_]run.Source{.{ .argv = &.{ "wlr-randr", "--json" } }};
pub var feed: run.Feed = .{ .sources = &sources, .every_ms = 1500 };

const Mode = struct { w: i32, h: i32, hz: f64, preferred: bool = false };

const Screen = struct {
    name: []const u8,
    about: []const u8,
    label: []const u8 = "",
    modes: []Mode,
    on: bool,
    mode: usize = 0,
    w: i32 = 0,
    h: i32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    scale: f64 = 1,
    turn: usize = 0,
    vrr: bool = false,

    fn size(self: *const Screen) [2]i32 {
        const w: f64 = @floatFromInt(self.w);
        const h: f64 = @floatFromInt(self.h);
        const a: i32 = @round(w / self.scale);
        const b: i32 = @round(h / self.scale);
        return if (self.turn % 2 == 1) .{ b, a } else .{ a, b };
    }
};

const Saved = desktop.screens.Saved;
const File = desktop.screens.File;

const turn_names = [_][]const u8{ "normal", "90", "180", "270", "flipped", "flipped-90", "flipped-180", "flipped-270" };
const turn_labels = [_][]const u8{ "通常", "左へ 90°", "180°", "右へ 90°" };
const scales = [_]f64{ 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 3 };

const max_screens = 8;
var arena: std.heap.ArenaAllocator = undefined;
var arena_ready = false;
var screens: []Screen = &.{};
var before: []Screen = &.{};
var seen: u64 = 0;
var edited = false;
var picked: usize = 0;
var main_label: []const u8 = "";
var trying_until: i128 = 0;
var applying: std.atomic.Value(bool) = .init(false);
var guard: std.atomic.Value(i32) = .init(-1);
var drag: ?struct { i: usize, dx: f32, dy: f32, moved: bool = false } = null;
var frozen: ?struct { x: f32, y: f32, k: f32 } = null;

fn parse(a: std.mem.Allocator, text: []const u8) ![]Screen {
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    var out: std.ArrayList(Screen) = .empty;
    for (run.list(v)) |o| {
        if (out.items.len == max_screens) break;
        var modes: std.ArrayList(Mode) = .empty;
        var s: Screen = .{
            .name = run.str(run.get(o, "name")),
            .about = try about(a, o),
            .label = run.str(run.get(o, "description")),
            .modes = &.{},
            .on = run.yes(run.get(o, "enabled")),
            .scale = @max(0.5, run.num(run.get(o, "scale"))),
            .vrr = run.yes(run.get(o, "adaptive_sync")),
        };
        if (!s.on) s.scale = 1;
        var found = false;
        for (run.list(run.get(o, "modes"))) |m| {
            const mode: Mode = .{ .w = @intCast(run.int(run.get(m, "width"))), .h = @intCast(run.int(run.get(m, "height"))), .hz = run.num(run.get(m, "refresh")), .preferred = run.yes(run.get(m, "preferred")) };
            const current = run.yes(run.get(m, "current"));
            if (current or (!found and mode.preferred)) s.mode = modes.items.len;
            if (current) found = true;
            try modes.append(a, mode);
        }
        s.modes = modes.items;
        if (s.modes.len > 0) {
            s.w = s.modes[s.mode].w;
            s.h = s.modes[s.mode].h;
        }
        const pos = run.get(o, "position");
        s.x = @intCast(run.int(run.get(pos, "x")));
        s.y = @intCast(run.int(run.get(pos, "y")));
        for (turn_names, 0..) |t, i| if (std.mem.eql(u8, t, run.str(run.get(o, "transform")))) {
            s.turn = i;
        };
        try out.append(a, s);
    }
    return out.items;
}

fn about(a: std.mem.Allocator, o: std.json.Value) ![]const u8 {
    const make = run.str(run.get(o, "make"));
    const model = run.str(run.get(o, "model"));
    const serial = run.str(run.get(o, "serial"));
    const text = try a.print("{s} {s} {s}", .{ make, model, serial });
    return std.mem.trim(u8, text, " ");
}

fn argvFor(a: std.mem.Allocator, all: []const Screen) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, "wlr-randr");
    for (all) |s| {
        try out.appendSlice(a, &.{ "--output", s.name });
        if (!s.on) {
            try out.append(a, "--off");
            continue;
        }
        try out.append(a, "--on");
        if (s.modes.len > 0) {
            const m = s.modes[s.mode];
            try out.appendSlice(a, &.{ "--mode", if (m.hz > 0) try a.print("{d}x{d}@{d:.6}Hz", .{ m.w, m.h, m.hz }) else try a.print("{d}x{d}", .{ m.w, m.h }) });
        }
        try out.appendSlice(a, &.{
            "--pos",           try a.print("{d},{d}", .{ s.x, s.y }),
            "--scale",         try a.print("{d}", .{s.scale}),
            "--transform",     turn_names[s.turn],
            "--adaptive-sync", if (s.vrr) "enabled" else "disabled",
        });
    }
    return out.items;
}

fn load(a: std.mem.Allocator, io: std.Io) File {
    return desktop.screens.load(a, io);
}

fn sameScreen(s: *const Screen, v: Saved) bool {
    if (s.about.len > 0 and v.about.len > 0) return std.mem.eql(u8, s.about, v.about);
    return std.mem.eql(u8, s.name, v.name);
}

fn savedFor(now: []const Screen, all: []const Saved, i: usize) ?Saved {
    const s = &now[i];
    for (all) |v| if (sameScreen(s, v) and std.mem.eql(u8, s.name, v.name)) return v;
    return for (all) |v| {
        if (!sameScreen(s, v)) continue;
        const taken = for (now, 0..) |*o, j| {
            if (j != i and sameScreen(o, v) and std.mem.eql(u8, o.name, v.name)) break true;
        } else false;
        if (!taken) break v;
    } else null;
}

test "two screens of the same kind keep their own places" {
    const t = std.testing;
    const now = [_]Screen{
        .{ .name = "DP-1", .about = "same", .modes = &.{}, .on = true },
        .{ .name = "DP-2", .about = "same", .modes = &.{}, .on = true },
    };
    const all = [_]Saved{ .{ .name = "DP-1", .about = "same", .x = 0 }, .{ .name = "DP-2", .about = "same", .x = 1920 } };
    try t.expectEqual(0, savedFor(&now, &all, 0).?.x);
    try t.expectEqual(1920, savedFor(&now, &all, 1).?.x);
    const moved = [_]Screen{.{ .name = "HDMI-A-1", .about = "same", .modes = &.{}, .on = true }};
    try t.expectEqualStrings("DP-1", savedFor(&moved, &all, 0).?.name);
    try t.expectEqual(null, savedFor(&now, all[0..1], 1));
}

fn save(a: std.mem.Allocator, io: std.Io) !void {
    var out: std.ArrayList(Saved) = .empty;
    for (screens) |s| {
        const m: Mode = if (s.modes.len > 0) s.modes[s.mode] else .{ .w = 0, .h = 0, .hz = 0 };
        try out.append(a, .{ .name = s.name, .about = s.about, .on = s.on, .width = m.w, .height = m.h, .hz = m.hz, .x = s.x, .y = s.y, .scale = s.scale, .turn = @fromBackingInt(@intCast(@min(s.turn, 3))), .vrr = s.vrr });
    }
    const old: File = load(a, io);
    for (old.screens) |v| {
        const here = for (screens) |*s| {
            if (sameScreen(s, v)) break true;
        } else false;
        if (!here) try out.append(a, v);
    }
    try desktop.screens.save(a, io, .{ .main = old.main, .screens = out.items });
}

fn nearestMode(s: *const Screen, w: i32, h: i32, hz: f64, reach: f64) ?usize {
    var best: ?usize = null;
    var best_far = reach;
    for (s.modes, 0..) |m, i| {
        const far = @abs(m.hz - hz);
        if (m.w != w or m.h != h or far >= best_far) continue;
        best = i;
        best_far = far;
    }
    return best;
}

fn fromKde(a: std.mem.Allocator, io: std.Io, now: []const Screen) ![]const Saved {
    const p = try std.fs.path.join(a, &.{ try config.folder(a), "kwinoutputconfig.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(1 << 20));
    const names = try a.alloc([]const u8, now.len);
    for (now, names) |*s, *n| n.* = s.name;
    const got = try kde_screens.find(a, text, names);
    const out = try a.alloc(Saved, got.len);
    for (got, out) |g, *v| v.* = .{ .name = g.name, .on = g.on, .width = g.width, .height = g.height, .hz = g.hz, .x = g.x, .y = g.y, .scale = g.scale, .turn = @fromBackingInt(@intCast(g.turn)), .vrr = g.vrr };
    return out;
}

pub fn restore(gpa: std.mem.Allocator, io: std.Io) !void {
    var ar: std.heap.ArenaAllocator = .init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    const own: File = load(a, io);
    for (0..5) |try_n| {
        if (try_n > 0) run.nap(300);
        const got = run.capture(&.{ "wlr-randr", "--json" });
        if (!got.ok) continue;
        const now = parse(a, got.text) catch continue;
        const known = for (now) |*s| {
            for (own.screens) |v| {
                if (sameScreen(s, v)) break;
            } else continue;
            break true;
        } else false;
        const wanted = if (known) own.screens else fromKde(a, io, now) catch &.{};
        var any_on = false;
        var differs = false;
        for (now, 0..) |*s, at| {
            const v = savedFor(now, wanted, at) orelse {
                any_on = any_on or s.on;
                continue;
            };
            const old = s.*;
            s.on = v.on;
            s.x = v.x;
            s.y = v.y;
            s.scale = v.scale;
            s.turn = @backingInt(v.turn);
            s.vrr = v.vrr;
            if (nearestMode(s, v.width, v.height, v.hz, if (known) 0.01 else 0.6)) |i| s.mode = i;
            any_on = any_on or s.on;
            if (old.on != s.on or (s.on and (old.x != s.x or old.y != s.y or old.scale != s.scale or old.turn != s.turn or old.vrr != s.vrr or old.mode != s.mode))) differs = true;
        }
        if (!any_on and now.len > 0) {
            const s = lastResort(now);
            s.on = true;
            s.x = 0;
            s.y = 0;
            differs = true;
        }
        if (!differs) return;
        if (run.capture(try argvFor(a, now)).ok) return;
    }
}

fn lastResort(now: []Screen) *Screen {
    for (now) |*s| for ([_][]const u8{ "eDP", "LVDS", "DSI" }) |inside| if (std.mem.startsWith(u8, s.name, inside)) return s;
    return &now[0];
}

const hold_ms = 25_000;

pub fn hold(gpa: std.mem.Allocator, args: []const []const u8) !void {
    _ = linux.setsid();
    var p = [_]linux.pollfd{.{ .fd = 0, .events = linux.POLL.IN, .revents = 0 }};
    const until = run.nowNs() + hold_ms * std.time.ns_per_ms;
    while (true) {
        const left = @divTrunc(until - run.nowNs(), std.time.ns_per_ms);
        if (left <= 0) break;
        const rc = linux.poll(&p, 1, @intCast(left));
        if (linux.errno(rc) == .INTR) continue;
        var b: [1]u8 = undefined;
        if (rc == 1 and linux.read(0, &b, 1) == 1 and b[0] == 'k') return;
        break;
    }
    link.tell(.{ .@"pause-screens" = true });
    defer link.tell(.{ .@"pause-screens" = false });
    var ar: std.heap.ArenaAllocator = .init(gpa);
    defer ar.deinit();
    const a = ar.allocator();
    for (0..5) |try_n| {
        if (try_n > 0) run.nap(300);
        const got = run.capture(&.{ "wlr-randr", "--json" });
        if (!got.ok) continue;
        const now = parse(a, got.text) catch continue;
        if (run.capture(try present(a, args, now)).ok) return;
    }
}

fn present(a: std.mem.Allocator, args: []const []const u8, now: []const Screen) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, "wlr-randr");
    var here = false;
    for (args, 0..) |x, i| {
        if (std.mem.eql(u8, x, "--output") and i + 1 < args.len) here = for (now) |*s| {
            if (std.mem.eql(u8, s.name, args[i + 1])) break true;
        } else false;
        if (here) try out.append(a, x);
    }
    return out.items;
}

fn startGuard() void {
    const back = argvFor(dvui.currentWindow().arena(), before) catch return;
    const argv = std.mem.concat(dvui.currentWindow().arena(), []const u8, &.{ &.{ "/proc/self/exe", "--hold-screens" }, back[1..] }) catch return;
    const child = std.process.spawn(dvui.io, .{ .argv = argv, .stdin = .pipe, .stdout = .ignore, .stderr = .ignore }) catch return;
    guard.store(child.stdin.?.handle, .release);
    var quiet = child;
    quiet.stdin = null;
    tamamo_theme.app.reap(quiet);
}

fn tellGuard(word: u8) void {
    const fd = guard.swap(-1, .acq_rel);
    if (fd < 0) return;
    _ = linux.write(fd, &.{word}, 1);
    _ = linux.close(fd);
}

test "only the screens that are here are put back" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const now = [_]Screen{.{ .name = "DP-1", .about = "", .modes = &.{}, .on = true }};
    const got = try present(ar.allocator(), &.{ "--output", "eDP-1", "--off", "--output", "DP-1", "--on", "--pos", "0,0" }, &now);
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{ "wlr-randr", "--output", "DP-1", "--on", "--pos", "0,0" }), got);
}

fn overlaps(i: usize, x: i32, y: i32) bool {
    const a = screens[i].size();
    for (screens, 0..) |*o, j| {
        if (j == i or !o.on) continue;
        const b = o.size();
        if (x < o.x + b[0] and x + a[0] > o.x and y < o.y + b[1] and y + a[1] > o.y) return true;
    }
    return false;
}

fn stick(v: i32, a: i32, b: i32, reach: i32) i32 {
    if (@abs(v - a) <= reach) return a;
    if (@abs(v - b) <= reach) return b;
    return v;
}

fn settle(i: usize) void {
    const s = &screens[i];
    if (!s.on) return;
    const a = s.size();
    var best: ?[2]i32 = null;
    var best_d: i64 = std.math.maxInt(i64);
    for (screens, 0..) |*o, j| {
        if (j == i or !o.on) continue;
        const b = o.size();
        const ty = stick(std.math.clamp(s.y, o.y - a[1] + 1, o.y + b[1] - 1), o.y, o.y + b[1] - a[1], 160);
        const tx = stick(std.math.clamp(s.x, o.x - a[0] + 1, o.x + b[0] - 1), o.x, o.x + b[0] - a[0], 160);
        for ([_][2]i32{ .{ o.x - a[0], ty }, .{ o.x + b[0], ty }, .{ tx, o.y - a[1] }, .{ tx, o.y + b[1] } }) |p| {
            if (overlaps(i, p[0], p[1])) continue;
            const dx: i64 = p[0] - s.x;
            const dy: i64 = p[1] - s.y;
            const d = dx * dx + dy * dy;
            if (d < best_d) {
                best_d = d;
                best = p;
            }
        }
    }
    if (best) |p| {
        s.x = p[0];
        s.y = p[1];
    }
}

fn normalize() void {
    var x: i32 = std.math.maxInt(i32);
    var y: i32 = std.math.maxInt(i32);
    for (screens) |*s| if (s.on) {
        x = @min(x, s.x);
        y = @min(y, s.y);
    };
    for (screens) |*s| if (s.on) {
        s.x -= x;
        s.y -= y;
    };
}

fn touches(a: *const Screen, b: *const Screen) bool {
    const p = a.size();
    const q = b.size();
    const across = @min(a.x + p[0], b.x + q[0]) - @max(a.x, b.x);
    const down = @min(a.y + p[1], b.y + q[1]) - @max(a.y, b.y);
    return @min(across, down) >= -1 and @min(across, down) <= 1 and @max(across, down) > 1;
}

fn stray() ?usize {
    var linked: [max_screens]bool = @splat(false);
    var first: ?usize = null;
    for (screens, 0..) |*s, i| if (s.on) {
        if (first == null) {
            first = i;
            linked[i] = true;
        } else if (overlaps(i, s.x, s.y)) return i;
    };
    for (screens) |_| for (screens, 0..) |*s, i| {
        if (!s.on or linked[i]) continue;
        for (screens, 0..) |*o, j| if (linked[j] and touches(s, o)) {
            linked[i] = true;
        };
    };
    for (screens, 0..) |*s, i| if (s.on and !linked[i]) return i;
    return null;
}

fn resettle() void {
    for (0..screens.len) |_| settle(stray() orelse break);
    if (stray() != null) for (1..screens.len) |i| settle(i);
    normalize();
}

test "screens that already sit together are left alone" {
    const t = std.testing;
    var all = [_]Screen{
        .{ .name = "A", .about = "", .modes = &.{}, .on = true, .w = 1920, .h = 1080 },
        .{ .name = "B", .about = "", .modes = &.{}, .on = true, .w = 1920, .h = 1080, .x = 1920, .y = 100 },
        .{ .name = "C", .about = "", .modes = &.{}, .on = true, .w = 1920, .h = 1080, .x = 3840, .y = 40 },
    };
    screens = &all;
    defer screens = &.{};
    resettle();
    try t.expectEqual(100, all[1].y);
    try t.expectEqual(40, all[2].y);
    all[2].x = 9000;
    resettle();
    try t.expectEqual(3840, all[2].x);
    try t.expectEqual(100, all[1].y);
    all[2].x = 3000;
    resettle();
    try t.expectEqual(null, stray());
}

fn map() void {
    var box = dvui.box(@src(), .{}, .{ .expand = .horizontal, .min_size_content = .{ .h = 220 }, .background = true, .style = .content, .corners = .all(tamamo_theme.current.radius.card), .margin = .{ .h = 10 } });
    defer box.deinit();
    const rs = box.data().contentRectScale();
    if (frozen == null) {
        var x0: f32 = std.math.floatMax(f32);
        var y0 = x0;
        var x1: f32 = -x0;
        var y1 = x1;
        for (screens) |*s| if (s.on) {
            const z = s.size();
            x0 = @min(x0, @as(f32, @floatFromInt(s.x)));
            y0 = @min(y0, @as(f32, @floatFromInt(s.y)));
            x1 = @max(x1, @as(f32, @floatFromInt(s.x + z[0])));
            y1 = @max(y1, @as(f32, @floatFromInt(s.y + z[1])));
        };
        if (x1 <= x0 or y1 <= y0) return;
        const k = @min(rs.r.w * 0.7 / (x1 - x0), rs.r.h * 0.7 / (y1 - y0));
        frozen = .{ .k = k, .x = rs.r.x + rs.r.w / 2 - (x0 + x1) / 2 * k, .y = rs.r.y + rs.r.h / 2 - (y0 + y1) / 2 * k };
    }
    const f = frozen.?;
    for (dvui.events()) |*e| {
        if (!dvui.eventMatchSimple(e, box.data()) or e.evt != .mouse) continue;
        const m = e.evt.mouse;
        if (m.action == .press and m.button == .left) {
            e.handle(@src(), box.data());
            for (screens, 0..) |*s, i| if (s.on and rectOf(s, f).contains(m.p)) {
                picked = i;
                drag = .{ .i = i, .dx = m.p.x - rectOf(s, f).x, .dy = m.p.y - rectOf(s, f).y };
                dvui.captureMouse(box.data(), e.num);
            };
        } else if (m.action == .motion) {
            const d = drag orelse continue;
            if (!dvui.captured(box.data().id)) continue;
            e.handle(@src(), box.data());
            const s = &screens[d.i];
            const from = rectOf(s, f);
            if (!d.moved and @abs(m.p.x - d.dx - from.x) + @abs(m.p.y - d.dy - from.y) < 4 * rs.s) continue;
            drag.?.moved = true;
            s.x = @round((m.p.x - d.dx - f.x) / f.k);
            s.y = @round((m.p.y - d.dy - f.y) / f.k);
            edited = true;
            dvui.refresh(null, @src(), box.data().id);
        } else if (m.action == .release and m.button == .left and drag != null) {
            e.handle(@src(), box.data());
            dvui.captureMouse(null, e.num);
            if (drag.?.moved) {
                settle(drag.?.i);
                normalize();
            }
            drag = null;
            dvui.refresh(null, @src(), box.data().id);
        }
    }
    const theme = dvui.themeGet();
    for (screens, 0..) |*s, i| {
        if (!s.on) continue;
        const r = rectOf(s, f).insetAll(1.5 * rs.s);
        const on = i == picked;
        r.fill(.all(tamamo_theme.current.radius.part * rs.s), .{ .color = .{ .color = if (on) theme.color(.highlight, .fill) else theme.color(.control, .fill) } });
        r.stroke(.all(tamamo_theme.current.radius.part * rs.s), .{ .thickness = rs.s, .color = .{ .color = if (on) theme.focus else theme.border } });
        const font = theme.font_body;
        const size = font.textSize(s.name).scale(rs.s, dvui.Size.Physical);
        if (size.w < r.w) dvui.renderText(.{
            .font = font,
            .text = s.name,
            .rs = .{ .r = .{ .x = r.x + (r.w - size.w) / 2, .y = r.y + (r.h - size.h) / 2, .w = size.w, .h = size.h }, .s = rs.s },
            .color = theme.color(if (on) .highlight else .control, .text),
        }) catch {};
    }
    if (drag == null) frozen = null;
}

fn rectOf(s: *const Screen, f: @TypeOf(frozen.?)) dvui.Rect.Physical {
    const z = s.size();
    return .{ .x = f.x + @as(f32, @floatFromInt(s.x)) * f.k, .y = f.y + @as(f32, @floatFromInt(s.y)) * f.k, .w = @as(f32, @floatFromInt(z[0])) * f.k, .h = @as(f32, @floatFromInt(z[1])) * f.k };
}

fn tried(ok: bool) void {
    defer applying.store(false, .release);
    if (!ok) {
        tellGuard('k');
        return link.tell(.{ .@"pause-screens" = false });
    }
    trying_until = run.nowNs() + 15 * std.time.ns_per_s;
    edited = false;
    seen = 0;
}

fn undo() void {
    trying_until = 0;
    edited = false;
    seen = 0;
    tellGuard('u');
}

pub fn tick() void {
    if (trying_until == 0) return;
    if (trying_until <= run.nowNs()) return undo();
    dvui.timer(dvui.parentGet().data().id, 250_000);
}

fn refreshState(gpa: std.mem.Allocator) void {
    if (edited or trying_until != 0 or run.working()) return;
    const frame_arena = dvui.currentWindow().arena();
    const text = feed.take(frame_arena, 0, &seen) orelse return;
    if (arena_ready) arena.deinit();
    arena = .init(gpa);
    arena_ready = true;
    const a = arena.allocator();
    const kept = a.dupe(u8, text) catch return;
    screens = parse(a, kept) catch &.{};
    before = a.dupe(Screen, screens) catch &.{};
    if (picked >= screens.len) picked = 0;
    main_label = mainNow(a);
}

fn mainNow(a: std.mem.Allocator) []const u8 {
    const name = c.SDL_GetDisplayName(desktop.screens.mainDisplay(c, load(a, dvui.io).main)) orelse return "";
    return a.dupe(u8, std.mem.span(name)) catch "";
}

fn mainRow(gpa: std.mem.Allocator) void {
    var labels: [max_screens][]const u8 = undefined;
    var names: [max_screens][]const u8 = undefined;
    var n: usize = 0;
    for (screens) |s| if (s.on) {
        labels[n] = s.label;
        names[n] = nameOf(&s);
        n += 1;
    };
    if (n < 2) return;
    var at = desktop.screens.find(main_label, labels[0..n]) orelse 0;
    if (ui.choose("メインの画面", 6, names[0..n], &at)) {
        var ar: std.heap.ArenaAllocator = .init(gpa);
        defer ar.deinit();
        var all = load(ar.allocator(), dvui.io);
        all.main = labels[at];
        if (desktop.screens.save(ar.allocator(), dvui.io, all)) |_| {
            main_label = labels[at];
        } else |_| run.say("設定を保存できませんでした");
    }
    ui.note("通知とタイマーは、この画面に出ます。パネルを「メインの画面だけ」にしたときも、この画面に出ます。", 6);
}

fn nameOf(s: *const Screen) []const u8 {
    return dvui.currentWindow().arena().print("{s}  {s}", .{ s.name, s.about }) catch s.name;
}

pub fn frame(gpa: std.mem.Allocator) void {
    refreshState(gpa);
    ui.heading("画面", 0);
    if (screens.len == 0) {
        ui.note(switch (feed.state(0)) {
            .waiting => "読んでいます",
            else => "ここで変えられるのは、Tamamo のデスクトップに入っているときだけです。KDE では、KDE の設定から変えてください。",
        }, 1);
        return;
    }
    if (applying.load(.acquire)) return ui.note("画面を変えています", 1);
    if (trying_until != 0) {
        const left = trying_until - run.nowNs();
        if (left > 0) {
            var bar = ui.card(2);
            defer bar.deinit();
            var buf: [96]u8 = undefined;
            const secs: u32 = @intCast(@divTrunc(left, std.time.ns_per_s) + 1);
            ui.note(std.fmt.bufPrint(&buf, "この設定のままにしますか。{d} 秒で元に戻ります", .{secs}) catch "", 0);
            var line = dvui.box(@src(), .{ .dir = .horizontal }, .{});
            defer line.deinit();
            if (dvui.button(@src(), "このままにする", .{}, .{ .style = .highlight })) {
                trying_until = 0;
                tellGuard('k');
                var ar: std.heap.ArenaAllocator = .init(gpa);
                defer ar.deinit();
                save(ar.allocator(), dvui.io) catch run.say("設定を保存できませんでした");
                link.tell(.{ .@"pause-screens" = false });
                seen = 0;
            }
            if (dvui.button(@src(), "元に戻す", .{}, .{ .style = .control })) undo();
        }
        return;
    }
    if (screens.len > 1) {
        map();
        var names: [max_screens][]const u8 = undefined;
        mainRow(gpa);
        for (screens, names[0..screens.len]) |*s, *n| n.* = nameOf(s);
        _ = ui.choose("設定する画面", 3, names[0..screens.len], &picked);
    }
    const s = &screens[picked];
    if (screens.len == 1) {
        var buf: [160]u8 = undefined;
        ui.note(std.fmt.bufPrint(&buf, "{s}  {s}", .{ s.name, s.about }) catch s.name, 4);
    } else {
        var on = s.on;
        if (ui.check("この画面を使う", 5, &on)) {
            var others: usize = 0;
            for (screens, 0..) |o, i| if (i != picked and o.on) {
                others += 1;
            };
            if (on or others > 0) {
                s.on = on;
                if (on) {
                    s.x = 100_000;
                    s.y = 0;
                    settle(picked);
                }
                normalize();
                edited = true;
            }
        }
    }
    if (s.on) controls(s, picked);
    if (edited) {
        var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .margin = .{ .y = 16 } });
        defer line.deinit();
        if (dvui.button(@src(), "適用", .{}, .{ .style = .highlight })) {
            if (argvFor(dvui.currentWindow().arena(), screens)) |argv| {
                link.tell(.{ .@"pause-screens" = true });
                applying.store(true, .release);
                startGuard();
                run.steps(&.{.{ .argv = argv, .tries = 5 }}, &tried);
            } else |_| {}
        }
        if (dvui.button(@src(), "やめる", .{}, .{})) {
            edited = false;
            seen = 0;
        }
    }
}

fn controls(s: *Screen, idx: usize) void {
    const a = dvui.currentWindow().arena();
    if (s.modes.len > 0) {
        var sizes: std.ArrayList([2]i32) = .empty;
        var labels: std.ArrayList([]const u8) = .empty;
        var at: usize = 0;
        for (s.modes) |m| {
            const known = for (sizes.items) |z| {
                if (z[0] == m.w and z[1] == m.h) break true;
            } else false;
            if (known) continue;
            if (m.w == s.w and m.h == s.h) at = sizes.items.len;
            sizes.append(a, .{ m.w, m.h }) catch return;
            labels.append(a, a.print("{d} × {d}", .{ m.w, m.h }) catch return) catch return;
        }
        if (ui.choose("解像度", idx * 10 + 100, labels.items, &at)) {
            s.w = sizes.items[at][0];
            s.h = sizes.items[at][1];
            var best: f64 = -1;
            for (s.modes, 0..) |m, i| if (m.w == s.w and m.h == s.h and m.hz > best) {
                best = m.hz;
                s.mode = i;
            };
            resettle();
            edited = true;
        }
        var rates: std.ArrayList(usize) = .empty;
        var rate_labels: std.ArrayList([]const u8) = .empty;
        var rate: usize = 0;
        for (s.modes, 0..) |m, i| if (m.w == s.w and m.h == s.h and m.hz > 0) {
            if (i == s.mode) rate = rates.items.len;
            rates.append(a, i) catch return;
            rate_labels.append(a, a.print("{d:.2} Hz", .{m.hz}) catch return) catch return;
        };
        if (ui.choose("リフレッシュレート", idx * 10 + 101, rate_labels.items, &rate)) {
            s.mode = rates.items[rate];
            edited = true;
        }
    }
    {
        var labels: [scales.len + 1][]const u8 = undefined;
        var values: [scales.len + 1]f64 = undefined;
        var n: usize = 0;
        var at: ?usize = null;
        for (scales) |v| {
            if (@abs(v - s.scale) < 0.01) at = n;
            values[n] = v;
            n += 1;
        }
        if (at == null) {
            at = n;
            values[n] = s.scale;
            n += 1;
        }
        for (values[0..n], labels[0..n]) |v, *l| l.* = a.print("{d:.0} %", .{v * 100}) catch return;
        if (ui.choose("拡大率", idx * 10 + 102, labels[0..n], &at.?)) {
            s.scale = values[at.?];
            resettle();
            edited = true;
        }
    }
    {
        var at: usize = @min(s.turn, 3);
        if (ui.choose("向き", idx * 10 + 103, &turn_labels, &at)) {
            s.turn = at;
            resettle();
            edited = true;
        }
    }
    if (ui.check("可変リフレッシュレートを使う", idx * 10 + 104, &s.vrr)) edited = true;
}
