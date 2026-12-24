const std = @import("std");
const proc = @import("proc.zig");

pub const Reading = struct { busy: f32, mem_used: u64, mem_total: u64, temp: ?u32 };

const Utilization = extern struct { gpu: c_uint, memory: c_uint };
const Memory = extern struct { total: c_ulonglong, free: c_ulonglong, used: c_ulonglong };
const Nvml = struct {
    device: *anyopaque,
    utilization: *const fn (*anyopaque, *Utilization) callconv(.c) c_int,
    memory: *const fn (*anyopaque, *Memory) callconv(.c) c_int,
    temperature: *const fn (*anyopaque, c_uint, *c_uint) callconv(.c) c_int,
};

var nvml: ?Nvml = null;
var amd: ?[32]u8 = null;
var amd_len: usize = 0;

pub fn open() void {
    nvml = openNvml();
    if (nvml != null) return;
    var buf: [64]u8 = undefined;
    for (0..4) |i| {
        var name: [32]u8 = undefined;
        const base = std.fmt.bufPrint(&name, "/sys/class/drm/card{d}/device", .{i}) catch return;
        var path: [96]u8 = undefined;
        const p = std.fmt.bufPrint(&path, "{s}/gpu_busy_percent", .{base}) catch return;
        if (proc.read(p, &buf) == null) continue;
        amd = name;
        amd_len = base.len;
        return;
    }
}

fn openNvml() ?Nvml {
    const lib = std.c.dlopen("libnvidia-ml.so.1", .{ .NOW = true }) orelse return null;
    const start: *const fn () callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "nvmlInit_v2") orelse return null));
    const handle: *const fn (c_uint, *?*anyopaque) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "nvmlDeviceGetHandleByIndex_v2") orelse return null));
    if (start() != 0) return null;
    var device: ?*anyopaque = null;
    if (handle(0, &device) != 0) return null;
    return .{
        .device = device orelse return null,
        .utilization = @ptrCast(@alignCast(std.c.dlsym(lib, "nvmlDeviceGetUtilizationRates") orelse return null)),
        .memory = @ptrCast(@alignCast(std.c.dlsym(lib, "nvmlDeviceGetMemoryInfo") orelse return null)),
        .temperature = @ptrCast(@alignCast(std.c.dlsym(lib, "nvmlDeviceGetTemperature") orelse return null)),
    };
}

fn number(name: []const u8) ?u64 {
    const base = (amd orelse return null);
    var path: [96]u8 = undefined;
    var buf: [64]u8 = undefined;
    const p = std.fmt.bufPrint(&path, "{s}/{s}", .{ base[0..amd_len], name }) catch return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, proc.read(p, &buf) orelse return null, " \n"), 10) catch null;
}

pub fn read() ?Reading {
    if (nvml) |n| {
        var u: Utilization = undefined;
        var m: Memory = undefined;
        var t: c_uint = 0;
        if (n.utilization(n.device, &u) != 0 or n.memory(n.device, &m) != 0) return null;
        const has_temp = n.temperature(n.device, 0, &t) == 0;
        return .{ .busy = @as(f32, @floatFromInt(u.gpu)) / 100, .mem_used = m.used, .mem_total = m.total, .temp = if (has_temp) t else null };
    }
    const busy = number("gpu_busy_percent") orelse return null;
    return .{ .busy = @as(f32, @floatFromInt(busy)) / 100, .mem_used = number("mem_info_vram_used") orelse 0, .mem_total = number("mem_info_vram_total") orelse 0, .temp = null };
}
