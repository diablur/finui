const std = @import("std");

pub fn build(b: *std.Build) void {
    const opts = .{ .target = b.standardTargetOptions(.{}), .optimize = b.standardOptimizeOption(.{}) };
    const nano = b.dependency("nanoui", opts);
    const mod = b.addModule("finui", .{
        .root_source_file = b.path("src/root.zig"),
        .target = opts.target,
        .optimize = opts.optimize,
        .imports = &.{.{ .name = "nanoui", .module = nano.module("nanoui") }},
    });
    const tests = b.addTest(.{ .root_module = mod });
    const test_step = b.step("test", "Run native component and gallery tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    const demo = b.createModule(.{
        .root_source_file = b.path("examples/gallery.zig"),
        .target = opts.target,
        .optimize = opts.optimize,
        .imports = &.{.{ .name = "finui", .module = mod }},
    });
    const exe = b.addExecutable(.{ .name = "FinUIGallery", .root_module = demo });
    b.installArtifact(exe);
    b.installFile("LICENSE", "share/licenses/finui/LICENSE");
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("gallery", "Open the offline financial component gallery").dependOn(&run.step);
    const interactions = b.addTest(.{ .root_module = demo });
    test_step.dependOn(&b.addRunArtifact(interactions).step);
}
