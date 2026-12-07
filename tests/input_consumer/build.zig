//! A package that takes only `wgz_input`, the way a dependent that decodes platform input without a wgz window does: its manifest
//! names `src/input` and nothing else, so wgz's GPU dependencies are never resolved. wgz's own `zig build test` runs this build.
const std = @import("std");

pub fn build(b: *std.Build) void {
    const optimize = b.standardOptimizeOption(.{});
    const input = b.dependency("wgz_input", .{}).module("wgz_input");
    const test_step = b.step("test", "Run the consumer test natively and compile it for x86_64-windows-gnu");
    const win = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu });
    for ([_]std.Build.ResolvedTarget{ b.graph.host, win }, 0..) |target, i| {
        const t = b.addTest(.{ .root_module = b.createModule(.{
            .root_source_file = b.path("src/test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "wgz_input", .module = input }},
        }) });
        // The host build runs; the Windows one only has to compile and link.
        test_step.dependOn(if (i == 0) &b.addRunArtifact(t).step else &t.step);
    }
}
