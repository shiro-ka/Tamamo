const std = @import("std");
const dvui = @import("dvui");
const desktop = @import("tamamo_desktop");

pub const min_font: f32 = 8;
pub const max_font: f32 = 40;
pub const calm_ns = 300 * std.time.ns_per_ms;

pub var unsaved = false;
var pending: ?desktop.Term = null;
var pending_at: i128 = 0;

pub fn wanted(arena: std.mem.Allocator) desktop.Term {
    return pending orelse desktop.load(arena, dvui.io).term;
}

pub fn waiting() bool {
    return pending != null;
}

pub fn change(gpa: std.mem.Allocator, to: desktop.Term, wait: enum { afresh, on }) bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    if (std.meta.eql(wanted(arena.allocator()), to)) return false;
    if (pending == null or wait == .afresh) pending_at = dvui.frameTimeNS();
    pending = to;
    return true;
}

pub fn keep(gpa: std.mem.Allocator, after_ns: ?i128) void {
    const to = pending orelse return;
    if (after_ns) |after| {
        const left = pending_at + after - dvui.frameTimeNS();
        if (left > 0) return dvui.timer(dvui.parentGet().data().id.update("calm"), @intCast(@divTrunc(left, 1000) + 1000));
    }
    pending = null;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var all = desktop.loadWhole(arena.allocator(), dvui.io) orelse {
        unsaved = true;
        return;
    };
    all.term = to;
    unsaved = if (desktop.save(arena.allocator(), dvui.io, all)) false else |_| true;
}
