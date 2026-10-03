//! wgz: generic Zig GPU/platform layer over the standard `webgpu.h`.
const std = @import("std");

/// Thin idiomatic API (devices, buffers, textures, pipelines, command encoding).
pub const gpu = @import("gpu.zig");

/// Raw translated `webgpu.h` (plus wgpu-native's `wgpu.h` on native targets).
pub const c = gpu.c;

test {
    std.testing.refAllDecls(gpu);
    _ = @import("gpu_tests.zig");
}
