const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const dvui_dep = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 });
    const dvui_mod = dvui_dep.module("dvui_sdl3");
    @import("tamamo_dvui").patch(b, dvui_dep, dvui_mod);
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
        .link_libc = true,
        .imports = &.{
            .{ .name = "dvui", .module = dvui_mod },
            .{ .name = "tamamo_theme", .module = theme_mod },
            .{ .name = "clusters", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_dvui", .{}).path("clusters.zig") }) },
        },
    });
    b.installArtifact(b.addExecutable(.{ .name = "tamamo-edit", .root_module = mod }));

    const test_step = b.step("test", "");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/syntax.zig"),
        .target = target,
        .optimize = optimize,
    }) })).step);
}
