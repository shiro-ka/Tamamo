const std = @import("std");
const config = @import("tamamo_panel");
const plates = config.plates;
const Item = plates.Item;
const Part = plates.Part;

pub const Room = struct { total: f32, gap: f32, least: plates.Least };
pub const Plate = struct {
    parts: [plates.most_parts]Item = undefined,
    n: usize = 0,
    length: f32 = 1,
    fill: bool = false,

    pub fn blank(self: *const Plate) bool {
        return self.n == 0;
    }

    fn insert(self: *Plate, at: usize, it: Item) void {
        if (self.n == self.parts.len) return;
        std.mem.copyBackwards(Item, self.parts[at + 1 .. self.n + 1], self.parts[at..self.n]);
        self.parts[at] = it;
        self.n += 1;
    }

    fn take(self: *Plate, at: usize) Item {
        const it = self.parts[at];
        std.mem.copyForwards(Item, self.parts[at .. self.n - 1], self.parts[at + 1 .. self.n]);
        self.n -= 1;
        return it;
    }
};

pub const From = union(enum) { chip: Part, item: [2]usize, plate: usize };
pub const To = union(enum) { into: [2]usize, at: usize, out };

const first_apps = 4;

pub const Board = struct {
    list: [plates.most_plates]Plate = undefined,
    n: usize = 0,
    plate: ?usize = null,
    item: ?usize = null,

    pub fn read(self: *Board, set: *const plates.Set) void {
        self.* = .{};
        for (set.all()) |p| {
            var out: Plate = .{ .n = p.parts.len, .length = p.length, .fill = p.fill };
            @memcpy(out.parts[0..out.n], p.parts);
            self.list[self.n] = out;
            self.n += 1;
        }
        for (self.list[0..self.n], 0..) |*p, i| for (p.parts[0..p.n], 0..) |it, j| if (it.part == .apps) {
            self.plate = i;
            self.item = j;
        };
    }

    pub fn keepChoice(self: *Board, before: *const Board) void {
        const i = before.plate orelse return;
        if (i >= self.n) return;
        if (before.item) |j| if (j >= self.list[i].n) return;
        self.plate = i;
        self.item = before.item;
    }

    fn equals(self: *const Board, other: *const Board) bool {
        if (self.n != other.n) return false;
        for (self.list[0..self.n], other.list[0..other.n]) |*a, *b| {
            if (a.n != b.n or a.length != b.length or a.fill != b.fill) return false;
            for (a.parts[0..a.n], b.parts[0..b.n]) |x, y| if (!std.meta.eql(x, y)) return false;
        }
        return true;
    }

    pub fn write(self: *const Board, out: *plates.Set) void {
        out.n = 0;
        for (self.list[0..self.n]) |*p| out.add(.{ .parts = p.parts[0..p.n], .length = p.length, .fill = p.fill });
    }

    pub fn has(self: *const Board, part: Part) bool {
        for (self.list[0..self.n]) |*p| for (p.parts[0..p.n]) |it| if (it.part == part) return true;
        return false;
    }

    pub fn chosen(self: *Board) ?*Plate {
        const i = self.plate orelse return null;
        return if (i < self.n) &self.list[i] else null;
    }

    pub fn chosenItem(self: *Board) ?*Item {
        const p = self.chosen() orelse return null;
        const i = self.item orelse return null;
        return if (i < p.n) &p.parts[i] else null;
    }

    pub fn spare(self: *const Board, room: Room) f32 {
        var set: plates.Set = .{};
        self.write(&set);
        return plates.spare(set.all(), room.total, room.gap, room.least);
    }

    fn inner(p: *const Plate, room: Room) f32 {
        return plates.inner(p.parts[0..p.n], room.least);
    }

    fn need(p: *const Plate, room: Room) f32 {
        return if (p.blank()) room.least.get(.space) else inner(p, room);
    }

    fn over(self: *const Board, room: Room) bool {
        if (self.spare(room) < -plates.slack) return true;
        const most = plates.stops[plates.stops.len - 1];
        for (self.list[0..self.n]) |*p| if (!p.blank() and !p.fill and inner(p, room) > most + plates.slack) return true;
        return false;
    }

    pub fn fit(self: *Board, room: Room) void {
        for (self.list[0..self.n]) |*p| {
            if (p.blank() or p.fill or p.length >= inner(p, room) - plates.slack) continue;
            p.length = plates.fits(inner(p, room));
        }
    }

    fn settle(self: *Board, before: *const Board, room: Room) bool {
        if (self.chosen()) |p| if (!p.blank() and !p.fill and p.length < inner(p, room) - plates.slack) {
            p.length = plates.fits(inner(p, room));
        };
        if (!self.over(room)) return true;
        if (before.over(room) and self.spare(room) >= before.spare(room) - plates.slack) return true;
        self.* = before.*;
        return false;
    }

    pub fn plateRange(self: *Board, room: Room) [2]f32 {
        const p = self.chosen() orelse return .{ 0, 0 };
        if (p.fill) return .{ 1, 10 };
        return .{ need(p, room), @max(p.length, p.length + self.spare(room)) };
    }

    pub fn itemRange(self: *Board, room: Room) [2]f32 {
        const p = self.chosen() orelse return .{ 0, 0 };
        const it = self.chosenItem() orelse return .{ 0, 0 };
        if (it.fill) return .{ 1, 10 };
        const lo = room.least.get(it.part);
        var hi = it.length;
        for (plates.stops) |s| if (s > hi) {
            var next = self.*;
            next.chosenItem().?.length = s;
            if (!next.settle(self, room)) break;
            hi = s;
        };
        _ = p;
        return .{ lo, hi };
    }

    pub fn shown(self: *Board, room: Room) f32 {
        const p = self.chosen() orelse return 0;
        return if (p.blank() or p.fill) p.length else @max(p.length, plates.fits(inner(p, room)));
    }

    pub fn setPlate(self: *Board, length: f32, room: Room) bool {
        const range = self.plateRange(room);
        if (length < range[0] - plates.slack or length > range[1] + plates.slack) return false;
        const before = self.*;
        const p = self.chosen() orelse return false;
        if (p.length == length) return false;
        p.length = length;
        return self.settle(&before, room);
    }

    pub fn setItem(self: *Board, length: f32, room: Room) bool {
        const range = self.itemRange(room);
        if (length < range[0] - plates.slack or length > range[1] + plates.slack) return false;
        const before = self.*;
        const it = self.chosenItem() orelse return false;
        if (it.length == length) return false;
        it.length = length;
        return self.settle(&before, room);
    }

    fn back(length: f32, lo: f32, hi: f32) f32 {
        const want = std.math.clamp(@max(length, lo), lo, @max(lo, hi));
        var out = plates.fits(lo);
        for (plates.stops) |s| if (s >= lo - plates.slack and s <= want + plates.slack) {
            out = s;
        };
        return out;
    }

    pub fn fillPlate(self: *Board, room: Room) bool {
        const before = self.*;
        const p = self.chosen() orelse return false;
        if (p.fill) {
            const lo = need(p, room);
            if (lo > 10) return false;
            p.fill = false;
            const apps: f32 = for (p.parts[0..p.n]) |it| {
                if (it.part == .apps and it.fill) break first_apps - room.least.get(.apps);
            } else 0;
            p.length = back(@max(p.length, lo + apps), lo, lo + before.spare(room));
        } else p.fill = true;
        return self.settle(&before, room);
    }

    pub fn fillItem(self: *Board, room: Room) bool {
        const before = self.*;
        const p = self.chosen() orelse return false;
        const it = self.chosenItem() orelse return false;
        if (it.fill) {
            const lo = room.least.get(it.part);
            it.fill = false;
            const others = inner(p, room) - @max(lo, it.length);
            const most = if (p.fill) lo + before.spare(room) else p.length - others;
            it.length = back(if (it.part == .apps and it.length <= lo) first_apps else it.length, lo, most);
        } else it.fill = true;
        return self.settle(&before, room);
    }

    fn insert(self: *Board, at: usize, p: Plate) void {
        if (self.n == self.list.len) return;
        std.mem.copyBackwards(Plate, self.list[at + 1 .. self.n + 1], self.list[at..self.n]);
        self.list[at] = p;
        self.n += 1;
    }

    fn remove(self: *Board, at: usize) Plate {
        const p = self.list[at];
        std.mem.copyForwards(Plate, self.list[at .. self.n - 1], self.list[at + 1 .. self.n]);
        self.n -= 1;
        return p;
    }

    fn fresh(part: Part, room: Room) Item {
        return .{ .part = part, .length = switch (part) {
            .apps => first_apps,
            .tray => 1,
            else => plates.fits(room.least.get(part)),
        } };
    }

    pub fn drop(self: *Board, from: From, target: To, room: Room) bool {
        const before = self.*;
        var to = target;
        if (from == .plate and to != .into) {
            const p = self.remove(from.plate);
            self.plate = null;
            self.item = null;
            if (to == .at) {
                const at = if (to.at > from.plate) to.at - 1 else to.at;
                self.insert(at, p);
                self.plate = at;
                if (p.n > 0) self.item = 0;
            }
            return self.settle(&before, room) and !self.equals(&before);
        }
        const own: ?[2]usize = switch (from) {
            .chip => null,
            .item => |x| x,
            .plate => |i| .{ i, 0 },
        };
        var it: Item = undefined;
        if (own) |x| {
            const p = &self.list[x[0]];
            if (p.n == 0) return false;
            const snug = !p.fill and p.length == plates.fits(inner(p, room));
            it = p.take(x[1]);
            const same = to == .into and to.into[0] == x[0];
            if (same and to.into[1] > x[1]) to.into[1] -= 1;
            if (!same and snug and p.n > 0) p.length = plates.fits(inner(p, room));
        } else it = fresh(from.chip, room);
        self.plate = null;
        self.item = null;
        switch (to) {
            .into => |x| {
                const p = &self.list[x[0]];
                p.insert(@min(x[1], p.n), it);
                if (!p.fill) p.length = @max(p.length, plates.fits(inner(p, room)));
                self.plate = x[0];
                self.item = @min(x[1], p.n - 1);
            },
            .at => |at| {
                var p: Plate = if (it.part == .space) .{ .fill = true } else .{ .length = plates.fits(if (it.fill) room.least.get(it.part) else it.length) };
                if (it.part != .space) p.insert(0, it);
                self.insert(at, p);
                self.plate = at;
                if (p.n > 0) self.item = 0;
            },
            .out => {},
        }
        if (own) |x| {
            const i = if (to == .at and to.at <= x[0]) x[0] + 1 else x[0];
            if (self.list[i].n == 0) {
                _ = self.remove(i);
                if (self.plate) |*k| if (k.* > i) {
                    k.* -= 1;
                };
            }
        }
        return self.settle(&before, room) and !self.equals(&before);
    }
};

const t = std.testing;

fn started(room: Room) Board {
    _ = room;
    var set: plates.Set = .{};
    (config.Settings{}).arrangement(&set);
    var b: Board = .{};
    b.read(&set);
    return b;
}

const sample: Room = .{ .total = 12, .gap = 1.0 / 6.0, .least = .{} };

test "a clock with room around it" {
    var b = started(sample);
    try t.expectEqual(5, b.n);
    b.plate = 4;
    b.item = 0;
    try t.expect(b.setItem(1, sample));
    try t.expectEqual(1, b.chosen().?.length);
    try t.expect(b.setItem(2, sample));
    try t.expectEqual(2, b.chosen().?.length);
    try t.expect(b.setItem(0.5, sample));
    try t.expectEqual(2, b.chosen().?.length);
    try t.expect(!b.setPlate(10, sample));
}

test "the apps stay in sight when the panel stops filling" {
    var b = started(sample);
    b.plate = 1;
    b.item = 0;
    try t.expect(b.fillPlate(sample));
    try t.expectEqual(first_apps, b.chosen().?.length);
    try t.expect(b.fillItem(sample));
    try t.expectEqual(first_apps, b.chosenItem().?.length);
}

test "putting a part back where it was changes nothing" {
    var b = started(sample);
    const before = b;
    try t.expect(!b.drop(.{ .plate = 4 }, .{ .at = 4 }, sample));
    try t.expect(!b.drop(.{ .plate = 4 }, .{ .at = 5 }, sample));
    try t.expect(!b.drop(.{ .chip = .date }, .out, sample));
    try t.expect(b.equals(&before));
    try t.expect(b.drop(.{ .plate = 4 }, .{ .at = 0 }, sample));
}

test "taking apart and putting together" {
    var b = started(sample);
    try t.expect(b.drop(.{ .plate = 4 }, .{ .into = .{ 2, 1 } }, sample));
    try t.expectEqual(4, b.n);
    try t.expectEqual(2, b.list[2].n);
    try t.expectEqual(Part.clock, b.chosenItem().?.part);
    try t.expect(b.drop(.{ .item = .{ 2, 1 } }, .{ .at = 0 }, sample));
    try t.expectEqual(5, b.n);
    try t.expectEqual(0, b.plate.?);
    try t.expectEqual(Part.clock, b.list[0].parts[0].part);
    try t.expect(b.drop(.{ .chip = .space }, .{ .at = 1 }, sample));
    try t.expect(b.list[1].blank() and b.list[1].fill);
    try t.expect(b.drop(.{ .plate = 0 }, .out, sample));
    try t.expect(!b.has(.clock));
}

test "a longer clock does not open the way past the edge" {
    var b = started(sample);
    b.plate = 1;
    b.item = 0;
    try t.expect(b.fillPlate(sample));
    try t.expect(b.fillItem(sample));
    var wide = sample;
    wide.least.of.set(.clock, 1.5);
    b.fit(wide);
    try t.expectEqual(2, b.list[4].length);
    while (b.itemRange(wide)[1] > b.chosenItem().?.length) try t.expect(b.setItem(b.itemRange(wide)[1], wide));
    try t.expect(b.spare(wide) >= -0.01);
    var small = wide;
    small.total = 7;
    b.fit(small);
    const left = b.spare(small);
    try t.expect(left < 0);
    try t.expect(!b.setItem(10, small));
    try t.expect(!b.drop(.{ .chip = .date }, .{ .at = 0 }, small));
    try t.expectEqual(left, b.spare(small));
    try t.expect(b.setItem(1, small));
    try t.expect(b.setPlate(1, small));
    try t.expect(b.spare(small) > left);
}

test "any order of moves keeps everything on the screen" {
    var prng: std.Random.DefaultPrng = .init(5);
    const r = prng.random();
    for ([_]f32{ 12, 22.2, 9 }) |total| {
        const room: Room = .{ .total = total, .gap = 1.0 / 6.0, .least = .{} };
        var b = started(room);
        for (0..6000) |k| {
            if (k % 200 == 0) b = started(room);
            switch (r.uintLessThan(u8, 8)) {
                0 => _ = b.setPlate(plates.stops[r.uintLessThan(usize, plates.stops.len)], room),
                1 => _ = b.setItem(plates.stops[r.uintLessThan(usize, plates.stops.len)], room),
                2 => _ = b.fillPlate(room),
                3 => _ = b.fillItem(room),
                else => {
                    var from: From = undefined;
                    if (b.n == 0 or r.boolean()) {
                        const part = r.enumValue(Part);
                        if (part != .space and b.has(part)) continue;
                        from = .{ .chip = part };
                    } else {
                        const i = r.uintLessThan(usize, b.n);
                        from = if (b.list[i].n > 1) .{ .item = .{ i, r.uintLessThan(usize, b.list[i].n) } } else .{ .plate = i };
                    }
                    var to: To = if (r.uintLessThan(u8, 6) == 0) .out else .{ .at = r.uintAtMost(usize, b.n) };
                    if (b.n > 0 and r.boolean()) {
                        const i = r.uintLessThan(usize, b.n);
                        const own = from == .plate and (from.plate == i or b.list[from.plate].blank());
                        if (!b.list[i].blank() and !own) to = .{ .into = .{ i, r.uintAtMost(usize, b.list[i].n) } };
                    }
                    _ = b.drop(from, to, room);
                },
            }
            try t.expect(b.spare(room) >= -0.01);
            var seen: std.EnumSet(Part) = .empty;
            for (b.list[0..b.n]) |*p| {
                if (!p.blank() and !p.fill) try t.expect(Board.inner(p, room) <= p.length + 0.01);
                if (!p.fill) try t.expect(std.mem.findScalar(f32, &plates.stops, p.length) != null);
                for (p.parts[0..p.n]) |it| {
                    if (it.part == .space) continue;
                    try t.expect(!seen.contains(it.part));
                    seen.insert(it.part);
                }
            }
            if (b.plate) |i| try t.expect(i < b.n);
        }
    }
}
