const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const dvui_dep = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 });
    const dvui_mod = dvui_dep.module("dvui_sdl3");
    @import("tamamo_dvui").patch(b, dvui_dep, dvui_mod);
    const link_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_link", .{}).path("src/link.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const config_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_config", .{}).path("src/config.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const theme_mod = b.createModule(.{
        .root_source_file = b.dependency("tamamo_theme", .{}).path("src/theme.zig"),
        .imports = &.{ .{ .name = "dvui", .module = dvui_mod }, .{ .name = "tamamo_config", .module = config_mod } },
    });
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .imports = &.{
            .{ .name = "dvui", .module = dvui_mod },
            .{ .name = "tamamo_theme", .module = theme_mod },
            .{ .name = "tamamo_config", .module = config_mod },
            .{ .name = "tamamo_link", .module = link_mod },
            .{ .name = "tamamo_desktop", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_desktop", .{}).path("src/desktop.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "tamamo_config", .module = config_mod }} }) },
            .{ .name = "tamamo_ring", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_ring", .{}).path("src/ring.zig"), .target = target, .optimize = optimize, .imports = &.{ .{ .name = "tamamo_config", .module = config_mod }, .{ .name = "tamamo_link", .module = link_mod } } }) },
        },
    });
    b.installArtifact(b.addExecutable(.{ .name = "tamamo-settings", .root_module = mod }));

    const test_step = b.step("test", "");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);
}
