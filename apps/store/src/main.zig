const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const catalog = @import("catalog.zig");
const fp = @import("flatpak.zig");
const work = @import("work.zig");
const App = catalog.App;

const sdl = dvui.backend.c;
const entypo = dvui.entypo;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 940, .h = 740 },
        .title = "Tamamo Store",
        .org = "shiro-ka",
        .app = "tamamo-store",
    } },
    .initFn = init,
    .frameFn = frame,
};

pub fn main(main_init: std.process.Init) !u8 {
    fp.load() catch return 1;
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_APP_ID, "tamamo-store");
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0");
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_DRIVER, "wayland,x11");
    const desktop = if (std.c.getenv("XDG_CURRENT_DESKTOP")) |d| std.mem.span(d) else "";
    if (std.mem.indexOf(u8, desktop, "GNOME") == null) _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_WAYLAND_ALLOW_LIBDECOR, "0");
    return dvui.App.main(main_init);
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

const Page = enum { find, installed };
const Status = struct { on: bool = false, update: bool = false, busy: bool = false, waiting: bool = false, size: u64 = 0 };

var gpa: std.mem.Allocator = undefined;
var back: work.Work = undefined;
var page: Page = .find;
var category: ?usize = null;
var query: [128]u8 = @splat(0);
var found: std.ArrayList(usize) = .empty;
var found_for: ?u64 = null;
var detail: ?[]const u8 = null;
var detail_text: []const u8 = "";
var detail_arena: std.heap.ArenaAllocator = undefined;
var icons: std.StringHashMapUnmanaged(?[]const u8) = .empty;
var installed: []work.Installed = &.{};
var snap: std.heap.ArenaAllocator = undefined;
var snap_for: u64 = 0;
var apps: []App = &.{};
var by_id: std.StringHashMapUnmanaged(usize) = .empty;
var by_ref: std.StringHashMapUnmanaged(usize) = .empty;
var phase: work.Phase = .loading;
var updates: usize = 0;
var parts: usize = 0;
var checked = false;
var check_failed = false;
var asking_close = false;
var leaving = false;
var size_for: u64 = 0;
var current: ?work.Job = null;
var waiting: []work.Job = &.{};
var failures: []work.Failure = &.{};
var first = true;

fn init(win: *dvui.Window) !void {
    gpa = win.gpa;
    try tamamo_theme.open(win);
    tamamo_theme.app.start(dvui.io);
    detail_arena = .init(gpa);
    snap = .init(gpa);
    back = .{ .gpa = std.heap.c_allocator, .io = dvui.io, .win = win };
    try back.start();
}

fn sync() void {
    back.lock();
    defer back.unlock();
    current = back.current;
    waiting = dvui.currentWindow().arena().dupe(work.Job, back.queue.items) catch &.{};
    if (snap_for == back.version and !first) return;
    first = false;
    snap_for = back.version;
    _ = snap.reset(.retain_capacity);
    const a = snap.allocator();
    phase = back.phase;
    updates = back.updates;
    parts = back.parts;
    checked = back.checked;
    check_failed = back.check_failed;
    failures = a.dupe(work.Failure, back.failures.items) catch &.{};
    for (failures) |*f| f.text = a.dupe(u8, f.text) catch "";
    installed = &.{};
    const copy = a.alloc(work.Installed, back.installed.len) catch return;
    for (back.installed, copy) |f, *t| {
        t.* = f;
        t.id = a.dupe(u8, f.id) catch return;
        t.name = a.dupe(u8, f.name) catch return;
        t.version = a.dupe(u8, f.version) catch return;
        t.ref = a.dupe(u8, f.ref) catch return;
    }
    installed = copy;
    if (apps.ptr != back.apps.ptr) {
        apps = back.apps;
        found_for = null;
        for (apps, 0..) |x, i| {
            by_ref.put(gpa, x.ref, i) catch return;
            const slot = by_id.getOrPut(gpa, x.id) catch return;
            if (!slot.found_existing or std.mem.eql(u8, branchOf(x.ref), "stable")) slot.value_ptr.* = i;
        }
    }
}

fn part(ref: []const u8, i: usize) []const u8 {
    var it = std.mem.splitScalar(u8, ref, '/');
    for (0..i) |_| _ = it.next();
    return it.next() orelse "";
}

fn idOf(ref: []const u8) []const u8 {
    return part(ref, 1);
}

fn branchOf(ref: []const u8) []const u8 {
    return part(ref, 3);
}

fn infoOf(ref: []const u8) ?*const App {
    const i = by_ref.get(ref) orelse by_id.get(idOf(ref)) orelse return null;
    return &apps[i];
}

fn statusOf(ref: []const u8) Status {
    var s: Status = .{};
    for (installed) |x| if (std.mem.eql(u8, x.ref, ref)) {
        s.on = true;
        s.update = x.update;
        s.size = x.size;
    };
    if (current) |j| if (std.mem.eql(u8, j.ref, ref)) {
        s.busy = true;
    };
    for (waiting) |j| if (std.mem.eql(u8, j.ref, ref)) {
        s.waiting = true;
    };
    return s;
}

fn small() dvui.Font {
    const f = dvui.themeGet().font_body;
    return f.withSize(@max(9, f.size - 2));
}

fn sizeText(buf: []u8, v: u64) []const u8 {
    const f: f64 = @floatFromInt(v);
    if (v >= 1_000_000_000) return std.fmt.bufPrint(buf, "{d:.1} GB", .{f / 1e9}) catch "";
    if (v >= 1_000_000) return std.fmt.bufPrint(buf, "{d:.0} MB", .{f / 1e6}) catch "";
    return std.fmt.bufPrint(buf, "{d:.0} KB", .{@max(1, f / 1e3)}) catch "";
}

fn search() void {
    const q = std.mem.trim(u8, std.mem.sliceTo(&query, 0), " ");
    const hash = std.hash.Wyhash.hash(if (category) |c| c + 1 else 0, q);
    if (found_for == hash) return;
    found_for = hash;
    found.clearRetainingCapacity();
    const Hit = struct { at: usize, score: u32 };
    var hits: std.ArrayList(Hit) = .empty;
    const a = dvui.currentWindow().arena();
    for (apps, 0..) |*x, i| {
        if (category) |c| if (x.cats & (@as(u32, 1) << @intCast(c)) == 0) continue;
        const s = if (q.len == 0) 1 else catalog.score(x, q);
        if (s > 0) hits.append(a, .{ .at = i, .score = s }) catch return;
    }
    std.mem.sort(Hit, hits.items, {}, struct {
        fn less(_: void, x: Hit, y: Hit) bool {
            return x.score > y.score;
        }
    }.less);
    for (hits.items) |h| found.append(gpa, h.at) catch return;
}

var search_asked = false;

fn frame() !dvui.App.Result {
    _ = tamamo_theme.follow();
    var closing = tamamo_theme.app.wantsClose();
    for (dvui.events()) |*e| {
        const leave = switch (e.evt) {
            .window => |w| w.action == .close,
            .app => |x| x.action == .quit,
            else => false,
        };
        if (!leave) continue;
        e.handled = true;
        closing = true;
    }
    search_asked = tamamo_theme.app.takeCtrl(.f);
    sync();
    var all = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .style = .window, .padding = .all(8) });
    defer all.deinit();
    const working = current != null or waiting.len > 0;
    if (closing and working) {
        asking_close = true;
        closing = false;
    }
    if (leaving and current == null) closing = true;
    if (!working) asking_close = false;
    top();
    closeBar();
    progress();
    failed();
    if (detail) |ref| showDetail(ref) else switch (page) {
        .find => findPage(),
        .installed => installedPage(),
    }
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key or e.evt.key.action != .down) continue;
        const ke = e.evt.key;
        if (ke.code == .escape or (ke.mod.alt() and ke.code == .left)) close();
    }
    return if (closing) .close else .ok;
}

fn close() void {
    detail = null;
    dvui.refresh(null, @src(), null);
}

fn tab(src: std.builtin.SourceLocation, text: []const u8, on: bool) bool {
    return dvui.button(src, text, .{ .draw_focus = false }, .{ .gravity_y = 0.5, .style = if (on) .highlight else .control, .margin = .{ .x = 2, .w = 2 } });
}

fn top() void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .h = 4 } });
    defer row.deinit();
    if (detail != null and dvui.buttonIcon(@src(), "戻る", entypo.chevron_left, .{ .draw_focus = false }, .{}, .{ .gravity_y = 0.5, .min_size_content = .all(18), .padding = .all(7), .margin = .{ .x = 2, .w = 2 } })) close();
    if (tab(@src(), "探す", detail == null and page == .find)) {
        page = .find;
        close();
    }
    var buf: [64]u8 = undefined;
    const text = if (updates > 0) std.fmt.bufPrint(&buf, "入っているもの(更新 {d})", .{updates}) catch "" else "入っているもの";
    if (tab(@src(), text, detail == null and page == .installed)) {
        page = .installed;
        close();
    }
    const h = dvui.themeGet().font_body.lineHeight();
    const w = std.math.clamp(dvui.windowRect().w - 460, 100, 320);
    var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = query[0 .. query.len - 1] }, .placeholder = "名前や説明で探す" }, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .{ .w = w, .h = h }, .max_size_content = .{ .w = w, .h = h + 20 } });
    if (dvui.firstFrame(te.data().id) or search_asked) dvui.focusWidget(te.data().id, null, null);
    if (te.text_changed) {
        page = .find;
        close();
    }
    te.deinit();
}

fn nameOf(ref: []const u8) []const u8 {
    if (infoOf(ref)) |x| return x.name;
    for (installed) |x| if (std.mem.eql(u8, x.ref, ref)) return x.name;
    return if (ref.len == 0) "すべて" else idOf(ref);
}

fn closeBar() void {
    if (!asking_close) return;
    var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .padding = .all(6) });
    defer row.deinit();
    dvui.labelNoFmt(@src(), if (leaving) "やめています" else "作業中です。閉じると途中で止まります", .{}, .{ .margin = .all(4) });
    if (leaving) return;
    var group = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    defer group.deinit();
    if (tab(@src(), "やめて閉じる", false)) {
        leaving = true;
        back.stopAll();
    }
    if (tab(@src(), "続ける", true)) asking_close = false;
}

fn progress() void {
    if (current) |j| {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = true, .style = .content, .corners = .all(8), .padding = .{ .x = 12, .y = 6, .w = 8, .h = 6 }, .margin = .all(3) });
        defer row.deinit();
        const total = back.percent.load(.monotonic);
        const what = switch (j.kind) {
            .install => "を入れています",
            .uninstall => "を消しています",
            .update => "を更新しています",
        };
        const a = dvui.currentWindow().arena();
        const more = if (waiting.len > 0) std.fmt.allocPrint(a, "・あと {d} 件", .{waiting.len}) catch "" else "";
        if (dvui.button(@src(), "やめる", .{ .draw_focus = false }, .{ .gravity_x = 1, .gravity_y = 0.5 })) back.stop();
        dvui.labelNoFmt(@src(), std.fmt.allocPrint(a, "{s} {s}{s}", .{ nameOf(j.ref), what, more }) catch "", .{}, .{ .gravity_y = 0.5 });
        dvui.progress(@src(), .{ .percent = @as(f32, @floatFromInt(total % 100)) / 100 }, .{ .expand = .horizontal, .gravity_y = 0.5, .min_size_content = .{ .w = 80, .h = 8 }, .margin = .{ .x = 10, .w = 10 } });
    }
}

fn failed() void {
    for (failures, 0..) |f, i| {
        const failure = f.text;
        const stopped = std.ascii.findIgnoreCase(failure, "cancel") != null or std.mem.indexOf(u8, failure, "キャンセル") != null;
        const style: dvui.Theme.Style.Name = if (stopped) .content else .err;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .background = true, .style = style, .corners = .all(8), .padding = .all(8), .margin = .all(3) });
        defer row.deinit();
        if (dvui.buttonIcon(@src(), "閉じる", entypo.cross, .{ .draw_focus = false }, .{}, .{ .gravity_x = 1, .min_size_content = .all(12), .padding = .all(4), .margin = .{}, .style = style })) back.forget(i);
        const text = if (stopped) std.fmt.allocPrint(dvui.currentWindow().arena(), "{s}: やめました", .{nameOf(f.ref)}) catch "やめました" else std.fmt.allocPrint(dvui.currentWindow().arena(), "{s}: {s}", .{ nameOf(f.ref), failure }) catch failure;
        var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .background = false, .padding = .{}, .style = style });
        tl.addText(text, .{});
        tl.deinit();
    }
}

fn icon(id: []const u8, big: bool) ?[]const u8 {
    const a = dvui.currentWindow().arena();
    const key = std.fmt.allocPrint(a, "{s}{s}", .{ if (big) "+" else "-", id }) catch return null;
    if (icons.get(key)) |v| return v;
    const p = std.fmt.allocPrint(a, "{s}icons/{s}/{s}.png", .{ work.root, if (big) "128x128" else "64x64", id }) catch return null;
    const bytes: ?[]const u8 = std.Io.Dir.cwd().readFileAlloc(dvui.io, p, gpa, .limited(1 << 20)) catch null;
    icons.put(gpa, gpa.dupe(u8, key) catch return bytes, bytes) catch {};
    return bytes;
}

fn picture(id: []const u8, name: []const u8, px: f32) void {
    const s: dvui.Size = .all(px);
    const bytes = icon(id, px > 64) orelse if (px > 64) icon(id, false) else null;
    if (bytes) |b| {
        _ = dvui.image(@src(), .{ .source = .{ .imageFile = .{ .bytes = b, .name = id } }, .shrink = .ratio }, .{ .gravity_y = 0.5, .min_size_content = s, .max_size_content = .size(s), .margin = .{ .w = 14 } });
        return;
    }
    const n = if (name.len == 0) 0 else std.unicode.utf8ByteSequenceLength(name[0]) catch 1;
    var box = dvui.box(@src(), .{}, .{ .gravity_y = 0.5, .min_size_content = s, .max_size_content = .size(s), .margin = .{ .w = 14 }, .background = true, .style = .control, .corners = .all(8) });
    dvui.labelNoFmt(@src(), name[0..@min(n, name.len)], .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .expand = .none, .padding = .{} });
    box.deinit();
}

const row_h = 72;

fn entry(ref: []const u8, name: []const u8, about: []const u8, i: usize, w: f32) void {
    var hot = false;
    const s = statusOf(ref);
    const id = idOf(ref);
    const branch = branchOf(ref);
    const line = if (std.mem.eql(u8, branch, "stable")) about else std.fmt.allocPrint(dvui.currentWindow().arena(), "{s}・{s}", .{ branch, about }) catch about;
    var row: dvui.ButtonWidget = undefined;
    row.init(@src(), .{ .draw_focus = false }, .{
        .id_extra = @truncate(std.hash.Wyhash.hash(0, ref)),
        .rect = .{ .x = 0, .y = @as(f32, @floatFromInt(i)) * row_h, .w = w, .h = row_h },
        .background = false,
        .style = .content,
        .margin = .{},
        .corners = .all(6),
        .padding = .{ .x = 12, .w = 16 },
    });
    row.processEvents();
    hot = row.hovered();
    if (hot) row.data().borderRectScale().r.fill(.all(6), .{ .color = .{ .color = dvui.themeGet().color(.control, .fill).opacity(0.5) } });
    {
        var inner = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
        defer inner.deinit();
        picture(id, name, 44);
        const mark = if (s.busy) "作業中" else if (s.waiting) "待っています" else if (s.update) "更新があります" else if (s.on) "入っています" else "";
        dvui.labelNoFmt(@src(), mark, .{ .align_x = 1 }, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .{ .w = 110 }, .padding = .{}, .font = small(), .color_text = if (s.update) .{ .color = dvui.themeGet().focus } else null });
        var texts = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_y = 0.5 });
        defer texts.deinit();
        const room: dvui.Options.MaxSize = .{ .w = @max(60, w - 220), .h = 100 };
        dvui.labelNoFmt(@src(), name, .{}, .{ .padding = .{}, .max_size_content = room });
        dvui.labelNoFmt(@src(), line, .{}, .{ .padding = .{ .y = 2 }, .font = small(), .max_size_content = room });
    }
    const click = row.clicked();
    row.deinit();
    if (click) show(ref);
}

fn show(ref: []const u8) void {
    _ = detail_arena.reset(.retain_capacity);
    const a = detail_arena.allocator();
    detail = a.dupe(u8, ref) catch return;
    detail_text = "";
    size_for = 0;
    if (infoOf(ref)) |x| detail_text = catalog.describe(a, x) catch "";
    dvui.refresh(null, @src(), null);
}

fn center(text: []const u8) void {
    dvui.labelNoFmt(@src(), text, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.4, .expand = .none });
}

fn listArea(id_extra: usize, count: usize, comptime each: fn (usize, f32) void) void {
    const id = dvui.parentGet().extendId(@src(), id_extra);
    var si: dvui.ScrollInfo = dvui.dataGet(null, id, "scroll", dvui.ScrollInfo) orelse .{ .vertical = .given };
    si.virtual_size.h = @as(f32, @floatFromInt(count)) * row_h;
    defer dvui.dataSet(null, id, "scroll", si);
    var scroll = dvui.scrollArea(@src(), .{ .scroll_info = &si }, .{ .id_extra = id_extra, .expand = .both, .background = true, .style = .content, .corners = .all(8) });
    defer scroll.deinit();
    const from: usize = @intFromFloat(@max(0, si.viewport.y / row_h));
    const to = @min(count, from + @as(usize, @intFromFloat(si.viewport.h / row_h)) + 2);
    var i = from;
    while (i < to) : (i += 1) each(i, si.viewport.w);
}

fn findPage() void {
    {
        var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .padding = .{ .h = 4 } });
        defer row.deinit();
        if (chip(0, "すべて", category == null)) category = null;
        for (catalog.categories, 0..) |c, i| if (chip(i + 1, c[0], category == i)) {
            category = i;
        };
    }
    switch (phase) {
        .loading => return center("読んでいます"),
        .fetching => return center("アプリの一覧を Flathub から取っています"),
        .failed => return center("アプリの一覧を取れませんでした。ネットワークを確かめてから、開き直してください"),
        .ready => {},
    }
    search();
    if (found.items.len == 0) return center("見つかりません");
    listArea(@truncate(found_for orelse 0), found.items.len, struct {
        fn f(i: usize, w: f32) void {
            const x = &apps[found.items[i]];
            entry(x.ref, x.name, x.summary, i, w);
        }
    }.f);
}

fn chip(i: usize, text: []const u8, on: bool) bool {
    return dvui.button(@src(), text, .{ .draw_focus = false }, .{ .id_extra = i, .style = if (on) .highlight else .control, .font = small(), .margin = .all(2), .corners = .all(12), .padding = .{ .x = 10, .y = 4, .w = 10, .h = 4 } });
}

fn installedPage() void {
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .x = 4, .y = 4, .w = 4, .h = 6 } });
        defer row.deinit();
        const a = dvui.currentWindow().arena();
        const text = if (!checked) "更新を調べています" else if (check_failed) "更新を調べられませんでした。ネットワークを確かめてから、開き直してください" else if (updates == 0) "すべて新しいバージョンです。更新は毎日、自動でも入ります" else if (parts > 0) std.fmt.allocPrint(a, "更新があります({d} 件。うち、アプリが使う部品 {d} 件)", .{ updates, parts }) catch "" else std.fmt.allocPrint(a, "更新があります({d} 件)", .{updates}) catch "";
        if (updates > 0 and current == null and waiting.len == 0) {
            if (dvui.button(@src(), "すべて更新", .{ .draw_focus = false }, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .highlight })) back.add(.update, "", "");
        }
        dvui.labelNoFmt(@src(), text, .{}, .{ .gravity_y = 0.5, .font = small() });
    }
    listArea(1, installed.len, struct {
        fn f(i: usize, w: f32) void {
            const x = &installed[i];
            var b: [32]u8 = undefined;
            const line = std.fmt.allocPrint(dvui.currentWindow().arena(), "{s}{s}{s}", .{ x.version, if (x.version.len > 0) "・" else "", sizeText(&b, x.size) }) catch "";
            entry(x.ref, if (infoOf(x.ref)) |k| k.name else x.name, line, i, w);
        }
    }.f);
}

fn showDetail(ref: []const u8) void {
    const s = statusOf(ref);
    const id = idOf(ref);
    const app = infoOf(ref);
    const name = nameOf(ref);
    const a = dvui.currentWindow().arena();
    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = true, .style = .content, .corners = .all(8) });
    defer scroll.deinit();
    var body = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .padding = .all(20) });
    defer body.deinit();
    {
        var head = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer head.deinit();
        picture(id, name, 96);
        var texts = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_y = 0.5, .expand = .horizontal });
        defer texts.deinit();
        dvui.labelNoFmt(@src(), name, .{}, .{ .font = dvui.themeGet().font_title, .padding = .{} });
        if (app) |x| {
            var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .background = false, .padding = .{ .y = 4, .h = 4 } });
            tl.addText(x.summary, .{});
            tl.deinit();
            if (x.developer.len > 0) dvui.labelNoFmt(@src(), x.developer, .{}, .{ .font = small(), .padding = .{} });
        }
    }
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .margin = .{ .y = 14, .h = 14 } });
        defer row.deinit();
        if (s.busy or s.waiting) {
            dvui.labelNoFmt(@src(), if (s.busy) "作業中です" else "ほかの作業が終わるのを待っています", .{}, .{ .gravity_y = 0.5 });
        } else if (s.on) {
            if (tab(@src(), "開く", true)) launch(ref);
            if (s.update and tab(@src(), "更新", false)) back.add(.update, id, ref);
            if (tamamo_theme.ui.pressTwice(@src(), ref, "消す", "もう一度押すと消す", .{ .gravity_y = 0.5, .margin = .{ .x = 2, .w = 2 } })) back.add(.uninstall, id, ref);
        } else if (by_ref.contains(ref)) {
            const hash = std.hash.Wyhash.hash(0, ref) | 1;
            if (size_for != hash) {
                size_for = hash;
                back.askSize(ref);
            }
            if (tab(@src(), "入れる", true)) back.add(.install, id, ref);
            back.lock();
            const known = back.size_of != null and std.mem.eql(u8, back.size_of.?, ref);
            const got = back.size;
            back.unlock();
            var b: [32]u8 = undefined;
            var c: [32]u8 = undefined;
            const text = if (!known) "大きさを調べています" else if (got) |g| std.fmt.allocPrint(a, "ダウンロード {s}・入れたあと {s}(ほかに部品が要ることがあります)", .{ sizeText(&b, g[0]), sizeText(&c, g[1]) }) catch "" else "";
            dvui.labelNoFmt(@src(), text, .{}, .{ .gravity_y = 0.5, .font = small(), .margin = .{ .x = 8 } });
        }
    }
    if (detail_text.len > 0) {
        var tl = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal, .background = false, .padding = .{} });
        tl.addText(detail_text, .{});
        tl.deinit();
    }
    var b: [32]u8 = undefined;
    const facts = [_][2][]const u8{
        .{ "バージョン", if (app) |x| x.version else "" },
        .{ "使っている容量", if (s.on) sizeText(&b, s.size) else "" },
        .{ "ライセンス", if (app) |x| x.license else "" },
        .{ "系統", branchOf(ref) },
        .{ "ID", id },
    };
    _ = dvui.spacer(@src(), .{ .min_size_content = .{ .h = 16 } });
    for (facts, 0..) |f, i| {
        if (f[1].len == 0) continue;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .margin = .{ .y = 2, .h = 2 } });
        defer row.deinit();
        dvui.labelNoFmt(@src(), f[0], .{}, .{ .font = small(), .min_size_content = .{ .w = 170 }, .padding = .{} });
        dvui.labelNoFmt(@src(), f[1], .{}, .{ .font = small(), .padding = .{} });
    }
}

fn launch(ref: []const u8) void {
    const child = std.process.spawn(dvui.io, .{ .argv = &.{ "setsid", "-f", "flatpak", "run", ref }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch return;
    (std.Thread.spawn(.{}, reap, .{child}) catch return).detach();
}

fn reap(child: std.process.Child) void {
    var c = child;
    _ = c.wait(dvui.io) catch {};
}

test {
    _ = catalog;
}
