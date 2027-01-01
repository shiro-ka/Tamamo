const std = @import("std");
const shared = @import("tamamo_config");
pub const plates = @import("plates.zig");

pub const Side = enum { left, right, top, bottom };
pub const Screens = enum { all, primary };
pub const Indicator = enum { diamond, background, dot, line, none };
pub const AppsFrom = enum { start, middle };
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
    float: u16 = 8,
    radius: u16 = 10,
    plate_gap: u16 = 8,
    apps_from: AppsFrom = .middle,
    background: ?[]const u8 = null,
    opacity: f32 = 0.45,
    accent: ?[]const u8 = null,
    indicator: Indicator = .diamond,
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
    panels: ?[]const plates.Plate = null,

    pub fn vertical(self: Settings) bool {
        return self.side == .left or self.side == .right;
    }

    pub fn arrangement(self: Settings, out: *plates.Set) void {
        out.n = 0;
        if (self.panels) |all| {
            for (all) |p| out.add(p);
            return;
        }
        if (self.launcher) out.add(.{ .parts = &.{.{ .part = .launcher }} });
        out.add(.{ .parts = &.{.{ .part = .apps, .fill = true }}, .fill = true });
        if (self.tray) out.add(.{ .parts = &.{.{ .part = .tray }} });
        if (self.arrange) out.add(.{ .parts = &.{ .{ .part = .arrange, .length = 0.5 }, .{ .part = .notes, .length = 0.5 } } }) else out.add(.{ .parts = &.{.{ .part = .notes, .length = 0.5 }}, .length = 0.5 });
        const clock = self.least().get(.clock);
        if (self.clock) out.add(.{ .parts = &.{.{ .part = .clock, .length = clock }}, .length = plates.fits(@max(1, clock)) });
    }

    pub fn least(self: Settings) plates.Least {
        var out: plates.Least = .{};
        const em = @as(f32, @floatFromInt(self.clock_size)) / 0.783;
        const upright = self.vertical();
        const half = self.clock_form == .h12_ampm;
        const small: f32 = switch (self.clock_date) {
            .none => 0,
            .day => 1,
            .weekday => 2,
        };
        if (upright) {
            const lines = (if (self.clock_way == .stack) @as(f32, 2) else 1) + 0.7 * (small + @as(f32, if (half) 1 else 0));
            out.of.set(.clock, self.halves(em * 1.25 * lines));
            out.of.set(.date, self.halves(em * 0.85));
        } else {
            const wide = 5 + @as(f32, if (half) 2 else 0) + small * 3;
            out.of.set(.clock, self.halves(em * 0.58 * wide + 12));
            out.of.set(.date, self.halves(em * 0.58 * 5 + 12));
        }
        return out;
    }

    fn halves(self: Settings, px: f32) f32 {
        return @max(0.5, @ceil(px / @as(f32, @floatFromInt(@max(1, self.size))) * 2 - 0.1) / 2);
    }

    pub fn units(self: Settings, px: i32) f32 {
        return @as(f32, @floatFromInt(@max(1, px - 2 * @as(i32, self.float)))) / @as(f32, @floatFromInt(@max(1, self.size)));
    }

    pub fn gap(self: Settings) f32 {
        return @as(f32, @floatFromInt(self.plate_gap)) / @as(f32, @floatFromInt(@max(1, self.size)));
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
    return Watcher.start(gpa, io, &.{ file, "desktop.zon", "theme.zon", "screens.zon" }, wake);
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
    try std.testing.expect(std.mem.find(u8, text, ".side = .left") != null);
    try std.testing.expect(std.mem.find(u8, text, "icon_size") == null);
}

test "an older file keeps its parts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const got = shared.parse(Settings, arena.allocator(), ".{ .side = .left, .tray = false, .arrange = false, .float = 4, .pins = .{ \"a\" } }", .{});
    try std.testing.expectEqual(shared.State.ok, got.state);
    var out: plates.Set = .{};
    got.value.arrangement(&out);
    try std.testing.expectEqual(4, out.n);
    try std.testing.expectEqual(plates.Part.launcher, out.all()[0].parts[0].part);
    try std.testing.expect(out.all()[1].fill and out.all()[1].parts[0].part == .apps);
    try std.testing.expectEqual(plates.Part.notes, out.all()[2].parts[0].part);
    try std.testing.expectEqual(plates.Part.clock, out.all()[3].parts[0].part);
    try std.testing.expectEqual(4, got.value.float);
}

test "panels survive writing and reading" {
    const a = std.testing.allocator;
    const want: Settings = .{ .panels = &.{ .{ .parts = &.{ .{ .part = .apps, .length = 4 }, .{ .part = .space, .fill = true } }, .length = 6 }, .{ .fill = true } } };
    const text = render(a, want).?;
    defer a.free(text);
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const got = shared.parse(Settings, arena.allocator(), try arena.allocator().dupeSentinel(u8, text, 0), .{});
    try std.testing.expectEqual(shared.State.ok, got.state);
    const p = got.value.panels.?;
    try std.testing.expectEqual(2, p.len);
    try std.testing.expectEqual(0, p[1].parts.len);
    try std.testing.expect(p[1].fill and p[0].parts[1].fill and p[0].parts[0].length == 4);
    try std.testing.expect(sameLook(a, want, got.value));
}

test "what the clock needs" {
    try std.testing.expectEqual(0.5, (Settings{}).least().get(.clock));
    try std.testing.expectEqual(1, (Settings{ .clock_way = .stack }).least().get(.clock));
    try std.testing.expect((Settings{ .side = .bottom }).least().get(.clock) > 1);
}

test {
    _ = plates;
}
