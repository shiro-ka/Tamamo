const std = @import("std");

pub const Mark = struct { cursor: usize, anchor: usize };

const Edit = struct {
    at: usize,
    removed: []u8,
    added: []u8,
    before: Mark,
    after: Mark,
};

pub const Buffer = struct {
    gpa: std.mem.Allocator,
    text: std.ArrayList(u8) = .empty,
    starts: std.ArrayList(usize) = .empty,
    undone: std.ArrayList(Edit) = .empty,
    done: std.ArrayList(Edit) = .empty,
    saved: ?usize = 0,
    joinable: bool = false,
    version: u64 = 0,
    last: struct { at: usize = 0, del: usize = 0, ins: usize = 0, lines: bool = false } = .{},

    pub fn init(gpa: std.mem.Allocator, text: []const u8) !Buffer {
        var self: Buffer = .{ .gpa = gpa };
        errdefer self.deinit();
        try self.text.appendSlice(gpa, text);
        try self.starts.append(gpa, 0);
        for (text, 0..) |c, i| if (c == '\n') try self.starts.append(gpa, i + 1);
        return self;
    }

    pub fn deinit(self: *Buffer) void {
        self.text.deinit(self.gpa);
        self.starts.deinit(self.gpa);
        clear(self.gpa, &self.done);
        clear(self.gpa, &self.undone);
        self.done.deinit(self.gpa);
        self.undone.deinit(self.gpa);
    }

    fn clear(gpa: std.mem.Allocator, list: *std.ArrayList(Edit)) void {
        for (list.items) |e| {
            gpa.free(e.removed);
            gpa.free(e.added);
        }
        list.clearRetainingCapacity();
    }

    pub fn dirty(self: *const Buffer) bool {
        return self.saved == null or self.saved.? != self.done.items.len;
    }

    pub fn markSaved(self: *Buffer) void {
        self.saved = self.done.items.len;
        self.joinable = false;
    }

    pub fn lineCount(self: *const Buffer) usize {
        return self.starts.items.len;
    }

    pub fn lineOf(self: *const Buffer, at: usize) usize {
        var lo: usize = 0;
        var hi = self.starts.items.len;
        while (hi - lo > 1) {
            const mid = lo + (hi - lo) / 2;
            if (self.starts.items[mid] <= at) lo = mid else hi = mid;
        }
        return lo;
    }

    pub fn lineStart(self: *const Buffer, i: usize) usize {
        return self.starts.items[i];
    }

    pub fn lineEnd(self: *const Buffer, i: usize) usize {
        return if (i + 1 < self.starts.items.len) self.starts.items[i + 1] - 1 else self.text.items.len;
    }

    pub fn line(self: *const Buffer, i: usize) []const u8 {
        return self.text.items[self.lineStart(i)..self.lineEnd(i)];
    }

    fn put(self: *Buffer, at: usize, del: usize, ins: []const u8) !void {
        const breaks = std.mem.count(u8, ins, "\n");
        try self.text.ensureUnusedCapacity(self.gpa, ins.len);
        try self.starts.ensureUnusedCapacity(self.gpa, breaks);
        const first = self.lineOf(at) + 1;
        var last = first;
        while (last < self.starts.items.len and self.starts.items[last] <= at + del) last += 1;
        const tail = self.starts.items[last..];
        for (tail) |*s| s.* = s.* - del + ins.len;
        const old = self.starts.items.len;
        const next = old - (last - first) + breaks;
        if (next > old) self.starts.items.len = next;
        const moved = old - last;
        if (first + breaks > last) {
            std.mem.copyBackwards(usize, self.starts.items[first + breaks ..][0..moved], self.starts.items[last..][0..moved]);
        } else if (first + breaks < last) {
            std.mem.copyForwards(usize, self.starts.items[first + breaks ..][0..moved], self.starts.items[last..][0..moved]);
        }
        self.starts.items.len = next;
        var n = first;
        for (ins, 0..) |c, i| if (c == '\n') {
            self.starts.items[n] = at + i + 1;
            n += 1;
        };
        self.last = .{ .at = at, .del = del, .ins = ins.len, .lines = last != first or breaks > 0 };
        self.text.replaceRange(self.gpa, at, del, ins) catch unreachable;
        self.version += 1;
    }

    pub fn replace(self: *Buffer, at: usize, del: usize, ins: []const u8, before: Mark, after: Mark, join: bool) !void {
        if (del == 0 and ins.len == 0) return;
        const typed = join and std.mem.indexOfScalar(u8, ins, '\n') == null;
        if (typed and self.joinable and self.done.items.len > 0 and self.saved != self.done.items.len) {
            const e = &self.done.items[self.done.items.len - 1];
            if (del == 0 and e.at + e.added.len == at and e.removed.len == 0) {
                const more = try std.mem.concat(self.gpa, u8, &.{ e.added, ins });
                errdefer self.gpa.free(more);
                try self.put(at, 0, ins);
                self.gpa.free(e.added);
                e.added = more;
                e.after = after;
                return;
            }
            if (ins.len == 0 and e.added.len == 0 and at + del == e.at) {
                const more = try std.mem.concat(self.gpa, u8, &.{ self.text.items[at..][0..del], e.removed });
                errdefer self.gpa.free(more);
                try self.put(at, del, "");
                self.gpa.free(e.removed);
                e.removed = more;
                e.at = at;
                e.after = after;
                return;
            }
        }
        const removed = try self.gpa.dupe(u8, self.text.items[at..][0..del]);
        errdefer self.gpa.free(removed);
        const added = try self.gpa.dupe(u8, ins);
        errdefer self.gpa.free(added);
        try self.done.ensureUnusedCapacity(self.gpa, 1);
        try self.put(at, del, ins);
        if (self.saved) |s| if (s > self.done.items.len) {
            self.saved = null;
        };
        clear(self.gpa, &self.undone);
        self.done.appendAssumeCapacity(.{ .at = at, .removed = removed, .added = added, .before = before, .after = after });
        self.joinable = typed;
    }

    pub fn undo(self: *Buffer) !?Mark {
        if (self.done.items.len == 0) return null;
        try self.undone.ensureUnusedCapacity(self.gpa, 1);
        const e = self.done.items[self.done.items.len - 1];
        try self.put(e.at, e.added.len, e.removed);
        self.done.items.len -= 1;
        self.undone.appendAssumeCapacity(e);
        self.joinable = false;
        return e.before;
    }

    pub fn redo(self: *Buffer) !?Mark {
        if (self.undone.items.len == 0) return null;
        try self.done.ensureUnusedCapacity(self.gpa, 1);
        const e = self.undone.items[self.undone.items.len - 1];
        try self.put(e.at, e.removed.len, e.added);
        self.undone.items.len -= 1;
        self.done.appendAssumeCapacity(e);
        self.joinable = false;
        return e.after;
    }
};

fn check(b: *const Buffer) !void {
    var n: usize = 1;
    try std.testing.expectEqual(@as(usize, 0), b.starts.items[0]);
    for (b.text.items, 0..) |c, i| if (c == '\n') {
        try std.testing.expectEqual(i + 1, b.starts.items[n]);
        n += 1;
    };
    try std.testing.expectEqual(n, b.starts.items.len);
}

test "random edits keep the line table and undo restores" {
    const gpa = std.testing.allocator;
    var b = try Buffer.init(gpa, "あ\nbc\n\nd");
    defer b.deinit();
    var prng = std.Random.DefaultPrng.init(7);
    const r = prng.random();
    const pieces = [_][]const u8{ "", "x", "\n", "ab\ncd", "\n\n\n", "玉藻" };
    const m: Mark = .{ .cursor = 0, .anchor = 0 };
    for (0..2000) |_| {
        const at = r.uintAtMost(usize, b.text.items.len);
        const del = r.uintAtMost(usize, @min(6, b.text.items.len - at));
        try b.replace(at, del, pieces[r.uintLessThan(usize, pieces.len)], m, m, r.boolean());
        try check(&b);
    }
    const end = try gpa.dupe(u8, b.text.items);
    defer gpa.free(end);
    while (try b.undo()) |_| {}
    try check(&b);
    try std.testing.expectEqualStrings("あ\nbc\n\nd", b.text.items);
    try std.testing.expect(!b.dirty());
    while (try b.redo()) |_| {}
    try check(&b);
    try std.testing.expectEqualStrings(end, b.text.items);
}

test "typing joins but not across a save" {
    var b = try Buffer.init(std.testing.allocator, "");
    defer b.deinit();
    const m: Mark = .{ .cursor = 0, .anchor = 0 };
    try b.replace(0, 0, "a", m, m, true);
    try b.replace(1, 0, "b", m, m, true);
    b.markSaved();
    try b.replace(2, 0, "c", m, m, true);
    try std.testing.expect(b.dirty());
    _ = try b.undo();
    try std.testing.expectEqualStrings("ab", b.text.items);
    try std.testing.expect(!b.dirty());
    _ = try b.undo();
    try std.testing.expectEqualStrings("", b.text.items);
}
