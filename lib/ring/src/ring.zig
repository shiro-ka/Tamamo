const std = @import("std");
const config = @import("tamamo_config");

pub const Item = enum {
    none,
    copy,
    paste,
    cut,
    undo,
    screenshot,
    close,
    mute,
    launcher,
    clipboard,
    move,

    pub const old_names = .{.{ "history", "clipboard" }};
};
pub const Mod = enum { shift, ctrl, alt, super };
pub const Trigger = struct { both: bool = false, button: ?u32 = null, key: ?u32 = null, mods: []const Mod = &.{} };

pub const Motion = enum { desktop, on, off };

pub const Settings = struct {
    on: bool = true,
    triggers: []const Trigger = &.{.{ .both = true }},
    items: [8]Item = .{ .copy, .screenshot, .paste, .close, .cut, .mute, .undo, .launcher },
    drag_distance: u16 = 8,
    settle_ms: u16 = 60,
    hidden_apps: []const []const u8 = &.{},
    motion: Motion = .desktop,
    appear_ms: u16 = 100,
    fade_ms: u16 = 250,
    linger_ms: u16 = 120,

    pub const old_names = .{ .{ "distance", "drag_distance" }, .{ "off", "hidden_apps" } };
};

pub const reach = 150;
const dead = 30;

const file = "ring.zon";

pub fn save(a: std.mem.Allocator, io: std.Io, s: Settings) !void {
    return config.save(Settings, a, io, file, s);
}

pub fn load(a: std.mem.Allocator, io: std.Io) Settings {
    return config.load(Settings, a, io, file);
}

pub fn stillIn(text: []const u8) bool {
    var on = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len > 0 and line[0] == '[') {
            on = std.mem.eql(u8, line, "[KDE]");
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!on or !std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " "), "AnimationDurationFactor")) continue;
        return (std.fmt.parseFloat(f32, std.mem.trim(u8, line[eq + 1 ..], " ")) catch 1) == 0;
    }
    return false;
}

pub fn moves(a: std.mem.Allocator, io: std.Io, s: Settings) bool {
    if (s.motion != .desktop) return s.motion == .on;
    return desktopMoves(a, io);
}

pub fn desktopMoves(a: std.mem.Allocator, io: std.Io) bool {
    const path = std.fs.path.join(a, &.{ config.folder(a) catch return true, "kdeglobals" }) catch return true;
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20)) catch return true;
    return !stillIn(text);
}

pub fn far(a: [2]i32, b: [2]i32, d: i32) bool {
    const x = a[0] - b[0];
    const y = a[1] - b[1];
    return x * x + y * y > d * d;
}

pub fn pick(dx: i32, dy: i32) ?usize {
    if (!far(.{ dx, dy }, .{ 0, 0 }, dead)) return null;
    const angle = std.math.atan2(@as(f32, @floatFromInt(dx)), @as(f32, @floatFromInt(-dy)));
    const part = @round(angle / (std.math.pi / 4.0));
    return @intFromFloat(@mod(part, 8));
}

pub fn step(at: ?usize, dir: usize) usize {
    const a = at orelse return dir;
    return switch ((dir + 8 - a) % 8) {
        2 => (a + 1) % 8,
        6 => (a + 7) % 8,
        else => dir,
    };
}

const terminals = [_][]const u8{ "tamamo-term", "org.kde.konsole", "foot", "Alacritty", "kitty", "com.mitchellh.ghostty", "org.wezfurlong.wezterm", "org.gnome.Ptyxis", "org.gnome.Console", "org.gnome.Terminal" };

pub const Press = struct { key: u32, shift: bool = false };

pub fn pressFor(item: Item, app_id: []const u8) ?Press {
    const terminal = for (terminals) |t| {
        if (std.ascii.eqlIgnoreCase(t, app_id)) break true;
    } else false;
    return switch (item) {
        .copy => .{ .key = 46, .shift = terminal },
        .paste => .{ .key = 47, .shift = terminal },
        .cut => if (terminal) null else .{ .key = 45 },
        .undo => if (terminal) null else .{ .key = 44 },
        else => null,
    };
}

test "directions go clockwise from the top" {
    try std.testing.expectEqual(@as(?usize, null), pick(10, -10));
    try std.testing.expectEqual(@as(?usize, 0), pick(0, -60));
    try std.testing.expectEqual(@as(?usize, 1), pick(50, -50));
    try std.testing.expectEqual(@as(?usize, 2), pick(60, 5));
    try std.testing.expectEqual(@as(?usize, 4), pick(-3, 70));
    try std.testing.expectEqual(@as(?usize, 6), pick(-60, 0));
    try std.testing.expectEqual(@as(?usize, 7), pick(-50, -50));
}

test "terminals copy with shift" {
    try std.testing.expect(pressFor(.copy, "tamamo-term").?.shift);
    try std.testing.expect(!pressFor(.copy, "tamamo-edit").?.shift);
    try std.testing.expect(pressFor(.cut, "foot") == null);
}

test "arrows combine into diagonals" {
    try std.testing.expectEqual(@as(usize, 0), step(null, 0));
    try std.testing.expectEqual(@as(usize, 1), step(0, 2));
    try std.testing.expectEqual(@as(usize, 7), step(6, 0));
    try std.testing.expectEqual(@as(usize, 4), step(0, 4));
    try std.testing.expectEqual(@as(usize, 2), step(1, 2));
}

test "motion follows the desktop" {
    try std.testing.expect(stillIn("[General]\nx=1\n[KDE]\nAnimationDurationFactor=0\n"));
    try std.testing.expect(!stillIn("[KDE]\nAnimationDurationFactor=0.5\n"));
    try std.testing.expect(!stillIn("[Other]\nAnimationDurationFactor=0\n"));
}

test "settings written before the names changed keep every value" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\.{
        \\    .on = false,
        \\    .triggers = .{ .{ .both = true, .mods = .{} }, .{ .both = false, .button = 275, .mods = .{ .super } } },
        \\    .items = .{ .copy, .history, .paste, .move, .none, .mute, .undo, .launcher },
        \\    .distance = 21,
        \\    .settle_ms = 61,
        \\    .off = .{ "foot", "org.kde.krita" },
        \\    .motion = .on,
        \\    .appear_ms = 1,
        \\    .fade_ms = 2,
        \\    .linger_ms = 3,
        \\}
    ;
    const got = config.parse(Settings, a, text, .{});
    try t.expectEqual(config.State.renamed, got.state);
    const want: Settings = .{
        .on = false,
        .triggers = &.{ .{ .both = true }, .{ .button = 275, .mods = &.{.super} } },
        .items = .{ .copy, .clipboard, .paste, .move, .none, .mute, .undo, .launcher },
        .drag_distance = 21,
        .settle_ms = 61,
        .hidden_apps = &.{ "foot", "org.kde.krita" },
        .motion = .on,
        .appear_ms = 1,
        .fade_ms = 2,
        .linger_ms = 3,
    };
    try t.expectEqualDeep(want, got.value);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "ring.zon", .data = text });
    const name = try std.fs.path.join(a, &.{ try tmp.dir.realPathFileAlloc(t.io, ".", a), "ring.zon" });
    for (0..2) |_| try config.write(Settings, a, t.io, name, got.value);
    try t.expectEqualStrings(text, try tmp.dir.readFileAlloc(t.io, "ring.zon.old", a, .limited(4000)));
    try t.expectError(error.FileNotFound, tmp.dir.access(t.io, "ring.zon.old2", .{}));
    const again = config.read(Settings, a, t.io, name, .{});
    try t.expectEqual(config.State.ok, again.state);
    try t.expectEqualDeep(want, again.value);
}
