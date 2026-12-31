const std = @import("std");
const Module = std.Build.Module;

const Part = struct { name: []const u8, file: []const u8, uses: []const []const u8 = &.{} };

const parts = [_]Part{
    .{ .name = "tamamo_config", .file = "config/src/config.zig" },
    .{ .name = "tamamo_link", .file = "link/src/link.zig" },
    .{ .name = "tamamo_entry", .file = "entry/src/entry.zig" },
    .{ .name = "tamamo_icons", .file = "icons/src/icons.zig", .uses = &.{"tamamo_entry"} },
    .{ .name = "tamamo_pins", .file = "pins/src/pins.zig", .uses = &.{"tamamo_entry"} },
    .{ .name = "tamamo_shelf", .file = "shelf/src/shelf.zig" },
    .{ .name = "tamamo_secret", .file = "secret/src/secret.zig" },
    .{ .name = "tamamo_tokens", .file = "theme/src/tokens.zig" },
    .{ .name = "tamamo_clusters", .file = "dvui/clusters.zig" },
    .{ .name = "tamamo_desktop", .file = "desktop/src/desktop.zig", .uses = &.{"tamamo_config"} },
    .{ .name = "tamamo_panel", .file = "panel/src/panel.zig", .uses = &.{"tamamo_config"} },
    .{ .name = "tamamo_ring", .file = "ring/src/ring.zig", .uses = &.{ "tamamo_config", "tamamo_link" } },
    .{ .name = "tamamo_wl", .file = "wl/src/layer.zig", .uses = &.{"tamamo_link"} },
    .{ .name = "tamamo_patch", .file = "wl/src/patch.zig" },
    .{ .name = "tamamo_theme", .file = "theme/src/theme.zig", .uses = &.{ "dvui", "tamamo_config" } },
    .{ .name = "tamamo_look", .file = "look/src/look.zig", .uses = &.{ "dvui", "tamamo_theme" } },
    .{ .name = "tamamo_orbit", .file = "orbit/src/orbit.zig", .uses = &.{ "tamamo_look", "tamamo_patch" } },
    .{ .name = "tamamo_popup", .file = "popup/src/popup.zig", .uses = &.{ "dvui", "tamamo_theme", "tamamo_wl" } },
};

pub fn build(b: *std.Build) void {
    const kit = make(b, b);
    for ([_][]const u8{ "tamamo_config", "tamamo_link", "tamamo_entry", "tamamo_tokens", "tamamo_clusters", "tamamo_desktop", "tamamo_panel", "tamamo_ring", "tamamo_icons", "tamamo_pins", "tamamo_shelf" }) |name| kit.check(kit.part(name));
}

pub fn open(b: *std.Build) *Kit {
    return make(b, b.dependencyFromBuildZig(@This(), .{}).builder);
}

fn make(b: *std.Build, here: *std.Build) *Kit {
    const kit = b.allocator.create(Kit) catch @panic("OOM");
    kit.* = .{
        .b = b,
        .here = here,
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
        .step = b.step("test", ""),
    };
    return kit;
}

pub const Kit = struct {
    b: *std.Build,
    here: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.OptimizeMode,
    step: *std.Build.Step,
    made: std.StringHashMapUnmanaged(*Module) = .empty,

    pub fn part(kit: *Kit, name: []const u8) *Module {
        if (kit.made.get(name)) |m| return m;
        const mod = if (std.mem.eql(u8, name, "dvui")) kit.dvui() else for (parts) |p| {
            if (std.mem.eql(u8, p.name, name)) break kit.module(kit.here.path(p.file), p.uses);
        } else @panic(name);
        kit.made.put(kit.b.allocator, name, mod) catch @panic("OOM");
        return mod;
    }

    pub fn module(kit: *Kit, file: std.Build.LazyPath, uses: []const []const u8) *Module {
        const mod = kit.b.createModule(.{ .root_source_file = file, .target = kit.target, .optimize = kit.optimize, .link_libc = true });
        for (uses) |name| mod.addImport(name, kit.part(name));
        return mod;
    }

    pub fn program(kit: *Kit, name: []const u8, file: []const u8, uses: []const []const u8) *Module {
        const mod = kit.module(kit.b.path(file), uses);
        mod.strip = kit.optimize != .debug;
        kit.b.installArtifact(kit.b.addExecutable(.{ .name = name, .root_module = mod }));
        return mod;
    }

    pub fn tests(kit: *Kit, files: []const []const u8, uses: []const []const u8) void {
        for (files) |file| kit.check(kit.module(kit.b.path(file), uses));
    }

    pub fn check(kit: *Kit, mod: *Module) void {
        kit.step.dependOn(&kit.b.addRunArtifact(kit.b.addTest(.{ .root_module = mod })).step);
    }

    fn dvui(kit: *Kit) *Module {
        const b = kit.b;
        const dep = kit.here.dependency("dvui", .{ .target = kit.target, .optimize = kit.optimize, .backend = .sdl3 });
        const mod = dep.module("dvui_sdl3");
        const tool = b.addExecutable(.{ .name = "patch-dvui", .root_module = b.createModule(.{ .root_source_file = kit.here.path("dvui/patch.zig"), .target = b.graph.host, .optimize = .debug }) });
        kit.patchSdl(sdlOf(mod) orelse @panic("SDL3"), tool);
        const files = b.addWriteFiles();
        const changed = [_][]const u8{ "Font.zig", "FontCache.zig", "render.zig", "Window.zig", "dvui.zig", "Rect.zig", "widgets/TextEntryWidget.zig", "widgets/TextLayoutWidget.zig" };
        _ = files.addCopyDirectory(dep.path("src"), "src", .{ .exclude_extensions = &changed });
        for (changed) |name| {
            const run = b.addRunArtifact(tool);
            run.addArg(name);
            run.addFileArg(dep.path(b.fmt("src/{s}", .{name})));
            _ = files.addCopyFile(run.addOutputFileArg(std.fs.path.basename(name)), b.fmt("src/{s}", .{name}));
        }
        for ([_][]const u8{ "outside.zig", "clusters.zig", "covers.zig" }) |name| _ = files.addCopyFile(kit.here.path(b.fmt("dvui/{s}", .{name})), b.fmt("src/{s}", .{name}));
        mod.root_source_file = files.getDirectory().path(b, "src/dvui.zig");
        return mod;
    }

    fn sdlOf(mod: *Module) ?*Module {
        for (mod.import_table.values()) |m| for (m.link_objects.items) |o| {
            if (o == .other_step and std.mem.eql(u8, o.other_step.name, "SDL3")) return o.other_step.root_module;
        };
        return null;
    }

    fn patchSdl(kit: *Kit, sdl: *Module, tool: *std.Build.Step.Compile) void {
        const name = "video/wayland/SDL_waylandevents.c";
        for (sdl.link_objects.items) |o| {
            if (o != .c_source_files) continue;
            const list = o.c_source_files;
            for (list.files, 0..) |file, i| {
                if (!std.mem.eql(u8, file, name)) continue;
                const run = kit.b.addRunArtifact(tool);
                run.addArg(name);
                run.addFileArg(list.root.path(kit.b, name));
                const ours = run.addOutputFileArg(std.fs.path.basename(name));
                list.files = std.mem.concat(kit.b.allocator, []const u8, &.{ list.files[0..i], list.files[i + 1 ..] }) catch @panic("OOM");
                sdl.addIncludePath(list.root.path(kit.b, std.fs.path.dirname(name).?));
                sdl.addCSourceFile(.{ .file = ours, .flags = list.flags });
                return;
            }
        }
        @panic(name);
    }
};
