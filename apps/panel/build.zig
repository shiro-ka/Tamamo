const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const dvui_dep = b.dependency("dvui", .{ .target = target, .optimize = optimize, .backend = .sdl3 });
    const dvui_mod = dvui_dep.module("dvui_sdl3");
    @import("tamamo_dvui").patch(b, dvui_dep, dvui_mod);
    const link_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_link", .{}).path("src/link.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const entry_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_entry", .{}).path("src/entry.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const config_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_config", .{}).path("src/config.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const theme_mod = b.createModule(.{
        .root_source_file = b.dependency("tamamo_theme", .{}).path("src/theme.zig"),
        .imports = &.{ .{ .name = "dvui", .module = dvui_mod }, .{ .name = "tamamo_config", .module = config_mod } },
    });
    const wl_mod = b.createModule(.{
        .root_source_file = b.dependency("tamamo_wl", .{}).path("src/layer.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "tamamo_link", .module = link_mod }},
    });

    const exe = b.addExecutable(.{
        .name = "tamamo-panel",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = optimize != .debug,
            .imports = &.{
                .{ .name = "dvui", .module = dvui_mod },
                .{ .name = "tamamo_theme", .module = theme_mod },
                .{ .name = "tamamo_config", .module = config_mod },
                .{ .name = "tamamo_wl", .module = wl_mod },
                .{ .name = "tamamo_entry", .module = entry_mod },
                .{ .name = "tamamo_link", .module = link_mod },
                .{ .name = "tamamo_popup", .module = b.createModule(.{
                    .root_source_file = b.dependency("tamamo_popup", .{}).path("src/popup.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{ .{ .name = "dvui", .module = dvui_mod }, .{ .name = "tamamo_theme", .module = theme_mod }, .{ .name = "tamamo_wl", .module = wl_mod } },
                }) },
                .{ .name = "tamamo_secret", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_secret", .{}).path("src/secret.zig"), .target = target, .optimize = optimize }) },
                .{ .name = "tamamo_desktop", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_desktop", .{}).path("src/desktop.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "tamamo_config", .module = config_mod }} }) },
            },
        }),
    });
    b.installArtifact(exe);

    const settings = b.addExecutable(.{
        .name = "tamamo-panel-settings",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/settings_app.zig"),
            .target = target,
            .optimize = optimize,
            .strip = optimize != .debug,
            .imports = &.{
                .{ .name = "dvui", .module = dvui_mod },
                .{ .name = "tamamo_theme", .module = theme_mod },
                .{ .name = "tamamo_config", .module = config_mod },
            },
        }),
    });
    b.installArtifact(settings);

    const test_step = b.step("test", "");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/timer.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "dvui", .module = dvui_mod },
            .{ .name = "tamamo_desktop", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_desktop", .{}).path("src/desktop.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "tamamo_config", .module = config_mod }} }) },
        },
    }) })).step);
    for ([_][]const u8{ "src/notify.zig", "src/tray.zig", "src/watcher.zig", "src/preview.zig", "src/clip.zig", "src/pins.zig", "src/icons.zig", "src/config.zig" }) |file| {
        const t = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path(file),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{ .{ .name = "tamamo_config", .module = config_mod }, .{ .name = "tamamo_entry", .module = entry_mod } },
        }) });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
}
