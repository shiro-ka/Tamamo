const std = @import("std");

pub const Choice = struct {
    left_handed: ?bool = null,
    natural_scroll: ?bool = null,
    middle_emulation: ?bool = null,
    tap: ?bool = null,
    drag: ?bool = null,
    dwt: ?bool = null,
    speed: ?f64 = null,
    profile: ?u32 = null,
    scroll_method: ?u32 = null,
    scroll_button: ?u32 = null,
    click_method: ?u32 = null,
    scroll_factor: ?f64 = null,
};

fn flag(value: []const u8) ?bool {
    for ([_][]const u8{ "true", "1", "on", "yes" }) |t| if (std.ascii.eqlIgnoreCase(value, t)) return true;
    for ([_][]const u8{ "false", "0", "off", "no" }) |t| if (std.ascii.eqlIgnoreCase(value, t)) return false;
    return null;
}

fn number(comptime T: type, value: []const u8) ?T {
    return if (@typeInfo(T) == .float) std.fmt.parseFloat(T, value) catch null else std.fmt.parseInt(T, value, 10) catch null;
}

fn sameName(raw: []const u8, name: []const u8) bool {
    var i: usize = 0;
    var n: usize = 0;
    while (i < raw.len) : (n += 1) {
        var ch = raw[i];
        i += 1;
        if (ch == '\\' and i < raw.len) {
            if (raw[i] == 'x' and i + 2 < raw.len) {
                ch = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch return false;
                i += 3;
            } else {
                ch = switch (raw[i]) {
                    's' => ' ',
                    't' => '\t',
                    else => |c| c,
                };
                i += 1;
            }
        }
        if (n >= name.len or name[n] != ch) return false;
    }
    return n == name.len;
}

fn groupIs(line: []const u8, name: []const u8) bool {
    if (line.len < 2 or line[line.len - 1] != ']') return false;
    var parts = std.mem.splitSequence(u8, line[1 .. line.len - 1], "][");
    if (!std.mem.eql(u8, parts.first(), "Libinput")) return false;
    _ = std.fmt.parseInt(u32, parts.next() orelse return false, 10) catch return false;
    _ = std.fmt.parseInt(u32, parts.next() orelse return false, 10) catch return false;
    return sameName(parts.rest(), name);
}

pub fn find(text: []const u8, name: []const u8) Choice {
    var out: Choice = .{};
    var on = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            on = groupIs(line, name);
            continue;
        }
        if (!on) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " ");
        const value = std.mem.trim(u8, line[eq + 1 ..], " ");
        const is = struct {
            fn is(a: []const u8, b: []const u8) bool {
                return std.mem.eql(u8, a, b);
            }
        }.is;
        if (is(key, "LeftHanded")) out.left_handed = flag(value);
        if (is(key, "NaturalScroll")) out.natural_scroll = flag(value);
        if (is(key, "MiddleButtonEmulation")) out.middle_emulation = flag(value);
        if (is(key, "TapToClick")) out.tap = flag(value);
        if (is(key, "TapAndDrag")) out.drag = flag(value);
        if (is(key, "DisableWhileTyping")) out.dwt = flag(value);
        if (is(key, "PointerAcceleration")) out.speed = number(f64, value);
        if (is(key, "PointerAccelerationProfile")) out.profile = number(u32, value);
        if (is(key, "ScrollMethod")) out.scroll_method = number(u32, value);
        if (is(key, "ScrollButton")) out.scroll_button = number(u32, value);
        if (is(key, "ClickMethod")) out.click_method = number(u32, value);
        if (is(key, "ScrollFactor")) out.scroll_factor = number(f64, value);
    }
    return out;
}

const sample =
    \\[Keyboard]
    \\RepeatDelay=300
    \\
    \\[Libinput][1390][398][ELECOM TrackBall Mouse DEFT Pro]
    \\LeftHanded=true
    \\PointerAcceleration=-0.400
    \\PointerAccelerationProfile=1
    \\
    \\[Libinput][1133][16511][Logitech \x5bG\x5d]
    \\NaturalScroll=true
    \\
;

test "settings are found by device name" {
    const a = find(sample, "ELECOM TrackBall Mouse DEFT Pro");
    try std.testing.expectEqual(true, a.left_handed.?);
    try std.testing.expectEqual(@as(f64, -0.4), a.speed.?);
    try std.testing.expectEqual(@as(u32, 1), a.profile.?);
    try std.testing.expect(a.natural_scroll == null);
}

test "escaped names match and others stay untouched" {
    try std.testing.expect(find(sample, "Logitech [G]").natural_scroll.?);
    try std.testing.expectEqual(Choice{}, find(sample, "ELECOM"));
}
