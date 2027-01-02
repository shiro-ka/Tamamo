const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    const mod = kit.module(b.path("src/main.zig"), &.{ "dvui", "tamamo_theme", "tamamo_look", "tamamo_desktop", "tamamo_config" });
    mod.addImport("ghostty-vt", b.dependency("ghostty", .{ .target = kit.target, .optimize = kit.optimize, .@"app-runtime" = .none }).module("ghostty-vt"));
    kit.install("tamamo-term", mod, &.{});
    kit.tests(&.{ "src/pty.zig", "src/url.zig", "src/shell.zig" }, &.{});
}
