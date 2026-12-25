const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const run = @import("run.zig");
const ui = @import("ui.zig");

var sources = [_]run.Source{.{ .argv = &.{ "busctl", "--system", "--timeout=3", "--json=short", "call", "org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects" } }};
pub var feed: run.Feed = .{ .sources = &sources, .every_ms = 1500 };

var arena: ?std.heap.ArenaAllocator = null;
var objects: std.json.Value = .null;
var seen: u64 = 0;
var searching_until: i128 = 0;
var adding: [17]u8 = undefined;
var adding_n: std.atomic.Value(usize) = .init(0);

fn added(_: bool) void {
    adding_n.store(0, .release);
}

fn prop(iface: std.json.Value, key: []const u8) std.json.Value {
    return run.get(run.get(iface, key), "data");
}

const Device = struct { mac: []const u8, name: []const u8, named: bool, paired: bool, connected: bool, battery: ?i64, rssi: ?i64 };

pub fn frame(gpa: std.mem.Allocator) void {
    const a = dvui.currentWindow().arena();
    if (feed.take(a, 0, &seen)) |text| {
        if (arena) |*x| x.deinit();
        arena = .init(gpa);
        const keep = arena.?.allocator();
        const kept = keep.dupe(u8, text) catch "";
        const v = std.json.parseFromSliceLeaky(std.json.Value, keep, kept, .{}) catch .null;
        const data = run.list(run.get(v, "data"));
        objects = if (data.len > 0) data[0] else .null;
    }
    ui.heading("Bluetooth", 0);
    var powered: ?bool = null;
    var discovering = false;
    var devices: std.ArrayList(Device) = .empty;
    if (objects == .object) for (objects.object.values()) |o| {
        const adapter = run.get(o, "org.bluez.Adapter1");
        if (adapter == .object) {
            powered = run.yes(prop(adapter, "Powered"));
            discovering = run.yes(prop(adapter, "Discovering"));
        }
        const d = run.get(o, "org.bluez.Device1");
        if (d != .object) continue;
        const name = run.str(prop(d, "Name"));
        const battery = prop(run.get(o, "org.bluez.Battery1"), "Percentage");
        const rssi = prop(d, "RSSI");
        devices.append(a, .{
            .mac = run.str(prop(d, "Address")),
            .name = if (name.len > 0) name else run.str(prop(d, "Alias")),
            .named = name.len > 0,
            .paired = run.yes(prop(d, "Paired")),
            .connected = run.yes(prop(d, "Connected")),
            .battery = if (battery == .integer) battery.integer else null,
            .rssi = if (rssi == .integer) rssi.integer else null,
        }) catch break;
    };
    if (powered == null) {
        ui.note(if (feed.state(0) == .waiting) "読んでいます" else "Bluetooth の機器がありません。", 1);
        return;
    }
    var on = powered.?;
    if (ui.check("Bluetooth を使う", 2, &on)) {
        run.steps(&.{ .{ .argv = &.{ "rfkill", "unblock", "bluetooth" }, .may_fail = true }, .{ .argv = &.{ "bluetoothctl", "power", if (on) "on" else "off" } } }, null);
    }
    if (!powered.?) return;
    std.mem.sort(Device, devices.items, {}, struct {
        fn less(_: void, x: Device, y: Device) bool {
            if (x.connected != y.connected) return x.connected;
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);

    ui.heading("登録した機器", 3);
    var n: usize = 0;
    for (devices.items) |d| if (d.paired) {
        known(a, d, 100 + n);
        n += 1;
    };
    if (n == 0) ui.note("まだありません。", 4);

    ui.heading("近くの機器", 5);
    const searching = discovering or run.nowNs() < searching_until;
    if (searching) {
        ui.note("探しています。機器のほうも、登録できる状態にしてください。", 6);
        dvui.timer(dvui.parentGet().data().id, 500_000);
    } else if (dvui.button(@src(), "機器を探す", .{}, .{})) {
        searching_until = run.nowNs() + 3 * std.time.ns_per_s;
        run.steps(&.{.{ .argv = &.{ "bluetoothctl", "--timeout", "30", "scan", "on" }, .may_fail = true }}, null);
        run.kick();
    }
    var idx: usize = 0;
    for (devices.items) |d| if (!d.paired and d.named and (d.rssi != null or !searching)) {
        found(a, d, 300 + idx);
        idx += 1;
    };
}

fn known(a: std.mem.Allocator, d: Device, idx: usize) void {
    var c = ui.card(idx);
    defer c.deinit();
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
    defer line.deinit();
    if (dvui.button(@src(), if (d.connected) "切る" else "つなぐ", .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window })) {
        run.act(&.{ "bluetoothctl", if (d.connected) "disconnect" else "connect", d.mac });
    }
    if (tamamo_theme.ui.pressTwice(@src(), d.mac, "登録を消す", "もう一度押すと消す", .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window })) run.act(&.{ "bluetoothctl", "remove", d.mac });
    var box = dvui.box(@src(), .{}, .{ .expand = .horizontal, .gravity_y = 0.5 });
    defer box.deinit();
    dvui.labelNoFmt(@src(), d.name, .{}, .{ .padding = .{} });
    const state = if (d.connected) "つながっています" else "つながっていません";
    const about = if (d.battery) |b| std.fmt.allocPrint(a, "{s}・電池 {d} %", .{ state, b }) catch return else state;
    dvui.labelNoFmt(@src(), about, .{}, .{ .padding = .{ .y = 3 }, .font = dvui.themeGet().font_body.withSize(13) });
}

fn found(_: std.mem.Allocator, d: Device, idx: usize) void {
    var c = ui.card(idx);
    defer c.deinit();
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
    defer line.deinit();
    const busy = adding_n.load(.acquire);
    if (busy > 0 and std.mem.eql(u8, adding[0..busy], d.mac)) {
        dvui.labelNoFmt(@src(), "登録しています", .{}, .{ .gravity_x = 1, .gravity_y = 0.5 });
    } else if (busy == 0 and dvui.button(@src(), "登録する", .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window })) {
        run.say("");
        const n = @min(d.mac.len, adding.len);
        @memcpy(adding[0..n], d.mac[0..n]);
        adding_n.store(n, .release);
        run.steps(&.{
            .{ .argv = &.{ "/usr/libexec/tamamo-bluetooth-pair", d.mac }, .otherwise = "登録できませんでした。機器を登録できる状態にして、もう一度押してください。" },
        }, &added);
    }
    dvui.labelNoFmt(@src(), d.name, .{}, .{ .gravity_y = 0.5, .padding = .{} });
}
