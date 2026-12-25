const std = @import("std");
const run = @import("run.zig");

pub const Screen = struct {
    name: []const u8,
    on: bool = true,
    x: i32 = 0,
    y: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
    hz: f64 = 0,
    scale: f64 = 1,
    turn: u2 = 0,
    vrr: bool = false,
};

fn small(v: std.json.Value) i32 {
    return std.math.cast(i32, run.int(v)) orelse 0;
}

fn readMode(s: *Screen, mode: std.json.Value) void {
    const cvt = run.get(mode, "cvt");
    const total = run.num(run.get(cvt, "htotal")) * run.num(run.get(cvt, "vtotal"));
    if (total > 0) {
        s.width = small(run.get(cvt, "hdisplay"));
        s.height = small(run.get(cvt, "vdisplay"));
        s.hz = run.num(run.get(cvt, "clock")) * 1000 / total;
        return;
    }
    const basic = if (run.get(mode, "basic") == .object) run.get(mode, "basic") else mode;
    s.width = small(run.get(basic, "width"));
    s.height = small(run.get(basic, "height"));
    s.hz = run.num(run.get(basic, "refreshRate")) / 1000;
}

pub fn find(a: std.mem.Allocator, text: []const u8, names: []const []const u8) ![]Screen {
    const all = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    var outputs: []const std.json.Value = &.{};
    var setups: []const std.json.Value = &.{};
    for (run.list(all)) |part| {
        const name = run.str(run.get(part, "name"));
        if (std.mem.eql(u8, name, "outputs")) outputs = run.list(run.get(part, "data"));
        if (std.mem.eql(u8, name, "setups")) setups = run.list(run.get(part, "data"));
    }
    next: for (setups) |setup| {
        if (run.yes(run.get(setup, "lidClosed"))) continue;
        const wanted = run.list(run.get(setup, "outputs"));
        if (wanted.len != names.len) continue;
        const out = try a.alloc(Screen, wanted.len);
        for (wanted, out) |w, *s| {
            const i = std.math.cast(usize, run.int(run.get(w, "outputIndex"))) orelse continue :next;
            if (i >= outputs.len) continue :next;
            const o = outputs[i];
            s.* = .{
                .name = run.str(run.get(o, "connectorName")),
                .on = run.yes(run.get(w, "enabled")),
                .x = small(run.get(run.get(w, "position"), "x")),
                .y = small(run.get(run.get(w, "position"), "y")),
                .scale = run.num(run.get(o, "scale")),
                .vrr = std.mem.eql(u8, run.str(run.get(o, "vrrPolicy")), "Always"),
            };
            if (s.scale < 0.5) s.scale = 1;
            const turn = run.str(run.get(o, "transform"));
            for ([_][]const u8{ "Normal", "Rotated90", "Rotated180", "Rotated270" }, 0..) |t, k| if (std.mem.eql(u8, t, turn)) {
                s.turn = @intCast(k);
            };
            readMode(s, run.get(o, "mode"));
            for (names) |n| {
                if (std.mem.eql(u8, n, s.name)) break;
            } else continue :next;
        }
        for (out, 0..) |s, i| for (out[0..i]) |t| if (std.mem.eql(u8, s.name, t.name)) continue :next;
        return out;
    }
    return &.{};
}

const sample =
    \\[{"name":"outputs","data":[
    \\{"connectorName":"eDP-1","mode":{"cvt":{"clock":317250,"hdisplay":1920,"htotal":2080,"vdisplay":1200,"vtotal":1271},"flags":1},"scale":1,"transform":"Normal","vrrPolicy":"Never"},
    \\{"connectorName":"DP-2","mode":{"cvt":{"clock":389880,"hdisplay":1920,"htotal":2080,"vdisplay":1080,"vtotal":1136},"flags":0},"scale":1.25,"transform":"Rotated90","vrrPolicy":"Always"},
    \\{"connectorName":"HDMI-A-1","mode":{"width":2560,"height":1440,"refreshRate":59951},"scale":1,"transform":"Normal"}]},
    \\{"name":"setups","data":[
    \\{"lidClosed":true,"outputs":[{"enabled":false,"outputIndex":0,"position":{"x":0,"y":0}},{"enabled":true,"outputIndex":1,"position":{"x":0,"y":0}}]},
    \\{"lidClosed":false,"outputs":[{"enabled":true,"outputIndex":0,"position":{"x":0,"y":0}},{"enabled":true,"outputIndex":1,"position":{"x":1920,"y":120}}]},
    \\{"lidClosed":false,"outputs":[{"enabled":true,"outputIndex":2,"position":{"x":0,"y":0}}]}]}]
;

test "the layout for the screens that are connected" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const two = try find(arena.allocator(), sample, &.{ "DP-2", "eDP-1" });
    try t.expectEqual(@as(usize, 2), two.len);
    try t.expectApproxEqAbs(@as(f64, 120.003), two[0].hz, 0.001);
    try t.expectApproxEqAbs(@as(f64, 165.002), two[1].hz, 0.005);
    try t.expectEqual(@as(i32, 1920), two[1].x);
    try t.expectEqual(@as(i32, 120), two[1].y);
    try t.expectEqual(@as(f64, 1.25), two[1].scale);
    try t.expectEqual(@as(u2, 1), two[1].turn);
    try t.expect(two[1].vrr and two[1].on and !two[0].vrr);
    const one = try find(arena.allocator(), sample, &.{"HDMI-A-1"});
    try t.expectApproxEqAbs(@as(f64, 59.951), one[0].hz, 0.001);
    for ([_][]const []const u8{ &.{"eDP-1"}, &.{ "eDP-1", "HDMI-A-1" }, &.{} }) |names| try t.expectEqual(@as(usize, 0), (try find(arena.allocator(), sample, names)).len);
    for ([_][]const u8{ "[]", "{}", "[{\"name\":\"setups\",\"data\":[{\"outputs\":[{\"outputIndex\":9}]}]}]" }) |bad| try t.expectEqual(@as(usize, 0), (try find(arena.allocator(), bad, &.{"eDP-1"})).len);
}
