const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    _ = kit.program("tamamo-panel", "src/main.zig", &.{ "dvui", "tamamo_theme", "tamamo_config", "tamamo_wl", "tamamo_entry", "tamamo_link", "tamamo_popup", "tamamo_secret", "tamamo_desktop", "tamamo_ring" });
    _ = kit.program("tamamo-panel-settings", "src/settings_app.zig", &.{ "dvui", "tamamo_theme", "tamamo_config" });
    kit.tests(&.{"src/timer.zig"}, &.{ "dvui", "tamamo_desktop" });
    kit.tests(&.{"src/clock.zig"}, &.{ "dvui", "tamamo_theme", "tamamo_config" });
    kit.tests(&.{ "src/notify.zig", "src/tray.zig", "src/watcher.zig", "src/preview.zig", "src/clip.zig", "src/pins.zig", "src/icons.zig", "src/config.zig" }, &.{ "tamamo_config", "tamamo_entry" });
}
