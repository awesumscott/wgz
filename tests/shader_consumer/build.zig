//! A package that consumes wgz the way an external dependent does: a path dependency, `shaderModule` calls (its own set and sets in
//! the `sets` package), `wgz_input` from the same dependency as `wgz`, and a test that checks what the generated modules hold. wgz's
//! own `zig build test` runs this build, so the helper cannot rot unseen.
//! `-Doptimize`, `-Dgpu-impl` and `-Dshader-format` are forwarded to wgz like any dependent does.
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
    // From the same wgz instance as `wgz`, as every dependent that takes both must (two instances would compile input.zig twice).
    const wgz_input = try wgz_build.dependencyModule(b, "wgz", "wgz_input", dep_args);
    // A module the shader set imports: std-only, built for the host like the set.
    const fragments = b.createModule(.{ .root_source_file = b.path("src/fragments.zig"), .target = b.graph.host });
    const shaders = try wgz_build.shaderModule(b, "wgz", dep_args, .{
        .root = b.path("src/shaders.zig"),
        .imports = &.{.{ .name = "fragments", .module = fragments }},
    });
    // Sets elsewhere: one at the same sub path in another package (its builder's `src_path`) and two through `dependency` paths, the
    // first of which is the same file as the former. Each distinct file gets its own module.
    const sets = b.dependency("sets", .{});
    const sets_shaders = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = sets.builder.path("src/shaders.zig") });
    const sets_shaders_dep = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = sets.path("src/shaders.zig") });
    const sets_other = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = sets.path("src/other.zig") });
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "wgz", .module = wgz },
            .{ .name = "wgz_input", .module = wgz_input },
            .{ .name = "shaders", .module = shaders },
            .{ .name = "sets_shaders", .module = sets_shaders },
            .{ .name = "sets_shaders_dep", .module = sets_shaders_dep },
            .{ .name = "sets_other", .module = sets_other },
        },
    }) });
    b.step("test", "Check the generated shader module").dependOn(&b.addRunArtifact(tests).step);

    // A set with a WGSL error. Built only by this step, which a SPIR-V build is expected to fail with the diagnostic (wgz's own
    // `zig build test` runs it and checks that).
    const bad = try wgz_build.shaderModule(b, "wgz", dep_args, .{ .root = b.path("src/bad.zig") });
    const bad_test = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/bad_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "bad", .module = bad }},
    }) });
    b.step("bad-set", "Build a set with a WGSL error (fails in a SPIR-V build)").dependOn(&bad_test.step);
}
