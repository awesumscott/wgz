//! Render passes, render pipelines, draws, multisample resolves, depth-stencil attachments, sampling while rendering, and
//! timestamps on the D3D12 backend, through the exported `wgpu*` functions, with shaders the build compiled from WGSL
//! (`fixtures/shaders.zig`, SPIR-V and DXIL). Each pass scenario runs on the Vulkan fake and on `fake_d3d12.zig` and the two
//! fakes' pass logs, draw logs and texels must agree; the render scenarios run on `fake_d3d12.zig`, which checks every call and
//! the state each resource is in but rasterizes nothing, and, on Windows, on the system's D3D12 on the GPU and on WARP with the
//! debug layer on, where each checks what it drew. Two questions are measured there: what `SV_VertexID` is in an indexed draw,
//! and what `SV_Position.w` is in a pixel shader. The core's pass, pipeline and query rules are the core's, tested once
//! (`pass_tests.zig`, `render_tests.zig`, `depth_tests.zig`, `sampling_tests.zig`, `query_tests.zig`).
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const fault = @import("fault");
const shaders = @import("d3d12_test_shaders");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const adapter_mod = @import("../adapter.zig");
const render_pipeline = @import("../render_pipeline.zig");
const query_mod = @import("../query.zig");
const dt = @import("../vulkan/driver_tests.zig");
const core_bt = @import("../vulkan/buffer_tests.zig");
const vk_fake = @import("../vulkan/fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const fake = @import("fake_d3d12.zig");
const bt = @import("buffer_tests.zig");
const d3d_device = @import("device.zig");
const d3d_pipeline = @import("pipeline.zig");
const ext = @import("../ext.zig");

const t = std.testing;
const dc = d3d.c;
const Rig = bt.Rig;
const spontaneous = c.WGPUCallbackMode_AllowSpontaneous;
const process = c.WGPUCallbackMode_AllowProcessEvents;
const whole: u64 = std.math.maxInt(u64);
const undefined_u32: u32 = std.math.maxInt(u32);

const rgba8 = c.WGPUTextureFormat_RGBA8Unorm;
const attachment = c.WGPUTextureUsage_RenderAttachment;
const copy_src = c.WGPUTextureUsage_CopySrc;
const copy_dst = c.WGPUTextureUsage_CopyDst;
const binding = c.WGPUTextureUsage_TextureBinding;
const map_read = c.WGPUBufferUsage_MapRead | c.WGPUBufferUsage_CopyDst;
const timestamp_feature = [_]c.WGPUFeatureName{c.WGPUFeatureName_TimestampQuery};

// ---------------------------------------------------------------- a device of either backend

/// What a scenario runs on: a device and its queue, on a fake or a system's driver.
const Gpu = struct {
    dev: c.WGPUDevice,
    queue: c.WGPUQueue,
    inst: c.WGPUInstance,
    result: *dt.DeviceResult,
    /// On a fake, which draws nothing: a scenario checks what it drew only when false.
    fake: bool,

    fn ofD3d(rig: *Rig) Gpu {
        return .{ .dev = rig.dev, .queue = rig.queue, .inst = object.handleOf(c.WGPUInstance, rig.inst), .result = &rig.result, .fake = rig.result.devicePtr().hal.d3d12.entry == fake.entryPoints() };
    }

    fn ofVk(rig: *core_bt.Rig) Gpu {
        return .{ .dev = rig.dev, .queue = rig.queue, .inst = object.handleOf(c.WGPUInstance, rig.inst), .result = &rig.dev_result, .fake = true };
    }

    fn buffer(g: Gpu, usage: u64, size: u64) c.WGPUBuffer {
        return port.wgpuDeviceCreateBuffer(g.dev, &.{ .usage = usage, .size = size });
    }

    /// A buffer of `usage` holding `data`, mapped at creation.
    fn filled(g: Gpu, usage: u64, data: []const u8) c.WGPUBuffer {
        const b = port.wgpuDeviceCreateBuffer(g.dev, &.{ .usage = usage, .size = std.mem.alignForward(usize, data.len, 4), .mappedAtCreation = 1 });
        const p: [*]u8 = @ptrCast(port.wgpuBufferGetMappedRange(b, 0, data.len).?);
        @memcpy(p[0..data.len], data);
        port.wgpuBufferUnmap(b);
        return b;
    }

    /// Finishes `enc`, submits it and releases both.
    fn submit(g: Gpu, enc: c.WGPUCommandEncoder) void {
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuCommandEncoderRelease(enc);
        port.wgpuQueueSubmit(g.queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
    }

    /// The first `out.len` bytes of `b` (a `MAP_READ` buffer), once the GPU is done.
    fn read(g: Gpu, b: c.WGPUBuffer, out: []u8) !void {
        var rec: core_bt.MapRecord = .{};
        _ = port.wgpuBufferMapAsync(b, c.WGPUMapMode_Read, 0, out.len, rec.info(process));
        _ = port.wgpuDevicePoll(g.dev, 1, null);
        port.wgpuInstanceProcessEvents(g.inst);
        try t.expectEqual(@as(u32, 1), rec.calls);
        try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), rec.status);
        const p: [*]const u8 = @ptrCast(port.wgpuBufferGetConstMappedRange(b, 0, out.len).?);
        @memcpy(out, p[0..out.len]);
        port.wgpuBufferUnmap(b);
    }

    fn texture(g: Gpu, d: Tex) c.WGPUTexture {
        return port.wgpuDeviceCreateTexture(g.dev, &.{
            .usage = d.usage,
            .dimension = c.WGPUTextureDimension_2D,
            .size = .{ .width = d.width, .height = d.height, .depthOrArrayLayers = 1 },
            .format = d.format,
            .mipLevelCount = d.mips,
            .sampleCount = d.samples,
        });
    }

    /// The `width` by `height` texels of mip `mip` of `tex` (`texel` bytes each), packed into `out`.
    fn readTexture(g: Gpu, tex: c.WGPUTexture, mip: u32, width: u32, height: u32, texel: u32, out: []u8) !void {
        const pitch = 256;
        const rb = g.buffer(map_read, pitch * height);
        defer port.wgpuBufferRelease(rb);
        const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
        const src: c.WGPUTexelCopyTextureInfo = .{ .texture = tex, .mipLevel = mip, .aspect = c.WGPUTextureAspect_All };
        const dst: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .bytesPerRow = pitch, .rowsPerImage = height }, .buffer = rb };
        port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &.{ .width = width, .height = height, .depthOrArrayLayers = 1 });
        g.submit(enc);
        var bytes: [pitch * 16]u8 = undefined;
        try g.read(rb, bytes[0 .. pitch * height]);
        const row = width * texel;
        for (0..height) |y| @memcpy(out[y * row ..][0..row], bytes[y * pitch ..][0..row]);
    }

    /// The module of `code`, both payloads chained as the wgz module chains them, so either backend takes its own.
    fn module(g: Gpu, code: abi.ShaderCode) c.WGPUShaderModule {
        var dxil: abi.WgzShaderSourceDXIL = .{ .chain = .{ .next = @constCast(&code.reflection.chain), .sType = abi.s_type_dxil }, .entry_count = code.dxil.len, .entries = code.dxil.ptr };
        var spirv: c.WGPUShaderSourceSPIRV = .{ .chain = .{ .next = &dxil.chain, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = @intCast(code.spirv.len), .code = code.spirv.ptr };
        return port.wgpuDeviceCreateShaderModule(g.dev, &.{ .nextInChain = &spirv.chain });
    }

    /// The render pipeline of `p`, its stages `vs` and `fs` of one module.
    fn pipeline(g: Gpu, p: Pipe) c.WGPURenderPipeline {
        const m = g.module(p.code) orelse return null;
        defer port.wgpuShaderModuleRelease(m);
        const target: c.WGPUColorTargetState = .{ .format = p.format, .blend = p.blend, .writeMask = c.WGPUColorWriteMask_All };
        const frag: c.WGPUFragmentState = .{ .module = m, .entryPoint = name("fs"), .targetCount = 1, .targets = &target };
        return port.wgpuDeviceCreateRenderPipeline(g.dev, &.{
            .layout = p.layout,
            .vertex = .{ .module = m, .entryPoint = name("vs"), .bufferCount = p.buffers.len, .buffers = p.buffers.ptr },
            .primitive = .{ .topology = p.topology, .stripIndexFormat = p.strip, .unclippedDepth = @intFromBool(p.unclipped) },
            .depthStencil = if (p.depth) |*d| d else null,
            .multisample = .{ .count = p.samples, .mask = 0xFFFF_FFFF },
            .fragment = &frag,
        });
    }

    fn errors(g: Gpu) usize {
        return g.result.errors;
    }

    /// Fails, saying why, if the device reported an error.
    fn noErrors(g: Gpu) !void {
        if (g.result.errors != 0) std.debug.print("device error: {s}\n", .{g.result.error_text[0..g.result.error_len]});
        try t.expectEqual(@as(usize, 0), g.result.errors);
    }
};

const Tex = struct { width: u32 = 4, height: u32 = 4, format: c.WGPUTextureFormat = rgba8, usage: u64 = attachment | copy_src, mips: u32 = 1, samples: u32 = 1 };

const Pipe = struct {
    code: abi.ShaderCode,
    format: c.WGPUTextureFormat = rgba8,
    buffers: []const c.WGPUVertexBufferLayout = &.{},
    topology: c.WGPUPrimitiveTopology = c.WGPUPrimitiveTopology_TriangleList,
    strip: c.WGPUIndexFormat = c.WGPUIndexFormat_Undefined,
    depth: ?c.WGPUDepthStencilState = null,
    samples: u32 = 1,
    /// Depth clamped, not clipped (`depth_clip_control`).
    unclipped: bool = false,
    layout: c.WGPUPipelineLayout = null,
    blend: ?*const c.WGPUBlendState = null,
};

fn name(comptime s: []const u8) c.WGPUStringView {
    return .{ .data = s.ptr, .length = s.len };
}

fn viewOf(tex: c.WGPUTexture) c.WGPUTextureView {
    return port.wgpuTextureCreateView(tex, null);
}

/// A view of mip `mip` of `tex`.
fn mipView(tex: c.WGPUTexture, mip: u32) c.WGPUTextureView {
    return port.wgpuTextureCreateView(tex, &.{ .baseMipLevel = mip, .mipLevelCount = 1, .baseArrayLayer = 0, .arrayLayerCount = 1, .dimension = c.WGPUTextureViewDimension_2D, .aspect = c.WGPUTextureAspect_All });
}

fn color(view: c.WGPUTextureView, load: c.WGPULoadOp, store: c.WGPUStoreOp, value: c.WGPUColor) c.WGPURenderPassColorAttachment {
    return .{ .view = view, .depthSlice = undefined_u32, .loadOp = load, .storeOp = store, .clearValue = value };
}

fn begin(enc: c.WGPUCommandEncoder, colors: []const c.WGPURenderPassColorAttachment, depth: ?*const c.WGPURenderPassDepthStencilAttachment) c.WGPURenderPassEncoder {
    return port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = colors.len, .colorAttachments = colors.ptr, .depthStencilAttachment = depth }).?;
}

fn end(pass: c.WGPURenderPassEncoder) void {
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
}

/// A D3D12 rig on `inst` (whose reference it takes), its device requested with `features` and the adapter's `maxVertexAttributes`
/// (`manyAttributes`), every other limit WebGPU's default.
fn initD3d(rig: *Rig, inst: *instance_mod.Instance, options: c.WGPURequestAdapterOptions, features: []const c.WGPUFeatureName) !void {
    rig.inst = inst;
    errdefer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&options, ar.info(spontaneous));
    try dt.eq(c.WGPURequestAdapterStatus_Success, ar.status);
    rig.adapter = ar.adapter;
    errdefer port.wgpuAdapterRelease(rig.adapter);
    var offered: c.WGPULimits = .{};
    _ = port.wgpuAdapterGetLimits(rig.adapter, &offered);
    var limits = adapter_mod.defaultLimits();
    limits.maxVertexAttributes = offered.maxVertexAttributes;
    rig.result = .{};
    var desc = rig.result.descriptor(spontaneous);
    desc.requiredFeatureCount = features.len;
    desc.requiredFeatures = features.ptr;
    desc.requiredLimits = &limits;
    _ = ar.adapterPtr().requestDevice(&desc, rig.result.info(spontaneous));
    try dt.eq(c.WGPURequestDeviceStatus_Success, rig.result.status);
    rig.dev = rig.result.device;
    rig.queue = port.wgpuDeviceGetQueue(rig.dev);
}

/// A D3D12 rig on the fake, its device requested with `features`.
fn initFake(rig: *Rig, cfg: fake.Config, features: []const c.WGPUFeatureName) !void {
    var conf = cfg;
    if (conf.adapters.len == 0) conf.adapters = &.{.{ .name = "Arc" }};
    fake.reset(conf);
    try initD3d(rig, try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{}), bt.d3d12_only, features);
}

fn endRig(rig: *Rig) !void {
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- passes, on both fakes

/// A clear stored, then loaded and discarded, then loaded again, which reads zeros (nothing defined it since the discard).
fn clearDiscardLoad(g: Gpu, out: []u8) !usize {
    const tex = g.texture(.{});
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    for ([_]struct { c.WGPULoadOp, c.WGPUStoreOp }{ .{ c.WGPULoadOp_Clear, c.WGPUStoreOp_Store }, .{ c.WGPULoadOp_Load, c.WGPUStoreOp_Discard }, .{ c.WGPULoadOp_Load, c.WGPUStoreOp_Store } }, 0..) |ops, i| {
        const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
        end(begin(enc, &.{color(view, ops[0], ops[1], .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 })}, null));
        g.submit(enc);
        if (i == 0) try g.readTexture(tex, 0, 4, 4, 4, out[0..64]);
    }
    try g.readTexture(tex, 0, 4, 4, 4, out[64..128]);
    try g.noErrors();
    if (!g.fake) {
        for (0..16) |p| try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, out[p * 4 ..][0..4]);
        try t.expect(std.mem.allEqual(u8, out[64..128], 0));
    }
    return 128;
}

/// A 4x multisampled clear resolved into a single-sampled target, the multisampled attachment discarded.
fn msaaResolve(g: Gpu, out: []u8) !usize {
    const ms = g.texture(.{ .usage = attachment, .samples = 4 });
    defer port.wgpuTextureRelease(ms);
    const target = g.texture(.{});
    defer port.wgpuTextureRelease(target);
    const mv = viewOf(ms);
    defer port.wgpuTextureViewRelease(mv);
    const tv = viewOf(target);
    defer port.wgpuTextureViewRelease(tv);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    var att = color(mv, c.WGPULoadOp_Clear, c.WGPUStoreOp_Discard, .{ .r = 1, .g = 0, .b = 0, .a = 1 });
    att.resolveTarget = tv;
    end(begin(enc, &.{att}, null));
    g.submit(enc);
    try g.readTexture(target, 0, 4, 4, 4, out[0..64]);
    try g.noErrors();
    for (0..16) |p| try t.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, out[p * 4 ..][0..4]);
    return 64;
}

/// `depth24plus-stencil8`: both aspects cleared and stored; then depth read-only while stencil is loaded and discarded; then depth
/// discarded while stencil is cleared again. The colour attachment beside it is what comes back.
fn depthStencilOps(g: Gpu, out: []u8) !usize {
    const ds = g.texture(.{ .format = c.WGPUTextureFormat_Depth24PlusStencil8, .usage = attachment });
    defer port.wgpuTextureRelease(ds);
    const col = g.texture(.{});
    defer port.wgpuTextureRelease(col);
    const dv = viewOf(ds);
    defer port.wgpuTextureViewRelease(dv);
    const cv = viewOf(col);
    defer port.wgpuTextureViewRelease(cv);
    const passes = [_]c.WGPURenderPassDepthStencilAttachment{
        .{ .view = dv, .depthLoadOp = c.WGPULoadOp_Clear, .depthStoreOp = c.WGPUStoreOp_Store, .depthClearValue = 0.25, .stencilLoadOp = c.WGPULoadOp_Clear, .stencilStoreOp = c.WGPUStoreOp_Store, .stencilClearValue = 7 },
        .{ .view = dv, .depthReadOnly = 1, .stencilLoadOp = c.WGPULoadOp_Load, .stencilStoreOp = c.WGPUStoreOp_Discard },
        .{ .view = dv, .depthLoadOp = c.WGPULoadOp_Load, .depthStoreOp = c.WGPUStoreOp_Discard, .stencilLoadOp = c.WGPULoadOp_Clear, .stencilStoreOp = c.WGPUStoreOp_Store, .stencilClearValue = 3 },
    };
    for (&passes) |*d| {
        const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
        end(begin(enc, &.{color(cv, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{ .r = 0, .g = 1, .b = 0, .a = 1 })}, d));
        g.submit(enc);
    }
    try g.readTexture(col, 0, 4, 4, 4, out[0..64]);
    try g.noErrors();
    return 64;
}

/// `depth32float` cleared and stored, then held read-only in a pass of its own (no colour attachment), then copied out.
fn depthReadOnly(g: Gpu, out: []u8) !usize {
    const ds = g.texture(.{ .format = c.WGPUTextureFormat_Depth32Float, .usage = attachment | copy_src });
    defer port.wgpuTextureRelease(ds);
    const dv = viewOf(ds);
    defer port.wgpuTextureViewRelease(dv);
    const passes = [_]c.WGPURenderPassDepthStencilAttachment{
        .{ .view = dv, .depthLoadOp = c.WGPULoadOp_Clear, .depthStoreOp = c.WGPUStoreOp_Store, .depthClearValue = 0.5 },
        .{ .view = dv, .depthReadOnly = 1 },
    };
    for (&passes) |*d| {
        const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
        end(begin(enc, &.{}, d));
        g.submit(enc);
    }
    try g.readTexture(ds, 0, 4, 4, 4, out[0..64]);
    try g.noErrors();
    for (0..16) |p| try t.expectEqual(@as(f32, 0.5), @as(f32, @bitCast(std.mem.readInt(u32, out[p * 4 ..][0..4], .little))));
    return 64;
}

const quad = [_]f32{ -1, -1, 1, -1, -1, 1, 1, 1 };
const green = [_]u8{ 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255 };
const quad_indices = [_]u16{ 0, 1, 2, 2, 1, 3 };

const vertex_layouts = [_]c.WGPUVertexBufferLayout{
    .{ .stepMode = c.WGPUVertexStepMode_Vertex, .arrayStride = 8, .attributeCount = 1, .attributes = &[_]c.WGPUVertexAttribute{.{ .format = c.WGPUVertexFormat_Float32x2, .offset = 0, .shaderLocation = 0 }} },
    .{ .stepMode = c.WGPUVertexStepMode_Vertex, .arrayStride = 4, .attributeCount = 1, .attributes = &[_]c.WGPUVertexAttribute{.{ .format = c.WGPUVertexFormat_Unorm8x4, .offset = 0, .shaderLocation = 1 }} },
};

/// A quad of green vertices from two vertex buffers and 16-bit indices, then a non-indexed draw of its first triangle with
/// another viewport, scissor and stencil reference: what each draw ran with.
fn drawPass(g: Gpu, out: []u8) !usize {
    const tex = g.texture(.{});
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts });
    defer port.wgpuRenderPipelineRelease(p);
    const pos = g.filled(c.WGPUBufferUsage_Vertex, std.mem.sliceAsBytes(&quad));
    defer port.wgpuBufferRelease(pos);
    const cols = g.filled(c.WGPUBufferUsage_Vertex, &green);
    defer port.wgpuBufferRelease(cols);
    const ix = g.filled(c.WGPUBufferUsage_Index, std.mem.sliceAsBytes(&quad_indices));
    defer port.wgpuBufferRelease(ix);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{ .r = 0, .g = 0, .b = 1, .a = 1 })}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, pos, 0, whole);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 1, cols, 0, whole);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, ix, c.WGPUIndexFormat_Uint16, 0, whole);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 6, 1, 0, 0, 0);
    port.wgpuRenderPassEncoderSetViewport(pass, 0, 0, 2, 2, 0, 1);
    port.wgpuRenderPassEncoderSetScissorRect(pass, 0, 0, 2, 2);
    port.wgpuRenderPassEncoderSetStencilReference(pass, 5);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    end(pass);
    g.submit(enc);
    try g.readTexture(tex, 0, 4, 4, 4, out[0..64]);
    try g.noErrors();
    if (!g.fake) for (0..16) |k| try t.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, out[k * 4 ..][0..4]);
    return 64;
}

/// A pass that writes timestamps at its start and its end, copied out; on a device, the end is not before the start.
fn passTimestamps(g: Gpu, out: []u8) !usize {
    const tex = g.texture(.{});
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const set = port.wgpuDeviceCreateQuerySet(g.dev, &.{ .type = c.WGPUQueryType_Timestamp, .count = 3 });
    defer port.wgpuQuerySetRelease(set);
    const dst = g.buffer(c.WGPUBufferUsage_QueryResolve | c.WGPUBufferUsage_CopySrc, 256);
    defer port.wgpuBufferRelease(dst);
    const rb = g.buffer(map_read, 24);
    defer port.wgpuBufferRelease(rb);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const tw: c.WGPUPassTimestampWrites = .{ .querySet = set, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1 };
    const att = [_]c.WGPURenderPassColorAttachment{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})};
    end(port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att, .timestampWrites = &tw }).?);
    // Query 2 is not written: the copy fills it with zeros.
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 3, dst, 0);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, dst, 0, rb, 0, 24);
    g.submit(enc);
    var bytes: [24]u8 = undefined;
    try g.read(rb, &bytes);
    try g.noErrors();
    const first = std.mem.readInt(u64, bytes[0..8], .little);
    const last = std.mem.readInt(u64, bytes[8..16], .little);
    try t.expect(first != 0 and last >= first);
    try t.expectEqual(@as(u64, 0), std.mem.readInt(u64, bytes[16..24], .little));
    _ = out;
    return 0;
}

/// `timestamp_query` and `timestamp_query_inside_passes`.
const inside_feature = [_]c.WGPUFeatureName{ c.WGPUFeatureName_TimestampQuery, @backingInt(abi.Feature.timestamp_query_inside_passes) };

/// A pass that writes a timestamp inside it (`timestamp_query_inside_passes`), between the ones at its start and end; on a
/// device the three are in order.
fn insidePassTimestamps(g: Gpu, out: []u8) !usize {
    const tex = g.texture(.{});
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const set = port.wgpuDeviceCreateQuerySet(g.dev, &.{ .type = c.WGPUQueryType_Timestamp, .count = 3 });
    defer port.wgpuQuerySetRelease(set);
    const dst = g.buffer(c.WGPUBufferUsage_QueryResolve | c.WGPUBufferUsage_CopySrc, 256);
    defer port.wgpuBufferRelease(dst);
    const rb = g.buffer(map_read, 24);
    defer port.wgpuBufferRelease(rb);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const tw: c.WGPUPassTimestampWrites = .{ .querySet = set, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 2 };
    const att = [_]c.WGPURenderPassColorAttachment{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})};
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att, .timestampWrites = &tw }).?;
    ext.renderPassWriteTimestamp(pass, set, 1);
    end(pass);
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 3, dst, 0);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, dst, 0, rb, 0, 24);
    g.submit(enc);
    var bytes: [24]u8 align(8) = undefined;
    try g.read(rb, &bytes);
    try g.noErrors();
    const ts = std.mem.bytesAsSlice(u64, &bytes);
    if (!g.fake) try t.expect(ts[0] != 0 and ts[0] <= ts[1] and ts[1] <= ts[2]);
    _ = out;
    return 0;
}

/// A pass whose occlusion set's query 0 brackets one point and query 2 nothing, resolved with query 1, which nothing wrote: zero or
/// not, as bytes (Vulkan counts samples, D3D12's binary queries answer 1), are 1, 0, 0. The fakes count a draw as passing.
fn occlusionQueries(g: Gpu, out: []u8) !usize {
    const tex = g.texture(.{ .width = 16, .height = 4 });
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.index_points, .topology = c.WGPUPrimitiveTopology_PointList });
    defer port.wgpuRenderPipelineRelease(p);
    const set = port.wgpuDeviceCreateQuerySet(g.dev, &.{ .type = c.WGPUQueryType_Occlusion, .count = 3 });
    defer port.wgpuQuerySetRelease(set);
    const dst = g.buffer(c.WGPUBufferUsage_QueryResolve | c.WGPUBufferUsage_CopySrc, 256);
    defer port.wgpuBufferRelease(dst);
    const rb = g.buffer(map_read, 24);
    defer port.wgpuBufferRelease(rb);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const att = [_]c.WGPURenderPassColorAttachment{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})};
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att, .occlusionQuerySet = set }).?;
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderBeginOcclusionQuery(pass, 0);
    port.wgpuRenderPassEncoderDraw(pass, 1, 1, 0, 0);
    port.wgpuRenderPassEncoderEndOcclusionQuery(pass);
    port.wgpuRenderPassEncoderBeginOcclusionQuery(pass, 2);
    port.wgpuRenderPassEncoderEndOcclusionQuery(pass);
    end(pass);
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 3, dst, 0);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, dst, 0, rb, 0, 24);
    g.submit(enc);
    var bytes: [24]u8 align(8) = undefined;
    try g.read(rb, &bytes);
    try g.noErrors();
    for (std.mem.bytesAsSlice(u64, &bytes), out[0..3]) |v, *o| o.* = @intFromBool(v != 0);
    try t.expectEqualSlices(u8, &.{ 1, 0, 0 }, out[0..3]);
    return 3;
}

/// What a pass scenario left in the fake's logs, in the terms both fakes share, and the texels it read back.
const Logged = struct {
    passes: u32,
    pass_clears: u32,
    discards: u32,
    resolves: u32,
    draws: u32,
    timestamp_writes: u32,
    records: [8]gpu.PassRecord.Neutral,
    draws_seen: [4]?Seen,
    texels: [128]u8,

    const Seen = struct { indexed: bool, count: u32, instances: u32, first: u32, base_vertex: i32, first_instance: u32, viewport: gpu.Viewport, scissor: gpu.Rect, stencil_reference: u32, vertex_offsets: [2]?u64, index_offset: ?u64 };

    fn take(texels: []const u8) Logged {
        const l = gpu.log;
        var out: Logged = .{ .passes = l.passes, .pass_clears = l.pass_clears, .discards = l.discards, .resolves = l.resolves, .draws = l.draws, .timestamp_writes = l.timestamp_writes, .records = undefined, .draws_seen = @splat(null), .texels = @splat(0) };
        for (&out.records, l.pass_log[0..8]) |*o, r| o.* = r.neutral();
        for (&out.draws_seen, l.draw_log[0..4]) |*o, maybe| {
            const d = maybe orelse continue;
            // Vulkan's viewport is flipped (a negative height from the bottom); WebGPU's is D3D's.
            var vp = d.viewport;
            if (vp.height < 0) {
                vp.y += vp.height;
                vp.height = -vp.height;
            }
            o.* = .{ .indexed = d.indexed, .count = d.count, .instances = d.instances, .first = d.first, .base_vertex = d.base_vertex, .first_instance = d.first_instance, .viewport = vp, .scissor = d.scissor, .stencil_reference = d.stencil_reference, .vertex_offsets = .{ if (d.vertex[0]) |v| v.offset else null, if (d.vertex[1]) |v| v.offset else null }, .index_offset = if (d.index) |ix| ix.offset else null };
        }
        @memcpy(out.texels[0..texels.len], texels);
        return out;
    }
};

/// The Vulkan fake's devices of the running test, which it reads until the next reset: one that writes timestamps.
var vk_devices: [1]vk_fake.Device = undefined;

/// Runs `scenario` on the Vulkan fake and on the D3D12 fake, each device requested with `features`, and expects the same logs.
fn sameOnBoth(comptime scenario: fn (Gpu, []u8) anyerror!usize, features: []const c.WGPUFeatureName) !void {
    var buf: [128]u8 = undefined;
    // Vulkan's 1.3 path: the 1.1 path stores a read-only aspect, the one difference in its pass log (`trace_tests.zig`).
    dt.usePath(false);
    defer dt.usePath(null);
    vk_devices[0] = dt.fakeDevice("gpu", @import("../vk.zig").c.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    vk_devices[0].desc.limits.timestampComputeAndGraphics = 1;
    vk_devices[0].desc.timestamp_valid_bits = 64;
    var vr: core_bt.Rig = undefined;
    try vr.initWith(.{ .devices = &vk_devices }, std.heap.page_allocator, true, features);
    const n = try scenario(.ofVk(&vr), &buf);
    const vk_log: Logged = .take(buf[0..n]);
    try vr.deinit();

    var dr: Rig = undefined;
    try initFake(&dr, .{}, features);
    const m = try scenario(.ofD3d(&dr), &buf);
    const d3d_log: Logged = .take(buf[0..m]);
    try endRig(&dr);
    try t.expectEqualDeep(vk_log, d3d_log);
}

test "every pass scenario leaves the same pass log, draw log and texels on the D3D12 fake as on the Vulkan fake" {
    try sameOnBoth(clearDiscardLoad, &.{});
    try sameOnBoth(msaaResolve, &.{});
    try sameOnBoth(depthStencilOps, &.{});
    try sameOnBoth(depthReadOnly, &.{});
    try sameOnBoth(drawPass, &.{});
    try sameOnBoth(passTimestamps, &timestamp_feature);
    try sameOnBoth(insidePassTimestamps, &inside_feature);
    try sameOnBoth(occlusionQueries, &.{});
    try t.expectEqual(@as(u32, 2), fake.seen.occlusion_queries);
}

// ---------------------------------------------------------------- render scenarios on every device

/// Each point lands on pixel (`vertex_index`, `instance_index`) and is coloured with them. A draw of 2 vertices from vertex 3,
/// instances 1 and 2; an indexed draw of indices 0 and 1 with base vertex 9 and first instance 0. `vertex_index` is WGSL's in both
/// only if D3D's `SV_VertexID` leaves out the first vertex and the base vertex and the system constants add them.
fn builtinIndices(g: Gpu) !void {
    const tex = g.texture(.{ .width = 16, .height = 4 });
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.index_points, .topology = c.WGPUPrimitiveTopology_PointList });
    defer port.wgpuRenderPipelineRelease(p);
    const ix = g.filled(c.WGPUBufferUsage_Index, std.mem.sliceAsBytes(&[_]u32{ 0, 1 }));
    defer port.wgpuBufferRelease(ix);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderDraw(pass, 2, 2, 3, 1);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, ix, c.WGPUIndexFormat_Uint32, 0, whole);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 2, 1, 0, 9, 0);
    end(pass);
    g.submit(enc);
    var px: [16 * 4 * 4]u8 = undefined;
    try g.readTexture(tex, 0, 16, 4, 4, &px);
    try g.noErrors();
    if (g.fake) {
        // The system constants each draw ran with: the first vertex, or the base vertex, and the first instance.
        try t.expectEqual(@as(?[2]u32, .{ 9, 0 }), fake.seen.last_draw.constants);
        return;
    }
    for (0..4) |y| for (0..16) |x| {
        const lit = (y >= 1 and y <= 2 and (x == 3 or x == 4)) or (y == 0 and (x == 9 or x == 10));
        const want: [4]u8 = if (lit) .{ @intCast(x), @intCast(y), 0, 255 } else .{ 0, 0, 0, 0 };
        t.expectEqualSlices(u8, &want, px[(y * 16 + x) * 4 ..][0..4]) catch |e| {
            std.debug.print("pixel ({d}, {d})\n", .{ x, y });
            return e;
        };
    };
}

/// The draws of `builtinIndices`, made indirect from one buffer: the pre-pass writes each record led by the system constants
/// (`index_points` reads both built-ins), and `ExecuteIndirect` with the pipeline's signatures sets them, so the points land where
/// the direct draws put them. The plain draw's first instance is 1, which draws nothing on a device without
/// `indirect_first_instance` (`with_feature`). On the fake, which runs no shader, the pre-pass's output is not known and runs
/// nothing; the calls and their states are checked.
fn indirectIndices(g: Gpu, with_feature: bool) !void {
    const tex = g.texture(.{ .width = 16, .height = 4 });
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.index_points, .topology = c.WGPUPrimitiveTopology_PointList });
    defer port.wgpuRenderPipelineRelease(p);
    const ix = g.filled(c.WGPUBufferUsage_Index, std.mem.sliceAsBytes(&[_]u32{ 0, 1 }));
    defer port.wgpuBufferRelease(ix);
    const args = g.filled(c.WGPUBufferUsage_Indirect, std.mem.sliceAsBytes(&[_]u32{ 2, 2, 3, 1, 2, 1, 0, 9, 0 }));
    defer port.wgpuBufferRelease(args);
    const before = fake.seen.indirect_executes;
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderDrawIndirect(pass, args, 0);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, ix, c.WGPUIndexFormat_Uint32, 0, whole);
    port.wgpuRenderPassEncoderDrawIndexedIndirect(pass, args, 16);
    end(pass);
    g.submit(enc);
    var px: [16 * 4 * 4]u8 = undefined;
    try g.readTexture(tex, 0, 16, 4, 4, &px);
    try g.noErrors();
    if (g.fake) return t.expectEqual(before + 2, fake.seen.indirect_executes);
    for (0..4) |y| for (0..16) |x| {
        const lit = (with_feature and y >= 1 and y <= 2 and (x == 3 or x == 4)) or (y == 0 and (x == 9 or x == 10));
        const want: [4]u8 = if (lit) .{ @intCast(x), @intCast(y), 0, 255 } else .{ 0, 0, 0, 0 };
        t.expectEqualSlices(u8, &want, px[(y * 16 + x) * 4 ..][0..4]) catch |e| {
            std.debug.print("pixel ({d}, {d})\n", .{ x, y });
            return e;
        };
    };
}

/// `builtinIndices`' draws as multi-draws: the plain draw and one of no instances in one `multiDrawIndirect`, the indexed draw
/// from a `multiDrawIndexedIndirectCount` of two records whose count says 1. Each goes through the pre-pass (`index_points` reads
/// the built-ins) and `ExecuteIndirect` of the most and, for the second, the count the pre-pass wrote.
fn multiIndices(g: Gpu) !void {
    const tex = g.texture(.{ .width = 16, .height = 4 });
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.index_points, .topology = c.WGPUPrimitiveTopology_PointList });
    defer port.wgpuRenderPipelineRelease(p);
    const ix = g.filled(c.WGPUBufferUsage_Index, std.mem.sliceAsBytes(&[_]u32{ 0, 1 }));
    defer port.wgpuBufferRelease(ix);
    const plain = g.filled(c.WGPUBufferUsage_Indirect, std.mem.sliceAsBytes(&[_]u32{ 2, 2, 3, 1, 5, 0, 0, 0 }));
    defer port.wgpuBufferRelease(plain);
    const indexed = g.filled(c.WGPUBufferUsage_Indirect, std.mem.sliceAsBytes(&[_]u32{ 2, 1, 0, 9, 0, 2, 2, 0, 0, 0, 1 }));
    defer port.wgpuBufferRelease(indexed);
    const before = fake.seen.indirect_executes;
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    ext.renderPassMultiDrawIndirect(pass, plain, 0, 2);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, ix, c.WGPUIndexFormat_Uint32, 0, whole);
    ext.renderPassMultiDrawIndexedIndirectCount(pass, indexed, 0, indexed, 40, 2);
    end(pass);
    g.submit(enc);
    var px: [16 * 4 * 4]u8 = undefined;
    try g.readTexture(tex, 0, 16, 4, 4, &px);
    try g.noErrors();
    if (g.fake) return t.expectEqual(before + 2, fake.seen.indirect_executes);
    for (0..4) |y| for (0..16) |x| {
        const lit = (y >= 1 and y <= 2 and (x == 3 or x == 4)) or (y == 0 and (x == 9 or x == 10));
        const want: [4]u8 = if (lit) .{ @intCast(x), @intCast(y), 0, 255 } else .{ 0, 0, 0, 0 };
        t.expectEqualSlices(u8, &want, px[(y * 16 + x) * 4 ..][0..4]) catch |e| {
            std.debug.print("pixel ({d}, {d})\n", .{ x, y });
            return e;
        };
    };
}

const multi_features = [_]c.WGPUFeatureName{ c.WGPUFeatureName_IndirectFirstInstance, @backingInt(@import("../adapter.zig").Feature.multi_draw_indirect_count) };

test "multi-draws on the fake: pre-pass, then ExecuteIndirect of the most and the count" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &multi_features);
    try multiIndices(.ofD3d(&rig));
    try endRig(&rig);
}

test "multi-draws on the system's D3D12, on the GPU and on WARP: the points land where the single draws put them (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        var rig: Rig = undefined;
        try initD3d(&rig, try instance_mod.createSystem(), options, &multi_features);
        defer rig.deinit();
        multiIndices(.ofD3d(&rig)) catch |e| {
            std.debug.print("on {s}\n", .{if (options.forceFallbackAdapter != 0) "WARP" else "the GPU"});
            return e;
        };
    }
}

const first_instance_feature = [_]c.WGPUFeatureName{c.WGPUFeatureName_IndirectFirstInstance};

fn firstInstanceIf(with: bool) []const c.WGPUFeatureName {
    return if (with) &first_instance_feature else &.{};
}

test "indirect draws on the fake: pre-pass, then ExecuteIndirect with the pipeline's signatures" {
    for ([_]bool{ true, false }) |with| {
        var rig: Rig = undefined;
        try initFake(&rig, .{}, firstInstanceIf(with));
        try indirectIndices(.ofD3d(&rig), with);
        try endRig(&rig);
    }
}

test "a plain indirect draw on the fake, which the port does not rewrite, runs the records the CPU wrote, up to the count" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &multi_features);
    try plainIndirect(.ofD3d(&rig));
    try endRig(&rig);
}

/// Plain multi-draws without constants (`vertex_color` reads no built-in) on a device with `indirect_first_instance`: the port
/// passes the caller's records to `ExecuteIndirect` as they are, so the fake runs them, two, and the one a count of 1 lets through.
fn plainIndirect(g: Gpu) !void {
    const tex = g.texture(.{});
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts });
    defer port.wgpuRenderPipelineRelease(p);
    try t.expectEqual(@as(?u8, null), halPipeline(p).d3d12.draw_constants);
    const pos = g.filled(c.WGPUBufferUsage_Vertex, std.mem.sliceAsBytes(&quad));
    defer port.wgpuBufferRelease(pos);
    const cols = g.filled(c.WGPUBufferUsage_Vertex, &green);
    defer port.wgpuBufferRelease(cols);
    // Two records, and a count of 1 after them for the counted draw.
    const args = g.filled(c.WGPUBufferUsage_Indirect, std.mem.sliceAsBytes(&[_]u32{ 3, 2, 1, 1, 4, 1, 0, 0, 1 }));
    defer port.wgpuBufferRelease(args);
    const v = gpu.log.violations;
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, pos, 0, whole);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 1, cols, 0, whole);
    ext.renderPassMultiDrawIndirect(pass, args, 0, 2);
    ext.renderPassMultiDrawIndirectCount(pass, args, 0, args, 32, 2);
    end(pass);
    g.submit(enc);
    _ = port.wgpuDevicePoll(g.dev, 1, null);
    try g.noErrors();
    try t.expectEqual(v, gpu.log.violations);
    try t.expectEqual(@as(u32, 2), fake.seen.indirect_executes);
    try t.expectEqual(@as(u32, 3), fake.seen.indirect_records);
    try t.expectEqual(@as(u32, 3), gpu.log.draws);
    for (gpu.log.draw_log[0..3], [_][4]u32{ .{ 3, 2, 1, 1 }, .{ 4, 1, 0, 0 }, .{ 3, 2, 1, 1 } }) |maybe, want| {
        const d = maybe.?;
        try t.expect(!d.indexed);
        try t.expectEqual(want, [4]u32{ d.count, d.instances, d.first, d.first_instance });
    }
}

test "indirect draws on the system's D3D12, on the GPU and on WARP: the points land where the direct draws put them (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| for ([_]bool{ true, false }) |with| {
        var rig: Rig = undefined;
        try initD3d(&rig, try instance_mod.createSystem(), options, firstInstanceIf(with));
        defer rig.deinit();
        indirectIndices(.ofD3d(&rig), with) catch |e| {
            std.debug.print("on {s}, with indirect_first_instance {}\n", .{ if (options.forceFallbackAdapter != 0) "WARP" else "the GPU", with });
            return e;
        };
    };
}

/// `position.w` and `position.z` in a fragment shader, for a triangle at clip-space w 2 and z 0.5: WGSL's `w` is `1 / w`, its z
/// the depth (`0.5 / 2`).
fn fragmentW(g: Gpu) !void {
    const fmt = c.WGPUTextureFormat_RGBA32Float;
    const tex = g.texture(.{ .format = fmt });
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.frag_w, .format = fmt });
    defer port.wgpuRenderPipelineRelease(p);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    end(pass);
    g.submit(enc);
    var px: [4 * 4 * 16]u8 = undefined;
    try g.readTexture(tex, 0, 4, 4, 16, &px);
    try g.noErrors();
    if (g.fake) return;
    const w: f32 = @bitCast(std.mem.readInt(u32, px[0..4], .little));
    const z: f32 = @bitCast(std.mem.readInt(u32, px[4..8], .little));
    if (std.c.getenv("WGZ_D3D12_REPORT") != null) std.debug.print("fragment position.w {d}, position.z {d}\n", .{ w, z });
    try t.expectEqual(@as(f32, 0.5), w);
    try t.expectEqual(@as(f32, 0.25), z);
}

/// Rendering mip 1 of a texture while sampling its mip 0 in the same pass: mip 0 is a shader resource and mip 1 a render target
/// at once, each subresource in its own state.
fn sampleOtherMip(g: Gpu) !void {
    const tex = g.texture(.{ .width = 8, .height = 8, .mips = 2, .usage = attachment | binding | copy_dst | copy_src });
    defer port.wgpuTextureRelease(tex);
    var data: [8 * 8 * 4]u8 = undefined;
    for (&data, 0..) |*b, i| b.* = @intCast(i % 251);
    const l: c.WGPUTexelCopyBufferLayout = .{ .bytesPerRow = 32, .rowsPerImage = 8 };
    port.wgpuQueueWriteTexture(g.queue, &.{ .texture = tex, .aspect = c.WGPUTextureAspect_All }, &data, data.len, &l, &.{ .width = 8, .height = 8, .depthOrArrayLayers = 1 });
    const p = g.pipeline(.{ .code = shaders.half_mip });
    defer port.wgpuRenderPipelineRelease(p);
    const src = mipView(tex, 0);
    defer port.wgpuTextureViewRelease(src);
    const dst = mipView(tex, 1);
    defer port.wgpuTextureViewRelease(dst);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(p, 0);
    defer port.wgpuBindGroupLayoutRelease(bgl);
    const entries = [_]c.WGPUBindGroupEntry{.{ .binding = 0, .textureView = src }};
    const grp = port.wgpuDeviceCreateBindGroup(g.dev, &.{ .layout = bgl, .entryCount = 1, .entries = &entries });
    defer port.wgpuBindGroupRelease(grp);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(dst, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, grp, 0, null);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    end(pass);
    g.submit(enc);
    var px: [4 * 4 * 4]u8 = undefined;
    try g.readTexture(tex, 1, 4, 4, 4, &px);
    var again: [8 * 8 * 4]u8 = undefined;
    try g.readTexture(tex, 0, 8, 8, 4, &again);
    try g.noErrors();
    if (g.fake) return;
    for (0..4) |y| for (0..4) |x| try t.expectEqualSlices(u8, data[((2 * y) * 8 + 2 * x) * 4 ..][0..4], px[(y * 4 + x) * 4 ..][0..4]);
    try t.expectEqualSlices(u8, &data, &again);
}

/// Rendering mip 2 of a texture while two draws sample mip 0 and mip 1 through two groups in the same pass: the pass's reads of
/// the texture span both views (`translate.zig`'s `spanOf`), each read subresource is a shader resource and mip 2 a render target.
/// The second draw covers the first, so mip 2 holds every other texel of mip 1.
fn sampleTwoMips(g: Gpu) !void {
    const tex = g.texture(.{ .width = 8, .height = 8, .mips = 3, .usage = attachment | binding | copy_dst | copy_src });
    defer port.wgpuTextureRelease(tex);
    var mip0: [8 * 8 * 4]u8 = undefined;
    for (&mip0, 0..) |*b, i| b.* = @intCast(i % 251);
    var mip1: [4 * 4 * 4]u8 = undefined;
    for (&mip1, 0..) |*b, i| b.* = @intCast(255 - i);
    for ([_][]const u8{ &mip0, &mip1 }, 0..) |data, mip| {
        const side: u32 = @as(u32, 8) >> @intCast(mip);
        const l: c.WGPUTexelCopyBufferLayout = .{ .bytesPerRow = side * 4, .rowsPerImage = side };
        port.wgpuQueueWriteTexture(g.queue, &.{ .texture = tex, .mipLevel = @intCast(mip), .aspect = c.WGPUTextureAspect_All }, data.ptr, data.len, &l, &.{ .width = side, .height = side, .depthOrArrayLayers = 1 });
    }
    const p = g.pipeline(.{ .code = shaders.half_mip });
    defer port.wgpuRenderPipelineRelease(p);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(p, 0);
    defer port.wgpuBindGroupLayoutRelease(bgl);
    var views: [2]c.WGPUTextureView = undefined;
    var groups: [2]c.WGPUBindGroup = undefined;
    for (&views, &groups, 0..) |*v, *grp, mip| {
        v.* = mipView(tex, @intCast(mip));
        const entries = [_]c.WGPUBindGroupEntry{.{ .binding = 0, .textureView = v.* }};
        grp.* = port.wgpuDeviceCreateBindGroup(g.dev, &.{ .layout = bgl, .entryCount = 1, .entries = &entries });
    }
    defer for (views, groups) |v, grp| {
        port.wgpuBindGroupRelease(grp);
        port.wgpuTextureViewRelease(v);
    };
    const dst = mipView(tex, 2);
    defer port.wgpuTextureViewRelease(dst);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(dst, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    for (groups) |grp| {
        port.wgpuRenderPassEncoderSetBindGroup(pass, 0, grp, 0, null);
        port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    }
    end(pass);
    g.submit(enc);
    var px: [2 * 2 * 4]u8 = undefined;
    try g.readTexture(tex, 2, 2, 2, 4, &px);
    var again0: [8 * 8 * 4]u8 = undefined;
    try g.readTexture(tex, 0, 8, 8, 4, &again0);
    var again1: [4 * 4 * 4]u8 = undefined;
    try g.readTexture(tex, 1, 4, 4, 4, &again1);
    try g.noErrors();
    if (g.fake) return;
    for (0..2) |y| for (0..2) |x| try t.expectEqualSlices(u8, mip1[((2 * y) * 4 + 2 * x) * 4 ..][0..4], px[(y * 2 + x) * 4 ..][0..4]);
    try t.expectEqualSlices(u8, &mip0, &again0);
    try t.expectEqualSlices(u8, &mip1, &again1);
}

/// A depth test across two passes: the first clears depth to 1 and draws red at 0.5, writing depth; the second holds depth
/// read-only and draws green at 0.7 (behind, so not drawn) and blue at 0.25 (in front).
fn depthTest(g: Gpu) !void {
    const ds = g.texture(.{ .format = c.WGPUTextureFormat_Depth32Float, .usage = attachment });
    defer port.wgpuTextureRelease(ds);
    const col = g.texture(.{});
    defer port.wgpuTextureRelease(col);
    const dv = viewOf(ds);
    defer port.wgpuTextureViewRelease(dv);
    const cv = viewOf(col);
    defer port.wgpuTextureViewRelease(cv);
    const Params = extern struct { color: [4]f32, z: f32, pad: [3]f32 = @splat(0) };
    const params = [_]Params{ .{ .color = .{ 1, 0, 0, 1 }, .z = 0.5 }, .{ .color = .{ 0, 1, 0, 1 }, .z = 0.7 }, .{ .color = .{ 0, 0, 1, 1 }, .z = 0.25 } };
    var bytes: [3 * 256]u8 = @splat(0);
    for (params, 0..) |pr, i| @memcpy(bytes[i * 256 ..][0..@sizeOf(Params)], std.mem.asBytes(&pr));
    const ub = g.filled(c.WGPUBufferUsage_Uniform, &bytes);
    defer port.wgpuBufferRelease(ub);
    const write = g.pipeline(.{ .code = shaders.flat_depth, .depth = .{ .format = c.WGPUTextureFormat_Depth32Float, .depthWriteEnabled = c.WGPUOptionalBool_True, .depthCompare = c.WGPUCompareFunction_Less } });
    defer port.wgpuRenderPipelineRelease(write);
    const test_only = g.pipeline(.{ .code = shaders.flat_depth, .depth = .{ .format = c.WGPUTextureFormat_Depth32Float, .depthWriteEnabled = c.WGPUOptionalBool_False, .depthCompare = c.WGPUCompareFunction_Less } });
    defer port.wgpuRenderPipelineRelease(test_only);
    var groups: [3]c.WGPUBindGroup = undefined;
    for (&groups, 0..) |*grp, i| {
        const bgl = port.wgpuRenderPipelineGetBindGroupLayout(if (i == 0) write else test_only, 0);
        defer port.wgpuBindGroupLayoutRelease(bgl);
        const e = [_]c.WGPUBindGroupEntry{.{ .binding = 0, .buffer = ub, .offset = i * 256, .size = @sizeOf(Params) }};
        grp.* = port.wgpuDeviceCreateBindGroup(g.dev, &.{ .layout = bgl, .entryCount = 1, .entries = &e });
    }
    defer for (groups) |grp| port.wgpuBindGroupRelease(grp);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const first: c.WGPURenderPassDepthStencilAttachment = .{ .view = dv, .depthLoadOp = c.WGPULoadOp_Clear, .depthStoreOp = c.WGPUStoreOp_Store, .depthClearValue = 1 };
    var pass = begin(enc, &.{color(cv, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, &first);
    port.wgpuRenderPassEncoderSetPipeline(pass, write);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, groups[0], 0, null);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    end(pass);
    const second: c.WGPURenderPassDepthStencilAttachment = .{ .view = dv, .depthReadOnly = 1 };
    pass = begin(enc, &.{color(cv, c.WGPULoadOp_Load, c.WGPUStoreOp_Store, .{})}, &second);
    port.wgpuRenderPassEncoderSetPipeline(pass, test_only);
    for (groups[1..]) |grp| {
        port.wgpuRenderPassEncoderSetBindGroup(pass, 0, grp, 0, null);
        port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    }
    end(pass);
    g.submit(enc);
    var px: [64]u8 = undefined;
    try g.readTexture(col, 0, 4, 4, 4, &px);
    try g.noErrors();
    if (g.fake) return;
    for (0..16) |k| try t.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, px[k * 4 ..][0..4]);
}

/// More draws in one pass than a buffer scope holds, each with a vertex buffer of its own: every buffer is in its state before the
/// pass, the ones past the scope's room included. Each draws the quad's top-left quarter.
fn manyBuffers(g: Gpu) !void {
    const tex = g.texture(.{});
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const p = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts });
    defer port.wgpuRenderPipelineRelease(p);
    const cols = g.filled(c.WGPUBufferUsage_Vertex, &green);
    defer port.wgpuBufferRelease(cols);
    const n = 70;
    const before = fake.seen.draws;
    var bufs: [n]c.WGPUBuffer = undefined;
    for (&bufs) |*b| b.* = g.filled(c.WGPUBufferUsage_Vertex, std.mem.sliceAsBytes(&quad));
    defer for (bufs) |b| port.wgpuBufferRelease(b);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 1, cols, 0, whole);
    for (bufs) |b| {
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, b, 0, whole);
        port.wgpuRenderPassEncoderDraw(pass, 4, 1, 0, 0);
    }
    end(pass);
    g.submit(enc);
    var px: [64]u8 = undefined;
    try g.readTexture(tex, 0, 4, 4, 4, &px);
    try g.noErrors();
    if (g.fake) {
        try t.expectEqual(before + n, fake.seen.draws);
        return;
    }
    // A list of 4 vertices draws the triangle (0, 1, 2): bottom-left, bottom-right and top-left, the half below the diagonal from
    // the top-left corner (whose own pixels the fill rule decides).
    for (0..4) |y| for (0..4) |x| {
        const want: [4]u8 = if (x < y) .{ 0, 255, 0, 255 } else if (x > y) .{ 0, 0, 0, 0 } else continue;
        try t.expectEqualSlices(u8, &want, px[(y * 4 + x) * 4 ..][0..4]);
    };
}

/// A pipeline that reads as many vertex attributes as the device's `maxVertexAttributes` (30 or 32, `fixtures/shaders.zig`'s
/// `attributes`) and both `vertex_index` and `instance_index`: its input signature, the built-ins' rows after the attributes', fits
/// D3D12's 32 input registers. Red is the attributes' sum, 1/64 each.
fn manyAttributes(g: Gpu) !void {
    const n = g.result.devicePtr().limits.maxVertexAttributes;
    const code = switch (n) {
        30 => shaders.attributes_30,
        32 => shaders.attributes_32,
        else => return error.TestUnexpectedResult,
    };
    var attrs: [32]c.WGPUVertexAttribute = undefined;
    for (attrs[0..n], 0..) |*a, k| a.* = .{ .format = c.WGPUVertexFormat_Float32, .offset = k * 4, .shaderLocation = @intCast(k) };
    const layouts = [_]c.WGPUVertexBufferLayout{.{ .stepMode = c.WGPUVertexStepMode_Vertex, .arrayStride = n * 4, .attributeCount = n, .attributes = &attrs }};
    const p = g.pipeline(.{ .code = code, .buffers = &layouts });
    defer port.wgpuRenderPipelineRelease(p);
    var values: [3 * 32]f32 = @splat(1.0 / 64.0);
    const vb = g.filled(c.WGPUBufferUsage_Vertex, std.mem.sliceAsBytes(values[0 .. 3 * n]));
    defer port.wgpuBufferRelease(vb);
    const tex = g.texture(.{});
    defer port.wgpuTextureRelease(tex);
    const view = viewOf(tex);
    defer port.wgpuTextureViewRelease(view);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vb, 0, whole);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    end(pass);
    g.submit(enc);
    var px: [64]u8 = undefined;
    try g.readTexture(tex, 0, 4, 4, 4, &px);
    try g.noErrors();
    if (g.fake) return;
    const red: u8 = @intFromFloat(@round(@as(f32, @floatFromInt(n)) / 64.0 * 255.0));
    for (0..16) |k| {
        try t.expect(@abs(@as(i16, px[k * 4]) - red) <= 1);
        try t.expectEqualSlices(u8, &.{ 0, 0, 255 }, px[k * 4 + 1 ..][0..3]);
    }
}

/// Sampling one aspect of a combined depth-stencil attachment of format `ds_format` while the pass holds that aspect read-only and
/// writes the other:
/// the depth (`sample_depth`, 0.5) while the draw replaces the stencil with 7, or the stencil (`sample_stencil`, 5) while the
/// draw writes depth. Each plane of the one subresource is in its own state: the sampled one a shader resource and read-only
/// depth, the written one `DEPTH_WRITE`. Red is the sampled texel.
fn sampleOtherAspect(g: Gpu, comptime depth_sampled: bool, ds_format: c.WGPUTextureFormat) !void {
    const ds = g.texture(.{ .format = ds_format, .usage = attachment | binding });
    defer port.wgpuTextureRelease(ds);
    const col = g.texture(.{});
    defer port.wgpuTextureRelease(col);
    const dv = viewOf(ds);
    defer port.wgpuTextureViewRelease(dv);
    const cv = viewOf(col);
    defer port.wgpuTextureViewRelease(cv);
    const aspect = if (depth_sampled) c.WGPUTextureAspect_DepthOnly else c.WGPUTextureAspect_StencilOnly;
    const sv = port.wgpuTextureCreateView(ds, &.{ .dimension = c.WGPUTextureViewDimension_2D, .baseMipLevel = 0, .mipLevelCount = 1, .baseArrayLayer = 0, .arrayLayerCount = 1, .aspect = aspect });
    defer port.wgpuTextureViewRelease(sv);
    const entry: c.WGPUBindGroupLayoutEntry = .{ .binding = 0, .visibility = c.WGPUShaderStage_Fragment, .texture = .{ .sampleType = if (depth_sampled) c.WGPUTextureSampleType_UnfilterableFloat else c.WGPUTextureSampleType_Uint, .viewDimension = c.WGPUTextureViewDimension_2D } };
    const bgl = port.wgpuDeviceCreateBindGroupLayout(g.dev, &.{ .entryCount = 1, .entries = &entry });
    defer port.wgpuBindGroupLayoutRelease(bgl);
    const layout = port.wgpuDeviceCreatePipelineLayout(g.dev, &.{ .bindGroupLayoutCount = 1, .bindGroupLayouts = &bgl });
    defer port.wgpuPipelineLayoutRelease(layout);
    const face: c.WGPUStencilFaceState = .{ .compare = c.WGPUCompareFunction_Always, .failOp = c.WGPUStencilOperation_Keep, .depthFailOp = c.WGPUStencilOperation_Keep, .passOp = if (depth_sampled) c.WGPUStencilOperation_Replace else c.WGPUStencilOperation_Keep };
    const p = g.pipeline(.{ .code = if (depth_sampled) shaders.sample_depth else shaders.sample_stencil, .layout = layout, .depth = .{
        .format = ds_format,
        .depthWriteEnabled = if (depth_sampled) c.WGPUOptionalBool_False else c.WGPUOptionalBool_True,
        .depthCompare = c.WGPUCompareFunction_Always,
        .stencilFront = face,
        .stencilBack = face,
        .stencilReadMask = 0xff,
        .stencilWriteMask = if (depth_sampled) 0xff else 0,
    } });
    defer port.wgpuRenderPipelineRelease(p);
    const entries = [_]c.WGPUBindGroupEntry{.{ .binding = 0, .textureView = sv }};
    const grp = port.wgpuDeviceCreateBindGroup(g.dev, &.{ .layout = bgl, .entryCount = 1, .entries = &entries });
    defer port.wgpuBindGroupRelease(grp);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const first: c.WGPURenderPassDepthStencilAttachment = .{ .view = dv, .depthLoadOp = c.WGPULoadOp_Clear, .depthStoreOp = c.WGPUStoreOp_Store, .depthClearValue = 0.5, .stencilLoadOp = c.WGPULoadOp_Clear, .stencilStoreOp = c.WGPUStoreOp_Store, .stencilClearValue = 5 };
    end(begin(enc, &.{}, &first));
    const second: c.WGPURenderPassDepthStencilAttachment = if (depth_sampled)
        .{ .view = dv, .depthReadOnly = 1, .stencilLoadOp = c.WGPULoadOp_Load, .stencilStoreOp = c.WGPUStoreOp_Store }
    else
        .{ .view = dv, .depthLoadOp = c.WGPULoadOp_Load, .depthStoreOp = c.WGPUStoreOp_Store, .stencilReadOnly = 1 };
    const pass = begin(enc, &.{color(cv, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, &second);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, grp, 0, null);
    port.wgpuRenderPassEncoderSetStencilReference(pass, 7);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    end(pass);
    g.submit(enc);
    var px: [64]u8 = undefined;
    try g.readTexture(col, 0, 4, 4, 4, &px);
    try g.noErrors();
    if (g.fake) return;
    const red: u8 = if (depth_sampled) 128 else 5;
    for (0..16) |k| try t.expect(@abs(@as(i16, px[k * 4]) - red) <= 1);
}

/// Storage in the fragment stage, over a line list: the fragments read a read-only storage buffer (an SRV, in a shader-resource
/// state) and write a storage texture (a UAV), and both colour the pixels the line covers.
fn fragmentStorage(g: Gpu) !void {
    const colour = [4]f32{ 0, 1, 0, 1 };
    const src = g.filled(c.WGPUBufferUsage_Storage, std.mem.asBytes(&colour));
    defer port.wgpuBufferRelease(src);
    const st = g.texture(.{ .usage = c.WGPUTextureUsage_StorageBinding | copy_src });
    defer port.wgpuTextureRelease(st);
    const sv = viewOf(st);
    defer port.wgpuTextureViewRelease(sv);
    const target = g.texture(.{});
    defer port.wgpuTextureRelease(target);
    const tv = viewOf(target);
    defer port.wgpuTextureViewRelease(tv);
    const p = g.pipeline(.{ .code = shaders.fragment_storage, .topology = c.WGPUPrimitiveTopology_LineList });
    defer port.wgpuRenderPipelineRelease(p);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(p, 0);
    defer port.wgpuBindGroupLayoutRelease(bgl);
    const entries = [_]c.WGPUBindGroupEntry{ .{ .binding = 0, .buffer = src, .size = 16 }, .{ .binding = 1, .textureView = sv } };
    const grp = port.wgpuDeviceCreateBindGroup(g.dev, &.{ .layout = bgl, .entryCount = 2, .entries = &entries });
    defer port.wgpuBindGroupRelease(grp);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const pass = begin(enc, &.{color(tv, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, grp, 0, null);
    port.wgpuRenderPassEncoderDraw(pass, 2, 1, 0, 0);
    end(pass);
    g.submit(enc);
    var drawn: [64]u8 = undefined;
    try g.readTexture(target, 0, 4, 4, 4, &drawn);
    var stored: [64]u8 = undefined;
    try g.readTexture(st, 0, 4, 4, 4, &stored);
    try g.noErrors();
    if (g.fake) return;
    // The line's pixels are green in both, the same ones.
    try t.expectEqualSlices(u8, &drawn, &stored);
    var green_pixels: usize = 0;
    for (0..16) |k| green_pixels += @intFromBool(std.mem.eql(u8, drawn[k * 4 ..][0..4], &.{ 0, 255, 0, 255 }));
    try t.expect(green_pixels > 0);
}

fn sampleDepthWritingStencil(g: Gpu) !void {
    try sampleOtherAspect(g, true, c.WGPUTextureFormat_Depth24PlusStencil8);
    try sampleOtherAspect(g, true, c.WGPUTextureFormat_Depth32FloatStencil8);
}

fn sampleStencilWritingDepth(g: Gpu) !void {
    try sampleOtherAspect(g, false, c.WGPUTextureFormat_Depth24PlusStencil8);
    try sampleOtherAspect(g, false, c.WGPUTextureFormat_Depth32FloatStencil8);
}

const scenarios = .{ builtinIndices, fragmentW, sampleOtherMip, sampleTwoMips, depthTest, manyBuffers, manyAttributes, sampleDepthWritingStencil, sampleStencilWritingDepth, fragmentStorage };

/// What the render scenarios' devices are requested with: timestamps, and `depth32float-stencil8` for `sampleOtherAspect`.
const scenario_features = [_]c.WGPUFeatureName{ c.WGPUFeatureName_TimestampQuery, c.WGPUFeatureName_Depth32FloatStencil8 };

fn runScenarios(rig: *Rig) !void {
    inline for (scenarios) |s| s(.ofD3d(rig)) catch |e| {
        std.debug.print("render scenario {s} failed\n", .{@typeName(@TypeOf(s))});
        return e;
    };
    inline for (.{ clearDiscardLoad, msaaResolve, depthStencilOps, depthReadOnly, drawPass }) |s| {
        var buf: [128]u8 = undefined;
        _ = s(.ofD3d(rig), &buf) catch |e| {
            std.debug.print("pass scenario {s} failed\n", .{@typeName(@TypeOf(s))});
            return e;
        };
    }
}

test "render scenarios on the fake: indices, fragment position, sampling one or two mips while rendering another, depth, many buffers" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &scenario_features);
    try runScenarios(&rig);
    var buf: [1]u8 = undefined;
    _ = try passTimestamps(.ofD3d(&rig), &buf);
    try t.expect(fake.seen.subresource_transitions > 0);
    try endRig(&rig);
}

test "render scenarios on the system's D3D12, on the GPU and on WARP (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        var rig: Rig = undefined;
        try initD3d(&rig, try instance_mod.createSystem(), options, &scenario_features);
        defer rig.deinit();
        runScenarios(&rig) catch |e| {
            std.debug.print("on {s}\n", .{if (options.forceFallbackAdapter != 0) "WARP" else "the GPU"});
            return e;
        };
        var buf: [3]u8 = undefined;
        _ = try passTimestamps(.ofD3d(&rig), &buf);
        _ = try occlusionQueries(.ofD3d(&rig), &buf);
    }
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        var rig: Rig = undefined;
        try initD3d(&rig, try instance_mod.createSystem(), options, &inside_feature);
        defer rig.deinit();
        var buf: [1]u8 = undefined;
        _ = try insidePassTimestamps(.ofD3d(&rig), &buf);
    }
}

test "the fragment position and the built-in indices are the same through Vulkan on the GPU (skips off Windows or without Vulkan)" {
    if (comptime !d3d.is_windows or !hal.has_vulkan) return error.SkipZigTest;
    const inst = try instance_mod.createSystem();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&.{ .backendType = c.WGPUBackendType_Vulkan }, ar.info(spontaneous));
    if (ar.status != c.WGPURequestAdapterStatus_Success) {
        std.debug.print("no Vulkan adapter: {s}\n", .{ar.text[0..ar.text_len]});
        inst.releasePublic();
        return error.SkipZigTest;
    }
    port.wgpuAdapterRelease(ar.adapter);
    var rig: Rig = undefined;
    try initD3d(&rig, inst, .{ .backendType = c.WGPUBackendType_Vulkan }, &.{});
    defer rig.deinit();
    const g: Gpu = .{ .dev = rig.dev, .queue = rig.queue, .inst = object.handleOf(c.WGPUInstance, rig.inst), .result = &rig.result, .fake = false };
    try fragmentW(g);
    try builtinIndices(g);
}

// ---------------------------------------------------------------- what the fake sees

/// The backend half of render pipeline `p`.
fn halPipeline(p: c.WGPURenderPipeline) *const hal.RenderPipeline {
    return &object.cast(render_pipeline.RenderPipeline, p, "test").hal.?;
}

test "a pipeline's state holds its formats, blend factors (alpha ones for alpha), input layout and strip cut, and a draw sets the rest" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &.{});
    const g: Gpu = .ofD3d(&rig);
    {
        const blend: c.WGPUBlendState = .{ .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_Src, .dstFactor = c.WGPUBlendFactor_OneMinusDst }, .alpha = .{ .operation = c.WGPUBlendOperation_Subtract, .srcFactor = c.WGPUBlendFactor_Src, .dstFactor = c.WGPUBlendFactor_OneMinusDst } };
        const made = fake.seen.pipelines_made;
        const strip = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts, .topology = c.WGPUPrimitiveTopology_TriangleStrip, .blend = &blend });
        defer port.wgpuRenderPipelineRelease(strip);
        try g.noErrors();
        // A strip with no strip index format: one state per cut value.
        try t.expectEqual(made + 2, fake.seen.pipelines_made);
        const hp = &halPipeline(strip).d3d12;
        try t.expect(hp.state16 != null and hp.stateFor(.uint16) == hp.state16.? and hp.stateFor(.uint32) == hp.state);
        try t.expectEqual(@as(?u8, null), hp.draw_constants);
        try t.expectEqualSlices(u32, &.{ 8, 4 }, hp.strides[0..2]);
        try t.expectEqual(@as(dc.D3D_PRIMITIVE_TOPOLOGY, dc.D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP), hp.topology);
        const fixed = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts, .topology = c.WGPUPrimitiveTopology_LineStrip, .strip = c.WGPUIndexFormat_Uint16 });
        defer port.wgpuRenderPipelineRelease(fixed);
        try t.expect(halPipeline(fixed).d3d12.state16 == null);
        const points = g.pipeline(.{ .code = shaders.index_points, .topology = c.WGPUPrimitiveTopology_PointList });
        defer port.wgpuRenderPipelineRelease(points);
        try t.expect(halPipeline(points).d3d12.draw_constants != null);

        // Strips drawn with 16- and then 32-bit indices: the fake holds each draw to the cut of its state.
        const tex = g.texture(.{});
        defer port.wgpuTextureRelease(tex);
        const view = viewOf(tex);
        defer port.wgpuTextureViewRelease(view);
        const pos = g.filled(c.WGPUBufferUsage_Vertex, std.mem.sliceAsBytes(&quad));
        defer port.wgpuBufferRelease(pos);
        const cols = g.filled(c.WGPUBufferUsage_Vertex, &green);
        defer port.wgpuBufferRelease(cols);
        const ix16 = g.filled(c.WGPUBufferUsage_Index, std.mem.sliceAsBytes(&[_]u16{ 0, 1, 2, 0xFFFF, 1, 2, 3, 0 }));
        defer port.wgpuBufferRelease(ix16);
        const ix32 = g.filled(c.WGPUBufferUsage_Index, std.mem.sliceAsBytes(&[_]u32{ 0, 1, 2, 3 }));
        defer port.wgpuBufferRelease(ix32);
        const v = gpu.log.violations;
        const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
        const pass = begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null);
        port.wgpuRenderPassEncoderSetPipeline(pass, strip);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, pos, 0, whole);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 1, cols, 0, whole);
        port.wgpuRenderPassEncoderSetIndexBuffer(pass, ix16, c.WGPUIndexFormat_Uint16, 0, whole);
        port.wgpuRenderPassEncoderDrawIndexed(pass, 7, 1, 0, 0, 0);
        port.wgpuRenderPassEncoderSetIndexBuffer(pass, ix32, c.WGPUIndexFormat_Uint32, 0, whole);
        port.wgpuRenderPassEncoderDrawIndexed(pass, 4, 1, 0, 0, 0);
        port.wgpuRenderPassEncoderDraw(pass, 4, 1, 0, 0);
        end(pass);
        g.submit(enc);
        _ = port.wgpuDevicePoll(g.dev, 1, null);
        try g.noErrors();
        try t.expectEqual(v, gpu.log.violations);
        try t.expectEqual(@as(u32, 3), fake.seen.draws);
        try t.expectEqualSlices(u32, &.{ 8, 4 }, fake.seen.last_draw.strides[0..2]);
        try t.expectEqual(@as(u32, dc.D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP), fake.seen.last_draw.topology);
        // Each pass starts with WebGPU's blend constant.
        try t.expectEqualSlices(f32, &.{ 0, 0, 0, 0 }, &fake.seen.blend_factor);
    }
    try endRig(&rig);
}

test "unclipped depth turns DepthClipEnable off, and a device without depth_clip_control refuses it" {
    for ([_]bool{ true, false }) |with| {
        var rig: Rig = undefined;
        const feature = [_]c.WGPUFeatureName{c.WGPUFeatureName_DepthClipControl};
        try initFake(&rig, .{}, if (with) &feature else &.{});
        const g: Gpu = .ofD3d(&rig);
        const clipped = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts });
        try t.expect(fake.seen.last_depth_clip);
        port.wgpuRenderPipelineRelease(clipped);
        const unclipped = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts, .unclipped = true });
        port.wgpuRenderPipelineRelease(unclipped);
        try t.expectEqual(!with, fake.seen.last_depth_clip);
        try t.expectEqual(@as(usize, @intFromBool(!with)), g.errors());
        try endRig(&rig);
    }
}

test "the translations of blend factors, operations, comparisons, stencil operations, topologies, cull modes and vertex formats" {
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_SRC_COLOR), d3d_pipeline.blendFactor(c.WGPUBlendFactor_Src, false));
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_SRC_ALPHA), d3d_pipeline.blendFactor(c.WGPUBlendFactor_Src, true));
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_INV_SRC_ALPHA), d3d_pipeline.blendFactor(c.WGPUBlendFactor_OneMinusSrc, true));
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_DEST_ALPHA), d3d_pipeline.blendFactor(c.WGPUBlendFactor_Dst, true));
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_INV_DEST_COLOR), d3d_pipeline.blendFactor(c.WGPUBlendFactor_OneMinusDst, false));
    // The second source's factors, `SRC1`, with the alpha factor for alpha as the first source's.
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_SRC1_COLOR), d3d_pipeline.blendFactor(c.WGPUBlendFactor_Src1, false));
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_SRC1_ALPHA), d3d_pipeline.blendFactor(c.WGPUBlendFactor_Src1, true));
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_INV_SRC1_COLOR), d3d_pipeline.blendFactor(c.WGPUBlendFactor_OneMinusSrc1, false));
    try t.expectEqual(@as(dc.D3D12_BLEND, dc.D3D12_BLEND_INV_SRC1_ALPHA), d3d_pipeline.blendFactor(c.WGPUBlendFactor_OneMinusSrc1, true));
    for ([_]c.WGPUBlendFactor{ c.WGPUBlendFactor_Src1Alpha, c.WGPUBlendFactor_OneMinusSrc1Alpha }, [_]dc.D3D12_BLEND{ dc.D3D12_BLEND_SRC1_ALPHA, dc.D3D12_BLEND_INV_SRC1_ALPHA }) |f, want| {
        try t.expectEqual(want, d3d_pipeline.blendFactor(f, false));
        try t.expectEqual(want, d3d_pipeline.blendFactor(f, true));
    }
    for ([_]c.WGPUBlendFactor{ c.WGPUBlendFactor_Zero, c.WGPUBlendFactor_One, c.WGPUBlendFactor_SrcAlpha, c.WGPUBlendFactor_OneMinusSrcAlpha, c.WGPUBlendFactor_DstAlpha, c.WGPUBlendFactor_OneMinusDstAlpha, c.WGPUBlendFactor_SrcAlphaSaturated, c.WGPUBlendFactor_Constant, c.WGPUBlendFactor_OneMinusConstant }, [_]dc.D3D12_BLEND{ dc.D3D12_BLEND_ZERO, dc.D3D12_BLEND_ONE, dc.D3D12_BLEND_SRC_ALPHA, dc.D3D12_BLEND_INV_SRC_ALPHA, dc.D3D12_BLEND_DEST_ALPHA, dc.D3D12_BLEND_INV_DEST_ALPHA, dc.D3D12_BLEND_SRC_ALPHA_SAT, dc.D3D12_BLEND_BLEND_FACTOR, dc.D3D12_BLEND_INV_BLEND_FACTOR }) |f, want| {
        try t.expectEqual(want, d3d_pipeline.blendFactor(f, false));
        try t.expectEqual(want, d3d_pipeline.blendFactor(f, true));
    }
    for ([_]c.WGPUBlendOperation{ c.WGPUBlendOperation_Add, c.WGPUBlendOperation_Subtract, c.WGPUBlendOperation_ReverseSubtract, c.WGPUBlendOperation_Min, c.WGPUBlendOperation_Max }, [_]dc.D3D12_BLEND_OP{ dc.D3D12_BLEND_OP_ADD, dc.D3D12_BLEND_OP_SUBTRACT, dc.D3D12_BLEND_OP_REV_SUBTRACT, dc.D3D12_BLEND_OP_MIN, dc.D3D12_BLEND_OP_MAX }) |op, want| try t.expectEqual(want, d3d_pipeline.blendOp(op));
    for ([_]c.WGPUCompareFunction{ c.WGPUCompareFunction_Never, c.WGPUCompareFunction_Less, c.WGPUCompareFunction_Equal, c.WGPUCompareFunction_LessEqual, c.WGPUCompareFunction_Greater, c.WGPUCompareFunction_NotEqual, c.WGPUCompareFunction_GreaterEqual, c.WGPUCompareFunction_Always, c.WGPUCompareFunction_Undefined }, [_]dc.D3D12_COMPARISON_FUNC{ dc.D3D12_COMPARISON_FUNC_NEVER, dc.D3D12_COMPARISON_FUNC_LESS, dc.D3D12_COMPARISON_FUNC_EQUAL, dc.D3D12_COMPARISON_FUNC_LESS_EQUAL, dc.D3D12_COMPARISON_FUNC_GREATER, dc.D3D12_COMPARISON_FUNC_NOT_EQUAL, dc.D3D12_COMPARISON_FUNC_GREATER_EQUAL, dc.D3D12_COMPARISON_FUNC_ALWAYS, dc.D3D12_COMPARISON_FUNC_ALWAYS }) |f, want| try t.expectEqual(want, d3d_pipeline.compareFunc(f));
    for ([_]c.WGPUStencilOperation{ c.WGPUStencilOperation_Keep, c.WGPUStencilOperation_Undefined, c.WGPUStencilOperation_Zero, c.WGPUStencilOperation_Replace, c.WGPUStencilOperation_Invert, c.WGPUStencilOperation_IncrementClamp, c.WGPUStencilOperation_DecrementClamp, c.WGPUStencilOperation_IncrementWrap, c.WGPUStencilOperation_DecrementWrap }, [_]dc.D3D12_STENCIL_OP{ dc.D3D12_STENCIL_OP_KEEP, dc.D3D12_STENCIL_OP_KEEP, dc.D3D12_STENCIL_OP_ZERO, dc.D3D12_STENCIL_OP_REPLACE, dc.D3D12_STENCIL_OP_INVERT, dc.D3D12_STENCIL_OP_INCR_SAT, dc.D3D12_STENCIL_OP_DECR_SAT, dc.D3D12_STENCIL_OP_INCR, dc.D3D12_STENCIL_OP_DECR }) |op, want| try t.expectEqual(want, d3d_pipeline.stencilOp(op));
    try t.expectEqual(@as(dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE, dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_LINE), d3d_pipeline.topology(c.WGPUPrimitiveTopology_LineList).kind);
    try t.expectEqual(@as(dc.D3D_PRIMITIVE_TOPOLOGY, dc.D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST), d3d_pipeline.topology(c.WGPUPrimitiveTopology_TriangleList).list);
    try t.expectEqual(@as(dc.D3D12_CULL_MODE, dc.D3D12_CULL_MODE_FRONT), d3d_pipeline.cullMode(c.WGPUCullMode_Front));
    try t.expectEqual(@as(dc.D3D12_CULL_MODE, dc.D3D12_CULL_MODE_BACK), d3d_pipeline.cullMode(c.WGPUCullMode_Back));
    try t.expectEqual(@as(dc.D3D12_CULL_MODE, dc.D3D12_CULL_MODE_NONE), d3d_pipeline.cullMode(c.WGPUCullMode_Undefined));
    try t.expectEqual(@as(dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE, dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_DISABLED), d3d_pipeline.cutValue(false, .uint16));
    try t.expectEqual(@as(dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE, dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_0xFFFFFFFF), d3d_pipeline.cutValue(true, .uint32));
    // Every vertex format the port knows has a DXGI format.
    var f: c.WGPUVertexFormat = 0;
    while (f < 0x50) : (f += 1) {
        if (render_pipeline.vertexFormat(f) != null) try t.expect(d3d_pipeline.vertexFormat(f) != dc.DXGI_FORMAT_UNKNOWN);
    }
    try t.expectEqual(@as(dc.DXGI_FORMAT, dc.DXGI_FORMAT_UNKNOWN), d3d_pipeline.vertexFormat(0x7777));
}

/// Closes and executes `cmd` on its own, then waits for the queue.
fn execute(rig: *Rig, cmd: d3d_device.Commands) !void {
    const dev = &rig.result.devicePtr().hal.d3d12;
    try d3d.call(cmd.list, "Close", .{});
    cmd.open = false;
    const one = [1][*c]dc.ID3D12CommandList{@ptrCast(cmd.list)};
    try d3d.call(dev.queue, "ExecuteCommandLists", .{ @as(dc.UINT, 1), &one });
    try dev.waitQueue();
    dev.recycleCommands(cmd);
}

/// Expects `n` more violations than `before`, and forgets them.
fn expectViolations(before: u32, n: u32) !void {
    try t.expectEqual(before + n, gpu.log.violations);
    gpu.log.violations = before;
}

test "the fake refuses what D3D12 does not define, and a depth-stencil view set while its planes are in no depth state" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &.{});
    const g: Gpu = .ofD3d(&rig);
    {
        const dev = &rig.result.devicePtr().hal.d3d12;
        const ds = g.texture(.{ .format = c.WGPUTextureFormat_Depth24PlusStencil8, .usage = attachment });
        defer port.wgpuTextureRelease(ds);
        const col = g.texture(.{});
        defer port.wgpuTextureRelease(col);
        const ds_res = object.cast(@import("../texture.zig").Texture, ds, "test").hal.?.d3d12.resource;
        const col_res = object.cast(@import("../texture.zig").Texture, col, "test").hal.?.d3d12.resource;
        var v = gpu.log.violations;
        // A feature CheckFeatureSupport does not know.
        var data: [64]u8 = undefined;
        try t.expectEqual(d3d.E_INVALIDARG, d3d.invoke(dev.device, "CheckFeatureSupport", .{ @as(dc.D3D12_FEATURE, 0x7fff), @as(?*anyopaque, &data), @as(dc.UINT, data.len) }));
        // A render-target view of a buffer's dimension, a depth-stencil view of a 1D one.
        var rtv: dc.D3D12_RENDER_TARGET_VIEW_DESC = .{ .Format = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .ViewDimension = dc.D3D12_RTV_DIMENSION_BUFFER };
        d3d.invoke(dev.device, "CreateRenderTargetView", .{ col_res, &rtv, dev.rtvs.handle(dev.scratch_rtv) });
        var dsv: dc.D3D12_DEPTH_STENCIL_VIEW_DESC = .{ .Format = dc.DXGI_FORMAT_D24_UNORM_S8_UINT, .ViewDimension = dc.D3D12_DSV_DIMENSION_TEXTURE1D };
        d3d.invoke(dev.device, "CreateDepthStencilView", .{ ds_res, &dsv, dev.dsvs.handle(dev.scratch_dsv) });
        try expectViolations(v, 4); // each, and the view's dimension against its resource
        // A root signature with a root descriptor, which the port never makes.
        var param: dc.D3D12_ROOT_PARAMETER1 = .{ .ParameterType = dc.D3D12_ROOT_PARAMETER_TYPE_CBV };
        var root: dc.D3D12_VERSIONED_ROOT_SIGNATURE_DESC = .{ .Version = dc.D3D_ROOT_SIGNATURE_VERSION_1_1 };
        root.unnamed_0.Desc_1_1 = .{ .NumParameters = 1, .pParameters = &param };
        var blob: [*c]dc.ID3DBlob = null;
        try t.expectEqual(d3d.E_INVALIDARG, fake.entryPoints().serializeRootSignature(&root, &blob, null));
        try expectViolations(v, 1);
        // An aliasing barrier, a copy from a location of no type, and the depth-stencil view set in COMMON.
        const cmd = try dev.beginCommands();
        var alias: dc.D3D12_RESOURCE_BARRIER = .{ .Type = dc.D3D12_RESOURCE_BARRIER_TYPE_ALIASING };
        d3d.invoke(cmd.list, "ResourceBarrier", .{ @as(dc.UINT, 1), &alias });
        var bad: dc.D3D12_TEXTURE_COPY_LOCATION = .{ .pResource = col_res, .Type = 7 };
        var good: dc.D3D12_TEXTURE_COPY_LOCATION = .{ .pResource = col_res, .Type = dc.D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX };
        d3d.invoke(cmd.list, "CopyTextureRegion", .{ &good, @as(dc.UINT, 0), @as(dc.UINT, 0), @as(dc.UINT, 0), &bad, null });
        dsv = .{ .Format = dc.DXGI_FORMAT_D24_UNORM_S8_UINT, .ViewDimension = dc.D3D12_DSV_DIMENSION_TEXTURE2D };
        d3d.invoke(dev.device, "CreateDepthStencilView", .{ ds_res, &dsv, dev.dsvs.handle(dev.scratch_dsv) });
        const handle = dev.dsvs.handle(dev.scratch_dsv);
        const no_targets = [0]dc.D3D12_CPU_DESCRIPTOR_HANDLE{};
        d3d.invoke(cmd.list, "OMSetRenderTargets", .{ @as(dc.UINT, 0), &no_targets, @as(dc.WINBOOL, 0), &handle });
        v = gpu.log.violations;
        try execute(&rig, cmd);
        try expectViolations(v - 2, 4); // the barrier and the copy as recorded, a plane each at the run
    }
    try endRig(&rig);
}

test "the fake catches a draw outside a pass, with no root signature or topology, against other targets, or without its buffers" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &.{});
    const g: Gpu = .ofD3d(&rig);
    {
        const p = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts });
        defer port.wgpuRenderPipelineRelease(p);
        const tex = g.texture(.{});
        defer port.wgpuTextureRelease(tex);
        const bgra = g.texture(.{ .format = c.WGPUTextureFormat_BGRA8Unorm });
        defer port.wgpuTextureRelease(bgra);
        const view = viewOf(tex);
        defer port.wgpuTextureViewRelease(view);
        const other = viewOf(bgra);
        defer port.wgpuTextureViewRelease(other);
        // The textures in RENDER_TARGET, through a pass of each.
        for ([_]c.WGPUTextureView{ view, other }) |vw| {
            const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
            end(begin(enc, &.{color(vw, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})}, null));
            g.submit(enc);
        }
        try g.noErrors();
        const dev = &rig.result.devicePtr().hal.d3d12;
        const hp = halPipeline(p);
        const v = gpu.log.violations;
        const draw3 = .{ @as(dc.UINT, 3), @as(dc.UINT, 1), @as(dc.UINT, 0), @as(dc.UINT, 0) };

        // No pipeline, then a pipeline state with no root signature for draws.
        var cmd = try dev.beginCommands();
        d3d.invoke(cmd.list, "DrawInstanced", draw3);
        try expectViolations(v, 1);
        d3d.invoke(cmd.list, "SetPipelineState", .{hp.d3d12.state});
        d3d.invoke(cmd.list, "DrawInstanced", draw3);
        try expectViolations(v, 1);
        // A root signature but no topology.
        d3d.invoke(cmd.list, "SetGraphicsRootSignature", .{hp.d3d12.root});
        d3d.invoke(cmd.list, "DrawInstanced", draw3);
        try expectViolations(v, 1);
        // Recorded with everything, but outside a pass, then against another format, then without its vertex buffers.
        dev.bindRenderPipeline(cmd, hp);
        d3d.invoke(cmd.list, "DrawInstanced", draw3);
        const rtv = [1]dc.D3D12_CPU_DESCRIPTOR_HANDLE{object.cast(@import("../texture.zig").TextureView, other, "test").hal.?.d3d12.handle};
        d3d.invoke(cmd.list, "OMSetRenderTargets", .{ @as(dc.UINT, 1), &rtv, @as(dc.WINBOOL, 0), null });
        d3d.invoke(cmd.list, "DrawInstanced", draw3);
        const right = [1]dc.D3D12_CPU_DESCRIPTOR_HANDLE{object.cast(@import("../texture.zig").TextureView, view, "test").hal.?.d3d12.handle};
        d3d.invoke(cmd.list, "OMSetRenderTargets", .{ @as(dc.UINT, 1), &right, @as(dc.WINBOOL, 0), null });
        d3d.invoke(cmd.list, "DrawInstanced", draw3);
        // An indexed draw with no index buffer.
        d3d.invoke(cmd.list, "DrawIndexedInstanced", .{ @as(dc.UINT, 3), @as(dc.UINT, 1), @as(dc.UINT, 0), @as(dc.INT, 0), @as(dc.UINT, 0) });
        try execute(&rig, cmd);
        try expectViolations(v, 4);
        // Draw constants of a parameter the root signature lacks, or three words of the system constants.
        cmd = try dev.beginCommands();
        dev.bindRenderPipeline(cmd, hp);
        const system = object.cast(render_pipeline.RenderPipeline, p, "test").layout.?.hal.?.d3d12.system;
        const words = [3]u32{ 1, 2, 3 };
        d3d.invoke(cmd.list, "SetGraphicsRoot32BitConstants", .{ @as(dc.UINT, system + 1), @as(dc.UINT, 2), @as(?*const anyopaque, &words), @as(dc.UINT, 0) });
        d3d.invoke(cmd.list, "SetGraphicsRoot32BitConstants", .{ @as(dc.UINT, system), @as(dc.UINT, 3), @as(?*const anyopaque, &words), @as(dc.UINT, 0) });
        try expectViolations(v, 2);
        try execute(&rig, cmd);
        // A pipeline whose root signature has a table (its group), drawn with the table not set.
        const sampling = g.pipeline(.{ .code = shaders.sample_stencil });
        defer port.wgpuRenderPipelineRelease(sampling);
        try g.noErrors();
        cmd = try dev.beginCommands();
        dev.bindRenderPipeline(cmd, halPipeline(sampling));
        d3d.invoke(cmd.list, "DrawInstanced", draw3);
        try expectViolations(v, 1);
        try t.expectEqual(@as(u32, 0), fake.seen.tables_set);
        try execute(&rig, cmd);
    }
    try endRig(&rig);
}

test "the fake refuses a clear to a colour it cannot encode in the target's format, a buffer in a state it cannot be promoted from, and a command signature of no draw or dispatch" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &.{});
    const g: Gpu = .ofD3d(&rig);
    {
        const v = gpu.log.violations;
        // The fake encodes only zero in rgba32float: a clear to red is refused.
        const tex = g.texture(.{ .format = c.WGPUTextureFormat_RGBA32Float });
        defer port.wgpuTextureRelease(tex);
        const view = viewOf(tex);
        defer port.wgpuTextureViewRelease(view);
        const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
        end(begin(enc, &.{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{ .r = 1, .a = 1 })}, null));
        g.submit(enc);
        _ = port.wgpuDevicePoll(g.dev, 1, null);
        try g.noErrors();
        try expectViolations(v, 1);

        // A copy into an upload buffer, which stays in GENERIC_READ.
        const up = g.filled(c.WGPUBufferUsage_MapWrite | c.WGPUBufferUsage_CopySrc, &green);
        defer port.wgpuBufferRelease(up);
        const res = object.cast(@import("../buffer.zig").Buffer, up, "test").hal.?.d3d12.resource;
        const dev = &rig.result.devicePtr().hal.d3d12;
        const cmd = try dev.beginCommands();
        d3d.invoke(cmd.list, "CopyBufferRegion", .{ res, @as(u64, 0), res, @as(u64, 8), @as(u64, 4) });
        try execute(&rig, cmd);
        try expectViolations(v, 1);

        // A command signature whose last argument is a vertex buffer view.
        const arg: dc.D3D12_INDIRECT_ARGUMENT_DESC = .{ .Type = dc.D3D12_INDIRECT_ARGUMENT_TYPE_VERTEX_BUFFER_VIEW };
        const desc: dc.D3D12_COMMAND_SIGNATURE_DESC = .{ .ByteStride = 16, .NumArgumentDescs = 1, .pArgumentDescs = &arg };
        var raw: ?*anyopaque = null;
        try t.expectEqual(d3d.E_INVALIDARG, d3d.invoke(dev.device, "CreateCommandSignature", .{ &desc, @as(?*dc.ID3D12RootSignature, null), &d3d.iid.ID3D12CommandSignature, &raw }));
        try t.expectEqual(@as(?*anyopaque, null), raw);
        try expectViolations(v, 1);
    }
    try endRig(&rig);
}

test "a pass with an aspect read-only sets a read-only view, a resolve and a discard keep the tracker's states, and the fake checks both" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &.{});
    const g: Gpu = .ofD3d(&rig);
    {
        var buf: [128]u8 = undefined;
        _ = try depthStencilOps(g, &buf);
        try t.expect(fake.seen.read_only_depth >= 1);
        _ = try depthReadOnly(g, &buf);
        try t.expectEqual(@as(u32, dc.D3D12_DSV_FLAG_READ_ONLY_DEPTH), fake.seen.read_only_flags);
        _ = try msaaResolve(g, &buf);
        try t.expectEqual(@as(u32, 1), fake.seen.resolves);
        // A resolve whose source is not in RESOLVE_SOURCE.
        const dev = &rig.result.devicePtr().hal.d3d12;
        const ms = g.texture(.{ .usage = attachment, .samples = 4 });
        defer port.wgpuTextureRelease(ms);
        const one = g.texture(.{});
        defer port.wgpuTextureRelease(one);
        const res = struct {
            fn of(tex: c.WGPUTexture) *dc.ID3D12Resource {
                return object.cast(@import("../texture.zig").Texture, tex, "test").hal.?.d3d12.resource;
            }
        }.of;
        const v = gpu.log.violations;
        const cmd = try dev.beginCommands();
        d3d.invoke(cmd.list, "ResolveSubresource", .{ res(one), @as(dc.UINT, 0), res(ms), @as(dc.UINT, 0), @as(dc.DXGI_FORMAT, dc.DXGI_FORMAT_R8G8B8A8_UNORM) });
        // Single-sampled into single-sampled is refused when recorded.
        d3d.invoke(cmd.list, "ResolveSubresource", .{ res(one), @as(dc.UINT, 0), res(one), @as(dc.UINT, 0), @as(dc.DXGI_FORMAT, dc.DXGI_FORMAT_R8G8B8A8_UNORM) });
        try execute(&rig, cmd);
        try expectViolations(v, 2);
    }
    try endRig(&rig);
}

test "timestamps are a query heap's, written with EndQuery and copied with ResolveQueryData; the fake refuses an unwritten copy" {
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &timestamp_feature);
    const g: Gpu = .ofD3d(&rig);
    {
        try t.expectEqual(@as(u32, 1), port.wgpuDeviceHasFeature(g.dev, c.WGPUFeatureName_TimestampQuery));
        try t.expectApproxEqRel(@as(f32, 1e9 / 12e6), port.wgpuQueueGetTimestampPeriod(g.queue), 1e-6); // the fake's 12 MHz
        var buf: [1]u8 = undefined;
        _ = try passTimestamps(g, &buf);
        try t.expectEqual(@as(u32, 2), fake.seen.timestamps);
        try t.expectEqual(@as(i32, 0), fake.seen.live_query_heaps);
        const set = port.wgpuDeviceCreateQuerySet(g.dev, &.{ .type = c.WGPUQueryType_Timestamp, .count = 2 });
        defer port.wgpuQuerySetRelease(set);
        try t.expectEqual(@as(i32, 1), fake.seen.live_query_heaps);
        const dst = g.buffer(c.WGPUBufferUsage_QueryResolve, 256);
        defer port.wgpuBufferRelease(dst);
        const dev = &rig.result.devicePtr().hal.d3d12;
        const hs = &object.cast(query_mod.QuerySet, set, "test").hal.?;
        const hb = &object.cast(@import("../buffer.zig").Buffer, dst, "test").hal.?;
        const v = gpu.log.violations;
        const cmd = try dev.beginCommands();
        dev.resetQueries(cmd, hs, 0, 2);
        dev.writeTimestamp(cmd, hs, 0);
        const to_copy = @import("commands.zig").resourceBarrier(.{ .transition = .{ .before = dc.D3D12_RESOURCE_STATE_COMMON, .after = dc.D3D12_RESOURCE_STATE_COPY_DEST } }, hb.d3d12.resource, dc.D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES);
        d3d.invoke(cmd.list, "ResourceBarrier", .{ @as(dc.UINT, 1), &to_copy });
        dev.copyQueryResults(cmd, hs, 0, 2, hb, 0);
        try execute(&rig, cmd);
        try expectViolations(v, 1);
    }
    try endRig(&rig);
}

test "the debug layer's warnings about clear values are filtered out of the device's queue, and others still reach the sink" {
    fake.reset(.{ .adapters = &.{.{ .name = "Arc" }}, .debug_layer = true });
    const saved = d3d_device.message_sink;
    defer d3d_device.message_sink = saved;
    const Sunk = struct {
        var count: u32 = 0;
        fn sink(_: std.log.Level, _: []const u8) void {
            count += 1;
        }
    };
    Sunk.count = 0;
    d3d_device.message_sink = Sunk.sink;
    var rig: Rig = undefined;
    try initD3d(&rig, try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{ .d3d12 = true }), bt.d3d12_only, &.{});
    try t.expectEqual(@as(u32, 1), fake.seen.storage_filters);
    for (d3d_device.Device.quiet_messages) |id| fake.addMessageId(dc.D3D12_MESSAGE_SEVERITY_WARNING, id, "the clear value is not the optimized one");
    fake.addMessageId(dc.D3D12_MESSAGE_SEVERITY_INFO, 1, "something else");
    rig.result.devicePtr().hal.d3d12.drainMessages();
    try t.expectEqual(@as(u32, 1), Sunk.count);
    try endRig(&rig);
}

test "a render pipeline or query set that cannot be made is invalid with an out-of-memory error" {
    fault.reset();
    defer fault.reset();
    var rig: Rig = undefined;
    try initFake(&rig, .{}, &timestamp_feature);
    const g: Gpu = .ofD3d(&rig);
    // The second state of a strip pipeline fails: the first is released.
    fault.failDriver(.create_object, 1);
    const p = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts, .topology = c.WGPUPrimitiveTopology_TriangleStrip });
    try t.expectEqual(@as(usize, 1), g.errors());
    try t.expect(object.cast(render_pipeline.RenderPipeline, p, "test").object.state() == .invalid);
    port.wgpuRenderPipelineRelease(p);
    fault.reset();
    fault.failDriver(.create_object, 0);
    const set = port.wgpuDeviceCreateQuerySet(g.dev, &.{ .type = c.WGPUQueryType_Timestamp, .count = 2 });
    try t.expectEqual(@as(usize, 2), g.errors());
    port.wgpuQuerySetRelease(set);
    try endRig(&rig);
}

test "a render pipeline and a query set released while their pass runs live until it retires" {
    var rig: Rig = undefined;
    try initFake(&rig, .{ .auto_complete = false }, &timestamp_feature);
    const g: Gpu = .ofD3d(&rig);
    const tex = g.texture(.{});
    const view = viewOf(tex);
    const p = g.pipeline(.{ .code = shaders.index_points, .topology = c.WGPUPrimitiveTopology_PointList });
    const set = port.wgpuDeviceCreateQuerySet(g.dev, &.{ .type = c.WGPUQueryType_Timestamp, .count = 2 });
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null);
    const tw: c.WGPUPassTimestampWrites = .{ .querySet = set, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1 };
    const att = [_]c.WGPURenderPassColorAttachment{color(view, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store, .{})};
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &att, .timestampWrites = &tw }).?;
    port.wgpuRenderPassEncoderSetPipeline(pass, p);
    port.wgpuRenderPassEncoderDraw(pass, 1, 1, 0, 0);
    end(pass);
    g.submit(enc);
    port.wgpuRenderPipelineRelease(p);
    port.wgpuQuerySetRelease(set);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    try t.expectEqual(@as(i32, 1), fake.seen.live_query_heaps);
    fake.setCompleted(fake.seen.last_signal);
    _ = port.wgpuDevicePoll(g.dev, 1, null);
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_heaps);
    try g.noErrors();
    try endRig(&rig);
}

// ---------------------------------------------------------------- failure sweeps

/// Every render path once: a strip pipeline (two states), a query set, a pass with a depth attachment held read-only, a draw, a
/// resolve, timestamps and their copy; every call may fail and nothing may leak or crash.
fn sweepScenario(parent: std.mem.Allocator) !void {
    fake.reset(.{ .adapters = &.{.{ .name = "Arc" }} });
    const inst = try instance_mod.Instance.create(parent, false, fake.source(), .{});
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&bt.d3d12_only, ar.info(process));
    inst.processEvents();
    if (ar.status != c.WGPURequestAdapterStatus_Success) return;
    const adapter = ar.adapterPtr();
    defer object.release(adapter);
    var dr: dt.DeviceResult = .{};
    var desc = dr.descriptor(process);
    desc.requiredFeatureCount = timestamp_feature.len;
    desc.requiredFeatures = &timestamp_feature;
    _ = adapter.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    if (dr.status != c.WGPURequestDeviceStatus_Success) return;
    const device = dr.devicePtr();
    defer device.releasePublic();
    const queue = port.wgpuDeviceGetQueue(dr.device);
    defer port.wgpuQueueRelease(queue);
    const g: Gpu = .{ .dev = dr.device, .queue = queue, .inst = object.handleOf(c.WGPUInstance, inst), .result = &dr, .fake = true };
    const p = g.pipeline(.{ .code = shaders.index_points, .topology = c.WGPUPrimitiveTopology_PointList, .samples = 4, .depth = .{ .format = c.WGPUTextureFormat_Depth32Float, .depthWriteEnabled = c.WGPUOptionalBool_False, .depthCompare = c.WGPUCompareFunction_Always } });
    defer if (p) |x| port.wgpuRenderPipelineRelease(x);
    const strip = g.pipeline(.{ .code = shaders.vertex_color, .buffers = &vertex_layouts, .topology = c.WGPUPrimitiveTopology_TriangleStrip });
    defer if (strip) |x| port.wgpuRenderPipelineRelease(x);
    const set = port.wgpuDeviceCreateQuerySet(g.dev, &.{ .type = c.WGPUQueryType_Timestamp, .count = 2 });
    defer if (set) |x| port.wgpuQuerySetRelease(x);
    const ms = g.texture(.{ .usage = attachment, .samples = 4 }) orelse return;
    defer port.wgpuTextureRelease(ms);
    const target = g.texture(.{}) orelse return;
    defer port.wgpuTextureRelease(target);
    const ds = g.texture(.{ .format = c.WGPUTextureFormat_Depth32Float, .usage = attachment, .samples = 4 }) orelse return;
    defer port.wgpuTextureRelease(ds);
    const mv = viewOf(ms) orelse return;
    defer port.wgpuTextureViewRelease(mv);
    const tv = viewOf(target) orelse return;
    defer port.wgpuTextureViewRelease(tv);
    const dv = viewOf(ds) orelse return;
    defer port.wgpuTextureViewRelease(dv);
    const dst = g.buffer(c.WGPUBufferUsage_QueryResolve, 256) orelse return;
    defer port.wgpuBufferRelease(dst);
    const enc = port.wgpuDeviceCreateCommandEncoder(g.dev, null) orelse return;
    var att = color(mv, c.WGPULoadOp_Clear, c.WGPUStoreOp_Discard, .{});
    att.resolveTarget = tv;
    const depth: c.WGPURenderPassDepthStencilAttachment = .{ .view = dv, .depthReadOnly = 1 };
    const tw: c.WGPUPassTimestampWrites = .{ .querySet = set, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1 };
    const atts = [_]c.WGPURenderPassColorAttachment{att};
    if (port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachmentCount = 1, .colorAttachments = &atts, .depthStencilAttachment = &depth, .timestampWrites = if (set != null) &tw else null })) |pass| {
        if (p) |x| port.wgpuRenderPassEncoderSetPipeline(pass, x);
        port.wgpuRenderPassEncoderDraw(pass, 1, 1, 0, 0);
        end(pass);
    }
    if (set) |x| port.wgpuCommandEncoderResolveQuerySet(enc, x, 0, 2, dst, 0);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    if (cb) |b| {
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{b});
        port.wgpuCommandBufferRelease(b);
    }
    _ = port.wgpuDevicePoll(g.dev, 1, null);
}

test "a host allocation failure at any point of the render paths ends cleanly and leaks nothing" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: core_bt.FailOnce = .{ .backing = t.allocator, .fail_at = k };
        sweepScenario(failing.allocator()) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try fake.expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 4000);
    }
    try t.expect(k > 20);
}

test "a driver failure at any creation of the render paths ends cleanly and leaks nothing" {
    fault.reset();
    defer fault.reset();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failDriver(.create_object, k);
        try sweepScenario(std.heap.page_allocator);
        try fake.expectNothingLive();
        if (!fault.driverInjected()) break;
        try t.expect(k < 60);
    }
    try t.expect(k > 4);
}
