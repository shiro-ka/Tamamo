const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    _ = kit.program("tamamo-lock", "src/main.zig", &.{ "dvui", "tamamo_theme", "tamamo_desktop", "tamamo_secret", "tamamo_wl" });
}
