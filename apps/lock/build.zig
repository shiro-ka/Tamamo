const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const dvui_dep = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 });
    const dvui_mod = dvui_dep.module("dvui_sdl3");
    @import("tamamo_dvui").patch(b, dvui_dep, dvui_mod);
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .link_libc = true,
        .imports = &.{
            .{ .name = "dvui", .module = dvui_mod },
            .{ .name = "tamamo_theme", .module = b.createModule(.{
                .root_source_file = b.dependency("tamamo_theme", .{}).path("src/theme.zig"),
                .imports = &.{ .{ .name = "dvui", .module = dvui_mod }, .{ .name = "tamamo_config", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_config", .{}).path("src/config.zig"), .target = target, .optimize = optimize, .link_libc = true }) } },
            }) },
            .{ .name = "tamamo_secret", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_secret", .{}).path("src/secret.zig"), .target = target, .optimize = optimize }) },
            .{ .name = "tamamo_wl", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_wl", .{}).path("src/layer.zig"), .link_libc = true, .target = target, .optimize = optimize, .imports = &.{.{ .name = "tamamo_link", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_link", .{}).path("src/link.zig"), .target = target, .optimize = optimize, .link_libc = true }) }} }) },
        },
    });
    b.installArtifact(b.addExecutable(.{ .name = "tamamo-lock", .root_module = mod }));
}
