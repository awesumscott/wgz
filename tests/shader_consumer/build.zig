//! A package that consumes wgz the way an external dependent does: a path dependency, one `shaderModule` call, and a test that
//! checks what the generated module holds. wgz's own `zig build test` runs this build, so the helper cannot rot unseen.
//! `-Dgpu-impl` and `-Dshader-format` are forwarded to wgz like any dependent does.
const std = @import("std");
const wgz_build = @import("wgz");

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep_args = .{
        .target = target,
        .optimize = optimize,
        .@"gpu-impl" = wgz_build.gpuImplOption(b),
        .@"shader-format" = wgz_build.shaderFormatOption(b),
    };
    const wgz = try wgz_build.dependencyModule(b, "wgz", "wgz", dep_args);
    // A module the shader set imports: std-only, built for the host like the set.
    const fragments = b.createModule(.{ .root_source_file = b.path("src/fragments.zig"), .target = b.graph.host });
    const shaders = try wgz_build.shaderModule(b, "wgz", dep_args, .{
        .root = b.path("src/shaders.zig"),
        .imports = &.{.{ .name = "fragments", .module = fragments }},
    });
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "wgz", .module = wgz }, .{ .name = "shaders", .module = shaders } },
    }) });
    b.step("test", "Check the generated shader module").dependOn(&b.addRunArtifact(tests).step);
}
