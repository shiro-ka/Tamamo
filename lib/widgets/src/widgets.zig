const std = @import("std");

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

pub const Settings = struct {
    timer: Timer = .{},
    clipboard: Clipboard = .{},
    windows: Windows = .{},
    idle: Idle = .{},
    notes: Notes = .{},
};

pub fn pathOf(a: std.mem.Allocator, home: []const u8) ![]const u8 {
    return std.fs.path.join(a, &.{ home, ".config/tamamo/widgets.zon" });
}

pub fn read(a: std.mem.Allocator, io: std.Io, home: []const u8) ?[:0]const u8 {
    const path = pathOf(a, home) catch return null;
    return std.Io.Dir.cwd().readFileAllocOptions(io, path, a, .limited(1 << 16), .of(u8), 0) catch null;
}

pub fn load(a: std.mem.Allocator, io: std.Io, home: []const u8) Settings {
    const text = read(a, io, home) orelse return .{};
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(Settings, .{ .gpa = a, .arena = a, .source = text, .diagnostics = &diagnostics, .ignore_unknown_fields = true }) catch .{};
}

pub fn save(a: std.mem.Allocator, io: std.Io, home: []const u8, s: Settings) !void {
    var out: std.Io.Writer.Allocating = .init(a);
    try std.zon.stringify.serialize(s, .{ .emit_default_optional_fields = false }, &out.writer);
    try out.writer.writeByte('\n');
    const path = try pathOf(a, home);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, std.fs.path.dirname(path).?);
    var file = try cwd.createFileAtomic(io, path, .{ .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, out.written());
    try file.replace(io);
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
