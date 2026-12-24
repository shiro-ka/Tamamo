const std = @import("std");
const dvui = @import("dvui");
const run = @import("run.zig");
const ui = @import("ui.zig");

var sources = [_]run.Source{
    .{ .argv = &.{ "pactl", "-f", "json", "info" } },
    .{ .argv = &.{ "pactl", "-f", "json", "list", "sinks" } },
    .{ .argv = &.{ "pactl", "-f", "json", "list", "sources" } },
    .{ .argv = &.{ "pactl", "-f", "json", "list", "sink-inputs" } },
    .{ .argv = &.{ "pactl", "-f", "json", "list", "cards" } },
    .{ .argv = &.{ "pw-dump", "-N" } },
};
pub var feed: run.Feed = .{ .sources = &sources, .every_ms = 1500 };

const Part = struct { arena: ?std.heap.ArenaAllocator = null, value: std.json.Value = .null, seen: u64 = 0 };
var parts: [sources.len]Part = @splat(.{});

const Held = struct { kind: u8, id: i64, value: f32, until: i128 };
var held: ?Held = null;
var queued: ?Held = null;

fn pull(gpa: std.mem.Allocator) void {
    for (&parts, 0..) |*p, i| {
        const text = feed.take(dvui.currentWindow().arena(), i, &p.seen) orelse continue;
        if (p.arena) |*a| a.deinit();
        p.arena = .init(gpa);
        const a = p.arena.?.allocator();
        const kept = a.dupe(u8, text) catch continue;
        p.value = std.json.parseFromSliceLeaky(std.json.Value, a, kept, .{}) catch .null;
    }
}

fn propsOf(serial: i64) std.json.Value {
    for (run.list(parts[5].value)) |o| {
        const props = run.get(run.get(o, "info"), "props");
        if (props == .object and run.int(run.get(props, "object.serial")) == serial) return props;
    }
    return .null;
}

fn title(v: std.json.Value) []const u8 {
    const p = propsOf(run.int(run.get(v, "index")));
    for ([_][]const u8{ "application.name", "node.description", "device.description", "media.name", "node.name" }) |k| {
        const t = run.str(run.get(p, k));
        if (t.len > 0) return t;
    }
    return run.str(run.get(v, "name"));
}

fn profileTitle(card: i64, key: []const u8) ?[]const u8 {
    for (run.list(parts[5].value)) |o| {
        const info = run.get(o, "info");
        if (run.int(run.get(run.get(info, "props"), "object.serial")) != card) continue;
        for (run.list(run.get(run.get(info, "params"), "EnumProfile"))) |e| {
            if (std.mem.eql(u8, run.str(run.get(e, "name")), key)) return run.str(run.get(e, "description"));
        }
    }
    return null;
}

fn levelOf(v: std.json.Value) f32 {
    const all = run.get(v, "volume");
    if (all != .object) return 0;
    var top: i64 = 0;
    for (all.object.values()) |ch| top = @max(top, run.int(run.get(ch, "value")));
    return @as(f32, @floatFromInt(top)) / 65536;
}

const Kind = enum(u8) {
    sink,
    source,
    input,

    fn word(self: Kind) []const u8 {
        return switch (self) {
            .sink => "sink",
            .source => "source",
            .input => "sink-input",
        };
    }
};

fn send(h: Held) void {
    const a = dvui.currentWindow().arena();
    const kind: Kind = @fromBackingInt(@intCast(h.kind));
    const verb = std.fmt.allocPrint(a, "set-{s}-volume", .{kind.word()}) catch return;
    const id = std.fmt.allocPrint(a, "{d}", .{h.id}) catch return;
    const level = std.fmt.allocPrint(a, "{d:.0}%", .{h.value * 100}) catch return;
    run.act(&.{ "pactl", verb, id, level });
}

fn volume(kind: Kind, v: std.json.Value, idx: usize) void {
    const a = dvui.currentWindow().arena();
    const id = run.int(run.get(v, "index"));
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .expand = .horizontal, .margin = .{ .y = 6 } });
    defer line.deinit();
    const muted = run.yes(run.get(v, "mute"));
    if (dvui.button(@src(), if (muted) "ミュート中" else "ミュート", .{}, .{ .gravity_y = 0.5, .min_size_content = .{ .w = 112 }, .margin = .{ .w = 10 }, .style = if (muted) .highlight else .window })) {
        const verb = std.fmt.allocPrint(a, "set-{s}-mute", .{kind.word()}) catch return;
        run.act(&.{ "pactl", verb, std.fmt.allocPrint(a, "{d}", .{id}) catch return, "toggle" });
    }
    var level = levelOf(v);
    if (held) |h| if (h.kind == @backingInt(kind) and h.id == id) {
        if (run.nowNs() < h.until) level = h.value else held = null;
    };
    var part = std.math.clamp(level, 0, 1);
    var buf: [16]u8 = undefined;
    dvui.labelNoFmt(@src(), std.fmt.bufPrint(&buf, "{d:.0} %", .{level * 100}) catch "", .{ .align_x = 1 }, .{ .gravity_x = 1, .gravity_y = 0.5, .min_size_content = .{ .w = 60 }, .padding = .{} });
    if (dvui.slider(@src(), .{ .fraction = &part }, .{ .expand = .horizontal, .gravity_y = 0.5, .margin = .{ .w = 10 } })) {
        const h: Held = .{ .kind = @backingInt(kind), .id = id, .value = part, .until = run.nowNs() + 1500 * std.time.ns_per_ms };
        held = h;
        queued = h;
    }
}

fn device(kind: Kind, v: std.json.Value, default: []const u8, idx: usize) void {
    var c = ui.card(idx);
    defer c.deinit();
    const name = run.str(run.get(v, "name"));
    const on = std.mem.eql(u8, name, default);
    if (dvui.radio(@src(), on, title(v), .{})) {
        if (!on) run.act(&.{ "pactl", if (kind == .sink) "set-default-sink" else "set-default-source", name });
    }
    volume(kind, v, 0);
}

pub fn frame(gpa: std.mem.Allocator) void {
    pull(gpa);
    if (queued) |h| if (!run.working()) {
        queued = null;
        send(h);
    };
    if (held != null) dvui.timer(dvui.parentGet().data().id, 200_000);
    if (feed.state(1) == .failed) {
        ui.heading("音", 0);
        ui.note("音の仕組み(PipeWire)につながりません。", 1);
        return;
    }
    const info = parts[0].value;
    const sinks = run.list(parts[1].value);

    ui.heading("出力", 0);
    for (sinks, 0..) |v, i| device(.sink, v, run.str(run.get(info, "default_sink_name")), 1000 + i);
    if (sinks.len == 0) ui.note(if (feed.state(1) == .waiting) "読んでいます" else "音を出せる機器がありません。", 1);

    ui.heading("入力", 2);
    var inputs: usize = 0;
    for (run.list(parts[2].value), 0..) |v, i| {
        if (run.str(run.get(v, "monitor_source")).len > 0 or std.mem.endsWith(u8, run.str(run.get(v, "name")), ".monitor")) continue;
        inputs += 1;
        device(.source, v, run.str(run.get(info, "default_source_name")), 2000 + i);
    }
    if (inputs == 0) ui.note(if (feed.state(2) == .waiting) "読んでいます" else "マイクなどの機器がありません。", 3);

    ui.heading("アプリごとの音量", 4);
    const apps = run.list(parts[3].value);
    for (apps, 0..) |v, i| app(v, sinks, 3000 + i);
    if (apps.len == 0) ui.note("音を出しているアプリはありません。", 5);

    const cards = run.list(parts[4].value);
    var shown = false;
    for (cards, 0..) |v, i| {
        if (!usable(v)) continue;
        if (!shown) ui.heading("機器の使い方", 6);
        shown = true;
        profile(v, 4000 + i);
    }
}

fn app(v: std.json.Value, sinks: []const std.json.Value, idx: usize) void {
    const a = dvui.currentWindow().arena();
    var c = ui.card(idx);
    defer c.deinit();
    {
        var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer line.deinit();
        dvui.labelNoFmt(@src(), title(v), .{}, .{ .gravity_y = 0.5, .padding = .{}, .min_size_content = .{ .w = ui.label_w }, .max_size_content = .{ .w = ui.label_w, .h = 100 } });
        if (sinks.len > 1) {
            const names = a.alloc([]const u8, sinks.len) catch return;
            var at: usize = 0;
            const now = run.int(run.get(v, "sink"));
            for (sinks, names, 0..) |s, *n, i| {
                n.* = title(s);
                if (run.int(run.get(s, "index")) == now) at = i;
            }
            if (dvui.dropdown(@src(), names, .{ .choice = &at }, .{}, .{ .expand = .horizontal, .gravity_y = 0.5 })) {
                run.act(&.{ "pactl", "move-sink-input", std.fmt.allocPrint(a, "{d}", .{run.int(run.get(v, "index"))}) catch return, run.str(run.get(sinks[at], "name")) });
            }
        }
    }
    volume(.input, v, 0);
}

fn usable(card: std.json.Value) bool {
    const all = run.get(card, "profiles");
    return all == .object and all.object.count() > 2;
}

fn profile(card: std.json.Value, idx: usize) void {
    const a = dvui.currentWindow().arena();
    const all = run.get(card, "profiles").object;
    const now = run.str(run.get(card, "active_profile"));
    var keys: std.ArrayList([]const u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    var it = all.iterator();
    while (it.next()) |e| {
        const on = std.mem.eql(u8, e.key_ptr.*, now);
        const available = run.get(e.value_ptr.*, "available");
        if (!on and available == .bool and !available.bool) continue;
        if (on) at = keys.items.len;
        keys.append(a, e.key_ptr.*) catch return;
        names.append(a, profileTitle(run.int(run.get(card, "index")), e.key_ptr.*) orelse e.key_ptr.*) catch return;
    }
    if (ui.choose(title(card), idx, names.items, &at)) {
        run.act(&.{ "pactl", "set-card-profile", run.str(run.get(card, "name")), keys.items[at] });
    }
}
