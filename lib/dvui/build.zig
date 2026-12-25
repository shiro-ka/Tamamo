const std = @import("std");

pub fn build(b: *std.Build) void {
    const t = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("clusters.zig"), .target = b.graph.host, .optimize = .debug, .link_libc = true }) });
    b.step("test", "").dependOn(&b.addRunArtifact(t).step);
}

const changed = [_][]const u8{ "FontCache.zig", "render.zig", "widgets/TextEntryWidget.zig", "widgets/TextLayoutWidget.zig" };

pub fn patch(b: *std.Build, dvui: *std.Build.Dependency, module: *std.Build.Module) void {
    const here = b.dependencyFromBuildZig(@This(), .{});
    const tool = b.addExecutable(.{ .name = "patch-dvui", .root_module = b.createModule(.{ .root_source_file = here.path("patch.zig"), .target = b.graph.host, .optimize = .debug }) });
    const files = b.addWriteFiles();
    _ = files.addCopyDirectory(dvui.path("src"), "src", .{ .exclude_extensions = &changed });
    for (changed) |name| {
        const run = b.addRunArtifact(tool);
        run.addArg(name);
        run.addFileArg(dvui.path(b.fmt("src/{s}", .{name})));
        _ = files.addCopyFile(run.addOutputFileArg(std.fs.path.basename(name)), b.fmt("src/{s}", .{name}));
    }
    for ([_][]const u8{ "outside.zig", "clusters.zig" }) |name| _ = files.addCopyFile(here.path(name), b.fmt("src/{s}", .{name}));
    module.root_source_file = files.getDirectory().path(b, "src/dvui.zig");
}
