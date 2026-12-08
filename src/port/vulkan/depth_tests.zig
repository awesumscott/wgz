//! Depth, stencil and multisampling (slice c3), through the exported `wgpu*` functions against `fake_vk.zig`: multisampled textures,
//! depth-stencil pipeline state, depth-stencil and resolve attachments with what Vulkan is asked to begin, the sample-count and
//! format checks of a pass against its pipeline, and the lazy zero-fill of the aspects. The shaders are `render_tests.zig`'s.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const vk_pipeline = @import("pipeline.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const ct = @import("compute_tests.zig");
const rt = @import("render_tests.zig");
const port = @import("../port.zig");
const hal = @import("../hal.zig");
const translate = @import("../translate.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const whole = ct.whole;

const attachment = tt.attachment;
const clear = c.WGPULoadOp_Clear;
const load = c.WGPULoadOp_Load;
const store = c.WGPUStoreOp_Store;
const discard = c.WGPUStoreOp_Discard;
const depth32 = c.WGPUTextureFormat_Depth32Float;
const depth24_stencil8 = c.WGPUTextureFormat_Depth24PlusStencil8;
const stencil8 = c.WGPUTextureFormat_Stencil8;

// ---------------------------------------------------------------- fixtures

fn msaa(rig: *Rig, w: u32, h: u32, fmt: c.WGPUTextureFormat, usage: u64) c.WGPUTexture {
    var d = tt.desc2d(w, h, fmt, usage);
    d.sampleCount = 4;
    return tt.texture(rig, d);
}

fn colorOf(view: c.WGPUTextureView, lop: c.WGPULoadOp, sop: c.WGPUStoreOp) c.WGPURenderPassColorAttachment {
    return .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = lop, .storeOp = sop, .clearValue = .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 } };
}

/// A depth-stencil attachment that clears and stores the depth (to `value`) and leaves the stencil ops undefined.
fn depthOf(view: c.WGPUTextureView, value: f32) c.WGPURenderPassDepthStencilAttachment {
    return .{ .view = view, .depthLoadOp = clear, .depthStoreOp = store, .depthClearValue = value };
}

/// The attachment with both aspects cleared and stored.
fn bothOf(view: c.WGPUTextureView, depth: f32, stencil: u32) c.WGPURenderPassDepthStencilAttachment {
    var a = depthOf(view, depth);
    a.stencilLoadOp = clear;
    a.stencilStoreOp = store;
    a.stencilClearValue = stencil;
    return a;
}

fn passOf(colors: []const c.WGPURenderPassColorAttachment, ds: ?*const c.WGPURenderPassDepthStencilAttachment) c.WGPURenderPassDescriptor {
    return .{ .colorAttachmentCount = colors.len, .colorAttachments = colors.ptr, .depthStencilAttachment = ds };
}

/// Begins and ends a pass on a new encoder; returns the encoder.
fn emptyPass(rig: *Rig, desc: c.WGPURenderPassDescriptor) c.WGPUCommandEncoder {
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &desc);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    return enc;
}

/// The finish error of an empty pass over `desc`, or "".
fn passError(rig: *Rig, desc: c.WGPURenderPassDescriptor) []const u8 {
    return rt.finishError(rig, emptyPass(rig, desc));
}

fn expectPassError(rig: *Rig, desc: c.WGPURenderPassDescriptor, text: []const u8) !void {
    const got = passError(rig, desc);
    if (!std.mem.eql(u8, got, text)) {
        std.debug.print("wanted \"{s}\"\n got   \"{s}\"\n", .{ text, got });
        return error.TestExpectedError;
    }
}

/// The vertex shader, a vertex buffer and a uniform group for pipelines made from `rt.Desc`.
const Fx = struct {
    rig: *Rig,
    mod: c.WGPUShaderModule,
    vertices: c.WGPUBuffer,
    uniform: c.WGPUBuffer,

    fn init(rig: *Rig) Fx {
        return .{ .rig = rig, .mod = rt.moduleOf(rig, &rt.tri_entries), .vertices = rig.buffer(c.WGPUBufferUsage_Vertex | c.WGPUBufferUsage_CopyDst, 64), .uniform = rig.buffer(ct.uniform_usage, 64) };
    }

    fn deinit(self: Fx) void {
        port.wgpuBufferRelease(self.uniform);
        port.wgpuBufferRelease(self.vertices);
        port.wgpuShaderModuleRelease(self.mod);
    }

    /// A pass over `desc` that draws once with `pipe` (a group made from its layout is bound when it has a fragment stage).
    fn drawPass(self: Fx, desc: c.WGPURenderPassDescriptor, pipe: c.WGPURenderPipeline, fragment: bool) c.WGPUCommandEncoder {
        const enc = self.rig.encoder();
        const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &desc);
        port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
        var bgl: c.WGPUBindGroupLayout = null;
        var group: c.WGPUBindGroup = null;
        if (fragment) {
            bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
            group = ct.groupOf(self.rig, bgl, &.{ct.bufEntry(0, self.uniform, 0, whole)});
            port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
        }
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, self.vertices, 0, whole);
        port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
        port.wgpuRenderPassEncoderEnd(pass);
        port.wgpuRenderPassEncoderRelease(pass);
        if (fragment) {
            port.wgpuBindGroupRelease(group);
            port.wgpuBindGroupLayoutRelease(bgl);
        }
        return enc;
    }
};

/// Whether the little-endian float at the start of `bytes` is `want`.
fn expectFloat(want: f32, bytes: []const u8) !void {
    try t.expectEqual(want, @as(f32, @bitCast(bytes[0..4].*)));
}

// ---------------------------------------------------------------- multisampled textures

test "a multisampled texture is a four-sample image with a 2D view, and only an attachment" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = msaa(&rig, 8, 4, tt.rgba8, attachment);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 4), fake.seen.last_image_samples);
    try t.expectEqual(@as(usize, 8 * 4 * 4 * 4), gpu.imageSubresource(0, 0, 0).?.len); // every texel has four samples
    const v = tt.viewOf(tex);
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_2D), fake.seen.last_view_type);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);

    // one 2D level and layer, no storage binding: refused even where WebGPU's own rules are not checked
    var d = tt.desc2d(8, 4, tt.rgba8, attachment);
    d.sampleCount = 4;
    d.mipLevelCount = 2;
    port.wgpuTextureRelease(tt.texture(&rig, d));
    try t.expectEqualStrings("In wgpuDeviceCreateTexture: a multisampled texture is 2D with one mip level and one layer", rig.lastError());
    d.mipLevelCount = 1;
    d.size.depthOrArrayLayers = 6;
    d.size.height = 8; // square, so a one-layer rule is what refuses it and not a cube
    port.wgpuTextureRelease(tt.texture(&rig, d));
    try t.expectEqualStrings("In wgpuDeviceCreateTexture: a multisampled texture is 2D with one mip level and one layer", rig.lastError());
    d.size = .{ .width = 8, .height = 4, .depthOrArrayLayers = 1 };
    d.usage |= c.WGPUTextureUsage_StorageBinding;
    port.wgpuTextureRelease(tt.texture(&rig, d));
    try t.expectEqualStrings("In wgpuDeviceCreateTexture: a multisampled texture cannot be a storage binding", rig.lastError());
    if (errors.validation) {
        d.usage = tt.copy_dst;
        port.wgpuTextureRelease(tt.texture(&rig, d));
        try t.expectEqualStrings("In wgpuDeviceCreateTexture: a multisampled texture is a render attachment", rig.lastError());
        d.usage = attachment;
        d.format = c.WGPUTextureFormat_RG32Float;
        port.wgpuTextureRelease(tt.texture(&rig, d));
        try t.expectEqualStrings("In wgpuDeviceCreateTexture: the format rg32float cannot be multisampled", rig.lastError());
    }
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    try rig.deinit();
}

test "a multisampled texture is not copied, written or read back" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const usage = attachment | tt.copy_src | tt.copy_dst;
    const a = msaa(&rig, 4, 4, tt.rgba8, usage);
    const b = msaa(&rig, 4, 4, tt.rgba8, usage);
    const buf = rig.buffer(tt.buf_src | tt.buf_dst, 256);
    const ext = tt.extent(4, 4, 1);

    tt.writeTex(&rig, tt.copyTex(a, 0, 0, 0, 0), &tt.pattern(64), tt.layout(0, 16, 4), ext);
    try t.expectEqualStrings("In wgpuQueueWriteTexture: a multisampled texture is not written", rig.lastError());

    const dst = tt.copyBuf(buf, 0, 256, 4);
    var enc = rig.encoder();
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &tt.copyTex(a, 0, 0, 0, 0), &dst, &ext);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a multisampled texture is not copied to or from a buffer", rt.finishError(&rig, enc));
    enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &dst, &tt.copyTex(a, 0, 0, 0, 0), &ext);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a multisampled texture is not copied to or from a buffer", rt.finishError(&rig, enc));
    enc = rig.encoder();
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &tt.copyTex(a, 0, 0, 0, 0), &tt.copyTex(b, 0, 0, 0, 0), &ext);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the port does not copy multisampled textures", rt.finishError(&rig, enc));
    // and a single-sampled texture does not copy into a multisampled one
    const single = tt.simple(&rig, 4, 4, tt.rgba8, usage);
    enc = rig.encoder();
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &tt.copyTex(single, 0, 0, 0, 0), &tt.copyTex(b, 0, 0, 0, 0), &ext);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the textures have different sample counts", rt.finishError(&rig, enc));

    port.wgpuTextureRelease(single);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(b);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
}

test "depth32float-stencil8 is a device feature: the adapter offers it, a device must ask, and its textures then work" {
    var rig: Rig = undefined;
    try rig.init(.{});
    try t.expect(port.wgpuAdapterHasFeature(rig.adapter, c.WGPUFeatureName_Depth32FloatStencil8) != 0);
    try t.expect(port.wgpuDeviceHasFeature(rig.dev, c.WGPUFeatureName_Depth32FloatStencil8) == 0);
    if (errors.validation) {
        port.wgpuTextureRelease(tt.simple(&rig, 4, 4, c.WGPUTextureFormat_Depth32FloatStencil8, attachment));
        try t.expectEqualStrings("In wgpuDeviceCreateTexture: the format depth32float-stencil8 needs a feature the device was not created with", rig.lastError());
    }

    var result: dt.DeviceResult = .{};
    var desc = result.descriptor(c.WGPUCallbackMode_AllowProcessEvents);
    const feats = [_]c.WGPUFeatureName{c.WGPUFeatureName_Depth32FloatStencil8};
    desc.requiredFeatureCount = 1;
    desc.requiredFeatures = &feats;
    _ = port.wgpuAdapterRequestDevice(rig.adapter, &desc, result.info(c.WGPUCallbackMode_AllowProcessEvents));
    rig.pump();
    try dt.eq(c.WGPURequestDeviceStatus_Success, result.status);
    try t.expect(port.wgpuDeviceHasFeature(result.device, c.WGPUFeatureName_Depth32FloatStencil8) != 0);
    var d = tt.desc2d(4, 4, c.WGPUTextureFormat_Depth32FloatStencil8, attachment);
    const tex = port.wgpuDeviceCreateTexture(result.device, &d);
    try t.expectEqual(@as(usize, 0), result.errors);
    try t.expectEqual(@as(u32, vc.VK_FORMAT_D32_SFLOAT_S8_UINT), fake.seen.last_image_format);
    port.wgpuTextureRelease(tex);
    port.wgpuDeviceRelease(result.device);
    try rig.deinit();
}

test "a device whose D32_SFLOAT_S8_UINT cannot be sampled does not offer depth32float-stencil8" {
    var cfg_device = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    cfg_device.desc.format_props.set(vc.VK_FORMAT_D32_SFLOAT_S8_UINT, vc.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT | vc.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT | vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT);
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{cfg_device} });
    try t.expect(port.wgpuAdapterHasFeature(rig.adapter, c.WGPUFeatureName_Depth32FloatStencil8) == 0);
    try rig.deinit();
}

// ---------------------------------------------------------------- depth-stencil pipelines

test "a depth-stencil state is the pipeline's Vulkan depth-stencil state, formats and bias" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    var d: rt.Desc = undefined;
    d.init(fx.mod, null);
    d.desc.fragment = null; // a depth-only pipeline
    const ds: c.WGPUDepthStencilState = .{
        .format = depth24_stencil8,
        .depthWriteEnabled = c.WGPUOptionalBool_True,
        .depthCompare = c.WGPUCompareFunction_Greater,
        .stencilFront = .{ .compare = c.WGPUCompareFunction_Equal, .failOp = c.WGPUStencilOperation_Zero, .depthFailOp = c.WGPUStencilOperation_IncrementClamp, .passOp = c.WGPUStencilOperation_Replace },
        .stencilBack = .{ .compare = c.WGPUCompareFunction_Never, .failOp = c.WGPUStencilOperation_Invert, .depthFailOp = c.WGPUStencilOperation_DecrementWrap, .passOp = c.WGPUStencilOperation_IncrementWrap },
        .stencilReadMask = 0x0F,
        .stencilWriteMask = 0xF0,
        .depthBias = -3,
        .depthBiasSlopeScale = 1.5,
        .depthBiasClamp = 0.25,
    };
    d.desc.depthStencil = &ds;
    const p = rt.pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const g = fake.seen.last_graphics;
    try t.expect(!g.fragment);
    try t.expectEqual(@as(u32, 1), g.stage_count);
    try t.expectEqual(@as(u32, 0), g.color_count);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D24_UNORM_S8_UINT), g.depth_format);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D24_UNORM_S8_UINT), g.stencil_format);
    try t.expect(g.has_depth_state and g.depth_test and g.depth_write and g.stencil_test);
    try t.expectEqual(@as(vc.VkCompareOp, vc.VK_COMPARE_OP_GREATER), g.depth_compare);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_ZERO), g.front.failOp);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_INCREMENT_AND_CLAMP), g.front.depthFailOp);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_REPLACE), g.front.passOp);
    try t.expectEqual(@as(vc.VkCompareOp, vc.VK_COMPARE_OP_EQUAL), g.front.compareOp);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_INVERT), g.back.failOp);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_DECREMENT_AND_WRAP), g.back.depthFailOp);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_INCREMENT_AND_WRAP), g.back.passOp);
    try t.expectEqual(@as(vc.VkCompareOp, vc.VK_COMPARE_OP_NEVER), g.back.compareOp);
    try t.expectEqual(@as(u32, 0x0F), g.front.compareMask);
    try t.expectEqual(@as(u32, 0xF0), g.back.writeMask);
    try t.expect(g.bias_enable);
    try t.expectEqual(@as(f32, -3), g.bias_constant);
    try t.expectEqual(@as(f32, 0.25), g.bias_clamp);
    try t.expectEqual(@as(f32, 1.5), g.bias_slope);
    const dynamic_reference = @as(u32, 1) << vc.VK_DYNAMIC_STATE_STENCIL_REFERENCE;
    try t.expect(g.dynamic & dynamic_reference != 0);
    const pipe = object.cast(@import("../render_pipeline.zig").RenderPipeline, p, "test");
    try t.expectEqual(@as(?c.WGPUTextureFormat, depth24_stencil8), pipe.depth_format);
    try t.expect(pipe.writes.depth and pipe.writes.stencil);
    port.wgpuRenderPipelineRelease(p);

    // depth only: no stencil format, no stencil test, no bias
    const depth_only: c.WGPUDepthStencilState = .{ .format = depth32, .depthWriteEnabled = c.WGPUOptionalBool_False, .depthCompare = c.WGPUCompareFunction_LessEqual };
    d.desc.depthStencil = &depth_only;
    const q = rt.pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const h = fake.seen.last_graphics;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D32_SFLOAT), h.depth_format);
    try t.expectEqual(@as(vc.VkFormat, 0), h.stencil_format);
    try t.expect(h.depth_test and !h.depth_write and !h.stencil_test and !h.bias_enable);
    try t.expect(!object.cast(@import("../render_pipeline.zig").RenderPipeline, q, "test").writes.depth);
    port.wgpuRenderPipelineRelease(q);

    // stencil only (S8_UINT on this device): no depth format, no depth test, and the Undefined values are WebGPU's defaults
    const stencil_only: c.WGPUDepthStencilState = .{ .format = stencil8, .depthWriteEnabled = c.WGPUOptionalBool_Undefined, .stencilFront = .{ .passOp = c.WGPUStencilOperation_Replace }, .stencilReadMask = 0xFFFF_FFFF, .stencilWriteMask = 0xFFFF_FFFF };
    d.desc.depthStencil = &stencil_only;
    const r = rt.pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const s = fake.seen.last_graphics;
    try t.expectEqual(@as(vc.VkFormat, 0), s.depth_format);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_S8_UINT), s.stencil_format);
    try t.expect(!s.depth_test and s.stencil_test);
    try t.expectEqual(@as(vc.VkCompareOp, vc.VK_COMPARE_OP_ALWAYS), s.front.compareOp);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_KEEP), s.front.failOp);
    try t.expectEqual(@as(vc.VkStencilOp, vc.VK_STENCIL_OP_REPLACE), s.front.passOp);
    try t.expectEqual(@as(u32, 0xFFFF_FFFF), s.back.writeMask);
    port.wgpuRenderPipelineRelease(r);
    fx.deinit();
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    try rig.deinit();
}

test "pipeline depth-stencil state rules: unknown values always, WebGPU's format rules in validating builds" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    var d: rt.Desc = undefined;

    const Case = struct { ds: c.WGPUDepthStencilState, text: []const u8, validation_only: bool = false };
    const keep_defaults: c.WGPUDepthStencilState = .{ .format = depth32, .depthWriteEnabled = c.WGPUOptionalBool_False };
    var unknown_op = keep_defaults;
    unknown_op.stencilFront.passOp = 0x77;
    var unknown_compare = keep_defaults;
    unknown_compare.stencilBack.compare = 0x77;
    var unknown_depth_compare = keep_defaults;
    unknown_depth_compare.depthCompare = 0x77;
    var unset_write = keep_defaults;
    unset_write.depthWriteEnabled = c.WGPUOptionalBool_Undefined;
    var write_without_compare = keep_defaults;
    write_without_compare.depthWriteEnabled = c.WGPUOptionalBool_True;
    var stencil_on_depth_only = keep_defaults;
    stencil_on_depth_only.stencilFront.compare = c.WGPUCompareFunction_Equal;
    var depth_on_stencil_only: c.WGPUDepthStencilState = .{ .format = stencil8, .depthWriteEnabled = c.WGPUOptionalBool_True };
    depth_on_stencil_only.depthCompare = c.WGPUCompareFunction_Less;
    var compare_on_stencil_only: c.WGPUDepthStencilState = .{ .format = stencil8, .depthWriteEnabled = c.WGPUOptionalBool_False, .depthCompare = c.WGPUCompareFunction_Less };
    compare_on_stencil_only.depthCompare = c.WGPUCompareFunction_Less;
    const cases = [_]Case{
        .{ .ds = .{ .format = tt.rgba8, .depthWriteEnabled = c.WGPUOptionalBool_False }, .text = "the depth-stencil format rgba8unorm has no depth or stencil" },
        .{ .ds = .{ .format = 0x7777, .depthWriteEnabled = c.WGPUOptionalBool_False }, .text = "the depth-stencil format 30583 is not supported by this device" },
        .{ .ds = .{ .format = c.WGPUTextureFormat_Depth32FloatStencil8, .depthWriteEnabled = c.WGPUOptionalBool_False }, .text = "the format depth32float-stencil8 needs a feature the device was not created with" },
        .{ .ds = unknown_op, .text = "a front stencil operation names nothing" },
        .{ .ds = unknown_compare, .text = "the back stencil compare function 119 is unknown" },
        .{ .ds = unknown_depth_compare, .text = "the depth compare function 119 is unknown" },
        .{ .ds = unset_write, .text = "the format depth32float has depth, so depthWriteEnabled is needed", .validation_only = true },
        .{ .ds = write_without_compare, .text = "the depth compare function is needed when depth is written", .validation_only = true },
        .{ .ds = stencil_on_depth_only, .text = "the format depth32float has no stencil, so the stencil faces stay at their defaults", .validation_only = true },
        .{ .ds = depth_on_stencil_only, .text = "the format stencil8 has no depth, so it cannot be written or compared", .validation_only = true },
        .{ .ds = compare_on_stencil_only, .text = "the format stencil8 has no depth, so it cannot be written or compared", .validation_only = true },
    };
    for (cases) |case| {
        if (case.validation_only and !errors.validation) continue;
        d.init(fx.mod, null);
        d.desc.fragment = null;
        d.desc.depthStencil = &case.ds;
        try rt.expectPipelineError(&rig, &d, case.text);
    }
    if (errors.validation) {
        // a bias needs triangles
        const biased: c.WGPUDepthStencilState = .{ .format = depth32, .depthWriteEnabled = c.WGPUOptionalBool_False, .depthBias = 1 };
        d.init(fx.mod, null);
        d.desc.fragment = null;
        d.desc.depthStencil = &biased;
        d.desc.primitive.topology = c.WGPUPrimitiveTopology_LineList;
        try rt.expectPipelineError(&rig, &d, "a depth bias needs a triangle topology");
        d.desc.primitive.topology = c.WGPUPrimitiveTopology_TriangleStrip;
        port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    }
    fx.deinit();
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipelines);
    try rig.deinit();
}

test "a multisampled pipeline is four samples with its mask and alpha to coverage, and its formats must multisample" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    var d: rt.Desc = undefined;
    d.init(fx.mod, null);
    d.desc.multisample = .{ .count = 4, .mask = 0xFFFF_FFF5, .alphaToCoverageEnabled = 1 };
    const p = rt.pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 4), fake.seen.last_graphics.samples);
    try t.expect(fake.seen.last_graphics.alpha_to_coverage);
    try t.expectEqual(@as(u32, 0xFFFF_FFF5), fake.seen.last_graphics.sample_mask);
    try t.expectEqual(@as(u32, 4), object.cast(@import("../render_pipeline.zig").RenderPipeline, p, "test").samples);
    port.wgpuRenderPipelineRelease(p);

    d.desc.multisample.count = 1;
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expectEqualStrings("In wgpuDeviceCreateRenderPipeline: alpha to coverage needs a multisampled pipeline", rig.lastError());
    d.desc.multisample = .{ .count = 3, .mask = 0xFFFF_FFFF };
    port.wgpuRenderPipelineRelease(rt.pipelineOf(&rig, &d));
    try t.expectEqualStrings("In wgpuDeviceCreateRenderPipeline: the sample count 3 is not 1 or 4", rig.lastError());
    if (errors.validation) {
        d.init(fx.mod, null);
        d.desc.multisample.count = 4;
        d.targets[0].format = c.WGPUTextureFormat_RG32Float;
        try rt.expectPipelineError(&rig, &d, "color target 0 has the format rg32float, which cannot be multisampled");
    }
    fx.deinit();
    try rig.deinit();
}

// ---------------------------------------------------------------- depth-stencil and resolve attachments

test "a depth attachment begins with a depth clear value, the attachment layout and the depth-stencil barrier" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, depth32, attachment);
    const v = tt.viewOf(tex);
    const ds = depthOf(v, 0.25);
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ds))));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const rec = gpu.log.pass_log[0];
    try t.expectEqual(@as(u32, 0), rec.colors);
    try t.expect(rec.depth and !rec.stencil);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL), rec.depth_layout);
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_CLEAR), rec.depth_load);
    try t.expectEqual(@as(vc.VkAttachmentStoreOp, vc.VK_ATTACHMENT_STORE_OP_STORE), rec.depth_store);
    try t.expectEqual(@as(f32, 0.25), rec.depth_clear);
    // the first use transitions the image, whose subresource the clear then filled with the value
    const b = fake.imageBarrier(0);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_UNDEFINED), b.old);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL), b.new);
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_EARLY_FRAGMENT_TESTS_BIT | vc.VK_PIPELINE_STAGE_2_LATE_FRAGMENT_TESTS_BIT), b.dst_stage);
    try expectFloat(0.25, gpu.imageSubresource(0, 0, 0).?);
    try t.expectEqual(@as(u32, 1), gpu.log.pass_clears);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a combined depth-stencil attachment has an info for each aspect, and a discarded aspect is poisoned alone" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, depth24_stencil8, attachment);
    const v = tt.viewOf(tex);
    var ds = bothOf(v, 1.0, 7);
    ds.depthStoreOp = discard;
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ds))));
    const rec = gpu.log.pass_log[0];
    try t.expect(rec.depth and rec.stencil);
    try t.expectEqual(@as(vc.VkAttachmentStoreOp, vc.VK_ATTACHMENT_STORE_OP_DONT_CARE), rec.depth_store);
    try t.expectEqual(@as(vc.VkAttachmentStoreOp, vc.VK_ATTACHMENT_STORE_OP_STORE), rec.stencil_store);
    try t.expectEqual(@as(u32, 7), rec.stencil_clear);
    const texel = gpu.imageSubresource(0, 0, 0).?[0..4];
    try t.expectEqualSlices(u8, &.{ 0xDD, 0xDD, 0xDD, 7 }, texel); // the depth plane holds poison, the stencil plane the clear value
    try t.expectEqual(@as(u32, 1), gpu.log.discards);
    // the discarded depth reads as zero in the next pass that loads it; the stored stencil is loaded as it is
    var again = bothOf(v, 0, 0);
    again.depthLoadOp = load;
    again.stencilLoadOp = load;
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &again))));
    const rec2 = gpu.log.pass_log[1];
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_CLEAR), rec2.depth_load);
    try t.expectEqual(@as(f32, 0), rec2.depth_clear);
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_LOAD), rec2.stencil_load);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a stencil8 attachment names the stencil aspect only, a depth-only one the depth aspect only" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = tt.simple(&rig, 4, 4, stencil8, attachment);
    const sv = tt.viewOf(s);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), fake.seen.last_view_aspect);
    var ds: c.WGPURenderPassDepthStencilAttachment = .{ .view = sv, .stencilLoadOp = clear, .stencilStoreOp = store, .stencilClearValue = 9 };
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ds))));
    try t.expect(!gpu.log.pass_log[0].depth and gpu.log.pass_log[0].stencil);
    try t.expectEqual(@as(u32, 9), gpu.imageSubresource(0, 0, 0).?[0]);

    const d = tt.simple(&rig, 4, 4, depth32, attachment);
    const dv = tt.viewOf(d);
    ds = depthOf(dv, 1);
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ds))));
    try t.expect(gpu.log.pass_log[1].depth and !gpu.log.pass_log[1].stencil);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureRelease(d);
    port.wgpuTextureViewRelease(sv);
    port.wgpuTextureRelease(s);
    try rig.deinit();
}

test "a depth-only pass may give its color attachments as null with a count of 0" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const d = tt.simple(&rig, 4, 4, depth32, attachment);
    const dv = tt.viewOf(d);
    const ds = depthOf(dv, 1);
    try t.expect(tt.submit(&rig, emptyPass(&rig, .{ .colorAttachmentCount = 0, .colorAttachments = null, .depthStencilAttachment = &ds })));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expect(gpu.log.pass_log[0].depth);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureRelease(d);
    try rig.deinit();
}

/// The store op of a read-only aspect: `NONE`, or on the Vulkan 1.1 path, whose render passes have no `NONE`, `STORE` (which a
/// read-only layout makes a no-op, and in a writable one stores what was loaded).
fn readOnlyStore(rig: *const Rig) vc.VkAttachmentStoreOp {
    return if (rig.device.hal.vulkan.fallback) vc.VK_ATTACHMENT_STORE_OP_STORE else vc.VK_ATTACHMENT_STORE_OP_NONE;
}

test "a read-only aspect is loaded, not written, and zero-filled first when nothing defined it" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, depth32, attachment);
    const v = tt.viewOf(tex);
    const ro: c.WGPURenderPassDepthStencilAttachment = .{ .view = v, .depthReadOnly = 1 };
    // nothing wrote the texture: a clear fills it (outside the pass, which cannot clear a read-only layout), then the pass only loads
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ro))));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    try t.expectEqual(@as(u32, 0), gpu.log.pass_clears);
    const rec = gpu.log.pass_log[0];
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL), rec.depth_layout);
    try t.expectEqual(@as(vc.VkAttachmentLoadOp, vc.VK_ATTACHMENT_LOAD_OP_LOAD), rec.depth_load);
    try t.expectEqual(readOnlyStore(&rig), rec.depth_store);
    try expectFloat(0, gpu.imageSubresource(0, 0, 0).?);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL), fake.imageLayout(0));

    // after a pass that wrote it, the same attachment needs no fill, and the texture goes back to the writable layout and again
    const ds = depthOf(v, 0.5);
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ds))));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL), fake.imageLayout(0));
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ro))));
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL), fake.imageLayout(0));
    try expectFloat(0.5, gpu.imageSubresource(0, 0, 0).?);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "one read-only aspect of a combined format keeps the writable layout and the other is written" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, depth24_stencil8, attachment);
    const v = tt.viewOf(tex);
    var ds = bothOf(v, 1, 3);
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ds)))); // define both aspects
    ds = .{ .view = v, .depthReadOnly = 1, .stencilLoadOp = load, .stencilStoreOp = store };
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{}, &ds))));
    const rec = gpu.log.pass_log[1];
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL), rec.depth_layout);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL), rec.stencil_layout);
    try t.expectEqual(readOnlyStore(&rig), rec.depth_store);
    try t.expectEqual(@as(vc.VkAttachmentStoreOp, vc.VK_ATTACHMENT_STORE_OP_STORE), rec.stencil_store);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "attachment rules: the depth-stencil attachment's view, extent, samples and operations" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const small = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const sv = tt.viewOf(small);
    const color = [_]c.WGPURenderPassColorAttachment{colorOf(sv, clear, store)};
    const d4 = tt.simple(&rig, 4, 4, depth32, attachment);
    const d4v = tt.viewOf(d4);
    const d8 = tt.simple(&rig, 8, 8, depth32, attachment);
    const d8v = tt.viewOf(d8);
    const d4ms = msaa(&rig, 4, 4, depth32, attachment);
    const d4msv = tt.viewOf(d4ms);
    const ds_tex = tt.simple(&rig, 4, 4, depth24_stencil8, attachment);
    const depth_only_view = port.wgpuTextureCreateView(ds_tex, &.{ .aspect = c.WGPUTextureAspect_DepthOnly, .mipLevelCount = tt.undefined_u32, .arrayLayerCount = tt.undefined_u32 });
    const no_usage = tt.simple(&rig, 4, 4, depth32, tt.copy_dst);
    const no_usage_v = tt.viewOf(no_usage);

    const ok = depthOf(d4v, 1);
    try expectPassError(&rig, passOf(&color, &ok), "");
    try expectPassError(&rig, passOf(&.{}, &ok), ""); // a depth-only pass
    try expectPassError(&rig, passOf(&.{}, null), "In wgpuCommandEncoderFinish: a render pass has at least one attachment");
    const prefix = "In wgpuCommandEncoderFinish: the depth-stencil attachment ";
    const big = depthOf(d8v, 1);
    try expectPassError(&rig, passOf(&color, &big), prefix ++ "is 8x8, the color attachments 4x4");
    const multi = depthOf(d4msv, 1);
    try expectPassError(&rig, passOf(&color, &multi), prefix ++ "has 4 samples, the color attachments 1");
    const one_aspect = depthOf(depth_only_view, 1);
    try expectPassError(&rig, passOf(&.{}, &one_aspect), prefix ++ "is a view of one aspect of its format, and a depth-stencil attachment shows them all");
    var no_load = ok;
    no_load.depthLoadOp = c.WGPULoadOp_Undefined;
    try expectPassError(&rig, passOf(&.{}, &no_load), prefix ++ "has no depth load op (Load or Clear)");
    var no_store = ok;
    no_store.depthStoreOp = c.WGPUStoreOp_Undefined;
    try expectPassError(&rig, passOf(&.{}, &no_store), prefix ++ "has no depth store op (Store or Discard)");
    const ds_view = tt.viewOf(ds_tex);
    var no_stencil = depthOf(ds_view, 1); // a format with stencil needs the stencil ops too
    try expectPassError(&rig, passOf(&.{}, &no_stencil), prefix ++ "has no stencil load op (Load or Clear)");
    no_stencil.stencilLoadOp = load;
    try expectPassError(&rig, passOf(&.{}, &no_stencil), prefix ++ "has no stencil store op (Store or Discard)");
    if (errors.validation) {
        var stencil_ops = ok;
        stencil_ops.stencilLoadOp = clear;
        try expectPassError(&rig, passOf(&.{}, &stencil_ops), prefix ++ "has stencil operations, and the format depth32float has no stencil");
        var ro_ops = ok;
        ro_ops.depthReadOnly = 1;
        try expectPassError(&rig, passOf(&.{}, &ro_ops), prefix ++ "has depth operations on a read-only aspect");
        try expectPassError(&rig, passOf(&.{}, &depthOf(d4v, 2)), prefix ++ "has the depth clear value 2, which is not within 0 to 1");
        try expectPassError(&rig, passOf(&.{}, &depthOf(d4v, std.math.nan(f32))), prefix ++ "has the depth clear value nan, which is not within 0 to 1");
        const without = depthOf(no_usage_v, 1);
        try expectPassError(&rig, passOf(&.{}, &without), prefix ++ "lacks the RENDER_ATTACHMENT usage");
        // the color attachments of a pass share their samples
        const ms_color = msaa(&rig, 4, 4, tt.rgba8, attachment);
        const msv = tt.viewOf(ms_color);
        try expectPassError(&rig, passOf(&.{ colorOf(sv, clear, store), colorOf(msv, clear, store) }, null), "In wgpuCommandEncoderFinish: color attachment 1 has 4 samples, the first has 1");
        port.wgpuTextureViewRelease(msv);
        port.wgpuTextureRelease(ms_color);
    }
    port.wgpuTextureViewRelease(no_usage_v);
    port.wgpuTextureRelease(no_usage);
    port.wgpuTextureViewRelease(ds_view);
    port.wgpuTextureViewRelease(depth_only_view);
    port.wgpuTextureRelease(ds_tex);
    port.wgpuTextureViewRelease(d4msv);
    port.wgpuTextureRelease(d4ms);
    port.wgpuTextureViewRelease(d8v);
    port.wgpuTextureRelease(d8);
    port.wgpuTextureViewRelease(d4v);
    port.wgpuTextureRelease(d4);
    port.wgpuTextureViewRelease(sv);
    port.wgpuTextureRelease(small);
    try rig.deinit();
}

test "resolve target rules: a single-sampled twin of the multisampled attachment" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const ms = msaa(&rig, 4, 4, tt.rgba8, attachment);
    const msv = tt.viewOf(ms);
    const target = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const tv = tt.viewOf(target);
    var att = colorOf(msv, clear, store);
    att.resolveTarget = tv;
    try expectPassError(&rig, passOf(&.{att}, null), "");

    const other = [_]struct { make: *const fn (*Rig) c.WGPUTexture, text: []const u8, validation_only: bool }{
        .{ .make = struct {
            fn f(r: *Rig) c.WGPUTexture {
                return tt.simple(r, 8, 8, tt.rgba8, attachment);
            }
        }.f, .text = "color attachment 0: is 4x4, and its resolve target 8x8", .validation_only = false },
        .{ .make = struct {
            fn f(r: *Rig) c.WGPUTexture {
                return msaa(r, 4, 4, tt.rgba8, attachment);
            }
        }.f, .text = "color attachment 0: has a multisampled resolve target", .validation_only = false },
        .{ .make = struct {
            fn f(r: *Rig) c.WGPUTexture {
                return tt.simple(r, 4, 4, c.WGPUTextureFormat_BGRA8Unorm, attachment);
            }
        }.f, .text = "color attachment 0: has a resolve target of another format", .validation_only = false },
        .{ .make = struct {
            fn f(r: *Rig) c.WGPUTexture {
                return tt.simple(r, 4, 4, tt.rgba8, tt.copy_dst);
            }
        }.f, .text = "color attachment 0: has a resolve target that lacks the RENDER_ATTACHMENT usage", .validation_only = true },
    };
    inline for (other) |case| {
        if (case.validation_only and !errors.validation) continue;
        const tex = case.make(&rig);
        const v = tt.viewOf(tex);
        var bad = colorOf(msv, clear, store);
        bad.resolveTarget = v;
        try expectPassError(&rig, passOf(&.{bad}, null), "In wgpuCommandEncoderFinish: " ++ case.text);
        port.wgpuTextureViewRelease(v);
        port.wgpuTextureRelease(tex);
    }
    if (errors.validation) {
        // a format that does not average
        const f32_ms = msaa(&rig, 4, 4, c.WGPUTextureFormat_R32Float, attachment);
        const f32_ms_v = tt.viewOf(f32_ms);
        const f32_one = tt.simple(&rig, 4, 4, c.WGPUTextureFormat_R32Float, attachment);
        const f32_one_v = tt.viewOf(f32_one);
        var bad = colorOf(f32_ms_v, clear, store);
        bad.resolveTarget = f32_one_v;
        try expectPassError(&rig, passOf(&.{bad}, null), "In wgpuCommandEncoderFinish: color attachment 0: has the format r32float, which does not resolve");
        port.wgpuTextureViewRelease(f32_one_v);
        port.wgpuTextureRelease(f32_one);
        port.wgpuTextureViewRelease(f32_ms_v);
        port.wgpuTextureRelease(f32_ms);
        // two attachments resolving into one target
        const ms2 = msaa(&rig, 4, 4, tt.rgba8, attachment);
        const ms2v = tt.viewOf(ms2);
        var second = colorOf(ms2v, clear, store);
        second.resolveTarget = tv;
        try expectPassError(&rig, passOf(&.{ att, second }, null), "In wgpuCommandEncoderFinish: color attachment 1: has a resolve target that is the same texture subresource as an earlier attachment");
        port.wgpuTextureViewRelease(ms2v);
        port.wgpuTextureRelease(ms2);
    }
    port.wgpuTextureViewRelease(tv);
    port.wgpuTextureRelease(target);
    port.wgpuTextureViewRelease(msv);
    port.wgpuTextureRelease(ms);
    try rig.deinit();
}

// ---------------------------------------------------------------- pipeline against pass

/// What `setPipeline` of a pipeline made by `mutate` in a pass over `desc` reports at finish.
fn fitError(rig: *Rig, fx: Fx, desc: c.WGPURenderPassDescriptor, comptime mutate: fn (*rt.Desc) void) []const u8 {
    var d: rt.Desc = undefined;
    d.init(fx.mod, null);
    mutate(&d);
    const errors_before = rig.errorCount();
    const p = rt.pipelineOf(rig, &d);
    defer port.wgpuRenderPipelineRelease(p);
    if (rig.errorCount() != errors_before) return "the pipeline is not valid on its own";
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &desc);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    return rt.finishError(rig, enc);
}

const depth_state_32: c.WGPUDepthStencilState = .{ .format = depth32, .depthWriteEnabled = c.WGPUOptionalBool_True, .depthCompare = c.WGPUCompareFunction_Less };

test "msaa: a 1x pipeline against 4x attachments is a sample-count error at finish, both being valid on their own" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    const color = msaa(&rig, 8, 8, tt.rgba8, attachment);
    const depth = msaa(&rig, 8, 8, depth32, attachment);
    const resolved = tt.simple(&rig, 8, 8, tt.rgba8, attachment | tt.copy_src);
    const cv = tt.viewOf(color);
    const dv = tt.viewOf(depth);
    const rv = tt.viewOf(resolved);
    var att = colorOf(cv, clear, discard);
    att.resolveTarget = rv;
    const colors = [_]c.WGPURenderPassColorAttachment{att};
    const ds = depthOf(dv, 1);
    // the pass is valid: nothing has been reported yet, and a 4x pipeline of the same formats fits it
    const four = struct {
        fn f(d: *rt.Desc) void {
            d.desc.depthStencil = &depth_state_32;
            d.desc.multisample.count = 4;
        }
    }.f;
    try t.expectEqualStrings("", fitError(&rig, fx, passOf(&colors, &ds), four));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const one = struct {
        fn f(d: *rt.Desc) void {
            d.desc.depthStencil = &depth_state_32;
        }
    }.f;
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuRenderPassEncoderSetPipeline: the pipeline has 1 samples and the pass's attachments 4", fitError(&rig, fx, passOf(&colors, &ds), one));
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    port.wgpuTextureViewRelease(rv);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(resolved);
    port.wgpuTextureRelease(depth);
    port.wgpuTextureRelease(color);
    fx.deinit();
    try rig.deinit();
}

test "a pipeline fits a pass when sample count, color formats and depth-stencil format all match" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    const color = tt.simple(&rig, 8, 8, tt.rgba8, attachment);
    const cv = tt.viewOf(color);
    const depth = tt.simple(&rig, 8, 8, depth32, attachment);
    const dv = tt.viewOf(depth);
    const d16 = tt.simple(&rig, 8, 8, c.WGPUTextureFormat_Depth16Unorm, attachment);
    const d16v = tt.viewOf(d16);
    const colors = [_]c.WGPURenderPassColorAttachment{colorOf(cv, clear, store)};
    const with_depth = depthOf(dv, 1);
    const with_d16 = depthOf(d16v, 1);
    const prefix = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderSetPipeline: ";

    const depth_pipe = struct {
        fn f(d: *rt.Desc) void {
            d.desc.depthStencil = &depth_state_32;
        }
    }.f;
    const plain = struct {
        fn f(_: *rt.Desc) void {}
    }.f;
    try t.expectEqualStrings("", fitError(&rig, fx, passOf(&colors, &with_depth), depth_pipe));
    try t.expectEqualStrings("", fitError(&rig, fx, passOf(&colors, null), plain));
    try t.expectEqualStrings(std.fmt.comptimePrint(prefix ++ "the pipeline's depth-stencil format is {d} and the pass's attachment is format {d}", .{ depth32, c.WGPUTextureFormat_Depth16Unorm }), fitError(&rig, fx, passOf(&colors, &with_d16), depth_pipe));
    try t.expectEqualStrings(std.fmt.comptimePrint(prefix ++ "the pipeline has the depth-stencil format {d} and the pass has no depth-stencil attachment", .{depth32}), fitError(&rig, fx, passOf(&colors, null), depth_pipe));
    try t.expectEqualStrings(prefix ++ "the pipeline has no depth-stencil state and the pass has a depth-stencil attachment", fitError(&rig, fx, passOf(&colors, &with_depth), plain));
    const four = struct {
        fn f(d: *rt.Desc) void {
            d.desc.multisample.count = 4;
        }
    }.f;
    try t.expectEqualStrings(prefix ++ "the pipeline has 4 samples and the pass's attachments 1", fitError(&rig, fx, passOf(&colors, null), four));

    // a pass that holds an aspect read-only takes no pipeline that writes it
    var ro = with_depth;
    ro.depthLoadOp = c.WGPULoadOp_Undefined;
    ro.depthStoreOp = c.WGPUStoreOp_Undefined;
    ro.depthReadOnly = 1;
    try t.expectEqualStrings(prefix ++ "the pipeline writes depth and the pass holds it read-only", fitError(&rig, fx, passOf(&colors, &ro), depth_pipe));
    const reads = struct {
        fn f(d: *rt.Desc) void {
            d.desc.depthStencil = &.{ .format = depth32, .depthWriteEnabled = c.WGPUOptionalBool_False, .depthCompare = c.WGPUCompareFunction_Less };
        }
    }.f;
    try t.expectEqualStrings("", fitError(&rig, fx, passOf(&colors, &ro), reads));
    port.wgpuTextureViewRelease(d16v);
    port.wgpuTextureRelease(d16);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureRelease(depth);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(color);
    fx.deinit();
    try rig.deinit();
}

test "a pipeline that writes stencil is refused by a pass that holds stencil read-only" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    const tex = tt.simple(&rig, 4, 4, depth24_stencil8, attachment);
    const v = tt.viewOf(tex);
    const ro: c.WGPURenderPassDepthStencilAttachment = .{ .view = v, .depthLoadOp = clear, .depthStoreOp = store, .stencilReadOnly = 1 };
    const prefix = "In wgpuCommandEncoderFinish: wgpuRenderPassEncoderSetPipeline: ";
    const writes = struct {
        fn f(d: *rt.Desc) void {
            d.desc.fragment = null;
            d.desc.depthStencil = &.{ .format = depth24_stencil8, .depthWriteEnabled = c.WGPUOptionalBool_False, .stencilFront = .{ .passOp = c.WGPUStencilOperation_Replace }, .stencilWriteMask = 0xFF };
        }
    }.f;
    try t.expectEqualStrings(prefix ++ "the pipeline writes stencil and the pass holds it read-only", fitError(&rig, fx, passOf(&.{}, &ro), writes));
    // the same faces with a zero write mask change nothing
    const masked = struct {
        fn f(d: *rt.Desc) void {
            d.desc.fragment = null;
            d.desc.depthStencil = &.{ .format = depth24_stencil8, .depthWriteEnabled = c.WGPUOptionalBool_False, .stencilFront = .{ .passOp = c.WGPUStencilOperation_Replace }, .stencilWriteMask = 0 };
        }
    }.f;
    try t.expectEqualStrings("", fitError(&rig, fx, passOf(&.{}, &ro), masked));
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    fx.deinit();
    try rig.deinit();
}

// ---------------------------------------------------------------- drawing

test "a depth-only draw runs on the fake GPU with the depth format, the state and no violation" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    var d: rt.Desc = undefined;
    d.init(fx.mod, null);
    d.desc.fragment = null;
    const ds_state: c.WGPUDepthStencilState = .{ .format = depth24_stencil8, .depthWriteEnabled = c.WGPUOptionalBool_True, .depthCompare = c.WGPUCompareFunction_Less, .stencilFront = .{ .passOp = c.WGPUStencilOperation_Replace } };
    d.desc.depthStencil = &ds_state;
    const p = rt.pipelineOf(&rig, &d);
    const tex = tt.simple(&rig, 8, 8, depth24_stencil8, attachment);
    const v = tt.viewOf(tex);
    const ds = bothOf(v, 1, 0);
    try t.expect(tt.submit(&rig, fx.drawPass(passOf(&.{}, &ds), p, false)));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    port.wgpuRenderPipelineRelease(p);
    fx.deinit();
    try rig.deinit();
}

test "a multisampled pass with depth resolves into a single-sampled texture and the resolve target counts as written" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const fx = Fx.init(&rig);
    var d: rt.Desc = undefined;
    d.init(fx.mod, null);
    d.desc.depthStencil = &depth_state_32;
    d.desc.multisample.count = 4;
    const p = rt.pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());

    const color = msaa(&rig, 8, 8, tt.rgba8, attachment);
    const depth = msaa(&rig, 8, 8, depth32, attachment);
    const resolved = tt.simple(&rig, 8, 8, tt.rgba8, attachment | tt.copy_src);
    const cv = tt.viewOf(color);
    const dv = tt.viewOf(depth);
    const rv = tt.viewOf(resolved);
    var att = colorOf(cv, clear, discard);
    att.resolveTarget = rv;
    var ds = depthOf(dv, 1);
    ds.depthStoreOp = discard;
    try t.expect(tt.submit(&rig, fx.drawPass(passOf(&.{att}, &ds), p, true)));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    const rec = gpu.log.pass_log[0];
    try t.expectEqual(@as(u32, 4), rec.samples);
    try t.expectEqual(@as(u32, 1), rec.resolves);
    try t.expectEqual(@as(vc.VkResolveModeFlagBits, vc.VK_RESOLVE_MODE_AVERAGE_BIT), rec.resolve_mode);
    try t.expectEqual(@as(u32, 1), gpu.log.resolves);
    try t.expectEqual(@as(u32, 2), gpu.log.discards); // the multisampled color and the depth
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    // every sample was cleared to (51, 102, 153, 204), so the average is that
    for (0..4) |i| try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, gpu.imageSubresource(2, 0, 0).?[i * 4 ..][0..4]);

    // the resolve target is defined, so a pass that loads it does not zero-fill it
    const clears = gpu.log.pass_clears;
    var load_resolved = colorOf(rv, load, store);
    load_resolved.clearValue = .{};
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{load_resolved}, null))));
    try t.expectEqual(clears, gpu.log.pass_clears);
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, gpu.imageSubresource(2, 0, 0).?[0..4]);

    port.wgpuTextureViewRelease(rv);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(resolved);
    port.wgpuTextureRelease(depth);
    port.wgpuTextureRelease(color);
    port.wgpuRenderPipelineRelease(p);
    fx.deinit();
    try rig.deinit();
}

/// What `translate.pass_observer` saw: the description of the last pass begun and whether the pass ended with the same one.
const Seen = struct {
    var begun: ?*const hal.PassDesc = null;
    var ended_same: bool = false;
    var samples: u32 = 0;
    var color_format: c.WGPUTextureFormat = 0;
    var resolve_format: c.WGPUTextureFormat = 0;
    var depth_format: c.WGPUTextureFormat = 0;

    fn observe(pass: *const hal.PassDesc, begin: bool) void {
        if (!begin) {
            ended_same = begun == pass and pass.samples == samples;
            return;
        }
        begun = pass;
        samples = pass.samples;
        color_format = pass.colors[0].resolved.spec.format;
        resolve_format = if (pass.colors[0].resolve) |r| r.resolved.spec.format else 0;
        depth_format = if (pass.depth) |d| d.resolved.spec.format else 0;
    }
};

test "a pass description gives the backend the sample count and each attachment's format, and lives until the pass ends" {
    var rig: Rig = undefined;
    try rig.init(.{});
    translate.pass_observer = Seen.observe;
    defer translate.pass_observer = null;
    const color = msaa(&rig, 8, 8, tt.rgba8, attachment);
    const depth = msaa(&rig, 8, 8, depth32, attachment);
    const resolved = tt.simple(&rig, 8, 8, tt.rgba8, attachment);
    const cv = tt.viewOf(color);
    const dv = tt.viewOf(depth);
    const rv = tt.viewOf(resolved);
    var att = colorOf(cv, clear, discard);
    att.resolveTarget = rv;
    var ds = depthOf(dv, 1);
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{att}, &ds))));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 4), Seen.samples);
    try t.expectEqual(@as(c.WGPUTextureFormat, tt.rgba8), Seen.color_format);
    try t.expectEqual(@as(c.WGPUTextureFormat, tt.rgba8), Seen.resolve_format);
    try t.expectEqual(@as(c.WGPUTextureFormat, depth32), Seen.depth_format);
    try t.expect(Seen.ended_same);
    port.wgpuTextureViewRelease(rv);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(resolved);
    port.wgpuTextureRelease(depth);
    port.wgpuTextureRelease(color);
    try rig.deinit();
}

test "a multisampled attachment left unresolved and stored keeps its samples, and a load of an undefined one reads zeros" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const color = msaa(&rig, 4, 4, tt.rgba8, attachment);
    const cv = tt.viewOf(color);
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{colorOf(cv, load, store)}, null))));
    try t.expectEqual(@as(u32, 1), gpu.log.pass_clears); // nothing defined it: the load became a clear to zero
    try t.expectEqual(@as(u32, 0), gpu.log.resolves);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(color);
    try rig.deinit();
}

test "a submit refuses a pass whose depth-stencil attachment or resolve target was destroyed after encoding" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const color = msaa(&rig, 4, 4, tt.rgba8, attachment);
    const cv = tt.viewOf(color);

    const depth = tt.simple(&rig, 4, 4, depth32, attachment);
    const dv = tt.viewOf(depth);
    const plain = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const pv = tt.viewOf(plain);
    var ds = depthOf(dv, 1);
    const with_depth = emptyPass(&rig, passOf(&.{colorOf(pv, clear, store)}, &ds));
    port.wgpuTextureDestroy(depth);
    try t.expect(!tt.submit(&rig, with_depth));
    try t.expectEqualStrings("In wgpuQueueSubmit: a render pass uses a texture view, but the texture was destroyed", rig.lastError());

    const resolved = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const rv = tt.viewOf(resolved);
    var att = colorOf(cv, clear, discard);
    att.resolveTarget = rv;
    const with_resolve = emptyPass(&rig, passOf(&.{att}, null));
    port.wgpuTextureDestroy(resolved);
    try t.expect(!tt.submit(&rig, with_resolve));
    try t.expectEqualStrings("In wgpuQueueSubmit: a render pass uses a texture view, but the texture was destroyed", rig.lastError());
    try t.expectEqual(@as(u32, 0), gpu.log.violations);

    port.wgpuTextureViewRelease(rv);
    port.wgpuTextureRelease(resolved);
    port.wgpuTextureViewRelease(pv);
    port.wgpuTextureRelease(plain);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureRelease(depth);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(color);
    try rig.deinit();
}

var int_devices: [1]fake.Device = undefined;

test "a device whose integer formats do not take four samples refuses a 4x integer texture, and its float ones still multisample" {
    if (!errors.validation) return error.SkipZigTest;
    var d = dt.fakeDevice("no int msaa", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.sample_counts.integer_color = vc.VK_SAMPLE_COUNT_1_BIT;
    int_devices[0] = d;
    var rig: Rig = undefined;
    try rig.initWith(.{ .devices = &int_devices }, std.heap.page_allocator, true, &.{});
    try t.expectEqual(@as(vc.VkSampleCountFlags, vc.VK_SAMPLE_COUNT_1_BIT), rig.device.adapter.hal.vulkan.desc.sample_counts.integer_color);
    try t.expectEqual(@as(vc.VkSampleCountFlags, vc.VK_SAMPLE_COUNT_1_BIT | vc.VK_SAMPLE_COUNT_4_BIT), rig.device.adapter.hal.vulkan.desc.sample_counts.color);
    const bad = msaa(&rig, 4, 4, c.WGPUTextureFormat_RGBA8Uint, attachment);
    try t.expectEqualStrings("In wgpuDeviceCreateTexture: this device cannot multisample rgba8uint with this usage", rig.lastError());
    const errs = rig.errorCount();
    const good = msaa(&rig, 4, 4, tt.rgba8, attachment);
    try t.expectEqual(errs, rig.errorCount());
    port.wgpuTextureRelease(good);
    port.wgpuTextureRelease(bad);
    try rig.deinit();
}

test "a pass's depth attachment and resolve target released while the GPU runs it live until the work is done" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const color = msaa(&rig, 4, 4, tt.rgba8, attachment);
    const depth = msaa(&rig, 4, 4, depth24_stencil8, attachment);
    const resolved = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const cv = tt.viewOf(color);
    const dv = tt.viewOf(depth);
    const rv = tt.viewOf(resolved);
    var att = colorOf(cv, clear, discard);
    att.resolveTarget = rv;
    var ds = bothOf(dv, 1, 0);
    try t.expect(tt.submit(&rig, emptyPass(&rig, passOf(&.{att}, &ds))));
    const images = fake.seen.live_images;
    port.wgpuTextureViewRelease(rv);
    port.wgpuTextureViewRelease(dv);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureDestroy(resolved);
    port.wgpuTextureDestroy(depth);
    port.wgpuTextureRelease(resolved);
    port.wgpuTextureRelease(depth);
    port.wgpuTextureRelease(color);
    try t.expectEqual(images, fake.seen.live_images); // nothing the pass uses is gone while it runs
    fake.config.counter_value = fake.seen.last_signal;
    tt.poll(&rig);
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    try rig.deinit(); // and the fake saw no destroy of an in-flight image or view
}

test "every compare function and stencil operation maps to its Vulkan one, and a value that names none to null" {
    const compares = [_]struct { c.WGPUCompareFunction, vc.VkCompareOp }{
        .{ c.WGPUCompareFunction_Never, vc.VK_COMPARE_OP_NEVER },
        .{ c.WGPUCompareFunction_Less, vc.VK_COMPARE_OP_LESS },
        .{ c.WGPUCompareFunction_Equal, vc.VK_COMPARE_OP_EQUAL },
        .{ c.WGPUCompareFunction_LessEqual, vc.VK_COMPARE_OP_LESS_OR_EQUAL },
        .{ c.WGPUCompareFunction_Greater, vc.VK_COMPARE_OP_GREATER },
        .{ c.WGPUCompareFunction_NotEqual, vc.VK_COMPARE_OP_NOT_EQUAL },
        .{ c.WGPUCompareFunction_GreaterEqual, vc.VK_COMPARE_OP_GREATER_OR_EQUAL },
        .{ c.WGPUCompareFunction_Always, vc.VK_COMPARE_OP_ALWAYS },
        .{ c.WGPUCompareFunction_Undefined, vc.VK_COMPARE_OP_ALWAYS },
    };
    for (compares) |case| try t.expectEqual(@as(?vc.VkCompareOp, case[1]), vk_pipeline.compareOp(case[0]));
    try t.expectEqual(@as(?vc.VkCompareOp, null), vk_pipeline.compareOp(0x7777));
    const ops = [_]struct { c.WGPUStencilOperation, vc.VkStencilOp }{
        .{ c.WGPUStencilOperation_Keep, vc.VK_STENCIL_OP_KEEP },
        .{ c.WGPUStencilOperation_Undefined, vc.VK_STENCIL_OP_KEEP },
        .{ c.WGPUStencilOperation_Zero, vc.VK_STENCIL_OP_ZERO },
        .{ c.WGPUStencilOperation_Replace, vc.VK_STENCIL_OP_REPLACE },
        .{ c.WGPUStencilOperation_Invert, vc.VK_STENCIL_OP_INVERT },
        .{ c.WGPUStencilOperation_IncrementClamp, vc.VK_STENCIL_OP_INCREMENT_AND_CLAMP },
        .{ c.WGPUStencilOperation_DecrementClamp, vc.VK_STENCIL_OP_DECREMENT_AND_CLAMP },
        .{ c.WGPUStencilOperation_IncrementWrap, vc.VK_STENCIL_OP_INCREMENT_AND_WRAP },
        .{ c.WGPUStencilOperation_DecrementWrap, vc.VK_STENCIL_OP_DECREMENT_AND_WRAP },
    };
    for (ops) |case| try t.expectEqual(@as(?vc.VkStencilOp, case[1]), vk_pipeline.stencilOp(case[0]));
    try t.expectEqual(@as(?vc.VkStencilOp, null), vk_pipeline.stencilOp(0x7777));
}
