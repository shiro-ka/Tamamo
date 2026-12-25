const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const dvui_dep = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 });

    const dvui_mod = dvui_dep.module("dvui_sdl3");
    @import("tamamo_dvui").patch(b, dvui_dep, dvui_mod);
    const entry_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_entry", .{}).path("src/entry.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const config_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_config", .{}).path("src/config.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const theme_mod = b.createModule(.{
        .root_source_file = b.dependency("tamamo_theme", .{}).path("src/theme.zig"),
        .imports = &.{ .{ .name = "dvui", .module = dvui_mod }, .{ .name = "tamamo_config", .module = config_mod } },
    });

    const exe = b.addExecutable(.{
        .name = "tamamo-files",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = optimize != .debug,
            .imports = &.{
                .{ .name = "dvui", .module = dvui_mod },
                .{ .name = "tamamo_theme", .module = theme_mod },
                .{ .name = "tamamo_config", .module = config_mod },
                .{ .name = "tamamo_entry", .module = entry_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const test_step = b.step("test", "");
    for ([_][]const u8{ "src/userdirs.zig", "src/fileops.zig", "src/transfer.zig", "src/archive.zig", "src/apps.zig", "src/thumbs.zig", "src/clip.zig" }) |file| {
        const t = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(file),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }) });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = entry_mod })).step);
}
