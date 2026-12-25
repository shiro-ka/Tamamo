const std = @import("std");

pub fn build(b: *std.Build) void {
    const t = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("src/tokens.zig"), .target = b.graph.host, .optimize = .debug, .link_libc = true }) });
    b.step("test", "").dependOn(&b.addRunArtifact(t).step);
}
