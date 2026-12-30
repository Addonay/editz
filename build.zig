const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const opts = .{ .target = target, .optimize = optimize };
    const zer0 = b.dependency("zer0", opts);
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
    });
    mod.addImport("zer0", zer0.module("zer0"));
    mod.addImport("gpu", zer0.module("gpu"));
    mod.addImport("zafi", b.dependency("zafi", opts).module("zafi"));
    mod.addImport("cozmic", b.dependency("cozmic", .{
        .target = target,
        .optimize = optimize,
        .@"system-libs" = true,
    }).module("cozmic"));

    const exe = b.addExecutable(.{ .name = "editz", .root_module = mod });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    run.step.dependOn(b.getInstallStep());
    b.step("run", "Open the native editor").dependOn(&run.step);
    const tests = b.addTest(.{ .root_module = mod });
    b.step("test", "Run editor tests").dependOn(&b.addRunArtifact(tests).step);
}
