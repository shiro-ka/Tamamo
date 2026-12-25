const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const system_sdl = b.systemIntegrationOption("sdl3", .{});
    const sdl_lib = if (system_sdl) null else if (b.lazyDependency("sdl3", .{ .target = target, .optimize = optimize })) |d| d.artifact("SDL3") else return;

    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });
    if (sdl_lib) |l| c.addIncludePath(l.getEmittedIncludeTree()) else c.addSystemIncludePath(.{ .cwd_relative = "/usr/include" });

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "c", .module = c.createModule() },
            .{ .name = "tamamo_wl", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_wl", .{}).path("src/layer.zig"), .imports = &.{.{ .name = "tamamo_link", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_link", .{}).path("src/link.zig"), .target = target, .optimize = optimize, .link_libc = true }) }} }) },
            .{ .name = "tamamo_config", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_config", .{}).path("src/config.zig"), .target = target, .optimize = optimize, .link_libc = true }) },
            .{ .name = "tamamo_tokens", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_theme", .{}).path("src/tokens.zig") }) },
        },
    });
    if (sdl_lib) |l| mod.linkLibrary(l) else {
        mod.link_libc = true;
        mod.linkSystemLibrary("SDL3", .{});
    }

    const exe = b.addExecutable(.{ .name = "tamamo-tank", .root_module = mod });
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "").dependOn(&run_tests.step);
}
