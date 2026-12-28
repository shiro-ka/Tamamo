const std = @import("std");

pub const Part = enum { launcher, apps, tray, arrange, notes, clock, date, space };
pub const Item = struct { part: Part, length: f32 = 1, fill: bool = false };
pub const Plate = struct { parts: []const Item = &.{}, length: f32 = 1, fill: bool = false };

pub const most_plates = 32;
pub const most_parts = 16;
pub const stops = [_]f32{ 0.5, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
pub const slack = 0.001;

pub const Least = struct {
    of: std.EnumArray(Part, f32) = .init(.{ .launcher = 1, .apps = 1, .tray = 0.5, .arrange = 0.5, .notes = 0.5, .clock = 0.5, .date = 0.5, .space = 0.5 }),

    pub fn get(self: Least, part: Part) f32 {
        return self.of.get(part);
    }
};

pub fn fits(length: f32) f32 {
    for (stops) |s| if (s >= length - slack) return s;
    return stops[stops.len - 1];
}

pub const Box = struct { at: f32 = 0, length: f32 = 0 };
pub const Spread = struct { at: f32 = 0, length: f32 = 0, n: usize = 0, parts: [most_parts]Box = @splat(.{}) };
pub const Layout = struct {
    n: usize = 0,
    plates: [most_plates]Spread = @splat(.{}),
};

const Slot = struct { length: f32, fill: bool, least: f32 };

fn share(slots: []const Slot, room: f32, out: []f32) void {
    var free = room;
    var filled: [most_plates]bool = @splat(false);
    for (slots, out, 0..) |s, *o, i| {
        filled[i] = s.fill;
        if (s.fill) continue;
        o.* = s.length;
        free -= s.length;
    }
    while (true) {
        var sum: f32 = 0;
        for (slots, 0..) |s, i| if (filled[i]) {
            sum += @max(1, s.length);
        };
        if (sum == 0) return;
        const all = free;
        var short = false;
        for (slots, 0..) |s, i| if (filled[i]) {
            if (all * @max(1, s.length) / sum >= s.least - 0.0001) continue;
            out[i] = s.least;
            free -= s.least;
            filled[i] = false;
            short = true;
        };
        if (short) continue;
        for (slots, 0..) |s, i| if (filled[i]) {
            out[i] = free * @max(1, s.length) / sum;
        };
        return;
    }
}

fn itemLength(it: Item, least: Least) f32 {
    const low = least.get(it.part);
    return if (it.fill) low else @max(low, it.length);
}

pub fn inner(parts: []const Item, least: Least) f32 {
    var sum: f32 = 0;
    for (parts) |it| sum += itemLength(it, least);
    return sum;
}

pub fn need(plate: Plate, least: Least) f32 {
    return if (plate.parts.len == 0) least.get(.space) else inner(plate.parts, least);
}

pub fn taken(plate: Plate, least: Least) f32 {
    const low = need(plate, least);
    return if (plate.fill) low else @max(low, plate.length);
}

pub fn spare(plates: []const Plate, total: f32, gap: f32, least: Least) f32 {
    var left = total - gap * (@as(f32, @floatFromInt(plates.len)) - 1);
    for (plates) |p| left -= taken(p, least);
    return left;
}

pub fn lay(plates: []const Plate, total: f32, gap: f32, least: Least) Layout {
    var out: Layout = .{ .n = @min(plates.len, most_plates) };
    if (out.n == 0) return out;
    var slots: [most_plates]Slot = undefined;
    var lengths: [most_plates]f32 = undefined;
    for (plates[0..out.n], slots[0..out.n]) |p, *s| s.* = .{ .length = if (p.fill) p.length else taken(p, least), .fill = p.fill, .least = need(p, least) };
    share(slots[0..out.n], total - gap * @as(f32, @floatFromInt(out.n - 1)), lengths[0..out.n]);
    var at: f32 = 0;
    for (plates[0..out.n], out.plates[0..out.n], lengths[0..out.n]) |p, *o, length| {
        o.* = .{ .at = at, .length = length, .n = @min(p.parts.len, most_parts) };
        at += length + gap;
        const parts = p.parts[0..o.n];
        var any = false;
        for (parts, slots[0..o.n]) |it, *s| {
            s.* = .{ .length = if (it.fill) it.length else itemLength(it, least), .fill = it.fill, .least = least.get(it.part) };
            any = any or it.fill;
        }
        var inside: [most_plates]f32 = undefined;
        share(slots[0..o.n], length, inside[0..o.n]);
        var x: f32 = if (any) 0 else @max(0, (length - inner(parts, least)) / 2);
        for (o.parts[0..o.n], inside[0..o.n]) |*b, l| {
            b.* = .{ .at = x, .length = l };
            x += l;
        }
    }
    return out;
}

fn sane(length: f32) f32 {
    return if (length >= 0) @min(length, 100) else 1;
}

pub const Set = struct {
    items: [most_plates][most_parts]Item = undefined,
    plates: [most_plates]Plate = undefined,
    n: usize = 0,

    pub fn add(self: *Set, plate: Plate) void {
        if (self.n == most_plates) return;
        const n = @min(plate.parts.len, most_parts);
        for (self.items[self.n][0..n], plate.parts[0..n]) |*to, from| to.* = .{ .part = from.part, .length = sane(from.length), .fill = from.fill };
        self.plates[self.n] = .{ .parts = self.items[self.n][0..n], .length = sane(plate.length), .fill = plate.fill };
        self.n += 1;
    }

    pub fn all(self: *const Set) []const Plate {
        return self.plates[0..self.n];
    }

    pub fn widen(self: *Set, part: Part, length: f32) void {
        for (0..self.n) |i| for (0..self.plates[i].parts.len) |j| {
            const it = &self.items[i][j];
            if (it.part != part or it.fill or it.length >= length) continue;
            self.plates[i].length += length - it.length;
            it.length = length;
        };
    }

    pub fn without(self: *Set, part: Part) void {
        for (0..self.n) |i| {
            var n: usize = 0;
            for (self.plates[i].parts) |it| if (it.part != part) {
                self.items[i][n] = it;
                n += 1;
            };
            self.plates[i].parts = self.items[i][0..n];
        }
    }

    pub fn shorten(self: *Set, total: f32, gap: f32, least: Least) void {
        for (0..self.n) |i| for (0..self.plates[i].parts.len) |j| {
            const it = &self.items[i][j];
            if (it.fill or (it.part != .apps and it.part != .space and it.part != .tray)) continue;
            const over = -spare(self.all(), total, gap, least);
            if (over <= slack) return;
            const less = @min(@ceil(over), @max(0, it.length - least.get(it.part)));
            it.length -= less;
            self.plates[i].length = @max(need(self.plates[i], least), self.plates[i].length - less);
        };
        for (self.plates[0..self.n]) |*p| {
            const over = -spare(self.all(), total, gap, least);
            if (over <= slack) return;
            if (!p.fill) p.length = @max(need(p.*, least), p.length - over);
        }
    }
};

const t = std.testing;

fn plain() Least {
    var l: Least = .{};
    l.of.set(.arrange, 1);
    return l;
}

fn expectLay(plates: []const Plate, total: f32, want: []const [2]f32, parts: []const [2]f32) !void {
    const got = lay(plates, total, 1.0 / 6.0, plain());
    try t.expectEqual(want.len, got.n);
    var k: usize = 0;
    for (got.plates[0..got.n], want) |p, w| {
        try t.expectApproxEqAbs(w[0], p.at, 0.001);
        try t.expectApproxEqAbs(w[1], p.length, 0.001);
        for (p.parts[0..p.n]) |b| {
            try t.expectApproxEqAbs(parts[k][0], b.at, 0.001);
            try t.expectApproxEqAbs(parts[k][1], b.length, 0.001);
            k += 1;
        }
    }
    try t.expectEqual(parts.len, k);
}

const samples = @import("samples.zig");

test "the same places as the drawn sample" {
    for (samples.all) |s| try expectLay(s.plates, s.total, s.want, s.parts);
}

test "a short middle stays in the middle" {
    const got = lay(&.{.{ .parts = &.{.{ .part = .clock, .length = 0.5 }}, .length = 1 }}, 20, 0, .{});
    try t.expectApproxEqAbs(0.25, got.plates[0].parts[0].at, 0.001);
}

test "too short for its own parts" {
    var least: Least = .{};
    least.of.set(.clock, 1.5);
    const got = lay(&.{.{ .parts = &.{.{ .part = .clock, .length = 0.5 }}, .length = 0.5 }}, 20, 0, least);
    try t.expectApproxEqAbs(1.5, got.plates[0].length, 0.001);
}

test "a screen that is too short" {
    var s: Set = .{};
    s.add(.{ .parts = &.{ .{ .part = .apps, .length = 10 }, .{ .part = .clock, .length = 0.5 } }, .length = 10 });
    s.add(.{ .parts = &.{.{ .part = .launcher }}, .length = 8 });
    s.shorten(12, 0, .{});
    try t.expect(spare(s.all(), 12, 0, .{}) >= -slack);
    s.shorten(4, 0, .{});
    try t.expect(spare(s.all(), 4, 0, .{}) >= -slack);
}
