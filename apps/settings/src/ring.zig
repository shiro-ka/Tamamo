const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const shared = @import("tamamo_ring");
const config = @import("tamamo_config");
const run = @import("run.zig");
const ui = @import("ui.zig");

const sdl = dvui.backend.c;
const linux = std.os.linux;
const Trigger = shared.Trigger;

const right = 0x111;
const directions = [8][]const u8{ "上", "右上", "右", "右下", "下", "左下", "左", "左上" };
const items = std.enums.values(shared.Item);
const item_names = names: {
    var out: [items.len][]const u8 = undefined;
    for (items, 0..) |it, i| out[i] = switch (it) {
        .none => "なし",
        .copy => "コピー",
        .paste => "貼り付け",
        .cut => "切り取り",
        .undo => "元に戻す",
        .screenshot => "スクリーンショット(範囲)",
        .close => "ウィンドウを閉じる",
        .mute => "音のミュート",
        .launcher => "起動メニュー",
        .clipboard => "コピー履歴",
        .move => "ウィンドウを動かす",
    };
    break :names out;
};

var arena: std.heap.ArenaAllocator = undefined;
var set: ?shared.Settings = null;
var base: shared.Settings = .{};
var both = false;
var drag = false;
var sized = false;
var extra: std.ArrayList(Trigger) = .empty;
var off: std.ArrayList([]const u8) = .empty;
var open_apps: std.ArrayList([]const u8) = .empty;
var learning = false;
var learned: std.atomic.Value(u64) = .init(0);

fn sameMods(a: []const shared.Mod, b: []const shared.Mod) bool {
    return std.mem.eql(shared.Mod, a, b);
}

fn load(gpa: std.mem.Allocator) void {
    arena = .init(gpa);
    const s = shared.load(arena.allocator(), dvui.io);
    set = s;
    for (s.triggers) |t| {
        if (t.both) both = true;
        if (t.button == right and t.mods.len == 0) {
            drag = true;
        } else if (t.button == right and sameMods(t.mods, &.{.super})) {
            sized = true;
        } else if (t.button != null or t.key != null) extra.append(gpa, t) catch {};
    }
    off.appendSlice(gpa, s.hidden_apps) catch {};
    base = chosen(arena.allocator()) catch s;
    readApps(gpa);
    _ = sdl.SDL_AddEventWatch(onEvent, null);
}

fn connect() ?i32 {
    const dir = std.c.getenv("XDG_RUNTIME_DIR") orelse return null;
    const display = std.c.getenv("WAYLAND_DISPLAY") orelse return null;
    var addr: linux.sockaddr.un = .{ .path = @splat(0) };
    _ = std.fmt.bufPrint(addr.path[0 .. addr.path.len - 1], "{s}/tamamo-wm-{s}.sock", .{ dir, display }) catch return null;
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.un))) == .SUCCESS) return fd;
    _ = linux.close(fd);
    return null;
}

pub fn tell(line: []const u8) void {
    const fd = connect() orelse return;
    defer _ = linux.close(fd);
    _ = linux.sendto(fd, line.ptr, line.len, linux.MSG.NOSIGNAL, null, 0);
}

fn readApps(gpa: std.mem.Allocator) void {
    const fd = connect() orelse return;
    defer _ = linux.close(fd);
    var buf: [16384]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        var p = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        if (linux.poll(&p, 1, 200) != 1) break;
        const rc = linux.read(fd, buf[n..].ptr, buf.len - n);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
        n += rc;
        if (std.mem.endsWith(u8, buf[0..n], "\n\n")) break;
    }
    var lines = std.mem.splitScalar(u8, buf[0..n], '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or !std.ascii.isDigit(line[0])) continue;
        var it = std.mem.splitScalar(u8, line, '\t');
        for (0..8) |_| _ = it.next();
        const id = it.next() orelse continue;
        if (id.len == 0 or has(open_apps.items, id)) continue;
        open_apps.append(gpa, gpa.dupe(u8, id) catch continue) catch {};
    }
}

fn has(list: []const []const u8, id: []const u8) bool {
    for (list) |x| if (std.ascii.eqlIgnoreCase(x, id)) return true;
    return false;
}

fn chosen(a: std.mem.Allocator) !shared.Settings {
    var s = set.?;
    var list: std.ArrayList(Trigger) = .empty;
    if (both) try list.append(a, .{ .both = true });
    if (drag) try list.append(a, .{ .button = right });
    if (sized) try list.append(a, .{ .button = right, .mods = &.{.super} });
    for (extra.items) |t| {
        var own = t;
        own.mods = try a.dupe(shared.Mod, t.mods);
        try list.append(a, own);
    }
    s.triggers = list.items;
    const apps = try a.alloc([]const u8, off.items.len);
    for (off.items, apps) |from, *to| to.* = try a.dupe(u8, from);
    s.hidden_apps = apps;
    return s;
}

fn store(gpa: std.mem.Allocator) void {
    var tmp: std.heap.ArenaAllocator = .init(gpa);
    defer tmp.deinit();
    const mine = chosen(arena.allocator()) catch return;
    const now = config.merge(shared.Settings, base, mine, shared.load(tmp.allocator(), dvui.io));
    shared.save(tmp.allocator(), dvui.io, now) catch return run.say("設定を保存できませんでした");
    base = mine;
    tell("ring 0\n");
}

pub fn leave() void {
    if (!learning) return;
    learning = false;
    tell("rest 0\n");
}

fn onEvent(_: ?*anyopaque, event: [*c]sdl.SDL_Event) callconv(.c) bool {
    if (!@atomicLoad(bool, &learning, .acquire)) return true;
    const e = event.*;
    if (e.type == sdl.SDL_EVENT_MOUSE_BUTTON_DOWN and e.button.button > 1) {
        const code: u32 = switch (e.button.button) {
            2 => 0x112,
            3 => right,
            else => 0x110 + @as(u32, e.button.button) - 1,
        };
        learned.store(@as(u64, 1) << 63 | code, .release);
    }
    if (e.type == sdl.SDL_EVENT_KEY_DOWN and !e.key.repeat) {
        const sym = keysym(e.key.key) orelse return true;
        const m: u64 = e.key.mod;
        learned.store(@as(u64, 1) << 62 | m << 32 | sym, .release);
    }
    return true;
}

fn keysym(key: u32) ?u32 {
    if (key > 0x20 and key < 0x7f) return key;
    const f1 = sdl.SDLK_F1;
    const f13 = sdl.SDLK_F13;
    if (key >= f1 and key < f1 + 12) return 0xffbe + (key - f1);
    if (key >= f13 and key < f13 + 12) return 0xffca + (key - f13);
    return switch (key) {
        sdl.SDLK_INSERT => 0xff63,
        sdl.SDLK_HOME => 0xff50,
        sdl.SDLK_END => 0xff57,
        sdl.SDLK_PAGEUP => 0xff55,
        sdl.SDLK_PAGEDOWN => 0xff56,
        sdl.SDLK_PAUSE => 0xff13,
        sdl.SDLK_SCROLLLOCK => 0xff14,
        sdl.SDLK_APPLICATION, sdl.SDLK_MENU => 0xff67,
        else => null,
    };
}

fn takeLearned(gpa: std.mem.Allocator) void {
    const v = learned.swap(0, .acq_rel);
    if (!learning or v == 0) return;
    leave();
    if (v >> 63 != 0) {
        const code: u32 = @truncate(v);
        if (code == right) {
            run.say("副のボタンは、上の「出し方」から選べます");
            return;
        }
        addTrigger(gpa, .{ .button = code });
        return;
    }
    const m: u32 = @truncate((v >> 32) & 0xffff);
    const sym: u32 = @truncate(v);
    var mods: std.ArrayList(shared.Mod) = .empty;
    const a = arena.allocator();
    if (m & sdl.SDL_KMOD_SHIFT != 0) mods.append(a, .shift) catch return;
    if (m & sdl.SDL_KMOD_CTRL != 0) mods.append(a, .ctrl) catch return;
    if (m & sdl.SDL_KMOD_ALT != 0) mods.append(a, .alt) catch return;
    if (m & sdl.SDL_KMOD_GUI != 0) mods.append(a, .super) catch return;
    if (sym < 0x7f and mods.items.len == 0) {
        run.say("文字のキーは、Ctrl や Alt などと一緒に押してください");
        return;
    }
    addTrigger(gpa, .{ .key = sym, .mods = mods.items });
}

fn addTrigger(gpa: std.mem.Allocator, t: Trigger) void {
    for (extra.items) |x| if (x.button == t.button and x.key == t.key and sameMods(x.mods, t.mods)) return;
    extra.append(gpa, t) catch return;
    store(gpa);
}

fn nameOf(buf: []u8, t: Trigger) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for (t.mods) |m| w.print("{s}+", .{switch (m) {
        .shift => "Shift",
        .ctrl => "Ctrl",
        .alt => "Alt",
        .super => "Super",
    }}) catch {};
    if (t.button) |b| {
        if (b == 0x112) w.writeAll("ホイールのボタン") catch {} else w.print("マウスのボタン {d}", .{b -| 0x110 + 1}) catch {};
    } else if (t.key) |k| {
        if (k > 0x20 and k < 0x7f) {
            w.print("{c}", .{std.ascii.toUpper(@intCast(k))}) catch {};
        } else if (k >= 0xffbe and k <= 0xffd5) {
            w.print("F{d}", .{k - 0xffbe + 1}) catch {};
        } else w.writeAll(switch (k) {
            0xff63 => "Insert",
            0xff50 => "Home",
            0xff57 => "End",
            0xff55 => "PageUp",
            0xff56 => "PageDown",
            0xff13 => "Pause",
            0xff14 => "ScrollLock",
            0xff67 => "メニュー",
            else => "キー",
        }) catch {};
    }
    return w.buffered();
}

fn listed(text: []const u8, idx: usize) bool {
    var c = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .expand = .horizontal, .background = true, .style = .control, .corners = .all(tamamo_theme.current.radius.control), .padding = .{ .x = 12, .y = 6, .w = 6, .h = 6 }, .margin = .{ .y = 3, .h = 3 } });
    defer c.deinit();
    dvui.labelNoFmt(@src(), text, .{}, .{ .gravity_y = 0.5, .padding = .{} });
    return dvui.button(@src(), "外す", .{ .draw_focus = false }, ui.small(idx).override(.{ .gravity_x = 1 }));
}

pub fn frame(gpa: std.mem.Allocator) void {
    if (set == null) load(gpa);
    takeLearned(gpa);
    const s = &set.?;
    ui.heading("リング", 0);
    ui.note("コピーや貼り付けなどを、ポインタのまわりに円く並べて出します。出したい方向へ動かして、離すと実行します。主はクリックするほう、副はメニューが出るほうのボタンです。", 0);
    if (ui.check("リングを使う", 0, &s.on)) store(gpa);
    if (!s.on) return;

    ui.heading("出し方", 1);
    if (ui.check("副を押したまま主を押す(逆の順でもよい)", 1, &both)) store(gpa);
    if (ui.check("副を押したまま動かす", 2, &drag)) store(gpa);
    if (drag) ui.note("いつものメニューは、副を押したときではなく、離したときに出ます。", 1);
    if (ui.check("Super を押しながら副を押す", 3, &sized)) store(gpa);
    if (sized) ui.note("Super と副でウィンドウの大きさを変える操作は、使えなくなります。", 2);

    ui.heading("ほかのボタンやキー", 2);
    ui.note("押したまま動かして離すか、1回押して開いてから、クリック・矢印・数字で選びます。", 3);
    var gone: ?usize = null;
    for (extra.items, 0..) |t, i| {
        var buf: [96]u8 = undefined;
        if (listed(nameOf(&buf, t), i)) gone = i;
    }
    if (gone) |i| {
        _ = extra.orderedRemove(i);
        store(gpa);
    }
    if (dvui.button(@src(), if (learning) "使いたいボタンかキーを押してください(やめるにはここを押す)" else "足す", .{ .draw_focus = false }, .{ .margin = .{ .y = 6 }, .style = if (learning) .highlight else .control })) {
        if (learning) leave() else {
            tell("rest 1\n");
            learned.store(0, .release);
            @atomicStore(bool, &learning, true, .release);
        }
    }

    ui.heading("中身", 3);
    for (directions, 0..) |d, i| {
        var at = std.mem.indexOfScalar(shared.Item, items, s.items[i]).?;
        if (ui.choose(d, 100 + i, &item_names, &at)) {
            s.items[i] = items[at];
            store(gpa);
        }
    }

    if (drag) {
        ui.heading("動かしたと見なす距離", 4);
        var r = ui.row("ピクセル", 200);
        defer r.deinit();
        var f: f32 = @as(f32, @floatFromInt(s.drag_distance));
        if (dvui.sliderEntry(@src(), "{d:0.0}", .{ .value = &f, .min = 2, .max = 40, .interval = 1 }, .{ .expand = .horizontal, .gravity_y = 0.5 })) {
            s.drag_distance = @intFromFloat(@round(std.math.clamp(f, 2, 40)));
            store(gpa);
        }
    }

    ui.heading("動き", 6);
    var motion: usize = @backingInt(s.motion);
    if (ui.choose("出るときと消えるとき", 210, &.{ "デスクトップの設定に合わせる", "動かす", "動かさない" }, &motion)) {
        s.motion = @fromBackingInt(@intCast(motion));
        store(gpa);
    }

    ui.heading("出さないアプリ", 5);
    ui.note("全画面のアプリでは、いつも出ません。", 4);
    gone = null;
    for (off.items, 0..) |id, i| if (listed(id, 300 + i)) {
        gone = i;
    };
    if (gone) |i| {
        _ = off.orderedRemove(i);
        store(gpa);
    }
    var names: std.ArrayList([]const u8) = .empty;
    const a = dvui.currentWindow().arena();
    names.append(a, "開いているアプリから足す") catch return;
    for (open_apps.items) |id| if (!has(off.items, id)) names.append(a, id) catch return;
    var at: usize = 0;
    if (names.items.len > 1 and dvui.dropdown(@src(), names.items, .{ .choice = &at }, .{}, .{ .margin = .{ .y = 6 } }) and at > 0) {
        off.append(gpa, gpa.dupe(u8, names.items[at]) catch return) catch return;
        store(gpa);
    }
}
