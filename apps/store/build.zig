const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    const uses = &.{ "dvui", "tamamo_theme", "tamamo_look" };
    _ = kit.program("tamamo-store", "src/main.zig", uses);
    kit.tests(&.{"src/main.zig"}, uses);
}
