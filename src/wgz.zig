//! wgz: generic Zig GPU/platform layer over the standard `webgpu.h`.
const std = @import("std");

/// Raw translated `webgpu.h` (plus wgpu-native's `wgpu.h` on native targets).
pub const c = @import("c");

test "wgpu-native links and creates an instance" {
    const inst = c.wgpuCreateInstance(null);
    try std.testing.expect(inst != null);
    c.wgpuInstanceRelease(inst);
}
