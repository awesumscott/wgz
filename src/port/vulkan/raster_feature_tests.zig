//! N11's pipeline features (native-features.md) through the exported `wgpu*` functions against `fake_vk.zig`: unclipped depth
//! (`depth_clip_control`), clip distances and dual-source blending. Each needs its feature, which enables its Vulkan feature on
//! the device (`depthClamp`, `shaderClipDistance`, `dualSrcBlend`); the fake counts a pipeline that needs one the device lacks.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const rt = @import("render_tests.zig");
const port = @import("../port.zig");
const errors = @import("../errors.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;

const all = [_]c.WGPUFeatureName{ c.WGPUFeatureName_DepthClipControl, c.WGPUFeatureName_ClipDistances, c.WGPUFeatureName_DualSourceBlending };

const position_in = [_]abi.WgzIo{rt.io(0, .f32, 2, .perspective)};
const varying = [_]abi.WgzIo{rt.io(0, .f32, 4, .perspective)};
const two_sources = [_]abi.WgzIo{ rt.io(0, .f32, 4, .perspective), rt.io(0, .f32, 4, .perspective) };
const color_out = [_]abi.WgzIo{rt.io(0, .f32, 4, .perspective)};

/// `vs` writing `clip` clip distances and location `at`, and `fs` reading location `at` and writing two blend sources when `dual`.
fn entries(clip: u32, dual: bool, at: []const abi.WgzIo) [2]abi.WgzEntryPoint {
    var vs = rt.stage("vs", rt.vertex_stage, &.{}, &position_in, at);
    vs.clip_distances = clip;
    var fs = rt.stage("fs", rt.fragment_stage, &.{}, at, if (dual) &two_sources else &color_out);
    fs.dual_source_blending = @intFromBool(dual);
    return .{ vs, fs };
}

const dual_blend: c.WGPUBlendState = .{
    .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_OneMinusSrc1 },
    .alpha = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_Src1Alpha, .dstFactor = c.WGPUBlendFactor_Zero },
};

test "each N11 feature enables its Vulkan feature on the device, and only when asked for" {
    var rig: Rig = undefined;
    try rig.init(.{});
    try t.expect(fake.seen.core_features.depthClamp == 0 and fake.seen.core_features.shaderClipDistance == 0 and fake.seen.core_features.dualSrcBlend == 0);
    for (all) |f| try t.expect(port.wgpuDeviceHasFeature(rig.dev, f) == 0);
    for (all) |f| try t.expect(port.wgpuAdapterHasFeature(rig.adapter, f) != 0);
    try rig.deinit();
    try rig.initWith(.{}, std.heap.page_allocator, true, &all);
    try t.expect(fake.seen.core_features.depthClamp != 0 and fake.seen.core_features.shaderClipDistance != 0 and fake.seen.core_features.dualSrcBlend != 0);
    for (all) |f| try t.expect(port.wgpuDeviceHasFeature(rig.dev, f) != 0);
    try rig.deinit();
}

test "an unclipped pipeline clamps depth on a device with depth_clip_control and is refused on one without" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &all);
    const eps = entries(0, false, &varying);
    const mod = rt.moduleOf(&rig, &eps);
    var d: rt.Desc = undefined;
    d.init(mod, null);
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expect(!fake.seen.last_graphics.depth_clamp);
    d.desc.primitive.unclippedDepth = 1;
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expect(fake.seen.last_graphics.depth_clamp);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();

    try rig.init(.{});
    const plain = rt.moduleOf(&rig, &eps);
    d.init(plain, null);
    d.desc.primitive.unclippedDepth = 1;
    try rt.expectPipelineError(&rig, &d, "unclipped depth needs the depth-clip-control feature, which the device was not created with");
    port.wgpuShaderModuleRelease(plain);
    try rig.deinit();
}

test "dual-source blending: the second source's factors reach Vulkan for a shader writing two sources into one target" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &all);
    const dual_eps = entries(0, true, &varying);
    const dual = rt.moduleOf(&rig, &dual_eps);
    var d: rt.Desc = undefined;
    d.init(dual, null);
    d.targets[0].blend = &dual_blend;
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const b = fake.seen.last_graphics.blend[0];
    try t.expectEqual(@as(vc.VkBlendFactor, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC1_COLOR), b.dstColorBlendFactor);
    try t.expectEqual(@as(vc.VkBlendFactor, vc.VK_BLEND_FACTOR_SRC1_ALPHA), b.srcAlphaBlendFactor);
    // Two targets, or a second source the shader does not write.
    d.fragment.targetCount = 2;
    try rt.expectPipelineError(&rig, &d, "color target 0 blends with the second source, which needs exactly one color target, not 2");
    const plain_eps = entries(0, false, &varying);
    const plain = rt.moduleOf(&rig, &plain_eps);
    d.init(plain, null);
    d.targets[0].blend = &dual_blend;
    if (errors.validation) try rt.expectPipelineError(&rig, &d, "color target 0 blends with the second source, which the fragment shader does not write (@blend_src(1))");
    port.wgpuShaderModuleRelease(plain);
    port.wgpuShaderModuleRelease(dual);
    try rig.deinit();

    try rig.init(.{});
    const no_feature = rt.moduleOf(&rig, &dual_eps);
    d.init(no_feature, null);
    d.targets[0].blend = &dual_blend;
    try rt.expectPipelineError(&rig, &d, "color target 0 blends with the second source, which needs the dual-source-blending feature the device was not created with");
    port.wgpuShaderModuleRelease(no_feature);
    try rig.deinit();
}

test "every 4 clip distances take one of the vertex shader's inter-stage variables" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &all);
    const high = [_]abi.WgzIo{rt.io(13, .f32, 4, .perspective)};
    var d: rt.Desc = undefined;
    // 16 variables less 2 for 8 clip distances leave locations 0 to 13.
    const fits_eps = entries(8, false, &high);
    const fits = rt.moduleOf(&rig, &fits_eps);
    d.init(fits, null);
    d.targets[0].writeMask = 0;
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const above = [_]abi.WgzIo{rt.io(14, .f32, 4, .perspective)};
    const over_eps = entries(8, false, &above);
    const over = rt.moduleOf(&rig, &over_eps);
    d.init(over, null);
    d.targets[0].writeMask = 0;
    try rt.expectPipelineError(&rig, &d, "the vertex shader writes location 14, which is not below maxInterStageShaderVariables 16 less 2 for its 8 clip distances");
    port.wgpuShaderModuleRelease(over);
    port.wgpuShaderModuleRelease(fits);
    try rig.deinit();
}

test "the fake counts an unclipped or dual-source pipeline that reaches the driver on a device without depthClamp or dualSrcBlend" {
    var rig: Rig = undefined;
    try rig.init(.{});
    // Past the port's kept checks, as a pipeline would be without them: the core device is given the features its Vulkan device
    // was not made with.
    rig.device.features.insert(.depth_clip_control);
    rig.device.features.insert(.dual_source_blending);
    const eps = entries(0, true, &varying);
    const mod = rt.moduleOf(&rig, &eps);
    var d: rt.Desc = undefined;
    d.init(mod, null);
    d.desc.primitive.unclippedDepth = 1;
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expectEqual(@as(u32, 1), gpu.log.violations);
    d.init(mod, null);
    d.targets[0].blend = &dual_blend;
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expectEqual(@as(u32, 2), gpu.log.violations);
    gpu.log.violations = 0;
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

/// A module whose words declare `Shader` and `cap`, with a compute entry point `main`.
fn moduleDeclaring(rig: *Rig, cap: u32) c.WGPUShaderModule {
    const ct = @import("compute_tests.zig");
    const words = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0, (2 << 16) | 17, 1, (2 << 16) | 17, cap };
    const compute_entries = [_]abi.WgzEntryPoint{ct.entry("main", ct.compute, .{ 1, 1, 1 }, &.{})};
    var src: ct.Source = undefined;
    src.init(&words, &compute_entries);
    return ct.module(rig, &src);
}

test "the fake counts a module declaring ClipDistance on a device that did not enable shaderClipDistance" {
    var rig: Rig = undefined;
    try rig.init(.{});
    port.wgpuShaderModuleRelease(moduleDeclaring(&rig, 32));
    try t.expectEqual(@as(u32, 1), gpu.log.violations);
    gpu.log.violations = 0;
    try rig.deinit();
    try rig.initWith(.{}, std.heap.page_allocator, true, &all);
    port.wgpuShaderModuleRelease(moduleDeclaring(&rig, 32));
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
}
