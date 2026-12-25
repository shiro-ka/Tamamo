const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "tamamo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tamamo.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run tamamo");
    run_step.dependOn(&run_cmd.step);

    b.step("test", "").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = exe.root_module })).step);
}
