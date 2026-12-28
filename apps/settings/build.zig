const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    const uses = &.{ "dvui", "tamamo_theme", "tamamo_look", "tamamo_config", "tamamo_link", "tamamo_desktop", "tamamo_panel", "tamamo_patch", "tamamo_orbit", "tamamo_ring", "tamamo_icons", "tamamo_pins", "tamamo_shelf" };
    _ = kit.program("tamamo-settings", "src/main.zig", uses);
    kit.tests(&.{"src/main.zig"}, uses);
}
