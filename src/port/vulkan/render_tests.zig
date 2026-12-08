//! Render pipelines, render pass state and draws, through the exported `wgpu*` functions against `fake_vk.zig`: what Vulkan is asked
//! to build, what the fake GPU runs and with which state, the barriers of a pass's buffers, one test per validation rule, and the
//! failure sweeps. The shaders are hand-built reflection over placeholder SPIR-V, as in `compute_tests.zig`.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const fault = @import("fault");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const instance_mod = @import("../instance.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const ct = @import("compute_tests.zig");
const port = @import("../port.zig");
const render_pipeline = @import("../render_pipeline.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const process = c.WGPUCallbackMode_AllowProcessEvents;
const whole = ct.whole;

pub const vertex_stage: u64 = c.WGPUShaderStage_Vertex;
pub const fragment_stage: u64 = c.WGPUShaderStage_Fragment;
const vertex_usage = c.WGPUBufferUsage_Vertex | c.WGPUBufferUsage_CopyDst;
const index_usage = c.WGPUBufferUsage_Index | c.WGPUBufferUsage_CopyDst;
const attachment = tt.attachment | tt.copy_src;

// ---------------------------------------------------------------- fixtures

pub fn io(location: u32, scalar: abi.Scalar, components: u32, interpolation: abi.Interpolation) abi.WgzIo {
    return .{ .location = location, .scalar = scalar, .components = components, .interpolation = interpolation, .sampling = .center };
}

pub fn stage(name: []const u8, which: u64, resources: []const abi.WgzResource, inputs: []const abi.WgzIo, outputs: []const abi.WgzIo) abi.WgzEntryPoint {
    return .{
        .name = .{ .data = name.ptr, .length = name.len },
        .stage = which,
        .workgroup_size = .{ 0, 0, 0 },
        .resource_count = @intCast(resources.len),
        .resources = resources.ptr,
        .input_count = @intCast(inputs.len),
        .inputs = inputs.ptr,
        .output_count = @intCast(outputs.len),
        .outputs = outputs.ptr,
        .pair_count = 0,
        .pairs = &ct.no_pairs,
    };
}

/// A vertex shader reading `vec2<f32>` at location 0 and passing `vec4<f32>` on, and a fragment shader that takes it, reads a
/// 16-byte uniform at group 0 binding 0 and writes `vec4<f32>` to location 0.
const position_in = [_]abi.WgzIo{io(0, .f32, 2, .perspective)};
const varying = [_]abi.WgzIo{io(0, .f32, 4, .perspective)};
const color_out = [_]abi.WgzIo{io(0, .f32, 4, .perspective)};
const color_uniform = [_]abi.WgzResource{ct.res(0, 0, .uniform_buffer, 16)};
pub const tri_entries = [_]abi.WgzEntryPoint{
    stage("vs", vertex_stage, &.{}, &position_in, &varying),
    stage("fs", fragment_stage, &color_uniform, &varying, &color_out),
};

pub fn moduleOf(rig: *Rig, entries: []const abi.WgzEntryPoint) c.WGPUShaderModule {
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, entries);
    return ct.module(rig, &src);
}

/// A render pipeline descriptor with everything it points to, kept in one place so that a test can change a field.
pub const Desc = struct {
    attributes: [2]c.WGPUVertexAttribute,
    buffers: [1]c.WGPUVertexBufferLayout,
    targets: [2]c.WGPUColorTargetState,
    fragment: c.WGPUFragmentState,
    desc: c.WGPURenderPipelineDescriptor,

    pub fn init(self: *Desc, mod: c.WGPUShaderModule, layout: c.WGPUPipelineLayout) void {
        self.attributes = .{
            .{ .format = c.WGPUVertexFormat_Float32x2, .offset = 0, .shaderLocation = 0 },
            .{ .format = c.WGPUVertexFormat_Float32, .offset = 8, .shaderLocation = 1 },
        };
        self.buffers = .{.{ .stepMode = c.WGPUVertexStepMode_Vertex, .arrayStride = 8, .attributeCount = 1, .attributes = &self.attributes }};
        self.targets = .{ .{ .format = c.WGPUTextureFormat_RGBA8Unorm, .writeMask = c.WGPUColorWriteMask_All }, .{ .format = c.WGPUTextureFormat_RGBA8Unorm, .writeMask = 0 } };
        self.fragment = .{ .module = mod, .entryPoint = .{ .data = "fs", .length = 2 }, .targetCount = 1, .targets = &self.targets };
        self.desc = .{
            .layout = layout,
            .vertex = .{ .module = mod, .entryPoint = .{ .data = "vs", .length = 2 }, .bufferCount = 1, .buffers = &self.buffers },
            .primitive = .{ .topology = c.WGPUPrimitiveTopology_TriangleList, .frontFace = c.WGPUFrontFace_CCW, .cullMode = c.WGPUCullMode_None },
            .multisample = .{ .count = 1, .mask = 0xFFFF_FFFF },
            .fragment = &self.fragment,
        };
    }
};

pub fn pipelineOf(rig: *Rig, d: *const Desc) c.WGPURenderPipeline {
    return port.wgpuDeviceCreateRenderPipeline(rig.dev, &d.desc);
}

/// Everything a draw needs: the shader, an auto-layout pipeline, a uniform group, vertex and index buffers and a target.
pub const Scene = struct {
    rig: *Rig,
    mod: c.WGPUShaderModule,
    pipe: c.WGPURenderPipeline,
    bgl: c.WGPUBindGroupLayout,
    uniform: c.WGPUBuffer,
    group: c.WGPUBindGroup,
    vertices: c.WGPUBuffer,
    indices: c.WGPUBuffer,
    tex: c.WGPUTexture,
    view: c.WGPUTextureView,

    pub fn init(rig: *Rig) Scene {
        const mod = moduleOf(rig, &tri_entries);
        var d: Desc = undefined;
        d.init(mod, null);
        const pipe = pipelineOf(rig, &d);
        const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
        const uniform = rig.buffer(ct.uniform_usage, 64);
        const tex = tt.simple(rig, 8, 4, tt.rgba8, attachment);
        return .{
            .rig = rig,
            .mod = mod,
            .pipe = pipe,
            .bgl = bgl,
            .uniform = uniform,
            .group = ct.groupOf(rig, bgl, &.{ct.bufEntry(0, uniform, 0, whole)}),
            .vertices = rig.buffer(vertex_usage, 64),
            .indices = rig.buffer(index_usage, 32),
            .tex = tex,
            .view = tt.viewOf(tex),
        };
    }

    pub fn deinit(self: Scene) void {
        port.wgpuTextureViewRelease(self.view);
        port.wgpuTextureRelease(self.tex);
        port.wgpuBufferRelease(self.indices);
        port.wgpuBufferRelease(self.vertices);
        port.wgpuBindGroupRelease(self.group);
        port.wgpuBufferRelease(self.uniform);
        port.wgpuBindGroupLayoutRelease(self.bgl);
        port.wgpuRenderPipelineRelease(self.pipe);
        port.wgpuShaderModuleRelease(self.mod);
    }

    /// A pass over the target that clears it, with the pipeline, group and vertex buffer set.
    pub fn begin(self: Scene, enc: c.WGPUCommandEncoder) c.WGPURenderPassEncoder {
        const pass = beginOn(enc, self.view, c.WGPULoadOp_Clear);
        port.wgpuRenderPassEncoderSetPipeline(pass, self.pipe);
        port.wgpuRenderPassEncoderSetBindGroup(pass, 0, self.group, 0, null);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, self.vertices, 0, whole);
        return pass;
    }
};

fn beginOn(enc: c.WGPUCommandEncoder, view: c.WGPUTextureView, load: c.WGPULoadOp) c.WGPURenderPassEncoder {
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = load, .storeOp = c.WGPUStoreOp_Store };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    return port.wgpuCommandEncoderBeginRenderPass(enc, &d);
}

fn endPass(pass: c.WGPURenderPassEncoder) void {
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
}

/// The error `finish` of `enc` reports, or "" for none; consumes the encoder.
pub fn finishError(rig: *Rig, enc: c.WGPUCommandEncoder) []const u8 {
    const before = rig.errorCount();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    return if (rig.errorCount() == before) "" else rig.lastError();
}

fn expectFinishError(rig: *Rig, enc: c.WGPUCommandEncoder, text: []const u8) !void {
    const got = finishError(rig, enc);
    if (std.mem.indexOf(u8, got, text) == null) {
        std.debug.print("wanted an error with \"{s}\", got \"{s}\"\n", .{ text, got });
        return error.TestExpectedError;
    }
}

fn lastDraw() gpu.Draw {
    return gpu.log.draw_log[gpu.log.draws - 1].?;
}

// ---------------------------------------------------------------- pipelines

test "a render pipeline is a Vulkan graphics pipeline of its stages, vertex layout, primitive state, targets and blend" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = moduleOf(&rig, &tri_entries);
    const bgl = ct.bglOf(&rig, &.{ct.bglEntry(0, fragment_stage, c.WGPUBufferBindingType_Uniform)});
    const pl = ct.plOf(&rig, &.{bgl});
    var d: Desc = undefined;
    d.init(mod, pl);
    d.desc.primitive = .{ .topology = c.WGPUPrimitiveTopology_TriangleStrip, .frontFace = c.WGPUFrontFace_CW, .cullMode = c.WGPUCullMode_Back };
    d.buffers[0].stepMode = c.WGPUVertexStepMode_Instance;
    d.buffers[0].arrayStride = 16;
    d.attributes[0].offset = 8;
    d.desc.multisample.mask = 0xF0F0;
    const blend: c.WGPUBlendState = .{
        .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_SrcAlpha, .dstFactor = c.WGPUBlendFactor_OneMinusSrcAlpha },
        .alpha = .{ .operation = c.WGPUBlendOperation_Max, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_One },
    };
    d.targets[0].blend = &blend;
    d.targets[0].writeMask = c.WGPUColorWriteMask_Red | c.WGPUColorWriteMask_Alpha;
    const p = pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), fake.seen.graphics_pipeline_creates);
    try t.expectEqual(@as(i32, 1), fake.seen.live_pipelines);
    const g = fake.seen.last_graphics;
    try t.expectEqual(@as(u32, 2), g.stage_count);
    try t.expect(g.fragment);
    try t.expectEqualStrings("vs", std.mem.sliceTo(&fake.seen.last_entry_name, 0));
    try t.expectEqual(@as(vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP), g.topology);
    try t.expect(g.restart);
    try t.expectEqual(@as(vc.VkCullModeFlags, vc.VK_CULL_MODE_BACK_BIT), g.cull_mode);
    try t.expectEqual(@as(vc.VkFrontFace, vc.VK_FRONT_FACE_CLOCKWISE), g.front_face);
    try t.expectEqual(@as(u32, 0xF0F0), g.sample_mask);
    try t.expectEqual(@as(u32, 1), g.color_count);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_R8G8B8A8_UNORM), g.color_formats[0]);
    const att = g.blend[0];
    try t.expect(att.blendEnable != 0);
    try t.expectEqual(@as(vc.VkBlendFactor, vc.VK_BLEND_FACTOR_SRC_ALPHA), att.srcColorBlendFactor);
    try t.expectEqual(@as(vc.VkBlendFactor, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA), att.dstColorBlendFactor);
    try t.expectEqual(@as(vc.VkBlendOp, vc.VK_BLEND_OP_ADD), att.colorBlendOp);
    try t.expectEqual(@as(vc.VkBlendOp, vc.VK_BLEND_OP_MAX), att.alphaBlendOp);
    try t.expectEqual(@as(vc.VkColorComponentFlags, vc.VK_COLOR_COMPONENT_R_BIT | vc.VK_COLOR_COMPONENT_A_BIT), att.colorWriteMask);
    try t.expectEqual(@as(u32, 1), g.binding_count);
    try t.expectEqual(@as(u32, 0), g.bindings[0].binding);
    try t.expectEqual(@as(u32, 16), g.bindings[0].stride);
    try t.expectEqual(@as(vc.VkVertexInputRate, vc.VK_VERTEX_INPUT_RATE_INSTANCE), g.bindings[0].inputRate);
    try t.expectEqual(@as(u32, 1), g.attribute_count);
    try t.expectEqual(@as(u32, 0), g.attributes[0].location);
    try t.expectEqual(@as(u32, 8), g.attributes[0].offset);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_R32G32_SFLOAT), g.attributes[0].format);
    const dynamic = (1 << vc.VK_DYNAMIC_STATE_VIEWPORT) | (1 << vc.VK_DYNAMIC_STATE_SCISSOR) | (1 << vc.VK_DYNAMIC_STATE_STENCIL_REFERENCE);
    try t.expectEqual(@as(u32, dynamic), g.dynamic);
    port.wgpuRenderPipelineRelease(p);
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "the Undefined values of a pipeline descriptor are WebGPU's defaults, and a pipeline without blending writes its mask" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = moduleOf(&rig, &tri_entries);
    var d: Desc = undefined;
    d.init(mod, null);
    d.desc.primitive = .{};
    d.desc.multisample.count = 0;
    d.buffers[0].stepMode = c.WGPUVertexStepMode_Undefined;
    const p = pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const g = fake.seen.last_graphics;
    try t.expectEqual(@as(vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST), g.topology);
    try t.expect(!g.restart);
    try t.expectEqual(@as(vc.VkCullModeFlags, vc.VK_CULL_MODE_NONE), g.cull_mode);
    try t.expectEqual(@as(vc.VkFrontFace, vc.VK_FRONT_FACE_COUNTER_CLOCKWISE), g.front_face);
    try t.expectEqual(@as(vc.VkVertexInputRate, vc.VK_VERTEX_INPUT_RATE_VERTEX), g.bindings[0].inputRate);
    try t.expect(g.blend[0].blendEnable == 0);
    try t.expectEqual(@as(vc.VkColorComponentFlags, 0xF), g.blend[0].colorWriteMask);
    // the layout was derived from the fragment shader's uniform, which only the fragment stage sees
    const layout = object.cast(@import("../render_pipeline.zig").RenderPipeline, p, "test").layout.?;
    try t.expectEqual(@as(usize, 1), layout.groups.len);
    try t.expectEqual(@as(u64, c.WGPUShaderStage_Fragment), layout.groups[0].entries[0].visibility);
    port.wgpuRenderPipelineRelease(p);
    d.desc.primitive.cullMode = c.WGPUCullMode_Front;
    const front = pipelineOf(&rig, &d);
    try t.expectEqual(@as(vc.VkCullModeFlags, vc.VK_CULL_MODE_FRONT_BIT), fake.seen.last_graphics.cull_mode);
    port.wgpuRenderPipelineRelease(front);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a vertex-only pipeline is refused and a strip index format needs a strip" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = moduleOf(&rig, &tri_entries);
    var d: Desc = undefined;
    d.init(mod, null);
    d.desc.fragment = null;
    port.wgpuRenderPipelineRelease(pipelineOf(&rig, &d));
    try t.expectEqualStrings("In wgpuDeviceCreateRenderPipeline: a pipeline needs a fragment stage or a depth-stencil state", rig.lastError());
    d.init(mod, null);
    d.desc.primitive.topology = c.WGPUPrimitiveTopology_LineStrip;
    d.desc.primitive.stripIndexFormat = c.WGPUIndexFormat_Uint32;
    const p = pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    try t.expectEqual(render_pipeline.IndexFormat.uint32, object.cast(render_pipeline.RenderPipeline, p, "test").strip_index.?);
    port.wgpuRenderPipelineRelease(p);
    d.desc.primitive.topology = c.WGPUPrimitiveTopology_TriangleList;
    port.wgpuRenderPipelineRelease(pipelineOf(&rig, &d));
    try t.expectEqualStrings("In wgpuDeviceCreateRenderPipeline: a strip index format needs a strip topology", rig.lastError());
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a pipeline's vertex buffers, a buffer's attributes and the color targets may be null with a count of 0" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const entries = [_]abi.WgzEntryPoint{ stage("vs", vertex_stage, &.{}, &.{}, &varying), stage("fs", fragment_stage, &.{}, &varying, &.{}) };
    const mod = moduleOf(&rig, &entries);
    var d: Desc = undefined;
    d.init(mod, null);
    const ds_state: c.WGPUDepthStencilState = .{ .format = c.WGPUTextureFormat_Depth32Float, .depthWriteEnabled = c.WGPUOptionalBool_True, .depthCompare = c.WGPUCompareFunction_Less };
    d.desc.depthStencil = &ds_state;
    d.fragment.targetCount = 0;
    d.fragment.targets = null;
    d.desc.vertex.bufferCount = 0;
    d.desc.vertex.buffers = null;
    port.wgpuRenderPipelineRelease(pipelineOf(&rig, &d));
    d.desc.vertex.bufferCount = 1;
    d.desc.vertex.buffers = &d.buffers;
    d.buffers[0].attributeCount = 0;
    d.buffers[0].attributes = null;
    port.wgpuRenderPipelineRelease(pipelineOf(&rig, &d));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "the module of each stage must have the features it requires on the device" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const needs = [_]c.WGPUFeatureName{@backingInt(abi.Feature.binding_arrays)};
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, &tri_entries);
    src.reflection.requires_count = needs.len;
    src.reflection.requires = &needs;
    const needy = ct.module(&rig, &src);
    const plain = moduleOf(&rig, &tri_entries);
    var d: Desc = undefined;
    d.init(needy, null);
    d.fragment.module = plain;
    try expectPipelineError(&rig, &d, "In wgpuDeviceCreateRenderPipeline: the vertex module requires the feature binding_arrays, which the device was not created with");
    d.init(plain, null);
    d.fragment.module = needy;
    try expectPipelineError(&rig, &d, "In wgpuDeviceCreateRenderPipeline: the fragment module requires the feature binding_arrays, which the device was not created with");
    port.wgpuShaderModuleRelease(needy);
    port.wgpuShaderModuleRelease(plain);
    try rig.deinit();
}

pub fn expectPipelineError(rig: *Rig, d: *const Desc, text: []const u8) !void {
    const before = rig.errorCount();
    const p = pipelineOf(rig, d);
    defer port.wgpuRenderPipelineRelease(p);
    if (rig.errorCount() != before + 1 or std.mem.indexOf(u8, rig.lastError(), text) == null) {
        std.debug.print("wanted one error with \"{s}\", got {d} with \"{s}\"\n", .{ text, rig.errorCount() - before, rig.lastError() });
        return error.TestExpectedError;
    }
    try t.expectEqual(object.State.invalid, object.cast(render_pipeline.RenderPipeline, p, "test").object.state());
}

test "pipeline descriptor rules: stages, state the port lacks yet, vertex layout, targets" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = moduleOf(&rig, &tri_entries);
    var d: Desc = undefined;

    d.init(mod, null);
    d.desc.vertex.entryPoint = .{ .data = "fs", .length = 2 };
    try expectPipelineError(&rig, &d, "vertex stage: the entry point fs is not of the stage the pipeline needs");
    d.init(mod, null);
    d.fragment.entryPoint = .{ .data = "nope", .length = 4 };
    try expectPipelineError(&rig, &d, "fragment stage: the module has no entry point nope");
    d.init(mod, null);
    d.desc.vertex.constantCount = 1;
    try expectPipelineError(&rig, &d, "pipeline constants are not supported");
    d.init(mod, null);
    d.fragment.constantCount = 1;
    try expectPipelineError(&rig, &d, "pipeline constants are not supported");

    d.init(mod, null);
    d.desc.multisample.count = 3;
    try expectPipelineError(&rig, &d, "the sample count 3 is not 1 or 4");
    d.init(mod, null);
    d.desc.multisample.alphaToCoverageEnabled = 1;
    try expectPipelineError(&rig, &d, "alpha to coverage needs a multisampled pipeline");
    d.init(mod, null);
    d.desc.primitive.unclippedDepth = 1;
    try expectPipelineError(&rig, &d, "unclipped depth needs the depth-clip-control feature");
    d.init(mod, null);
    d.desc.primitive.topology = 0x77;
    try expectPipelineError(&rig, &d, "the primitive topology 119 is unknown");
    d.init(mod, null);
    d.desc.primitive.frontFace = 0x77;
    try expectPipelineError(&rig, &d, "the front face 119 is unknown");
    d.init(mod, null);
    d.desc.primitive.cullMode = 0x77;
    try expectPipelineError(&rig, &d, "the cull mode 119 is unknown");

    d.init(mod, null);
    d.targets[0].format = c.WGPUTextureFormat_Undefined;
    try expectPipelineError(&rig, &d, "color target 0 is null");
    // a second target the shader never writes, with a write mask
    d.init(mod, null);
    d.fragment.targetCount = 2;
    d.targets[1].writeMask = c.WGPUColorWriteMask_Red;
    if (errors.validation) try expectPipelineError(&rig, &d, "color target 1 has a write mask but the fragment shader writes no location 1");
    // without a mask it is a target like another
    d.targets[1].writeMask = 0;
    const two = pipelineOf(&rig, &d);
    try t.expectEqual(@as(u32, 2), fake.seen.last_graphics.color_count);
    port.wgpuRenderPipelineRelease(two);
    d.init(mod, null);
    d.targets[0].format = c.WGPUTextureFormat_Depth32Float;
    try expectPipelineError(&rig, &d, "not a color render target");
    d.init(mod, null);
    d.targets[0].format = c.WGPUTextureFormat_R32Uint;
    const blend: c.WGPUBlendState = .{ .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_One }, .alpha = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_One } };
    d.targets[0].blend = &blend;
    if (errors.validation) try expectPipelineError(&rig, &d, "which cannot be blended");
    d.init(mod, null);
    d.targets[0].writeMask = 0x10;
    try expectPipelineError(&rig, &d, "write mask bits 0x10");
    d.init(mod, null);
    const dual: c.WGPUBlendState = .{ .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_Src1, .dstFactor = c.WGPUBlendFactor_Zero }, .alpha = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_Zero } };
    d.targets[0].blend = &dual;
    try expectPipelineError(&rig, &d, "dual-source");

    d.init(mod, null);
    d.buffers[0].arrayStride = 6;
    if (errors.validation) try expectPipelineError(&rig, &d, "not a multiple of 4");
    d.init(mod, null);
    d.attributes[0].offset = 4; // 4 + 8 bytes in a stride of 8
    if (errors.validation) try expectPipelineError(&rig, &d, "past the buffer's stride 8");
    d.init(mod, null);
    d.attributes[0].shaderLocation = 3;
    if (errors.validation) try expectPipelineError(&rig, &d, "reads location 0, which no attribute provides");
    d.init(mod, null);
    d.attributes[0].format = c.WGPUVertexFormat_Sint32x2;
    if (errors.validation) try expectPipelineError(&rig, &d, "reads location 0 as f32, but the attribute is i32");
    d.init(mod, null);
    d.desc.vertex.bufferCount = 17;
    try expectPipelineError(&rig, &d, "17 vertex buffers are above maxVertexBuffers");
    port.wgpuShaderModuleRelease(mod);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipelines);
    try rig.deinit();
}

test "the stages' interface is checked: fragment inputs against vertex outputs, outputs against targets" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const wrong_in = [_]abi.WgzIo{io(0, .u32, 4, .flat)};
    const extra_in = [_]abi.WgzIo{io(2, .f32, 4, .perspective)};
    const uint_out = [_]abi.WgzIo{io(0, .u32, 1, .perspective)};
    const Case = struct { entries: [2]abi.WgzEntryPoint, text: []const u8 };
    const cases = [_]Case{
        .{ .entries = .{ tri_entries[0], stage("fs", fragment_stage, &color_uniform, &wrong_in, &color_out) }, .text = "location 0 is f32 x4 in the vertex shader and u32 x4 in the fragment shader" },
        .{ .entries = .{ tri_entries[0], stage("fs", fragment_stage, &color_uniform, &extra_in, &color_out) }, .text = "the fragment shader reads location 2, which the vertex shader does not write" },
        .{ .entries = .{ tri_entries[0], stage("fs", fragment_stage, &color_uniform, &varying, &uint_out) }, .text = "writes location 0 as u32, but the target format rgba8unorm takes f32" },
    };
    for (cases) |case| {
        const mod = moduleOf(&rig, &case.entries);
        var d: Desc = undefined;
        d.init(mod, null);
        try expectPipelineError(&rig, &d, case.text);
        port.wgpuShaderModuleRelease(mod);
    }
    // a vertex output past maxInterStageShaderVariables
    var many: [32]abi.WgzIo = undefined;
    for (&many, 0..) |*m, i| m.* = io(@intCast(i), .f32, 4, .perspective);
    const wide = [_]abi.WgzEntryPoint{ stage("vs", vertex_stage, &.{}, &position_in, &many), tri_entries[1] };
    const mod = moduleOf(&rig, &wide);
    var d: Desc = undefined;
    d.init(mod, null);
    try expectPipelineError(&rig, &d, "outputs, above maxInterStageShaderVariables");
    port.wgpuShaderModuleRelease(mod);
    // a vertex output, and a fragment input, at a location the limit does not reach (16 on the fake)
    const limit = rig.device.limits.maxInterStageShaderVariables;
    const past = [_]abi.WgzIo{ io(0, .f32, 4, .perspective), io(@intCast(limit), .f32, 4, .perspective) };
    const far_out = [_]abi.WgzEntryPoint{ stage("vs", vertex_stage, &.{}, &position_in, &past), tri_entries[1] };
    const far_in = [_]abi.WgzEntryPoint{ tri_entries[0], stage("fs", fragment_stage, &color_uniform, past[1..], &color_out) };
    var out_text: [128]u8 = undefined;
    var in_text: [128]u8 = undefined;
    for ([_][]const abi.WgzEntryPoint{ &far_out, &far_in }, [_][]const u8{
        try std.fmt.bufPrint(&out_text, "the vertex shader writes location {d}, which is not below maxInterStageShaderVariables {d}", .{ limit, limit }),
        try std.fmt.bufPrint(&in_text, "the fragment shader reads location {d}, which the vertex shader does not write", .{limit}),
    }) |entries, text| {
        const far = moduleOf(&rig, entries);
        d.init(far, null);
        try expectPipelineError(&rig, &d, text);
        port.wgpuShaderModuleRelease(far);
    }
    // the fragment shader's inter-stage built-ins count with its inputs: at the limit, then one past it
    var outs: [32]abi.WgzIo = undefined;
    for (&outs, 0..) |*o, i| o.* = io(@intCast(i), .f32, 4, .perspective);
    const user = outs[0 .. limit - 2];
    var fs = stage("fs", fragment_stage, &color_uniform, user, &color_out);
    fs.inter_stage_builtins = abi.InterStageBuiltin.front_facing.bit() | abi.InterStageBuiltin.sample_index.bit();
    const fits = [_]abi.WgzEntryPoint{ stage("vs", vertex_stage, &.{}, &position_in, user), fs };
    const ok = moduleOf(&rig, &fits);
    d.init(ok, null);
    const before = rig.errorCount();
    const pipeline = pipelineOf(&rig, &d);
    try t.expectEqual(before, rig.errorCount());
    try t.expectEqual(object.State.valid, object.cast(render_pipeline.RenderPipeline, pipeline, "test").object.state());
    port.wgpuRenderPipelineRelease(pipeline);
    port.wgpuShaderModuleRelease(ok);
    fs.inter_stage_builtins |= abi.InterStageBuiltin.sample_mask.bit();
    const over = [_]abi.WgzEntryPoint{ fits[0], fs };
    const bad = moduleOf(&rig, &over);
    d.init(bad, null);
    try expectPipelineError(&rig, &d, try std.fmt.bufPrint(&in_text, "the fragment shader has {d} inputs and 3 inter-stage built-ins, above maxInterStageShaderVariables {d}", .{ limit - 2, limit }));
    port.wgpuShaderModuleRelease(bad);
    try rig.deinit();
}

test "an explicit layout is checked against both stages, an auto layout takes the union of their bindings" {
    var rig: Rig = undefined;
    try rig.init(.{});
    // the vertex stage reads a storage buffer at binding 1 of group 0, the fragment stage a uniform at binding 0
    const vertex_resources = [_]abi.WgzResource{ct.res(0, 1, .read_only_storage_buffer, 4)};
    const entries = [_]abi.WgzEntryPoint{ stage("vs", vertex_stage, &vertex_resources, &position_in, &varying), tri_entries[1] };
    const mod = moduleOf(&rig, &entries);
    var d: Desc = undefined;
    d.init(mod, null);
    const auto = pipelineOf(&rig, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const layout = object.cast(render_pipeline.RenderPipeline, auto, "test").layout.?;
    try t.expectEqual(@as(usize, 2), layout.groups[0].entries.len);
    try t.expectEqual(@as(u64, c.WGPUShaderStage_Fragment), layout.groups[0].entries[0].visibility);
    try t.expectEqual(@as(u64, c.WGPUShaderStage_Vertex), layout.groups[0].entries[1].visibility);
    port.wgpuRenderPipelineRelease(auto);

    if (errors.validation) {
        const bgl = ct.bglOf(&rig, &.{ ct.bglEntry(0, fragment_stage, c.WGPUBufferBindingType_Uniform), ct.bglEntry(1, fragment_stage, c.WGPUBufferBindingType_ReadOnlyStorage) });
        const pl = ct.plOf(&rig, &.{bgl});
        d.init(mod, pl);
        try expectPipelineError(&rig, &d, "binding 1 of group 0 is not visible to the shader's stage");
        const both = ct.bglOf(&rig, &.{ ct.bglEntry(0, fragment_stage, c.WGPUBufferBindingType_Uniform), ct.bglEntry(1, vertex_stage, c.WGPUBufferBindingType_ReadOnlyStorage) });
        const good = ct.plOf(&rig, &.{both});
        d.init(mod, good);
        const ok = pipelineOf(&rig, &d);
        try t.expectEqual(@as(usize, 1), rig.errorCount()); // only the failure above
        port.wgpuRenderPipelineRelease(ok);
        port.wgpuPipelineLayoutRelease(good);
        port.wgpuBindGroupLayoutRelease(both);
        port.wgpuPipelineLayoutRelease(pl);
        port.wgpuBindGroupLayoutRelease(bgl);
    }
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "GetBindGroupLayout of a render pipeline names a group, and refuses one that is not there" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    const l = port.wgpuRenderPipelineGetBindGroupLayout(s.pipe, 0);
    try t.expect(object.cast(@import("../layout.zig").BindGroupLayout, l, "test") == object.cast(@import("../layout.zig").BindGroupLayout, s.bgl, "test"));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuBindGroupLayoutRelease(l);
    const bad = port.wgpuRenderPipelineGetBindGroupLayout(s.pipe, 1);
    try t.expectEqualStrings("In wgpuRenderPipelineGetBindGroupLayout: the group index 1 is not below the pipeline layout's 1 groups", rig.lastError());
    try t.expectEqual(object.State.invalid, object.cast(@import("../layout.zig").BindGroupLayout, bad, "test").object.state());
    port.wgpuBindGroupLayoutRelease(bad);
    // an invalid pipeline has no layout to give
    var d: Desc = undefined;
    d.init(s.mod, null);
    d.desc.vertex.constantCount = 1;
    const invalid = pipelineOf(&rig, &d);
    const none = port.wgpuRenderPipelineGetBindGroupLayout(invalid, 0);
    try t.expectEqualStrings("In wgpuRenderPipelineGetBindGroupLayout: the render pipeline is invalid", rig.lastError());
    port.wgpuBindGroupLayoutRelease(none);
    port.wgpuRenderPipelineRelease(invalid);
    s.deinit();
    try rig.deinit();
}

// ---------------------------------------------------------------- passes and draws

test "a draw reaches Vulkan with the pipeline, sets, vertex buffer and the dynamic state of its pass" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    const enc = rig.encoder();
    const pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, s.pipe);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, s.group, 0, null);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, s.vertices, 8, whole);
    port.wgpuRenderPassEncoderSetViewport(pass, 1, 1, 6, 2, 0.25, 0.75);
    port.wgpuRenderPassEncoderSetScissorRect(pass, 2, 1, 4, 3);
    port.wgpuRenderPassEncoderSetStencilReference(pass, 7);
    port.wgpuRenderPassEncoderDraw(pass, 3, 2, 0, 1);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    const d = lastDraw();
    try t.expect(!d.indexed);
    try t.expectEqual(@as(u32, 3), d.count);
    try t.expectEqual(@as(u32, 2), d.instances);
    try t.expectEqual(@as(u32, 0), d.first);
    try t.expectEqual(@as(u32, 1), d.first_instance);
    // WebGPU's y-down viewport is Vulkan's negative height from the bottom edge
    try t.expectEqual(gpu.Viewport{ .x = 1, .y = 3, .width = 6, .height = -2, .min_depth = 0.25, .max_depth = 0.75 }, d.viewport);
    try t.expectEqual(@as(i32, 2), d.scissor.x);
    try t.expectEqual(@as(i32, 1), d.scissor.y);
    try t.expectEqual(@as(u32, 4), d.scissor.width);
    try t.expectEqual(@as(u32, 3), d.scissor.height);
    try t.expectEqual(@as(u32, 7), d.stencil_reference);
    try t.expect(d.vertex[0] != null and d.vertex[0].?.offset == 8);
    try t.expect(d.vertex[1] == null);
    try t.expect(d.sets[0] != null);
    try t.expect(d.index == null);
    try t.expectEqual(@as(u32, 1), fake.seen.pipeline_binds);
    try t.expectEqual(@as(u32, 1), fake.seen.set_binds);
    s.deinit();
    try rig.deinit();
}

test "a pass starts with the viewport and scissor of its attachments and a stencil reference of 0, and its state is its own" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    const enc = rig.encoder();
    var pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetViewport(pass, 0, 0, 4, 2, 0, 1);
    port.wgpuRenderPassEncoderSetStencilReference(pass, 5);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(@as(u32, 2), gpu.log.draws);
    const d = lastDraw();
    try t.expectEqual(gpu.Viewport{ .x = 0, .y = 4, .width = 8, .height = -4, .min_depth = 0, .max_depth = 1 }, d.viewport);
    try t.expectEqual(@as(u32, 8), d.scissor.width);
    try t.expectEqual(@as(u32, 4), d.scissor.height);
    try t.expectEqual(@as(u32, 0), d.stencil_reference);
    // the second pass binds everything again: nothing it set carries over from the first, nor does Vulkan's
    try t.expectEqual(@as(u32, 2), fake.seen.pipeline_binds);
    try t.expectEqual(@as(u32, 2), fake.seen.set_binds);
    s.deinit();
    try rig.deinit();
}

test "two draws of one pipeline and group bind them once, a changed vertex range binds again" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    const enc = rig.encoder();
    const pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 3, 0);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, s.vertices, 16, whole);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(@as(u32, 3), gpu.log.draws);
    try t.expectEqual(@as(u32, 1), fake.seen.pipeline_binds);
    try t.expectEqual(@as(u32, 1), fake.seen.set_binds);
    try t.expectEqual(@as(u64, 16), lastDraw().vertex[0].?.offset);
    s.deinit();
    try rig.deinit();
}

test "an indexed draw binds the index buffer with its type and offset" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    for ([_]struct { fmt: c.WGPUIndexFormat, kind: vc.VkIndexType }{
        .{ .fmt = c.WGPUIndexFormat_Uint16, .kind = vc.VK_INDEX_TYPE_UINT16 },
        .{ .fmt = c.WGPUIndexFormat_Uint32, .kind = vc.VK_INDEX_TYPE_UINT32 },
    }) |case| {
        const enc = rig.encoder();
        const pass = s.begin(enc);
        port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, case.fmt, 4, whole);
        port.wgpuRenderPassEncoderDrawIndexed(pass, 6, 2, 1, -2, 3);
        endPass(pass);
        try t.expect(tt.submit(&rig, enc));
        const d = lastDraw();
        try t.expect(d.indexed);
        try t.expectEqual(@as(u32, 6), d.count);
        try t.expectEqual(@as(u32, 2), d.instances);
        try t.expectEqual(@as(u32, 1), d.first);
        try t.expectEqual(@as(i32, -2), d.base_vertex);
        try t.expectEqual(@as(u32, 3), d.first_instance);
        try t.expectEqual(case.kind, d.index.?.index_type);
        try t.expectEqual(@as(u64, 4), d.index.?.offset);
    }
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    s.deinit();
    try rig.deinit();
}

test "a draw of nothing is valid and records nothing, and a null vertex buffer unbinds its slot" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    var enc = rig.encoder();
    var pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 0, 1, 0, 0);
    port.wgpuRenderPassEncoderDraw(pass, 3, 0, 0, 0);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Uint16, 0, whole);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 0, 1, 0, 0, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 0), gpu.log.draws);

    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, null, 0, 0);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "vertex buffer 0 is not set");
    s.deinit();
    try rig.deinit();
}

test "the buffers a pass reads are barriered once for the whole pass, and a second read of them needs none" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    rig.write(s.vertices, 0, &@as([64]u8, @splat(1)));
    rig.write(s.uniform, 0, &@as([16]u8, @splat(2)));
    rig.write(s.indices, 0, &@as([32]u8, @splat(3)));
    var enc = rig.encoder();
    var pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Uint16, 0, whole);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 3, 1, 0, 0, 0);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    const copy_stages = vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT;
    // the pass's one memory barrier waits for the three writes and serves vertex input, index input and the fragment shader's uniform
    const want = vc.VK_PIPELINE_STAGE_2_VERTEX_ATTRIBUTE_INPUT_BIT | vc.VK_PIPELINE_STAGE_2_INDEX_INPUT_BIT | vc.VK_PIPELINE_STAGE_2_FRAGMENT_SHADER_BIT;
    // (the Vulkan 1.1 path's vkCmdPipelineBarrier has one stage pair for the call, which the attachment's barrier widens)
    const call: u64 = if (rig.device.hal.vulkan.fallback) vc.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT else 0;
    try t.expectEqual(@as(u64, want) | call, fake.seen.last_barrier_dst_stage);
    try t.expectEqual(@as(u64, copy_stages), fake.seen.last_barrier_src_stage);

    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    // reads after reads in the same stages need nothing: the only barrier left is the attachment's write after write
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_COLOR_ATTACHMENT_OUTPUT_BIT), fake.seen.last_barrier_dst_stage);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    s.deinit();
    try rig.deinit();
}

test "a pass that draws with a buffer the GPU still reads keeps it alive until the work is done" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const s = Scene.init(&rig);
    const enc = rig.encoder();
    const pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    // everything the pass names may be released by the app while the GPU still runs it
    s.deinit();
    try t.expect(fake.seen.live_buffers > 0);
    fake.config.counter_value = fake.seen.last_signal;
    tt.poll(&rig);
    try rig.deinit();
}

test "debug groups open and close a Vulkan label, and do nothing without VK_EXT_debug_utils" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    const enc = rig.encoder();
    const pass = s.begin(enc);
    port.wgpuRenderPassEncoderPushDebugGroup(pass, .{ .data = "outer", .length = 5 });
    port.wgpuRenderPassEncoderPushDebugGroup(pass, .{ .data = "inner group", .length = 5 });
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    port.wgpuRenderPassEncoderPopDebugGroup(pass);
    port.wgpuRenderPassEncoderPopDebugGroup(pass);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 2), fake.seen.labels_begun);
    try t.expectEqual(@as(u32, 2), fake.seen.labels_ended);
    try t.expectEqualStrings("inner", std.mem.sliceTo(&fake.seen.last_label, 0));
    s.deinit();
    try rig.deinit();

    try rig.init(.{ .hidden = &.{ "vkCmdBeginDebugUtilsLabelEXT", "vkCmdEndDebugUtilsLabelEXT" } });
    const bare = Scene.init(&rig);
    const e2 = rig.encoder();
    const p2 = bare.begin(e2);
    port.wgpuRenderPassEncoderPushDebugGroup(p2, .{ .data = "x", .length = 1 });
    port.wgpuRenderPassEncoderDraw(p2, 3, 1, 0, 0);
    port.wgpuRenderPassEncoderPopDebugGroup(p2);
    endPass(p2);
    try t.expect(tt.submit(&rig, e2));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 0), fake.seen.labels_begun);
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    bare.deinit();
    try rig.deinit();
}

test "debug groups must balance: a pop with none open, and a pass that ends inside one, are errors" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    var enc = rig.encoder();
    var pass = s.begin(enc);
    port.wgpuRenderPassEncoderPopDebugGroup(pass);
    endPass(pass);
    try expectFinishError(&rig, enc, "wgpuRenderPassEncoderPopDebugGroup: no debug group is open");
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderPushDebugGroup(pass, .{ .data = "a", .length = 1 });
    port.wgpuRenderPassEncoderPushDebugGroup(pass, .{ .data = "b", .length = 1 });
    port.wgpuRenderPassEncoderPopDebugGroup(pass);
    endPass(pass);
    try expectFinishError(&rig, enc, "1 debug groups are still open");
    // each pass has its own count
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderPushDebugGroup(pass, .{ .data = "a", .length = 1 });
    port.wgpuRenderPassEncoderPopDebugGroup(pass);
    endPass(pass);
    pass = s.begin(enc);
    endPass(pass);
    try t.expectEqualStrings("", finishError(&rig, enc));
    s.deinit();
    try rig.deinit();
}

test "draw rules: a pipeline, its groups, its vertex buffers and its index buffer must be set and cover the draw" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    var enc = rig.encoder();
    var pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "wgpuRenderPassEncoderDraw: no pipeline is set");

    enc = rig.encoder();
    pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, s.pipe);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "bind group 0 is not set");

    enc = rig.encoder();
    pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, s.pipe);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, s.group, 0, null);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "vertex buffer 0 is not set");

    // vertices of 8 bytes: 7 of them need 56 bytes, the buffer has 64 less the offset
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, s.vertices, 16, whole);
    port.wgpuRenderPassEncoderDraw(pass, 7, 1, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "the draw reads 56 bytes of vertex buffer 0, but the bound range has 48");
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 4, 1, 5, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "the draw reads 72 bytes of vertex buffer 0");
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 8, 1, 0, 0); // exactly the 64 bytes
    endPass(pass);
    try t.expectEqualStrings("", finishError(&rig, enc));

    // an indexed draw needs an index buffer, in the pipeline's format when it has one, covering the range
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 3, 1, 0, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "no index buffer is set");
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Uint32, 8, whole);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 7, 1, 1, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "the draw reads 32 bytes of the index buffer, but the bound range has 24");
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Uint32, 8, whole);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 5, 1, 1, 0, 0); // 24 bytes
    endPass(pass);
    try t.expectEqualStrings("", finishError(&rig, enc));
    s.deinit();
    try rig.deinit();
}

test "an instance-stepped buffer is covered by the instance range, and an indexed draw checks only that" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = moduleOf(&rig, &tri_entries);
    var d: Desc = undefined;
    d.init(mod, null);
    d.buffers[0].stepMode = c.WGPUVertexStepMode_Instance;
    d.buffers[0].arrayStride = 16;
    d.attributes[0].offset = 8;
    const pipe = pipelineOf(&rig, &d);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
    const ub = rig.buffer(ct.uniform_usage, 16);
    const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, ub, 0, whole)});
    const vb = rig.buffer(vertex_usage, 48); // three instances of 16 bytes, the last attribute ends at 16
    const ib = rig.buffer(index_usage, 16);
    const tex = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const view = tt.viewOf(tex);
    const Case = struct { first_instance: u32, instances: u32, ok: bool };
    for ([_]Case{ .{ .first_instance = 0, .instances = 3, .ok = true }, .{ .first_instance = 1, .instances = 3, .ok = false }, .{ .first_instance = 2, .instances = 1, .ok = true } }) |case| {
        const enc = rig.encoder();
        const pass = beginOn(enc, view, c.WGPULoadOp_Clear);
        port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
        port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vb, 0, whole);
        port.wgpuRenderPassEncoderDraw(pass, 1000, case.instances, 0, case.first_instance); // any vertex count: the buffer steps per instance
        endPass(pass);
        const got = finishError(&rig, enc);
        try t.expectEqual(case.ok, got.len == 0);
    }
    const enc = rig.encoder();
    const pass = beginOn(enc, view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vb, 0, whole);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, ib, c.WGPUIndexFormat_Uint16, 0, whole);
    port.wgpuRenderPassEncoderDrawIndexed(pass, 8, 3, 0, 0, 0);
    endPass(pass);
    try t.expectEqualStrings("", finishError(&rig, enc));
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(ib);
    port.wgpuBufferRelease(vb);
    port.wgpuBindGroupRelease(group);
    port.wgpuBufferRelease(ub);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuRenderPipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a strip pipeline takes indexed draws in its strip index format only" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = moduleOf(&rig, &tri_entries);
    var d: Desc = undefined;
    d.init(mod, null);
    d.desc.primitive.topology = c.WGPUPrimitiveTopology_TriangleStrip;
    d.desc.primitive.stripIndexFormat = c.WGPUIndexFormat_Uint16;
    const pipe = pipelineOf(&rig, &d);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
    const ub = rig.buffer(ct.uniform_usage, 16);
    const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, ub, 0, whole)});
    const vb = rig.buffer(vertex_usage, 64);
    const ib = rig.buffer(index_usage, 16);
    const tex = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const view = tt.viewOf(tex);
    for ([_]c.WGPUIndexFormat{ c.WGPUIndexFormat_Uint16, c.WGPUIndexFormat_Uint32 }) |fmt| {
        const enc = rig.encoder();
        const pass = beginOn(enc, view, c.WGPULoadOp_Clear);
        port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
        port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vb, 0, whole);
        port.wgpuRenderPassEncoderSetIndexBuffer(pass, ib, fmt, 0, whole);
        port.wgpuRenderPassEncoderDrawIndexed(pass, 4, 1, 0, 0, 0);
        endPass(pass);
        const got = finishError(&rig, enc);
        if (fmt == c.WGPUIndexFormat_Uint16) try t.expectEqualStrings("", got) else try t.expect(std.mem.indexOf(u8, got, "strip index format") != null);
    }
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(ib);
    port.wgpuBufferRelease(vb);
    port.wgpuBindGroupRelease(group);
    port.wgpuBufferRelease(ub);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuRenderPipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "set rules: pipeline against the pass, buffers and their usages, slots, ranges, viewport and scissor" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    const other_tex = tt.simple(&rig, 8, 4, c.WGPUTextureFormat_BGRA8Unorm, attachment);
    const other_view = tt.viewOf(other_tex);
    const wrong_usage = rig.buffer(c.WGPUBufferUsage_CopyDst, 64);

    // a pipeline made for rgba8 in a pass over bgra8
    var enc = rig.encoder();
    var pass = beginOn(enc, other_view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, s.pipe);
    endPass(pass);
    if (errors.validation) try expectFinishError(&rig, enc, "color target 0 of the pipeline is format") else _ = finishError(&rig, enc);

    const Cmd = enum { vertex_usage, vertex_slot, vertex_offset, vertex_range, index_usage, index_format, index_offset, index_range, viewport, viewport_depth, scissor };
    for (std.enums.values(Cmd)) |what| {
        enc = rig.encoder();
        pass = s.begin(enc);
        var text: []const u8 = "";
        switch (what) {
            .vertex_usage => {
                port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, wrong_usage, 0, whole);
                text = "the buffer lacks the VERTEX usage";
            },
            .vertex_slot => {
                port.wgpuRenderPassEncoderSetVertexBuffer(pass, 8, s.vertices, 0, whole);
                text = "the slot 8 is not below maxVertexBuffers 8";
            },
            .vertex_offset => {
                port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, s.vertices, 2, whole);
                text = "the offset 2 is not a multiple of 4";
            },
            .vertex_range => {
                port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, s.vertices, 60, 8);
                text = "runs past the buffer's 64 bytes";
            },
            .index_usage => {
                port.wgpuRenderPassEncoderSetIndexBuffer(pass, wrong_usage, c.WGPUIndexFormat_Uint16, 0, whole);
                text = "the buffer lacks the INDEX usage";
            },
            .index_format => {
                port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Undefined, 0, whole);
                text = "is not uint16 or uint32";
            },
            .index_offset => {
                port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Uint32, 2, whole);
                text = "is not a multiple of the index size 4";
            },
            .index_range => {
                port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Uint16, 30, 4);
                text = "runs past the buffer's 32 bytes";
            },
            .viewport => {
                port.wgpuRenderPassEncoderSetViewport(pass, 4, 0, 5, 2, 0, 1);
                text = "is not inside the 8x4 attachments";
            },
            .viewport_depth => {
                port.wgpuRenderPassEncoderSetViewport(pass, 0, 0, 2, 2, 0.5, 0.25);
                text = "the depth range 0.5 to 0.25 is not within 0 to 1";
            },
            .scissor => {
                port.wgpuRenderPassEncoderSetScissorRect(pass, 0, 2, 2, 3);
                text = "the scissor rectangle 0,2 2x3 is not inside the 8x4 attachments";
            },
        }
        endPass(pass);
        const validation_only = switch (what) {
            .vertex_usage, .vertex_offset, .index_usage, .index_offset, .viewport, .viewport_depth => true,
            else => false,
        };
        if (validation_only and !errors.validation) {
            _ = finishError(&rig, enc);
            continue;
        }
        try expectFinishError(&rig, enc, text);
    }
    // a viewport that fills the attachments, and a scissor of nothing, are fine
    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetViewport(pass, 0, 0, 8, 4, 0, 1);
    port.wgpuRenderPassEncoderSetScissorRect(pass, 8, 4, 0, 0);
    endPass(pass);
    try t.expectEqualStrings("", finishError(&rig, enc));

    port.wgpuBufferRelease(wrong_usage);
    port.wgpuTextureViewRelease(other_view);
    port.wgpuTextureRelease(other_tex);
    s.deinit();
    try rig.deinit();
}

test "an invalid or foreign object in a pass is an encoder error, and a pass that ended takes nothing" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    var d: Desc = undefined;
    d.init(s.mod, null);
    d.desc.vertex.constantCount = 1;
    const invalid = pipelineOf(&rig, &d);
    var enc = rig.encoder();
    var pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, invalid);
    endPass(pass);
    try expectFinishError(&rig, enc, "the render pipeline is invalid");
    port.wgpuRenderPipelineRelease(invalid);

    var second: ct.Second = .{};
    const other = second.init(&rig);
    const foreign = Scene.init(other);
    enc = rig.encoder();
    pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, foreign.pipe);
    endPass(pass);
    try expectFinishError(&rig, enc, "the pipeline belongs to another device than the encoder");
    enc = rig.encoder();
    pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, foreign.group, 0, null);
    endPass(pass);
    try expectFinishError(&rig, enc, "the bind group belongs to another device than the encoder");
    foreign.deinit();
    second.deinit();

    enc = rig.encoder();
    pass = s.begin(enc);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    port.wgpuRenderPassEncoderRelease(pass);
    try expectFinishError(&rig, enc, "wgpuRenderPassEncoderDraw: the pass has already ended");
    s.deinit();
    try rig.deinit();
}

test "a bind group of another layout than the pipeline's is an error at the draw" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    const bgl = ct.bglOf(&rig, &.{ct.bglEntry(0, vertex_stage, c.WGPUBufferBindingType_Uniform)});
    const group = ct.groupOf(&rig, bgl, &.{ct.bufEntry(0, s.uniform, 0, whole)});
    const enc = rig.encoder();
    const pass = s.begin(enc);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try expectFinishError(&rig, enc, "the layout of bind group 0 is not the one the pipeline layout has at that index");
    port.wgpuBindGroupRelease(group);
    port.wgpuBindGroupLayoutRelease(bgl);
    s.deinit();
    try rig.deinit();
}

test "a draw that binds a buffer it writes twice in one pass stage is a usage conflict" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const fragment_resources = [_]abi.WgzResource{ ct.res(0, 0, .storage_buffer, 4), ct.res(0, 1, .read_only_storage_buffer, 4) };
    const entries = [_]abi.WgzEntryPoint{ tri_entries[0], stage("fs", fragment_stage, &fragment_resources, &varying, &color_out) };
    const mod = moduleOf(&rig, &entries);
    const bgl = ct.bglOf(&rig, &.{ ct.bglEntry(0, fragment_stage, c.WGPUBufferBindingType_Storage), ct.bglEntry(1, fragment_stage, c.WGPUBufferBindingType_ReadOnlyStorage) });
    const pl = ct.plOf(&rig, &.{bgl});
    var d: Desc = undefined;
    d.init(mod, pl);
    const pipe = pipelineOf(&rig, &d);
    const buf = rig.buffer(ct.storage_usage, 64);
    const other = rig.buffer(ct.storage_usage, 64);
    const same = ct.groupOf(&rig, bgl, &.{ ct.bufEntry(0, buf, 0, whole), ct.bufEntry(1, buf, 0, whole) });
    const apart = ct.groupOf(&rig, bgl, &.{ ct.bufEntry(0, buf, 0, whole), ct.bufEntry(1, other, 0, whole) });
    const vb = rig.buffer(vertex_usage, 64);
    const tex = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const view = tt.viewOf(tex);
    for ([_]c.WGPUBindGroup{ same, apart }, 0..) |group, n| {
        const enc = rig.encoder();
        const pass = beginOn(enc, view, c.WGPULoadOp_Clear);
        port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
        port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vb, 0, whole);
        port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
        endPass(pass);
        if (n == 0) try expectFinishError(&rig, enc, "writes a buffer that binding 1 of group 0 also binds") else try t.expectEqualStrings("", finishError(&rig, enc));
    }
    // a fragment storage write is a write for the barriers
    const enc = rig.encoder();
    const pass = beginOn(enc, view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, apart, 0, null);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vb, 0, whole);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    port.wgpuTextureViewRelease(view);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(vb);
    port.wgpuBindGroupRelease(apart);
    port.wgpuBindGroupRelease(same);
    port.wgpuBufferRelease(other);
    port.wgpuBufferRelease(buf);
    port.wgpuRenderPipelineRelease(pipe);
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a destroyed vertex or index buffer, or one mapped, makes the submit an error and nothing runs" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    var enc = rig.encoder();
    var pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    port.wgpuBufferDestroy(s.vertices);
    try t.expect(!tt.submit(&rig, enc));
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "a command uses a buffer, but") != null);
    try t.expectEqual(@as(u32, 0), gpu.log.draws);

    enc = rig.encoder();
    pass = beginOn(enc, s.view, c.WGPULoadOp_Clear);
    port.wgpuRenderPassEncoderSetIndexBuffer(pass, s.indices, c.WGPUIndexFormat_Uint16, 0, whole);
    endPass(pass);
    port.wgpuBufferDestroy(s.indices);
    try t.expect(!tt.submit(&rig, enc));
    s.deinit();
    try rig.deinit();
}

// ---------------------------------------------------------------- failures

/// Everything slice c2 does, once; every call may fail and nothing may leak or crash.
pub fn scenario(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var config = cfg;
    config.devices = &.{bt.discrete()};
    fake.reset(config);
    const inst = try instance_mod.Instance.create(parent, false, fake.source(), .{});
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    inst.processEvents();
    if (ar.status != c.WGPURequestAdapterStatus_Success) return;
    const adapter = ar.adapterPtr();
    defer object.release(adapter);
    var dr: dt.DeviceResult = .{};
    const desc = dr.descriptor(process);
    _ = adapter.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    if (dr.status != c.WGPURequestDeviceStatus_Success) return;
    const device = dr.devicePtr();
    defer device.releasePublic();
    const dev = object.handleOf(c.WGPUDevice, device);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);

    var src: ct.Source = undefined;
    src.init(&ct.plain_words, &tri_entries);
    const mod = port.wgpuDeviceCreateShaderModule(dev, &src.desc) orelse return;
    defer port.wgpuShaderModuleRelease(mod);
    var d: Desc = undefined;
    d.init(mod, null);
    const pipe = port.wgpuDeviceCreateRenderPipeline(dev, &d.desc) orelse return;
    defer port.wgpuRenderPipelineRelease(pipe);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0) orelse return;
    defer port.wgpuBindGroupLayoutRelease(bgl);
    const ub_d: c.WGPUBufferDescriptor = .{ .usage = ct.uniform_usage, .size = 16 };
    const ub = port.wgpuDeviceCreateBuffer(dev, &ub_d) orelse return;
    defer port.wgpuBufferRelease(ub);
    const vb_d: c.WGPUBufferDescriptor = .{ .usage = vertex_usage, .size = 64 };
    const vb = port.wgpuDeviceCreateBuffer(dev, &vb_d) orelse return;
    defer port.wgpuBufferRelease(vb);
    const ib_d: c.WGPUBufferDescriptor = .{ .usage = index_usage, .size = 16 };
    const ib = port.wgpuDeviceCreateBuffer(dev, &ib_d) orelse return;
    defer port.wgpuBufferRelease(ib);
    const entries = [_]c.WGPUBindGroupEntry{ct.bufEntry(0, ub, 0, whole)};
    const g_desc: c.WGPUBindGroupDescriptor = .{ .layout = bgl, .entryCount = 1, .entries = &entries };
    const group = port.wgpuDeviceCreateBindGroup(dev, &g_desc) orelse return;
    defer port.wgpuBindGroupRelease(group);
    const sampler_d: c.WGPUSamplerDescriptor = .{ .lodMaxClamp = 32, .maxAnisotropy = 1 };
    if (port.wgpuDeviceCreateSampler(dev, &sampler_d)) |smp| port.wgpuSamplerRelease(smp);
    const tex_d = tt.desc2d(8, 4, tt.rgba8, attachment);
    const tex = port.wgpuDeviceCreateTexture(dev, &tex_d) orelse return;
    defer port.wgpuTextureRelease(tex);
    const view = port.wgpuTextureCreateView(tex, null) orelse return;
    defer port.wgpuTextureViewRelease(view);

    port.wgpuQueueWriteBuffer(queue, vb, 0, "abcdefgh", 8);
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return;
    defer port.wgpuCommandEncoderRelease(enc);
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const pass_d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    if (port.wgpuCommandEncoderBeginRenderPass(enc, &pass_d)) |pass| {
        port.wgpuRenderPassEncoderPushDebugGroup(pass, .{ .data = "scenario", .length = 8 });
        port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
        port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
        port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vb, 0, whole);
        port.wgpuRenderPassEncoderSetIndexBuffer(pass, ib, c.WGPUIndexFormat_Uint16, 0, whole);
        port.wgpuRenderPassEncoderSetViewport(pass, 0, 0, 4, 4, 0, 1);
        port.wgpuRenderPassEncoderSetScissorRect(pass, 0, 0, 4, 4);
        port.wgpuRenderPassEncoderSetStencilReference(pass, 1);
        port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
        port.wgpuRenderPassEncoderDrawIndexed(pass, 3, 1, 0, 0, 0);
        port.wgpuRenderPassEncoderPopDebugGroup(pass);
        port.wgpuRenderPassEncoderEnd(pass);
        port.wgpuRenderPassEncoderRelease(pass);
    }
    if (port.wgpuCommandEncoderFinish(enc, null)) |cb| {
        defer port.wgpuCommandBufferRelease(cb);
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    }
    _ = port.wgpuDevicePoll(dev, 1, null);
    inst.processEvents();
}

test "a Vulkan failure at any call of the render paths ends cleanly and leaks nothing, whatever the call returns" {
    for ([_]vc.VkResult{ vc.VK_ERROR_OUT_OF_DEVICE_MEMORY, vc.VK_ERROR_DEVICE_LOST }) |result| {
        var k: u32 = 0;
        while (true) : (k += 1) {
            try scenario(std.heap.page_allocator, .{ .fail_at = k, .fail_result = result });
            try bt.expectNothingLive();
            if (!fake.seen.failed_a_call) break;
            try t.expect(k < 400);
        }
        try t.expect(k > 20);
    }
}

test "a host allocation failure at any point of the render paths ends cleanly and leaks nothing" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: bt.FailOnce = .{ .backing = t.allocator, .fail_at = k };
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 3000);
    }
    try t.expect(k > 40);
}

test "once the host is out of memory for good, the render paths still end cleanly" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try bt.expectNothingLive();
        if (!failing.has_induced_failure) break;
        try t.expect(k < 3000);
    }
    try t.expect(k > 20);
}

test "a failDriver creation fault makes a render pipeline or a sampler invalid with an out-of-memory error, and the next one works" {
    fault.reset();
    defer fault.reset();
    var rig: Rig = undefined;
    try rig.init(.{});
    const mod = moduleOf(&rig, &tri_entries);
    const bgl = ct.bglOf(&rig, &.{ct.bglEntry(0, fragment_stage, c.WGPUBufferBindingType_Uniform)});
    const pl = ct.plOf(&rig, &.{bgl});
    var d: Desc = undefined;
    d.init(mod, pl);
    const sampler_d: c.WGPUSamplerDescriptor = .{ .lodMaxClamp = 32, .maxAnisotropy = 1 };
    for ([_]bool{ true, false }) |armed| {
        for ([_]bool{ true, false }) |sampler| {
            fault.reset();
            const before = rig.errorCount();
            if (armed) fault.failDriver(.create_object, 0);
            if (sampler) {
                const smp = port.wgpuDeviceCreateSampler(rig.dev, &sampler_d);
                try t.expectEqual(armed, object.cast(@import("../sampler.zig").Sampler, smp, "test").object.state() == .invalid);
                port.wgpuSamplerRelease(smp);
            } else {
                const p = pipelineOf(&rig, &d);
                try t.expectEqual(armed, object.cast(render_pipeline.RenderPipeline, p, "test").object.state() == .invalid);
                port.wgpuRenderPipelineRelease(p);
            }
            try t.expectEqual(armed, fault.driverInjected());
            try t.expectEqual(before + @intFromBool(armed), rig.errorCount());
        }
    }
    // an auto layout makes a bind group layout and a pipeline layout before the pipeline: each of the three may fail
    d.init(mod, null);
    for (0..3) |n| {
        fault.reset();
        const before = rig.errorCount();
        fault.failDriver(.create_object, n);
        port.wgpuRenderPipelineRelease(pipelineOf(&rig, &d));
        try t.expect(fault.driverInjected());
        try t.expectEqual(before + 1, rig.errorCount());
    }
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a lost device makes the render objects invalid without a word" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const s = Scene.init(&rig);
    fault.reset();
    defer fault.reset();
    fault.failDriver(.queue_submit, 0);
    const enc = rig.encoder();
    const pass = s.begin(enc);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    endPass(pass);
    _ = tt.submit(&rig, enc);
    try t.expect(rig.device.isLost());
    const errors_before = rig.errorCount();
    var d: Desc = undefined;
    d.init(s.mod, null);
    port.wgpuRenderPipelineRelease(pipelineOf(&rig, &d));
    const smp_d: c.WGPUSamplerDescriptor = .{ .lodMaxClamp = 32, .maxAnisotropy = 1 };
    port.wgpuSamplerRelease(port.wgpuDeviceCreateSampler(rig.dev, &smp_d));
    try t.expectEqual(errors_before, rig.errorCount());
    s.deinit();
    try rig.deinit();
}

test "a sampler is a Vulkan sampler of its descriptor, with anisotropy clamped to what the device has" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d: c.WGPUSamplerDescriptor = .{
        .addressModeU = c.WGPUAddressMode_Repeat,
        .addressModeV = c.WGPUAddressMode_MirrorRepeat,
        .magFilter = c.WGPUFilterMode_Linear,
        .minFilter = c.WGPUFilterMode_Linear,
        .mipmapFilter = c.WGPUMipmapFilterMode_Linear,
        .lodMinClamp = 1,
        .lodMaxClamp = 5,
        .compare = c.WGPUCompareFunction_LessEqual,
        .maxAnisotropy = 4,
    };
    const smp = port.wgpuDeviceCreateSampler(rig.dev, &d);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const info = fake.seen.last_sampler;
    try t.expectEqual(@as(vc.VkSamplerAddressMode, vc.VK_SAMPLER_ADDRESS_MODE_REPEAT), info.addressModeU);
    try t.expectEqual(@as(vc.VkSamplerAddressMode, vc.VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT), info.addressModeV);
    try t.expectEqual(@as(vc.VkSamplerAddressMode, vc.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE), info.addressModeW);
    try t.expectEqual(@as(vc.VkFilter, vc.VK_FILTER_LINEAR), info.magFilter);
    try t.expectEqual(@as(vc.VkSamplerMipmapMode, vc.VK_SAMPLER_MIPMAP_MODE_LINEAR), info.mipmapMode);
    try t.expectEqual(@as(f32, 1), info.minLod);
    try t.expectEqual(@as(f32, 5), info.maxLod);
    try t.expect(info.compareEnable != 0);
    try t.expectEqual(@as(vc.VkCompareOp, vc.VK_COMPARE_OP_LESS_OR_EQUAL), info.compareOp);
    try t.expect(info.anisotropyEnable != 0);
    try t.expectEqual(@as(f32, 4), info.maxAnisotropy);
    port.wgpuSamplerRelease(smp);
    d.addressModeU = 0x77;
    const bad = port.wgpuDeviceCreateSampler(rig.dev, &d);
    try t.expectEqualStrings("In wgpuDeviceCreateSampler: an address mode names no mode", rig.lastError());
    port.wgpuSamplerRelease(bad);
    try rig.deinit();

    var no_aniso = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    no_aniso.desc.features.sampler_anisotropy = false;
    try rig.init(.{ .devices = &.{no_aniso} });
    d.addressModeU = c.WGPUAddressMode_Repeat;
    port.wgpuSamplerRelease(port.wgpuDeviceCreateSampler(rig.dev, &d));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expect(fake.seen.last_sampler.anisotropyEnable == 0);
    try rig.deinit();
}
