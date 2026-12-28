const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const lib = b.addModule("minimatch", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const expansion = b.dependency("brace_expansion", .{ .target = target, .optimize = optimize });
    lib.addImport("brace_expansion", expansion.module("brace_expansion"));
    const components = b.dependency("nonrecursive_glob_match", .{ .target = target, .optimize = optimize });
    lib.addImport("glob", components.module("glob"));
    const tests = b.addTest(.{ .root_module = lib });
    b.step("test", "Run path and ownership tests").dependOn(&b.addRunArtifact(tests).step);
    const differential = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/differential.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    differential.root_module.addImport("minimatch", lib);
    b.step("differential", "Compare the generated npm corpus").dependOn(&b.addRunArtifact(differential).step);

    const lean = b.addSystemCommand(&.{ "lean", "-DwarningAsError=true", "--run" });
    lean.addFileArg(b.path("test/Globstar.lean"));
    const model = b.createModule(.{
        .root_source_file = b.path("test/model.zig"),
        .target = target,
        .optimize = optimize,
    });
    model.addImport("minimatch", lib);
    model.addAnonymousImport("model_cases", .{ .root_source_file = lean.captureStdOut(.{}) });
    const check = b.addTest(.{ .root_module = model });
    b.step("test-model", "Compare globstars with the Lean model").dependOn(&b.addRunArtifact(check).step);
}
