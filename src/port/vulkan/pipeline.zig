//! Vulkan's half of compute and render pipelines (`docs/design/d3d12-backend.md`, "Core and backends"): the `VkPipeline` of a
//! valid compute stage, and of a render pipeline's neutral description (`render_pipeline.Source`) with the Vulkan values of its
//! vertex formats, blending, depth-stencil state, topology and cull mode, and dynamic viewport, scissor and stencil reference.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const render_pipeline = @import("../render_pipeline.zig");
const vk_device = @import("device.zig");
const vk_format = @import("format.zig");
const vk_render_pass = @import("render_pass.zig");

const vc = vk.c;
const Device = vk_device.Device;

/// A `VkPipeline`, compute or graphics.
pub const Pipeline = struct {
    handle: vc.VkPipeline,
};

/// The compute pipeline of entry point `entry` of `module` over `layout`.
pub fn createComputePipeline(dev: *Device, module: *const hal.ShaderModule, entry: [:0]const u8, layout: *const hal.PipelineLayout) hal.Error!Pipeline {
    const info: vc.VkComputePipelineCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .stage = .{
            .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = vc.VK_SHADER_STAGE_COMPUTE_BIT,
            .module = module.vulkan.handle,
            .pName = entry.ptr,
        },
        .layout = layout.vulkan.handle,
        .basePipelineIndex = -1,
    };
    var handle: vc.VkPipeline = null;
    try vk.call(dev.fns.vkCreateComputePipelines, .{ dev.handle, dev.pipeline_cache, 1, &info, null, &handle });
    return .{ .handle = handle };
}

/// Destroys a pipeline.
pub fn destroyPipeline(dev: *Device, p: Pipeline) void {
    dev.fns.vkDestroyPipeline.?(dev.handle, p.handle, null);
}

/// The Vulkan format of a vertex format (`render_pipeline.vertexFormat` knows it).
pub fn vertexFormat(f: c.WGPUVertexFormat) vc.VkFormat {
    return switch (f) {
        c.WGPUVertexFormat_Uint8 => vc.VK_FORMAT_R8_UINT,
        c.WGPUVertexFormat_Uint8x2 => vc.VK_FORMAT_R8G8_UINT,
        c.WGPUVertexFormat_Uint8x4 => vc.VK_FORMAT_R8G8B8A8_UINT,
        c.WGPUVertexFormat_Sint8 => vc.VK_FORMAT_R8_SINT,
        c.WGPUVertexFormat_Sint8x2 => vc.VK_FORMAT_R8G8_SINT,
        c.WGPUVertexFormat_Sint8x4 => vc.VK_FORMAT_R8G8B8A8_SINT,
        c.WGPUVertexFormat_Unorm8 => vc.VK_FORMAT_R8_UNORM,
        c.WGPUVertexFormat_Unorm8x2 => vc.VK_FORMAT_R8G8_UNORM,
        c.WGPUVertexFormat_Unorm8x4 => vc.VK_FORMAT_R8G8B8A8_UNORM,
        c.WGPUVertexFormat_Snorm8 => vc.VK_FORMAT_R8_SNORM,
        c.WGPUVertexFormat_Snorm8x2 => vc.VK_FORMAT_R8G8_SNORM,
        c.WGPUVertexFormat_Snorm8x4 => vc.VK_FORMAT_R8G8B8A8_SNORM,
        c.WGPUVertexFormat_Uint16 => vc.VK_FORMAT_R16_UINT,
        c.WGPUVertexFormat_Uint16x2 => vc.VK_FORMAT_R16G16_UINT,
        c.WGPUVertexFormat_Uint16x4 => vc.VK_FORMAT_R16G16B16A16_UINT,
        c.WGPUVertexFormat_Sint16 => vc.VK_FORMAT_R16_SINT,
        c.WGPUVertexFormat_Sint16x2 => vc.VK_FORMAT_R16G16_SINT,
        c.WGPUVertexFormat_Sint16x4 => vc.VK_FORMAT_R16G16B16A16_SINT,
        c.WGPUVertexFormat_Unorm16 => vc.VK_FORMAT_R16_UNORM,
        c.WGPUVertexFormat_Unorm16x2 => vc.VK_FORMAT_R16G16_UNORM,
        c.WGPUVertexFormat_Unorm16x4 => vc.VK_FORMAT_R16G16B16A16_UNORM,
        c.WGPUVertexFormat_Snorm16 => vc.VK_FORMAT_R16_SNORM,
        c.WGPUVertexFormat_Snorm16x2 => vc.VK_FORMAT_R16G16_SNORM,
        c.WGPUVertexFormat_Snorm16x4 => vc.VK_FORMAT_R16G16B16A16_SNORM,
        c.WGPUVertexFormat_Float16 => vc.VK_FORMAT_R16_SFLOAT,
        c.WGPUVertexFormat_Float16x2 => vc.VK_FORMAT_R16G16_SFLOAT,
        c.WGPUVertexFormat_Float16x4 => vc.VK_FORMAT_R16G16B16A16_SFLOAT,
        c.WGPUVertexFormat_Float32 => vc.VK_FORMAT_R32_SFLOAT,
        c.WGPUVertexFormat_Float32x2 => vc.VK_FORMAT_R32G32_SFLOAT,
        c.WGPUVertexFormat_Float32x3 => vc.VK_FORMAT_R32G32B32_SFLOAT,
        c.WGPUVertexFormat_Float32x4 => vc.VK_FORMAT_R32G32B32A32_SFLOAT,
        c.WGPUVertexFormat_Uint32 => vc.VK_FORMAT_R32_UINT,
        c.WGPUVertexFormat_Uint32x2 => vc.VK_FORMAT_R32G32_UINT,
        c.WGPUVertexFormat_Uint32x3 => vc.VK_FORMAT_R32G32B32_UINT,
        c.WGPUVertexFormat_Uint32x4 => vc.VK_FORMAT_R32G32B32A32_UINT,
        c.WGPUVertexFormat_Sint32 => vc.VK_FORMAT_R32_SINT,
        c.WGPUVertexFormat_Sint32x2 => vc.VK_FORMAT_R32G32_SINT,
        c.WGPUVertexFormat_Sint32x3 => vc.VK_FORMAT_R32G32B32_SINT,
        c.WGPUVertexFormat_Sint32x4 => vc.VK_FORMAT_R32G32B32A32_SINT,
        c.WGPUVertexFormat_Unorm10_10_10_2 => vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32,
        c.WGPUVertexFormat_Unorm8x4BGRA => vc.VK_FORMAT_B8G8R8A8_UNORM,
        else => vc.VK_FORMAT_UNDEFINED,
    };
}

/// The Vulkan blend factor of `f`, or null for a value that names none. The dual-source factors read the fragment shader's second
/// source (`@blend_src(1)`).
pub fn blendFactor(f: c.WGPUBlendFactor) ?vc.VkBlendFactor {
    return switch (f) {
        c.WGPUBlendFactor_Zero => vc.VK_BLEND_FACTOR_ZERO,
        c.WGPUBlendFactor_One => vc.VK_BLEND_FACTOR_ONE,
        c.WGPUBlendFactor_Src => vc.VK_BLEND_FACTOR_SRC_COLOR,
        c.WGPUBlendFactor_OneMinusSrc => vc.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,
        c.WGPUBlendFactor_SrcAlpha => vc.VK_BLEND_FACTOR_SRC_ALPHA,
        c.WGPUBlendFactor_OneMinusSrcAlpha => vc.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,
        c.WGPUBlendFactor_Dst => vc.VK_BLEND_FACTOR_DST_COLOR,
        c.WGPUBlendFactor_OneMinusDst => vc.VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR,
        c.WGPUBlendFactor_DstAlpha => vc.VK_BLEND_FACTOR_DST_ALPHA,
        c.WGPUBlendFactor_OneMinusDstAlpha => vc.VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA,
        c.WGPUBlendFactor_SrcAlphaSaturated => vc.VK_BLEND_FACTOR_SRC_ALPHA_SATURATE,
        c.WGPUBlendFactor_Constant => vc.VK_BLEND_FACTOR_CONSTANT_COLOR,
        c.WGPUBlendFactor_OneMinusConstant => vc.VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_COLOR,
        c.WGPUBlendFactor_Src1 => vc.VK_BLEND_FACTOR_SRC1_COLOR,
        c.WGPUBlendFactor_OneMinusSrc1 => vc.VK_BLEND_FACTOR_ONE_MINUS_SRC1_COLOR,
        c.WGPUBlendFactor_Src1Alpha => vc.VK_BLEND_FACTOR_SRC1_ALPHA,
        c.WGPUBlendFactor_OneMinusSrc1Alpha => vc.VK_BLEND_FACTOR_ONE_MINUS_SRC1_ALPHA,
        else => null,
    };
}

/// The Vulkan blend operation of `op`, or null for a value that names none.
pub fn blendOp(op: c.WGPUBlendOperation) ?vc.VkBlendOp {
    return switch (op) {
        c.WGPUBlendOperation_Add => vc.VK_BLEND_OP_ADD,
        c.WGPUBlendOperation_Subtract => vc.VK_BLEND_OP_SUBTRACT,
        c.WGPUBlendOperation_ReverseSubtract => vc.VK_BLEND_OP_REVERSE_SUBTRACT,
        c.WGPUBlendOperation_Min => vc.VK_BLEND_OP_MIN,
        c.WGPUBlendOperation_Max => vc.VK_BLEND_OP_MAX,
        else => null,
    };
}

/// The Vulkan compare operation of `f` (`Undefined` is `Always`), or null for a value that names none.
pub fn compareOp(f: c.WGPUCompareFunction) ?vc.VkCompareOp {
    return switch (f) {
        c.WGPUCompareFunction_Never => vc.VK_COMPARE_OP_NEVER,
        c.WGPUCompareFunction_Less => vc.VK_COMPARE_OP_LESS,
        c.WGPUCompareFunction_Equal => vc.VK_COMPARE_OP_EQUAL,
        c.WGPUCompareFunction_LessEqual => vc.VK_COMPARE_OP_LESS_OR_EQUAL,
        c.WGPUCompareFunction_Greater => vc.VK_COMPARE_OP_GREATER,
        c.WGPUCompareFunction_NotEqual => vc.VK_COMPARE_OP_NOT_EQUAL,
        c.WGPUCompareFunction_GreaterEqual => vc.VK_COMPARE_OP_GREATER_OR_EQUAL,
        c.WGPUCompareFunction_Always, c.WGPUCompareFunction_Undefined => vc.VK_COMPARE_OP_ALWAYS,
        else => null,
    };
}

/// The Vulkan stencil operation of `op` (`Undefined` is `Keep`), or null for a value that names none.
pub fn stencilOp(op: c.WGPUStencilOperation) ?vc.VkStencilOp {
    return switch (op) {
        c.WGPUStencilOperation_Keep, c.WGPUStencilOperation_Undefined => vc.VK_STENCIL_OP_KEEP,
        c.WGPUStencilOperation_Zero => vc.VK_STENCIL_OP_ZERO,
        c.WGPUStencilOperation_Replace => vc.VK_STENCIL_OP_REPLACE,
        c.WGPUStencilOperation_Invert => vc.VK_STENCIL_OP_INVERT,
        c.WGPUStencilOperation_IncrementClamp => vc.VK_STENCIL_OP_INCREMENT_AND_CLAMP,
        c.WGPUStencilOperation_DecrementClamp => vc.VK_STENCIL_OP_DECREMENT_AND_CLAMP,
        c.WGPUStencilOperation_IncrementWrap => vc.VK_STENCIL_OP_INCREMENT_AND_WRAP,
        c.WGPUStencilOperation_DecrementWrap => vc.VK_STENCIL_OP_DECREMENT_AND_WRAP,
        else => null,
    };
}

/// The Vulkan topology of `t` (`Undefined` is a triangle list), or null for a value that names none.
pub fn topology(t: c.WGPUPrimitiveTopology) ?vc.VkPrimitiveTopology {
    return switch (t) {
        c.WGPUPrimitiveTopology_Undefined, c.WGPUPrimitiveTopology_TriangleList => vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST,
        c.WGPUPrimitiveTopology_PointList => vc.VK_PRIMITIVE_TOPOLOGY_POINT_LIST,
        c.WGPUPrimitiveTopology_LineList => vc.VK_PRIMITIVE_TOPOLOGY_LINE_LIST,
        c.WGPUPrimitiveTopology_LineStrip => vc.VK_PRIMITIVE_TOPOLOGY_LINE_STRIP,
        c.WGPUPrimitiveTopology_TriangleStrip => vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP,
        else => null,
    };
}

/// The Vulkan cull mode of a valid `WGPUCullMode` (`Undefined` is none).
pub fn cullMode(m: c.WGPUCullMode) vc.VkCullModeFlags {
    return switch (m) {
        c.WGPUCullMode_Front => vc.VK_CULL_MODE_FRONT_BIT,
        c.WGPUCullMode_Back => vc.VK_CULL_MODE_BACK_BIT,
        else => vc.VK_CULL_MODE_NONE,
    };
}

/// The Vulkan index type of an index format.
pub fn indexType(f: render_pipeline.IndexFormat) vc.VkIndexType {
    return if (f == .uint16) vc.VK_INDEX_TYPE_UINT16 else vc.VK_INDEX_TYPE_UINT32;
}

/// The Vulkan stencil state of a face (the reference is dynamic, so 0 here).
fn stencilFace(f: c.WGPUStencilFaceState, read_mask: u32, write_mask: u32) vc.VkStencilOpState {
    return .{
        .failOp = stencilOp(f.failOp).?,
        .passOp = stencilOp(f.passOp).?,
        .depthFailOp = stencilOp(f.depthFailOp).?,
        .compareOp = compareOp(f.compare).?,
        .compareMask = read_mask,
        .writeMask = write_mask,
        .reference = 0,
    };
}

/// The Vulkan depth-stencil state of `ds` (valid): an aspect is tested when the format has it.
pub fn depthStencilInfo(ds: *const c.WGPUDepthStencilState, spec: *const format.Spec) vc.VkPipelineDepthStencilStateCreateInfo {
    return .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
        .depthTestEnable = @intFromBool(spec.aspects.depth),
        .depthWriteEnable = @intFromBool(spec.aspects.depth and ds.depthWriteEnabled == c.WGPUOptionalBool_True),
        .depthCompareOp = if (spec.aspects.depth) compareOp(ds.depthCompare).? else vc.VK_COMPARE_OP_ALWAYS,
        .stencilTestEnable = @intFromBool(spec.aspects.stencil),
        .front = stencilFace(ds.stencilFront, ds.stencilReadMask, ds.stencilWriteMask),
        .back = stencilFace(ds.stencilBack, ds.stencilReadMask, ds.stencilWriteMask),
    };
}

/// The graphics pipeline of `src` (valid), with the viewport, scissor and stencil reference dynamic. Its arrays are allocated from
/// the device's allocator for the call.
pub fn createRenderPipeline(dev: *Device, src: *const render_pipeline.Source) (hal.Error || error{OutOfMemory})!Pipeline {
    var arena: std.heap.ArenaAllocator = .init(dev.gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var shader_stages: [2]vc.VkPipelineShaderStageCreateInfo = undefined;
    shader_stages[0] = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = vc.VK_SHADER_STAGE_VERTEX_BIT, .module = src.vs_module.vulkan.handle, .pName = src.vs.name.ptr };
    var stage_count: u32 = 1;
    if (src.fs_module) |m| {
        shader_stages[1] = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = vc.VK_SHADER_STAGE_FRAGMENT_BIT, .module = m.vulkan.handle, .pName = src.fs.name.ptr };
        stage_count = 2;
    }

    var attribute_count: usize = 0;
    for (src.buffers) |b| attribute_count += b.attributeCount;
    const bindings = try a.alloc(vc.VkVertexInputBindingDescription, src.buffers.len);
    const attributes = try a.alloc(vc.VkVertexInputAttributeDescription, attribute_count);
    var at: usize = 0;
    for (src.buffers, bindings, 0..) |b, *binding, slot| {
        binding.* = .{ .binding = @intCast(slot), .stride = @intCast(b.arrayStride), .inputRate = if (b.stepMode == c.WGPUVertexStepMode_Instance) vc.VK_VERTEX_INPUT_RATE_INSTANCE else vc.VK_VERTEX_INPUT_RATE_VERTEX };
        for (render_pipeline.attributesOf(b)) |attr| {
            attributes[at] = .{ .location = attr.shaderLocation, .binding = @intCast(slot), .format = vertexFormat(attr.format), .offset = @intCast(attr.offset) };
            at += 1;
        }
    }
    const vertex_input: vc.VkPipelineVertexInputStateCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .vertexBindingDescriptionCount = @intCast(bindings.len),
        .pVertexBindingDescriptions = bindings.ptr,
        .vertexAttributeDescriptionCount = @intCast(attributes.len),
        .pVertexAttributeDescriptions = attributes.ptr,
    };
    const assembly: vc.VkPipelineInputAssemblyStateCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .topology = topology(src.topology).?,
        .primitiveRestartEnable = @intFromBool(src.restart),
    };
    const viewport: vc.VkPipelineViewportStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO, .viewportCount = 1, .scissorCount = 1 };
    var raster: vc.VkPipelineRasterizationStateCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .polygonMode = vc.VK_POLYGON_MODE_FILL,
        .cullMode = cullMode(src.cull),
        .frontFace = if (src.front_cw) vc.VK_FRONT_FACE_CLOCKWISE else vc.VK_FRONT_FACE_COUNTER_CLOCKWISE,
        .lineWidth = 1,
        // Unclipped depth (`depth_clip_control`): with the clamp on and no `VK_EXT_depth_clip_enable` state, Vulkan does not
        // clip against the depth planes and clamps each fragment's depth into the viewport's range, which is WebGPU's meaning.
        .depthClampEnable = @intFromBool(src.unclipped_depth),
    };
    if (src.depth_stencil) |ds| {
        raster.depthBiasEnable = @intFromBool(ds.*.depthBias != 0 or ds.*.depthBiasSlopeScale != 0 or ds.*.depthBiasClamp != 0);
        raster.depthBiasConstantFactor = @floatFromInt(ds.*.depthBias);
        raster.depthBiasClamp = ds.*.depthBiasClamp;
        raster.depthBiasSlopeFactor = ds.*.depthBiasSlopeScale;
    }
    const sample_mask: vc.VkSampleMask = src.sample_mask;
    const multisample: vc.VkPipelineMultisampleStateCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .rasterizationSamples = if (src.samples == 4) vc.VK_SAMPLE_COUNT_4_BIT else vc.VK_SAMPLE_COUNT_1_BIT,
        .pSampleMask = &sample_mask,
        .alphaToCoverageEnable = @intFromBool(src.alpha_to_coverage),
    };

    const color_formats = try a.alloc(vc.VkFormat, src.targets.len);
    const attachments = try a.alloc(vc.VkPipelineColorBlendAttachmentState, src.targets.len);
    for (src.targets, color_formats, attachments) |t, *f, *att| {
        f.* = vk_format.vkFormat(format.resolve(t.format, src.formats).?);
        att.* = .{ .colorWriteMask = @intCast(t.writeMask) };
        if (t.blend) |blend| {
            const color = render_pipeline.blendComponent(blend.*.color);
            const alpha = render_pipeline.blendComponent(blend.*.alpha);
            att.blendEnable = vc.VK_TRUE;
            att.srcColorBlendFactor = blendFactor(color.srcFactor).?;
            att.dstColorBlendFactor = blendFactor(color.dstFactor).?;
            att.colorBlendOp = blendOp(color.operation).?;
            att.srcAlphaBlendFactor = blendFactor(alpha.srcFactor).?;
            att.dstAlphaBlendFactor = blendFactor(alpha.dstFactor).?;
            att.alphaBlendOp = blendOp(alpha.operation).?;
        }
    }
    const blend_state: vc.VkPipelineColorBlendStateCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .attachmentCount = @intCast(attachments.len),
        .pAttachments = attachments.ptr,
    };
    const dynamic = [_]vc.VkDynamicState{ vc.VK_DYNAMIC_STATE_VIEWPORT, vc.VK_DYNAMIC_STATE_SCISSOR, vc.VK_DYNAMIC_STATE_STENCIL_REFERENCE };
    const dynamic_state: vc.VkPipelineDynamicStateCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .dynamicStateCount = dynamic.len,
        .pDynamicStates = &dynamic,
    };
    var rendering: vc.VkPipelineRenderingCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
        .colorAttachmentCount = @intCast(color_formats.len),
        .pColorAttachmentFormats = color_formats.ptr,
    };
    var depth_info: vc.VkPipelineDepthStencilStateCreateInfo = undefined;
    var depth_format: vc.VkFormat = 0;
    if (src.depth_stencil) |ds| {
        const r = src.depth_resolved.?;
        depth_info = depthStencilInfo(ds, r.spec);
        depth_format = vk_format.vkFormat(r);
        if (r.spec.aspects.depth) rendering.depthAttachmentFormat = depth_format;
        if (r.spec.aspects.stencil) rendering.stencilAttachmentFormat = depth_format;
    }
    // The 1.1 path makes the pipeline against a render pass compatible with every pass it can draw in.
    const pass: vc.VkRenderPass = if (dev.fallback) try dev.passes.renderPass(dev.gpa, &dev.fns, dev.handle, &vk_render_pass.compatibleKey(color_formats, depth_format, src.samples)) else null;
    const info: vc.VkGraphicsPipelineCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .pNext = if (pass == null) &rendering else null,
        .renderPass = pass,
        .stageCount = stage_count,
        .pStages = &shader_stages,
        .pVertexInputState = &vertex_input,
        .pInputAssemblyState = &assembly,
        .pViewportState = &viewport,
        .pRasterizationState = &raster,
        .pMultisampleState = &multisample,
        .pDepthStencilState = if (src.depth_stencil != null) &depth_info else null,
        .pColorBlendState = &blend_state,
        .pDynamicState = &dynamic_state,
        .layout = src.layout.vulkan.handle,
        .basePipelineIndex = -1,
    };
    var handle: vc.VkPipeline = null;
    try vk.call(dev.fns.vkCreateGraphicsPipelines, .{ dev.handle, dev.pipeline_cache, 1, &info, null, &handle });
    return .{ .handle = handle };
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "every vertex format the port knows has a Vulkan format" {
    const all = [_]c.WGPUVertexFormat{
        c.WGPUVertexFormat_Uint8,        c.WGPUVertexFormat_Uint8x2,   c.WGPUVertexFormat_Uint8x4,   c.WGPUVertexFormat_Sint8,
        c.WGPUVertexFormat_Sint8x2,      c.WGPUVertexFormat_Sint8x4,   c.WGPUVertexFormat_Unorm8,    c.WGPUVertexFormat_Unorm8x2,
        c.WGPUVertexFormat_Unorm8x4,     c.WGPUVertexFormat_Snorm8,    c.WGPUVertexFormat_Snorm8x2,  c.WGPUVertexFormat_Snorm8x4,
        c.WGPUVertexFormat_Uint16,       c.WGPUVertexFormat_Uint16x2,  c.WGPUVertexFormat_Uint16x4,  c.WGPUVertexFormat_Sint16,
        c.WGPUVertexFormat_Sint16x2,     c.WGPUVertexFormat_Sint16x4,  c.WGPUVertexFormat_Unorm16,   c.WGPUVertexFormat_Unorm16x2,
        c.WGPUVertexFormat_Unorm16x4,    c.WGPUVertexFormat_Snorm16,   c.WGPUVertexFormat_Snorm16x2, c.WGPUVertexFormat_Snorm16x4,
        c.WGPUVertexFormat_Float16,      c.WGPUVertexFormat_Float16x2, c.WGPUVertexFormat_Float16x4, c.WGPUVertexFormat_Float32,
        c.WGPUVertexFormat_Float32x2,    c.WGPUVertexFormat_Float32x3, c.WGPUVertexFormat_Float32x4, c.WGPUVertexFormat_Uint32,
        c.WGPUVertexFormat_Uint32x2,     c.WGPUVertexFormat_Uint32x3,  c.WGPUVertexFormat_Uint32x4,  c.WGPUVertexFormat_Sint32,
        c.WGPUVertexFormat_Sint32x2,     c.WGPUVertexFormat_Sint32x3,  c.WGPUVertexFormat_Sint32x4,  c.WGPUVertexFormat_Unorm10_10_10_2,
        c.WGPUVertexFormat_Unorm8x4BGRA,
    };
    for (all) |f| {
        try testing.expect(render_pipeline.vertexFormat(f) != null);
        try testing.expect(vertexFormat(f) != vc.VK_FORMAT_UNDEFINED);
    }
    try testing.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_R32G32_SFLOAT), vertexFormat(c.WGPUVertexFormat_Float32x2));
    try testing.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_B8G8R8A8_UNORM), vertexFormat(c.WGPUVertexFormat_Unorm8x4BGRA));
    try testing.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_UNDEFINED), vertexFormat(0x7777));
}

test "blend factors and operations map to Vulkan's" {
    try testing.expectEqual(@as(?vc.VkBlendFactor, vc.VK_BLEND_FACTOR_SRC_ALPHA), blendFactor(c.WGPUBlendFactor_SrcAlpha));
    try testing.expectEqual(@as(?vc.VkBlendFactor, vc.VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR), blendFactor(c.WGPUBlendFactor_OneMinusDst));
    try testing.expectEqual(@as(?vc.VkBlendFactor, vc.VK_BLEND_FACTOR_SRC_ALPHA_SATURATE), blendFactor(c.WGPUBlendFactor_SrcAlphaSaturated));
    try testing.expectEqual(@as(?vc.VkBlendFactor, vc.VK_BLEND_FACTOR_CONSTANT_COLOR), blendFactor(c.WGPUBlendFactor_Constant));
    const all = [_]struct { c.WGPUBlendFactor, vc.VkBlendFactor }{
        .{ c.WGPUBlendFactor_Zero, vc.VK_BLEND_FACTOR_ZERO },
        .{ c.WGPUBlendFactor_One, vc.VK_BLEND_FACTOR_ONE },
        .{ c.WGPUBlendFactor_Src, vc.VK_BLEND_FACTOR_SRC_COLOR },
        .{ c.WGPUBlendFactor_OneMinusSrc, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR },
        .{ c.WGPUBlendFactor_OneMinusSrcAlpha, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA },
        .{ c.WGPUBlendFactor_Dst, vc.VK_BLEND_FACTOR_DST_COLOR },
        .{ c.WGPUBlendFactor_DstAlpha, vc.VK_BLEND_FACTOR_DST_ALPHA },
        .{ c.WGPUBlendFactor_OneMinusDstAlpha, vc.VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA },
        .{ c.WGPUBlendFactor_OneMinusConstant, vc.VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_COLOR },
        .{ c.WGPUBlendFactor_Src1, vc.VK_BLEND_FACTOR_SRC1_COLOR },
        .{ c.WGPUBlendFactor_OneMinusSrc1, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC1_COLOR },
        .{ c.WGPUBlendFactor_Src1Alpha, vc.VK_BLEND_FACTOR_SRC1_ALPHA },
        .{ c.WGPUBlendFactor_OneMinusSrc1Alpha, vc.VK_BLEND_FACTOR_ONE_MINUS_SRC1_ALPHA },
    };
    for (all) |e| {
        try testing.expectEqual(@as(?vc.VkBlendFactor, e[1]), blendFactor(e[0]));
        try testing.expect(render_pipeline.knownBlendFactor(e[0]));
    }
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_SUBTRACT), blendOp(c.WGPUBlendOperation_Subtract));
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_MIN), blendOp(c.WGPUBlendOperation_Min));
    try testing.expect(blendFactor(c.WGPUBlendFactor_Undefined) == null);
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_REVERSE_SUBTRACT), blendOp(c.WGPUBlendOperation_ReverseSubtract));
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_MAX), blendOp(c.WGPUBlendOperation_Max));
    try testing.expect(blendOp(c.WGPUBlendOperation_Undefined) == null);
}

test "topologies, cull modes and index formats map to Vulkan's" {
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST), topology(c.WGPUPrimitiveTopology_Undefined));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP), topology(c.WGPUPrimitiveTopology_TriangleStrip));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_POINT_LIST), topology(c.WGPUPrimitiveTopology_PointList));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_LINE_LIST), topology(c.WGPUPrimitiveTopology_LineList));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_LINE_STRIP), topology(c.WGPUPrimitiveTopology_LineStrip));
    try testing.expect(topology(0x7777) == null);
    try testing.expectEqual(@as(vc.VkCullModeFlags, vc.VK_CULL_MODE_NONE), cullMode(c.WGPUCullMode_Undefined));
    try testing.expectEqual(@as(vc.VkCullModeFlags, vc.VK_CULL_MODE_NONE), cullMode(c.WGPUCullMode_None));
    try testing.expectEqual(@as(vc.VkCullModeFlags, vc.VK_CULL_MODE_FRONT_BIT), cullMode(c.WGPUCullMode_Front));
    try testing.expectEqual(@as(vc.VkCullModeFlags, vc.VK_CULL_MODE_BACK_BIT), cullMode(c.WGPUCullMode_Back));
    try testing.expectEqual(@as(vc.VkIndexType, vc.VK_INDEX_TYPE_UINT32), indexType(.uint32));
    try testing.expectEqual(@as(vc.VkIndexType, vc.VK_INDEX_TYPE_UINT16), indexType(.uint16));
}
