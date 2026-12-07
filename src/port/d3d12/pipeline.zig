//! D3D12's shader modules and compute pipelines (`docs/design/d3d12-backend.md`, "Shaders", "Binding model"). A module is a copy of
//! its DXIL containers, one per entry point in the reflection's order, with the system constants each reads; a compute pipeline is
//! the `ID3D12PipelineState` of one container over its layout's root signature, which the runtime checks the container's hash and
//! `PSV0` bindings against when it is made. A pipeline whose shader reads `num_workgroups` (`dxil.System.dispatch`) notes where the
//! root signature keeps the system constants, so that each dispatch sets them (`d3d12/commands.zig`).
const std = @import("std");
const abi = @import("shader_abi");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");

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
/// its shader reads `num_workgroups`.
pub const ComputePipeline = struct {
    state: *dc.ID3D12PipelineState,
    root: *dc.ID3D12RootSignature,
    dispatch_constants: ?u8,
};

/// The compute pipeline of entry point `index` of `module` over `layout`, made on `device`.
pub fn createComputePipeline(device: *dc.ID3D12Device, module: *const hal.ShaderModule, index: usize, layout: *const hal.PipelineLayout) hal.Error!ComputePipeline {
    const entry = module.d3d12.entries[index];
    const l = &layout.d3d12;
    var desc: dc.D3D12_COMPUTE_PIPELINE_STATE_DESC = .{ .pRootSignature = l.root };
    desc.CS = .{ .pShaderBytecode = entry.bytes.ptr, .BytecodeLength = entry.bytes.len };
    var raw: ?*anyopaque = null;
    try d3d.call(device, "CreateComputePipelineState", .{ &desc, &d3d.iid.ID3D12PipelineState, &raw });
    return .{ .state = @ptrCast(@alignCast(raw.?)), .root = l.root, .dispatch_constants = if (entry.system == .dispatch) l.system else null };
}

/// Releases a compute pipeline's state object.
pub fn destroyComputePipeline(p: ComputePipeline) void {
    d3d.release(p.state);
}
