const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const exe = b.addExecutable(.{
        .name = "external-consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    // The two lines from the README's Install section.
    const torn = b.dependency("torn_zig_sdk", .{ .target = target, .optimize = optimize });
    exe.root_module.addImport("torn", torn.module("torn"));
    b.step("run", "Run a mocked typed batch using the fetched package").dependOn(&b.addRunArtifact(exe).step);
}
