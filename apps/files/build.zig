const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    const uses = &.{ "dvui", "tamamo_theme", "tamamo_look", "tamamo_desktop", "tamamo_config", "tamamo_entry" };
    _ = kit.program("tamamo-files", "src/main.zig", uses);
    kit.tests(&.{ "src/userdirs.zig", "src/fileops.zig", "src/transfer.zig", "src/archive.zig", "src/apps.zig", "src/thumbs.zig", "src/clip.zig", "src/away.zig" }, &.{});
    kit.tests(&.{ "src/parts.zig", "src/main.zig" }, uses);
}
