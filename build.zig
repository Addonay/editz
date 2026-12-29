const std = @import("std");

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    const target = b.standardTargetOptions(.{});
        
    const mod = b.createModule(.{
       .root_source_file = b.path("src/main.zig"),
       .optimize = optimize,
       .target = target,
       .strip = optimize != .debug,
    });
        
    const exe = b.addExecutable(.{
        .name = "editz",
        .root_module = mod,
    });
    
        
    b.installArtifact(exe);

    // --- run step ----------------------------------------------------------------
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.addPassthruArgs();
    run_cmd.step.dependOn(b.getInstallStep());
        
    const run_step = b.step("run", "Run stuff");
    run_step.dependOn(&run_cmd.step);

    // --- test step ---------------------------------------------------------------
    const tests = b.addTest(.{
        .root_module = mod,
        .test_runner = .{ .path = b.path("test_runner.zig"), .mode = .simple }
    });

    const test_cmd = b.addRunArtifact(tests);
    test_cmd.step.dependOn(b.getInstallStep());

    const test_step = b.step("test", "run tests");
    test_step.dependOn(&test_cmd.step);
}
