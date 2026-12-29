const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    const uses = &.{ "dvui", "tamamo_theme", "tamamo_look", "tamamo_clusters" };
    _ = kit.program("tamamo-edit", "src/main.zig", uses);
    kit.tests(&.{ "src/main.zig", "src/syntax.zig" }, uses);
}
