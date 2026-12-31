const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    const mod = kit.program("tamamo-term", "src/main.zig", &.{ "dvui", "tamamo_theme", "tamamo_look", "tamamo_desktop", "tamamo_config" });
    mod.addImport("ghostty-vt", b.dependency("ghostty", .{ .target = kit.target, .optimize = kit.optimize, .@"app-runtime" = .none }).module("ghostty-vt"));
    kit.tests(&.{ "src/pty.zig", "src/url.zig", "src/shell.zig" }, &.{});
}
