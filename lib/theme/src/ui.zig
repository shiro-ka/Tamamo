const std = @import("std");
const dvui = @import("dvui");
const theme = @import("theme.zig");
const app = @import("app.zig");

pub fn small() dvui.Font {
    const f = dvui.themeGet().font_body;
    return f.withSize(@max(9, f.size - 2));
}

pub fn fine() dvui.Font {
    const f = dvui.themeGet().font_body;
    return f.withSize(@max(9, f.size - 3));
}

pub fn page(src: std.builtin.SourceLocation) *dvui.BoxWidget {
    return dvui.box(src, .{ .dir = .vertical }, .{ .expand = .both, .background = true, .style = .window, .padding = .all(theme.current.space.edge) });
}

pub fn card(opts: dvui.Options) dvui.Options {
    return (dvui.Options{ .background = true, .style = .content, .corners = .all(theme.current.radius.card) }).override(opts);
}

pub fn choice(src: std.builtin.SourceLocation, text: []const u8, on: bool) bool {
    const gap = theme.current.space.gap;
    return dvui.button(src, text, .{ .draw_focus = false }, .{ .gravity_y = 0.5, .style = if (on) .highlight else .control, .margin = .{ .x = gap, .w = gap } });
}

pub fn chip(src: std.builtin.SourceLocation, i: usize, text: []const u8, on: bool) bool {
    const s = theme.current.space;
    return dvui.button(src, text, .{ .draw_focus = false }, .{ .id_extra = i, .style = if (on) .highlight else .control, .font = small(), .margin = .all(s.gap), .corners = .all(theme.current.radius.chip), .padding = .{ .x = s.part + 6, .y = s.part, .w = s.part + 6, .h = s.part } });
}

pub fn cross(src: std.builtin.SourceLocation, name: []const u8, opts: dvui.Options) bool {
    return dvui.buttonIcon(src, name, dvui.entypo.cross, .{ .draw_focus = false }, .{}, (dvui.Options{ .gravity_x = 1, .min_size_content = .all(12), .padding = .all(theme.current.space.part), .margin = .{} }).override(opts));
}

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
