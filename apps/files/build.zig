const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    _ = kit.program("tamamo-files", "src/main.zig", &.{ "dvui", "tamamo_theme", "tamamo_config", "tamamo_entry" });
    kit.tests(&.{ "src/userdirs.zig", "src/fileops.zig", "src/transfer.zig", "src/archive.zig", "src/apps.zig", "src/thumbs.zig", "src/clip.zig" }, &.{});
}
