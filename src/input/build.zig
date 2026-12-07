//! `wgz_input`: wgz's platform-neutral input (event types, the Win32/evdev/DOM key decoding, the event queue and the threading
//! primitives it rests on). std only, no GPU and no dependencies, so a consumer that decodes platform input without a wgz window can
//! take it alone. wgz imports this same module, so a program with both gets one instance of every type.
const std = @import("std");

pub fn build(b: *std.Build) void {
    // No target or optimize: the module takes its importer's.
    _ = b.addModule("wgz_input", .{ .root_source_file = b.path("input.zig") });

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("input.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    b.step("test", "Run the input tests").dependOn(&b.addRunArtifact(tests).step);
}
