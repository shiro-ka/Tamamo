const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    _ = kit.program("tamamo-panel", "src/main.zig", &.{ "dvui", "tamamo_theme", "tamamo_config", "tamamo_wl", "tamamo_entry", "tamamo_link", "tamamo_popup", "tamamo_secret", "tamamo_desktop", "tamamo_panel", "tamamo_ring", "tamamo_look", "tamamo_icons", "tamamo_pins", "tamamo_shelf", "tamamo_patch", "tamamo_orbit" });
    kit.tests(&.{"src/timer.zig"}, &.{ "dvui", "tamamo_desktop" });
    kit.tests(&.{"src/clock.zig"}, &.{ "dvui", "tamamo_theme", "tamamo_panel" });
    kit.tests(&.{ "src/notify.zig", "src/tray.zig", "src/watcher.zig", "src/preview.zig", "src/gpu.zig", "src/live.zig", "src/clip.zig", "src/order.zig", "src/media.zig" }, &.{ "tamamo_config", "tamamo_entry" });
    kit.check(kit.part("tamamo_orbit"));
}
