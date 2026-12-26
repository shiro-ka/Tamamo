const std = @import("std");
const shared = @import("tamamo_config");

pub const Side = enum { left, right, top, bottom };
pub const Screens = enum { all, primary };
pub const Indicator = enum { background, dot, line, none };
pub const ClockForm = enum { h24, h12, h12_ampm };
pub const ClockWay = enum { line, stack };
pub const ClockMark = enum { below, above };
pub const ClockDate = enum { none, day, weekday };

pub const Settings = struct {
    side: Side = .right,
    size: u16 = 48,
    icon_size: u16 = 24,
    tray_icon_size: u16 = 20,
    button_padding: u16 = 8,
    button_spacing: u16 = 4,
    button_radius: ?u16 = null,
    float: u16 = 0,
    radius: u16 = 0,
    background: ?[]const u8 = null,
    opacity: f32 = 1,
    accent: ?[]const u8 = null,
    indicator: Indicator = .background,
    launcher: bool = true,
    tray: bool = true,
    clock: bool = true,
    clock_form: ClockForm = .h24,
    clock_zero: bool = true,
    clock_way: ClockWay = .line,
    clock_mark: ClockMark = .below,
    clock_date: ClockDate = .none,
    clock_size: u16 = 13,
    arrange: bool = true,
    screens: Screens = .all,
    hover_delay_ms: u32 = 400,
    preview: bool = true,
    preview_size: u16 = 240,
    pins: ?[]const []const u8 = null,

    pub fn vertical(self: Settings) bool {
        return self.side == .left or self.side == .right;
    }
};

const file = "panel.zon";
pub const Watcher = shared.Watcher;

pub const Loaded = struct {
    arena: std.heap.ArenaAllocator,
    settings: Settings,

    pub fn deinit(self: *Loaded) void {
        self.arena.deinit();
    }
};

pub fn load(gpa: std.mem.Allocator, io: std.Io) Loaded {
    var out: Loaded = .{ .arena = .init(gpa), .settings = .{} };
    out.settings = shared.load(Settings, out.arena.allocator(), io, file);
    return out;
}

pub fn save(gpa: std.mem.Allocator, io: std.Io, s: Settings) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return shared.save(Settings, arena.allocator(), io, file, s);
}

pub fn watch(gpa: std.mem.Allocator, io: std.Io, wake: *const fn () void) ?*Watcher {
    return Watcher.start(gpa, io, &.{ file, "desktop.zon", "theme.zon" }, wake);
}

pub fn render(gpa: std.mem.Allocator, s: Settings) ?[]u8 {
    var w: std.Io.Writer.Allocating = .init(gpa);
    std.zon.stringify.serialize(s, .{ .emit_default_optional_fields = false }, &w.writer) catch {
        w.deinit();
        return null;
    };
    w.writer.writeByte('\n') catch {};
    return w.toOwnedSlice() catch null;
}

pub fn sameLook(gpa: std.mem.Allocator, a: Settings, b: Settings) bool {
    var x = a;
    var y = b;
    x.pins = null;
    y.pins = null;
    const ta = render(gpa, x) orelse return false;
    defer gpa.free(ta);
    const tb = render(gpa, y) orelse return false;
    defer gpa.free(tb);
    return std.mem.eql(u8, ta, tb);
}

pub fn color(text: ?[]const u8) ?[4]u8 {
    const t = text orelse return null;
    const hex = if (std.mem.startsWith(u8, t, "#")) t[1..] else t;
    if (hex.len != 6 and hex.len != 8) return null;
    var out: [4]u8 = .{ 0, 0, 0, 255 };
    var i: usize = 0;
    while (i * 2 < hex.len) : (i += 1) {
        out[i] = std.fmt.parseInt(u8, hex[i * 2 .. i * 2 + 2], 16) catch return null;
    }
    return out;
}

test "color" {
    try std.testing.expectEqual([4]u8{ 0x11, 0x22, 0x33, 255 }, color("#112233").?);
    try std.testing.expectEqual([4]u8{ 0x11, 0x22, 0x33, 0x80 }, color("11223380").?);
    try std.testing.expect(color("#12") == null);
}

test "render skips defaults" {
    const text = render(std.testing.allocator, .{ .side = .left, .size = 40 }).?;
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, ".side = .left") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "icon_size") == null);
}
