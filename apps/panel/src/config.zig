const std = @import("std");

pub const Side = enum { left, right, top, bottom };
pub const Screens = enum { all, primary };
pub const Indicator = enum { background, dot, line, none };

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
    screens: Screens = .all,
    hover_delay_ms: u32 = 400,
    preview: bool = true,
    preview_size: u16 = 240,
    pins: ?[]const []const u8 = null,

    pub fn vertical(self: Settings) bool {
        return self.side == .left or self.side == .right;
    }
};

pub const Loaded = struct {
    arena: std.heap.ArenaAllocator,
    settings: Settings,
    source: []const u8,

    pub fn deinit(self: *Loaded) void {
        self.arena.deinit();
    }
};

pub fn path(buf: []u8, home: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}/.config/tamamo/panel.zon", .{home}) catch "";
}

pub fn readSource(arena: std.mem.Allocator, io: std.Io, home: []const u8) ?[:0]const u8 {
    var buf: [512]u8 = undefined;
    return std.Io.Dir.cwd().readFileAllocOptions(io, path(&buf, home), arena, .limited(1 << 16), .of(u8), 0) catch null;
}

pub fn load(gpa: std.mem.Allocator, io: std.Io, home: []const u8) Loaded {
    var out: Loaded = .{ .arena = .init(gpa), .settings = .{}, .source = "" };
    const arena = out.arena.allocator();
    const source = readSource(arena, io, home) orelse return out;
    out.source = source;
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    out.settings = std.zon.parse.fromSlice(Settings, .{
        .gpa = gpa,
        .arena = arena,
        .source = source,
        .diagnostics = &diagnostics,
    }) catch |err| {
        var buf: [512]u8 = undefined;
        if (err == error.ParseZon) diagnostics.log(path(&buf, home));
        return out;
    };
    return out;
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

pub fn save(gpa: std.mem.Allocator, io: std.Io, home: []const u8, s: Settings) ?[]u8 {
    const text = render(gpa, s) orelse return null;
    var buf: [512]u8 = undefined;
    const p = path(&buf, home);
    std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(p) orelse return text) catch {};
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = text }) catch {};
    return text;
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

pub fn watched(arena: std.mem.Allocator, io: std.Io, home: []const u8) []const u8 {
    const panel = readSource(arena, io, home) orelse "";
    const other = std.fs.path.join(arena, &.{ home, ".config/tamamo/widgets.zon" }) catch return panel;
    const text = std.Io.Dir.cwd().readFileAlloc(io, other, arena, .limited(1 << 16)) catch return panel;
    return std.mem.concat(arena, u8, &.{ panel, "\x00", text }) catch panel;
}

pub const Watcher = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    last: []u8,
    changed: std.atomic.Value(bool) = .init(false),
    wake: *const fn () void,

    pub fn start(gpa: std.mem.Allocator, io: std.Io, home: []const u8, current: []const u8, wake: *const fn () void) ?*Watcher {
        const self = gpa.create(Watcher) catch return null;
        self.* = .{ .gpa = gpa, .io = io, .home = home, .last = gpa.dupe(u8, current) catch return null, .wake = wake };
        const t = std.Thread.spawn(.{}, run, .{self}) catch return null;
        t.detach();
        return self;
    }

    pub fn take(self: *Watcher) bool {
        return self.changed.swap(false, .acq_rel);
    }

    fn run(self: *Watcher) void {
        while (true) {
            self.io.sleep(.fromMilliseconds(700), .awake) catch {};
            var arena_state: std.heap.ArenaAllocator = .init(self.gpa);
            defer arena_state.deinit();
            const now = watched(arena_state.allocator(), self.io, self.home);
            if (std.mem.eql(u8, now, self.last)) continue;
            const copy = self.gpa.dupe(u8, now) catch continue;
            self.gpa.free(self.last);
            self.last = copy;
            self.changed.store(true, .release);
            self.wake();
        }
    }
};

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
