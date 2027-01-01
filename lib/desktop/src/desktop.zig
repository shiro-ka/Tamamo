const std = @import("std");
const config = @import("tamamo_config");
pub const screens = @import("screens.zig");

pub const Timer = struct {
    on: bool = false,
    x: f32 = 0.04,
    y: f32 = 0.94,
    minutes: u16 = 25,
    sound: bool = true,
};

pub const Clipboard = struct {
    on: bool = true,
    max_items: u16 = 50,
    paste_on_pick: bool = true,
    keep_after_close: bool = true,

    pub const old_names = .{ .{ "keep", "max_items" }, .{ "paste", "paste_on_pick" } };
};

pub const Windows = struct {
    radius: u16 = 7,
    border: u16 = 2,
    gap: u16 = 8,
    title_bar: bool = true,
    drop_center: DropCenter = .tabs,
    drag_gaps: bool = true,
    motion: Motion = .desktop,
    glide_ms: u16 = 180,
    when_small: WhenSmall = .auto,

    pub const old_names = .{ .{ "middle", "drop_center" }, .{ "grab", "drag_gaps" }, .{ "crowd", "when_small" } };

    pub const DropCenter = enum { tabs, swap };
    pub const Motion = enum { desktop, on, off };
    pub const WhenSmall = enum {
        auto,
        split_largest,
        tabs,
        shrink,

        pub const old_names = .{ .{ "care", "auto" }, .{ "biggest", "split_largest" }, .{ "same", "shrink" } };
    };

    pub fn most(border: u16) u16 {
        return @intFromFloat(@floor(@as(f32, @floatFromInt(border)) * 3.41 + 0.5));
    }

    pub fn corner(self: Windows) u16 {
        return @min(self.radius, most(self.border));
    }
};

pub const Idle = struct {
    lock_minutes: u16 = 15,
    screen_off_minutes: u16 = 15,
    locked_screen_off_minutes: u16 = 1,
    sleep_minutes: u16 = 0,

    pub const old_names = .{ .{ "lock", "lock_minutes" }, .{ "screen_off", "screen_off_minutes" }, .{ "sleep", "sleep_minutes" } };

    pub fn seconds(self: Idle) [3]u32 {
        const lock = @as(u32, self.lock_minutes) * 60;
        const off = @as(u32, self.screen_off_minutes) * 60;
        const sleep = @as(u32, self.sleep_minutes) * 60;
        return .{ lock, if (off > 0 and off == lock) off + 30 else off, if (sleep > 0 and (sleep == lock or sleep == off)) sleep + 60 else sleep };
    }
};

pub const Corner = enum { top_left, top_right, bottom_left, bottom_right };
pub const Notifications = struct { show: bool = true, seconds: u16 = 6, corner: Corner = .top_right };

pub const Term = struct {
    menu_button: MenuButton = .menu,
    see_through: u8 = 25,
    font_size: u8 = 12,
    cursor: Cursor = .line,
    ask_close: bool = true,
    tell_done: bool = true,

    pub const old_names = .{.{ "right", "menu_button" }};
    pub const MenuButton = enum { menu, paste };
    pub const Cursor = enum { line, block, underline };
};

pub const Tank = struct {
    look: Look = .glow,
    beside_game: BesideGame = .stop,

    pub const Look = enum { glow, plain };
    pub const BesideGame = enum { stop, slow, keep };
};

pub const Settings = struct {
    tank: Tank = .{},
    term: Term = .{},
    timer: Timer = .{},
    clipboard: Clipboard = .{},
    windows: Windows = .{},
    idle: Idle = .{},
    notifications: Notifications = .{},

    pub const old_names = .{.{ "notes", "notifications" }};
};

const file = "desktop.zon";
const old_file = "widgets.zon";

pub fn load(a: std.mem.Allocator, io: std.Io) Settings {
    return config.loadFirst(Settings, a, io, &.{ file, old_file });
}

pub fn loadWhole(a: std.mem.Allocator, io: std.Io) ?Settings {
    const now = config.path(a, file) catch return null;
    const got = config.read(Settings, a, io, now, .{});
    return switch (got.state) {
        .broken => null,
        .missing => load(a, io),
        else => got.value,
    };
}

pub fn save(a: std.mem.Allocator, io: std.Io, s: Settings) !void {
    return config.save(Settings, a, io, file, s);
}

fn stillIn(text: []const u8) bool {
    var on = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len > 0 and line[0] == '[') {
            on = std.mem.eql(u8, line, "[KDE]");
            continue;
        }
        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        if (!on or !std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " "), "AnimationDurationFactor")) continue;
        return (std.fmt.parseFloat(f32, std.mem.trim(u8, line[eq + 1 ..], " ")) catch 1) == 0;
    }
    return false;
}

pub fn kdeMoves(a: std.mem.Allocator, io: std.Io) bool {
    const path = std.fs.path.join(a, &.{ config.folder(a) catch return true, "kdeglobals" }) catch return true;
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20)) catch return true;
    return !stillIn(text);
}

pub fn moves(a: std.mem.Allocator, io: std.Io, motion: Windows.Motion) bool {
    return switch (motion) {
        .desktop => kdeMoves(a, io),
        .on => true,
        .off => false,
    };
}

pub fn placed(part: f32, whole: i32, size: i32) i32 {
    return @intFromFloat(@round(std.math.clamp(part, 0, 1) * @as(f32, @floatFromInt(@max(0, whole - size)))));
}

pub fn partOf(at: i32, whole: i32, size: i32) f32 {
    return std.math.clamp(@as(f32, @floatFromInt(at)) / @as(f32, @floatFromInt(@max(1, whole - size))), 0, 1);
}

test "a widget stays on the screen" {
    try std.testing.expectEqual(@as(i32, 0), placed(-1, 1280, 200));
    try std.testing.expectEqual(@as(i32, 1080), placed(1, 1280, 200));
    try std.testing.expectEqual(@as(i32, 540), placed(partOf(540, 1280, 200), 1280, 200));
}

test "the lock screen is seen before the screen goes dark" {
    try std.testing.expectEqual([3]u32{ 900, 930, 0 }, (Idle{}).seconds());
    try std.testing.expectEqual([3]u32{ 0, 300, 0 }, (Idle{ .lock_minutes = 0, .screen_off_minutes = 5 }).seconds());
    try std.testing.expectEqual([3]u32{ 600, 300, 660 }, (Idle{ .lock_minutes = 10, .screen_off_minutes = 5, .sleep_minutes = 10 }).seconds());
}

test "settings written before the names changed keep every value" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const got = config.parse(Settings, arena.allocator(),
        \\.{
        \\    .term = .{ .right = .paste },
        \\    .timer = .{ .on = true, .x = 0.5, .y = 0.25, .minutes = 40, .sound = false },
        \\    .clipboard = .{ .on = false, .keep = 12, .paste = false },
        \\    .windows = .{ .radius = 3, .border = 4, .gap = 11, .middle = .swap, .grab = false, .motion = .off, .glide_ms = 90, .crowd = .biggest },
        \\    .idle = .{ .lock = 7, .screen_off = 9, .sleep = 30 },
        \\    .notes = .{ .show = false, .seconds = 13, .corner = .bottom_left },
        \\}
    , .{});
    try t.expectEqual(config.State.renamed, got.state);
    const want: Settings = .{
        .term = .{ .menu_button = .paste },
        .timer = .{ .on = true, .x = 0.5, .y = 0.25, .minutes = 40, .sound = false },
        .clipboard = .{ .on = false, .max_items = 12, .paste_on_pick = false },
        .windows = .{ .radius = 3, .border = 4, .gap = 11, .drop_center = .swap, .drag_gaps = false, .motion = .off, .glide_ms = 90, .when_small = .split_largest },
        .idle = .{ .lock_minutes = 7, .screen_off_minutes = 9, .sleep_minutes = 30 },
        .notifications = .{ .show = false, .seconds = 13, .corner = .bottom_left },
    };
    try t.expectEqualDeep(want, got.value);
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    try std.zon.stringify.serialize(got.value, .{ .emit_default_optional_fields = false }, &out.writer);
    const again = config.parse(Settings, arena.allocator(), try arena.allocator().dupeSentinel(u8, out.written(), 0), .{});
    try t.expectEqual(config.State.ok, again.state);
    try t.expectEqualDeep(want, again.value);
}

test "a new name wins over the old one in the same file" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    for ([_][:0]const u8{ ".{ .idle = .{ .lock = 7, .lock_minutes = 3 } }", ".{ .idle = .{ .lock_minutes = 3, .lock = 7 } }" }) |text| {
        try t.expectEqual(3, config.parse(Settings, arena.allocator(), text, .{}).value.idle.lock_minutes);
    }
}

test "the old file is read until the new one is saved, and stays" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const old_text = ".{ .idle = .{ .lock = 7 } }";
    try tmp.dir.writeFile(t.io, .{ .sub_path = "w.zon", .data = old_text });
    const base = try tmp.dir.realPathFileAlloc(t.io, ".", a);
    const names = [_][]const u8{ try std.fs.path.join(a, &.{ base, "d.zon" }), try std.fs.path.join(a, &.{ base, "w.zon" }) };
    var now = config.readFirst(Settings, a, t.io, &names);
    try t.expectEqual(7, now.idle.lock_minutes);
    now.idle.lock_minutes = 8;
    try config.write(Settings, a, t.io, names[0], now);
    try t.expectEqual(8, config.readFirst(Settings, a, t.io, &names).idle.lock_minutes);
    try t.expectEqualStrings(old_text, try tmp.dir.readFileAlloc(t.io, "w.zon", a, .limited(1000)));
}

test "motion follows the desktop" {
    try std.testing.expect(stillIn("[General]\nx=1\n[KDE]\nAnimationDurationFactor=0\n"));
    try std.testing.expect(!stillIn("[KDE]\nAnimationDurationFactor=0.5\n"));
    try std.testing.expect(!stillIn("[Other]\nAnimationDurationFactor=0\n"));
}

test {
    _ = screens;
}
