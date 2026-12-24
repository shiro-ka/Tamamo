const std = @import("std");
const Item = @import("watch.zig").Item;

pub const Group = struct {
    key: u64,
    label: []const u8,
    app: []const u8,
    lead: usize,
    members: std.ArrayList(usize) = .empty,
    cpu: f32 = 0,
    mem: u64 = 0,
    mine: bool = false,
};

pub fn build(a: std.mem.Allocator, items: []const Item, me: u32, everyone: bool) ![]Group {
    var at: std.AutoHashMapUnmanaged(i32, usize) = .empty;
    for (items, 0..) |it, i| try at.put(a, it.pid, i);
    var groups: std.ArrayList(Group) = .empty;
    var by_key: std.AutoHashMapUnmanaged(u64, usize) = .empty;
    for (items, 0..) |it, i| {
        if (!everyone and it.uid != me) continue;
        const kernel = it.command.len == 0 and (it.pid == 2 or it.ppid == 2);
        var lead = i;
        if (!kernel and it.app.len == 0) for (0..64) |_| {
            const up = at.get(items[lead].ppid) orelse break;
            if (items[up].uid != it.uid or items[up].app.len > 0 or !std.mem.eql(u8, items[up].name, it.name)) break;
            lead = up;
        };
        const key = if (kernel) 2 else if (it.app.len > 0) std.hash.Wyhash.hash(it.uid, it.app) else std.hash.Wyhash.hash(@intCast(items[lead].pid), std.mem.asBytes(&items[lead].start));
        const slot = try by_key.getOrPut(a, key);
        if (!slot.found_existing) {
            slot.value_ptr.* = groups.items.len;
            try groups.append(a, .{ .key = key, .label = if (kernel) "カーネル" else if (it.app.len > 0) it.app else it.name, .app = it.app, .lead = lead, .mine = it.uid == me });
        }
        const g = &groups.items[slot.value_ptr.*];
        try g.members.append(a, i);
        g.cpu += it.cpu;
        g.mem += it.mem;
        if (it.app.len > 0 and it.start < items[g.lead].start) g.lead = i;
    }
    return groups.items;
}

test "children of the same name join, others stay apart" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    const mk = struct {
        fn f(pid: i32, ppid: i32, name: []const u8, app: []const u8) Item {
            return .{ .pid = pid, .ppid = ppid, .uid = 1000, .state = 'S', .start = @intCast(pid), .cpu = 0.5, .mem = 10, .name = name, .command = name, .app = app };
        }
    }.f;
    const items = [_]Item{ mk(10, 1, "term", ""), mk(11, 10, "bash", ""), mk(12, 11, "chrome", ""), mk(13, 12, "chrome", ""), mk(14, 13, "chrome", ""), mk(20, 1, "bwrap", "org.x"), mk(21, 20, "x", "org.x") };
    const g = try build(ar.allocator(), &items, 1000, false);
    try std.testing.expectEqual(@as(usize, 4), g.len);
    try std.testing.expectEqual(@as(usize, 3), g[2].members.items.len);
    try std.testing.expectEqual(@as(u64, 20), g[3].mem);
}
