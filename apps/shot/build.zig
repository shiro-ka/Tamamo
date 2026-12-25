const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    _ = kit.program("tamamo-shot", "src/main.zig", &.{ "dvui", "tamamo_theme", "tamamo_wl", "tamamo_popup" });
    kit.tests(&.{"src/area.zig"}, &.{});
}
