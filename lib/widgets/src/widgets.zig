const std = @import("std");
const config = @import("tamamo_config");

pub const Timer = struct {
    on: bool = false,
    x: f32 = 0.04,
    y: f32 = 0.94,
    minutes: u16 = 25,
    sound: bool = true,
};

pub const Clipboard = struct { on: bool = true, keep: u16 = 50, paste: bool = true };

pub const Windows = struct {
    radius: u16 = 7,
    border: u16 = 2,
    gap: u16 = 8,
    middle: Middle = .tabs,
    grab: bool = true,
    motion: Motion = .desktop,
    glide_ms: u16 = 150,
    crowd: Crowd = .care,

    pub const Middle = enum { tabs, swap };
    pub const Motion = enum { desktop, on, off };
    pub const Crowd = enum { care, biggest, tabs, same };

    pub fn most(border: u16) u16 {
        return @intFromFloat(@floor(@as(f32, @floatFromInt(border)) * 3.41 + 0.5));
    }

    pub fn corner(self: Windows) u16 {
        return @min(self.radius, most(self.border));
    }
};

pub const Idle = struct {
    lock: u16 = 15,
    screen_off: u16 = 15,
    sleep: u16 = 0,

    pub fn seconds(self: Idle) [3]u32 {
        const lock = @as(u32, self.lock) * 60;
        const off = @as(u32, self.screen_off) * 60;
        const sleep = @as(u32, self.sleep) * 60;
        return .{ lock, if (off > 0 and off == lock) off + 30 else off, if (sleep > 0 and (sleep == lock or sleep == off)) sleep + 60 else sleep };
    }
};

pub const Corner = enum { top_left, top_right, bottom_left, bottom_right };
pub const Notes = struct { show: bool = true, seconds: u16 = 6, corner: Corner = .top_right };

pub const Term = struct {
    right: Right = .menu,

    pub const Right = enum { menu, paste };
};

pub const Settings = struct {
    term: Term = .{},
    timer: Timer = .{},
    clipboard: Clipboard = .{},
    windows: Windows = .{},
    idle: Idle = .{},
    notes: Notes = .{},
};

const file = "widgets.zon";

pub fn load(a: std.mem.Allocator, io: std.Io) Settings {
    return config.load(Settings, a, io, file);
}

pub fn save(a: std.mem.Allocator, io: std.Io, s: Settings) !void {
    return config.save(Settings, a, io, file, s);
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
    try std.testing.expectEqual([3]u32{ 0, 300, 0 }, (Idle{ .lock = 0, .screen_off = 5 }).seconds());
    try std.testing.expectEqual([3]u32{ 600, 300, 660 }, (Idle{ .lock = 10, .screen_off = 5, .sleep = 10 }).seconds());
}
