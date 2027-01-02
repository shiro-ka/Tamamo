const std = @import("std");

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);
    const target = kit.target;
    const optimize = kit.optimize;

    const system_sdl = b.systemIntegrationOption("sdl3", .{});
    const sdl_lib = if (system_sdl) null else if (b.lazyDependency("sdl3", .{ .target = target, .optimize = optimize })) |d| d.artifact("SDL3") else return;

    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });
    if (sdl_lib) |l| c.addIncludePath(l.getEmittedIncludeTree()) else c.addSystemIncludePath(.{ .cwd_relative = "/usr/include" });

    const mod = kit.module(b.path("src/main.zig"), &.{ "tamamo_wl", "tamamo_config", "tamamo_tokens", "tamamo_desktop", "tamamo_panel" });
    mod.addImport("c", c.createModule());
    if (sdl_lib) |l| mod.linkLibrary(l) else mod.linkSystemLibrary("SDL3", .{});
    kit.install("tamamo-tank", mod, &.{});
    kit.tests(&.{"src/tests.zig"}, &.{});
}
