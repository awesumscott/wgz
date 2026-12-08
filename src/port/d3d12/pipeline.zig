//! D3D12's shader modules, compute pipelines and render pipelines (`docs/design/d3d12-backend.md`, "Shaders", "Binding model"). A
//! module is a copy of its DXIL containers, one per entry point in the reflection's order, with the system constants each reads; a
//! pipeline is the `ID3D12PipelineState` of its containers over its layout's root signature, which the runtime checks each
//! container's hash and `PSV0` bindings against when it is made. A pipeline whose shader reads `num_workgroups`, or `vertex_index`
//! or `instance_index` (`dxil.System`), notes where the root signature keeps the system constants, so that each dispatch or draw
//! sets them (`d3d12/commands.zig`). A render pipeline's vertex inputs are matched by semantic: location `n` is `LOC` `n`.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const render_pipeline = @import("../render_pipeline.zig");
const object = @import("../object.zig");

const Allocator = std.mem.Allocator;
const dc = d3d.c;

/// A shader module: its containers, copied (the descriptor's memory is the caller's again when the creation returns).
pub const ShaderModule = struct {
    entries: []Entry,
    /// Every container's bytes, which `entries` slice.
    bytes: []u8,

    /// One entry point's container and the system constants it reads.
    pub const Entry = struct { bytes: []const u8, system: abi.WgzDxilSystem };
};

/// The module of `dxil` (one available container per entry point; the core checked), allocated from `gpa`.
pub fn createShaderModule(gpa: Allocator, dxil: []const abi.WgzDxilEntry) hal.Error!ShaderModule {
    var total: usize = 0;
    for (dxil) |e| total += e.size;
    const entries = gpa.alloc(ShaderModule.Entry, dxil.len) catch return error.OutOfHostMemory;
    errdefer gpa.free(entries);
    const bytes = gpa.alloc(u8, total) catch return error.OutOfHostMemory;
    var at: usize = 0;
    for (dxil, entries) |e, *out| {
        @memcpy(bytes[at..][0..e.size], e.bytes());
        out.* = .{ .bytes = bytes[at..][0..e.size], .system = e.system };
        at += e.size;
    }
    return .{ .entries = entries, .bytes = bytes };
}

/// Frees what `createShaderModule` copied.
pub fn destroyShaderModule(gpa: Allocator, m: ShaderModule) void {
    gpa.free(m.bytes);
    gpa.free(m.entries);
}

/// A compute pipeline: its state object, the root signature it was made over, and the root parameter of the system constants when
/// its shader reads `num_workgroups`, with the command signature of an indirect dispatch whose records lead with them.
pub const ComputePipeline = struct {
    state: *dc.ID3D12PipelineState,
    root: *dc.ID3D12RootSignature,
    dispatch_constants: ?u8,
    signature: ?*dc.ID3D12CommandSignature = null,
};

/// The records `ExecuteIndirect` reads: a draw's four arguments, an indexed draw's five, a dispatch's three.
pub const IndirectKind = enum {
    draw,
    draw_indexed,
    dispatch,

    /// The words of the arguments, and of the system constants that lead them when the shader reads them.
    fn words(self: IndirectKind) struct { args: u32, constants: u32 } {
        return switch (self) {
            .draw => .{ .args = 4, .constants = 2 },
            .draw_indexed => .{ .args = 5, .constants = 2 },
            .dispatch => .{ .args = 3, .constants = 3 },
        };
    }
};

/// The command signature of records of `kind` made on `device`: the arguments alone, or, with `constants` (the root parameter of
/// the system constants of `root`), each led by the system constants, which the signature sets as the root signature's.
pub fn commandSignature(device: *dc.ID3D12Device, kind: IndirectKind, root: ?*dc.ID3D12RootSignature, constants: ?u8) hal.Error!*dc.ID3D12CommandSignature {
    const w = kind.words();
    var args: [2]dc.D3D12_INDIRECT_ARGUMENT_DESC = undefined;
    var n: u32 = 0;
    var stride = w.args * 4;
    if (constants) |param| {
        args[0] = .{ .Type = dc.D3D12_INDIRECT_ARGUMENT_TYPE_CONSTANT };
        args[0].unnamed_0.Constant = .{ .RootParameterIndex = param, .DestOffsetIn32BitValues = 0, .Num32BitValuesToSet = w.constants };
        n = 1;
        stride += w.constants * 4;
    }
    args[n] = .{ .Type = switch (kind) {
        .draw => dc.D3D12_INDIRECT_ARGUMENT_TYPE_DRAW,
        .draw_indexed => dc.D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED,
        .dispatch => dc.D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH,
    } };
    n += 1;
    const desc: dc.D3D12_COMMAND_SIGNATURE_DESC = .{ .ByteStride = stride, .NumArgumentDescs = n, .pArgumentDescs = &args };
    var raw: ?*anyopaque = null;
    try d3d.call(device, "CreateCommandSignature", .{ &desc, if (constants != null) root else null, &d3d.iid.ID3D12CommandSignature, &raw });
    return @ptrCast(@alignCast(raw.?));
}

// ---------------------------------------------------------------- the pipeline library

/// The device's pipeline library (docs/design/native-features.md, N9) and the lock its calls take: a pipeline state is looked up
/// in it before it is made and stored in it after. Without a library every state is made.
pub const Library = struct {
    library: ?*dc.ID3D12PipelineLibrary = null,
    mutex: *object.Mutex,
};

/// The name a pipeline state of key `key` has in the library: `wgz` and the key in hex, as a wide string.
pub fn stateName(key: u64) [20]u16 {
    var text: [20]u8 = undefined;
    _ = std.fmt.bufPrint(&text, "wgz{x:0>16}\x00", .{key}) catch unreachable;
    var out: [20]u16 = undefined;
    for (text, &out) |ch, *w| w.* = ch;
    return out;
}

/// Adds every field of `v` that is not a pointer to `h`, in order: what a pointer points at is the caller's to add.
fn hashPlain(h: *std.hash.Wyhash, v: anytype) void {
    switch (@typeInfo(@TypeOf(v))) {
        .@"struct" => |s| inline for (s.field_names) |f| hashPlain(h, @field(v, f)),
        .array => for (v) |e| hashPlain(h, e),
        .pointer, .optional => {},
        else => h.update(std.mem.asBytes(&v)),
    }
}

/// The key of a pipeline state of `desc` made over a root signature whose bytes hash to `root_hash`: its fields, its shaders' bytes
/// and its input layout.
pub fn stateKey(desc: anytype, root_hash: u64) u64 {
    var h: std.hash.Wyhash = .init(root_hash);
    hashPlain(&h, desc.*);
    if (@typeInfo(@TypeOf(desc)).pointer.child == dc.D3D12_COMPUTE_PIPELINE_STATE_DESC) {
        h.update(bytecodeBytes(desc.CS));
    } else {
        h.update(bytecodeBytes(desc.VS));
        h.update(bytecodeBytes(desc.PS));
        for (0..desc.InputLayout.NumElements) |i| hashPlain(&h, desc.InputLayout.pInputElementDescs[i]);
    }
    return h.final();
}

fn bytecodeBytes(b: dc.D3D12_SHADER_BYTECODE) []const u8 {
    if (b.BytecodeLength == 0) return "";
    return @as([*]const u8, @ptrCast(b.pShaderBytecode.?))[0..b.BytecodeLength];
}

/// The pipeline state of `desc` (a compute or a graphics description) over a root signature whose bytes hash to `root_hash`: the
/// library's when it has one by that key, else made on `device` and stored in the library. A store that fails (another thread
/// stored the same state first) leaves the state as made.
fn pipelineState(device: *dc.ID3D12Device, lib: Library, desc: anytype, root_hash: u64) hal.Error!*dc.ID3D12PipelineState {
    const compute = @typeInfo(@TypeOf(desc)).pointer.child == dc.D3D12_COMPUTE_PIPELINE_STATE_DESC;
    var raw: ?*anyopaque = null;
    const name = if (lib.library != null) stateName(stateKey(desc, root_hash)) else undefined;
    if (lib.library) |l| {
        lib.mutex.lock();
        const loaded = d3d.invoke(l, if (compute) "LoadComputePipeline" else "LoadGraphicsPipeline", .{ &name, desc, &d3d.iid.ID3D12PipelineState, &raw });
        lib.mutex.unlock();
        if (loaded >= 0) return @ptrCast(@alignCast(raw.?));
    }
    try d3d.call(device, if (compute) "CreateComputePipelineState" else "CreateGraphicsPipelineState", .{ desc, &d3d.iid.ID3D12PipelineState, &raw });
    const state: *dc.ID3D12PipelineState = @ptrCast(@alignCast(raw.?));
    if (lib.library) |l| {
        lib.mutex.lock();
        _ = d3d.invoke(l, "StorePipeline", .{ &name, state });
        lib.mutex.unlock();
    }
    return state;
}

/// The compute pipeline of entry point `index` of `module` over `layout`, made on `device` or taken from `lib`.
pub fn createComputePipeline(device: *dc.ID3D12Device, lib: Library, module: *const hal.ShaderModule, index: usize, layout: *const hal.PipelineLayout) hal.Error!ComputePipeline {
    const entry = module.d3d12.entries[index];
    const l = &layout.d3d12;
    var desc: dc.D3D12_COMPUTE_PIPELINE_STATE_DESC = .{ .pRootSignature = l.root };
    desc.CS = .{ .pShaderBytecode = entry.bytes.ptr, .BytecodeLength = entry.bytes.len };
    var out: ComputePipeline = .{ .state = try pipelineState(device, lib, &desc, l.root_hash), .root = l.root, .dispatch_constants = if (entry.system == .dispatch) l.system else null };
    errdefer d3d.release(out.state);
    if (out.dispatch_constants) |param| out.signature = try commandSignature(device, .dispatch, l.root, param);
    return out;
}

/// Releases a compute pipeline's state object and command signature.
pub fn destroyComputePipeline(p: ComputePipeline) void {
    if (p.signature) |s| d3d.release(s);
    d3d.release(p.state);
}

// ---------------------------------------------------------------- render pipelines

/// A render pipeline: its state object, the root signature it was made over, what the command list sets that D3D12 keeps out of a
/// pipeline state (the primitive topology, each vertex buffer's stride), and the root parameter of the system constants when its
/// vertex shader reads `vertex_index` or `instance_index`. A strip pipeline that names no strip index format cuts strips at the
/// largest index of the format bound, which D3D12 builds into the state: `state` cuts at `0xFFFFFFFF`, and `state16` is the same
/// pipeline cutting at `0xFFFF`, for 16-bit indices.
pub const RenderPipeline = struct {
    state: *dc.ID3D12PipelineState,
    state16: ?*dc.ID3D12PipelineState = null,
    root: *dc.ID3D12RootSignature,
    topology: dc.D3D_PRIMITIVE_TOPOLOGY,
    strides: [render_pipeline.max_vertex_buffers]u32 = @splat(0),
    draw_constants: ?u8,
    /// With `draw_constants`, the command signatures of indirect draws and indexed draws whose records lead with them.
    signatures: ?[2]*dc.ID3D12CommandSignature = null,

    /// The state an indexed draw with indices of `f` runs with.
    pub fn stateFor(self: *const RenderPipeline, f: render_pipeline.IndexFormat) *dc.ID3D12PipelineState {
        return if (f == .uint16) self.state16 orelse self.state else self.state;
    }
};

/// The most vertex attributes a pipeline reads (D3D12's `maxVertexAttributes`, which the adapter reports).
pub const max_attributes = 32;

/// The semantic of a vertex input: the emitter names location `n` `LOC` index `n` (`wgsl/dxil/emit.zig`).
pub const vertex_semantic = "LOC";

/// The DXGI format of a vertex format (`render_pipeline.vertexFormat` knows it), or `UNKNOWN`.
pub fn vertexFormat(f: c.WGPUVertexFormat) dc.DXGI_FORMAT {
    return switch (f) {
        c.WGPUVertexFormat_Uint8 => dc.DXGI_FORMAT_R8_UINT,
        c.WGPUVertexFormat_Uint8x2 => dc.DXGI_FORMAT_R8G8_UINT,
        c.WGPUVertexFormat_Uint8x4 => dc.DXGI_FORMAT_R8G8B8A8_UINT,
        c.WGPUVertexFormat_Sint8 => dc.DXGI_FORMAT_R8_SINT,
        c.WGPUVertexFormat_Sint8x2 => dc.DXGI_FORMAT_R8G8_SINT,
        c.WGPUVertexFormat_Sint8x4 => dc.DXGI_FORMAT_R8G8B8A8_SINT,
        c.WGPUVertexFormat_Unorm8 => dc.DXGI_FORMAT_R8_UNORM,
        c.WGPUVertexFormat_Unorm8x2 => dc.DXGI_FORMAT_R8G8_UNORM,
        c.WGPUVertexFormat_Unorm8x4 => dc.DXGI_FORMAT_R8G8B8A8_UNORM,
        c.WGPUVertexFormat_Snorm8 => dc.DXGI_FORMAT_R8_SNORM,
        c.WGPUVertexFormat_Snorm8x2 => dc.DXGI_FORMAT_R8G8_SNORM,
        c.WGPUVertexFormat_Snorm8x4 => dc.DXGI_FORMAT_R8G8B8A8_SNORM,
        c.WGPUVertexFormat_Uint16 => dc.DXGI_FORMAT_R16_UINT,
        c.WGPUVertexFormat_Uint16x2 => dc.DXGI_FORMAT_R16G16_UINT,
        c.WGPUVertexFormat_Uint16x4 => dc.DXGI_FORMAT_R16G16B16A16_UINT,
        c.WGPUVertexFormat_Sint16 => dc.DXGI_FORMAT_R16_SINT,
        c.WGPUVertexFormat_Sint16x2 => dc.DXGI_FORMAT_R16G16_SINT,
        c.WGPUVertexFormat_Sint16x4 => dc.DXGI_FORMAT_R16G16B16A16_SINT,
        c.WGPUVertexFormat_Unorm16 => dc.DXGI_FORMAT_R16_UNORM,
        c.WGPUVertexFormat_Unorm16x2 => dc.DXGI_FORMAT_R16G16_UNORM,
        c.WGPUVertexFormat_Unorm16x4 => dc.DXGI_FORMAT_R16G16B16A16_UNORM,
        c.WGPUVertexFormat_Snorm16 => dc.DXGI_FORMAT_R16_SNORM,
        c.WGPUVertexFormat_Snorm16x2 => dc.DXGI_FORMAT_R16G16_SNORM,
        c.WGPUVertexFormat_Snorm16x4 => dc.DXGI_FORMAT_R16G16B16A16_SNORM,
        c.WGPUVertexFormat_Float16 => dc.DXGI_FORMAT_R16_FLOAT,
        c.WGPUVertexFormat_Float16x2 => dc.DXGI_FORMAT_R16G16_FLOAT,
        c.WGPUVertexFormat_Float16x4 => dc.DXGI_FORMAT_R16G16B16A16_FLOAT,
        c.WGPUVertexFormat_Float32 => dc.DXGI_FORMAT_R32_FLOAT,
        c.WGPUVertexFormat_Float32x2 => dc.DXGI_FORMAT_R32G32_FLOAT,
        c.WGPUVertexFormat_Float32x3 => dc.DXGI_FORMAT_R32G32B32_FLOAT,
        c.WGPUVertexFormat_Float32x4 => dc.DXGI_FORMAT_R32G32B32A32_FLOAT,
        c.WGPUVertexFormat_Uint32 => dc.DXGI_FORMAT_R32_UINT,
        c.WGPUVertexFormat_Uint32x2 => dc.DXGI_FORMAT_R32G32_UINT,
        c.WGPUVertexFormat_Uint32x3 => dc.DXGI_FORMAT_R32G32B32_UINT,
        c.WGPUVertexFormat_Uint32x4 => dc.DXGI_FORMAT_R32G32B32A32_UINT,
        c.WGPUVertexFormat_Sint32 => dc.DXGI_FORMAT_R32_SINT,
        c.WGPUVertexFormat_Sint32x2 => dc.DXGI_FORMAT_R32G32_SINT,
        c.WGPUVertexFormat_Sint32x3 => dc.DXGI_FORMAT_R32G32B32_SINT,
        c.WGPUVertexFormat_Sint32x4 => dc.DXGI_FORMAT_R32G32B32A32_SINT,
        c.WGPUVertexFormat_Unorm10_10_10_2 => dc.DXGI_FORMAT_R10G10B10A2_UNORM,
        c.WGPUVertexFormat_Unorm8x4BGRA => dc.DXGI_FORMAT_B8G8R8A8_UNORM,
        else => dc.DXGI_FORMAT_UNKNOWN,
    };
}

/// The D3D12 blend factor of a valid `f`, for the colour channels or (`alpha`) the alpha channel, which D3D12 gives only the alpha
/// factors: there a colour factor is its alpha's, which is what WebGPU's means for alpha.
pub fn blendFactor(f: c.WGPUBlendFactor, alpha: bool) dc.D3D12_BLEND {
    return switch (f) {
        c.WGPUBlendFactor_Zero => dc.D3D12_BLEND_ZERO,
        c.WGPUBlendFactor_One => dc.D3D12_BLEND_ONE,
        c.WGPUBlendFactor_Src => if (alpha) dc.D3D12_BLEND_SRC_ALPHA else dc.D3D12_BLEND_SRC_COLOR,
        c.WGPUBlendFactor_OneMinusSrc => if (alpha) dc.D3D12_BLEND_INV_SRC_ALPHA else dc.D3D12_BLEND_INV_SRC_COLOR,
        c.WGPUBlendFactor_SrcAlpha => dc.D3D12_BLEND_SRC_ALPHA,
        c.WGPUBlendFactor_OneMinusSrcAlpha => dc.D3D12_BLEND_INV_SRC_ALPHA,
        c.WGPUBlendFactor_Dst => if (alpha) dc.D3D12_BLEND_DEST_ALPHA else dc.D3D12_BLEND_DEST_COLOR,
        c.WGPUBlendFactor_OneMinusDst => if (alpha) dc.D3D12_BLEND_INV_DEST_ALPHA else dc.D3D12_BLEND_INV_DEST_COLOR,
        c.WGPUBlendFactor_DstAlpha => dc.D3D12_BLEND_DEST_ALPHA,
        c.WGPUBlendFactor_OneMinusDstAlpha => dc.D3D12_BLEND_INV_DEST_ALPHA,
        c.WGPUBlendFactor_SrcAlphaSaturated => dc.D3D12_BLEND_SRC_ALPHA_SAT,
        c.WGPUBlendFactor_Constant => dc.D3D12_BLEND_BLEND_FACTOR,
        // The second source of dual-source blending, `SV_Target1`.
        c.WGPUBlendFactor_Src1 => if (alpha) dc.D3D12_BLEND_SRC1_ALPHA else dc.D3D12_BLEND_SRC1_COLOR,
        c.WGPUBlendFactor_OneMinusSrc1 => if (alpha) dc.D3D12_BLEND_INV_SRC1_ALPHA else dc.D3D12_BLEND_INV_SRC1_COLOR,
        c.WGPUBlendFactor_Src1Alpha => dc.D3D12_BLEND_SRC1_ALPHA,
        c.WGPUBlendFactor_OneMinusSrc1Alpha => dc.D3D12_BLEND_INV_SRC1_ALPHA,
        // OneMinusConstant; the core refuses every other.
        else => dc.D3D12_BLEND_INV_BLEND_FACTOR,
    };
}

/// The D3D12 blend operation of a valid `op` (defaults filled in).
pub fn blendOp(op: c.WGPUBlendOperation) dc.D3D12_BLEND_OP {
    return switch (op) {
        c.WGPUBlendOperation_Subtract => dc.D3D12_BLEND_OP_SUBTRACT,
        c.WGPUBlendOperation_ReverseSubtract => dc.D3D12_BLEND_OP_REV_SUBTRACT,
        c.WGPUBlendOperation_Min => dc.D3D12_BLEND_OP_MIN,
        c.WGPUBlendOperation_Max => dc.D3D12_BLEND_OP_MAX,
        else => dc.D3D12_BLEND_OP_ADD,
    };
}

/// The D3D12 comparison of a valid `f` (`Undefined` is `Always`).
pub fn compareFunc(f: c.WGPUCompareFunction) dc.D3D12_COMPARISON_FUNC {
    return switch (f) {
        c.WGPUCompareFunction_Never => dc.D3D12_COMPARISON_FUNC_NEVER,
        c.WGPUCompareFunction_Less => dc.D3D12_COMPARISON_FUNC_LESS,
        c.WGPUCompareFunction_Equal => dc.D3D12_COMPARISON_FUNC_EQUAL,
        c.WGPUCompareFunction_LessEqual => dc.D3D12_COMPARISON_FUNC_LESS_EQUAL,
        c.WGPUCompareFunction_Greater => dc.D3D12_COMPARISON_FUNC_GREATER,
        c.WGPUCompareFunction_NotEqual => dc.D3D12_COMPARISON_FUNC_NOT_EQUAL,
        c.WGPUCompareFunction_GreaterEqual => dc.D3D12_COMPARISON_FUNC_GREATER_EQUAL,
        else => dc.D3D12_COMPARISON_FUNC_ALWAYS,
    };
}

/// The D3D12 stencil operation of a valid `op` (`Undefined` is `Keep`).
pub fn stencilOp(op: c.WGPUStencilOperation) dc.D3D12_STENCIL_OP {
    return switch (op) {
        c.WGPUStencilOperation_Zero => dc.D3D12_STENCIL_OP_ZERO,
        c.WGPUStencilOperation_Replace => dc.D3D12_STENCIL_OP_REPLACE,
        c.WGPUStencilOperation_Invert => dc.D3D12_STENCIL_OP_INVERT,
        c.WGPUStencilOperation_IncrementClamp => dc.D3D12_STENCIL_OP_INCR_SAT,
        c.WGPUStencilOperation_DecrementClamp => dc.D3D12_STENCIL_OP_DECR_SAT,
        c.WGPUStencilOperation_IncrementWrap => dc.D3D12_STENCIL_OP_INCR,
        c.WGPUStencilOperation_DecrementWrap => dc.D3D12_STENCIL_OP_DECR,
        else => dc.D3D12_STENCIL_OP_KEEP,
    };
}

/// A topology as a draw records it, and its type, which the pipeline state is made with.
pub const Topology = struct { list: dc.D3D_PRIMITIVE_TOPOLOGY, kind: dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE };

/// The topology of a valid `t` (not `Undefined`).
pub fn topology(t: c.WGPUPrimitiveTopology) Topology {
    return switch (t) {
        c.WGPUPrimitiveTopology_PointList => .{ .list = dc.D3D_PRIMITIVE_TOPOLOGY_POINTLIST, .kind = dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_POINT },
        c.WGPUPrimitiveTopology_LineList => .{ .list = dc.D3D_PRIMITIVE_TOPOLOGY_LINELIST, .kind = dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_LINE },
        c.WGPUPrimitiveTopology_LineStrip => .{ .list = dc.D3D_PRIMITIVE_TOPOLOGY_LINESTRIP, .kind = dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_LINE },
        c.WGPUPrimitiveTopology_TriangleStrip => .{ .list = dc.D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP, .kind = dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE },
        else => .{ .list = dc.D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST, .kind = dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE },
    };
}

/// The D3D12 cull mode of a valid `WGPUCullMode` (`Undefined` is none).
pub fn cullMode(m: c.WGPUCullMode) dc.D3D12_CULL_MODE {
    return switch (m) {
        c.WGPUCullMode_Front => dc.D3D12_CULL_MODE_FRONT,
        c.WGPUCullMode_Back => dc.D3D12_CULL_MODE_BACK,
        else => dc.D3D12_CULL_MODE_NONE,
    };
}

/// The strip cut value of a pipeline that restarts strips (`restart`) with indices of `f`; none for a list.
pub fn cutValue(restart: bool, f: render_pipeline.IndexFormat) dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE {
    if (!restart) return dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_DISABLED;
    return if (f == .uint16) dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_0xFFFF else dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_0xFFFFFFFF;
}

fn stencilFace(f: c.WGPUStencilFaceState) dc.D3D12_DEPTH_STENCILOP_DESC {
    return .{ .StencilFailOp = stencilOp(f.failOp), .StencilDepthFailOp = stencilOp(f.depthFailOp), .StencilPassOp = stencilOp(f.passOp), .StencilFunc = compareFunc(f.compare) };
}

/// The bytecode of entry point `index` of `m`.
fn bytecode(m: *const hal.ShaderModule, index: usize) dc.D3D12_SHADER_BYTECODE {
    const bytes = m.d3d12.entries[index].bytes;
    return .{ .pShaderBytecode = bytes.ptr, .BytecodeLength = bytes.len };
}

/// The description of the pipeline state of `src` (valid), its input layout written into `elements`: every attribute of every
/// buffer, one blend description per target, the rasterizer's (depth clip on, as WebGPU's is), and the depth-stencil state, which
/// tests an aspect when the format has it as Vulkan's does.
pub fn renderDescription(src: *const render_pipeline.Source, elements: *[max_attributes]dc.D3D12_INPUT_ELEMENT_DESC) dc.D3D12_GRAPHICS_PIPELINE_STATE_DESC {
    var desc: dc.D3D12_GRAPHICS_PIPELINE_STATE_DESC = .{ .pRootSignature = src.layout.d3d12.root, .VS = bytecode(src.vs_module, src.vs.index), .SampleMask = src.sample_mask };
    if (src.fs_module) |m| desc.PS = bytecode(m, src.fs.index);
    var n: u32 = 0;
    for (src.buffers, 0..) |b, slot| for (render_pipeline.attributesOf(b)) |a| {
        const instance = b.stepMode == c.WGPUVertexStepMode_Instance;
        elements[n] = .{
            .SemanticName = vertex_semantic,
            .SemanticIndex = a.shaderLocation,
            .Format = vertexFormat(a.format),
            .InputSlot = @intCast(slot),
            .AlignedByteOffset = @intCast(a.offset),
            .InputSlotClass = if (instance) dc.D3D12_INPUT_CLASSIFICATION_PER_INSTANCE_DATA else dc.D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA,
            .InstanceDataStepRate = @intFromBool(instance),
        };
        n += 1;
    };
    desc.InputLayout = .{ .pInputElementDescs = elements, .NumElements = n };
    desc.BlendState.AlphaToCoverageEnable = @intFromBool(src.alpha_to_coverage);
    desc.BlendState.IndependentBlendEnable = 1;
    desc.NumRenderTargets = @intCast(src.targets.len);
    for (src.targets, 0..) |t, i| {
        desc.RTVFormats[i] = if (format.resolve(t.format, src.formats)) |r| @intCast(r.native) else dc.DXGI_FORMAT_UNKNOWN;
        const rt = &desc.BlendState.RenderTarget[i];
        rt.* = .{ .LogicOp = dc.D3D12_LOGIC_OP_NOOP, .RenderTargetWriteMask = @intCast(t.writeMask & 0xf), .SrcBlend = dc.D3D12_BLEND_ONE, .DestBlend = dc.D3D12_BLEND_ZERO, .BlendOp = dc.D3D12_BLEND_OP_ADD, .SrcBlendAlpha = dc.D3D12_BLEND_ONE, .DestBlendAlpha = dc.D3D12_BLEND_ZERO, .BlendOpAlpha = dc.D3D12_BLEND_OP_ADD };
        if (t.blend) |blend| {
            const color = render_pipeline.blendComponent(blend.*.color);
            const alpha = render_pipeline.blendComponent(blend.*.alpha);
            rt.BlendEnable = 1;
            rt.SrcBlend = blendFactor(color.srcFactor, false);
            rt.DestBlend = blendFactor(color.dstFactor, false);
            rt.BlendOp = blendOp(color.operation);
            rt.SrcBlendAlpha = blendFactor(alpha.srcFactor, true);
            rt.DestBlendAlpha = blendFactor(alpha.dstFactor, true);
            rt.BlendOpAlpha = blendOp(alpha.operation);
        }
    }
    desc.RasterizerState = .{
        .FillMode = dc.D3D12_FILL_MODE_SOLID,
        .CullMode = cullMode(src.cull),
        .FrontCounterClockwise = @intFromBool(!src.front_cw),
        // Unclipped depth (`depth_clip_control`); D3D12 clamps a fragment's depth into the viewport's range either way.
        .DepthClipEnable = @intFromBool(!src.unclipped_depth),
        .MultisampleEnable = @intFromBool(src.samples > 1),
    };
    if (src.depth_stencil) |ds| {
        const r = src.depth_resolved.?;
        desc.DSVFormat = @intCast(r.native);
        desc.RasterizerState.DepthBias = ds.*.depthBias;
        desc.RasterizerState.DepthBiasClamp = ds.*.depthBiasClamp;
        desc.RasterizerState.SlopeScaledDepthBias = ds.*.depthBiasSlopeScale;
        desc.DepthStencilState = .{
            .DepthEnable = @intFromBool(r.spec.aspects.depth),
            .DepthWriteMask = if (r.spec.aspects.depth and ds.*.depthWriteEnabled == c.WGPUOptionalBool_True) dc.D3D12_DEPTH_WRITE_MASK_ALL else dc.D3D12_DEPTH_WRITE_MASK_ZERO,
            .DepthFunc = if (r.spec.aspects.depth) compareFunc(ds.*.depthCompare) else dc.D3D12_COMPARISON_FUNC_ALWAYS,
            .StencilEnable = @intFromBool(r.spec.aspects.stencil),
            .StencilReadMask = @truncate(ds.*.stencilReadMask),
            .StencilWriteMask = @truncate(ds.*.stencilWriteMask),
            .FrontFace = stencilFace(ds.*.stencilFront),
            .BackFace = stencilFace(ds.*.stencilBack),
        };
    }
    desc.IBStripCutValue = cutValue(src.restart, src.strip_index orelse .uint32);
    desc.PrimitiveTopologyType = topology(src.topology).kind;
    desc.SampleDesc = .{ .Count = src.samples, .Quality = 0 };
    return desc;
}

/// The render pipeline of `src` (valid), made on `device` or taken from `lib`: one state, and a second cutting strips at `0xFFFF`
/// for a strip pipeline that names no strip index format. A failure leaves nothing behind.
pub fn createRenderPipeline(device: *dc.ID3D12Device, lib: Library, src: *const render_pipeline.Source) hal.Error!RenderPipeline {
    var elements: [max_attributes]dc.D3D12_INPUT_ELEMENT_DESC = undefined;
    var desc = renderDescription(src, &elements);
    const root_hash = src.layout.d3d12.root_hash;
    const state = try pipelineState(device, lib, &desc, root_hash);
    errdefer d3d.release(state);
    var out: RenderPipeline = .{
        .state = state,
        .root = src.layout.d3d12.root,
        .topology = topology(src.topology).list,
        .draw_constants = if (src.vs_module.d3d12.entries[src.vs.index].system == .draw) src.layout.d3d12.system else null,
    };
    for (src.buffers, 0..) |b, slot| out.strides[slot] = @intCast(b.arrayStride);
    if (src.restart and src.strip_index == null) {
        desc.IBStripCutValue = cutValue(true, .uint16);
        out.state16 = try pipelineState(device, lib, &desc, root_hash);
    }
    errdefer if (out.state16) |s| d3d.release(s);
    if (out.draw_constants) |param| {
        const draw = try commandSignature(device, .draw, out.root, param);
        errdefer d3d.release(draw);
        out.signatures = .{ draw, try commandSignature(device, .draw_indexed, out.root, param) };
    }
    return out;
}

/// Releases a render pipeline's state objects and command signatures.
pub fn destroyRenderPipeline(p: RenderPipeline) void {
    if (p.signatures) |list| for (list) |s| d3d.release(s);
    if (p.state16) |s| d3d.release(s);
    d3d.release(p.state);
}
