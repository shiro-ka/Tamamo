const std = @import("std");

const Message = extern struct { style: c_int, text: ?[*:0]const u8 };
const Response = extern struct { text: ?[*:0]u8 = null, code: c_int = 0 };
const Conv = extern struct {
    call: *const fn (c_int, [*]const *const Message, *?[*]Response, ?*anyopaque) callconv(.c) c_int,
    data: ?*anyopaque,
};

const success = 0;
const failed = 19;
const echo_off = 1;
const echo_on = 2;

fn answer(n: c_int, messages: [*]const *const Message, out: *?[*]Response, data: ?*anyopaque) callconv(.c) c_int {
    const secret: *const [:0]const u8 = @ptrCast(@alignCast(data.?));
    if (n <= 0) return failed;
    const count: usize = @intCast(n);
    const list: [*]Response = @ptrCast(@alignCast(std.c.calloc(count, @sizeOf(Response)) orelse return failed));
    for (0..count) |i| switch (messages[i].style) {
        echo_off => {
            const copy: [*]u8 = @ptrCast(std.c.malloc(secret.len + 1) orelse return drop(list, i, secret.len));
            @memcpy(copy[0..secret.len], secret.*);
            copy[secret.len] = 0;
            list[i].text = copy[0..secret.len :0].ptr;
        },
        echo_on => return drop(list, i, secret.len),
        else => {},
    };
    out.* = list;
    return success;
}

fn drop(list: [*]Response, n: usize, len: usize) c_int {
    for (list[0..n]) |r| if (r.text) |t| {
        std.crypto.secureZero(u8, t[0..len]);
        std.c.free(@ptrCast(t));
    };
    std.c.free(@ptrCast(list));
    return failed;
}

pub const Result = enum { ok, wrong, broken };

pub fn check(user: [*:0]const u8, secret: [:0]const u8) Result {
    const lib = std.c.dlopen("libpam.so.0", .{ .NOW = true }) orelse return .broken;
    const start: *const fn ([*:0]const u8, [*:0]const u8, *const Conv, *?*anyopaque) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "pam_start") orelse return .broken));
    const authenticate: *const fn (*anyopaque, c_int) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "pam_authenticate") orelse return .broken));
    const setcred: *const fn (*anyopaque, c_int) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "pam_setcred") orelse return .broken));
    const end: *const fn (*anyopaque, c_int) callconv(.c) c_int = @ptrCast(@alignCast(std.c.dlsym(lib, "pam_end") orelse return .broken));
    var text = secret;
    var handle: ?*anyopaque = null;
    if (start("tamamo-lock", user, &.{ .call = &answer, .data = @ptrCast(&text) }, &handle) != success) return .broken;
    const h = handle orelse return .broken;
    const rc = authenticate(h, 0);
    if (rc == success) _ = setcred(h, 0x8);
    _ = end(h, rc);
    return switch (rc) {
        success => .ok,
        7, 10, 11 => .wrong,
        else => .broken,
    };
}
