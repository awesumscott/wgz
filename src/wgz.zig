//! wgz: generic Zig GPU/platform layer over the standard `webgpu.h`.
const std = @import("std");

/// Thin idiomatic API (devices, buffers, textures, pipelines, command encoding).
pub const gpu = @import("gpu.zig");

/// Floating-origin helpers: f64 positions minus an f64 camera origin, rounded to f32 at upload.
pub const origin = @import("origin.zig");

/// Surface-less device and readback helpers for tests and offline rendering (native only).
pub const headless = if (gpu.is_wasm) struct {} else @import("headless.zig");

/// Raw translated `webgpu.h` (plus wgpu-native's `wgpu.h` on native targets).
pub const c = gpu.c;

test {
    std.testing.refAllDecls(gpu);
    _ = @import("origin.zig");
    _ = @import("gpu_tests.zig");
}
