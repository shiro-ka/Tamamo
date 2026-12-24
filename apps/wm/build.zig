const std = @import("std");
const Scanner = @import("wayland").Scanner;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const scanner = Scanner.create(b, .{
        .wayland_xml = b.path("protocol/wayland.xml"),
        .wayland_protocols = b.path("protocol"),
    });
    scanner.addCustomProtocol(b.path("protocol/river-window-management-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-xkb-bindings-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-layer-shell-v1.xml"));
    scanner.generate("wl_output", 4);
    scanner.generate("river_window_manager_v1", 4);
    scanner.generate("river_xkb_bindings_v1", 2);
    scanner.generate("river_layer_shell_v1", 1);

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .link_libc = true,
        .imports = &.{
            .{ .name = "wayland", .module = b.createModule(.{ .root_source_file = scanner.result, .target = target, .optimize = optimize }) },
            .{ .name = "tokens", .module = b.createModule(.{ .root_source_file = b.dependency("tamamo_theme", .{}).path("src/tokens.zig") }) },
        },
    });
    mod.linkSystemLibrary("wayland-client", .{});
    b.installArtifact(b.addExecutable(.{ .name = "tamamo-wm", .root_module = mod }));

    const test_step = b.step("test", "");
    const t = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/tree.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    test_step.dependOn(&b.addRunArtifact(t).step);
}
