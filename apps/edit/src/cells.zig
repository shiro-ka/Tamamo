const std = @import("std");
pub const clusters = @import("tamamo_clusters");

extern "c" fn wcwidth(c: i32) c_int;
extern "c" fn setlocale(category: c_int, locale: ?[*:0]const u8) ?[*:0]u8;

pub const tab = 4;

pub fn start() void {
    _ = setlocale(0, "C.UTF-8");
}

pub fn width(cp: u21) usize {
    if (cp >= 0x20 and cp < 0x7f) return 1;
    if (cp < 0x20) return 1;
    const w = wcwidth(cp);
    return if (w < 0) 1 else @intCast(w);
}

pub const Cell = struct { at: usize, len: usize, cp: u21, col: usize, w: usize };

const picture = 0x1F600;

pub const Cells = struct {
    text: []const u8,
    at: usize = 0,
    col: usize = 0,

    pub fn next(self: *Cells) ?Cell {
        if (self.at >= self.text.len) return null;
        const joined = clusters.length(self.text[self.at..]);
        if (joined > 0) {
            defer {
                self.at += joined;
                self.col += 2;
            }
            return .{ .at = self.at, .len = joined, .cp = picture, .col = self.col, .w = 2 };
        }
        const first = self.text[self.at];
        var len: usize = std.unicode.utf8ByteSequenceLength(first) catch 1;
        len = @min(len, self.text.len - self.at);
        const cp = std.unicode.utf8Decode(self.text[self.at..][0..len]) catch 0xfffd;
        const w = if (cp == '\t') tab - self.col % tab else width(cp);
        defer {
            self.at += len;
            self.col += w;
        }
        return .{ .at = self.at, .len = len, .cp = cp, .col = self.col, .w = w };
    }
};

fn wordy(cp: u21) bool {
    return cp < 0x80 and (std.ascii.isAlphanumeric(@intCast(cp)) or std.mem.indexOfScalar(u8, "_'\"()[]{}<>.,;:!?/-", @intCast(cp)) != null);
}

pub fn wrap(gpa: std.mem.Allocator, text: []const u8, cols: usize, out: *std.ArrayList(usize)) !void {
    try out.append(gpa, 0);
    if (text.len <= cols and std.mem.indexOfScalar(u8, text, '\t') == null) {
        for (text) |c| {
            if (c >= 0x80) break;
        } else return;
    }
    var from: usize = 0;
    while (cutAfter(text, cols, from)) |cut| {
        try out.append(gpa, cut);
        from = cut;
    }
}

fn cutAfter(text: []const u8, cols: usize, from: usize) ?usize {
    var it: Cells = .{ .text = text, .at = from };
    var good = from;
    var before: u21 = ' ';
    while (it.next()) |c| {
        if (c.at > from and !(wordy(c.cp) and wordy(before)) and c.cp != ' ') good = c.at;
        before = c.cp;
        if (c.col + c.w <= cols or c.at == from or c.w == 0 or c.cp == ' ') continue;
        return if (good > from) good else c.at;
    }
    return null;
}

pub fn rewrap(gpa: std.mem.Allocator, text: []const u8, cols: usize, old: []const usize, at: usize, del: usize, ins: usize) ![]usize {
    var row = old.len - 1;
    while (row > 0 and old[row] > at) row -= 1;
    const keep = row -| 2;
    var out: std.ArrayList(usize) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, old[0 .. keep + 1]);
    var from = old[keep];
    var next = keep + 1;
    while (cutAfter(text, cols, from)) |cut| {
        if (cut > at + ins) {
            const was = cut - ins + del;
            while (next < old.len and old[next] < was) next += 1;
            if (next < old.len and old[next] == was) {
                try out.ensureUnusedCapacity(gpa, old.len - next);
                for (old[next..]) |o| out.appendAssumeCapacity(o - del + ins);
                break;
            }
        }
        try out.append(gpa, cut);
        from = cut;
    }
    return out.toOwnedSlice(gpa);
}

pub const Kind = enum { space, word, hira, kata, han, other };

pub fn kind(cp: u21) Kind {
    return switch (cp) {
        ' ', '\t', '\n', 0x3000 => .space,
        '0'...'9', 'a'...'z', 'A'...'Z', '_', 0xff10...0xff19, 0xff21...0xff3a, 0xff41...0xff5a, 0xc0...0x24f, 0x370...0x52f => .word,
        0x3041...0x309f => .hira,
        0x30a1...0x30ff, 0xff66...0xff9f => .kata,
        0x3005, 0x3400...0x4dbf, 0x4e00...0x9fff, 0xf900...0xfaff, 0x20000...0x3ffff => .han,
        else => .other,
    };
}

test "wrapping" {
    start();
    const gpa = std.testing.allocator;
    var out: std.ArrayList(usize) = .empty;
    defer out.deinit(gpa);
    try wrap(gpa, "hello brave world", 8, &out);
    try std.testing.expectEqualSlices(usize, &.{ 0, 6, 12 }, out.items);
    out.clearRetainingCapacity();
    try wrap(gpa, "玉藻の前と狐", 4, &out);
    try std.testing.expectEqualSlices(usize, &.{ 0, 6, 12 }, out.items);
    out.clearRetainingCapacity();
    try wrap(gpa, "abcdefghij", 4, &out);
    try std.testing.expectEqualSlices(usize, &.{ 0, 4, 8 }, out.items);
}

test "rewrapping part of a line matches wrapping all of it" {
    start();
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(11);
    const r = prng.random();
    const pieces = [_][]const u8{ "", "a", "word", " ", "  ", "\t", "玉藻", "、", "longlonglongword", "x y" };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    for (0..80) |_| try text.appendSlice(gpa, pieces[r.uintLessThan(usize, pieces.len)]);
    for (0..4000) |n| {
        const cols = 8 + n % 9;
        var before: std.ArrayList(usize) = .empty;
        defer before.deinit(gpa);
        try wrap(gpa, text.items, cols, &before);
        var at = r.uintAtMost(usize, text.items.len);
        while (at > 0 and at < text.items.len and text.items[at] & 0xc0 == 0x80) at -= 1;
        var end = @min(text.items.len, at + r.uintAtMost(usize, 9));
        while (end < text.items.len and text.items[end] & 0xc0 == 0x80) end += 1;
        const piece = pieces[r.uintLessThan(usize, pieces.len)];
        try text.replaceRange(gpa, at, end - at, piece);
        if (text.items.len == 0) try text.appendSlice(gpa, "abc 玉藻 def");
        if (text.items.len == "abc 玉藻 def".len) continue;
        var all: std.ArrayList(usize) = .empty;
        defer all.deinit(gpa);
        try wrap(gpa, text.items, cols, &all);
        const part = try rewrap(gpa, text.items, cols, before.items, at, end - at, piece.len);
        defer gpa.free(part);
        try std.testing.expectEqualSlices(usize, all.items, part);
    }
}
