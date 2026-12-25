const std = @import("std");
const dvui = @import("dvui");
const theme = @import("theme.zig");
const app = @import("app.zig");

pub const MenuItem = struct { text: []const u8, on: bool = true };

pub var menu_open = false;

pub fn contextMenu(src: std.builtin.SourceLocation, rect: dvui.Rect.Physical, items: []const MenuItem) ?usize {
    const ctx = dvui.context(src, .{ .rect = rect }, .{});
    defer ctx.deinit();
    const left = app.lostFocus();
    const at = ctx.activePoint();
    menu_open = at != null;
    var menu = dvui.floatingMenu(@src(), .{ .from = dvui.Rect.Natural.fromPoint(at orelse return null) }, .{});
    defer menu.deinit();
    if (left) menu.menu.close_chain(.unintentional);
    const font = dvui.themeGet().font_body.withSize(theme.current.font_size - 2);
    var chosen: ?usize = null;
    for (items, 0..) |item, i| {
        if (!item.on) {
            dvui.labelNoFmt(@src(), item.text, .{}, .{ .id_extra = i, .expand = .horizontal, .font = font, .padding = .all(6), .color_text = .{ .color = theme.current.text_disabled } });
        } else if (dvui.menuItemLabel(@src(), item.text, .{}, .{ .id_extra = i, .expand = .horizontal, .font = font }) != null) {
            chosen = i;
            menu.close();
        }
    }
    return chosen;
}

var armed_key: u64 = 0;
var armed_until: i128 = 0;

pub fn pressTwice(src: std.builtin.SourceLocation, key: []const u8, text: []const u8, again: []const u8, opts: dvui.Options) bool {
    const own = std.hash.Wyhash.hash(src.line, key) | 1;
    const now = dvui.frameTimeNS();
    const armed = armed_key == own and now < armed_until;
    var look = opts;
    if (armed) {
        look.style = .err;
        dvui.timer(dvui.parentGet().extendId(src, opts.idExtra()), @intCast(@divTrunc(armed_until - now, std.time.ns_per_us) + 1));
    }
    if (!dvui.button(src, if (armed) again else text, .{ .draw_focus = false }, look)) return false;
    armed_key = if (armed) 0 else own;
    armed_until = now + 5 * std.time.ns_per_s;
    dvui.refresh(null, @src(), null);
    return armed;
}
