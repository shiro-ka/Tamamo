const std = @import("std");
const Scanner = @import("wayland").Scanner;

pub fn build(b: *std.Build) void {
    const kit = @import("tamamo").open(b);

    const scanner = Scanner.create(b, .{
        .wayland_xml = b.path("protocol/wayland.xml"),
        .wayland_protocols = b.path("protocol"),
    });
    scanner.addCustomProtocol(b.path("protocol/river-window-management-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-xkb-bindings-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/river-layer-shell-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/tamamo-farewell-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/wlr-virtual-pointer-unstable-v1.xml"));
    scanner.addCustomProtocol(b.path("protocol/wlr-screencopy-unstable-v1.xml"));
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
    scanner.generate("zwlr_screencopy_manager_v1", 2);
    scanner.generate("zwp_virtual_keyboard_manager_v1", 1);
    scanner.generate("river_window_manager_v1", 4);
    scanner.generate("river_xkb_bindings_v1", 3);
    scanner.generate("river_layer_shell_v1", 1);
    scanner.generate("tamamo_farewell_v1", 1);

    const uses = &.{ "tamamo_link", "tamamo_desktop", "tamamo_panel", "tamamo_ring", "tamamo_tokens" };
    const mod = kit.module(b.path("src/main.zig"), uses);
    mod.addImport("wayland", kit.module(scanner.result, &.{}));
    mod.linkSystemLibrary("wayland-client", .{});
    kit.install("tamamo-wm", mod, &.{b.dependency("wayland", .{}).builder});
    kit.check(mod);
    kit.tests(&.{ "src/tree.zig", "src/game.zig", "src/skin.zig", "src/kde_input.zig" }, uses);
}
