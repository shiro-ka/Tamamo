const std = @import("std");
const wayland = @import("wayland");
const wl = wayland.client.wl;
const river = wayland.client.river;
const kde_input = @import("kde_input.zig");

const Device = struct {
    input: ?*river.InputDeviceV1 = null,
    lib: ?*river.LibinputDeviceV1 = null,
    name: std.ArrayList(u8) = .empty,
    applied: bool = false,
};

var gpa: std.mem.Allocator = undefined;
var io: std.Io = undefined;
var list: std.ArrayList(*Device) = .empty;

pub fn start(a: std.mem.Allocator, i: std.Io, inputs: *river.InputManagerV1, config: *river.LibinputConfigV1) void {
    gpa = a;
    io = i;
    inputs.setListener(?*anyopaque, onInputs, null);
    config.setListener(?*anyopaque, onConfig, null);
}

fn add() ?*Device {
    const d = gpa.create(Device) catch return null;
    d.* = .{};
    list.append(gpa, d) catch {
        gpa.destroy(d);
        return null;
    };
    return d;
}

fn prune(d: *Device) void {
    if (d.input != null or d.lib != null) return;
    const i = std.mem.indexOfScalar(*Device, list.items, d) orelse return;
    _ = list.swapRemove(i);
    d.name.deinit(gpa);
    gpa.destroy(d);
}

fn onInputs(_: *river.InputManagerV1, event: river.InputManagerV1.Event, _: ?*anyopaque) void {
    switch (event) {
        .input_device => |e| {
            const d = add() orelse return e.id.destroy();
            d.input = e.id;
            e.id.setListener(*Device, onInput, d);
        },
        else => {},
    }
}

fn onInput(obj: *river.InputDeviceV1, event: river.InputDeviceV1.Event, d: *Device) void {
    switch (event) {
        .name => |e| {
            d.name.clearRetainingCapacity();
            d.name.appendSlice(gpa, std.mem.span(e.name)) catch return;
            apply(d);
        },
        .removed => {
            obj.destroy();
            d.input = null;
            prune(d);
        },
        else => {},
    }
}

fn onConfig(_: *river.LibinputConfigV1, event: river.LibinputConfigV1.Event, _: ?*anyopaque) void {
    switch (event) {
        .libinput_device => |e| e.id.setListener(?*anyopaque, onLib, null),
        else => {},
    }
}

fn onLib(obj: *river.LibinputDeviceV1, event: river.LibinputDeviceV1.Event, _: ?*anyopaque) void {
    switch (event) {
        .input_device => |e| for (list.items) |d| if (d.input != null and d.input == e.device) {
            d.lib = obj;
            return apply(d);
        },
        .removed => {
            obj.destroy();
            for (list.items) |d| if (d.lib == obj) {
                d.lib = null;
                return prune(d);
            };
        },
        else => {},
    }
}

fn read() ?[]u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const own = if (std.c.getenv("XDG_CONFIG_HOME")) |p| if (p[0] == '/') p else null else null;
    const path = if (own) |x|
        std.fmt.bufPrint(&buf, "{s}/kcminputrc", .{std.mem.span(x)}) catch return null
    else if (std.c.getenv("HOME")) |h|
        std.fmt.bufPrint(&buf, "{s}/.config/kcminputrc", .{std.mem.span(h)}) catch return null
    else
        return null;
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch null;
}

fn apply(d: *Device) void {
    const lib = d.lib orelse return;
    if (d.applied or d.name.items.len == 0) return;
    d.applied = true;
    const text = read() orelse return;
    defer gpa.free(text);
    const c = kde_input.find(text, d.name.items);
    if (std.meta.eql(c, kde_input.Choice{})) return;
    std.log.info("{s}: KDE の設定に合わせます", .{d.name.items});
    if (c.left_handed) |v| watch(lib.setLeftHanded(if (v) .enabled else .disabled), "left_handed");
    if (c.natural_scroll) |v| watch(lib.setNaturalScroll(if (v) .enabled else .disabled), "natural_scroll");
    if (c.middle_emulation) |v| watch(lib.setMiddleEmulation(if (v) .enabled else .disabled), "middle_emulation");
    if (c.tap) |v| watch(lib.setTap(if (v) .enabled else .disabled), "tap");
    if (c.drag) |v| watch(lib.setDrag(if (v) .enabled else .disabled), "drag");
    if (c.dwt) |v| watch(lib.setDwt(if (v) .enabled else .disabled), "dwt");
    if (c.profile) |v| switch (v) {
        1 => watch(lib.setAccelProfile(.flat), "accel_profile"),
        2 => watch(lib.setAccelProfile(.adaptive), "accel_profile"),
        else => {},
    };
    if (c.speed) |v| {
        var speed = std.math.clamp(v, -1, 1);
        var array: wl.Array = .{ .size = @sizeOf(f64), .alloc = @sizeOf(f64), .data = &speed };
        watch(lib.setAccelSpeed(&array), "accel_speed");
    }
    if (c.scroll_method) |v| switch (v) {
        0 => watch(lib.setScrollMethod(.no_scroll), "scroll_method"),
        1 => watch(lib.setScrollMethod(.two_finger), "scroll_method"),
        2 => watch(lib.setScrollMethod(.edge), "scroll_method"),
        4 => watch(lib.setScrollMethod(.on_button_down), "scroll_method"),
        else => {},
    };
    if (c.scroll_button) |v| watch(lib.setScrollButton(v), "scroll_button");
    if (c.click_method) |v| switch (v) {
        0 => watch(lib.setClickMethod(.none), "click_method"),
        1 => watch(lib.setClickMethod(.button_areas), "click_method"),
        2 => watch(lib.setClickMethod(.clickfinger), "click_method"),
        else => {},
    };
    if (c.scroll_factor) |v| if (d.input) |input| if (v >= 0 and v <= 100) input.setScrollFactor(.fromDouble(v));
}

fn watch(result: anyerror!*river.LibinputResultV1, what: [*:0]const u8) void {
    const r = result catch return;
    r.setListener(?*const anyopaque, onResult, @ptrCast(what));
}

fn onResult(r: *river.LibinputResultV1, event: river.LibinputResultV1.Event, what: ?*const anyopaque) void {
    if (event != .success) std.log.warn("{s}: {s}", .{ @as([*:0]const u8, @ptrCast(what.?)), @tagName(event) });
    r.destroy();
}
