const std = @import("std");
const dvui = @import("dvui");
const vt = @import("ghostty-vt");
const tamamo_theme = @import("tamamo_theme");
const desktop = @import("tamamo_desktop");
const config = @import("tamamo_config");
const keys = @import("keys.zig");
const Line = @import("pty.zig").Line;
const url = @import("url.zig");
const prefs = @import("prefs.zig");
const settings = @import("settings.zig");
const shell = @import("shell.zig");
const hud = @import("tamamo_look");
const kit = hud.kit;
const shade: dvui.Color = .{ .r = 0, .g = 4, .b = 8, .a = 190 };
var glass: dvui.Color = .{ .r = 4, .g = 14, .b = 20 };
var watcher: ?*config.Watcher = null;
const sdl = dvui.backend.c;

pub const dvui_app: dvui.App = .{
    .config = .{ .options = .{
        .size = .{ .w = 860, .h = 540 },
        .transparent = true,
        .hidden = true,
        .title = "Tamamo Term",
        .org = "shiro-ka",
        .app = "tamamo-term",
        .window_init_options = .{ .keybinds_zoom = false },
    } },
    .initFn = init,
    .frameFn = frame,
    .deinitFn = deinit,
};

pub fn main(main_init: std.process.Init) !u8 {
    const args = try main_init.minimal.args.toSlice(main_init.arena.allocator());
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "-e") or std.mem.eql(u8, args[i], "--")) {
            command = args[i + 1 ..];
            break;
        } else if (std.mem.eql(u8, args[i], "--workdir") and i + 1 < args.len) {
            i += 1;
            workdir = args[i];
        } else if (std.mem.eql(u8, args[i], "--settings")) {
            settings.takeOver();
            only_settings = true;
        }
    }
    return tamamo_theme.app.main(main_init, "tamamo-term");
}
pub const panic = dvui.App.panic;
pub const std_options: std.Options = .{ .logFn = dvui.App.logFn };

const Stream = vt.TerminalStream;

const mono_family = "Tamamo Mono";
const bold_family = "Tamamo Mono Bold";
const symbol_family = "Tamamo Symbols";
const font_dir = "/usr/share/fonts/";
const mono_path = font_dir ++ "google-noto/NotoSansMono-Regular.ttf";
const bold_path = font_dir ++ "google-noto/NotoSansMono-Bold.ttf";
const symbol_path = font_dir ++ "google-noto/NotoSansSymbols2-Regular.ttf";

const hold_limit_ns = 1 * std.time.ns_per_s;
const click_ms = 400;
const default_font: f32 = @floatFromInt((desktop.Term{}).font_size);

var command: []const [:0]const u8 = &.{};
var workdir: ?[:0]const u8 = null;
var only_settings = false;

var app_win: *dvui.Window = undefined;
const theme = &tamamo_theme.current;
var has_symbols = false;
var font_size: f32 = default_font;

const Tab = struct {
    lock: std.Io.Mutex = .init,
    term: vt.Terminal,
    stream: Stream,
    line: Line,
    view: vt.RenderState = .empty,
    cell_px: [2]u32 = .{ 8, 16 },
    of_shell: bool = true,
    exited: std.atomic.Value(bool) = .init(false),
    title_dirty: std.atomic.Value(bool) = .init(false),
    title: std.ArrayList(u8) = .empty,
    hold_since: ?i128 = null,
    anchor: ?struct { pin: *vt.Pin, on: On } = null,

    const On = struct { screen: *vt.Screen, key: vt.ScreenSet.Key, generation: usize };

    fn on(self: *const Tab) On {
        const set = &self.term.screens;
        return .{ .screen = set.active, .key = set.active_key, .generation = set.generation(set.active_key) };
    }

    fn has(self: *const Tab, o: On) bool {
        return self.term.screens.generation(o.key) == o.generation;
    }

    fn create(gpa: std.mem.Allocator, argv: ?[]const [:0]const u8, cwd: ?[:0]const u8) !*Tab {
        const self = try gpa.create(Tab);
        errdefer gpa.destroy(self);
        self.* = .{ .term = undefined, .stream = undefined, .line = undefined };
        self.term = try .init(dvui.io, gpa, .{
            .cols = 80,
            .rows = 24,
            .max_scrollback_bytes = 10_000_000,
            .default_cursor_style = cursorOf(like),
            .colors = .{
                .background = .init(rgb(theme.bg)),
                .foreground = .init(rgb(theme.text)),
                .cursor = .init(rgb(theme.accent)),
                .palette = .default,
            },
        });
        errdefer self.term.deinit(gpa);
        self.term.setKittyGraphicsSizeLimit(gpa, 0);
        self.stream = self.term.vtStream();
        const fx = &self.stream.handler.effects;
        fx.* = .readonly;
        fx.write_pty = onWrite;
        fx.size = onSize;
        fx.title_changed = onTitle;
        fx.reset = onTitle;
        fx.color_scheme = onScheme;
        fx.device_attributes = onAttributes;
        fx.xtversion = onVersion;

        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        self.of_shell = argv == null;
        const login: [:0]const u8 = if (std.c.getenv("SHELL")) |x| std.mem.span(x) else "/bin/bash";
        self.line = .init(std.heap.c_allocator, try .spawn(arena_state.allocator(), argv orelse &.{login}, cwd, &.{
            "TERM=xterm-256color",
            "COLORTERM=truecolor",
            "TERM_PROGRAM=tamamo-term",
        }, .{ .cols = 80, .rows = 24 }));
        errdefer self.line.pty.hangup();
        (try std.Thread.spawn(.{}, readLoop, .{self})).detach();
        return self;
    }

    fn destroy(self: *Tab, gpa: std.mem.Allocator) void {
        self.line.deinit();
        self.view.deinit(gpa);
        self.stream.deinit();
        self.term.deinit(gpa);
        self.title.deinit(gpa);
        gpa.destroy(self);
    }

    fn of(h: *Stream.Handler) *Tab {
        const st: *Stream = @alignCast(@fieldParentPtr("handler", h));
        return @alignCast(@fieldParentPtr("stream", st));
    }

    fn name(self: *const Tab) []const u8 {
        return if (self.title.items.len > 0) self.title.items else "Tamamo Term";
    }
};

var tabs: std.ArrayList(*Tab) = .empty;
const Name = @import("pty.zig").Name;
const Closing = union(enum) { window, tab: *Tab };
const tell_ms = 10 * std.time.ms_per_s;
var like: desktop.Term = .{};
var asking: ?Closing = null;
var leaving = false;
var landed: std.Io.Writer.Allocating = .init(std.heap.c_allocator);
var dying: std.ArrayList(*Tab) = .empty;
var cur: *Tab = undefined;
var shown_title: ?*const Tab = null;
var woken: std.atomic.Value(bool) = .init(false);

var finding = false;
var find_focus = false;
var find_buf: [128]u8 = @splat(0);
var search: ?vt.search.Screen = null;
var search_tab: *Tab = undefined;
var search_on: Tab.On = undefined;
var find_now: [2]usize = .{ 0, 0 };

var preedit: std.ArrayList(u8) = .empty;
var super_held = false;
var drop_text = false;
var wheel_rest: f32 = 0;
var last_mouse_cell: ?vt.Coordinate = null;
var held_button: ?vt.input.MouseButton = null;
var held_sent = false;
var clicks: u8 = 0;
var last_click_ms: u64 = 0;
var last_click_cell: vt.Coordinate = .{ .x = 0, .y = 0 };

const word_ends = [_]u21{ 0, ' ', '\t', '\'', '"', '│', '`', '|', ':', ';', ',', '(', ')', '[', ']', '{', '}', '<', '>', '$', '「', '」', '、', '。', '　' };

fn rgb(c: dvui.Color) vt.color.RGB {
    return .{ .r = c.r, .g = c.g, .b = c.b };
}

fn init(win: *dvui.Window) !void {
    if (only_settings) return settings.init(win);
    const gpa = win.gpa;
    app_win = win;
    try tamamo_theme.open(win);
    tamamo_theme.app.start(dvui.io);
    try dvui.addFont(mono_family, try readFont(gpa, mono_path), gpa);
    try dvui.addFont(bold_family, try readFont(gpa, bold_path), gpa);
    if (readFont(gpa, symbol_path)) |bytes| {
        try dvui.addFont(symbol_family, bytes, gpa);
        has_symbols = true;
    } else |_| {}

    cur = try .create(gpa, if (command.len > 0) command else null, workdir);
    try tabs.append(gpa, cur);
    watcher = config.Watcher.start(std.heap.c_allocator, dvui.io, &.{"desktop.zon"}, &wake);
    tint(gpa);
    _ = sdl.SDL_AddEventWatch(onSdl, null);
    kit.dress(win);
}

fn cursorOf(t: desktop.Term) vt.CursorStyle {
    return switch (t.cursor) {
        .line => .bar,
        .block => .block,
        .underline => .underline,
    };
}

fn wear(t: desktop.Term) void {
    if (t.cursor != like.cursor) for (tabs.items) |x| {
        x.lock.lockUncancelable(dvui.io);
        defer x.lock.unlock(dvui.io);
        x.term.setDefaultCursorStyle(cursorOf(t));
    };
    like = t;
    glass.a = @intCast((100 - @as(u32, @min(100, t.see_through))) * 255 / 100);
    font_size = std.math.clamp(@as(f32, @floatFromInt(t.font_size)), prefs.min_font, prefs.max_font);
}

fn tint(gpa: std.mem.Allocator) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    wear(desktop.load(arena.allocator(), dvui.io).term);
}

fn readFont(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(dvui.io, path, gpa, .limited(16 << 20));
}

fn deinit(win: *dvui.Window) void {
    if (only_settings) return settings.deinit(win);
    prefs.keep(win.gpa, null);
    hangupAll();
}

fn hangupAll() void {
    for (tabs.items) |t| if (!t.exited.load(.acquire)) t.line.pty.hangup();
    for (dying.items) |t| if (!t.exited.load(.acquire)) t.line.pty.hangup();
}

fn whole(text: []const u8) []const u8 {
    var n = text.len;
    while (n > 0 and text.len - n < 4 and !std.unicode.utf8ValidateSlice(text[0..n])) n -= 1;
    return if (std.unicode.utf8ValidateSlice(text[0..n])) text[0..n] else "";
}

fn readLoop(tab: *Tab) void {
    var buf: [32768]u8 = undefined;
    tab.line.run(&buf, tab, struct {
        fn take(t: *Tab, bytes: []const u8) void {
            t.lock.lockUncancelable(dvui.io);
            t.stream.nextSlice(bytes);
            t.lock.unlock(dvui.io);
            wake();
        }
    }.take);
    tab.exited.store(true, .release);
    dvui.refresh(app_win, @src(), null);
}

fn newTab(gpa: std.mem.Allocator) void {
    const cwd = currentDir(gpa);
    defer if (cwd) |d| gpa.free(d);
    const t = Tab.create(gpa, null, cwd) catch |err| {
        std.log.err("tab: {}", .{err});
        return;
    };
    const at = std.mem.findScalar(*Tab, tabs.items, cur) orelse tabs.items.len - 1;
    tabs.insert(gpa, at + 1, t) catch {
        t.line.pty.terminate();
        return;
    };
    select(t);
}

fn select(t: *Tab) void {
    if (finding) closeFind();
    cur = t;
    preedit.clearRetainingCapacity();
    held_button = null;
    last_mouse_cell = null;
    clicks = 0;
    dvui.refresh(null, @src(), null);
}

fn stepTab(d: isize) void {
    const n: isize = @intCast(tabs.items.len);
    const at: isize = @intCast(std.mem.findScalar(*Tab, tabs.items, cur) orelse return);
    select(tabs.items[@intCast(@mod(at + d, n))]);
}

fn busy(t: *const Tab, buf: *Name) ?[]const u8 {
    return if (t.exited.load(.acquire)) null else t.line.pty.running(buf, t.of_shell);
}

fn busyIn(what: Closing, buf: *Name) struct { usize, []const u8 } {
    var n: usize = 0;
    var first: []const u8 = "";
    var other: Name = undefined;
    for (tabs.items) |t| {
        if (what == .tab and what.tab != t) continue;
        const text = busy(t, if (n == 0) buf else &other) orelse continue;
        if (n == 0) first = text;
        n += 1;
    }
    return .{ n, first };
}

fn askClose(gpa: std.mem.Allocator, what: Closing) void {
    var buf: Name = undefined;
    if (!like.ask_close or busyIn(what, &buf)[0] == 0) return shut(gpa, what);
    asking = what;
    dvui.refresh(null, @src(), null);
}

fn shut(gpa: std.mem.Allocator, what: Closing) void {
    asking = null;
    switch (what) {
        .tab => |t| closeTab(gpa, t),
        .window => leaving = true,
    }
}

fn askBar(gpa: std.mem.Allocator) void {
    const what = asking orelse return;
    var buf: Name = undefined;
    const n, const first = busyIn(what, &buf);
    if (n == 0) {
        asking = null;
        return;
    }
    var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .padding = .{ .x = 14, .y = 2, .w = 14, .h = 8 } });
    defer row.deinit();
    const arena = dvui.currentWindow().arena();
    const text = if (n == 1) arena.print("{s} が動いています。閉じると途中で止まります", .{first}) else arena.print("{s} など{d}個の処理が動いています。閉じると途中で止まります", .{ first, n });
    dvui.labelNoFmt(@src(), text catch "", .{}, .{ .margin = .all(4), .font = hud.font(14) });
    var group = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    defer group.deinit();
    if (kit.button(@src(), "閉じる", false, .{})) return shut(gpa, what);
    var stay = kit.button(@src(), "続ける", true, .{});
    for (dvui.events()) |*e| if (e.evt == .key and !e.handled and e.evt.key.action != .up) switch (e.evt.key.code) {
        .escape, .enter, .kp_enter => {
            e.handle(@src(), row.data());
            stay = true;
        },
        else => {},
    };
    if (!stay) return;
    asking = null;
    dvui.refresh(null, @src(), null);
}

fn failBar() void {
    if (!prefs.unsaved) return;
    var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .padding = .{ .x = 14, .y = 2, .w = 14, .h = 8 } });
    defer row.deinit();
    dvui.labelNoFmt(@src(), "設定を保存できませんでした", .{}, .{ .margin = .all(4), .font = hud.font(14) });
    if (!kit.act(@src(), .cross, "閉じる")) return;
    prefs.unsaved = false;
    dvui.refresh(null, @src(), null);
}

fn tellDone(gpa: std.mem.Allocator) void {
    const here = tamamo_theme.app.focused();
    for (tabs.items) |t| {
        const work = t.line.takeDone() orelse continue;
        if (!like.tell_done or work.took < tell_ms or (here and t == cur)) continue;
        const title = std.fmt.allocPrint(gpa, "{s} が終わりました", .{work.text()}) catch continue;
        defer gpa.free(title);
        var buf: [48]u8 = undefined;
        const s: u64 = @intCast(@divTrunc(work.took, 1000));
        const time = (if (s < 60) std.fmt.bufPrint(&buf, "{d}秒", .{s}) else if (s < 3600) std.fmt.bufPrint(&buf, "{d}分{d}秒", .{ s / 60, s % 60 }) else std.fmt.bufPrint(&buf, "{d}時間{d}分", .{ s / 3600, s / 60 % 60 })) catch "";
        tamamo_theme.app.launch(&.{ "notify-send", "-a", "Tamamo Term", "-i", "utilities-terminal", "--", title, time }) catch {};
    }
}

fn closeTab(gpa: std.mem.Allocator, t: *Tab) void {
    if (finding and t == cur) closeFind();
    const at = std.mem.findScalar(*Tab, tabs.items, t) orelse return;
    if (asking) |a| if (a == .tab and a.tab == t) {
        asking = null;
    };
    dying.append(gpa, t) catch return;
    _ = tabs.orderedRemove(at);
    if (!t.exited.load(.acquire)) t.line.pty.terminate();
    if (t == cur and tabs.items.len > 0) select(tabs.items[@min(at, tabs.items.len - 1)]);
}

fn openFind() void {
    finding = true;
    find_focus = true;
    dvui.refresh(null, @src(), null);
}

fn closeFind() void {
    finding = false;
    dropSearch();
    find_buf[0] = 0;
    dvui.refresh(null, @src(), null);
}

fn dropSearch() void {
    if (search) |*x| {
        search_tab.lock.lockUncancelable(dvui.io);
        defer search_tab.lock.unlock(dvui.io);
        if (search_tab.has(search_on)) x.deinit() else x.deinitScreenInvalid();
    }
    search = null;
    find_now = .{ 0, 0 };
}

fn startSearch(gpa: std.mem.Allocator) void {
    dropSearch();
    const needle = std.mem.sliceTo(&find_buf, 0);
    cur.lock.lockUncancelable(dvui.io);
    if (needle.len > 0) {
        search = vt.search.Screen.init(gpa, cur.term.screens.active, needle) catch null;
        search_tab = cur;
        search_on = cur.on();
        if (search) |*x| x.searchAll() catch {};
    } else cur.term.screens.active.clearSelection();
    cur.lock.unlock(dvui.io);
    stepFind(.next);
}

fn stepFind(to: vt.search.Screen.Select) void {
    const x = &(search orelse return);
    cur.lock.lockUncancelable(dvui.io);
    defer cur.lock.unlock(dvui.io);
    const screen = cur.term.screens.active;
    if (search_on.screen != screen or !search_tab.has(search_on)) return;
    x.searchAll() catch return;
    if (!(x.select(to) catch false)) {
        find_now = .{ 0, 0 };
        screen.clearSelection();
        return;
    }
    const hit = x.selected orelse return;
    find_now = .{ hit.idx + 1, x.matchesLen() };
    screen.select(.init(hit.highlight.start.*, hit.highlight.end.*, false)) catch {};
    screen.pages.scroll(.{ .pin = hit.highlight.start.* });
    if (screen.pages.viewport != .active) screen.pages.scroll(.{ .delta_row = -@as(isize, @intCast(cur.term.rows / 2)) });
    dvui.refresh(null, @src(), null);
}

fn findBar(gpa: std.mem.Allocator) void {
    var bar = kit.tools(@src());
    defer bar.deinit();
    const font = hud.font(14);
    var close = false;
    var step: ?vt.search.Screen.Select = null;
    for (dvui.events()) |*e| if (e.evt == .key and !e.handled and e.evt.key.action != .up) switch (e.evt.key.code) {
        .escape => {
            e.handle(@src(), bar.data());
            close = true;
        },
        .enter, .kp_enter => if (dvui.focusedWidgetId() != term_id) {
            e.handle(@src(), bar.data());
            step = if (e.evt.key.mod.shift()) .prev else .next;
        },
        else => {},
    };
    const f = kit.field(@src(), .search, &find_buf, "探す", std.math.clamp(bar.data().contentRect().w - 260, 140, 420), if (find_focus) .{ 0, find_buf.len } else null, .{});
    find_focus = false;
    const changed = f.changed;
    if (kit.act(@src(), .up, "上へ")) step = .next;
    if (kit.act(@src(), .below, "下へ")) step = .prev;
    if (kit.act(@src(), .cross, "閉じる")) close = true;
    if (find_buf[0] != 0) dvui.label(@src(), "{d} / {d}", .{ find_now[0], find_now[1] }, .{ .font = font, .gravity_y = 0.5 });
    if (close) return closeFind();
    if (changed) startSearch(gpa) else if (step) |d| stepFind(d);
}

var term_id: ?dvui.Id = null;

fn sweepTabs(gpa: std.mem.Allocator) void {
    var i: usize = tabs.items.len;
    while (i > 0) {
        i -= 1;
        if (tabs.items[i].exited.load(.acquire)) closeTab(gpa, tabs.items[i]);
    }
    i = dying.items.len;
    while (i > 0) {
        i -= 1;
        const t = dying.items[i];
        if (!t.exited.load(.acquire)) continue;
        _ = dying.swapRemove(i);
        if (shown_title == t) shown_title = null;
        if (tabs.items.len > 0) t.destroy(gpa);
    }
}

fn change(gpa: std.mem.Allocator, to: desktop.Term) void {
    if (prefs.change(gpa, to, .afresh)) wear(to);
}

fn tabBar(gpa: std.mem.Allocator) void {
    var strip: kit.Strip = .begin(@src(), tabs.items.len);
    strip.room -= 40;
    var closing: ?*Tab = null;
    var picked: ?*Tab = null;
    for (tabs.items) |t| switch (strip.item(@intFromPtr(t), t.name(), .term, t == cur)) {
        .none => {},
        .pick => picked = t,
        .close => closing = t,
    };
    if (strip.gear()) settings.open();
    const more = strip.end("新しいタブ");
    if (closing) |t| return askClose(gpa, .{ .tab = t });
    if (picked) |t| if (t != cur) select(t);
    if (more) newTab(gpa);
}

fn wake() void {
    if (!woken.swap(true, .acq_rel)) dvui.refresh(app_win, @src(), null);
}

fn onWrite(h: *Stream.Handler, bytes: []const u8) void {
    Tab.of(h).line.write(bytes);
}

fn onSize(h: *Stream.Handler) ?vt.size_report.Size {
    const t = Tab.of(h);
    return .{ .rows = t.term.rows, .columns = t.term.cols, .cell_width = t.cell_px[0], .cell_height = t.cell_px[1] };
}

fn onTitle(h: *Stream.Handler) void {
    Tab.of(h).title_dirty.store(true, .release);
}

fn onScheme(_: *Stream.Handler) ?vt.device_status.ColorScheme {
    return .dark;
}

fn onAttributes(_: *Stream.Handler) vt.device_attributes.Attributes {
    return .{};
}

fn onVersion(_: *Stream.Handler) []const u8 {
    return "tamamo-term";
}

fn toBottom() void {
    cur.lock.lockUncancelable(dvui.io);
    defer cur.lock.unlock(dvui.io);
    cur.term.screens.active.clearSelection();
    cur.term.scrollViewport(.bottom);
}

fn sendText(text: []const u8) void {
    if (text.len == 0) return;
    toBottom();
    cur.line.write(text);
}

fn pasteText(gpa: std.mem.Allocator, raw: [*c]u8) void {
    if (raw == null) return;
    defer sdl.SDL_free(raw);
    const text = std.mem.replaceOwned(u8, gpa, std.mem.span(@as([*:0]u8, @ptrCast(raw))), "\r\n", "\n") catch return;
    defer gpa.free(text);
    paste(text);
}

fn onSdl(_: ?*anyopaque, e: [*c]sdl.SDL_Event) callconv(.c) bool {
    if (e.*.type != sdl.SDL_EVENT_DROP_FILE or e.*.drop.data == null) return true;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    shell.quote(&landed.writer, tamamo_theme.app.landed(&buf, std.mem.span(e.*.drop.data))) catch return true;
    landed.writer.writeByte(' ') catch {};
    dvui.refresh(app_win, @src(), null);
    return true;
}

fn takeLanded() void {
    if (landed.written().len == 0) return;
    paste(landed.written());
    landed.clearRetainingCapacity();
}

fn paste(text: []u8) void {
    if (text.len == 0) return;
    cur.lock.lockUncancelable(dvui.io);
    const opts: vt.input.PasteOptions = .fromTerminal(&cur.term);
    cur.lock.unlock(dvui.io);
    toBottom();
    for (vt.input.encodePaste(text, opts)) |part| cur.line.write(part);
}

fn copySelection(gpa: std.mem.Allocator, primary: bool) void {
    cur.lock.lockUncancelable(dvui.io);
    const screen = cur.term.screens.active;
    const text: ?[:0]const u8 = if (screen.selection) |sel| screen.selectionString(gpa, .{ .sel = sel }) catch null else null;
    cur.lock.unlock(dvui.io);
    const t = text orelse return;
    defer gpa.free(t);
    if (t.len == 0) return;
    if (primary) _ = sdl.SDL_SetPrimarySelectionText(t.ptr) else _ = sdl.SDL_SetClipboardText(t.ptr);
}

fn zoom(gpa: std.mem.Allocator, size: f32) void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var now = prefs.wanted(arena.allocator());
    now.font_size = @round(std.math.clamp(size, prefs.min_font, prefs.max_font));
    change(gpa, now);
    dvui.refresh(null, @src(), null);
}

fn scrollBy(rows: isize) void {
    cur.lock.lockUncancelable(dvui.io);
    cur.term.scrollViewport(.{ .delta = rows });
    cur.lock.unlock(dvui.io);
    dvui.refresh(null, @src(), null);
}

fn shortcut(gpa: std.mem.Allocator, ke: dvui.Event.Key) bool {
    const ctrl = ke.mod.control();
    const shift = ke.mod.shift();
    if (ke.mod.alt() or ke.mod.command()) return false;
    if (ctrl and shift) switch (ke.code) {
        .c => copySelection(gpa, false),
        .v => pasteText(gpa, sdl.SDL_GetClipboardText()),
        .n => openWindow(gpa),
        .f => openFind(),
        .t => newTab(gpa),
        .w => askClose(gpa, .{ .tab = cur }),
        .tab => stepTab(-1),
        .equal, .semicolon => zoom(gpa, font_size + 1),
        else => return false,
    } else if (ctrl) switch (ke.code) {
        .equal, .kp_add => zoom(gpa, font_size + 1),
        .minus, .kp_subtract => zoom(gpa, font_size - 1),
        .zero, .kp_0 => zoom(gpa, default_font),
        .tab, .page_down => if (tabs.items.len > 1) stepTab(1) else return false,
        .page_up => if (tabs.items.len > 1) stepTab(-1) else return false,
        else => return false,
    } else if (shift) switch (ke.code) {
        .page_up => scrollBy(-@as(isize, @max(1, cur.view.rows -| 1))),
        .page_down => scrollBy(@max(1, cur.view.rows -| 1)),
        .insert => pasteText(gpa, sdl.SDL_GetPrimarySelectionText()),
        else => return false,
    } else return false;
    return true;
}

fn currentDir(gpa: std.mem.Allocator) ?[:0]u8 {
    var link: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&link, "/proc/{d}/cwd", .{cur.line.pty.pid}) catch return null;
    return std.Io.Dir.cwd().realPathFileAlloc(dvui.io, path, gpa) catch null;
}

fn openWindow(gpa: std.mem.Allocator) void {
    const cwd = currentDir(gpa) orelse return;
    defer gpa.free(cwd);
    tamamo_theme.app.launch(&.{ "/proc/self/exe", "--workdir", cwd }) catch {};
}

fn withShift(base: u8) u8 {
    if (base == 0) return 0;
    const at = sdl.SDL_GetScancodeFromKey(base, null);
    const key = sdl.SDL_GetKeyFromScancode(at, sdl.SDL_KMOD_LSHIFT, false);
    return if (key > 0x20 and key < 0x7f) @intCast(key) else 0;
}

fn onKey(gpa: std.mem.Allocator, ke: dvui.Event.Key) void {
    if (preedit.items.len > 0) return;
    if (ke.action != .up) {
        drop_text = false;
        if (shortcut(gpa, ke)) {
            drop_text = true;
            return;
        }
    }
    if (keys.makesText(ke)) return;
    cur.lock.lockUncancelable(dvui.io);
    const opts: vt.input.KeyEncodeOptions = .fromTerminal(&cur.term);
    cur.lock.unlock(dvui.io);
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    keys.encode(&w, ke, withShift(keys.char(ke.code)), opts) catch return;
    if (w.end == 0) return;
    if (ke.action != .up and !ke.code.isModifier()) drop_text = true;
    sendText(w.buffered());
}

fn onText(gpa: std.mem.Allocator, te: dvui.Event.Text) void {
    switch (te.action) {
        .value => |v| {
            preedit.clearRetainingCapacity();
            if (v.selected) {
                preedit.appendSlice(gpa, v.txt) catch {};
            } else if (!drop_text) sendText(v.txt);
        },
        .selection => {},
    }
}

const Grid = struct {
    origin: dvui.Point.Physical,
    w: f32,
    h: f32,
    cols: u16,
    rows: u16,

    fn cell(self: Grid, p: dvui.Point.Physical) vt.Coordinate {
        const x = std.math.clamp((p.x - self.origin.x) / self.w, 0, @as(f32, @floatFromInt(self.cols - 1)));
        const y = std.math.clamp((p.y - self.origin.y) / self.h, 0, @as(f32, @floatFromInt(self.rows - 1)));
        return .{ .x = @floor(x), .y = @floor(y) };
    }

    fn rect(self: Grid, x: usize, y: usize, n: usize) dvui.Rect.Physical {
        return .{
            .x = self.origin.x + @as(f32, @floatFromInt(x)) * self.w,
            .y = self.origin.y + @as(f32, @floatFromInt(y)) * self.h,
            .w = @as(f32, @floatFromInt(n)) * self.w,
            .h = self.h,
        };
    }
};

fn sendMouse(grid: Grid, action: vt.input.MouseAction, button: ?vt.input.MouseButton, mod: dvui.enums.Mod, p: dvui.Point.Physical) bool {
    if (if (held_button != null) !held_sent else mod.shift()) return false;
    cur.lock.lockUncancelable(dvui.io);
    var opts: vt.input.MouseEncodeOptions = .fromTerminal(&cur.term, .{
        .screen = .{ .width = @intFromFloat(grid.w * @as(f32, @floatFromInt(grid.cols))), .height = @intFromFloat(grid.h * @as(f32, @floatFromInt(grid.rows))) },
        .cell = .{ .width = cur.cell_px[0], .height = cur.cell_px[1] },
        .padding = .{},
    });
    cur.lock.unlock(dvui.io);
    if (opts.event == .none) return false;
    opts.any_button_pressed = held_button != null;
    opts.last_cell = &last_mouse_cell;
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    vt.input.encodeMouse(&w, .{
        .action = action,
        .button = button,
        .mods = keys.mods(mod),
        .pos = .{ .x = p.x - grid.origin.x, .y = p.y - grid.origin.y },
    }, opts) catch return true;
    cur.line.write(w.buffered());
    return true;
}

fn wheel(grid: Grid, me: dvui.Event.Mouse, amount: f32) void {
    wheel_rest += amount / @max(1, grid.h);
    const lines: isize = @trunc(wheel_rest);
    if (lines == 0) return;
    wheel_rest -= @floatFromInt(lines);
    const up = lines > 0;
    const steps = @min(@abs(lines), 20);
    if (sendMouse(grid, .press, if (up) .four else .five, me.mod, me.p)) {
        for (1..steps) |_| _ = sendMouse(grid, .press, if (up) .four else .five, me.mod, me.p);
        return;
    }
    cur.lock.lockUncancelable(dvui.io);
    const arrows = cur.term.screens.active_key == .alternate and cur.term.modes.get(.mouse_alternate_scroll);
    const app_keys = cur.term.modes.get(.cursor_keys);
    cur.lock.unlock(dvui.io);
    if (!arrows) return scrollBy(-lines);
    const seq = if (app_keys) (if (up) "\x1bOA" else "\x1bOB") else (if (up) "\x1b[A" else "\x1b[B");
    for (0..steps) |_| cur.line.write(seq);
}

fn dropAnchor() void {
    const a = cur.anchor orelse return;
    cur.anchor = null;
    if (cur.has(a.on)) a.on.screen.pages.untrackPin(a.pin);
}

fn pressSelect(at: vt.Coordinate, shift: bool) void {
    const now = sdl.SDL_GetTicks();
    clicks = if (now - last_click_ms < click_ms and at.x == last_click_cell.x and at.y == last_click_cell.y) clicks % 3 + 1 else 1;
    last_click_ms = now;
    last_click_cell = at;

    cur.lock.lockUncancelable(dvui.io);
    defer cur.lock.unlock(dvui.io);
    const screen = cur.term.screens.active;
    const pin = screen.pages.pin(.{ .viewport = at }) orelse return;
    if (shift and cur.anchor != null and cur.anchor.?.on.screen == screen and cur.has(cur.anchor.?.on)) {
        screen.select(.init(cur.anchor.?.pin.*, pin, false)) catch {};
        return;
    }
    dropAnchor();
    cur.anchor = .{ .pin = screen.pages.trackPin(pin) catch return, .on = cur.on() };
    screen.select(switch (clicks) {
        2 => screen.selectWord(pin, &word_ends),
        3 => screen.selectLine(.{ .pin = pin }),
        else => null,
    }) catch {};
}

fn dragSelect(at: vt.Coordinate) void {
    cur.lock.lockUncancelable(dvui.io);
    defer cur.lock.unlock(dvui.io);
    const a = cur.anchor orelse return;
    const screen = cur.term.screens.active;
    if (a.on.screen != screen or !cur.has(a.on) or clicks != 1) return;
    const pin = screen.pages.pin(.{ .viewport = at }) orelse return;
    if (screen.selection == null and pin.eql(a.pin.*)) return;
    screen.select(.init(a.pin.*, pin, false)) catch {};
}

fn onMouse(gpa: std.mem.Allocator, wd: *dvui.WidgetData, e: *dvui.Event, me: dvui.Event.Mouse, grid: Grid) void {
    const button: ?vt.input.MouseButton = switch (me.button) {
        .left => .left,
        .middle => .middle,
        .right => .right,
        else => null,
    };
    switch (me.action) {
        .focus => {
            e.handle(@src(), wd);
            dvui.focusWidget(wd.id, null, e.num);
        },
        .press => {
            const b = button orelse return;
            held_button = null;
            const sent = sendMouse(grid, .press, b, me.mod, me.p);
            if (b == .right and !sent) {
                if (like.menu_button != .paste) return noteLink(gpa, grid.cell(me.p));
                e.handle(@src(), wd);
                return pasteText(gpa, sdl.SDL_GetClipboardText());
            }
            e.handle(@src(), wd);
            dvui.captureMouse(wd, e.num);
            held_button = b;
            held_sent = sent;
            if (sent) return;
            switch (b) {
                .left => if (!me.mod.control() or !openUrl(gpa, grid.cell(me.p))) pressSelect(grid.cell(me.p), me.mod.shift()),
                .middle => pasteText(gpa, sdl.SDL_GetPrimarySelectionText()),
                else => {},
            }
            dvui.refresh(null, @src(), wd.id);
        },
        .release => {
            const b = button orelse return;
            if (!dvui.captured(wd.id)) return;
            e.handle(@src(), wd);
            dvui.captureMouse(null, e.num);
            const sent = sendMouse(grid, .release, b, me.mod, me.p);
            held_button = null;
            if (sent) return;
            if (b == .left) copySelection(gpa, true);
        },
        .motion => {
            if (sendMouse(grid, .motion, held_button, me.mod, me.p)) {
                e.handle(@src(), wd);
                return;
            }
            if (held_button != .left or !dvui.captured(wd.id)) return;
            e.handle(@src(), wd);
            const bottom = grid.origin.y + grid.h * @as(f32, @floatFromInt(grid.rows));
            if (me.p.y < grid.origin.y) scrollBy(-1) else if (me.p.y > bottom) scrollBy(1);
            dragSelect(grid.cell(me.p));
            dvui.refresh(null, @src(), wd.id);
        },
        .wheel_y => |dy| {
            e.handle(@src(), wd);
            wheel(grid, me, dy);
        },
        .position => dvui.cursorSet(if (me.mod.control() and urlAt(gpa, grid.cell(me.p)) != null) .hand else .ibeam),
        else => {},
    }
}

var link_buf: [2048]u8 = undefined;
var link_len: usize = 0;

fn noteLink(gpa: std.mem.Allocator, at: vt.Coordinate) void {
    const link = urlAt(gpa, at) orelse "";
    link_len = if (link.len < link_buf.len) link.len else 0;
    @memcpy(link_buf[0..link_len], link[0..link_len]);
    link_buf[link_len] = 0;
}

fn menu(gpa: std.mem.Allocator, rect: dvui.Rect.Physical) void {
    cur.lock.lockUncancelable(dvui.io);
    const some = cur.term.screens.active.selection != null;
    cur.lock.unlock(dvui.io);
    const items = [_]tamamo_theme.ui.MenuItem{
        .{ .text = "リンクを開く" },
        .{ .text = "リンクをコピー" },
        .{ .text = "コピー", .on = some },
        .{ .text = "貼り付け", .on = sdl.SDL_HasClipboardText() },
        .{ .text = "検索" },
        .{ .text = "新しいタブ" },
        .{ .text = "設定" },
    };
    const skip: usize = if (link_len > 0) 0 else 2;
    const chosen = tamamo_theme.ui.contextMenu(@src(), rect, items[skip..]) orelse return;
    switch (chosen + skip) {
        0 => _ = openLink(link_buf[0..link_len]),
        1 => _ = sdl.SDL_SetClipboardText(&link_buf),
        2 => copySelection(gpa, false),
        3 => pasteText(gpa, sdl.SDL_GetClipboardText()),
        4 => openFind(),
        5 => newTab(gpa),
        else => settings.open(),
    }
}

fn urlAt(_: std.mem.Allocator, at: vt.Coordinate) ?[]const u8 {
    const start = cur.view.viewportStart() + at.y;
    const rows = cur.view.row_data.items(.raw);
    if (start >= rows.len) return null;
    var first = start;
    while (first > 0 and start - first < url.most_rows and rows[first - 1].wrap) first -= 1;
    var last = start;
    while (last + 1 < rows.len and last - start < url.most_rows and rows[last].wrap) last += 1;
    const arena = dvui.currentWindow().arena();
    var text: std.ArrayList(u8) = .empty;
    var here: usize = at.x;
    for (cur.view.row_data.items(.cells)[first .. last + 1], first..) |cells, i| {
        if (i == start) here += text.items.len;
        for (cells.items(.raw)) |c| {
            const cp = c.codepoint();
            text.append(arena, if (cp > 0x20 and cp < 0x7f) @intCast(cp) else ' ') catch return null;
        }
    }
    return url.find(text.items, here);
}

fn openUrl(gpa: std.mem.Allocator, at: vt.Coordinate) bool {
    return openLink(urlAt(gpa, at) orelse return false);
}

fn openLink(link: []const u8) bool {
    tamamo_theme.app.launch(&.{ "xdg-open", link }) catch return false;
    return true;
}

fn recolor() void {
    for (tabs.items) |t| {
        t.lock.lockUncancelable(dvui.io);
        defer t.lock.unlock(dvui.io);
        t.term.colors.background.default = rgb(theme.bg);
        t.term.colors.foreground.default = rgb(theme.text);
        t.term.colors.cursor.default = rgb(theme.accent);
        t.term.flags.dirty.palette = true;
    }
}

fn frame() !dvui.App.Result {
    if (only_settings) return settings.frame();
    woken.store(false, .release);
    const gpa = dvui.currentWindow().gpa;
    if (watcher) |w| if (w.take() and !prefs.waiting()) {
        tint(gpa);
        hud.readMotion();
    };
    prefs.keep(gpa, prefs.calm_ns);
    if (tamamo_theme.follow()) {
        hud.wear(dvui.currentWindow());
        recolor();
    }
    if (tamamo_theme.app.closeAsked()) askClose(gpa, .window);
    tellDone(gpa);
    sweepTabs(gpa);
    if (leaving or tabs.items.len == 0) return .close;

    const column = kit.over(@src(), glass);
    defer kit.end(column);
    tabBar(gpa);
    if (tabs.items.len == 0) return .close;
    failBar();
    askBar(gpa);
    if (leaving or tabs.items.len == 0) return .close;
    if (finding) findBar(gpa);

    var box = dvui.box(@src(), .{}, .{ .expand = .both, .padding = .{ .x = 16, .y = 2, .w = 12, .h = 10 } });
    defer box.deinit();
    const wd = box.data();
    dvui.tabIndexSet(wd.id, null, null);
    term_id = wd.id;
    if (!finding and !tamamo_theme.ui.menu_open and dvui.focusedWidgetId() != wd.id) dvui.focusWidget(wd.id, null, null);
    const focused = dvui.focusedWidgetId() == wd.id and sdl.SDL_GetKeyboardFocus() != null;

    const mono: dvui.Font = .find(.{ .family = mono_family, .size = font_size });
    const rs = wd.contentRectScale();
    const m = mono.textSize("MMMMMMMMMM");
    const cw = @max(1, @round(m.w * rs.s / 10));
    const ch = @max(1, @round(m.h * rs.s));
    const grid: Grid = .{
        .origin = .{ .x = @round(rs.r.x), .y = @round(rs.r.y) },
        .w = cw,
        .h = ch,
        .cols = @intFromFloat(std.math.clamp(@floor(rs.r.w / cw), 2, 2000)),
        .rows = @intFromFloat(std.math.clamp(@floor(rs.r.h / ch), 1, 1000)),
    };
    try fitTerminal(grid);

    takeLanded();
    drop_text = false;
    for (dvui.events()) |*e| {
        if (e.evt == .key) super_held = e.evt.key.mod.command();
        if (!dvui.eventMatchSimple(e, wd)) continue;
        switch (e.evt) {
            .key => |ke| {
                e.handle(@src(), wd);
                onKey(gpa, ke);
            },
            .text => |te| {
                e.handle(@src(), wd);
                if (!super_held) onText(gpa, te);
            },
            .mouse => |me| onMouse(gpa, wd, e, me, grid),
            else => {},
        }
        if (tabs.items.len == 0) return .close;
    }
    menu(gpa, rs.r);
    try fitTerminal(grid);
    for (tabs.items) |t| if (t.title_dirty.swap(false, .acq_rel)) {
        t.lock.lockUncancelable(dvui.io);
        defer t.lock.unlock(dvui.io);
        t.title.clearRetainingCapacity();
        if (t.term.getTitle()) |x| try t.title.appendSlice(gpa, whole(x));
        if (t == shown_title) shown_title = null;
        dvui.refresh(null, @src(), null);
    };
    if (shown_title != cur) {
        shown_title = cur;
        const z = try dvui.currentWindow().arena().printSentinel("{s}", .{cur.name()}, 0);
        _ = sdl.SDL_SetWindowTitle(sdl.SDL_GetKeyboardFocus() orelse firstWindow(), z.ptr);
    }

    {
        cur.lock.lockUncancelable(dvui.io);
        defer cur.lock.unlock(dvui.io);
        const now = dvui.frameTimeNS();
        const holding = cur.term.modes.get(.synchronized_output);
        if (!holding) cur.hold_since = null else if (cur.hold_since == null) cur.hold_since = now;
        if (holding and now - cur.hold_since.? < hold_limit_ns) {
            dvui.timer(wd.id, 100_000);
        } else try cur.view.beginUpdate(gpa, &cur.term);
    }
    cur.view.endUpdate();
    const fonts: Fonts = try .init(font_size, rs.s);
    try draw(wd, grid, &fonts, focused);
    return .ok;
}

fn firstWindow() ?*sdl.SDL_Window {
    var n: c_int = 0;
    const list = sdl.SDL_GetWindows(&n) orelse return null;
    defer sdl.SDL_free(@ptrCast(list));
    return if (n > 0) list[0] else null;
}

fn fitTerminal(grid: Grid) !void {
    const cell: [2]u32 = .{ @intFromFloat(grid.w), @intFromFloat(grid.h) };
    if (cur.term.cols == grid.cols and cur.term.rows == grid.rows and std.meta.eql(cell, cur.cell_px)) return;
    cur.cell_px = cell;
    {
        cur.lock.lockUncancelable(dvui.io);
        defer cur.lock.unlock(dvui.io);
        try cur.stream.handler.resize(.{ .cols = grid.cols, .rows = grid.rows, .cell_size_px = .{ .width = cell[0], .height = cell[1] } });
    }
    cur.line.pty.resize(.{
        .cols = grid.cols,
        .rows = grid.rows,
        .width = @intCast(@min(65535, cell[0] * grid.cols)),
        .height = @intCast(@min(65535, cell[1] * grid.rows)),
    });
}

fn color(c: vt.color.RGB) dvui.Color {
    return .{ .r = c.r, .g = c.g, .b = c.b };
}

const Look = struct {
    fg: dvui.Color,
    bg: ?dvui.Color,
    bold: bool = false,
    underline: bool = false,
    strike: bool = false,
    hidden: bool = false,
};

fn lookOf(cell: *const vt.RenderState.Cell, selected: bool) Look {
    const default_style: vt.Style = .{};
    const style = if (cell.raw.style_id != 0) &cell.style else &default_style;
    const pal = &cur.view.colors.palette;
    var fg = color(style.fg(.{ .default = cur.view.colors.foreground, .palette = pal }));
    var bg: ?dvui.Color = if (style.bg(&cell.raw, pal)) |c| color(c) else null;
    if (style.flags.inverse) {
        const old = fg;
        fg = bg orelse color(cur.view.colors.background);
        bg = old;
    }
    if (style.flags.faint) fg = fg.lerp(bg orelse color(cur.view.colors.background), 0.45);
    if (selected) bg = theme.accent_tint;
    return .{
        .fg = fg,
        .bg = bg,
        .bold = style.flags.bold,
        .underline = style.flags.underline != .none,
        .strike = style.flags.strikethrough,
        .hidden = style.flags.invisible,
    };
}

const Face = enum(u8) { mono, bold, cjk, symbols };

var face_of: std.AutoHashMapUnmanaged(u32, Face) = .empty;

const Fonts = struct {
    list: [4]dvui.Font,
    entries: [4]*dvui.Font.Cache.Entry,
    scale: f32,

    fn init(size: f32, scale: f32) !Fonts {
        const mono: dvui.Font = .find(.{ .family = mono_family, .size = size });
        var self: Fonts = .{
            .list = .{ mono, mono.withFamily(bold_family), mono.withFamily(theme.font_family), if (has_symbols) mono.withFamily(symbol_family) else mono },
            .entries = undefined,
            .scale = scale,
        };
        for (self.list) |f| _ = try dvui.fontCacheGet(f.withSize(size * scale));
        for (self.list, &self.entries) |f, *e| e.* = try dvui.fontCacheGet(f.withSize(size * scale));
        return self;
    }

    fn face(self: *const Fonts, cp: u21, bold: bool) Face {
        const first: Face = if (bold) .bold else .mono;
        if (cp < 0x80 or cp >= 0x1F000 and cp < 0x1FB00) return first;
        const gpa = dvui.currentWindow().gpa;
        const key = @as(u32, cp) << 1 | @intFromBool(bold);
        if (face_of.get(key)) |f| return f;
        const found: Face = for ([_]Face{ first, .cjk, .symbols }) |f| {
            if (dvui.c.FT_Get_Char_Index(self.entries[@backingInt(f)].face, cp) != 0) break f;
        } else first;
        face_of.put(gpa, key, found) catch {};
        return found;
    }

    fn advance(self: *const Fonts, f: Face, cp: u21) f32 {
        const gi = self.entries[@backingInt(f)].glyphInfoGetOrReplacement(dvui.currentWindow().gpa, cp) catch return 0;
        return gi.advance;
    }

    fn draw(self: *const Fonts, f: Face, str: []const u8, r: dvui.Rect.Physical, fg: dvui.Color) !void {
        const entry = self.entries[@backingInt(f)];
        try dvui.renderText(.{
            .font = self.list[@backingInt(f)],
            .text = str,
            .rs = .{ .r = r, .s = self.scale },
            .p = .{ .x = r.x, .y = r.y + @round((r.h - entry.height) / 2) },
            .color = fg,
            .kerning = false,
        });
    }
};

fn warmGlyphs(fonts: *const Fonts) void {
    const range = cur.view.rowDataRange();
    for (cur.view.row_data.items(.cells)[range.start..range.end]) |cells| {
        for (cells.items(.raw), cells.items(.style), cells.items(.grapheme)) |raw, style, extra| {
            const cp = raw.codepoint();
            if (cp < 0x80 and !raw.hasGrapheme()) continue;
            const f = fonts.face(cp, raw.style_id != 0 and style.flags.bold);
            _ = fonts.advance(f, cp);
            if (raw.hasGrapheme()) for (extra) |g| {
                _ = fonts.advance(f, g);
            };
        }
    }
    const list = (std.unicode.Utf8View.init(preedit.items) catch return);
    var it = list.iterator();
    while (it.nextCodepoint()) |cp| _ = fonts.advance(fonts.face(cp, false), cp);
}

fn draw(wd: *dvui.WidgetData, grid: Grid, fonts: *const Fonts, focused: bool) !void {
    const scale = fonts.scale;
    warmGlyphs(fonts);
    const arena = dvui.currentWindow().arena();
    const range = cur.view.rowDataRange();
    const rows = cur.view.row_data.slice();
    const cursor = if (cur.view.cursor.visible) cur.view.cursor.viewport else null;
    const line_w = @max(1, @round(scale));
    const bg_all = color(cur.view.colors.background);
    if (!std.meta.eql(bg_all, theme.bg)) wd.borderRectScale().r.fill(.{}, .{ .color = .{ .color = bg_all } });

    for (range.start..range.end) |i| {
        const y: usize = @intCast(@max(0, cur.view.viewportY(i)));
        if (y >= grid.rows) break;
        const sel = rows.items(.selection)[i];
        const cells = rows.items(.cells)[i].slice();
        const n = @min(cells.len, grid.cols);

        var x: usize = 0;
        while (x < n) {
            const bg = lookOf(&cells.get(x), inside(sel, x)).bg;
            var end = x + 1;
            while (end < n and std.meta.eql(lookOf(&cells.get(end), inside(sel, end)).bg, bg)) end += 1;
            if (bg) |c| grid.rect(x, y, end - x).fill(.{}, .{ .color = .{ .color = c } });
            x = end;
        }

        const cur_x: ?usize = if (cursor) |c| (if (c.y == y) @as(usize, c.x) - @intFromBool(c.wide_tail and c.x > 0) else null) else null;
        const block = focused and cur.view.cursor.visual_style == .block and preedit.items.len == 0;
        if (cur_x) |cx| if (cx < n) {
            const wide: usize = if (cells.get(cx).raw.wide == .wide) 2 else 1;
            const r = grid.rect(cx, y, wide);
            const full = if (cur.view.colors.cursor) |v| color(v) else theme.accent;
            const style = cur.view.cursor.visual_style;
            const c = if (focused or style == .block) full else full.opacity(0.5);
            if (block) {
                r.fill(.{}, .{ .color = .{ .color = c } });
            } else if (!focused and style == .block) {
                r.insetAll(line_w / 2).stroke(.{}, .{ .thickness = line_w, .color = .{ .color = c }, .closed = true });
            } else switch (style) {
                .underline => (dvui.Rect.Physical{ .x = r.x, .y = r.y + r.h - 2 * line_w, .w = r.w, .h = 2 * line_w }).fill(.{}, .{ .color = .{ .color = c } }),
                else => (dvui.Rect.Physical{ .x = r.x, .y = r.y, .w = 2 * line_w, .h = r.h }).fill(.{}, .{ .color = .{ .color = c } }),
            }
        };

        x = 0;
        while (x < n) {
            const cell = cells.get(x);
            var look = lookOf(&cell, inside(sel, x));
            const on_cursor = block and cur_x == x;
            if (on_cursor) look.fg = bg_all;
            const first = cell.raw.codepoint();
            const width: usize = if (cell.raw.wide == .wide) 2 else 1;
            var buf: std.ArrayList(u8) = .empty;
            var end = x + width;
            var cp_buf: [4]u8 = undefined;
            var shape = first;
            if (first >= 0x20 and first < 0x7f and width == 1 and !cell.raw.hasGrapheme()) {
                try buf.append(arena, @intCast(first));
                while (!on_cursor and end < n and !(block and cur_x == end)) : (end += 1) {
                    const next = cells.get(end);
                    const cp = next.raw.codepoint();
                    if (next.raw.wide != .narrow or next.raw.hasGrapheme()) break;
                    if (cp != 0 and (cp < 0x20 or cp >= 0x7f)) break;
                    if (!std.meta.eql(lookOf(&next, inside(sel, end)), look)) break;
                    try buf.append(arena, if (cp == 0) ' ' else @intCast(cp));
                }
            } else if (first > 0x20 and first != 0x10EEEE) {
                try buf.appendSlice(arena, cp_buf[0 .. std.unicode.utf8Encode(first, &cp_buf) catch 0]);
                if (cell.raw.hasGrapheme()) for (cell.grapheme) |g| {
                    if (g == 0xFE0E or width == 1 and (g == 0xFE0F or g == 0x200D or g == 0x20E3)) continue;
                    if (g == 0xFE0F) shape = 0x1F600;
                    try buf.appendSlice(arena, cp_buf[0 .. std.unicode.utf8Encode(g, &cp_buf) catch 0]);
                };
            }
            const r = grid.rect(x, y, end - x);
            const shown = std.mem.trimEnd(u8, buf.items, " ");
            if (shown.len > 0 and !look.hidden) {
                const face = fonts.face(shape, look.bold);
                if (look.bg == null and !on_cursor) try drawCells(fonts, face, shown, shape, width, .{ .x = r.x + line_w, .y = r.y + line_w, .w = r.w, .h = r.h }, shade);
                try drawCells(fonts, face, shown, shape, width, r, look.fg);
            }
            if (look.underline) (dvui.Rect.Physical{ .x = r.x, .y = r.y + r.h - 2 * line_w, .w = r.w, .h = line_w }).fill(.{}, .{ .color = .{ .color = look.fg } });
            if (look.strike) (dvui.Rect.Physical{ .x = r.x, .y = r.y + @round(r.h * 0.55), .w = r.w, .h = line_w }).fill(.{}, .{ .color = .{ .color = look.fg } });
            x = end;
        }
    }

    const at = if (cur.view.cursor.viewport) |c| grid.rect(c.x, c.y, 1) else grid.rect(0, 0, 1);
    if (focused) dvui.wantTextInput(at.toNatural());
    if (preedit.items.len > 0) try drawPreedit(grid, fonts, at, line_w);
}

fn drawCells(fonts: *const Fonts, f: Face, str: []const u8, first: u21, width: usize, r: dvui.Rect.Physical, fg: dvui.Color) !void {
    var box = r;
    if (width == 2) box.x += @round((r.w - fonts.advance(f, first)) / 2);
    try fonts.draw(f, str, box, fg);
}

fn drawPreedit(grid: Grid, fonts: *const Fonts, at: dvui.Rect.Physical, line_w: f32) !void {
    var total: usize = 0;
    var it = (std.unicode.Utf8View.init(preedit.items) catch return).iterator();
    while (it.nextCodepoint()) |cp| total += vt.unicode.codepointWidth(cp);
    if (total == 0) return;
    const right = grid.origin.x + grid.w * @as(f32, @floatFromInt(grid.cols));
    var r = at;
    r.w = grid.w * @as(f32, @floatFromInt(total));
    r.x = @max(grid.origin.x, @min(r.x, right - r.w));
    r.fill(.{}, .{ .color = .{ .color = theme.item } });
    (dvui.Rect.Physical{ .x = r.x, .y = r.y + r.h - 2 * line_w, .w = r.w, .h = 2 * line_w }).fill(.{}, .{ .color = .{ .color = theme.accent } });
    it = (std.unicode.Utf8View.init(preedit.items) catch return).iterator();
    var x = r.x;
    while (it.nextCodepointSlice()) |s| {
        const cp = std.unicode.utf8Decode(s) catch continue;
        const cells: usize = vt.unicode.codepointWidth(cp);
        const w = grid.w * @as(f32, @floatFromInt(cells));
        try drawCells(fonts, fonts.face(cp, false), s, cp, cells, .{ .x = x, .y = r.y, .w = w, .h = r.h }, theme.text);
        x += w;
    }
}

fn inside(sel: ?[2]u16, x: usize) bool {
    const s = sel orelse return false;
    return x >= s[0] and x <= s[1];
}
