//! Smoke test for the native library; the headless harness comes later.
const std = @import("std");
const gpu = @import("gpu.zig");

test "wgpu-native links and creates an instance" {
    const inst = try gpu.Instance.init();
    inst.deinit();
}
