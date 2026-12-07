//! A package that takes `wgz_input` from the wgz root with `-Dinput_only`, the way a dependent that fetches wgz by URL and wants
//! no window does. Its manifest names the root by path, the closest offline stand-in for a URL: wgz's `zig build test` runs this
//! build with `--system` on an empty package directory, so fetching any package (a GPU dependency, `translate_c`) fails it.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const input = b.dependency("wgz", .{ .input_only = true }).module("wgz_input");
    const t = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "wgz_input", .module = input }},
    }) });
    b.step("test", "Run the consumer test").dependOn(&b.addRunArtifact(t).step);
}
