//! Render pipelines (`docs/design/vulkan-backend.md`, "Shaders" and slice c2): dynamic-rendering pipelines whose viewport, scissor and
//! stencil reference are set while recording. The pure parts (the vertex format table, blend mapping, and the checks of vertex
//! inputs, color targets and the stage interface against the shaders' reflection) come first, with their tests; the object follows.
//!
//! A null color target needs a pass that has holes in it, and is refused with a message that says so.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const hal = @import("hal.zig");
const object = @import("object.zig");
const carray = @import("carray.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const format = @import("format.zig");
const adapter_mod = @import("adapter.zig");
const layout_mod = @import("layout.zig");
const shader_mod = @import("shader.zig");
const pipeline_mod = @import("pipeline.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;
const ShaderModule = shader_mod.ShaderModule;
const PipelineLayout = layout_mod.PipelineLayout;
const BindGroupLayout = layout_mod.BindGroupLayout;

/// The most vertex buffer slots the port tracks (the device's `maxVertexBuffers` is clamped to it, as `maxBindGroups` is to 8).
pub const max_vertex_buffers = 16;

const op_name = "wgpuDeviceCreateRenderPipeline";

// ---------------------------------------------------------------- vertex formats

/// What a vertex format is to the shader that reads it.
pub const VertexFormat = struct {
    /// Bytes one attribute takes.
    size: u32,
    /// What the shader sees: floats for float, unorm and snorm formats, else the integer type.
    scalar: abi.Scalar,
    components: u32,
};

fn vf(comptime name: c.WGPUVertexFormat, size: u32, scalar: abi.Scalar, components: u32) struct { c.WGPUVertexFormat, VertexFormat } {
    return .{ name, .{ .size = size, .scalar = scalar, .components = components } };
}

const vertex_formats = [_]struct { c.WGPUVertexFormat, VertexFormat }{
    vf(c.WGPUVertexFormat_Uint8, 1, .u32, 1),
    vf(c.WGPUVertexFormat_Uint8x2, 2, .u32, 2),
    vf(c.WGPUVertexFormat_Uint8x4, 4, .u32, 4),
    vf(c.WGPUVertexFormat_Sint8, 1, .i32, 1),
    vf(c.WGPUVertexFormat_Sint8x2, 2, .i32, 2),
    vf(c.WGPUVertexFormat_Sint8x4, 4, .i32, 4),
    vf(c.WGPUVertexFormat_Unorm8, 1, .f32, 1),
    vf(c.WGPUVertexFormat_Unorm8x2, 2, .f32, 2),
    vf(c.WGPUVertexFormat_Unorm8x4, 4, .f32, 4),
    vf(c.WGPUVertexFormat_Snorm8, 1, .f32, 1),
    vf(c.WGPUVertexFormat_Snorm8x2, 2, .f32, 2),
    vf(c.WGPUVertexFormat_Snorm8x4, 4, .f32, 4),
    vf(c.WGPUVertexFormat_Uint16, 2, .u32, 1),
    vf(c.WGPUVertexFormat_Uint16x2, 4, .u32, 2),
    vf(c.WGPUVertexFormat_Uint16x4, 8, .u32, 4),
    vf(c.WGPUVertexFormat_Sint16, 2, .i32, 1),
    vf(c.WGPUVertexFormat_Sint16x2, 4, .i32, 2),
    vf(c.WGPUVertexFormat_Sint16x4, 8, .i32, 4),
    vf(c.WGPUVertexFormat_Unorm16, 2, .f32, 1),
    vf(c.WGPUVertexFormat_Unorm16x2, 4, .f32, 2),
    vf(c.WGPUVertexFormat_Unorm16x4, 8, .f32, 4),
    vf(c.WGPUVertexFormat_Snorm16, 2, .f32, 1),
    vf(c.WGPUVertexFormat_Snorm16x2, 4, .f32, 2),
    vf(c.WGPUVertexFormat_Snorm16x4, 8, .f32, 4),
    vf(c.WGPUVertexFormat_Float16, 2, .f32, 1),
    vf(c.WGPUVertexFormat_Float16x2, 4, .f32, 2),
    vf(c.WGPUVertexFormat_Float16x4, 8, .f32, 4),
    vf(c.WGPUVertexFormat_Float32, 4, .f32, 1),
    vf(c.WGPUVertexFormat_Float32x2, 8, .f32, 2),
    vf(c.WGPUVertexFormat_Float32x3, 12, .f32, 3),
    vf(c.WGPUVertexFormat_Float32x4, 16, .f32, 4),
    vf(c.WGPUVertexFormat_Uint32, 4, .u32, 1),
    vf(c.WGPUVertexFormat_Uint32x2, 8, .u32, 2),
    vf(c.WGPUVertexFormat_Uint32x3, 12, .u32, 3),
    vf(c.WGPUVertexFormat_Uint32x4, 16, .u32, 4),
    vf(c.WGPUVertexFormat_Sint32, 4, .i32, 1),
    vf(c.WGPUVertexFormat_Sint32x2, 8, .i32, 2),
    vf(c.WGPUVertexFormat_Sint32x3, 12, .i32, 3),
    vf(c.WGPUVertexFormat_Sint32x4, 16, .i32, 4),
    vf(c.WGPUVertexFormat_Unorm10_10_10_2, 4, .f32, 4),
    vf(c.WGPUVertexFormat_Unorm8x4BGRA, 4, .f32, 4),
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
        for (attributesOf(b)[0..ai]) |e| if (e.shaderLocation == a.shaderLocation) return .print("the shader location {d} is used by two attributes", .{a.shaderLocation});
    };
    return null;
}

/// The attributes of a vertex buffer layout (none for a hole).
pub fn attributesOf(b: c.WGPUVertexBufferLayout) []const c.WGPUVertexAttribute {
    return carray.slice(b.attributes, b.attributeCount);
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

/// The kind of scalar a format must give a vertex input or take from a fragment output of `scalar`: an `f16` is read from and
/// written to float formats, as an `f32` is.
fn formatKind(scalar: abi.Scalar) abi.Scalar {
    return if (scalar == .f16) .f32 else scalar;
}

/// Why the vertex shader's `inputs` are not served by the attributes of `buffers`, or null: every input needs an attribute at its
/// location whose format gives the same kind of scalar (a missing component is Vulkan's to fill, an extra one is dropped).
pub fn vertexInputProblem(inputs: []const abi.WgzIo, buffers: []const c.WGPUVertexBufferLayout) ?events.Message {
    for (inputs) |in| {
        const attribute = attributeAt(buffers, in.location) orelse return .print("the vertex shader reads location {d}, which no attribute provides", .{in.location});
        const f = vertexFormat(attribute.format) orelse continue; // reported by the layout check
        if (f.scalar != formatKind(in.scalar)) return .print("the vertex shader reads location {d} as {s}, but the attribute is {s}", .{ in.location, @tagName(in.scalar), @tagName(f.scalar) });
    }
    return null;
}

/// Why the vertex shader's `outputs` and the fragment shader's `inputs` (null without a fragment stage) break WebGPU's
/// "validating inter-stage interfaces", or null. The vertex shader has `max_variables` variables, one fewer with a point-list
/// `topology` and one fewer for every 4 of the `clip_distances` it writes; it writes at most that many outputs, each at a location
/// below `max_variables` less the clip distances' share. Each input is at the location of an output of the same type and
/// interpolation (so below the limit too), and there are at most `max_variables` inputs, less one for each of the fragment
/// shader's inter-stage built-ins (`builtins`, `abi.InterStageBuiltin` bits).
pub fn interStageProblem(outputs: []const abi.WgzIo, inputs: ?[]const abi.WgzIo, builtins: u32, max_variables: u64, topology: c.WGPUPrimitiveTopology, clip_distances: u32) ?events.Message {
    const clip_share: u64 = (clip_distances + 3) / 4;
    const points: u64 = @intFromBool(topology == c.WGPUPrimitiveTopology_PointList);
    if (outputs.len + points + clip_share > max_variables) {
        if (clip_share != 0) return .print("the vertex shader has {d} outputs, above maxInterStageShaderVariables {d} less {d} for its {d} clip distances{s}", .{ outputs.len, max_variables, clip_share, clip_distances, if (points != 0) " and one for the point-list topology" else "" });
        if (points != 0) return .print("the vertex shader has {d} outputs, above maxInterStageShaderVariables {d} less one for the point-list topology", .{ outputs.len, max_variables });
        return .print("the vertex shader has {d} outputs, above maxInterStageShaderVariables {d}", .{ outputs.len, max_variables });
    }
    for (outputs) |out| {
        if (out.location + clip_share >= max_variables) {
            if (clip_share != 0) return .print("the vertex shader writes location {d}, which is not below maxInterStageShaderVariables {d} less {d} for its {d} clip distances", .{ out.location, max_variables, clip_share, clip_distances });
            return .print("the vertex shader writes location {d}, which is not below maxInterStageShaderVariables {d}", .{ out.location, max_variables });
        }
    }
    for (inputs orelse &.{}) |in| {
        const out = for (outputs) |o| {
            if (o.location == in.location) break o;
        } else return .print("the fragment shader reads location {d}, which the vertex shader does not write", .{in.location});
        if (out.scalar != in.scalar or out.components != in.components) return .print("location {d} is {s} x{d} in the vertex shader and {s} x{d} in the fragment shader", .{ in.location, @tagName(out.scalar), out.components, @tagName(in.scalar), in.components });
        if (out.interpolation != in.interpolation) return .print("location {d} is interpolated as {s} by the vertex shader and as {s} by the fragment shader", .{ in.location, @tagName(out.interpolation), @tagName(in.interpolation) });
    }
    const user = (inputs orelse return null).len;
    if (user + @popCount(builtins) > max_variables) return .print("the fragment shader has {d} inputs and {d} inter-stage built-ins, above maxInterStageShaderVariables {d}", .{ user, @popCount(builtins), max_variables });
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
        if (targetScalar(spec) != formatKind(o.scalar)) return .print("the fragment shader writes location {d} as {s}, but the target format {s} takes {s}", .{ o.location, @tagName(o.scalar), spec.name, @tagName(targetScalar(spec)) });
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

/// Why a fragment shader that writes two blend sources (`dual`) or none does not fit `targets`, or null: a target blending with the
/// second source needs a shader that writes it, and a shader that does has one target.
pub fn dualSourceProblem(dual: bool, targets: []const c.WGPUColorTargetState) ?events.Message {
    if (dual and targets.len != 1) return .print("the fragment shader writes two blend sources (@blend_src), which needs exactly one color target, not {d}", .{targets.len});
    for (targets, 0..) |t, i| {
        const blend = t.blend orelse continue;
        if (!dual and readsSecondSource(blend.*)) return .print("color target {d} blends with the second source, which the fragment shader does not write (@blend_src(1))", .{i});
    }
    return null;
}

/// Whether `f` names a blend factor (`Undefined` does not: `blendComponent` fills it in).
pub fn knownBlendFactor(f: c.WGPUBlendFactor) bool {
    return switch (f) {
        c.WGPUBlendFactor_Zero, c.WGPUBlendFactor_One, c.WGPUBlendFactor_Src, c.WGPUBlendFactor_OneMinusSrc, c.WGPUBlendFactor_SrcAlpha, c.WGPUBlendFactor_OneMinusSrcAlpha, c.WGPUBlendFactor_Dst, c.WGPUBlendFactor_OneMinusDst, c.WGPUBlendFactor_DstAlpha, c.WGPUBlendFactor_OneMinusDstAlpha, c.WGPUBlendFactor_SrcAlphaSaturated, c.WGPUBlendFactor_Constant, c.WGPUBlendFactor_OneMinusConstant => true,
        else => dualSourceFactor(f),
    };
}

/// Whether `f` reads the fragment shader's second source (`src1` and the like), which needs `dual_source_blending`.
pub fn dualSourceFactor(f: c.WGPUBlendFactor) bool {
    return switch (f) {
        c.WGPUBlendFactor_Src1, c.WGPUBlendFactor_OneMinusSrc1, c.WGPUBlendFactor_Src1Alpha, c.WGPUBlendFactor_OneMinusSrc1Alpha => true,
        else => false,
    };
}

/// Whether blend state `b` (defaults filled in or not) reads the second source anywhere.
fn readsSecondSource(b: c.WGPUBlendState) bool {
    return dualSourceFactor(b.color.srcFactor) or dualSourceFactor(b.color.dstFactor) or dualSourceFactor(b.alpha.srcFactor) or dualSourceFactor(b.alpha.dstFactor);
}

/// Whether `op` names a blend operation (`Undefined` does not: `blendComponent` fills it in).
pub fn knownBlendOp(op: c.WGPUBlendOperation) bool {
    return switch (op) {
        c.WGPUBlendOperation_Add, c.WGPUBlendOperation_Subtract, c.WGPUBlendOperation_ReverseSubtract, c.WGPUBlendOperation_Min, c.WGPUBlendOperation_Max => true,
        else => false,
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
    if (!knownBlendOp(b.operation)) return .print("the {s} blend operation {d} is unknown", .{ which, b.operation });
    if (!knownBlendFactor(b.srcFactor) or !knownBlendFactor(b.dstFactor)) return .print("the {s} blend factors {d} and {d} are not both known", .{ which, b.srcFactor, b.dstFactor });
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
            // Kept: a dual-source factor is undefined behaviour on a Vulkan device without `dualSrcBlend`, and with more than one
            // attachment (`maxFragmentDualSrcAttachments` is 1 where it is not 0; D3D12 blends one render target with it).
            if (readsSecondSource(blend.*)) {
                if (!features.contains(.dual_source_blending)) return .print("color target {d} blends with the second source, which needs the dual-source-blending feature the device was not created with", .{i});
                if (targets.len != 1) return .print("color target {d} blends with the second source, which needs exactly one color target, not {d}", .{ i, targets.len });
            }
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

/// Whether `f` names a compare function (`Undefined` is `Always`).
pub fn knownCompare(f: c.WGPUCompareFunction) bool {
    return switch (f) {
        c.WGPUCompareFunction_Undefined, c.WGPUCompareFunction_Never, c.WGPUCompareFunction_Less, c.WGPUCompareFunction_Equal, c.WGPUCompareFunction_LessEqual, c.WGPUCompareFunction_Greater, c.WGPUCompareFunction_NotEqual, c.WGPUCompareFunction_GreaterEqual, c.WGPUCompareFunction_Always => true,
        else => false,
    };
}

/// Whether `op` names a stencil operation (`Undefined` is `Keep`).
pub fn knownStencilOp(op: c.WGPUStencilOperation) bool {
    return switch (op) {
        c.WGPUStencilOperation_Undefined, c.WGPUStencilOperation_Keep, c.WGPUStencilOperation_Zero, c.WGPUStencilOperation_Replace, c.WGPUStencilOperation_Invert, c.WGPUStencilOperation_IncrementClamp, c.WGPUStencilOperation_DecrementClamp, c.WGPUStencilOperation_IncrementWrap, c.WGPUStencilOperation_DecrementWrap => true,
        else => false,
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
    if (!knownCompare(ds.depthCompare)) return .print("the depth compare function {d} is unknown", .{ds.depthCompare});
    inline for (.{ .{ "front", ds.stencilFront }, .{ "back", ds.stencilBack } }) |named| {
        const f: c.WGPUStencilFaceState = named[1];
        if (!knownCompare(f.compare)) return .print("the {s} stencil compare function {d} is unknown", .{ named[0], f.compare });
        if (!knownStencilOp(f.failOp) or !knownStencilOp(f.depthFailOp) or !knownStencilOp(f.passOp)) return .print("a {s} stencil operation names nothing", .{named[0]});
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

/// Whether `t` names a topology (`Undefined` is a triangle list).
pub fn knownTopology(t: c.WGPUPrimitiveTopology) bool {
    return switch (t) {
        c.WGPUPrimitiveTopology_Undefined, c.WGPUPrimitiveTopology_TriangleList, c.WGPUPrimitiveTopology_PointList, c.WGPUPrimitiveTopology_LineList, c.WGPUPrimitiveTopology_LineStrip, c.WGPUPrimitiveTopology_TriangleStrip => true,
        else => false,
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
};

// ---------------------------------------------------------------- the object

/// What the backend builds a render pipeline from: a valid description, in WebGPU's terms with the defaults filled in.
pub const Source = struct {
    vs_module: *const hal.ShaderModule,
    /// The vertex entry point: Vulkan names it, D3D12 takes its container by its place.
    vs: hal.EntryRef,
    /// Null for a pipeline without a fragment stage (`fs` is then an empty name at 0).
    fs_module: ?*const hal.ShaderModule,
    fs: hal.EntryRef,
    buffers: []const c.WGPUVertexBufferLayout,
    targets: []const c.WGPUColorTargetState,
    /// What the device makes of each format, to find the targets'.
    formats: *const format.Formats,
    layout: *const hal.PipelineLayout,
    /// Not `Undefined`.
    topology: c.WGPUPrimitiveTopology,
    /// Whether the maximum index restarts the strip (a strip topology).
    restart: bool,
    /// The index format a strip topology's indexed draws must use, when the pipeline names one (D3D12 builds the cut value in).
    strip_index: ?IndexFormat,
    front_cw: bool,
    /// `None`, `Front` or `Back`.
    cull: c.WGPUCullMode,
    sample_mask: u32,
    samples: u32,
    alpha_to_coverage: bool,
    /// Depth is not clipped against the near and far planes, only clamped into the viewport's range (`depth_clip_control`).
    unclipped_depth: bool = false,
    depth_stencil: ?*const c.WGPUDepthStencilState,
    depth_resolved: ?format.Resolved,
};

/// Entry point `e` of `m`: its name, and its place in the module's reflection.
fn entryRef(m: *const ShaderModule, e: *const shader_mod.EntryPoint) hal.EntryRef {
    return .{ .name = e.name, .index = (@intFromPtr(e) - @intFromPtr(m.entries.ptr)) / @sizeOf(shader_mod.EntryPoint) };
}

/// A render pipeline.
pub const RenderPipeline = struct {
    object: object.Object,
    device: *Device,
    /// A reference is held on each (null for an invalid pipeline; `fragment_module` also for one without a fragment stage).
    layout: ?*PipelineLayout = null,
    vertex_module: ?*ShaderModule = null,
    fragment_module: ?*ShaderModule = null,
    /// The backend's pipeline (null for an invalid one).
    hal: ?hal.RenderPipeline = null,
    /// The vertex buffer slots of the pipeline and the formats of its color targets, owned by the pipeline (empty when invalid).
    vertex: []const VertexLayout = &.{},
    color_formats: []const c.WGPUTextureFormat = &.{},
    /// The format indexed draws with a strip topology need, or null.
    strip_index: ?IndexFormat = null,
    /// The depth-stencil format (null for none), what the pipeline writes of it, and its sample count.
    depth_format: ?c.WGPUTextureFormat = null,
    writes: DepthStencilWrites = .{ .depth = false, .stencil = false },
    samples: u32 = 1,
    /// The 4-byte slots of immediates its entry points read.
    immediate_slots: u32 = 0,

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
            targets = carray.slice(f.targets, f.targetCount);
        }

        // State the port does not do.
        const samples = if (desc.multisample.count == 0) 1 else desc.multisample.count;
        if (samples == 1 and desc.multisample.alphaToCoverageEnabled != 0) return self.fail("alpha to coverage needs a multisampled pipeline", .{});
        // Kept: Vulkan clamps depth only on a device that enabled `depthClamp`.
        if (desc.primitive.unclippedDepth != 0 and !dev.features.contains(.depth_clip_control)) return self.fail("unclipped depth needs the depth-clip-control feature, which the device was not created with", .{});

        // Primitive state.
        if (!knownTopology(desc.primitive.topology)) return self.fail("the primitive topology {d} is unknown", .{desc.primitive.topology});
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
        const cull: c.WGPUCullMode = switch (desc.primitive.cullMode) {
            c.WGPUCullMode_Undefined, c.WGPUCullMode_None => c.WGPUCullMode_None,
            c.WGPUCullMode_Front, c.WGPUCullMode_Back => desc.primitive.cullMode,
            else => return self.fail("the cull mode {d} is unknown", .{desc.primitive.cullMode}),
        };

        // Vertex state, color targets and the interface between the stages.
        const buffers = carray.slice(desc.vertex.buffers, desc.vertex.bufferCount);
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
            const inputs: ?[]const abi.WgzIo = if (fs) |f| f.inputs else null;
            const builtins: u32 = if (fs) |f| f.inter_stage_builtins else 0;
            if (interStageProblem(vs.outputs, inputs, builtins, dev.limits.maxInterStageShaderVariables, topo, vs.clip_distances)) |m| return self.fail("{s}", .{m.text()});
            if (fs) |f| if (fragmentOutputProblem(f.outputs, targets)) |m| return self.fail("{s}", .{m.text()});
            if (dualSourceProblem(if (fs) |f| f.dual_source_blending else false, targets)) |m| return self.fail("{s}", .{m.text()});
        }

        // The layout, then everything the backend needs.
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

        const src: Source = .{
            .vs_module = &vs_module.hal.?,
            .vs = entryRef(vs_module, vs),
            .fs_module = if (fs_module) |m| &m.hal.? else null,
            .fs = if (fs) |f| entryRef(fs_module.?, f) else .{ .name = "", .index = 0 },
            .buffers = buffers,
            .targets = targets,
            .formats = &dev.adapter.formats,
            .layout = &pipeline_layout.hal.?,
            .topology = topo,
            .restart = isStrip(topo),
            .strip_index = strip_index,
            .front_cw = front_cw,
            .cull = cull,
            .sample_mask = desc.multisample.mask,
            .samples = samples,
            .alpha_to_coverage = desc.multisample.alphaToCoverageEnabled != 0,
            .unclipped_depth = desc.primitive.unclippedDepth != 0,
            .depth_stencil = depth_stencil,
            .depth_resolved = depth_resolved,
        };
        const made = dev.hal.createRenderPipeline(&src) catch |e| {
            if (e != error.OutOfMemory) dev.failCreation(op_name, "render pipeline", e);
            return e;
        };

        object.retain(vs_module);
        self.vertex_module = vs_module;
        if (fs_module) |m| {
            object.retain(m);
            self.fragment_module = m;
        }
        self.layout = pipeline_layout;
        self.hal = made;
        self.vertex = vertex_layouts;
        self.color_formats = color_formats;
        self.immediate_slots = pipeline_mod.immediateSlots(stages);
        self.strip_index = strip_index;
        self.samples = samples;
        if (depth_stencil) |ds| {
            self.depth_format = ds.*.format;
            self.writes = depthStencilWrites(ds, depth_resolved.?.spec);
        }
    }

    /// Frees the pipeline and drops its references.
    pub fn destroy(self: *RenderPipeline) void {
        const dev = self.device;
        if (self.hal) |p| dev.hal.destroyRenderPipeline(p);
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

test "every vertex format has its size, components and a scalar kind" {
    var count: usize = 0;
    for (vertex_formats) |e| {
        const f = vertexFormat(e[0]).?;
        try testing.expect(f.size >= 1 and f.components >= 1 and f.components <= 4);
        count += 1;
    }
    try testing.expectEqual(@as(usize, 41), count);
    try testing.expectEqual(@as(u32, 8), vertexFormat(c.WGPUVertexFormat_Float32x2).?.size);
    try testing.expectEqual(abi.Scalar.u32, vertexFormat(c.WGPUVertexFormat_Uint8x4).?.scalar);
    try testing.expectEqual(abi.Scalar.i32, vertexFormat(c.WGPUVertexFormat_Sint16x2).?.scalar);
    try testing.expectEqual(abi.Scalar.f32, vertexFormat(c.WGPUVertexFormat_Unorm10_10_10_2).?.scalar);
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
    // An f16 input takes any float format, as an f32 one does.
    try testing.expect(vertexInputProblem(&.{io(0, .f16, 2, .perspective)}, &buffers) == null);
    try testing.expectEqualStrings("the vertex shader reads location 3 as f16, but the attribute is u32", vertexInputProblem(&.{io(3, .f16, 1, .perspective)}, &buffers).?.text());
}

test "fragment inputs are the vertex outputs: same location, type and interpolation" {
    const outs = [_]abi.WgzIo{ io(0, .f32, 4, .perspective), io(1, .u32, 1, .flat) };
    const list = c.WGPUPrimitiveTopology_TriangleList;
    try testing.expect(interStageProblem(&outs, &.{ io(1, .u32, 1, .flat), io(0, .f32, 4, .perspective) }, 0, 16, list, 0) == null);
    try testing.expect(interStageProblem(&outs, &.{}, 0, 16, list, 0) == null);
    try testing.expectEqualStrings("the fragment shader reads location 2, which the vertex shader does not write", interStageProblem(&outs, &.{io(2, .f32, 1, .perspective)}, 0, 16, list, 0).?.text());
    try testing.expectEqualStrings("location 0 is f32 x4 in the vertex shader and f32 x3 in the fragment shader", interStageProblem(&outs, &.{io(0, .f32, 3, .perspective)}, 0, 16, list, 0).?.text());
    try testing.expectEqualStrings("location 0 is interpolated as perspective by the vertex shader and as linear by the fragment shader", interStageProblem(&outs, &.{io(0, .f32, 4, .linear)}, 0, 16, list, 0).?.text());
    // f16 is a type of its own between the stages.
    try testing.expectEqualStrings("location 0 is f32 x4 in the vertex shader and f16 x4 in the fragment shader", interStageProblem(&outs, &.{io(0, .f16, 4, .perspective)}, 0, 16, list, 0).?.text());
    try testing.expect(interStageProblem(&.{io(0, .f16, 4, .perspective)}, &.{io(0, .f16, 4, .perspective)}, 0, 16, list, 0) == null);
    try testing.expectEqualStrings("the vertex shader has 2 outputs, above maxInterStageShaderVariables 1", interStageProblem(&outs, &.{}, 0, 1, list, 0).?.text());
}

test "each vertex output's location is below maxInterStageShaderVariables, and a point list leaves one variable fewer" {
    const list = c.WGPUPrimitiveTopology_TriangleList;
    const points = c.WGPUPrimitiveTopology_PointList;
    const high = [_]abi.WgzIo{ io(0, .f32, 4, .perspective), io(16, .f32, 4, .perspective) };
    const message = "the vertex shader writes location 16, which is not below maxInterStageShaderVariables 16";
    try testing.expectEqualStrings(message, interStageProblem(&high, &.{}, 0, 16, list, 0).?.text());
    // Also in a pipeline without a fragment stage, and before a fragment input at that location.
    try testing.expectEqualStrings(message, interStageProblem(&high, null, 0, 16, list, 0).?.text());
    try testing.expectEqualStrings(message, interStageProblem(&high, &.{io(16, .f32, 4, .perspective)}, 0, 16, list, 0).?.text());
    try testing.expect(interStageProblem(&high, null, 0, 17, list, 0) == null);
    // A fragment input past the limit has no vertex output to match.
    try testing.expectEqualStrings("the fragment shader reads location 16, which the vertex shader does not write", interStageProblem(&.{io(0, .f32, 4, .perspective)}, &.{io(16, .f32, 4, .perspective)}, 0, 16, list, 0).?.text());
    const two = [_]abi.WgzIo{ io(0, .f32, 4, .perspective), io(1, .f32, 4, .perspective) };
    try testing.expect(interStageProblem(&two, null, 0, 2, list, 0) == null);
    try testing.expectEqualStrings("the vertex shader has 2 outputs, above maxInterStageShaderVariables 2 less one for the point-list topology", interStageProblem(&two, null, 0, 2, points, 0).?.text());
    try testing.expect(interStageProblem(&two, null, 0, 3, points, 0) == null);
}

test "every 4 clip distances a vertex shader writes take one of its maxInterStageShaderVariables and one location" {
    const list = c.WGPUPrimitiveTopology_TriangleList;
    const points = c.WGPUPrimitiveTopology_PointList;
    const two = [_]abi.WgzIo{ io(0, .f32, 4, .perspective), io(1, .f32, 4, .perspective) };
    try testing.expect(interStageProblem(&two, null, 0, 3, list, 4) == null);
    try testing.expectEqualStrings("the vertex shader has 2 outputs, above maxInterStageShaderVariables 3 less 2 for its 5 clip distances", interStageProblem(&two, null, 0, 3, list, 5).?.text());
    try testing.expectEqualStrings("the vertex shader has 2 outputs, above maxInterStageShaderVariables 3 less 1 for its 1 clip distances and one for the point-list topology", interStageProblem(&two, null, 0, 3, points, 1).?.text());
    // The location bound falls with them: of 4 variables less 2, location 1 is the last.
    const high = [_]abi.WgzIo{io(2, .f32, 4, .perspective)};
    try testing.expectEqualStrings("the vertex shader writes location 2, which is not below maxInterStageShaderVariables 4 less 2 for its 8 clip distances", interStageProblem(&high, null, 0, 4, list, 8).?.text());
    try testing.expect(interStageProblem(&high, null, 0, 4, list, 4) == null);
    try testing.expect(interStageProblem(&high, null, 0, 3, list, 0) == null);
}

test "each inter-stage built-in a fragment shader reads takes one of its maxInterStageShaderVariables, whatever the topology" {
    const list = c.WGPUPrimitiveTopology_TriangleList;
    const points = c.WGPUPrimitiveTopology_PointList;
    const two = [_]abi.WgzIo{ io(0, .f32, 4, .perspective), io(1, .f32, 4, .perspective) };
    const facing = abi.InterStageBuiltin.front_facing.bit();
    const mask = abi.InterStageBuiltin.sample_mask.bit();
    try testing.expect(interStageProblem(&two, &two, facing, 3, list, 0) == null);
    try testing.expectEqualStrings("the fragment shader has 2 inputs and 2 inter-stage built-ins, above maxInterStageShaderVariables 3", interStageProblem(&two, &two, facing | mask, 3, list, 0).?.text());
    // Only the fragment stage counts them, so a point list does not take another variable from its inputs.
    try testing.expect(interStageProblem(&two, two[0..1], facing | mask, 3, points, 0) == null);
    // Every one of the spec's built-ins counts, the vertex shader's outputs do not.
    var all: u32 = 0;
    for (std.enums.values(abi.InterStageBuiltin)) |b| all |= b.bit();
    try testing.expect(interStageProblem(&two, &.{}, all, 6, list, 0) == null);
    try testing.expectEqualStrings("the fragment shader has 1 inputs and 6 inter-stage built-ins, above maxInterStageShaderVariables 6", interStageProblem(&two, two[0..1], all, 6, list, 0).?.text());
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
    // An f16 output writes a float target.
    try testing.expect(fragmentOutputProblem(&.{io(0, .f16, 4, .perspective)}, &.{rgba}) == null);
    try testing.expectEqualStrings("the fragment shader writes location 0 as f16, but the target format r32uint takes u32", fragmentOutputProblem(&.{io(0, .f16, 1, .perspective)}, &.{uint}).?.text());
    try testing.expectEqualStrings("the fragment shader writes 2 components at location 0, but the target rgba8unorm writes more channels", fragmentOutputProblem(&.{io(0, .f32, 2, .perspective)}, &.{rgba}).?.text());
    // a mask that leaves the extra channels out makes the shorter output enough
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 2, .perspective)}, &.{target(c.WGPUTextureFormat_RGBA8Unorm, c.WGPUColorWriteMask_Red | c.WGPUColorWriteMask_Green)}) == null);
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 1, .perspective)}, &.{target(c.WGPUTextureFormat_R8Unorm, c.WGPUColorWriteMask_All)}) == null);
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 1, .perspective)}, &.{target(c.WGPUTextureFormat_RG8Unorm, c.WGPUColorWriteMask_All)}) != null);
    try testing.expectEqualStrings("color target 1 has a write mask but the fragment shader writes no location 1", fragmentOutputProblem(&.{io(0, .f32, 4, .perspective)}, &.{ rgba, rgba }).?.text());
    try testing.expect(fragmentOutputProblem(&.{io(0, .f32, 4, .perspective)}, &.{ rgba, target(c.WGPUTextureFormat_RGBA8Unorm, 0) }) == null);
}

test "a shader writing two blend sources has one target, and a target blending with the second source needs them" {
    const rgba = target(c.WGPUTextureFormat_RGBA8Unorm, c.WGPUColorWriteMask_All);
    var blended = rgba;
    const dual: c.WGPUBlendState = .{ .color = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_Src1 }, .alpha = .{} };
    blended.blend = &dual;
    try testing.expect(dualSourceProblem(true, &.{blended}) == null);
    try testing.expect(dualSourceProblem(true, &.{rgba}) == null);
    try testing.expect(dualSourceProblem(false, &.{rgba}) == null);
    try testing.expectEqualStrings("color target 0 blends with the second source, which the fragment shader does not write (@blend_src(1))", dualSourceProblem(false, &.{blended}).?.text());
    try testing.expectEqualStrings("the fragment shader writes two blend sources (@blend_src), which needs exactly one color target, not 2", dualSourceProblem(true, &.{ rgba, rgba }).?.text());
    try testing.expectEqualStrings("the fragment shader writes two blend sources (@blend_src), which needs exactly one color target, not 0", dualSourceProblem(true, &.{}).?.text());
}

test "the blend factors and operations the port does, with the WebGPU defaults filled in" {
    try testing.expect(knownBlendFactor(c.WGPUBlendFactor_SrcAlphaSaturated) and knownBlendFactor(c.WGPUBlendFactor_OneMinusConstant));
    try testing.expect(knownBlendFactor(c.WGPUBlendFactor_OneMinusSrc1Alpha) and !knownBlendFactor(c.WGPUBlendFactor_Undefined) and !knownBlendFactor(0x77));
    try testing.expect(dualSourceFactor(c.WGPUBlendFactor_Src1) and dualSourceFactor(c.WGPUBlendFactor_OneMinusSrc1) and dualSourceFactor(c.WGPUBlendFactor_Src1Alpha));
    try testing.expect(!dualSourceFactor(c.WGPUBlendFactor_Src) and !dualSourceFactor(c.WGPUBlendFactor_OneMinusSrcAlpha));
    try testing.expect(knownBlendOp(c.WGPUBlendOperation_Max) and !knownBlendOp(c.WGPUBlendOperation_Undefined));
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
    try testing.expectEqualStrings("color target 0 blends with the second source, which needs the dual-source-blending feature the device was not created with", targetsProblem(&.{blended}, &l, none, &props).?.text());
    const dual_feature = adapter_mod.FeatureSet.initOne(.dual_source_blending);
    try testing.expect(targetsProblem(&.{blended}, &l, dual_feature, &props) == null);
    try testing.expectEqualStrings("color target 0 blends with the second source, which needs exactly one color target, not 2", targetsProblem(&.{ blended, rgba }, &l, dual_feature, &props).?.text());
    const dual_alpha: c.WGPUBlendState = .{ .color = .{}, .alpha = .{ .operation = c.WGPUBlendOperation_Add, .srcFactor = c.WGPUBlendFactor_One, .dstFactor = c.WGPUBlendFactor_OneMinusSrc1Alpha } };
    blended.blend = &dual_alpha;
    try testing.expect(targetsProblem(&.{blended}, &l, none, &props) != null);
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

test "topologies, compare functions and stencil operations are known by name, and index formats by size" {
    try testing.expect(knownTopology(c.WGPUPrimitiveTopology_Undefined) and knownTopology(c.WGPUPrimitiveTopology_LineStrip));
    try testing.expect(!knownTopology(0x7777));
    try testing.expect(knownCompare(c.WGPUCompareFunction_Undefined) and !knownCompare(0x77));
    try testing.expect(knownStencilOp(c.WGPUStencilOperation_Undefined) and !knownStencilOp(0x77));
    try testing.expect(isStrip(c.WGPUPrimitiveTopology_LineStrip) and isStrip(c.WGPUPrimitiveTopology_TriangleStrip));
    try testing.expect(!isStrip(c.WGPUPrimitiveTopology_TriangleList) and !isStrip(c.WGPUPrimitiveTopology_Undefined));
    try testing.expectEqual(@as(?IndexFormat, .uint16), IndexFormat.from(c.WGPUIndexFormat_Uint16));
    try testing.expect(IndexFormat.from(c.WGPUIndexFormat_Undefined) == null);
    try testing.expectEqual(@as(u64, 4), IndexFormat.uint32.size());
    try testing.expectEqual(@as(u64, 2), IndexFormat.uint16.size());
}
