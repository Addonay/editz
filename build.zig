const std = @import("std");

const Program = struct {
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    about: *std.Build.Step.Options,

    fn module(p: Program, optimize: std.lang.OptimizeMode) *std.Build.Module {
        const b = p.b;
        // The libraries are most of the program. Building them small saves 1.5 MB
        // for a little more work while scrolling (3.5 instead of 3% of one core).
        const parts: std.lang.OptimizeMode = if (optimize == .fast) .small else optimize;
        const opts = .{ .target = p.target, .optimize = parts };
        const mod = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = p.target,
            .optimize = optimize,
            .strip = optimize != .debug,
        });
        mod.addOptions("build", p.about);
        mod.addAnonymousImport("editz.desktop", .{ .root_source_file = b.path("assets/dev.editz.Editz.desktop") });
        for ([_]u16{ 16, 32, 48, 64, 128, 256, 512 }) |side| {
            mod.addAnonymousImport(b.fmt("icon-{d}", .{side}), .{ .root_source_file = b.path(b.fmt("assets/icons/{d}.png", .{side})) });
        }
        // The same options for each, so that zer0 and the editor share one copy.
        // It brings its own HarfBuzz: that of the system cannot paint the emoji
        // that Fedora has, and may not be there.
        const zer0 = b.dependency("zer0", .{ .target = p.target, .optimize = parts, .@"system-libs" = false }).module("zer0");
        mod.addImport("zer0", zer0);
        for ([_][]const u8{ "gpu", "zafi", "wuffz", "zvg" }) |name| {
            mod.addImport(name, b.dependency(name, opts).module(name));
        }
        // zer0 asks for older ones, and there can only be one copy of each.
        for ([_][]const u8{ "zafi", "zvg" }) |name| zer0.addImport(name, mod.import_table.get(name).?);
        // What zer0 draws text with, for letters that the fonts of code lack.
        mod.addImport("cozmic", zer0.import_table.get("cozmic").?);
        // Of Ghostty only what a terminal knows, not the program.
        const ghostty = b.dependency("ghostty", .{ .target = p.target, .optimize = parts });
        mod.addImport("ghostty-vt", ghostty.module("ghostty-vt"));
        return mod;
    }
};

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    // A release replaces itself with newer ones; what somebody built does not.
    const about = b.addOptions();
    about.addOption([]const u8, "version", @import("build.zig.zon").version);
    about.addOption(bool, "release", b.option(bool, "release", "Build a copy that updates itself from GitHub") orelse false);
    const program: Program = .{ .b = b, .target = b.standardTargetOptions(.{}), .about = about };
    const mod = program.module(optimize);

    const exe = b.addExecutable(.{ .name = "editz", .root_module = mod });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    // Stay in this terminal and show the log.
    run.addArg("--foreground");
    run.addPassthruArgs();
    run.step.dependOn(b.getInstallStep());
    b.step("run", "Open the native editor").dependOn(&run.step);

    // Always a fast one: a debug build is too slow to scroll smoothly.
    const good = b.addRunArtifact(b.addExecutable(.{ .name = "editz", .root_module = program.module(.fast) }));
    good.addArg("--install");
    good.has_side_effects = true;
    b.step("install-app", "Build a fast copy, and install it to ~/.local with its icon and desktop entry").dependOn(&good.step);

    const tests = b.addTest(.{
        .root_module = mod,
        .test_runner = .{ .path = b.path("test_runner.zig"), .mode = .simple },
    });
    b.step("test", "Run editor tests").dependOn(&b.addRunArtifact(tests).step);
}
