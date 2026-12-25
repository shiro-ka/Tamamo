const std = @import("std");
const dvui = @import("dvui");
const tamamo_theme = @import("tamamo_theme");
const theme = &tamamo_theme.current;

pub const fine = tamamo_theme.ui.fine;

pub const label_w = 200;

pub fn heading(text: []const u8, idx: usize) void {
    dvui.labelNoFmt(@src(), text, .{}, .{ .id_extra = idx, .font = dvui.themeGet().font_heading, .margin = .{ .y = if (idx == 0) 0 else 18, .h = 6 }, .padding = .{} });
}

pub fn note(text: []const u8, idx: usize) void {
    var tl = dvui.textLayout(@src(), .{}, .{ .id_extra = idx, .expand = .horizontal, .background = false, .padding = .{}, .margin = .{ .y = theme.space.part, .h = theme.space.part } });
    tl.addText(text, .{});
    tl.deinit();
}

pub fn row(label: []const u8, idx: usize) *dvui.BoxWidget {
    const box = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = idx, .expand = .horizontal, .margin = .{ .y = 3, .h = 3 } });
    dvui.labelNoFmt(@src(), label, .{}, .{ .gravity_y = 0.5, .padding = .{}, .min_size_content = .{ .w = label_w }, .max_size_content = .{ .w = label_w, .h = 100 } });
    return box;
}

pub fn choose(label: []const u8, idx: usize, entries: []const []const u8, choice: *usize) bool {
    if (entries.len == 0) return false;
    if (choice.* >= entries.len) choice.* = 0;
    var r = row(label, idx);
    defer r.deinit();
    return dvui.dropdown(@src(), entries, .{ .choice = choice }, .{}, .{ .expand = .horizontal, .gravity_y = 0.5 });
}

pub fn check(label: []const u8, idx: usize, value: *bool) bool {
    return dvui.checkbox(@src(), value, label, .{ .id_extra = idx, .margin = .{ .y = 3, .h = 3 } });
}

pub fn card(idx: usize) *dvui.BoxWidget {
    return dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = idx, .expand = .horizontal, .background = true, .style = .control, .corners = .all(theme.radius.card), .padding = .all(theme.space.card + 4), .margin = .{ .y = theme.space.part, .h = theme.space.part } });
}

pub fn small(idx: usize) dvui.Options {
    return .{ .id_extra = idx, .gravity_y = 0.5, .padding = .{ .x = 10, .y = 5, .w = 10, .h = 5 }, .margin = .{ .x = theme.space.part, .w = theme.space.part } };
}
