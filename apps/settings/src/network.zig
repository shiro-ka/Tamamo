const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const run = @import("run.zig");
const ui = @import("ui.zig");

var sources = [_]run.Source{
    .{ .argv = &.{ "env", "LC_ALL=C.UTF-8", "nmcli", "-t", "-f", "DEVICE,TYPE,STATE,CONNECTION", "device" } },
    .{ .argv = &.{ "env", "LC_ALL=C.UTF-8", "nmcli", "-t", "radio", "wifi" } },
    .{ .argv = &.{ "env", "LC_ALL=C.UTF-8", "nmcli", "-t", "-f", "ACTIVE,SIGNAL,SECURITY,SSID", "device", "wifi", "list", "--rescan", "no" } },
    .{ .argv = &.{ "env", "LC_ALL=C.UTF-8", "nmcli", "-t", "-f", "UUID,TYPE,ACTIVE,NAME", "connection", "show" } },
    .{ .argv = &.{ "env", "LC_ALL=C.UTF-8", "nmcli", "-t", "-f", "GENERAL.DEVICE,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS", "device", "show" } },
};
pub var feed: run.Feed = .{ .sources = &sources, .every_ms = 3000 };

var texts: [sources.len][]const u8 = @splat("");
var seen: [sources.len]u64 = @splat(0);

var asking: [128]u8 = undefined;
var asking_n: usize = 0;
var password: [128]u8 = @splat(0);
var searched: i128 = 0;

fn search() void {
    searched = run.nowNs();
    run.steps(&.{.{ .argv = &.{ "nmcli", "device", "wifi", "rescan" }, .may_fail = true }}, null);
}

const Fields = struct {
    rest: []const u8,

    fn next(self: *Fields, a: std.mem.Allocator) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < self.rest.len) : (i += 1) {
            const c = self.rest[i];
            if (c == ':') break;
            if (c == '\\' and i + 1 < self.rest.len) i += 1;
            out.append(a, self.rest[i]) catch break;
        }
        self.rest = if (i < self.rest.len) self.rest[i + 1 ..] else "";
        return out.items;
    }
};

test "nmcli escapes" {
    var ar: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer ar.deinit();
    var f: Fields = .{ .rest = "yes:72:WPA2:cafe\\:up\\\\stairs" };
    try std.testing.expectEqualStrings("yes", f.next(ar.allocator()));
    try std.testing.expectEqualStrings("72", f.next(ar.allocator()));
    try std.testing.expectEqualStrings("WPA2", f.next(ar.allocator()));
    try std.testing.expectEqualStrings("cafe:up\\stairs", f.next(ar.allocator()));
}

const Spot = struct { ssid: []const u8, signal: i64, security: []const u8, active: bool };

fn spots(a: std.mem.Allocator) []Spot {
    var out: std.ArrayList(Spot) = .empty;
    var it = std.mem.splitScalar(u8, texts[2], '\n');
    while (it.next()) |line| {
        var f: Fields = .{ .rest = line };
        const active = std.mem.eql(u8, f.next(a), "yes");
        const signal = std.fmt.parseInt(i64, f.next(a), 10) catch continue;
        const security = f.next(a);
        const ssid = f.next(a);
        if (ssid.len == 0) continue;
        const old = for (out.items) |*o| {
            if (std.mem.eql(u8, o.ssid, ssid)) break o;
        } else {
            out.append(a, .{ .ssid = ssid, .signal = signal, .security = security, .active = active }) catch break;
            continue;
        };
        old.active = old.active or active;
        old.signal = @max(old.signal, signal);
    }
    std.mem.sort(Spot, out.items, {}, struct {
        fn less(_: void, x: Spot, y: Spot) bool {
            if (x.active != y.active) return x.active;
            return x.signal > y.signal;
        }
    }.less);
    return out.items;
}

fn savedFor(a: std.mem.Allocator, ssid: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, texts[3], '\n');
    while (it.next()) |line| {
        var f: Fields = .{ .rest = line };
        const uuid = f.next(a);
        const kind = f.next(a);
        _ = f.next(a);
        if (std.mem.eql(u8, kind, "802-11-wireless") and std.mem.eql(u8, f.next(a), ssid)) return uuid;
    }
    return null;
}

fn stateText(state: []const u8) []const u8 {
    if (std.mem.startsWith(u8, state, "connected")) return "つながっています";
    if (std.mem.startsWith(u8, state, "connecting")) return "つないでいます";
    if (std.mem.eql(u8, state, "unavailable")) return "ケーブルが挿さっていないか、使えません";
    return "つながっていません";
}

fn address(a: std.mem.Allocator, device: []const u8) []const u8 {
    var here = false;
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, texts[4], '\n');
    while (it.next()) |line| {
        var f: Fields = .{ .rest = line };
        const key = f.next(a);
        const value = f.next(a);
        if (std.mem.eql(u8, key, "GENERAL.DEVICE")) {
            here = std.mem.eql(u8, value, device);
            continue;
        }
        if (!here or value.len == 0) continue;
        const label = if (std.mem.startsWith(u8, key, "IP4.ADDRESS")) "IP アドレス " else if (std.mem.startsWith(u8, key, "IP4.GATEWAY")) "  ゲートウェイ " else if (std.mem.startsWith(u8, key, "IP4.DNS")) "  DNS " else continue;
        out.appendSlice(a, label) catch break;
        out.appendSlice(a, value) catch break;
    }
    return out.items;
}

fn connecting(a: std.mem.Allocator, ssid: []const u8) bool {
    var it = std.mem.splitScalar(u8, texts[0], '\n');
    while (it.next()) |line| {
        var f: Fields = .{ .rest = line };
        _ = f.next(a);
        if (!std.mem.eql(u8, f.next(a), "wifi")) continue;
        if (std.mem.startsWith(u8, f.next(a), "connecting") and std.mem.eql(u8, f.next(a), ssid)) return true;
    }
    return false;
}

fn stopAsking() void {
    std.crypto.secureZero(u8, &password);
    asking_n = 0;
}

fn joined(ok: bool) void {
    if (ok) run.say("");
}

pub fn frame(gpa: std.mem.Allocator) void {
    for (&texts, &seen, 0..) |*t, *s, i| {
        const got = feed.take(dvui.currentWindow().arena(), i, s) orelse continue;
        gpa.free(t.*);
        t.* = gpa.dupe(u8, got) catch "";
    }
    const a = dvui.currentWindow().arena();
    if (feed.state(0) == .failed) {
        ui.heading("ネットワーク", 0);
        ui.note("NetworkManager につながりません。", 1);
        return;
    }
    var wifi: ?[]const u8 = null;
    ui.heading("有線", 0);
    var wired: usize = 0;
    var it = std.mem.splitScalar(u8, texts[0], '\n');
    while (it.next()) |line| {
        var f: Fields = .{ .rest = line };
        const device = f.next(a);
        const kind = f.next(a);
        const state = f.next(a);
        if (std.mem.eql(u8, state, "unmanaged")) continue;
        if (std.mem.eql(u8, kind, "wifi") and (wifi == null or std.mem.startsWith(u8, state, "connect"))) wifi = device;
        if (!std.mem.eql(u8, kind, "ethernet")) continue;
        wired += 1;
        var c = ui.card(100 + wired);
        defer c.deinit();
        var top = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        dvui.labelNoFmt(@src(), device, .{}, .{ .gravity_y = 0.5, .padding = .{}, .min_size_content = .{ .w = 100 } });
        const up = std.mem.startsWith(u8, state, "connected");
        if (!std.mem.eql(u8, state, "unavailable") and dvui.button(@src(), if (up) "切る" else "つなぐ", .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window })) {
            run.act(&.{ "nmcli", "device", if (up) "disconnect" else "connect", device });
        }
        dvui.labelNoFmt(@src(), stateText(state), .{}, .{ .gravity_y = 0.5, .padding = .{} });
        top.deinit();
        const ip = address(a, device);
        if (ip.len > 0) dvui.labelNoFmt(@src(), ip, .{}, .{ .padding = .{ .y = 6 } });
    }
    if (wired == 0) ui.note(if (feed.state(0) == .waiting) "読んでいます" else "有線の口がありません。", 1);

    ui.heading("Wi-Fi", 2);
    const radio = std.mem.trim(u8, texts[1], " \n");
    var on = std.mem.eql(u8, radio, "enabled");
    if (wifi == null and on) {
        ui.note(if (feed.state(0) == .waiting) "読んでいます" else "Wi-Fi の機器がありません。", 3);
        return;
    }
    if (ui.check("Wi-Fi を使う", 4, &on)) run.act(&.{ "nmcli", "radio", "wifi", if (on) "on" else "off" });
    if (!on) return;
    if (run.nowNs() - searched > 60 * std.time.ns_per_s) search();
    const list = spots(a);
    if (list.len == 0) ui.note("近くの Wi-Fi を探しています。", 5);
    for (list, 0..) |s, i| spot(a, s, wifi.?, 200 + i);
    if (dvui.button(@src(), "探し直す", .{}, .{ .margin = .{ .y = 10 } })) search();
}

fn spot(a: std.mem.Allocator, s: Spot, device: []const u8, idx: usize) void {
    var c = ui.card(idx);
    defer c.deinit();
    const saved = savedFor(a, s.ssid);
    const open = s.security.len == 0;
    const trying = connecting(a, s.ssid);
    const asked = asking_n > 0 and std.mem.eql(u8, asking[0..asking_n], s.ssid);
    {
        var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer line.deinit();
        if (s.active) {
            if (dvui.button(@src(), "切る", .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window })) run.act(&.{ "nmcli", "device", "disconnect", device });
        } else if (!asked and !trying and dvui.button(@src(), "つなぐ", .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window })) {
            run.say("");
            stopAsking();
            if (saved) |uuid| {
                run.act(&.{ "nmcli", "connection", "up", "uuid", uuid });
            } else if (open) {
                run.act(&.{ "nmcli", "device", "wifi", "connect", s.ssid });
            } else if (s.ssid.len <= asking.len) {
                @memcpy(asking[0..s.ssid.len], s.ssid);
                asking_n = s.ssid.len;
            }
        }
        if (saved) |uuid| if (tamamo_theme.ui.pressTwice(@src(), uuid, "登録を消す", "もう一度押すと消す", .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window })) run.act(&.{ "nmcli", "connection", "delete", "uuid", uuid });
        var box = dvui.box(@src(), .{}, .{ .expand = .horizontal, .gravity_y = 0.5 });
        defer box.deinit();
        dvui.labelNoFmt(@src(), s.ssid, .{}, .{ .padding = .{} });
        const about = std.fmt.allocPrint(a, "{s}電波 {d} %・{s}", .{ if (trying) "つないでいます・" else if (s.active) "つながっています・" else "", s.signal, if (open) "パスワードなし" else s.security }) catch return;
        dvui.labelNoFmt(@src(), about, .{}, .{ .padding = .{ .y = 3 }, .font = dvui.themeGet().font_body.withSize(13) });
        if (s.active) dvui.labelNoFmt(@src(), address(a, device), .{}, .{ .padding = .{ .y = 3 }, .font = dvui.themeGet().font_body.withSize(13) });
    }
    if (!asked) return;
    var line = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .y = 8 } });
    defer line.deinit();
    var cancel = dvui.button(@src(), "やめる", .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .window });
    var go = dvui.button(@src(), "つなぐ", .{}, .{ .gravity_x = 1, .gravity_y = 0.5, .style = .highlight });
    var te = dvui.textEntry(@src(), .{ .text = .{ .buffer = &password }, .password_char = "•", .placeholder = "パスワード" }, .{ .expand = .horizontal, .gravity_y = 0.5 });
    if (dvui.firstFrame(te.data().id)) dvui.focusWidget(te.data().id, null, null);
    if (te.enter_pressed) go = true;
    for (dvui.events()) |*e| if (!e.handled and e.evt == .key and e.evt.key.action == .down and e.evt.key.code == .escape) {
        e.handled = true;
        cancel = true;
    };
    const typed = te.getText();
    if (go and typed.len > 0) {
        const input = std.fmt.allocPrint(a, "{s}\n", .{typed}) catch return;
        run.steps(&.{.{
            .argv = &.{ "env", "LC_ALL=C.UTF-8", "nmcli", "--ask", "device", "wifi", "connect", s.ssid },
            .input = input,
            .once = .{ .text = "are required to access", .otherwise = "つながりませんでした。パスワードが違うようです。" },
            .made = .{ .list = &.{ "nmcli", "-t", "-f", "UUID", "connection", "show" }, .remove = &.{ "nmcli", "connection", "delete", "uuid" } },
        }}, &joined);
        std.crypto.secureZero(u8, input);
    }
    te.deinit();
    if (cancel or (go and typed.len > 0)) stopAsking();
}
