const std = @import("std");
const Scanner = @import("wayland").Scanner;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const link_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_link", .{}).path("src/link.zig"), .target = target, .optimize = optimize, .link_libc = true });
    const config_mod = b.createModule(.{ .root_source_file = b.dependency("tamamo_config", .{}).path("src/config.zig"), .target = target, .optimize = optimize, .link_libc = true });

    const scanner = Scanner.create(b, .{
        .wayland_xml = b.path("protocol/wayland.xml"),
        .wayland_protocols = b.path("protocol"),
    });
    scanner.addCustomProtocol(b.path("protocol/river-window-management-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-xkb-bindings-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-layer-shell-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/wlr-virtual-pointer-unstable-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/virtual-keyboard-unstable-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-input-management-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-libinput-config-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/viewporter.xml"));
    scanner.addCustomProtocol(b.path("protocol/single-pixel-buffer-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/tablet-v2.xml"));
    scanner.addCustomProtocol(b.path("protocol/cursor-shape-v1.xml"));
    scanner.generate("wl_compositor", 4);
    scanner.generate("wl_subcompositor", 1);
    scanner.generate("wl_shm", 1);
    scanner.generate("wp_viewporter", 1);
    scanner.generate("wp_single_pixel_buffer_manager_v1", 1);
    scanner.generate("zwp_tablet_manager_v2", 1);
    scanner.generate("wp_cursor_shape_manager_v1", 1);
    scanner.generate("wl_output", 4);
    scanner.generate("wl_seat", 5);
    scanner.generate("river_input_manager_v1", 1);
    scanner.generate("river_libinput_config_v1", 1);
    scanner.generate("zwlr_virtual_pointer_manager_v1", 1);
    scanner.generate("zwp_virtual_keyboard_manager_v1", 1);
    scanner.generate("river_window_manager_v1", 4);
    scanner.generate("river_xkb_bindings_v1", 3);
    scanner.generate("river_layer_shell_v1", 1);

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .link_libc = true,
        .imports = &.{
            .{ .name = "wayland", .module = b.createModule(.{ .root_source_file = scanner.result, .target = target, .optimize = optimize }) },
            .{ .name = "tamamo_link", .module = link_mod },
            .{ .name = "tamamo_desktop", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_desktop", .{}).path("src/desktop.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "tamamo_config", .module = config_mod }} }) },
            .{ .name = "ring", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_ring", .{}).path("src/ring.zig"), .target = target, .optimize = optimize, .link_libc = true, .imports = &.{ .{ .name = "tamamo_config", .module = config_mod }, .{ .name = "tamamo_link", .module = link_mod } } }) },
            .{ .name = "tokens", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_theme", .{}).path("src/tokens.zig") }) },
        },
    });
    mod.linkSystemLibrary("wayland-client", .{});
    b.installArtifact(b.addExecutable(.{ .name = "tamamo-wm", .root_module = mod }));

    const test_step = b.step("test", "");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);
    for ([_]std.Build.LazyPath{ b.path("src/tree.zig"), b.path("src/kde_input.zig"), b.dependency("tamamo_desktop", .{}).path("src/desktop.zig"), b.dependency("tamamo_ring", .{}).path("src/ring.zig"), b.dependency("tamamo_config", .{}).path("src/config.zig"), b.dependency("tamamo_link", .{}).path("src/link.zig") }) |path| {
        const t = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = path,
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{ .{ .name = "tamamo_config", .module = config_mod }, .{ .name = "tamamo_link", .module = link_mod } },
        }) });
        test_step.dependOn(&b.addRunArtifact(t).step);
    }
}
