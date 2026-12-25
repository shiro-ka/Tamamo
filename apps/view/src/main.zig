const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const lib = @import("lib.zig");
const docs = @import("doc.zig");
const engine = @import("engine.zig");
const folder = @import("folder.zig");

const sdl = dvui.backend.c;
const entypo = dvui.entypo;
const Physical = dvui.Rect.Physical;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 1000, .h = 760 },
        .title = "Tamamo View",
        .org = "shiro-ka",
        .app = "tamamo-view",
    } },
    .initFn = init,
    .frameFn = frame,
    .deinitFn = deinit,
};

var start_at: ?[]const u8 = null;

pub fn main(main_init: std.process.Init) !u8 {
    var args = try main_init.minimal.args.iterateAllocator(main_init.gpa);
    defer args.deinit();
    _ = args.next();
    if (args.next()) |a| start_at = try main_init.arena.allocator().dupe(u8, a);
    lib.load() catch return 1;
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_APP_ID, "tamamo-view");
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_DRIVER, "wayland,x11");
    const desktop = if (std.c.getenv("XDG_CURRENT_DESKTOP")) |d| std.mem.span(d) else "";
    if (std.mem.indexOf(u8, desktop, "GNOME") == null) _ = sdl.SDL_SetHint(sdl.SDL_HINT_VIDEO_WAYLAND_ALLOW_LIBDECOR, "0");
    return dvui.App.main(main_init);
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

const Held = struct { tex: dvui.Texture, want: docs.Want };
const Slot = struct {
    base: ?Held = null,
    detail: ?Held = null,

    fn drop(self: *Slot) void {
        if (self.base) |h| h.tex.destroyLater();
        if (self.detail) |h| h.tex.destroyLater();
        self.* = .{};
    }
};
const Fit = enum { page, width, free };
const Spot = struct { page: u32, x: f64, y: f64 };

var gpa: std.mem.Allocator = undefined;
var eng: engine.Engine = undefined;
var path: []u8 = "";
var is_pdf = false;
var around: folder.List = .{};
var state: engine.State = .empty;
var frame_n: u64 = 0;
var sizes: []docs.Size = &.{};
var tops: []f64 = &.{};
var slots: []Slot = &.{};
var shown_id: u32 = 0;
var fit: Fit = .page;
var k: f64 = 1;
var ox: f64 = 0;
var oy: f64 = 0;
var turn: u2 = 0;
var area: Physical = .{};
var unit: f64 = 1;
var pan: ?dvui.Point.Physical = null;
var sel_from: ?Spot = null;
var sel_to: ?Spot = null;
var sel_dirty = false;
var sel_rects: std.ArrayList(engine.Hit) = .empty;
var searching = false;
var search_focus = false;
var search_buf: [256]u8 = @splat(0);
var hits: std.ArrayList(engine.Hit) = .empty;
var hit_at: ?usize = null;
var hits_done = false;
var password_buf: [128]u8 = @splat(0);
var tried_password = false;
var full = false;
var fresh = false;
var said: []const u8 = "";
var said_until: i128 = 0;

var drop_mutex: std.c.pthread_mutex_t = .{};
var dropped: ?[]u8 = null;

fn watchDrop(_: ?*anyopaque, ev: [*c]sdl.SDL_Event) callconv(.c) bool {
    if (ev.*.type != sdl.SDL_EVENT_DROP_FILE or ev.*.drop.data == null) return true;
    _ = std.c.pthread_mutex_lock(&drop_mutex);
    defer _ = std.c.pthread_mutex_unlock(&drop_mutex);
    if (dropped) |old| std.heap.c_allocator.free(old);
    dropped = std.heap.c_allocator.dupe(u8, std.mem.span(ev.*.drop.data)) catch null;
    dvui.refresh(eng.win, @src(), null);
    return true;
}

fn takeDrop() void {
    _ = std.c.pthread_mutex_lock(&drop_mutex);
    const p = dropped;
    dropped = null;
    _ = std.c.pthread_mutex_unlock(&drop_mutex);
    const own = p orelse return;
    defer std.heap.c_allocator.free(own);
    openPath(own);
}

fn init(win: *dvui.Window) !void {
    gpa = win.gpa;
    try tamamo_theme.open(win);
    tamamo_theme.app.start(dvui.io);
    eng = .{ .gpa = std.heap.c_allocator, .win = win };
    try eng.start();
    _ = sdl.SDL_AddEventWatch(watchDrop, null);
    if (start_at) |p| {
        const abs = try folder.absolute(gpa, dvui.io, p);
        defer gpa.free(abs);
        openPath(abs);
    }
}

fn deinit(_: *dvui.Window) void {
    around.clear(gpa);
    gpa.free(path);
    gpa.free(slots);
    gpa.free(sizes);
    gpa.free(tops);
    sel_rects.deinit(gpa);
    hits.deinit(gpa);
}

fn say(text: []const u8) void {
    said = text;
    said_until = engine.nowNs() + 2 * std.time.ns_per_s;
}

fn openPath(p: []const u8) void {
    const own = gpa.dupe(u8, p) catch return;
    gpa.free(path);
    path = own;
    is_pdf = folder.isPdf(dvui.io, own);
    around.load(gpa, dvui.io, own) catch {};
    turn = 0;
    fit = if (is_pdf) .width else .page;
    ox = 0;
    oy = 0;
    tried_password = false;
    searching = false;
    search_buf = @splat(0);
    clearDoc();
    state = .loading;
    eng.open(own, null, is_pdf) catch {};
    const title = std.fmt.allocPrintSentinel(gpa, "{s}", .{std.fs.path.basename(own)}, 0) catch return;
    defer gpa.free(title);
    var n: c_int = 0;
    const list = sdl.SDL_GetWindows(&n) orelse return;
    defer sdl.SDL_free(@ptrCast(list));
    if (n > 0) _ = sdl.SDL_SetWindowTitle(list[0], title.ptr);
}

fn clearDoc() void {
    if (slots.len > 0) for (slots) |*s| s.drop();
    gpa.free(slots);
    gpa.free(sizes);
    gpa.free(tops);
    slots = &.{};
    sizes = &.{};
    tops = &.{};
    sel_from = null;
    sel_to = null;
    sel_rects.clearRetainingCapacity();
    hits.clearRetainingCapacity();
    hit_at = null;
}

fn step(d: i32) void {
    const next = around.beside(path, d) orelse return;
    const own = gpa.dupe(u8, next) catch return;
    defer gpa.free(own);
    openPath(own);
}

fn sync() void {
    eng.lock();
    defer eng.unlock();
    state = eng.state;
    frame_n = eng.frame;
    if (state == .ready and shown_id != eng.doc_id) {
        shown_id = eng.doc_id;
        clearDoc();
        sizes = gpa.dupe(docs.Size, eng.doc.sizes) catch &.{};
        slots = gpa.alloc(Slot, sizes.len) catch &.{};
        for (slots) |*s| s.* = .{};
        tops = gpa.alloc(f64, sizes.len + 1) catch &.{};
        measure();
        fresh = true;
    }
    for (eng.tiles.items) |t| {
        defer eng.gpa.free(t.px);
        if (t.doc != shown_id or t.want.page >= slots.len) continue;
        const tex = dvui.Texture.fromPixelsPMA(@ptrCast(t.px), @intCast(t.want.w), @intCast(t.want.h), .linear) catch continue;
        const slot = &slots[t.want.page];
        const place = if (t.want.base) &slot.base else &slot.detail;
        if (place.*) |old| old.tex.destroyLater();
        place.* = .{ .tex = tex, .want = t.want };
    }
    eng.tiles.clearRetainingCapacity();
    if (hits.items.len != eng.hits.items.len) {
        const now = if (hit_at) |i| (if (i < hits.items.len) hits.items[i] else null) else null;
        hits.clearRetainingCapacity();
        hits.appendSlice(gpa, eng.hits.items) catch {};
        if (now) |h| hit_at = for (hits.items, 0..) |x, i| {
            if (std.meta.eql(x, h)) break i;
        } else null;
        if (hit_at == null and hits.items.len > 0) jumpHit(firstHitFrom());
    }
    hits_done = eng.query == null or eng.query_page >= sizes.len;
}

fn measure() void {
    var y: f64 = 0;
    for (sizes, 0..) |s, i| {
        tops[i] = y;
        y += docs.turnSize(s, turn).h;
    }
    if (tops.len > 0) tops[sizes.len] = y;
}

fn gapPx() f64 {
    return if (is_pdf) 12 * unit else 0;
}

fn pageTop(i: usize) f64 {
    return tops[i] * k + @as(f64, @floatFromInt(i + 1)) * gapPx();
}

fn contentSize() docs.Size {
    if (sizes.len == 0 or tops.len == 0) return .{ .w = 1, .h = 1 };
    var w: f64 = 1;
    for (sizes) |s| w = @max(w, docs.turnSize(s, turn).w);
    return .{ .w = w * k + 2 * gapPx(), .h = tops[sizes.len] * k + @as(f64, @floatFromInt(sizes.len + 1)) * gapPx() };
}

fn pageRect(i: usize) struct { x: f64, y: f64, w: f64, h: f64 } {
    const s = docs.turnSize(sizes[i], turn);
    const all = contentSize();
    const w = s.w * k;
    const left = @max(all.w, area.w);
    return .{ .x = @round(area.x - ox + (left - w) / 2), .y = @round(area.y - oy + pageTop(i) + @max(0, (area.h - all.h) / 2)), .w = w, .h = s.h * k };
}

fn clampView() void {
    const all = contentSize();
    ox = std.math.clamp(ox, 0, @max(0, all.w - area.w));
    oy = std.math.clamp(oy, 0, @max(0, all.h - area.h));
}

fn pageAt(p: dvui.Point.Physical) usize {
    for (0..sizes.len) |i| {
        const r = pageRect(i);
        if (p.y < r.y + r.h + gapPx() / 2) return i;
    }
    return sizes.len -| 1;
}

fn currentPage() usize {
    if (sizes.len == 0) return 0;
    return pageAt(.{ .x = area.x + area.w / 2, .y = area.y + area.h * 0.3 });
}

fn spotAt(p: dvui.Point.Physical) Spot {
    const i = pageAt(p);
    const r = pageRect(i);
    const pt = docs.unturnPoint(.{ (p.x - r.x) / k, (p.y - r.y) / k }, sizes[i], turn);
    return .{ .page = @intCast(i), .x = std.math.clamp(pt[0], 0, sizes[i].w), .y = std.math.clamp(pt[1], 0, sizes[i].h) };
}

fn zoomTo(next: f64, at: dvui.Point.Physical) void {
    if (sizes.len == 0) return;
    const i = pageAt(at);
    const before = pageRect(i);
    const fx = (at.x - before.x) / before.w;
    const fy = (at.y - before.y) / before.h;
    k = std.math.clamp(next, 0.02 * unit, 32 * unit);
    const after = pageRect(i);
    ox += after.x + fx * after.w - at.x;
    oy += after.y + fy * after.h - at.y;
    clampView();
}

fn middle() dvui.Point.Physical {
    return .{ .x = area.x + area.w / 2, .y = area.y + area.h / 2 };
}

fn fitK() f64 {
    var w: f64 = 1;
    var h: f64 = 1;
    for (sizes) |s| {
        const t = docs.turnSize(s, turn);
        w = @max(w, t.w);
        h = @max(h, t.h);
    }
    const across = (area.w - 2 * gapPx()) / w;
    const down = (area.h - 2 * gapPx()) / h;
    const one = if (is_pdf) unit * 96.0 / 72.0 else 1;
    return switch (fit) {
        .page => if (is_pdf) @min(across, down) else @min(@min(across, down), one),
        .width => @min(across, one * 1.5),
        .free => k,
    };
}

fn onePercent() f64 {
    return if (is_pdf) unit * 96.0 / 72.0 else 1;
}

fn setFit(f: Fit) void {
    fit = f;
}

fn goPage(i: usize) void {
    if (sizes.len == 0) return;
    oy = pageTop(@min(i, sizes.len - 1)) - gapPx();
    clampView();
}

fn firstHitFrom() usize {
    const page = currentPage();
    for (hits.items, 0..) |h, i| if (h.page >= page) return i;
    return 0;
}

fn jumpHit(i: usize) void {
    if (i >= hits.items.len) return;
    hit_at = i;
    const h = hits.items[i];
    const r = docs.turnRect(h.rect, sizes[h.page], turn);
    const p = pageRect(h.page);
    const x = p.x + r.x * k;
    const y = p.y + r.y * k;
    if (y < area.y + 40 or y + r.h * k > area.y + area.h - 40) oy += y - area.y - area.h / 3;
    if (x < area.x or x + r.w * k > area.x + area.w) ox += x - area.x - area.w / 3;
    clampView();
}

fn nextHit(d: i32) void {
    const n: i64 = @intCast(hits.items.len);
    if (n == 0) return;
    const at: i64 = @intCast(hit_at orelse 0);
    jumpHit(@intCast(@mod(at + d, n)));
}

fn rotate() void {
    const page = currentPage();
    if (sizes.len == 0) return;
    turn +%= 1;
    measure();
    if (is_pdf) goPage(page);
    clampView();
}

fn toggleFull() void {
    full = !full;
    var n: c_int = 0;
    const list = sdl.SDL_GetWindows(&n) orelse return;
    defer sdl.SDL_free(@ptrCast(list));
    if (n > 0) _ = sdl.SDL_SetWindowFullscreen(list[0], full);
}

fn copy() void {
    if (!is_pdf) {
        folder.copyImage(dvui.io, path) catch return say("コピーできませんでした");
        return say("画像をコピーしました");
    }
    const a = sel_from orelse return;
    const b = sel_to orelse return;
    const doc = eng.tryDoc() orelse return;
    defer eng.doneDoc();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    const first, const last = ordered(a, b);
    for (first.page..last.page + 1) |p| {
        const from, const to = part(first, last, p);
        if (text.items.len > 0) text.append(gpa, '\n') catch return;
        doc.selection(gpa, @intCast(p), from, to, null, &text) catch return;
    }
    if (text.items.len == 0) return;
    dvui.clipboardTextSet(text.items);
    say("コピーしました");
}

fn ordered(a: Spot, b: Spot) [2]Spot {
    if (a.page != b.page) return if (a.page < b.page) .{ a, b } else .{ b, a };
    return .{ a, b };
}

fn part(first: Spot, last: Spot, p: usize) [2][2]f64 {
    return .{
        if (p == first.page) .{ first.x, first.y } else .{ 0, 0 },
        if (p == last.page) .{ last.x, last.y } else .{ sizes[p].w, sizes[p].h },
    };
}

fn updateSelection() void {
    if (!sel_dirty) return;
    const doc = eng.tryDoc() orelse return dvui.refresh(null, @src(), null);
    defer eng.doneDoc();
    sel_dirty = false;
    sel_rects.clearRetainingCapacity();
    const first, const last = ordered(sel_from orelse return, sel_to orelse return);
    if (first.page == last.page and first.x == last.x and first.y == last.y) return;
    var rects: std.ArrayList(docs.Rect) = .empty;
    defer rects.deinit(gpa);
    for (first.page..last.page + 1) |p| {
        rects.clearRetainingCapacity();
        const from, const to = part(first, last, p);
        doc.selection(gpa, @intCast(p), from, to, &rects, null) catch continue;
        for (rects.items) |r| sel_rects.append(gpa, .{ .page = @intCast(p), .rect = r }) catch return;
    }
}

fn frame() !dvui.App.Result {
    _ = tamamo_theme.follow();
    const closing = tamamo_theme.app.wantsClose();
    takeDrop();
    sync();
    var all = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .style = .window });
    defer all.deinit();
    if (!full) toolbar();
    if (searching and is_pdf) searchBar();
    {
        var box = dvui.box(@src(), .{}, .{ .expand = .both, .background = true, .style = .content });
        defer box.deinit();
        area = box.data().contentRectScale().r;
        unit = box.data().contentRectScale().s;
        switch (state) {
            .ready => {
                if (fresh) {
                    fresh = false;
                    k = fitK();
                    ox = 0;
                    oy = 0;
                }
                if (fit != .free) {
                    const next = fitK();
                    if (@abs(next - k) > 1e-6) zoomTo(next, middle());
                }
                mouse(box.data());
                clampView();
                updateSelection();
                draw(box.data());
            },
            .locked => askPassword(),
            else => dvui.labelNoFmt(@src(), switch (state) {
                .empty => "画像か PDF をここに落としてください",
                .loading => "",
                else => "開けませんでした",
            }, .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5 }),
        }
        if (engine.nowNs() < said_until) {
            var f = dvui.box(@src(), .{}, .{ .gravity_x = 0.5, .gravity_y = 0.95, .background = true, .style = .window, .border = .all(1), .corners = .all(tamamo_theme.current.radius.control), .padding = .{ .x = 12, .y = 6, .w = 12, .h = 6 } });
            defer f.deinit();
            dvui.labelNoFmt(@src(), said, .{}, .{ .padding = .{} });
            dvui.timer(f.data().id, 500_000);
        }
    }
    return if (closing) .close else keys();
}

fn icon(src: std.builtin.SourceLocation, name: []const u8, svg: []const u8) bool {
    return letGo(dvui.buttonIcon(src, name, svg, .{ .draw_focus = false }, .{}, .{ .gravity_y = 0.5, .min_size_content = .all(18), .padding = .all(tamamo_theme.current.space.part + 3), .margin = .{ .x = 2, .w = 2 }, .corners = .all(tamamo_theme.current.radius.part) }));
}

fn letGo(clicked: bool) bool {
    if (clicked) dvui.focusWidget(null, null, null);
    return clicked;
}

fn toolbar() void {
    const small = dvui.themeGet().font_body;
    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .all(tamamo_theme.current.space.part + 2) });
    defer bar.deinit();
    if (path.len == 0) return;
    if (!is_pdf) {
        if (icon(@src(), "前の画像", entypo.chevron_left)) step(-1);
        if (icon(@src(), "次の画像", entypo.chevron_right)) step(1);
    }
    if (icon(@src(), "回す", entypo.cw)) rotate();
    if (is_pdf and icon(@src(), "探す", entypo.magnifying_glass)) openSearch();
    if (icon(@src(), "小さく", entypo.minus)) {
        fit = .free;
        zoomTo(k / 1.25, middle());
    }
    var buf: [32]u8 = undefined;
    const percent = std.fmt.bufPrint(&buf, "{d:.0} %", .{k / onePercent() * 100}) catch "";
    if (letGo(dvui.button(@src(), percent, .{ .draw_focus = false }, .{ .gravity_y = 0.5, .min_size_content = .{ .w = 64 }, .font = small, .margin = .{ .x = 2, .w = 2 } }))) {
        fit = .free;
        zoomTo(onePercent(), middle());
    }
    if (icon(@src(), "大きく", entypo.plus)) {
        fit = .free;
        zoomTo(k * 1.25, middle());
    }
    if (is_pdf) {
        if (letGo(tamamo_theme.ui.choice(@src(), "幅に合わせる", fit == .width))) fit = .width;
        if (letGo(tamamo_theme.ui.choice(@src(), "1ページ", fit == .page))) fit = .page;
    } else if (letGo(tamamo_theme.ui.choice(@src(), "全体", fit == .page))) fit = .page;
    var where: [48]u8 = undefined;
    const text = if (!is_pdf and around.names.items.len == 0) "" else if (is_pdf)
        std.fmt.bufPrint(&where, "{d} / {d}", .{ if (sizes.len == 0) 0 else currentPage() + 1, sizes.len }) catch ""
    else
        std.fmt.bufPrint(&where, "{d} / {d}", .{ @min(around.placeOf(path) + 1, around.names.items.len), around.names.items.len }) catch "";
    dvui.labelNoFmt(@src(), text, .{ .align_x = 1 }, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .{ .w = 80 } });
    dvui.labelNoFmt(@src(), std.fs.path.basename(path), .{}, .{ .gravity_y = 0.5, .expand = .horizontal });
}

fn openSearch() void {
    searching = true;
    search_focus = true;
}

fn closeSearch() void {
    searching = false;
    search_buf = @splat(0);
    hits.clearRetainingCapacity();
    hit_at = null;
    eng.search("", 0);
}

fn searchBar() void {
    var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .x = 8, .y = 0, .w = 8, .h = 6 } });
    defer bar.deinit();
    if (icon(@src(), "閉じる", entypo.cross)) return closeSearch();
    var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = search_buf[0 .. search_buf.len - 1] }, .placeholder = "探す" }, .{ .gravity_y = 0.5, .min_size_content = .{ .w = 260, .h = dvui.themeGet().font_body.lineHeight() } });
    if (search_focus) {
        search_focus = false;
        dvui.focusWidget(te.data().id, null, null);
    }
    const changed = te.text_changed;
    const entered = te.enter_pressed;
    const text = te.getText();
    if (changed) {
        hits.clearRetainingCapacity();
        hit_at = null;
        eng.search(text, currentPage());
    } else if (entered) nextHit(if (sdl.SDL_GetModState() & sdl.SDL_KMOD_SHIFT != 0) -1 else 1);
    const empty = text.len == 0;
    te.deinit();
    if (icon(@src(), "前", entypo.chevron_up)) nextHit(-1);
    if (icon(@src(), "次", entypo.chevron_down)) nextHit(1);
    var buf: [48]u8 = undefined;
    const count = if (empty) "" else if (hits.items.len == 0) (if (hits_done) "見つかりません" else "探しています") else std.fmt.bufPrint(&buf, "{d} / {d}{s}", .{ (hit_at orelse 0) + 1, hits.items.len, if (hits_done) "" else "+" }) catch "";
    dvui.labelNoFmt(@src(), count, .{}, .{ .gravity_y = 0.5 });
}

fn askPassword() void {
    var box = dvui.box(@src(), .{}, .{ .gravity_x = 0.5, .gravity_y = 0.4 });
    defer box.deinit();
    dvui.labelNoFmt(@src(), if (tried_password) "パスワードが違います" else "パスワードがかかっています", .{}, .{});
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    defer row.deinit();
    var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = password_buf[0 .. password_buf.len - 1] }, .password_char = "•" }, .{ .min_size_content = .{ .w = 240, .h = dvui.themeGet().font_body.lineHeight() }, .gravity_y = 0.5 });
    if (dvui.firstFrame(te.data().id)) dvui.focusWidget(te.data().id, null, null);
    const typed = te.getText().len;
    var go = te.enter_pressed;
    te.deinit();
    if (dvui.button(@src(), "開く", .{}, .{ .style = .highlight, .gravity_y = 0.5 })) go = true;
    if (!go or typed == 0) return;
    eng.open(path, password_buf[0..typed], true) catch {};
    std.crypto.secureZero(u8, &password_buf);
    tried_password = true;
}

fn mouse(wd: *dvui.WidgetData) void {
    for (dvui.events()) |*e| {
        if (!dvui.eventMatchSimple(e, wd) or e.evt != .mouse) continue;
        const m = e.evt.mouse;
        switch (m.action) {
            .press => {
                if (m.button != .left and m.button != .middle) continue;
                e.handle(@src(), wd);
                dvui.focusWidget(null, null, e.num);
                dvui.captureMouse(wd, e.num);
                if (is_pdf and m.button == .left) {
                    sel_from = spotAt(m.p);
                    sel_to = sel_from;
                    sel_dirty = true;
                } else pan = m.p;
            },
            .motion => {
                if (!dvui.captured(wd.id)) continue;
                e.handle(@src(), wd);
                if (pan) |from| {
                    ox -= m.p.x - from.x;
                    oy -= m.p.y - from.y;
                    pan = m.p;
                } else if (sel_from != null) {
                    if (m.p.y < area.y) oy -= 12 * unit else if (m.p.y > area.y + area.h) oy += 12 * unit;
                    sel_to = spotAt(m.p);
                    sel_dirty = true;
                }
                clampView();
                dvui.refresh(null, @src(), wd.id);
            },
            .release => {
                if (!dvui.captured(wd.id)) continue;
                e.handle(@src(), wd);
                dvui.captureMouse(null, e.num);
                pan = null;
            },
            .wheel_y => |dy| {
                e.handle(@src(), wd);
                if (m.mod.control() or !is_pdf) {
                    fit = .free;
                    zoomTo(k * std.math.pow(f64, 1.0015, dy), m.p);
                } else if (m.mod.shift()) {
                    ox -= dy * unit;
                } else oy -= dy * unit;
                clampView();
                dvui.refresh(null, @src(), wd.id);
            },
            .wheel_x => |dx| {
                e.handle(@src(), wd);
                ox -= dx * unit;
                clampView();
                dvui.refresh(null, @src(), wd.id);
            },
            .position => if (is_pdf and sizes.len > 0) dvui.cursorSet(.ibeam),
            else => {},
        }
    }
}

fn draw(wd: *dvui.WidgetData) void {
    if (sizes.len == 0) return;
    const old = dvui.clip(area);
    defer dvui.clipSet(old);
    var wants: std.ArrayList(docs.Want) = .empty;
    const arena = dvui.currentWindow().arena();
    var first: usize = sizes.len;
    var last: usize = 0;
    for (0..sizes.len) |i| {
        const r = pageRect(i);
        if (r.y > area.y + area.h) break;
        if (r.y + r.h < area.y) continue;
        first = @min(first, i);
        last = i;
        drawPage(i, &wants, arena);
    }
    for (0..2) |n| {
        const i = if (n == 0) last + 1 else first -| 1;
        if (i < sizes.len) wantBase(i, &wants, arena);
    }
    for (slots, 0..) |*s, i| {
        if (i + 3 < first or i > last + 3) s.drop() else if ((i < first or i > last) and s.detail != null) {
            s.detail.?.tex.destroyLater();
            s.detail = null;
        }
    }
    eng.ask(wants.items);
    scrollMark(wd);
}

fn wantBase(i: usize, wants: *std.ArrayList(docs.Want), arena: std.mem.Allocator) void {
    const s = docs.turnSize(sizes[i], turn);
    const limit = 1200 / @max(s.w, s.h);
    const bk = if (is_pdf) limit else @min(1, limit);
    const w: docs.Want = .{ .page = @intCast(i), .k = bk, .x = 0, .y = 0, .w = whole(s.w * bk), .h = whole(s.h * bk), .base = true, .turn = turn, .frame = frame_n };
    if (slots[i].base) |h| if (std.meta.eql(h.want, w)) return;
    wants.append(arena, w) catch {};
}

fn whole(v: f64) i32 {
    return @intFromFloat(@max(1, @ceil(v - 0.001)));
}

fn detailCovers(slot: *const Slot, x: f64, y: f64, w: f64, h: f64) bool {
    const d = (slot.detail orelse return false).want;
    if (d.turn != turn) return false;
    const z = k / d.k;
    const left = @as(f64, @floatFromInt(d.x)) * z;
    const top = @as(f64, @floatFromInt(d.y)) * z;
    return left <= std.math.clamp(area.x - x, 0, w) and top <= std.math.clamp(area.y - y, 0, h) and
        left + @as(f64, @floatFromInt(d.w)) * z + 1 >= std.math.clamp(area.x + area.w - x, 0, w) and
        top + @as(f64, @floatFromInt(d.h)) * z + 1 >= std.math.clamp(area.y + area.h - y, 0, h);
}

fn drawPage(i: usize, wants: *std.ArrayList(docs.Want), arena: std.mem.Allocator) void {
    const r = pageRect(i);
    const slot = &slots[i];
    const rect: Physical = .{ .x = @floatCast(r.x), .y = @floatCast(r.y), .w = @floatCast(r.w), .h = @floatCast(r.h) };
    if (is_pdf) rect.fill(.{}, .{ .color = .{ .color = .white } });
    if (slot.base) |h| if (h.want.turn == turn and !detailCovers(slot, r.x, r.y, r.w, r.h)) dvui.renderTexture(h.tex, .{ .r = rect, .s = 1 }, .{}) catch {};
    wantBase(i, wants, arena);

    const x0 = std.math.clamp(area.x - r.x, 0, r.w);
    const y0 = std.math.clamp(area.y - r.y, 0, r.h);
    const x1 = std.math.clamp(area.x + area.w - r.x, 0, r.w);
    const y1 = std.math.clamp(area.y + area.h - r.y, 0, r.h);
    if (x1 > x0 and y1 > y0) {
        var good = false;
        if (slot.detail) |h| {
            const w = h.want;
            if (w.turn == turn) {
                const z = k / w.k;
                const at: Physical = .{
                    .x = @floatCast(r.x + @as(f64, @floatFromInt(w.x)) * z),
                    .y = @floatCast(r.y + @as(f64, @floatFromInt(w.y)) * z),
                    .w = @floatCast(@as(f64, @floatFromInt(w.w)) * z),
                    .h = @floatCast(@as(f64, @floatFromInt(w.h)) * z),
                };
                dvui.renderTexture(h.tex, .{ .r = at, .s = 1 }, .{}) catch {};
                good = w.k == k and w.frame == frame_n and @as(f64, @floatFromInt(w.x)) <= x0 and @as(f64, @floatFromInt(w.y)) <= y0 and
                    @as(f64, @floatFromInt(w.x + w.w)) >= @floor(x1) and @as(f64, @floatFromInt(w.y + w.h)) >= @floor(y1);
            }
        }
        const base_enough = !is_pdf and k <= 1200 / @max(sizes[i].w, sizes[i].h) and k == 1;
        if (!good and !base_enough) {
            const mx = area.w * 0.4;
            const my = area.h * 0.4;
            const wx = @floor(@max(0, x0 - mx));
            const wy = @floor(@max(0, y0 - my));
            wants.insert(arena, @min(wants.items.len, 2), .{
                .page = @intCast(i),
                .k = k,
                .x = @intFromFloat(wx),
                .y = @intFromFloat(wy),
                .w = whole(@min(r.w, x1 + mx) - wx),
                .h = whole(@min(r.h, y1 + my) - wy),
                .base = false,
                .turn = turn,
                .frame = frame_n,
            }) catch {};
        }
    }
    const accent = dvui.themeGet().focus;
    for (sel_rects.items) |h| if (h.page == i) mark(h.rect, i, rect, accent.opacity(0.35));
    for (hits.items, 0..) |h, n| if (h.page == i) mark(h.rect, i, rect, if (n == hit_at) tamamo_theme.current.hit_now.opacity(0.55) else tamamo_theme.current.hit.opacity(0.4));
}

fn mark(r0: docs.Rect, i: usize, at: Physical, col: dvui.Color) void {
    const r = docs.turnRect(r0, sizes[i], turn);
    const q: Physical = .{ .x = at.x + @as(f32, @floatCast(r.x * k)), .y = at.y + @as(f32, @floatCast(r.y * k)), .w = @floatCast(r.w * k), .h = @floatCast(r.h * k) };
    q.fill(.{}, .{ .color = .{ .color = col } });
}

fn scrollMark(_: *dvui.WidgetData) void {
    const all = contentSize();
    if (!is_pdf or all.h <= area.h) return;
    const h: f32 = @floatCast(@max(24 * unit, area.h * area.h / all.h));
    const y: f32 = @floatCast(oy / (all.h - area.h) * (area.h - h));
    const w: f32 = @floatCast(5 * unit);
    (Physical{ .x = area.x + area.w - w - 2, .y = area.y + y, .w = w, .h = h }).fill(.all(w / 2), .{ .color = .{ .color = tamamo_theme.current.text_disabled } });
}

fn keys() dvui.App.Result {
    for (dvui.events()) |*e| {
        if (e.handled) continue;
        if (e.evt != .key) continue;
        const ke = e.evt.key;
        if (ke.action == .up) continue;
        const ctrl = ke.mod.control();
        e.handled = true;
        switch (ke.code) {
            .f => if (ctrl and is_pdf) openSearch(),
            .c => if (ctrl) copy(),
            .f11 => toggleFull(),
            .escape => if (searching) closeSearch() else if (full) toggleFull(),
            .left => if (is_pdf) {
                ox -= 60 * unit;
            } else step(-1),
            .right => if (is_pdf) {
                ox += 60 * unit;
            } else step(1),
            .up => oy -= 60 * unit,
            .down => oy += 60 * unit,
            .page_up => if (is_pdf) {
                oy -= area.h * 0.9;
            } else step(-1),
            .page_down, .space => if (is_pdf) {
                oy += area.h * 0.9;
            } else step(1),
            .home => if (is_pdf) goPage(0) else step(-1_000_000),
            .end => if (is_pdf) goPage(sizes.len -| 1) else step(1_000_000),
            .r => if (!ctrl) rotate(),
            .zero, .kp_0 => fit = if (is_pdf) .width else .page,
            .one, .kp_1 => {
                fit = .free;
                zoomTo(onePercent(), middle());
            },
            .minus, .kp_subtract => {
                fit = .free;
                zoomTo(k / 1.25, middle());
            },
            .equal, .kp_add, .semicolon => {
                fit = .free;
                zoomTo(k * 1.25, middle());
            },
            else => e.handled = false,
        }
        if (sizes.len > 0) clampView();
        dvui.refresh(null, @src(), null);
    }
    return .ok;
}

test {
    _ = docs;
    _ = folder;
}
