//! wgz's entry points beyond webgpu.h: the functions of the features that have no `webgpu.h` call (docs/design/native-features.md,
//! "Entry points"). wgz and the port are one compilation, so `gpu.zig` calls them as Zig through its `wgz_port` import, with no C
//! ABI. Each starts with `require`, which stops a call whose feature the device was not created with before it reaches the
//! driver. Vulkan with a feature that is not enabled is undefined behaviour, so the check is kept in every build, like object
//! state and bounds; only its report is validation's. The entry points arrive with the slices of their features.
const std = @import("std");
const errors = @import("errors.zig");
const adapter_mod = @import("adapter.zig");
const Device = @import("device.zig").Device;

/// Whether `dev` was created with `feature`, which the call `op` needs. When it was not, the call must stop before the driver;
/// a validating build also reports a validation error naming the call and the feature.
pub fn require(dev: *Device, feature: adapter_mod.Feature, comptime op: []const u8) bool {
    if (dev.features.contains(feature)) return true;
    if (errors.validation) dev.fail(.validation, op, "the device was not created with the feature {t}", .{feature});
    return false;
}

// ---------------------------------------------------------------- tests

const t = std.testing;
const fake = @import("fake_vk.zig");
const object = @import("object.zig");
const driver_tests = @import("driver_tests.zig");
const vc = @import("vk.zig").c;

test "require refuses a feature the device lacks in every build, and reports it where the build validates" {
    fake.reset(.{ .devices = &.{driver_tests.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var s: driver_tests.Stack = undefined;
    try s.init(null);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    try t.expect(!require(s.device, .binding_arrays, "wgzRenderPassMultiDraw"));
    if (errors.validation) {
        try t.expectEqual(@as(usize, 1), s.dev_result.errors);
        try t.expectEqualStrings("In wgzRenderPassMultiDraw: the device was not created with the feature binding_arrays", s.dev_result.error_text[0..s.dev_result.error_len]);
    } else {
        try t.expectEqual(@as(usize, 0), s.dev_result.errors);
    }
    try t.expectEqual(@as(u32, 0), fake.seen.violations);
}

test "require passes a feature the device was created with, silently" {
    fake.reset(.{ .devices = &.{driver_tests.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var s: driver_tests.Stack = undefined;
    try s.init(null);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    s.device.features.insert(.multi_draw_indirect); // no native slice has landed, so the device is given one
    try t.expect(require(s.device, .multi_draw_indirect, "wgzRenderPassMultiDraw"));
    try t.expectEqual(@as(usize, 0), s.dev_result.errors);
}
