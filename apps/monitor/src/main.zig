const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const watching = @import("watch.zig");
const groups = @import("groups.zig");
const names = @import("names.zig");
const proc = @import("proc.zig");
const linux = std.os.linux;

const sdl = dvui.backend.c;
const entypo = dvui.entypo;
const Physical = dvui.Rect.Physical;
const Item = watching.Item;
const Group = groups.Group;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 900, .h = 720 },
        .title = "Tamamo Monitor",
        .org = "shiro-ka",
        .app = "tamamo-monitor",
    } },
    .initFn = init,
    .frameFn = frame,
};

pub fn main(main_init: std.process.Init) !u8 {
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_APP_ID, "tamamo-monitor");
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_DRIVER, "wayland,x11");
    const desktop = if (std.c.getenv("XDG_CURRENT_DESKTOP")) |d| std.mem.span(d) else "";
    if (std.mem.indexOf(u8, desktop, "GNOME") == null) _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_WAYLAND_ALLOW_LIBDECOR, "0");
    return dvui.App.main(main_init);
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

const Sort = enum { name, cpu, mem };
const Row = struct { group: usize, member: ?usize };
const Target = struct { pid: i32, start: u64 };

var gpa: std.mem.Allocator = undefined;
const theme = &tamamo_theme.current;
var watch: watching.Watch = undefined;
var arena: std.heap.ArenaAllocator = undefined;
var seen: u64 = 0;
var items: []Item = &.{};
var now: watching.Now = .{};
var lines: watching.Lines = .{};
var list: []Group = &.{};
var rows: std.ArrayList(Row) = .empty;
var rank: std.AutoHashMapUnmanaged(u64, usize) = .empty;
var everyone = false;
var sort: Sort = .cpu;
var up = false;
var opened: std.AutoHashMapUnmanaged(u64, void) = .empty;
var picked: ?u64 = null;
var picked_pid: ?i32 = null;
var armed_until: i128 = 0;
var stuck = false;
var asked: std.ArrayList(Target) = .empty;
var asked_label: [128]u8 = undefined;
var asked_len: usize = 0;
var asked_ns: i128 = 0;
var message: []const u8 = "";
var message_buf: [128]u8 = undefined;
var filter_buf: [128]u8 = @splat(0);
var mouse_in = false;
var samples: u32 = 0;
var stale = true;

fn init(win: *dvui.Window) !void {
    gpa = win.gpa;
    try tamamo_theme.open(win);
    tamamo_theme.app.start(dvui.io);
    arena = .init(gpa);
    watch = .{ .gpa = std.heap.c_allocator, .win = win };
    try watch.start();
}

fn dupeItems(a: std.mem.Allocator, from: []const Item) ![]Item {
    const out = try a.alloc(Item, from.len);
    for (from, out) |f, *t| {
        t.* = f;
        t.name = try a.dupe(u8, f.name);
        t.command = try a.dupe(u8, f.command);
        t.app = try a.dupe(u8, f.app);
    }
    return out;
}

fn sync() !void {
    {
        watch.lock();
        defer watch.unlock();
        if (watch.version != seen) {
            seen = watch.version;
            samples +|= 1;
            _ = arena.reset(.retain_capacity);
            items = &.{};
            list = &.{};
            items = try dupeItems(arena.allocator(), watch.items);
            now = watch.now;
            lines = watch.lines;
            stale = true;
        }
    }
    if (stale) try arrange();
    stale = false;
}

fn labelOf(g: *const Group) []const u8 {
    return names.of(gpa, g.label);
}

fn arrange() !void {
    const a = arena.allocator();
    list = try groups.build(a, items, linux.getuid(), everyone);
    const q = std.mem.sliceTo(&filter_buf, 0);
    var order: std.ArrayList(usize) = .empty;
    for (list, 0..) |*g, i| {
        if (q.len > 0 and std.ascii.findIgnoreCase(labelOf(g), q) == null and std.ascii.findIgnoreCase(g.label, q) == null) {
            const inside = for (g.members.items) |m| {
                if (std.ascii.findIgnoreCase(items[m].command, q) != null) break true;
            } else false;
            if (!inside) continue;
        }
        try order.append(a, i);
    }
    std.mem.sort(usize, order.items, {}, before);
    if (mouse_in and samples > 3 and rank.count() > 0) std.mem.sort(usize, order.items, {}, struct {
        fn f(_: void, x: usize, y: usize) bool {
            const last = std.math.maxInt(usize);
            return (rank.get(list[x].key) orelse last) < (rank.get(list[y].key) orelse last);
        }
    }.f);
    rank.clearRetainingCapacity();
    rows.clearRetainingCapacity();
    var alive = false;
    for (order.items, 0..) |i, n| {
        const g = &list[i];
        try rank.put(gpa, g.key, n);
        try rows.append(gpa, .{ .group = i, .member = null });
        if (picked == g.key and picked_pid == null) alive = true;
        if (g.members.items.len < 2 or !opened.contains(g.key)) continue;
        std.mem.sort(usize, g.members.items, {}, struct {
            fn f(_: void, x: usize, y: usize) bool {
                return items[x].mem > items[y].mem;
            }
        }.f);
        for (g.members.items) |m| {
            try rows.append(gpa, .{ .group = i, .member = m });
            if (picked == g.key and picked_pid == items[m].pid) alive = true;
        }
    }
    if (!alive) {
        picked = null;
        picked_pid = null;
        armed_until = 0;
    }
}

fn before(_: void, x: usize, y: usize) bool {
    const a = &list[x];
    const b = &list[y];
    const less = switch (sort) {
        .name => std.ascii.lessThanIgnoreCase(labelOf(a), labelOf(b)),
        .cpu => if (@abs(a.cpu - b.cpu) < 0.005) return a.mem > b.mem else a.cpu < b.cpu,
        .mem => if (a.mem == b.mem) return a.key < b.key else a.mem < b.mem,
    };
    return less == up;
}

fn size(buf: []u8, v: u64) []const u8 {
    const f: f64 = @floatFromInt(v);
    if (v >= 10 << 30) return std.fmt.bufPrint(buf, "{d:.0} GB", .{f / (1 << 30)}) catch "";
    if (v >= 1 << 30) return std.fmt.bufPrint(buf, "{d:.1} GB", .{f / (1 << 30)}) catch "";
    if (v >= 1 << 20) return std.fmt.bufPrint(buf, "{d:.0} MB", .{f / (1 << 20)}) catch "";
    return std.fmt.bufPrint(buf, "{d:.0} KB", .{f / 1024}) catch "";
}

fn speed(buf: []u8, v: f64) []const u8 {
    var b: [32]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s}/秒", .{size(&b, @intFromFloat(@max(0, v)))}) catch "";
}

fn share(cpu: f32) f32 {
    return cpu / @as(f32, @floatFromInt(@max(1, now.core_n))) * 100;
}

fn small() dvui.Font {
    const f = dvui.themeGet().font_body;
    return f.withSize(@max(9, f.size - 2));
}

var search_asked = false;

fn frame() !dvui.App.Result {
    _ = tamamo_theme.follow();
    const closing = tamamo_theme.app.wantsClose();
    search_asked = tamamo_theme.app.takeCtrl(.f);
    watch.look(sdl.SDL_GetWindowFlags(dvui.currentWindow().backend.impl.window) & sdl.SDL_WINDOW_INPUT_FOCUS != 0);
    try sync();
    follow();
    var all = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .style = .window, .padding = .all(8) });
    defer all.deinit();
    cards();
    tools();
    slow();
    header();
    try table();
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key or e.evt.key.action != .down) continue;
        const ke = e.evt.key;
        if (ke.code == .escape) {
            if (armed()) armed_until = 0 else if (stuck) forget() else {
                picked = null;
                picked_pid = null;
            }
        } else if (ke.code == .delete and picked != null) press();
        dvui.refresh(null, @src(), null);
    }
    return if (closing) .close else .ok;
}

fn cards() void {
    var row = dvui.box(@src(), .{ .dir = .horizontal, .equal_space = true }, .{ .expand = .horizontal, .min_size_content = .{ .h = 116 } });
    defer row.deinit();
    var a: [64]u8 = undefined;
    var b: [64]u8 = undefined;
    var c: [160]u8 = undefined;
    var d: [64]u8 = undefined;
    card(0, "CPU", std.fmt.bufPrint(&a, "{d:.0} %", .{now.cpu * 100}) catch "", std.fmt.bufPrint(&c, "{d} コア", .{now.core_n}) catch "", &.{&lines.cpu}, 1);
    {
        const swap = if (now.swap_used > 64 << 20) std.fmt.bufPrint(&c, "/ {s}・スワップ {s}", .{ size(&b, now.mem_total), size(&d, now.swap_used) }) catch "" else std.fmt.bufPrint(&c, "/ {s}", .{size(&b, now.mem_total)}) catch "";
        card(1, "メモリ", size(&a, now.mem_used), swap, &.{&lines.mem}, 1);
    }
    if (now.gpu) |g| {
        const note = if (g.other) |o| switch (o) {
            .asleep => "NVIDIA は休止中",
            .idle => "NVIDIA は待機中",
            .busy => |x| std.fmt.bufPrint(&c, "NVIDIA {d:.0} %", .{x * 100}) catch "",
        } else if (g.temp) |t| std.fmt.bufPrint(&c, "{s} / {s}・{d} ℃", .{ size(&b, g.mem_used), size(&d, g.mem_total), t }) catch "" else std.fmt.bufPrint(&c, "{s} / {s}", .{ size(&b, g.mem_used), size(&d, g.mem_total) }) catch "";
        card(2, "GPU", std.fmt.bufPrint(&a, "{d:.0} %", .{g.busy * 100}) catch "", note, &.{&lines.gpu}, 1);
    }
    card(3, "ネットワーク", speed(&a, now.net[0]), std.fmt.bufPrint(&c, "送信 {s}", .{speed(&b, now.net[1])}) catch "", &.{ &lines.net[0], &lines.net[1] }, 0);
    card(4, "ディスク", speed(&a, now.disk[0]), std.fmt.bufPrint(&c, "書込 {s}", .{speed(&b, now.disk[1])}) catch "", &.{ &lines.disk[0], &lines.disk[1] }, 0);
}

fn card(idx: usize, title: []const u8, value: []const u8, note: []const u8, graphs: []const *const [watching.history]f32, top: f32) void {
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = idx, .expand = .both, .background = true, .style = .content, .corners = .all(8), .padding = .all(10), .margin = .all(3) });
    defer box.deinit();
    const rs = box.data().borderRectScale();
    var most = top;
    if (top == 0) {
        most = 64 << 10;
        for (graphs) |g| for (g) |v| {
            most = @max(most, v);
        };
    }
    const old = dvui.clip(rs.r);
    for (graphs, 0..) |g, i| graph(rs, g, most, if (i == 0) theme.accent else theme.text, i == 0);
    dvui.clipSet(old);
    dvui.labelNoFmt(@src(), title, .{}, .{ .font = small(), .padding = .{} });
    dvui.labelNoFmt(@src(), value, .{}, .{ .font = dvui.themeGet().font_heading, .padding = .{ .y = 2 } });
    dvui.labelNoFmt(@src(), note, .{}, .{ .font = small(), .padding = .{ .y = 2 } });
}

fn graph(rs: dvui.RectScale, g: *const [watching.history]f32, most: f32, col: dvui.Color, fill: bool) void {
    const a = dvui.currentWindow().arena();
    var path: dvui.Path.Builder = .init(a);
    defer path.deinit();
    const h = rs.r.h * 0.55;
    const base = rs.r.y + rs.r.h - 1;
    const w = rs.r.w / @as(f32, watching.history - 1);
    for (g, 0..) |v, i| {
        const x = rs.r.x + @as(f32, @floatFromInt(i)) * w;
        const y = base - std.math.clamp(v / most, 0, 1) * h;
        path.addPoint(.{ .x = x, .y = y });
        if (fill) {
            const x1 = @round(x + w);
            const x0 = @round(x);
            (Physical{ .x = x0, .y = y, .w = x1 - x0, .h = base + 1 - y }).fill(.{}, .{ .color = .{ .color = col.opacity(0.16) } });
        }
    }
    path.build().stroke(.{ .thickness = @max(1, rs.s), .color = .{ .color = col.opacity(if (fill) 0.8 else 0.35) }, .join = .strip });
}

fn button(src: std.builtin.SourceLocation, text: []const u8, on: bool) bool {
    return dvui.button(src, text, .{ .draw_focus = false }, .{ .gravity_y = 0.5, .style = if (on) .highlight else .control, .margin = .{ .x = 2, .w = 2 } });
}

fn tools() void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .x = 2, .y = 6, .w = 2, .h = 4 } });
    defer row.deinit();
    if (button(@src(), "自分のもの", !everyone)) {
        everyone = false;
        stale = true;
    }
    if (button(@src(), "すべて", everyone)) {
        everyone = true;
        stale = true;
    }
    if (picked != null) {
        const on = armed();
        const id = dvui.parentGet().extendId(@src(), 0);
        if (on) dvui.timer(id, @intCast(@divTrunc(armed_until - dvui.frameTimeNS(), std.time.ns_per_us) + 1000));
        if (dvui.button(@src(), if (on) "もう一度押すと終了" else "終了", .{ .draw_focus = false }, .{ .gravity_x = 1, .gravity_y = 0.5, .style = if (on) .err else .control })) press();
    }
    {
        const w = std.math.clamp(dvui.windowRect().w - 560, 80, 220);
        var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = filter_buf[0 .. filter_buf.len - 1] }, .placeholder = "絞り込む" }, .{ .gravity_y = 0.5, .min_size_content = .{ .w = w, .h = dvui.themeGet().font_body.lineHeight() }, .max_size_content = .{ .w = w, .h = 100 } });
        if (search_asked) dvui.focusWidget(te.data().id, null, null);
        if (te.text_changed) {
            stale = true;
            rank.clearRetainingCapacity();
        }
        te.deinit();
    }
    if (message.len > 0) dvui.labelNoFmt(@src(), message, .{}, .{ .gravity_y = 0.5, .font = small() });
}

fn slow() void {
    if (!stuck) return;
    var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .gravity_y = 1, .padding = .{ .x = 2, .w = 2, .y = 6 } });
    defer row.deinit();
    const text = std.fmt.allocPrint(dvui.currentWindow().arena(), "{s} が終わりません。保存するか聞いているかもしれません", .{asked_label[0..asked_len]}) catch "";
    dvui.labelNoFmt(@src(), text, .{}, .{ .margin = .all(4) });
    var group = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    defer group.deinit();
    if (tamamo_theme.ui.pressTwice(@src(), "", "強制終了", "もう一度押すと強制終了", .{ .gravity_y = 0.5 })) {
        for (asked.items) |t| _ = signal(t, .KILL);
    }
    if (dvui.button(@src(), "待つ", .{ .draw_focus = false }, .{ .gravity_y = 0.5 })) forget();
}

fn forget() void {
    asked.clearRetainingCapacity();
    stuck = false;
    dvui.refresh(null, @src(), null);
}

fn armed() bool {
    return dvui.frameTimeNS() < armed_until;
}

const num_w = 92;

fn head(src: std.builtin.SourceLocation, text: []const u8, s: Sort, opts: dvui.Options) void {
    const mark = if (sort != s) "" else if (up) " ▲" else " ▼";
    const label = std.fmt.allocPrint(dvui.currentWindow().arena(), "{s}{s}", .{ text, mark }) catch text;
    if (!dvui.button(src, label, .{ .draw_focus = false }, opts.override(.{ .font = small(), .background = false, .margin = .{}, .padding = .{ .x = 6, .y = 4, .w = 6, .h = 4 } }))) return;
    if (sort == s) up = !up else {
        sort = s;
        up = s == .name;
    }
    rank.clearRetainingCapacity();
    stale = true;
}

fn header() void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .x = 4, .w = 14 } });
    defer row.deinit();
    head(@src(), "メモリ", .mem, .{ .gravity_x = 1, .min_size_content = .{ .w = num_w - 12 } });
    head(@src(), "CPU", .cpu, .{ .gravity_x = 1, .min_size_content = .{ .w = num_w - 12 } });
    head(@src(), "名前", .name, .{});
}

fn table() !void {
    const row_h: f32 = @ceil(dvui.themeGet().font_body.lineHeight() + 8);
    const id = dvui.parentGet().extendId(@src(), 0);
    var si: dvui.ScrollInfo = dvui.dataGet(null, id, "scroll", dvui.ScrollInfo) orelse .{ .vertical = .given };
    si.virtual_size.h = row_h * @as(f32, @floatFromInt(rows.items.len));
    defer dvui.dataSet(null, id, "scroll", si);
    var scroll = dvui.scrollArea(@src(), .{ .scroll_info = &si }, .{ .expand = .both, .background = true, .style = .content, .corners = .all(8) });
    defer scroll.deinit();
    const was_in = mouse_in;
    mouse_in = scroll.data().borderRectScale().r.contains(dvui.currentWindow().mouse_pt);
    if (was_in and !mouse_in) stale = true;
    const from: usize = @intFromFloat(@max(0, si.viewport.y / row_h));
    const to = @min(rows.items.len, from + @as(usize, @intFromFloat(si.viewport.h / row_h)) + 2);
    if (from >= to) return;
    for (rows.items[from..to], from..) |r, i| drawRow(r, i, row_h, si.viewport.w);
}

fn drawRow(r: Row, i: usize, h: f32, w: f32) void {
    const g = &list[r.group];
    const it: *const Item = if (r.member) |m| &items[m] else &items[g.lead];
    const many = g.members.items.len > 1;
    const on = picked == g.key and (if (r.member == null) picked_pid == null else picked_pid == it.pid);
    const key: usize = @truncate(if (r.member == null) g.key else g.key ^ (@as(u64, @intCast(it.pid)) *% 0x9e3779b97f4a7c15));
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .id_extra = key,
        .rect = .{ .x = 0, .y = @as(f32, @floatFromInt(i)) * h, .w = w, .h = h },
        .background = on,
        .style = if (on) .highlight else .content,
        .corners = .all(4),
        .padding = .{ .x = if (r.member == null) 4 else 34, .w = 14 },
    });
    defer row.deinit();
    if (r.member == null) {
        if (many) {
            const open = opened.contains(g.key);
            if (dvui.buttonIcon(@src(), "開く", if (open) entypo.chevron_down else entypo.chevron_right, .{ .draw_focus = false }, .{}, .{ .gravity_y = 0.5, .min_size_content = .all(12), .padding = .all(6), .margin = .{}, .background = false, .tab_index = 0 })) {
                if (open) _ = opened.remove(g.key) else opened.put(gpa, g.key, {}) catch {};
                stale = true;
                dvui.refresh(null, @src(), null);
            }
        } else _ = dvui.spacer(@src(), .{ .min_size_content = .all(24) });
    }
    var b: [48]u8 = undefined;
    const cpu = share(if (r.member == null) g.cpu else it.cpu);
    const mem = if (r.member == null) g.mem else it.mem;
    const heavy = cpu >= 25;
    dvui.labelNoFmt(@src(), if (mem == 0) "" else size(&b, mem), .{ .align_x = 1 }, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .{ .w = num_w }, .padding = .{} });
    dvui.labelNoFmt(@src(), if (cpu < 0.05) "0 %" else std.fmt.bufPrint(&b, "{d:.1} %", .{cpu}) catch "", .{ .align_x = 1 }, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .{ .w = num_w }, .padding = .{}, .color_text = if (heavy) .{ .color = theme.accent } else null });
    const arena_f = dvui.currentWindow().arena();
    const text = if (r.member != null)
        std.fmt.allocPrint(arena_f, "{d}  {s}", .{ it.pid, if (it.command.len > 0) it.command else it.name }) catch it.name
    else if (many)
        std.fmt.allocPrint(arena_f, "{s}  ({d})", .{ labelOf(g), g.members.items.len }) catch g.label
    else
        labelOf(g);
    const room = @max(40, w - 2 * num_w - 60);
    dvui.labelNoFmt(@src(), text, .{}, .{ .gravity_y = 0.5, .padding = .{}, .max_size_content = .{ .w = room, .h = 100 }, .font = if (r.member != null) small() else null });
    if (dvui.clickedEx(row.data(), .{ .hover_cursor = .arrow })) |_| {
        picked = g.key;
        picked_pid = if (r.member == null) null else it.pid;
        armed_until = 0;
        message = "";
        dvui.refresh(null, @src(), null);
    }
}

fn press() void {
    message = "";
    if (!armed()) {
        armed_until = dvui.frameTimeNS() + 5 * std.time.ns_per_s;
        dvui.refresh(null, @src(), null);
        return;
    }
    armed_until = 0;
    const key = picked orelse return;
    const g = for (list) |*g| {
        if (g.key == key) break g;
    } else return;
    if (g.key == 2) {
        message = "カーネルは終了できません";
        return;
    }
    forget();
    if (picked_pid) |pid| {
        for (items) |it| if (it.pid == pid) asked.append(gpa, .{ .pid = pid, .start = it.start }) catch return;
        keepLabel(g.label);
    } else {
        keepLabel(labelOf(g));
        if (g.app.len > 0) {
            for (g.members.items) |m| asked.append(gpa, .{ .pid = items[m].pid, .start = items[m].start }) catch return;
        } else asked.append(gpa, .{ .pid = items[g.lead].pid, .start = items[g.lead].start }) catch return;
    }
    const all = asked.items.len;
    var denied: usize = 0;
    var i: usize = 0;
    while (i < asked.items.len) {
        if (signal(asked.items[i], .TERM) == .denied) {
            denied += 1;
            _ = asked.orderedRemove(i);
        } else i += 1;
    }
    asked_ns = watching.nowNs();
    if (denied == all) {
        message = "権限がないので終了できません";
    } else if (denied > 0) {
        message = std.fmt.bufPrint(&message_buf, "{d}個のうち{d}個は、権限がないので終了できません", .{ all, denied }) catch "";
    }
}

fn keepLabel(text: []const u8) void {
    var n = @min(text.len, asked_label.len);
    while (n > 0 and n < text.len and text[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(asked_label[0..n], text[0..n]);
    asked_len = n;
}

fn running(t: Target) bool {
    var path: [64]u8 = undefined;
    var buf: [1024]u8 = undefined;
    const p = std.fmt.bufPrint(&path, "/proc/{d}/stat", .{t.pid}) catch return false;
    const s = proc.parseStat(proc.read(p, &buf) orelse return false) orelse return false;
    return s.start == t.start and s.state != 'Z';
}

fn signal(t: Target, sig: linux.SIG) enum { sent, gone, denied } {
    const rc = linux.pidfd_open(t.pid, 0);
    if (linux.errno(rc) != .SUCCESS) return .gone;
    const fd: i32 = @intCast(rc);
    defer _ = linux.close(fd);
    if (!running(t)) return .gone;
    return switch (linux.errno(linux.pidfd_send_signal(fd, sig, null, 0))) {
        .SUCCESS => .sent,
        .PERM => .denied,
        else => .gone,
    };
}

fn follow() void {
    if (asked.items.len == 0) return;
    const alive = for (asked.items) |t| {
        if (running(t)) break true;
    } else false;
    if (!alive) {
        forget();
        if (message.len == 0) message = "終了しました";
        return;
    }
    if (watching.nowNs() - asked_ns > 4 * std.time.ns_per_s) stuck = true;
}

test {
    _ = groups;
    _ = names;
    _ = proc;
}
