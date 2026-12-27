const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const config = @import("tamamo_panel");

const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};
pub extern "c" fn time(t: ?*i64) i64;
extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

const days = [_][]const u8{ "日", "月", "火", "水", "木", "金", "土" };

fn hourText(buf: []u8, hour: u32, form: config.ClockForm, zero: bool) []const u8 {
    const h = if (form == .h24) hour else (hour + 11) % 12 + 1;
    const text = if (zero) std.fmt.bufPrint(buf, "{d:0>2}", .{h}) else std.fmt.bufPrint(buf, "{d}", .{h});
    return text catch "";
}

fn halfText(hour: u32, form: config.ClockForm) ?[]const u8 {
    if (form != .h12_ampm) return null;
    return if (hour < 12) "AM" else "PM";
}

fn fitted(font: dvui.Font, room: f32) dvui.Font {
    var f = font;
    while (f.size > 6 and f.textSize("00:00").w > room) f = f.withSize(f.size - 0.5);
    return f;
}

fn put(text: []const u8, idx: usize, font: dvui.Font, color: ?dvui.Color, vertical: bool, drop: f32) void {
    var o: dvui.Options = .{ .id_extra = idx, .font = font, .padding = .{} };
    if (color) |v| o.color_text = .{ .color = v };
    if (vertical) {
        o.gravity_x = 0.5;
    } else {
        o.gravity_y = 0.5;
        o.margin = .{ .x = if (idx == 0) 0 else 5, .y = drop };
    }
    dvui.labelNoFmt(@src(), text, .{}, o);
}

pub fn show(set: config.Settings, id: dvui.Id) void {
    var now = time(null);
    var tm: Tm = undefined;
    if (localtime_r(&now, &tm) == null) return;
    if (dvui.timerDoneOrNone(id)) dvui.timer(id, @max(1, 60 - tm.sec) * std.time.us_per_s);

    const vertical = set.vertical();
    const hour: u32 = @intCast(tm.hour);
    var hour_buf: [8]u8 = undefined;
    var min_buf: [8]u8 = undefined;
    var line_buf: [16]u8 = undefined;
    var date_buf: [16]u8 = undefined;
    const h = hourText(&hour_buf, hour, set.clock_form, set.clock_zero);
    const m = std.fmt.bufPrint(&min_buf, "{d:0>2}", .{@as(u32, @intCast(tm.min))}) catch return;
    const line = std.fmt.bufPrint(&line_buf, "{s}:{s}", .{ h, m }) catch return;
    const date = std.fmt.bufPrint(&date_buf, "{d}/{d}", .{ @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)) }) catch return;
    const half = halfText(hour, set.clock_form);

    const full = dvui.themeGet().font_body.withSize(@floatFromInt(std.math.clamp(set.clock_size, 6, 64)));
    const room: f32 = @as(f32, @floatFromInt(set.size)) - 8;
    const big = if (vertical and set.clock_way == .line) fitted(full, room) else full;
    const small = full.withSize(@max(7, full.size * 0.7));
    const note = tamamo_theme.current.text_note;

    var box = dvui.box(@src(), .{ .dir = if (vertical) .vertical else .horizontal }, .{ .gravity_x = 0.5, .gravity_y = 0.5 });
    defer box.deinit();

    const drop = if (vertical) 0 else (big.textHeight() - small.textHeight()) * 0.6;
    if (half) |t| if (vertical and set.clock_mark == .above) put(t, 1, small, note, true, 0);
    if (vertical and set.clock_way == .stack) {
        put(h, 0, big, null, true, 0);
        put(m, 2, big, null, true, 0);
    } else put(line, 0, big, null, vertical, 0);
    if (half) |t| if (!vertical or set.clock_mark == .below) put(t, 3, small, note, vertical, drop);
    if (set.clock_date != .none) put(date, 4, small, note, vertical, drop);
    if (set.clock_date == .weekday) put(days[@intCast(tm.wday)], 5, small, note, vertical, drop);
}

pub fn showDate(set: config.Settings, id: dvui.Id) void {
    var now = time(null);
    var tm: Tm = undefined;
    if (localtime_r(&now, &tm) == null) return;
    if (dvui.timerDoneOrNone(id)) dvui.timer(id, @max(1, 60 - tm.sec) * std.time.us_per_s);
    var buf: [16]u8 = undefined;
    const date = std.fmt.bufPrint(&buf, "{d}/{d}", .{ @as(u32, @intCast(tm.mon + 1)), @as(u32, @intCast(tm.mday)) }) catch return;
    const full = dvui.themeGet().font_body.withSize(@floatFromInt(std.math.clamp(set.clock_size, 6, 64)));
    const room: f32 = @as(f32, @floatFromInt(set.size)) - 8;
    dvui.labelNoFmt(@src(), date, .{}, .{ .font = if (set.vertical()) fitted(full, room) else full, .gravity_x = 0.5, .gravity_y = 0.5, .padding = .{} });
}

test "hour" {
    var buf: [8]u8 = undefined;
    const eq = std.testing.expectEqualStrings;
    try eq("09", hourText(&buf, 9, .h24, true));
    try eq("9", hourText(&buf, 9, .h24, false));
    try eq("00", hourText(&buf, 0, .h24, true));
    try eq("0", hourText(&buf, 0, .h24, false));
    try eq("12", hourText(&buf, 0, .h12, false));
    try eq("12", hourText(&buf, 12, .h12, true));
    try eq("9", hourText(&buf, 21, .h12_ampm, false));
    try eq("09", hourText(&buf, 21, .h12_ampm, true));
}

test "half" {
    try std.testing.expect(halfText(9, .h12) == null);
    try std.testing.expectEqualStrings("AM", halfText(0, .h12_ampm).?);
    try std.testing.expectEqualStrings("AM", halfText(11, .h12_ampm).?);
    try std.testing.expectEqualStrings("PM", halfText(12, .h12_ampm).?);
}
