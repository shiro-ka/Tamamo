const std = @import("std");
const proc = @import("proc.zig");

pub const Other = union(enum) { asleep, idle, busy: f32 };
pub const Reading = struct { busy: f32, mem_used: u64, mem_total: u64, temp: ?u32, other: ?Other = null };

const Utilization = extern struct { gpu: c_uint, memory: c_uint };
const Memory = extern struct { version: c_uint = @sizeOf(Memory) | 2 << 24, total: u64 = 0, reserved: u64 = 0, free: u64 = 0, used: u64 = 0 };
const nvidia_id = "0x10de";
const idle_memory = 64 << 20;
const quiet_seconds = 30;

const Nvml = struct {
    start: *const fn () callconv(.c) c_int,
    stop: *const fn () callconv(.c) c_int,
    handle: *const fn (c_uint, *?*anyopaque) callconv(.c) c_int,
    utilization: *const fn (*anyopaque, *Utilization) callconv(.c) c_int,
    memory: *const fn (*anyopaque, *Memory) callconv(.c) c_int,
    temperature: *const fn (*anyopaque, c_uint, *c_uint) callconv(.c) c_int,
};

const Card = struct { number: u8, nvidia: bool, main: bool };

var nvml: ?Nvml = null;
var device: ?*anyopaque = null;
var main_card: ?Card = null;
var side_card: ?Card = null;
var next_look: u64 = 0;
var last_side: Other = .idle;

fn field(card: u8, name: []const u8, buf: []u8) ?[]const u8 {
    var path: [96]u8 = undefined;
    const p = std.fmt.bufPrint(&path, "/sys/class/drm/card{d}/device/{s}", .{ card, name }) catch return null;
    return std.mem.trim(u8, proc.read(p, buf) orelse return null, " \n");
}

fn number(card: u8, name: []const u8) ?u64 {
    var buf: [64]u8 = undefined;
    return std.fmt.parseInt(u64, field(card, name, &buf) orelse return null, 10) catch null;
}

fn choose(cards: []const Card) struct { ?Card, ?Card } {
    if (cards.len == 0) return .{ null, null };
    const first = for (cards, 0..) |c, i| {
        if (c.main) break i;
    } else 0;
    const second: ?Card = for (cards, 0..) |c, i| {
        if (i != first and c.nvidia) break c;
    } else null;
    return .{ cards[first], second };
}

pub fn open() void {
    var cards: [8]Card = undefined;
    var n: usize = 0;
    for (0..cards.len) |i| {
        var buf: [64]u8 = undefined;
        const vendor = field(@intCast(i), "vendor", &buf) orelse continue;
        const nvidia = std.mem.eql(u8, vendor, nvidia_id);
        if (!nvidia and number(@intCast(i), "gpu_busy_percent") == null) continue;
        cards[n] = .{ .number = @intCast(i), .nvidia = nvidia, .main = number(@intCast(i), "boot_vga") == 1 };
        n += 1;
    }
    main_card, side_card = choose(cards[0..n]);
    const any = (if (main_card) |c| c.nvidia else false) or side_card != null;
    if (any) nvml = load();
}

fn load() ?Nvml {
    const lib = std.c.dlopen("libnvidia-ml.so.1", .{ .NOW = true }) orelse return null;
    var out: Nvml = undefined;
    inline for (.{
        .{ "start", "nvmlInit_v2" },
        .{ "stop", "nvmlShutdown" },
        .{ "handle", "nvmlDeviceGetHandleByIndex_v2" },
        .{ "utilization", "nvmlDeviceGetUtilizationRates" },
        .{ "memory", "nvmlDeviceGetMemoryInfo_v2" },
        .{ "temperature", "nvmlDeviceGetTemperature" },
    }) |t| @field(out, t[0]) = @ptrCast(@alignCast(std.c.dlsym(lib, t[1]) orelse return null));
    return out;
}

fn release() void {
    if (device == null) return;
    _ = nvml.?.stop();
    device = null;
}

fn askNvidia() ?Reading {
    const n = nvml orelse return null;
    if (device == null) {
        if (n.start() != 0) return null;
        if (n.handle(0, &device) != 0 or device == null) {
            _ = n.stop();
            device = null;
            return null;
        }
    }
    var u: Utilization = undefined;
    var m: Memory = .{};
    var t: c_uint = 0;
    if (n.utilization(device.?, &u) != 0 or n.memory(device.?, &m) != 0) return null;
    const has_temp = n.temperature(device.?, 0, &t) == 0;
    return .{ .busy = @as(f32, @floatFromInt(u.gpu)) / 100, .mem_used = m.used, .mem_total = m.total, .temp = if (has_temp) t else null };
}

fn lookAside(card: Card, now: u64) Other {
    var buf: [32]u8 = undefined;
    const status = field(card.number, "power/runtime_status", &buf) orelse "";
    if (std.mem.eql(u8, status, "suspended")) {
        release();
        next_look = 0;
        return .asleep;
    }
    if (now < next_look) return last_side;
    const r = askNvidia() orelse {
        release();
        next_look = now + quiet_seconds;
        return .idle;
    };
    last_side = if (r.busy > 0.03 or r.mem_used > idle_memory) .{ .busy = r.busy } else .idle;
    if (last_side == .idle) {
        release();
        next_look = now + quiet_seconds;
    }
    return last_side;
}

pub fn read(now: u64) ?Reading {
    const card = main_card orelse return null;
    var out: Reading = if (card.nvidia) askNvidia() orelse return null else .{
        .busy = @as(f32, @floatFromInt(number(card.number, "gpu_busy_percent") orelse return null)) / 100,
        .mem_used = number(card.number, "mem_info_vram_used") orelse 0,
        .mem_total = number(card.number, "mem_info_vram_total") orelse 0,
        .temp = null,
    };
    if (side_card) |c| out.other = lookAside(c, now);
    return out;
}

test "the card that draws the screen comes first" {
    const t = std.testing;
    const amd: Card = .{ .number = 1, .nvidia = false, .main = true };
    const nv: Card = .{ .number = 0, .nvidia = true, .main = false };
    const both = choose(&.{ nv, amd });
    try t.expectEqual(@as(u8, 1), both[0].?.number);
    try t.expectEqual(@as(u8, 0), both[1].?.number);
    const only = choose(&.{.{ .number = 0, .nvidia = true, .main = false }});
    try t.expect(only[0].?.nvidia and only[1] == null);
    const direct = choose(&.{ .{ .number = 0, .nvidia = true, .main = true }, .{ .number = 1, .nvidia = false, .main = false } });
    try t.expect(direct[0].?.nvidia and direct[1] == null);
    try t.expect(choose(&.{})[0] == null);
}
