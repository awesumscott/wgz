//! Render pipelines (`docs/design/vulkan-backend.md`, "Shaders" and slice c2): dynamic-rendering pipelines whose viewport, scissor and
//! stencil reference are set while recording. The pure parts (the vertex format table, blend mapping, and the checks of vertex
//! inputs, color targets and the stage interface against the shaders' reflection) come first, with their tests; the object follows.
//!
//! A null color target needs a pass that has holes in it, and is refused with a message that says so.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const format = @import("format.zig");
const vk_format = @import("vulkan/format.zig");
const adapter_mod = @import("adapter.zig");
const layout_mod = @import("layout.zig");
const shader_mod = @import("shader.zig");
const pipeline_mod = @import("pipeline.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Device = device_mod.Device;
const ShaderModule = shader_mod.ShaderModule;
const PipelineLayout = layout_mod.PipelineLayout;
const BindGroupLayout = layout_mod.BindGroupLayout;

/// The most vertex buffer slots the port tracks (the device's `maxVertexBuffers` is clamped to it, as `maxBindGroups` is to 8).
pub const max_vertex_buffers = 16;

const op_name = "wgpuDeviceCreateRenderPipeline";

// ---------------------------------------------------------------- vertex formats

/// What a vertex format is to Vulkan and to the shader that reads it.
pub const VertexFormat = struct {
    vk_format: vc.VkFormat,
    /// Bytes one attribute takes.
    size: u32,
    /// What the shader sees: floats for float, unorm and snorm formats, else the integer type.
    scalar: abi.Scalar,
    components: u32,
};

fn vf(comptime name: c.WGPUVertexFormat, vkf: vc.VkFormat, size: u32, scalar: abi.Scalar, components: u32) struct { c.WGPUVertexFormat, VertexFormat } {
    return .{ name, .{ .vk_format = vkf, .size = size, .scalar = scalar, .components = components } };
}

const vertex_formats = [_]struct { c.WGPUVertexFormat, VertexFormat }{
    vf(c.WGPUVertexFormat_Uint8, vc.VK_FORMAT_R8_UINT, 1, .u32, 1),
    vf(c.WGPUVertexFormat_Uint8x2, vc.VK_FORMAT_R8G8_UINT, 2, .u32, 2),
    vf(c.WGPUVertexFormat_Uint8x4, vc.VK_FORMAT_R8G8B8A8_UINT, 4, .u32, 4),
    vf(c.WGPUVertexFormat_Sint8, vc.VK_FORMAT_R8_SINT, 1, .i32, 1),
    vf(c.WGPUVertexFormat_Sint8x2, vc.VK_FORMAT_R8G8_SINT, 2, .i32, 2),
    vf(c.WGPUVertexFormat_Sint8x4, vc.VK_FORMAT_R8G8B8A8_SINT, 4, .i32, 4),
    vf(c.WGPUVertexFormat_Unorm8, vc.VK_FORMAT_R8_UNORM, 1, .f32, 1),
    vf(c.WGPUVertexFormat_Unorm8x2, vc.VK_FORMAT_R8G8_UNORM, 2, .f32, 2),
    vf(c.WGPUVertexFormat_Unorm8x4, vc.VK_FORMAT_R8G8B8A8_UNORM, 4, .f32, 4),
    vf(c.WGPUVertexFormat_Snorm8, vc.VK_FORMAT_R8_SNORM, 1, .f32, 1),
    vf(c.WGPUVertexFormat_Snorm8x2, vc.VK_FORMAT_R8G8_SNORM, 2, .f32, 2),
    vf(c.WGPUVertexFormat_Snorm8x4, vc.VK_FORMAT_R8G8B8A8_SNORM, 4, .f32, 4),
    vf(c.WGPUVertexFormat_Uint16, vc.VK_FORMAT_R16_UINT, 2, .u32, 1),
    vf(c.WGPUVertexFormat_Uint16x2, vc.VK_FORMAT_R16G16_UINT, 4, .u32, 2),
    vf(c.WGPUVertexFormat_Uint16x4, vc.VK_FORMAT_R16G16B16A16_UINT, 8, .u32, 4),
    vf(c.WGPUVertexFormat_Sint16, vc.VK_FORMAT_R16_SINT, 2, .i32, 1),
    vf(c.WGPUVertexFormat_Sint16x2, vc.VK_FORMAT_R16G16_SINT, 4, .i32, 2),
    vf(c.WGPUVertexFormat_Sint16x4, vc.VK_FORMAT_R16G16B16A16_SINT, 8, .i32, 4),
    vf(c.WGPUVertexFormat_Unorm16, vc.VK_FORMAT_R16_UNORM, 2, .f32, 1),
    vf(c.WGPUVertexFormat_Unorm16x2, vc.VK_FORMAT_R16G16_UNORM, 4, .f32, 2),
    vf(c.WGPUVertexFormat_Unorm16x4, vc.VK_FORMAT_R16G16B16A16_UNORM, 8, .f32, 4),
    vf(c.WGPUVertexFormat_Snorm16, vc.VK_FORMAT_R16_SNORM, 2, .f32, 1),
    vf(c.WGPUVertexFormat_Snorm16x2, vc.VK_FORMAT_R16G16_SNORM, 4, .f32, 2),
    vf(c.WGPUVertexFormat_Snorm16x4, vc.VK_FORMAT_R16G16B16A16_SNORM, 8, .f32, 4),
    vf(c.WGPUVertexFormat_Float16, vc.VK_FORMAT_R16_SFLOAT, 2, .f32, 1),
    vf(c.WGPUVertexFormat_Float16x2, vc.VK_FORMAT_R16G16_SFLOAT, 4, .f32, 2),
    vf(c.WGPUVertexFormat_Float16x4, vc.VK_FORMAT_R16G16B16A16_SFLOAT, 8, .f32, 4),
    vf(c.WGPUVertexFormat_Float32, vc.VK_FORMAT_R32_SFLOAT, 4, .f32, 1),
    vf(c.WGPUVertexFormat_Float32x2, vc.VK_FORMAT_R32G32_SFLOAT, 8, .f32, 2),
    vf(c.WGPUVertexFormat_Float32x3, vc.VK_FORMAT_R32G32B32_SFLOAT, 12, .f32, 3),
    vf(c.WGPUVertexFormat_Float32x4, vc.VK_FORMAT_R32G32B32A32_SFLOAT, 16, .f32, 4),
    vf(c.WGPUVertexFormat_Uint32, vc.VK_FORMAT_R32_UINT, 4, .u32, 1),
    vf(c.WGPUVertexFormat_Uint32x2, vc.VK_FORMAT_R32G32_UINT, 8, .u32, 2),
    vf(c.WGPUVertexFormat_Uint32x3, vc.VK_FORMAT_R32G32B32_UINT, 12, .u32, 3),
    vf(c.WGPUVertexFormat_Uint32x4, vc.VK_FORMAT_R32G32B32A32_UINT, 16, .u32, 4),
    vf(c.WGPUVertexFormat_Sint32, vc.VK_FORMAT_R32_SINT, 4, .i32, 1),
    vf(c.WGPUVertexFormat_Sint32x2, vc.VK_FORMAT_R32G32_SINT, 8, .i32, 2),
    vf(c.WGPUVertexFormat_Sint32x3, vc.VK_FORMAT_R32G32B32_SINT, 12, .i32, 3),
    vf(c.WGPUVertexFormat_Sint32x4, vc.VK_FORMAT_R32G32B32A32_SINT, 16, .i32, 4),
    vf(c.WGPUVertexFormat_Unorm10_10_10_2, vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32, 4, .f32, 4),
    vf(c.WGPUVertexFormat_Unorm8x4BGRA, vc.VK_FORMAT_B8G8R8A8_UNORM, 4, .f32, 4),
};

/// The vertex format `f` names, or null for a value that names none.
pub fn vertexFormat(f: c.WGPUVertexFormat) ?VertexFormat {
    for (vertex_formats) |e| if (e[0] == f) return e[1];
    return null;
}

// ---------------------------------------------------------------- vertex buffer layouts

/// What a draw needs to know about one vertex buffer slot of a pipeline.
pub const VertexLayout = struct {
    stride: u64,
    /// Steps per instance (else per vertex).
    instance: bool,
    /// How many attributes read the slot; one with none needs no buffer.
    attributes: u32,
    /// The end of the furthest attribute within one stride: `max(offset + size)`.
    last_extent: u64,
};

/// Why `buffers` are not a valid vertex state on a device with `limits`, or null. Counts the pass would have to track are always
/// checked; the WebGPU rules in validating builds.
pub fn vertexLayoutProblem(buffers: []const c.WGPUVertexBufferLayout, limits: *const c.WGPULimits) ?events.Message {
    const max_buffers = @min(limits.maxVertexBuffers, max_vertex_buffers);
    if (buffers.len > max_buffers) return .print("{d} vertex buffers are above maxVertexBuffers {d}", .{ buffers.len, max_buffers });
    if (!errors.validation) return null;
    var total: u64 = 0;
    for (buffers, 0..) |b, i| {
        if (b.stepMode != c.WGPUVertexStepMode_Undefined and b.stepMode != c.WGPUVertexStepMode_Vertex and b.stepMode != c.WGPUVertexStepMode_Instance) return .print("vertex buffer {d} has the unknown step mode {d}", .{ i, b.stepMode });
        if (b.arrayStride % 4 != 0) return .print("vertex buffer {d} has the stride {d}, which is not a multiple of 4", .{ i, b.arrayStride });
        if (b.arrayStride > limits.maxVertexBufferArrayStride) return .print("vertex buffer {d} has the stride {d}, above maxVertexBufferArrayStride {d}", .{ i, b.arrayStride, limits.maxVertexBufferArrayStride });
        if (b.attributeCount != 0 and b.attributes == null) return .print("vertex buffer {d} has attributes counted but none given", .{i});
        total += b.attributeCount;
        if (total > limits.maxVertexAttributes) return .print("{d} vertex attributes are above maxVertexAttributes {d}", .{ total, limits.maxVertexAttributes });
        for (attributesOf(b)) |a| {
            const f = vertexFormat(a.format) orelse return .print("the attribute at location {d} has the unknown vertex format {d}", .{ a.shaderLocation, a.format });
            if (a.shaderLocation >= limits.maxVertexAttributes) return .print("the attribute location {d} is not below maxVertexAttributes {d}", .{ a.shaderLocation, limits.maxVertexAttributes });
            if (a.offset % @min(f.size, 4) != 0) return .print("the attribute at location {d} has the offset {d}, which is not a multiple of {d}", .{ a.shaderLocation, a.offset, @min(f.size, 4) });
            const room: u64 = if (b.arrayStride == 0) limits.maxVertexBufferArrayStride else b.arrayStride;
            if (a.offset > room or f.size > room - a.offset) return .print("the attribute at location {d} ends at {d}, past the buffer's stride {d}", .{ a.shaderLocation, a.offset + f.size, room });
        }
    }
    for (buffers, 0..) |b, i| for (attributesOf(b), 0..) |a, ai| {
        for (buffers[0..i]) |earlier| for (attributesOf(earlier)) |e| {
            if (e.shaderLocation == a.shaderLocation) return .print("the shader location {d} is used by two attributes", .{a.shaderLocation});
        };
        for (b.attributes[0..ai]) |e| if (e.shaderLocation == a.shaderLocation) return .print("the shader location {d} is used by two attributes", .{a.shaderLocation});
    };
    return null;
}

/// The attributes of a vertex buffer layout (none for a hole).
fn attributesOf(b: c.WGPUVertexBufferLayout) []const c.WGPUVertexAttribute {
    return if (b.attributeCount == 0) &.{} else b.attributes[0..b.attributeCount];
}

/// The layout of slot data a draw checks, for the (valid) `buffers`, written into `out` (at least `buffers.len` long).
pub fn layoutsOf(buffers: []const c.WGPUVertexBufferLayout, out: []VertexLayout) []const VertexLayout {
    for (buffers, out[0..buffers.len]) |b, *o| {
        var extent: u64 = 0;
        for (attributesOf(b)) |a| extent = @max(extent, a.offset + (vertexFormat(a.format) orelse continue).size);
        o.* = .{ .stride = b.arrayStride, .instance = b.stepMode == c.WGPUVertexStepMode_Instance, .attributes = @intCast(b.attributeCount), .last_extent = extent };
    }
    return out[0..buffers.len];
}

/// The attribute at shader location `location` in `buffers`, or null.
fn attributeAt(buffers: []const c.WGPUVertexBufferLayout, location: u32) ?c.WGPUVertexAttribute {
    for (buffers) |b| for (attributesOf(b)) |a| {
        if (a.shaderLocation == location) return a;
    };
    return null;
}

/// Why the vertex shader's `inputs` are not served by the attributes of `buffers`, or null: every input needs an attribute at its
/// location whose format gives the same kind of scalar (a missing component is Vulkan's to fill, an extra one is dropped).
pub fn vertexInputProblem(inputs: []const abi.WgzIo, buffers: []const c.WGPUVertexBufferLayout) ?events.Message {
    for (inputs) |in| {
        const attribute = attributeAt(buffers, in.location) orelse return .print("the vertex shader reads location {d}, which no attribute provides", .{in.location});
        const f = vertexFormat(attribute.format) orelse continue; // reported by the layout check
        if (f.scalar != in.scalar) return .print("the vertex shader reads location {d} as {s}, but the attribute is {s}", .{ in.location, @tagName(in.scalar), @tagName(f.scalar) });
    }
    return null;
}

/// Why the fragment shader's `inputs` are not the vertex shader's `outputs`, or null: each input needs an output at its location
/// of the same type and interpolation. More than `max_variables` outputs is a problem of its own.
pub fn interStageProblem(outputs: []const abi.WgzIo, inputs: []const abi.WgzIo, max_variables: u64) ?events.Message {
    if (outputs.len > max_variables) return .print("the vertex shader has {d} outputs, above maxInterStageShaderVariables {d}", .{ outputs.len, max_variables });
    for (inputs) |in| {
        const out = for (outputs) |o| {
            if (o.location == in.location) break o;
        } else return .print("the fragment shader reads location {d}, which the vertex shader does not write", .{in.location});
        if (out.scalar != in.scalar or out.components != in.components) return .print("location {d} is {s} x{d} in the vertex shader and {s} x{d} in the fragment shader", .{ in.location, @tagName(out.scalar), out.components, @tagName(in.scalar), in.components });
        if (out.interpolation != in.interpolation) return .print("location {d} is interpolated as {s} by the vertex shader and as {s} by the fragment shader", .{ in.location, @tagName(out.interpolation), @tagName(in.interpolation) });
    }
    return null;
}

// ---------------------------------------------------------------- color targets

/// How many of the format's channels a write mask enables (the mask bits are red, green, blue, alpha).
fn channelsWritten(spec: *const format.Spec, mask: u64) u32 {
    const have: u32 = switch (spec.format) {
        c.WGPUTextureFormat_R8Unorm, c.WGPUTextureFormat_R8Uint, c.WGPUTextureFormat_R8Sint, c.WGPUTextureFormat_R16Uint, c.WGPUTextureFormat_R16Float, c.WGPUTextureFormat_R32Float, c.WGPUTextureFormat_R32Uint, c.WGPUTextureFormat_R32Sint => 1,
        c.WGPUTextureFormat_RG8Unorm, c.WGPUTextureFormat_RG16Float, c.WGPUTextureFormat_RG32Float => 2,
        else => 4,
    };
    var n: u32 = 0;
    inline for (0..4) |i| {
        if (i < have and mask & (@as(u64, 1) << i) != 0) n += 1;
    }
    return n;
}

/// The scalar a shader writes to a target of the format.
fn targetScalar(spec: *const format.Spec) abi.Scalar {
    return switch (spec.sample) {
        .uint => .u32,
        .sint => .i32,
        else => .f32,
    };
}

/// Why the fragment shader's `outputs` do not fit `targets`, or null: an output needs a target at its location of a matching kind
/// of format that has the channels the shader writes, and a target the shader does not write must not write anything.
pub fn fragmentOutputProblem(outputs: []const abi.WgzIo, targets: []const c.WGPUColorTargetState) ?events.Message {
    for (outputs) |o| {
        if (o.location >= targets.len) return .print("the fragment shader writes location {d}, but there are {d} color targets", .{ o.location, targets.len });
        const t = targets[o.location];
        const spec = format.spec(t.format) orelse continue; // reported by the target check
        if (targetScalar(spec) != o.scalar) return .print("the fragment shader writes location {d} as {s}, but the target format {s} takes {s}", .{ o.location, @tagName(o.scalar), spec.name, @tagName(targetScalar(spec)) });
        if (o.components < channelsWritten(spec, t.writeMask)) return .print("the fragment shader writes {d} components at location {d}, but the target {s} writes more channels", .{ o.components, o.location, spec.name });
    }
    for (targets, 0..) |t, i| {
        if (t.writeMask == 0) continue;
        const written = for (outputs) |o| {
            if (o.location == i) break true;
        } else false;
        if (!written) return .print("color target {d} has a write mask but the fragment shader writes no location {d}", .{ i, i });
    }
    return null;
}

/// The Vulkan blend factor of `f`, or null for a value the port does not do (dual-source factors, or none).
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

/// One component's blend with the `Undefined` defaults filled in (add, one, zero).
pub fn blendComponent(b: c.WGPUBlendComponent) c.WGPUBlendComponent {
    return .{
        .operation = if (b.operation == c.WGPUBlendOperation_Undefined) c.WGPUBlendOperation_Add else b.operation,
        .srcFactor = if (b.srcFactor == c.WGPUBlendFactor_Undefined) c.WGPUBlendFactor_One else b.srcFactor,
        .dstFactor = if (b.dstFactor == c.WGPUBlendFactor_Undefined) c.WGPUBlendFactor_Zero else b.dstFactor,
    };
}

/// Why the blend component `b` (defaults filled in) cannot be used, or null: its operation and factors are ones the port maps, and
/// a min or max takes factors of one.
fn blendComponentProblem(b: c.WGPUBlendComponent, which: []const u8) ?events.Message {
    if (blendOp(b.operation) == null) return .print("the {s} blend operation {d} is unknown", .{ which, b.operation });
    if (blendFactor(b.srcFactor) == null or blendFactor(b.dstFactor) == null) return .print("the {s} blend factors {d} and {d} are not supported by the port (dual-source blending needs a feature it lacks)", .{ which, b.srcFactor, b.dstFactor });
    const min_max = b.operation == c.WGPUBlendOperation_Min or b.operation == c.WGPUBlendOperation_Max;
    if (errors.validation and min_max and (b.srcFactor != c.WGPUBlendFactor_One or b.dstFactor != c.WGPUBlendFactor_One)) return .print("the {s} blend operation min or max needs the factors one and one", .{which});
    return null;
}

/// Whether format `spec` exists only with a feature that `features` lacks (`depth32float-stencil8`, the 16-bit normalised formats).
fn formatFeatureMissing(spec: *const format.Spec, features: adapter_mod.FeatureSet) bool {
    const name = spec.feature orelse return false;
    return !features.contains(adapter_mod.featureFromName(name).?);
}

/// Why `targets` are not valid color targets of a pipeline on a device with `limits` and `features` whose formats the device
/// resolves through `props`, or null.
pub fn targetsProblem(targets: []const c.WGPUColorTargetState, limits: *const c.WGPULimits, features: adapter_mod.FeatureSet, formats: *const format.Formats) ?events.Message {
    if (targets.len > limits.maxColorAttachments) return .print("{d} color targets are above maxColorAttachments {d}", .{ targets.len, limits.maxColorAttachments });
    var bytes: u32 = 0;
    for (targets, 0..) |t, i| {
        if (t.format == c.WGPUTextureFormat_Undefined) return .print("color target {d} is null, which the port does not support yet", .{i});
        const spec = format.spec(t.format) orelse return .print("color target {d} has the unknown format {d}", .{ i, t.format });
        const resolved = format.resolve(t.format, formats) orelse return .print("the format {s} of color target {d} is not supported by this device", .{ spec.name, i });
        if (t.writeMask & ~@as(u64, c.WGPUColorWriteMask_All) != 0) return .print("color target {d} has the write mask bits 0x{x}, which name no channel", .{ i, t.writeMask });
        if (formatFeatureMissing(spec, features)) return .print("the format {s} of color target {d} needs a feature the device was not created with", .{ spec.name, i });
        if (!spec.renderable(features) or spec.isDepthStencil()) return .print("color target {d} has the format {s}, which is not a color render target", .{ i, spec.name });
        if (t.blend) |blend| {
            const color = blendComponent(blend.*.color);
            const alpha = blendComponent(blend.*.alpha);
            if (blendComponentProblem(color, "color")) |m| return m;
            if (blendComponentProblem(alpha, "alpha")) |m| return m;
            if (errors.validation) {
                if (spec.blend == .no) return .print("color target {d} has the format {s}, which cannot be blended", .{ i, spec.name });
                if (spec.blend == .float32 and !features.contains(.float32_blendable)) return .print("color target {d} has the format {s}, which needs the float32-blendable feature to blend", .{ i, spec.name });
            }
            if (!format.deviceBlends(resolved)) return .print("this device cannot blend the format {s}", .{spec.name});
        }
        bytes += spec.texel;
    }
    if (errors.validation and bytes > limits.maxColorAttachmentBytesPerSample) return .print("the color targets take {d} bytes per sample, above maxColorAttachmentBytesPerSample {d}", .{ bytes, limits.maxColorAttachmentBytesPerSample });
    return null;
}

// ---------------------------------------------------------------- depth and stencil, multisampling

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

fn isKeep(op: c.WGPUStencilOperation) bool {
    return op == c.WGPUStencilOperation_Keep or op == c.WGPUStencilOperation_Undefined;
}

/// Whether the face does nothing to the stencil value (every operation `Keep`).
fn keepsStencil(f: c.WGPUStencilFaceState) bool {
    return isKeep(f.failOp) and isKeep(f.depthFailOp) and isKeep(f.passOp);
}

/// Whether the face is WebGPU's default (compare always, every operation keep), which is all a format without stencil takes.
fn defaultFace(f: c.WGPUStencilFaceState) bool {
    return (f.compare == c.WGPUCompareFunction_Always or f.compare == c.WGPUCompareFunction_Undefined) and keepsStencil(f);
}

/// Which aspects of the depth-stencil attachment a pipeline writes.
pub const DepthStencilWrites = struct {
    depth: bool,
    stencil: bool,
};

/// What a pipeline with `ds` writes of its attachment: depth when `depthWriteEnabled`, stencil when the write mask is not zero and a
/// face changes the value. A pass that holds an aspect read-only refuses a pipeline that writes it.
pub fn depthStencilWrites(ds: *const c.WGPUDepthStencilState, spec: *const format.Spec) DepthStencilWrites {
    return .{
        .depth = spec.aspects.depth and ds.depthWriteEnabled == c.WGPUOptionalBool_True,
        .stencil = spec.aspects.stencil and ds.stencilWriteMask != 0 and !(keepsStencil(ds.stencilFront) and keepsStencil(ds.stencilBack)),
    };
}

/// Why `ds` is not a valid depth-stencil state, or null. Values that name nothing are always refused; the rules of WebGPU about
/// which aspect a format has are validating builds'. `resolved` is the device's version of the format and `topo` the pipeline's
/// primitive topology.
pub fn depthStencilProblem(ds: *const c.WGPUDepthStencilState, resolved: format.Resolved, features: adapter_mod.FeatureSet, topo: c.WGPUPrimitiveTopology) ?events.Message {
    const spec = resolved.spec;
    if (!spec.isDepthStencil()) return .print("the depth-stencil format {s} has no depth or stencil", .{spec.name});
    if (formatFeatureMissing(spec, features)) return .print("the format {s} needs a feature the device was not created with", .{spec.name});
    if (ds.depthWriteEnabled != c.WGPUOptionalBool_False and ds.depthWriteEnabled != c.WGPUOptionalBool_True and ds.depthWriteEnabled != c.WGPUOptionalBool_Undefined) return .print("depthWriteEnabled {d} names no value", .{ds.depthWriteEnabled});
    if (compareOp(ds.depthCompare) == null) return .print("the depth compare function {d} is unknown", .{ds.depthCompare});
    inline for (.{ .{ "front", ds.stencilFront }, .{ "back", ds.stencilBack } }) |named| {
        const f: c.WGPUStencilFaceState = named[1];
        if (compareOp(f.compare) == null) return .print("the {s} stencil compare function {d} is unknown", .{ named[0], f.compare });
        if (stencilOp(f.failOp) == null or stencilOp(f.depthFailOp) == null or stencilOp(f.passOp) == null) return .print("a {s} stencil operation names nothing", .{named[0]});
    }
    if (!errors.validation) return null;
    const writes_depth = ds.depthWriteEnabled == c.WGPUOptionalBool_True;
    if (spec.aspects.depth) {
        if (ds.depthWriteEnabled == c.WGPUOptionalBool_Undefined) return .print("the format {s} has depth, so depthWriteEnabled is needed", .{spec.name});
        const depth_fail_changes = !isKeep(ds.stencilFront.depthFailOp) or !isKeep(ds.stencilBack.depthFailOp);
        if (ds.depthCompare == c.WGPUCompareFunction_Undefined and (writes_depth or depth_fail_changes)) return .init("the depth compare function is needed when depth is written or a stencil operation follows a depth fail");
    } else if (writes_depth or (ds.depthCompare != c.WGPUCompareFunction_Undefined and ds.depthCompare != c.WGPUCompareFunction_Always)) {
        return .print("the format {s} has no depth, so it cannot be written or compared", .{spec.name});
    }
    if (!spec.aspects.stencil and !(defaultFace(ds.stencilFront) and defaultFace(ds.stencilBack))) return .print("the format {s} has no stencil, so the stencil faces stay at their defaults", .{spec.name});
    const not_triangles = topo == c.WGPUPrimitiveTopology_PointList or topo == c.WGPUPrimitiveTopology_LineList or topo == c.WGPUPrimitiveTopology_LineStrip;
    if (not_triangles and (ds.depthBias != 0 or ds.depthBiasSlopeScale != 0 or ds.depthBiasClamp != 0)) return .init("a depth bias needs a triangle topology");
    return null;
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

/// Why a pipeline of `count` samples cannot have these color targets and depth-stencil format (`depth`), or null.
pub fn sampleProblem(count: u32, targets: []const c.WGPUColorTargetState, depth: ?*const format.Spec) ?events.Message {
    if (count != 1 and count != 4) return .print("the sample count {d} is not 1 or 4", .{count});
    if (count == 1 or !errors.validation) return null;
    for (targets, 0..) |t, i| {
        const spec = format.spec(t.format) orelse continue; // reported by the target check
        if (!spec.multisample) return .print("color target {d} has the format {s}, which cannot be multisampled", .{ i, spec.name });
    }
    if (depth) |spec| if (!spec.multisample) return .print("the depth-stencil format {s} cannot be multisampled", .{spec.name});
    return null;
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

/// Whether `t` is a strip topology (the ones that restart on the maximum index and take a strip index format).
pub fn isStrip(t: c.WGPUPrimitiveTopology) bool {
    return t == c.WGPUPrimitiveTopology_LineStrip or t == c.WGPUPrimitiveTopology_TriangleStrip;
}

/// An index format of a pipeline or an index buffer.
pub const IndexFormat = enum {
    uint16,
    uint32,

    /// The format `f` names, or null for `Undefined` and unknown values.
    pub fn from(f: c.WGPUIndexFormat) ?IndexFormat {
        return switch (f) {
            c.WGPUIndexFormat_Uint16 => .uint16,
            c.WGPUIndexFormat_Uint32 => .uint32,
            else => null,
        };
    }

    /// Bytes per index.
    pub fn size(self: IndexFormat) u64 {
        return if (self == .uint16) 2 else 4;
    }

    /// The Vulkan index type.
    pub fn vkType(self: IndexFormat) vc.VkIndexType {
        return if (self == .uint16) vc.VK_INDEX_TYPE_UINT16 else vc.VK_INDEX_TYPE_UINT32;
    }
};

// ---------------------------------------------------------------- the object

/// A render pipeline.
pub const RenderPipeline = struct {
    object: object.Object,
    device: *Device,
    /// A reference is held on each (null for an invalid pipeline; `fragment_module` also for one without a fragment stage).
    layout: ?*PipelineLayout = null,
    vertex_module: ?*ShaderModule = null,
    fragment_module: ?*ShaderModule = null,
    handle: vc.VkPipeline = null,
    /// The vertex buffer slots of the pipeline and the formats of its color targets, owned by the pipeline (empty when invalid).
    vertex: []const VertexLayout = &.{},
    color_formats: []const c.WGPUTextureFormat = &.{},
    /// The format indexed draws with a strip topology need, or null.
    strip_index: ?IndexFormat = null,
    /// The depth-stencil format (null for none), what the pipeline writes of it, and its sample count.
    depth_format: ?c.WGPUTextureFormat = null,
    writes: DepthStencilWrites = .{ .depth = false, .stencil = false },
    samples: u32 = 1,

    pub const kind: object.Kind = .render_pipeline;

    /// A pipeline for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPURenderPipelineDescriptor) Allocator.Error!*RenderPipeline {
        const self = try dev.gpa().create(RenderPipeline);
        self.* = .{ .object = .init(.render_pipeline), .device = dev };
        object.retain(dev);
        self.build(desc) catch |e| {
            self.object.setState(.invalid);
            if (e == error.OutOfMemory) dev.fail(.out_of_memory, op_name, "out of memory", .{});
        };
        return self;
    }

    fn fail(self: *RenderPipeline, comptime fmt: []const u8, args: anytype) error{Invalid} {
        self.device.fail(.validation, op_name, fmt, args);
        return error.Invalid;
    }

    fn build(self: *RenderPipeline, desc: *const c.WGPURenderPipelineDescriptor) !void {
        const dev = self.device;
        if (dev.isLost()) return error.Lost;
        const gpa = dev.gpa();

        // The stages.
        const vs_module = object.cast(ShaderModule, desc.vertex.module, op_name);
        if (vs_module.device != dev) return self.fail("the vertex shader module belongs to another device", .{});
        if (vs_module.stateProblem()) |m| return self.fail("the vertex module: {s}", .{m});
        if (desc.vertex.constantCount != 0) return self.fail("pipeline constants are not supported by the port", .{});
        const vs = switch (vs_module.lookup(shader_mod.viewText(desc.vertex.entryPoint), c.WGPUShaderStage_Vertex)) {
            .ok => |e| e,
            .bad => |m| return self.fail("vertex stage: {s}", .{m.text()}),
        };
        if (dev.adapter.hal.shaderLacks(vs_module.needs)) |feature| return self.fail("the vertex module needs the device feature {s}, which this device lacks", .{feature});
        if (vs_module.missingFeature(dev.features)) |lack| return self.fail("the vertex module requires the feature {t}, which the device was not created with", .{lack});
        var fs_module: ?*ShaderModule = null;
        var fs: ?*const shader_mod.EntryPoint = null;
        var targets: []const c.WGPUColorTargetState = &.{};
        if (desc.fragment) |frag| {
            const f = frag.*;
            const m = object.cast(ShaderModule, f.module, op_name);
            if (m.device != dev) return self.fail("the fragment shader module belongs to another device", .{});
            if (m.stateProblem()) |p| return self.fail("the fragment module: {s}", .{p});
            if (f.constantCount != 0) return self.fail("pipeline constants are not supported by the port", .{});
            fs = switch (m.lookup(shader_mod.viewText(f.entryPoint), c.WGPUShaderStage_Fragment)) {
                .ok => |e| e,
                .bad => |p| return self.fail("fragment stage: {s}", .{p.text()}),
            };
            if (dev.adapter.hal.shaderLacks(m.needs)) |feature| return self.fail("the fragment module needs the device feature {s}, which this device lacks", .{feature});
            if (m.missingFeature(dev.features)) |lack| return self.fail("the fragment module requires the feature {t}, which the device was not created with", .{lack});
            fs_module = m;
            if (f.targetCount != 0) targets = f.targets[0..f.targetCount];
        }

        // State the port does not do.
        const samples = if (desc.multisample.count == 0) 1 else desc.multisample.count;
        if (samples == 1 and desc.multisample.alphaToCoverageEnabled != 0) return self.fail("alpha to coverage needs a multisampled pipeline", .{});
        if (desc.primitive.unclippedDepth != 0) return self.fail("unclipped depth needs the depth-clip-control feature, which the port does not report", .{});

        // Primitive state.
        const vk_topology = topology(desc.primitive.topology) orelse return self.fail("the primitive topology {d} is unknown", .{desc.primitive.topology});
        const topo: c.WGPUPrimitiveTopology = if (desc.primitive.topology == c.WGPUPrimitiveTopology_Undefined) c.WGPUPrimitiveTopology_TriangleList else desc.primitive.topology;
        var strip_index: ?IndexFormat = null;
        if (desc.primitive.stripIndexFormat != c.WGPUIndexFormat_Undefined) {
            strip_index = IndexFormat.from(desc.primitive.stripIndexFormat) orelse return self.fail("the strip index format {d} is unknown", .{desc.primitive.stripIndexFormat});
            if (!isStrip(topo)) return self.fail("a strip index format needs a strip topology", .{});
        }
        const front_cw = switch (desc.primitive.frontFace) {
            c.WGPUFrontFace_Undefined, c.WGPUFrontFace_CCW => false,
            c.WGPUFrontFace_CW => true,
            else => return self.fail("the front face {d} is unknown", .{desc.primitive.frontFace}),
        };
        const cull: vc.VkCullModeFlags = switch (desc.primitive.cullMode) {
            c.WGPUCullMode_Undefined, c.WGPUCullMode_None => vc.VK_CULL_MODE_NONE,
            c.WGPUCullMode_Front => vc.VK_CULL_MODE_FRONT_BIT,
            c.WGPUCullMode_Back => vc.VK_CULL_MODE_BACK_BIT,
            else => return self.fail("the cull mode {d} is unknown", .{desc.primitive.cullMode}),
        };

        // Vertex state, color targets and the interface between the stages.
        const buffers: []const c.WGPUVertexBufferLayout = if (desc.vertex.bufferCount != 0) desc.vertex.buffers[0..desc.vertex.bufferCount] else &.{};
        if (vertexLayoutProblem(buffers, &dev.limits)) |m| return self.fail("{s}", .{m.text()});
        if (desc.fragment == null and desc.depthStencil == null) return self.fail("a pipeline needs a fragment stage or a depth-stencil state", .{});
        if (targetsProblem(targets, &dev.limits, dev.features, &dev.adapter.formats)) |m| return self.fail("{s}", .{m.text()});
        var depth_stencil: ?*const c.WGPUDepthStencilState = null;
        var depth_resolved: ?format.Resolved = null;
        if (desc.depthStencil) |ds| {
            depth_stencil = ds;
            const resolved = format.resolve(ds.*.format, &dev.adapter.formats) orelse return self.fail("the depth-stencil format {d} is not supported by this device", .{ds.*.format});
            if (depthStencilProblem(ds, resolved, dev.features, topo)) |m| return self.fail("{s}", .{m.text()});
            depth_resolved = resolved;
        }
        if (sampleProblem(samples, targets, if (depth_resolved) |r| r.spec else null)) |m| return self.fail("{s}", .{m.text()});
        if (errors.validation) {
            if (vertexInputProblem(vs.inputs, buffers)) |m| return self.fail("{s}", .{m.text()});
            if (fs) |f| {
                if (interStageProblem(vs.outputs, f.inputs, dev.limits.maxInterStageShaderVariables)) |m| return self.fail("{s}", .{m.text()});
                if (fragmentOutputProblem(f.outputs, targets)) |m| return self.fail("{s}", .{m.text()});
            }
        }

        // The layout, then everything Vulkan needs.
        var stage_list: [2]pipeline_mod.StageEntry = undefined;
        stage_list[0] = .{ .stage = c.WGPUShaderStage_Vertex, .entry = vs };
        var stage_count: usize = 1;
        if (fs) |f| {
            stage_list[1] = .{ .stage = c.WGPUShaderStage_Fragment, .entry = f };
            stage_count = 2;
        }
        const stages = stage_list[0..stage_count];
        const pipeline_layout = if (desc.layout != null) try pipeline_mod.explicitLayout(dev, op_name, desc.layout, stages) else try pipeline_mod.autoLayout(dev, op_name, stages);
        errdefer object.release(pipeline_layout);

        const vertex_layouts = try gpa.alloc(VertexLayout, buffers.len);
        errdefer gpa.free(vertex_layouts);
        _ = layoutsOf(buffers, vertex_layouts);
        const color_formats = try gpa.alloc(c.WGPUTextureFormat, targets.len);
        errdefer gpa.free(color_formats);
        for (targets, color_formats) |t, *o| o.* = t.format;

        const handle = try self.makeVulkan(.{
            .vs_module = vs_module,
            .vs = vs,
            .fs_module = fs_module,
            .fs = fs,
            .buffers = buffers,
            .targets = targets,
            .layout = pipeline_layout.handle,
            .topology = vk_topology,
            .restart = isStrip(topo),
            .front_cw = front_cw,
            .cull = cull,
            .sample_mask = desc.multisample.mask,
            .samples = samples,
            .alpha_to_coverage = desc.multisample.alphaToCoverageEnabled != 0,
            .depth_stencil = depth_stencil,
            .depth_resolved = depth_resolved,
        });

        object.retain(vs_module);
        self.vertex_module = vs_module;
        if (fs_module) |m| {
            object.retain(m);
            self.fragment_module = m;
        }
        self.layout = pipeline_layout;
        self.handle = handle;
        self.vertex = vertex_layouts;
        self.color_formats = color_formats;
        self.strip_index = strip_index;
        self.samples = samples;
        if (depth_stencil) |ds| {
            self.depth_format = ds.*.format;
            self.writes = depthStencilWrites(ds, depth_resolved.?.spec);
        }
    }

    /// What `makeVulkan` builds the pipeline from.
    const Source = struct {
        vs_module: *ShaderModule,
        vs: *const shader_mod.EntryPoint,
        fs_module: ?*ShaderModule,
        fs: ?*const shader_mod.EntryPoint,
        buffers: []const c.WGPUVertexBufferLayout,
        targets: []const c.WGPUColorTargetState,
        layout: vc.VkPipelineLayout,
        topology: vc.VkPrimitiveTopology,
        restart: bool,
        front_cw: bool,
        cull: vc.VkCullModeFlags,
        sample_mask: u32,
        samples: u32,
        alpha_to_coverage: bool,
        depth_stencil: ?*const c.WGPUDepthStencilState,
        depth_resolved: ?format.Resolved,
    };

    /// Calls `vkCreateGraphicsPipelines` for `src` (valid by now), reporting a failure as the creation's own.
    fn makeVulkan(self: *RenderPipeline, src: Source) !vc.VkPipeline {
        const dev = self.device;
        var arena: std.heap.ArenaAllocator = .init(dev.gpa());
        defer arena.deinit();
        const a = arena.allocator();

        var shader_stages: [2]vc.VkPipelineShaderStageCreateInfo = undefined;
        shader_stages[0] = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = vc.VK_SHADER_STAGE_VERTEX_BIT, .module = src.vs_module.hal.?.vulkan.handle, .pName = src.vs.name.ptr };
        var stage_count: u32 = 1;
        if (src.fs_module) |m| {
            shader_stages[1] = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = vc.VK_SHADER_STAGE_FRAGMENT_BIT, .module = m.hal.?.vulkan.handle, .pName = src.fs.?.name.ptr };
            stage_count = 2;
        }

        var attribute_count: usize = 0;
        for (src.buffers) |b| attribute_count += b.attributeCount;
        const bindings = try a.alloc(vc.VkVertexInputBindingDescription, src.buffers.len);
        const attributes = try a.alloc(vc.VkVertexInputAttributeDescription, attribute_count);
        var at: usize = 0;
        for (src.buffers, bindings, 0..) |b, *binding, slot| {
            binding.* = .{ .binding = @intCast(slot), .stride = @intCast(b.arrayStride), .inputRate = if (b.stepMode == c.WGPUVertexStepMode_Instance) vc.VK_VERTEX_INPUT_RATE_INSTANCE else vc.VK_VERTEX_INPUT_RATE_VERTEX };
            for (attributesOf(b)) |attr| {
                attributes[at] = .{ .location = attr.shaderLocation, .binding = @intCast(slot), .format = (vertexFormat(attr.format) orelse unreachable).vk_format, .offset = @intCast(attr.offset) };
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
            .topology = src.topology,
            .primitiveRestartEnable = @intFromBool(src.restart),
        };
        const viewport: vc.VkPipelineViewportStateCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO, .viewportCount = 1, .scissorCount = 1 };
        var raster: vc.VkPipelineRasterizationStateCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
            .polygonMode = vc.VK_POLYGON_MODE_FILL,
            .cullMode = src.cull,
            .frontFace = if (src.front_cw) vc.VK_FRONT_FACE_CLOCKWISE else vc.VK_FRONT_FACE_COUNTER_CLOCKWISE,
            .lineWidth = 1,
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
            f.* = vk_format.vkFormat(format.resolve(t.format, &dev.adapter.formats).?);
            att.* = .{ .colorWriteMask = @intCast(t.writeMask) };
            if (t.blend) |blend| {
                const color = blendComponent(blend.*.color);
                const alpha = blendComponent(blend.*.alpha);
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
        if (src.depth_stencil) |ds| {
            const r = src.depth_resolved.?;
            depth_info = depthStencilInfo(ds, r.spec);
            if (r.spec.aspects.depth) rendering.depthAttachmentFormat = vk_format.vkFormat(r);
            if (r.spec.aspects.stencil) rendering.stencilAttachmentFormat = vk_format.vkFormat(r);
        }
        const info: vc.VkGraphicsPipelineCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
            .pNext = &rendering,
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
            .layout = src.layout,
            .basePipelineIndex = -1,
        };
        var handle: vc.VkPipeline = null;
        vk.call(dev.hal.vulkan.fns.vkCreateGraphicsPipelines, .{ dev.hal.vulkan.handle, null, 1, &info, null, &handle }) catch |e| {
            dev.failCreation(op_name, "render pipeline", e);
            return e;
        };
        return handle;
    }

    /// Frees the pipeline and drops its references.
    pub fn destroy(self: *RenderPipeline) void {
        const dev = self.device;
        if (self.handle != null) dev.hal.vulkan.fns.vkDestroyPipeline.?(dev.hal.vulkan.handle, self.handle, null);
        if (self.fragment_module) |m| object.release(m);
        if (self.vertex_module) |m| object.release(m);
        if (self.layout) |l| object.release(l);
        dev.gpa().free(self.vertex);
        dev.gpa().free(self.color_formats);
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// Why a call cannot use this pipeline because of its state, or null.
    pub fn stateProblem(self: *const RenderPipeline) ?[]const u8 {
        return if (self.object.state() == .valid) null else "the render pipeline is invalid";
    }

    /// `wgpuRenderPipelineGetBindGroupLayout`: a new reference to the layout of group `index`; an index out of range (or an invalid
    /// pipeline) is a validation error that gives an invalid layout.
    pub fn bindGroupLayout(self: *RenderPipeline, index: u32) Allocator.Error!*BindGroupLayout {
        const dev = self.device;
        const op = "wgpuRenderPipelineGetBindGroupLayout";
        if (self.layout) |l| {
            if (index < l.groups.len) {
                const g = l.groups[index];
                object.retain(g);
                return g;
            }
            dev.fail(.validation, op, "the group index {d} is not below the pipeline layout's {d} groups", .{ index, l.groups.len });
        } else dev.fail(.validation, op, "the render pipeline is invalid", .{});
        return BindGroupLayout.createInvalid(dev);
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn vattr(format_: c.WGPUVertexFormat, offset: u64, location: u32) c.WGPUVertexAttribute {
    return .{ .format = format_, .offset = offset, .shaderLocation = location };
}

fn bufferOf(stride: u64, attrs: []const c.WGPUVertexAttribute) c.WGPUVertexBufferLayout {
    return .{ .stepMode = c.WGPUVertexStepMode_Vertex, .arrayStride = stride, .attributeCount = attrs.len, .attributes = attrs.ptr };
}

fn defaultLimits() c.WGPULimits {
    var l: c.WGPULimits = .{};
    l.maxVertexBuffers = 8;
    l.maxVertexAttributes = 16;
    l.maxVertexBufferArrayStride = 2048;
    l.maxColorAttachments = 8;
    l.maxColorAttachmentBytesPerSample = 32;
    return l;
}

test "every vertex format maps to a Vulkan format of its size and a scalar kind" {
    var count: usize = 0;
    for (vertex_formats) |e| {
        const f = vertexFormat(e[0]).?;
        try testing.expect(f.vk_format != 0 and f.size >= 1 and f.components >= 1 and f.components <= 4);
        count += 1;
    }
    try testing.expectEqual(@as(usize, 41), count);
    try testing.expectEqual(@as(u32, vc.VK_FORMAT_R32G32_SFLOAT), vertexFormat(c.WGPUVertexFormat_Float32x2).?.vk_format);
    try testing.expectEqual(@as(u32, 8), vertexFormat(c.WGPUVertexFormat_Float32x2).?.size);
    try testing.expectEqual(abi.Scalar.u32, vertexFormat(c.WGPUVertexFormat_Uint8x4).?.scalar);
    try testing.expectEqual(abi.Scalar.i32, vertexFormat(c.WGPUVertexFormat_Sint16x2).?.scalar);
    try testing.expectEqual(abi.Scalar.f32, vertexFormat(c.WGPUVertexFormat_Unorm10_10_10_2).?.scalar);
    try testing.expectEqual(@as(u32, vc.VK_FORMAT_B8G8R8A8_UNORM), vertexFormat(c.WGPUVertexFormat_Unorm8x4BGRA).?.vk_format);
    try testing.expect(vertexFormat(0) == null);
    try testing.expect(vertexFormat(0x7777) == null);
}

test "vertex layout rules: counts, strides, offsets, locations" {
    if (!errors.validation) return error.SkipZigTest;
    const l = defaultLimits();
    const pos = [_]c.WGPUVertexAttribute{vattr(c.WGPUVertexFormat_Float32x2, 0, 0)};
    try testing.expect(vertexLayoutProblem(&.{bufferOf(8, &pos)}, &l) == null);
    try testing.expect(vertexLayoutProblem(&.{}, &l) == null);
    var many: [9]c.WGPUVertexBufferLayout = undefined;
    for (&many) |*m| m.* = bufferOf(0, &.{});
    try testing.expectEqualStrings("9 vertex buffers are above maxVertexBuffers 8", vertexLayoutProblem(&many, &l).?.text());
    try testing.expectEqualStrings("vertex buffer 0 has the stride 6, which is not a multiple of 4", vertexLayoutProblem(&.{bufferOf(6, &pos)}, &l).?.text());
    try testing.expectEqualStrings("vertex buffer 0 has the stride 4096, above maxVertexBufferArrayStride 2048", vertexLayoutProblem(&.{bufferOf(4096, &pos)}, &l).?.text());
    try testing.expectEqualStrings("the attribute at location 0 ends at 8, past the buffer's stride 4", vertexLayoutProblem(&.{bufferOf(4, &pos)}, &l).?.text());
    const late = [_]c.WGPUVertexAttribute{vattr(c.WGPUVertexFormat_Float32x2, 4, 0)};
    try testing.expect(vertexLayoutProblem(&.{bufferOf(12, &late)}, &l) == null);
    try testing.expect(vertexLayoutProblem(&.{bufferOf(8, &late)}, &l) != null);
    const odd = [_]c.WGPUVertexAttribute{vattr(c.WGPUVertexFormat_Float32, 2, 0)};
    try testing.expectEqualStrings("the attribute at location 0 has the offset 2, which is not a multiple of 4", vertexLayoutProblem(&.{bufferOf(16, &odd)}, &l).?.text());
    const small = [_]c.WGPUVertexAttribute{vattr(c.WGPUVertexFormat_Uint8x2, 2, 0)};
    try testing.expect(vertexLayoutProblem(&.{bufferOf(4, &small)}, &l) == null); // 2-byte attribute, 2-byte alignment
    const far = [_]c.WGPUVertexAttribute{vattr(c.WGPUVertexFormat_Float32, 0, 16)};
    try testing.expectEqualStrings("the attribute location 16 is not below maxVertexAttributes 16", vertexLayoutProblem(&.{bufferOf(4, &far)}, &l).?.text());
    const twice = [_]c.WGPUVertexAttribute{ vattr(c.WGPUVertexFormat_Float32, 0, 1), vattr(c.WGPUVertexFormat_Float32, 4, 1) };
    try testing.expectEqualStrings("the shader location 1 is used by two attributes", vertexLayoutProblem(&.{bufferOf(8, &twice)}, &l).?.text());
    const same = [_]c.WGPUVertexAttribute{vattr(c.WGPUVertexFormat_Float32, 0, 0)};
    try testing.expectEqualStrings("the shader location 0 is used by two attributes", vertexLayoutProblem(&.{ bufferOf(4, &same), bufferOf(4, &same) }, &l).?.text());
    const unknown = [_]c.WGPUVertexAttribute{vattr(0x7777, 0, 0)};
    try testing.expect(std.mem.indexOf(u8, vertexLayoutProblem(&.{bufferOf(4, &unknown)}, &l).?.text(), "unknown vertex format") != null);
    var wide = l;
    wide.maxVertexAttributes = 1;
    const two = [_]c.WGPUVertexAttribute{ vattr(c.WGPUVertexFormat_Float32, 0, 0), vattr(c.WGPUVertexFormat_Float32, 4, 1) };
    try testing.expectEqualStrings("2 vertex attributes are above maxVertexAttributes 1", vertexLayoutProblem(&.{bufferOf(8, &two)}, &wide).?.text());
    var stepped = bufferOf(8, &pos);
    stepped.stepMode = 0x9999;
    try testing.expect(vertexLayoutProblem(&.{stepped}, &l) != null);
    const stride0 = [_]c.WGPUVertexAttribute{vattr(c.WGPUVertexFormat_Float32x4, 0, 0)};
    try testing.expect(vertexLayoutProblem(&.{bufferOf(0, &stride0)}, &l) == null); // a zero stride takes the limit as room
}

test "layoutsOf keeps the stride, step mode, attribute count and furthest extent" {
    const attrs = [_]c.WGPUVertexAttribute{ vattr(c.WGPUVertexFormat_Float32x2, 0, 0), vattr(c.WGPUVertexFormat_Float32x4, 8, 1) };
    var inst = bufferOf(32, &attrs);
    inst.stepMode = c.WGPUVertexStepMode_Instance;
    var out: [2]VertexLayout = undefined;
    const got = layoutsOf(&.{ bufferOf(8, &.{}), inst }, &out);
    try testing.expectEqual(VertexLayout{ .stride = 8, .instance = false, .attributes = 0, .last_extent = 0 }, got[0]);
    try testing.expectEqual(VertexLayout{ .stride = 32, .instance = true, .attributes = 2, .last_extent = 24 }, got[1]);
}

fn io(location: u32, scalar: abi.Scalar, components: u32, interpolation: abi.Interpolation) abi.WgzIo {
    return .{ .location = location, .scalar = scalar, .components = components, .interpolation = interpolation, .sampling = .center };
}

test "vertex inputs need an attribute at their location giving the same scalar kind" {
    const attrs = [_]c.WGPUVertexAttribute{ vattr(c.WGPUVertexFormat_Float32x2, 0, 0), vattr(c.WGPUVertexFormat_Uint32, 8, 3) };
    const buffers = [_]c.WGPUVertexBufferLayout{bufferOf(12, &attrs)};
    try testing.expect(vertexInputProblem(&.{ io(0, .f32, 2, .perspective), io(3, .u32, 1, .flat) }, &buffers) == null);
    try testing.expect(vertexInputProblem(&.{io(0, .f32, 4, .perspective)}, &buffers) == null); // Vulkan fills what the format lacks
    try testing.expect(vertexInputProblem(&.{}, &buffers) == null);
    try testing.expectEqualStrings("the vertex shader reads location 1, which no attribute provides", vertexInputProblem(&.{io(1, .f32, 2, .perspective)}, &buffers).?.text());
    try testing.expectEqualStrings("the vertex shader reads location 3 as i32, but the attribute is u32", vertexInputProblem(&.{io(3, .i32, 1, .flat)}, &buffers).?.text());
    try testing.expectEqualStrings("the vertex shader reads location 0 as u32, but the attribute is f32", vertexInputProblem(&.{io(0, .u32, 2, .flat)}, &buffers).?.text());
}

test "fragment inputs are the vertex outputs: same location, type and interpolation" {
    const outs = [_]abi.WgzIo{ io(0, .f32, 4, .perspective), io(1, .u32, 1, .flat) };
    try testing.expect(interStageProblem(&outs, &.{ io(1, .u32, 1, .flat), io(0, .f32, 4, .perspective) }, 16) == null);
    try testing.expect(interStageProblem(&outs, &.{}, 16) == null);
    try testing.expectEqualStrings("the fragment shader reads location 2, which the vertex shader does not write", interStageProblem(&outs, &.{io(2, .f32, 1, .perspective)}, 16).?.text());
    try testing.expectEqualStrings("location 0 is f32 x4 in the vertex shader and f32 x3 in the fragment shader", interStageProblem(&outs, &.{io(0, .f32, 3, .perspective)}, 16).?.text());
    try testing.expectEqualStrings("location 0 is interpolated as perspective by the vertex shader and as linear by the fragment shader", interStageProblem(&outs, &.{io(0, .f32, 4, .linear)}, 16).?.text());
    try testing.expectEqualStrings("the vertex shader has 2 outputs, above maxInterStageShaderVariables 1", interStageProblem(&outs, &.{}, 1).?.text());
}

fn target(f: c.WGPUTextureFormat, mask: u64) c.WGPUColorTargetState {
    return .{ .format = f, .writeMask = mask };
}

test "fragment outputs need a target of a matching format with the channels they write, and unwritten targets write nothing" {
    const rgba = target(c.WGPUTextureFormat_RGBA8Unorm, c.WGPUColorWriteMask_All);
    const uint = target(c.WGPUTextureFormat_R32Uint, c.WGPUColorWriteMask_All);
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 4, .perspective)}, &.{rgba}) == null);
    try testing.expect(fragmentOutputProblem(&.{ io(0, .f32, 4, .perspective), io(1, .u32, 1, .perspective) }, &.{ rgba, uint }) == null);
    try testing.expectEqualStrings("the fragment shader writes location 1, but there are 1 color targets", fragmentOutputProblem(&.{io(1, .f32, 4, .perspective)}, &.{rgba}).?.text());
    try testing.expectEqualStrings("the fragment shader writes location 0 as u32, but the target format rgba8unorm takes f32", fragmentOutputProblem(&.{io(0, .u32, 4, .perspective)}, &.{rgba}).?.text());
    try testing.expectEqualStrings("the fragment shader writes 2 components at location 0, but the target rgba8unorm writes more channels", fragmentOutputProblem(&.{io(0, .f32, 2, .perspective)}, &.{rgba}).?.text());
    // a mask that leaves the extra channels out makes the shorter output enough
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 2, .perspective)}, &.{target(c.WGPUTextureFormat_RGBA8Unorm, c.WGPUColorWriteMask_Red | c.WGPUColorWriteMask_Green)}) == null);
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 1, .perspective)}, &.{target(c.WGPUTextureFormat_R8Unorm, c.WGPUColorWriteMask_All)}) == null);
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 1, .perspective)}, &.{target(c.WGPUTextureFormat_RG8Unorm, c.WGPUColorWriteMask_All)}) != null);
    try testing.expectEqualStrings("color target 1 has a write mask but the fragment shader writes no location 1", fragmentOutputProblem(&.{io(0, .f32, 4, .perspective)}, &.{ rgba, rgba }).?.text());
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 4, .perspective)}, &.{ rgba, target(c.WGPUTextureFormat_RGBA8Unorm, 0) }) == null);
}

test "blend factors and operations map to Vulkan's, with the WebGPU defaults filled in" {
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
    };
    for (all) |e| try testing.expectEqual(@as(?vc.VkBlendFactor, e[1]), blendFactor(e[0]));
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_SUBTRACT), blendOp(c.WGPUBlendOperation_Subtract));
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_MIN), blendOp(c.WGPUBlendOperation_Min));
    try testing.expect(blendFactor(c.WGPUBlendFactor_Src1) == null);
    try testing.expect(blendFactor(c.WGPUBlendFactor_Undefined) == null);
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_REVERSE_SUBTRACT), blendOp(c.WGPUBlendOperation_ReverseSubtract));
    try testing.expectEqual(@as(?vc.VkBlendOp, vc.VK_BLEND_OP_MAX), blendOp(c.WGPUBlendOperation_Max));
    try testing.expect(blendOp(c.WGPUBlendOperation_Undefined) == null);
    const d = blendComponent(.{});
    try testing.expectEqual(@as(c.WGPUBlendOperation, c.WGPUBlendOperation_Add), d.operation);
    try testing.expectEqual(@as(c.WGPUBlendFactor, c.WGPUBlendFactor_One), d.srcFactor);
    try testing.expectEqual(@as(c.WGPUBlendFactor, c.WGPUBlendFactor_Zero), d.dstFactor);
}

test "target rules: formats, write mask, blending and the per-sample byte limit" {
    if (!errors.validation) return error.SkipZigTest;
    var l = defaultLimits();
    const props: format.Formats = .all;
    const none = adapter_mod.FeatureSet.empty;
    const rgba = target(c.WGPUTextureFormat_RGBA8Unorm, c.WGPUColorWriteMask_All);
    try testing.expect(targetsProblem(&.{rgba}, &l, none, &props) == null);
    try testing.expect(targetsProblem(&.{}, &l, none, &props) == null);
    try testing.expectEqualStrings("color target 0 is null, which the port does not support yet", targetsProblem(&.{target(c.WGPUTextureFormat_Undefined, 0xF)}, &l, none, &props).?.text());
    try testing.expectEqualStrings("color target 0 has the write mask bits 0x10, which name no channel", targetsProblem(&.{target(c.WGPUTextureFormat_RGBA8Unorm, 0x10)}, &l, none, &props).?.text());
    try testing.expectEqualStrings("color target 0 has the format depth32float, which is not a color render target", targetsProblem(&.{target(c.WGPUTextureFormat_Depth32Float, 0xF)}, &l, none, &props).?.text());
    try testing.expect(std.mem.indexOf(u8, targetsProblem(&.{target(c.WGPUTextureFormat_R8Snorm, 0xF)}, &l, none, &props).?.text(), "not a color render target") != null);
    var blended = rgba;
    const alpha: c.WGPUBlendState = .{ .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_SrcAlpha, .dstFactor = c.WGPUBlendFactor_OneMinusSrcAlpha }, .alpha = .{} };
    blended.blend = &alpha;
    try testing.expect(targetsProblem(&.{blended}, &l, none, &props) == null);
    var uint = target(c.WGPUTextureFormat_R32Uint, 0xF);
    uint.blend = &alpha;
    try testing.expectEqualStrings("color target 0 has the format r32uint, which cannot be blended", targetsProblem(&.{uint}, &l, none, &props).?.text());
    var f32t = target(c.WGPUTextureFormat_RGBA32Float, 0xF);
    f32t.blend = &alpha;
    try testing.expectEqualStrings("color target 0 has the format rgba32float, which needs the float32-blendable feature to blend", targetsProblem(&.{f32t}, &l, none, &props).?.text());
    try testing.expect(targetsProblem(&.{f32t}, &l, adapter_mod.FeatureSet.initOne(.float32_blendable), &props) == null);
    const dual: c.WGPUBlendState = .{ .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_Src1, .dstFactor = c.WGPUBlendFactor_Zero } };
    blended.blend = &dual;
    try testing.expect(std.mem.indexOf(u8, targetsProblem(&.{blended}, &l, none, &props).?.text(), "dual-source") != null);
    const minmax: c.WGPUBlendState = .{ .color = .{ .operation = c.WGPUBlendOperation_Min, .srcFactor = c.WGPUBlendFactor_SrcAlpha, .dstFactor = c.WGPUBlendFactor_One } };
    blended.blend = &minmax;
    try testing.expectEqualStrings("the color blend operation min or max needs the factors one and one", targetsProblem(&.{blended}, &l, none, &props).?.text());
    const unknown_op: c.WGPUBlendState = .{ .color = .{ .operation = 0x77, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_Zero } };
    blended.blend = &unknown_op;
    try testing.expectEqualStrings("the color blend operation 119 is unknown", targetsProblem(&.{blended}, &l, none, &props).?.text());
    l.maxColorAttachments = 1;
    try testing.expectEqualStrings("2 color targets are above maxColorAttachments 1", targetsProblem(&.{ rgba, rgba }, &l, none, &props).?.text());
    l.maxColorAttachments = 8;
    l.maxColorAttachmentBytesPerSample = 7;
    try testing.expectEqualStrings("the color targets take 8 bytes per sample, above maxColorAttachmentBytesPerSample 7", targetsProblem(&.{ rgba, rgba }, &l, none, &props).?.text());
    var noblend: format.Formats = .all;
    noblend.without(c.WGPUTextureFormat_RGBA8Unorm, .initOne(.blend));
    blended.blend = &alpha;
    l.maxColorAttachmentBytesPerSample = 32;
    try testing.expectEqualStrings("this device cannot blend the format rgba8unorm", targetsProblem(&.{blended}, &l, none, &noblend).?.text());
}

test "topologies and index formats map to Vulkan's" {
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST), topology(c.WGPUPrimitiveTopology_Undefined));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP), topology(c.WGPUPrimitiveTopology_TriangleStrip));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_POINT_LIST), topology(c.WGPUPrimitiveTopology_PointList));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_LINE_LIST), topology(c.WGPUPrimitiveTopology_LineList));
    try testing.expectEqual(@as(?vc.VkPrimitiveTopology, vc.VK_PRIMITIVE_TOPOLOGY_LINE_STRIP), topology(c.WGPUPrimitiveTopology_LineStrip));
    try testing.expect(topology(0x7777) == null);
    try testing.expect(isStrip(c.WGPUPrimitiveTopology_LineStrip) and isStrip(c.WGPUPrimitiveTopology_TriangleStrip));
    try testing.expect(!isStrip(c.WGPUPrimitiveTopology_TriangleList) and !isStrip(c.WGPUPrimitiveTopology_Undefined));
    try testing.expectEqual(@as(?IndexFormat, .uint16), IndexFormat.from(c.WGPUIndexFormat_Uint16));
    try testing.expect(IndexFormat.from(c.WGPUIndexFormat_Undefined) == null);
    try testing.expectEqual(@as(u64, 4), IndexFormat.uint32.size());
    try testing.expectEqual(@as(u64, 2), IndexFormat.uint16.size());
    try testing.expectEqual(@as(vc.VkIndexType, vc.VK_INDEX_TYPE_UINT32), IndexFormat.uint32.vkType());
}
