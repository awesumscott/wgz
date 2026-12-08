//! D3D12's binding model (`docs/design/d3d12-backend.md`, "Binding model"): one root signature 1.1 per pipeline layout, with per
//! bind group a descriptor table of its buffers and textures and one of its samplers (each left out when empty), and the system
//! constants at `b0, space8`; no root descriptors. `@group` is the register space and `@binding` the register, per class: `b`
//! uniform buffers, `t` sampled textures, read-only storage buffers and read-only storage textures, `u` the writable storage
//! buffers and textures, `s` samplers.
//!
//! The device owns one shader-visible heap of views and one of samplers, bound once per command list. A bind group is a fixed range
//! of the view heap written once when it is made, and a range of the sampler heap that groups binding the same samplers share:
//! sampler descriptions are deduplicated per device (`SamplerCache`), and a group's sampler table is cached by its tuple of
//! samplers (`SamplerTables`). Binding a group is one `Set…RootDescriptorTable` per table. A full heap is `PoolFull`, which the
//! core reports as out of memory.
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const alloc = @import("../alloc.zig");
const object = @import("../object.zig");
const format = @import("../format.zig");
const layout = @import("../layout.zig");
const texture = @import("../texture.zig");
const d3d_format = @import("format.zig");
const d3d_texture = @import("texture.zig");

const dc = d3d.c;
const Allocator = std.mem.Allocator;

/// How many view descriptors the device's shader-visible heap holds: resource binding tier 1 and 2's limit, which the design caps
/// every tier at.
pub const view_capacity: u32 = 1_000_000;
/// How many sampler descriptors the device's shader-visible sampler heap holds: D3D12's limit.
pub const sampler_capacity: u32 = 2048;

/// The register space of the port's own constants.
pub const system_space: u32 = 8;
/// How many 32-bit system constants the root signature holds at `b0, space8`: a draw's first vertex and first instance, or a
/// dispatch's `num_workgroups`.
pub const system_constants: u32 = 3;
/// The register of the immediates in `system_space`, `b1`: as many root constants as WebGPU's 64 bytes of immediates, which a
/// layout with immediates holds whatever its own size.
pub const immediates_register: u32 = 1;
/// How many 32-bit root constants hold the immediates.
pub const immediate_constants: u32 = layout.max_immediate_size / 4;

/// One of the device's shader-visible heaps: its CPU and GPU starts and the slots its ranges come from.
pub const GpuHeap = struct {
    heap: *dc.ID3D12DescriptorHeap,
    cpu: dc.SIZE_T,
    gpu: u64,
    increment: u32,
    slots: alloc.Ranges,

    /// A shader-visible heap of `capacity` descriptors of `kind` on `device`. A failure leaves nothing behind.
    pub fn init(gpa: Allocator, device: *dc.ID3D12Device, kind: dc.D3D12_DESCRIPTOR_HEAP_TYPE, capacity: u32) (hal.Error || Allocator.Error)!GpuHeap {
        const desc: dc.D3D12_DESCRIPTOR_HEAP_DESC = .{ .Type = kind, .NumDescriptors = capacity, .Flags = dc.D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE };
        var raw: ?*anyopaque = null;
        try d3d.call(device, "CreateDescriptorHeap", .{ &desc, &d3d.iid.ID3D12DescriptorHeap, &raw });
        const heap: *dc.ID3D12DescriptorHeap = @ptrCast(@alignCast(raw.?));
        errdefer d3d.release(heap);
        var cpu: dc.D3D12_CPU_DESCRIPTOR_HANDLE = undefined;
        _ = d3d.invoke(heap, "GetCPUDescriptorHandleForHeapStart", .{&cpu});
        var gpu: dc.D3D12_GPU_DESCRIPTOR_HANDLE = undefined;
        _ = d3d.invoke(heap, "GetGPUDescriptorHandleForHeapStart", .{&gpu});
        return .{ .heap = heap, .cpu = cpu.ptr, .gpu = gpu.ptr, .increment = d3d.invoke(device, "GetDescriptorHandleIncrementSize", .{kind}), .slots = try .init(gpa, capacity) };
    }

    /// Releases the heap; nothing uses it any more.
    pub fn deinit(self: *GpuHeap) void {
        self.slots.deinit();
        d3d.release(self.heap);
    }

    /// The CPU handle of slot `slot`, which views are written through.
    pub fn cpuHandle(self: *const GpuHeap, slot: u32) dc.D3D12_CPU_DESCRIPTOR_HANDLE {
        return .{ .ptr = self.cpu + @as(dc.SIZE_T, slot) * self.increment };
    }

    /// The GPU handle of slot `slot`, which a descriptor table starts at.
    pub fn gpuHandle(self: *const GpuHeap, slot: u32) dc.D3D12_GPU_DESCRIPTOR_HANDLE {
        return .{ .ptr = self.gpu + @as(u64, slot) * self.increment };
    }

    /// A range of `count` slots (`PoolFull` with no room).
    pub fn take(self: *GpuHeap, count: u32) hal.Error!u32 {
        return @intCast(try self.slots.alloc(count, 1));
    }

    /// Frees the range of `count` slots at `start`.
    pub fn free(self: *GpuHeap, start: u32, count: u32) void {
        self.slots.free(start, count);
    }
};

// ---------------------------------------------------------------- layouts

/// Which table a binding's descriptor is in, and its kind of range.
pub fn rangeType(b: layout.Binding) dc.D3D12_DESCRIPTOR_RANGE_TYPE {
    return switch (b) {
        .buffer => |x| switch (x.kind) {
            .uniform => dc.D3D12_DESCRIPTOR_RANGE_TYPE_CBV,
            .read_only_storage => dc.D3D12_DESCRIPTOR_RANGE_TYPE_SRV,
            .storage => dc.D3D12_DESCRIPTOR_RANGE_TYPE_UAV,
        },
        .texture => dc.D3D12_DESCRIPTOR_RANGE_TYPE_SRV,
        // A read-only storage texture is an SRV, so that it shares a shader-resource state with sampled bindings of its texture.
        .storage_texture => |x| if (x.access == c.WGPUStorageTextureAccess_ReadOnly) dc.D3D12_DESCRIPTOR_RANGE_TYPE_SRV else dc.D3D12_DESCRIPTOR_RANGE_TYPE_UAV,
        .sampler => dc.D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER,
    };
}

/// A bind group layout: how many of its entries are views and how many samplers, the sizes of its two tables.
pub const BindGroupLayout = struct {
    views: u32,
    samplers: u32,

    /// The table sizes of `entries`: a binding array takes a descriptor per element.
    pub fn of(entries: []const layout.Entry) BindGroupLayout {
        var out: BindGroupLayout = .{ .views = 0, .samplers = 0 };
        for (entries) |e| {
            if (e.kind == .sampler) out.samplers += e.count else out.views += e.count;
        }
        return out;
    }
};

/// Where a group's tables are among a root signature's parameters.
pub const Tables = struct { views: ?u8 = null, samplers: ?u8 = null };

/// A pipeline layout: its root signature, where each group's tables are, where the system constants are, and where the
/// immediates are (null without).
pub const PipelineLayout = struct {
    root: *dc.ID3D12RootSignature,
    /// The hash of the root signature's serialised bytes, which names it in a pipeline state's key in the pipeline library.
    root_hash: u64 = 0,
    groups: [layout.max_groups]Tables = @splat(.{}),
    system: u8,
    immediates: ?u8 = null,
};

/// The parameters of the root signature of `groups` (each a group's entries), in `params`, their ranges in `ranges` (one per
/// entry, a binding array's of its count: registers from its binding on), and where each group's tables are in `tables`; returns how many parameters there are. Views take the data-volatile flag
/// of version 1.1, which keeps a buffer written between binding and execution correct; samplers can take no data flag. The system
/// constants follow the tables, and with `immediates` the root constants of the immediates come last.
pub fn rootParameters(groups: []const []const layout.Entry, params: []dc.D3D12_ROOT_PARAMETER1, ranges: []dc.D3D12_DESCRIPTOR_RANGE1, tables: *[layout.max_groups]Tables, immediates: bool) u8 {
    var p: u8 = 0;
    var r: usize = 0;
    for (groups, 0..) |entries, g| {
        tables[g] = .{};
        for ([_]bool{ false, true }) |samplers| {
            const first = r;
            var offset: u32 = 0;
            for (entries) |e| {
                if ((e.kind == .sampler) != samplers) continue;
                ranges[r] = .{
                    .RangeType = rangeType(e.kind),
                    .NumDescriptors = e.count,
                    .BaseShaderRegister = e.binding,
                    .RegisterSpace = @intCast(g),
                    .Flags = if (samplers) dc.D3D12_DESCRIPTOR_RANGE_FLAG_NONE else dc.D3D12_DESCRIPTOR_RANGE_FLAG_DATA_VOLATILE,
                    .OffsetInDescriptorsFromTableStart = offset,
                };
                offset += e.count;
                r += 1;
            }
            if (r == first) continue;
            params[p] = .{ .ParameterType = dc.D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE, .ShaderVisibility = dc.D3D12_SHADER_VISIBILITY_ALL };
            params[p].unnamed_0.DescriptorTable = .{ .NumDescriptorRanges = @intCast(r - first), .pDescriptorRanges = ranges[first..].ptr };
            if (samplers) tables[g].samplers = p else tables[g].views = p;
            p += 1;
        }
    }
    params[p] = .{ .ParameterType = dc.D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS, .ShaderVisibility = dc.D3D12_SHADER_VISIBILITY_ALL };
    params[p].unnamed_0.Constants = .{ .ShaderRegister = 0, .RegisterSpace = system_space, .Num32BitValues = system_constants };
    p += 1;
    if (!immediates) return p;
    params[p] = .{ .ParameterType = dc.D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS, .ShaderVisibility = dc.D3D12_SHADER_VISIBILITY_ALL };
    params[p].unnamed_0.Constants = .{ .ShaderRegister = immediates_register, .RegisterSpace = system_space, .Num32BitValues = immediate_constants };
    return p + 1;
}

/// The pipeline layout of `groups`, with the root constants of the immediates when `immediate_size` is not 0: its root signature,
/// serialized and made on `device`. A failure leaves nothing behind.
pub fn createPipelineLayout(gpa: Allocator, entry_points: *const d3d.Entry, device: *dc.ID3D12Device, groups: []const *layout.BindGroupLayout, immediate_size: u32) (hal.Error || error{OutOfMemory})!PipelineLayout {
    var lists: [layout.max_groups][]const layout.Entry = undefined;
    var total: usize = 0;
    for (groups, lists[0..groups.len]) |g, *l| {
        l.* = g.entries;
        total += g.entries.len;
    }
    const ranges = try gpa.alloc(dc.D3D12_DESCRIPTOR_RANGE1, total);
    defer gpa.free(ranges);
    var params: [2 * layout.max_groups + 2]dc.D3D12_ROOT_PARAMETER1 = undefined;
    var out: PipelineLayout = .{ .root = undefined, .system = 0 };
    const count = rootParameters(lists[0..groups.len], &params, ranges, &out.groups, immediate_size != 0);
    if (immediate_size != 0) {
        out.immediates = count - 1;
        out.system = count - 2;
    } else out.system = count - 1;
    var desc: dc.D3D12_VERSIONED_ROOT_SIGNATURE_DESC = .{ .Version = dc.D3D_ROOT_SIGNATURE_VERSION_1_1 };
    desc.unnamed_0.Desc_1_1 = .{ .NumParameters = count, .pParameters = &params, .Flags = dc.D3D12_ROOT_SIGNATURE_FLAG_ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT };
    var blob: [*c]dc.ID3DBlob = null;
    var errors: [*c]dc.ID3DBlob = null;
    const made = entry_points.serializeRootSignature(&desc, &blob, &errors);
    if (errors != null) d3d.release(errors);
    try d3d.check(made);
    defer d3d.release(blob);
    const bytes: [*]const u8 = @ptrCast(d3d.invoke(blob, "GetBufferPointer", .{}));
    out.root_hash = std.hash.Wyhash.hash(0, bytes[0..d3d.invoke(blob, "GetBufferSize", .{})]);
    var raw: ?*anyopaque = null;
    try d3d.call(device, "CreateRootSignature", .{ @as(dc.UINT, 0), d3d.invoke(blob, "GetBufferPointer", .{}), d3d.invoke(blob, "GetBufferSize", .{}), &d3d.iid.ID3D12RootSignature, &raw });
    out.root = @ptrCast(@alignCast(raw.?));
    return out;
}

// ---------------------------------------------------------------- samplers

/// A sampler: its description's index in the device's `SamplerCache`.
pub const Sampler = struct { id: u32 };

/// The D3D12 filter of a sampler's filters: anisotropic when it asks for more than one sample (WebGPU allows that only with every
/// filter linear), a comparison filter when it compares.
pub fn filterOf(d: *const c.WGPUSamplerDescriptor) dc.D3D12_FILTER {
    const reduction: u32 = if (d.compare != c.WGPUCompareFunction_Undefined) 1 else 0;
    if (d.maxAnisotropy > 1) return @intCast(0x55 | reduction << 7);
    const min: u32 = @intFromBool(d.minFilter == c.WGPUFilterMode_Linear);
    const mag: u32 = @intFromBool(d.magFilter == c.WGPUFilterMode_Linear);
    const mip: u32 = @intFromBool(d.mipmapFilter == c.WGPUMipmapFilterMode_Linear);
    return @intCast(min << 4 | mag << 2 | mip | reduction << 7);
}

/// The D3D12 address mode of `m` (`Undefined` is clamp to edge).
pub fn addressMode(m: c.WGPUAddressMode) dc.D3D12_TEXTURE_ADDRESS_MODE {
    return switch (m) {
        c.WGPUAddressMode_Repeat => dc.D3D12_TEXTURE_ADDRESS_MODE_WRAP,
        c.WGPUAddressMode_MirrorRepeat => dc.D3D12_TEXTURE_ADDRESS_MODE_MIRROR,
        else => dc.D3D12_TEXTURE_ADDRESS_MODE_CLAMP,
    };
}

/// The D3D12 comparison of `f` (`Never` for a sampler that does not compare, which D3D12 ignores).
pub fn comparison(f: c.WGPUCompareFunction) dc.D3D12_COMPARISON_FUNC {
    return switch (f) {
        c.WGPUCompareFunction_Less => dc.D3D12_COMPARISON_FUNC_LESS,
        c.WGPUCompareFunction_Equal => dc.D3D12_COMPARISON_FUNC_EQUAL,
        c.WGPUCompareFunction_LessEqual => dc.D3D12_COMPARISON_FUNC_LESS_EQUAL,
        c.WGPUCompareFunction_Greater => dc.D3D12_COMPARISON_FUNC_GREATER,
        c.WGPUCompareFunction_NotEqual => dc.D3D12_COMPARISON_FUNC_NOT_EQUAL,
        c.WGPUCompareFunction_GreaterEqual => dc.D3D12_COMPARISON_FUNC_GREATER_EQUAL,
        c.WGPUCompareFunction_Always => dc.D3D12_COMPARISON_FUNC_ALWAYS,
        else => dc.D3D12_COMPARISON_FUNC_NEVER,
    };
}

/// The `D3D12_SAMPLER_DESC` of `d`, a descriptor the core validated; anisotropy at most D3D12's 16.
pub fn samplerDesc(d: *const c.WGPUSamplerDescriptor) dc.D3D12_SAMPLER_DESC {
    return .{
        .Filter = filterOf(d),
        .AddressU = addressMode(d.addressModeU),
        .AddressV = addressMode(d.addressModeV),
        .AddressW = addressMode(d.addressModeW),
        .MipLODBias = 0,
        .MaxAnisotropy = @min(@max(d.maxAnisotropy, 1), dc.D3D12_MAX_MAXANISOTROPY),
        .ComparisonFunc = comparison(d.compare),
        .BorderColor = @splat(0),
        .MinLOD = d.lodMinClamp,
        .MaxLOD = d.lodMaxClamp,
    };
}

/// The device's sampler descriptions, each once with the samplers that have it. Samplers are made and destroyed with no core lock
/// held, so the cache guards itself.
pub const SamplerCache = struct {
    mutex: object.Mutex = .{},
    entries: std.ArrayList(Entry) = .empty,

    const Entry = struct { desc: dc.D3D12_SAMPLER_DESC, refs: u32 };

    /// The id of `desc`, counted once more: an entry with the same description, else a free one, else a new one.
    pub fn take(self: *SamplerCache, gpa: Allocator, wanted: dc.D3D12_SAMPLER_DESC) hal.Error!u32 {
        self.mutex.lock();
        defer self.mutex.unlock();
        var free: ?usize = null;
        for (self.entries.items, 0..) |*e, i| {
            if (e.refs != 0 and std.mem.eql(u8, std.mem.asBytes(&e.desc), std.mem.asBytes(&wanted))) {
                e.refs += 1;
                return @intCast(i);
            }
            if (e.refs == 0 and free == null) free = i;
        }
        const i = free orelse blk: {
            self.entries.append(gpa, undefined) catch return error.OutOfHostMemory;
            break :blk self.entries.items.len - 1;
        };
        self.entries.items[i] = .{ .desc = wanted, .refs = 1 };
        return @intCast(i);
    }

    /// Counts `id` once less.
    pub fn drop(self: *SamplerCache, id: u32) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.entries.items[id].refs -= 1;
    }

    /// The description of `id`, which a sampler holds.
    pub fn desc(self: *SamplerCache, id: u32) dc.D3D12_SAMPLER_DESC {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.entries.items[id].desc;
    }

    /// How many descriptions samplers hold.
    pub fn live(self: *SamplerCache) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        var n: usize = 0;
        for (self.entries.items) |e| n += @intFromBool(e.refs != 0);
        return n;
    }

    /// Frees the cache; no sampler is left.
    pub fn deinit(self: *SamplerCache, gpa: Allocator) void {
        self.entries.deinit(gpa);
    }
};

/// A range of the sampler heap holding one tuple of samplers, shared by every group that binds that tuple.
pub const SamplerTable = struct {
    key: []u32,
    /// The allocation `key` is the start of (the scratch's of the group that made the table), freed with the table.
    storage: []u32,
    start: u32,
    refs: u32,
    next: ?*SamplerTable,
};

/// The device's sampler tables, guarded by the device mutex (groups are made and destroyed under it).
pub const SamplerTables = struct {
    first: ?*SamplerTable = null,

    /// The table of `key`, counted once more, or null when there is none.
    pub fn find(self: *SamplerTables, key: []const u32) ?*SamplerTable {
        var it = self.first;
        while (it) |tab| : (it = tab.next) {
            if (std.mem.eql(u32, tab.key, key)) {
                tab.refs += 1;
                return tab;
            }
        }
        return null;
    }

    /// Adds `tab`, counted once.
    pub fn add(self: *SamplerTables, tab: *SamplerTable) void {
        tab.refs = 1;
        tab.next = self.first;
        self.first = tab;
    }

    /// Counts `tab` once less; returns whether that was the last, `tab` then being out of the list.
    pub fn drop(self: *SamplerTables, tab: *SamplerTable) bool {
        tab.refs -= 1;
        if (tab.refs != 0) return false;
        // A table counted is in the list.
        var link = &self.first;
        while (link.* != tab) link = &link.*.?.next;
        link.* = tab.next;
        return true;
    }
};

// ---------------------------------------------------------------- bind groups

/// A bind group: its range of the view heap, and its sampler table.
pub const BindGroup = struct {
    views: u32,
    view_count: u32,
    samplers: ?*SamplerTable,
};

/// What making a group needs that is allocated before the device mutex is taken: a sampler table and its key, used when no table
/// of the group's samplers exists yet.
pub const Scratch = struct {
    table: *SamplerTable,
    key: []u32,
    /// Whether `table` went into the device's tables (it is then not freed with the scratch).
    used: bool = false,
};

/// Room for a group of `count` bindings.
pub fn scratch(gpa: Allocator, count: usize) Allocator.Error!*Scratch {
    const s = try gpa.create(Scratch);
    errdefer gpa.destroy(s);
    const table = try gpa.create(SamplerTable);
    errdefer gpa.destroy(table);
    s.* = .{ .table = table, .key = try gpa.alloc(u32, count) };
    return s;
}

/// Frees what `scratch` allocated but a table it gave.
pub fn freeScratch(gpa: Allocator, s: *Scratch) void {
    if (!s.used) {
        gpa.free(s.key);
        gpa.destroy(s.table);
    }
    gpa.destroy(s);
}

const usage_attachment: u64 = c.WGPUTextureUsage_RenderAttachment;

/// The constant-buffer view of `size` bytes at `offset` of `buf`: its size rounded up to 256 bytes (a buffer is a multiple of 256
/// wide, and a uniform binding's offset a multiple of 256, so the view stays inside it).
pub fn cbvDesc(address: u64, offset: u64, size: u64) dc.D3D12_CONSTANT_BUFFER_VIEW_DESC {
    return .{ .BufferLocation = address + offset, .SizeInBytes = @intCast(std.mem.alignForward(u64, size, 256)) };
}

/// The raw shader-resource view of `size` bytes at `offset` (a read-only storage buffer), in 4-byte elements.
pub fn rawSrvDesc(offset: u64, size: u64) dc.D3D12_SHADER_RESOURCE_VIEW_DESC {
    var desc: dc.D3D12_SHADER_RESOURCE_VIEW_DESC = .{ .Format = dc.DXGI_FORMAT_R32_TYPELESS, .ViewDimension = dc.D3D12_SRV_DIMENSION_BUFFER, .Shader4ComponentMapping = default_mapping };
    desc.unnamed_0.Buffer = .{ .FirstElement = offset / 4, .NumElements = @intCast(size / 4), .StructureByteStride = 0, .Flags = dc.D3D12_BUFFER_SRV_FLAG_RAW };
    return desc;
}

/// The raw unordered-access view of `size` bytes at `offset` (a storage buffer), in 4-byte elements.
pub fn rawUavDesc(offset: u64, size: u64) dc.D3D12_UNORDERED_ACCESS_VIEW_DESC {
    var desc: dc.D3D12_UNORDERED_ACCESS_VIEW_DESC = .{ .Format = dc.DXGI_FORMAT_R32_TYPELESS, .ViewDimension = dc.D3D12_UAV_DIMENSION_BUFFER };
    desc.unnamed_0.Buffer = .{ .FirstElement = offset / 4, .NumElements = @intCast(size / 4), .StructureByteStride = 0, .CounterOffsetInBytes = 0, .Flags = dc.D3D12_BUFFER_UAV_FLAG_RAW };
    return desc;
}

/// Each component from itself: `D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING`.
pub const default_mapping: u32 = mapping(0, 1, 2, 3);
/// A stencil plane read as WebGPU reads it: its value (D3D12's second component) first, then 0, 0, 1.
pub const stencil_mapping: u32 = mapping(1, 4, 4, 5);

/// `D3D12_ENCODE_SHADER_4_COMPONENT_MAPPING`: each output component's source (0 to 3 a component, 4 zero, 5 one).
fn mapping(r: u32, g: u32, b: u32, a: u32) u32 {
    return r | g << 3 | b << 6 | a << 9 | 1 << 12;
}

/// The shader-resource view of the view `info` of `tex`: its dimension, the format its aspect is read as, its mips and layers.
/// The view an unbound element of a binding array is: a null 2D texture view, which reads zero.
pub const null_srv_desc: dc.D3D12_SHADER_RESOURCE_VIEW_DESC = .{
    .Format = dc.DXGI_FORMAT_R8G8B8A8_UNORM,
    .ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURE2D,
    .Shader4ComponentMapping = default_mapping,
    .unnamed_0 = .{ .Texture2D = .{ .MipLevels = 1 } },
};

/// The sampler an unbound element of a sampler binding array is: WebGPU's default descriptor's. D3D12 has no null sampler, and the
/// element's texture is null anyway when nothing is bound beside it.
pub const default_sampler_desc: c.WGPUSamplerDescriptor = .{ .lodMaxClamp = 32, .maxAnisotropy = 1 };

pub fn textureSrvDesc(tex: *const d3d_texture.Texture, info: texture.ViewInfo) dc.D3D12_SHADER_RESOURCE_VIEW_DESC {
    const plane: u32 = if (info.aspect == .stencil and d3d_format.planes(tex.view_format) == 2) 1 else 0;
    var desc: dc.D3D12_SHADER_RESOURCE_VIEW_DESC = .{
        .Format = d3d_format.shaderFormat(tex.view_format, info.aspect),
        .Shader4ComponentMapping = if (plane == 1) stencil_mapping else default_mapping,
    };
    const u = &desc.unnamed_0;
    switch (info.dimension) {
        c.WGPUTextureViewDimension_1D => {
            desc.ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURE1D;
            u.Texture1D = .{ .MostDetailedMip = info.base_mip, .MipLevels = info.mip_count };
        },
        c.WGPUTextureViewDimension_3D => {
            desc.ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURE3D;
            u.Texture3D = .{ .MostDetailedMip = info.base_mip, .MipLevels = info.mip_count };
        },
        c.WGPUTextureViewDimension_Cube, c.WGPUTextureViewDimension_CubeArray => {
            desc.ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURECUBEARRAY;
            u.TextureCubeArray = .{ .MostDetailedMip = info.base_mip, .MipLevels = info.mip_count, .First2DArrayFace = info.base_layer, .NumCubes = info.layer_count / 6 };
            if (info.dimension == c.WGPUTextureViewDimension_Cube and info.base_layer == 0) {
                desc.ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURECUBE;
                u.TextureCube = .{ .MostDetailedMip = info.base_mip, .MipLevels = info.mip_count };
            }
        },
        else => if (tex.samples > 1) {
            desc.ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURE2DMS;
        } else if (info.dimension == c.WGPUTextureViewDimension_2D and !tex.layered()) {
            desc.ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURE2D;
            u.Texture2D = .{ .MostDetailedMip = info.base_mip, .MipLevels = info.mip_count, .PlaneSlice = plane };
        } else {
            desc.ViewDimension = dc.D3D12_SRV_DIMENSION_TEXTURE2DARRAY;
            u.Texture2DArray = .{ .MostDetailedMip = info.base_mip, .MipLevels = info.mip_count, .FirstArraySlice = info.base_layer, .ArraySize = info.layer_count, .PlaneSlice = plane };
        },
    }
    return desc;
}

/// The unordered-access view of the storage view `info` of `tex`: one mip, its layers (every depth slice of a 3D one).
pub fn textureUavDesc(tex: *const d3d_texture.Texture, info: texture.ViewInfo) dc.D3D12_UNORDERED_ACCESS_VIEW_DESC {
    var desc: dc.D3D12_UNORDERED_ACCESS_VIEW_DESC = .{ .Format = tex.view_format };
    const u = &desc.unnamed_0;
    switch (info.dimension) {
        c.WGPUTextureViewDimension_1D => {
            desc.ViewDimension = dc.D3D12_UAV_DIMENSION_TEXTURE1D;
            u.Texture1D = .{ .MipSlice = info.base_mip };
        },
        c.WGPUTextureViewDimension_3D => {
            desc.ViewDimension = dc.D3D12_UAV_DIMENSION_TEXTURE3D;
            u.Texture3D = .{ .MipSlice = info.base_mip, .FirstWSlice = 0, .WSize = std.math.maxInt(u32) };
        },
        else => if (info.dimension == c.WGPUTextureViewDimension_2D and !tex.layered()) {
            desc.ViewDimension = dc.D3D12_UAV_DIMENSION_TEXTURE2D;
            u.Texture2D = .{ .MipSlice = info.base_mip, .PlaneSlice = 0 };
        } else {
            desc.ViewDimension = dc.D3D12_UAV_DIMENSION_TEXTURE2DARRAY;
            u.Texture2DArray = .{ .MipSlice = info.base_mip, .FirstArraySlice = info.base_layer, .ArraySize = info.layer_count, .PlaneSlice = 0 };
        },
    }
    return desc;
}

// ---------------------------------------------------------------- tests

const t = std.testing;

fn entry(binding: u32, kind: layout.Binding) layout.Entry {
    return .{ .binding = binding, .visibility = c.WGPUShaderStage_Compute, .kind = kind };
}

const uniform: layout.Binding = .{ .buffer = .{ .kind = .uniform, .min_size = 0 } };
const storage: layout.Binding = .{ .buffer = .{ .kind = .storage, .min_size = 0 } };
const read_only: layout.Binding = .{ .buffer = .{ .kind = .read_only_storage, .min_size = 0 } };
const sampler: layout.Binding = .{ .sampler = .filtering };
const sampled: layout.Binding = .{ .texture = .{ .sample_type = c.WGPUTextureSampleType_Float, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false } };
const storage_texture: layout.Binding = .{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_RGBA8Unorm, .dimension = c.WGPUTextureViewDimension_2D } };

test "each binding is in its class's range: b uniform buffers, t sampled textures and read-only storage, u storage, s samplers" {
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_CBV), rangeType(uniform));
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_SRV), rangeType(read_only));
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_UAV), rangeType(storage));
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_SRV), rangeType(sampled));
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_UAV), rangeType(storage_texture));
    const read_only_texture: layout.Binding = .{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_ReadOnly, .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D } };
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_SRV), rangeType(read_only_texture));
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER), rangeType(sampler));
    try t.expectEqual(BindGroupLayout{ .views = 2, .samplers = 1 }, BindGroupLayout.of(&.{ entry(0, uniform), entry(1, sampler), entry(4, sampled) }));
}

test "a root signature has per group a view table and a sampler table, each left out when empty, then the system constants" {
    const g0 = [_]layout.Entry{ entry(0, uniform), entry(1, sampler), entry(3, storage), entry(7, sampler) };
    const g1 = [_]layout.Entry{entry(2, sampler)};
    const g2 = [_]layout.Entry{};
    const g3 = [_]layout.Entry{ entry(5, read_only), entry(6, storage_texture) };
    var params: [2 * layout.max_groups + 1]dc.D3D12_ROOT_PARAMETER1 = undefined;
    var ranges: [7]dc.D3D12_DESCRIPTOR_RANGE1 = undefined;
    var tables: [layout.max_groups]Tables = undefined;
    const n = rootParameters(&.{ &g0, &g1, &g2, &g3 }, &params, &ranges, &tables, false);
    try t.expectEqual(@as(u8, 5), n);
    try t.expectEqual(Tables{ .views = 0, .samplers = 1 }, tables[0]);
    try t.expectEqual(Tables{ .views = null, .samplers = 2 }, tables[1]);
    try t.expectEqual(Tables{}, tables[2]);
    try t.expectEqual(Tables{ .views = 3, .samplers = null }, tables[3]);
    // Group 0's views: b0 and u3 of space 0, one descriptor each, at offsets 0 and 1, data volatile.
    const views = params[0].unnamed_0.DescriptorTable;
    try t.expectEqual(@as(dc.UINT, 2), views.NumDescriptorRanges);
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_TYPE, dc.D3D12_DESCRIPTOR_RANGE_TYPE_UAV), views.pDescriptorRanges[1].RangeType);
    try t.expectEqual(@as(dc.UINT, 3), views.pDescriptorRanges[1].BaseShaderRegister);
    try t.expectEqual(@as(dc.UINT, 1), views.pDescriptorRanges[1].OffsetInDescriptorsFromTableStart);
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_FLAGS, dc.D3D12_DESCRIPTOR_RANGE_FLAG_DATA_VOLATILE), views.pDescriptorRanges[0].Flags);
    // Its samplers: s1 and s7, no data flag. Group 1's sampler is s2 of space 1; group 3's views are in space 3.
    const samplers = params[1].unnamed_0.DescriptorTable;
    try t.expectEqual(@as(dc.UINT, 7), samplers.pDescriptorRanges[1].BaseShaderRegister);
    try t.expectEqual(@as(dc.D3D12_DESCRIPTOR_RANGE_FLAGS, dc.D3D12_DESCRIPTOR_RANGE_FLAG_NONE), samplers.pDescriptorRanges[0].Flags);
    try t.expectEqual(@as(dc.UINT, 1), params[2].unnamed_0.DescriptorTable.pDescriptorRanges[0].RegisterSpace);
    try t.expectEqual(@as(dc.UINT, 3), params[3].unnamed_0.DescriptorTable.pDescriptorRanges[1].RegisterSpace);
    // The system constants: three words at b0, space 8.
    try t.expectEqual(@as(dc.D3D12_ROOT_PARAMETER_TYPE, dc.D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS), params[4].ParameterType);
    try t.expectEqual(dc.D3D12_ROOT_CONSTANTS{ .ShaderRegister = 0, .RegisterSpace = 8, .Num32BitValues = 3 }, params[4].unnamed_0.Constants);
}

test "a sampler's filter, address modes, comparison and anisotropy" {
    var d: c.WGPUSamplerDescriptor = .{ .lodMinClamp = 1, .lodMaxClamp = 4, .maxAnisotropy = 1 };
    try t.expectEqual(@as(dc.D3D12_FILTER, dc.D3D12_FILTER_MIN_MAG_MIP_POINT), filterOf(&d));
    d.minFilter = c.WGPUFilterMode_Linear;
    d.magFilter = c.WGPUFilterMode_Linear;
    d.mipmapFilter = c.WGPUMipmapFilterMode_Linear;
    try t.expectEqual(@as(dc.D3D12_FILTER, dc.D3D12_FILTER_MIN_MAG_MIP_LINEAR), filterOf(&d));
    d.compare = c.WGPUCompareFunction_LessEqual;
    try t.expectEqual(@as(dc.D3D12_FILTER, dc.D3D12_FILTER_COMPARISON_MIN_MAG_MIP_LINEAR), filterOf(&d));
    d.maxAnisotropy = 32;
    try t.expectEqual(@as(dc.D3D12_FILTER, dc.D3D12_FILTER_COMPARISON_ANISOTROPIC), filterOf(&d));
    d.addressModeU = c.WGPUAddressMode_Repeat;
    d.addressModeV = c.WGPUAddressMode_MirrorRepeat;
    const s = samplerDesc(&d);
    try t.expectEqual(@as(dc.D3D12_TEXTURE_ADDRESS_MODE, dc.D3D12_TEXTURE_ADDRESS_MODE_WRAP), s.AddressU);
    try t.expectEqual(@as(dc.D3D12_TEXTURE_ADDRESS_MODE, dc.D3D12_TEXTURE_ADDRESS_MODE_MIRROR), s.AddressV);
    try t.expectEqual(@as(dc.D3D12_TEXTURE_ADDRESS_MODE, dc.D3D12_TEXTURE_ADDRESS_MODE_CLAMP), s.AddressW);
    try t.expectEqual(@as(dc.UINT, 16), s.MaxAnisotropy);
    try t.expectEqual(@as(dc.D3D12_COMPARISON_FUNC, dc.D3D12_COMPARISON_FUNC_LESS_EQUAL), s.ComparisonFunc);
    try t.expectEqual(@as(f32, 1), s.MinLOD);
    try t.expectEqual(@as(f32, 4), s.MaxLOD);
    const funcs = [_]c.WGPUCompareFunction{ c.WGPUCompareFunction_Undefined, c.WGPUCompareFunction_Never, c.WGPUCompareFunction_Less, c.WGPUCompareFunction_Equal, c.WGPUCompareFunction_Greater, c.WGPUCompareFunction_NotEqual, c.WGPUCompareFunction_GreaterEqual, c.WGPUCompareFunction_Always };
    const want = [_]c_int{ dc.D3D12_COMPARISON_FUNC_NEVER, dc.D3D12_COMPARISON_FUNC_NEVER, dc.D3D12_COMPARISON_FUNC_LESS, dc.D3D12_COMPARISON_FUNC_EQUAL, dc.D3D12_COMPARISON_FUNC_GREATER, dc.D3D12_COMPARISON_FUNC_NOT_EQUAL, dc.D3D12_COMPARISON_FUNC_GREATER_EQUAL, dc.D3D12_COMPARISON_FUNC_ALWAYS };
    for (funcs, want) |f, w| try t.expectEqual(@as(dc.D3D12_COMPARISON_FUNC, @intCast(w)), comparison(f));
}

test "the sampler cache keeps each description once, and gives an id no sampler holds to the next new one" {
    var cache: SamplerCache = .{};
    defer cache.deinit(t.allocator);
    const a = samplerDesc(&.{ .lodMaxClamp = 32, .maxAnisotropy = 1 });
    var b = a;
    b.MaxLOD = 8;
    const ia = try cache.take(t.allocator, a);
    try t.expectEqual(ia, try cache.take(t.allocator, a));
    const ib = try cache.take(t.allocator, b);
    try t.expect(ib != ia);
    try t.expectEqual(@as(usize, 2), cache.live());
    cache.drop(ia);
    cache.drop(ia);
    try t.expectEqual(@as(usize, 1), cache.live());
    try t.expectEqual(ib, try cache.take(t.allocator, b));
    try t.expectEqual(ia, try cache.take(t.allocator, a)); // a's id was free, and is taken again
    try t.expectEqual(@as(f32, 8), cache.desc(ib).MaxLOD);
}

test "sampler tables are found by their tuple and leave the list with their last group" {
    var tables: SamplerTables = .{};
    var k1 = [_]u32{ 1, 2 };
    var k2 = [_]u32{ 2, 1 };
    var a: SamplerTable = .{ .key = &k1, .storage = &k1, .start = 0, .refs = 0, .next = null };
    var b: SamplerTable = .{ .key = &k2, .storage = &k2, .start = 2, .refs = 0, .next = null };
    try t.expect(tables.find(&.{ 1, 2 }) == null);
    tables.add(&a);
    tables.add(&b);
    try t.expectEqual(&a, tables.find(&.{ 1, 2 }).?);
    try t.expectEqual(@as(u32, 2), a.refs);
    try t.expect(!tables.drop(&a));
    try t.expect(tables.drop(&a));
    try t.expect(tables.find(&.{ 1, 2 }) == null);
    try t.expect(tables.drop(&b));
    try t.expect(tables.first == null);
}

test "buffer views: a CBV rounded up to 256 bytes, raw SRVs and UAVs in 4-byte elements" {
    const cbv = cbvDesc(0x1000, 256, 100);
    try t.expectEqual(@as(u64, 0x1100), cbv.BufferLocation);
    try t.expectEqual(@as(dc.UINT, 256), cbv.SizeInBytes);
    const srv = rawSrvDesc(512, 64);
    try t.expectEqual(@as(u64, 128), srv.unnamed_0.Buffer.FirstElement);
    try t.expectEqual(@as(dc.UINT, 16), srv.unnamed_0.Buffer.NumElements);
    try t.expectEqual(@as(dc.D3D12_BUFFER_SRV_FLAGS, dc.D3D12_BUFFER_SRV_FLAG_RAW), srv.unnamed_0.Buffer.Flags);
    try t.expectEqual(@as(u32, 0x1688), default_mapping);
    const uav = rawUavDesc(256, 8);
    try t.expectEqual(@as(dc.UINT, 2), uav.unnamed_0.Buffer.NumElements);
    try t.expectEqual(@as(dc.D3D12_BUFFER_UAV_FLAGS, dc.D3D12_BUFFER_UAV_FLAG_RAW), uav.unnamed_0.Buffer.Flags);
}

fn viewInfo(dimension: c.WGPUTextureViewDimension, base_layer: u32, layers: u32, aspect: format.Aspect) texture.ViewInfo {
    return .{ .format = 0, .dimension = dimension, .base_mip = 1, .mip_count = 2, .base_layer = base_layer, .layer_count = layers, .aspect = aspect, .usage = 0 };
}

test "texture views: each dimension, a stencil plane read through its own format and mapping, a layer of an array" {
    var res: dc.ID3D12Resource = undefined;
    const flat: d3d_texture.Texture = .{ .resource = &res, .view_format = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .shape = .{ .mips = 3 } };
    const arr: d3d_texture.Texture = .{ .resource = &res, .view_format = dc.DXGI_FORMAT_D24_UNORM_S8_UINT, .shape = .{ .mips = 3, .layers = 12, .planes = 2 } };
    try t.expectEqual(@as(dc.D3D12_SRV_DIMENSION, dc.D3D12_SRV_DIMENSION_TEXTURE2D), textureSrvDesc(&flat, viewInfo(c.WGPUTextureViewDimension_2D, 0, 1, .all)).ViewDimension);
    const stencil = textureSrvDesc(&arr, viewInfo(c.WGPUTextureViewDimension_2D, 3, 1, .stencil));
    try t.expectEqual(@as(dc.D3D12_SRV_DIMENSION, dc.D3D12_SRV_DIMENSION_TEXTURE2DARRAY), stencil.ViewDimension);
    try t.expectEqual(@as(dc.UINT, 1), stencil.unnamed_0.Texture2DArray.PlaneSlice);
    try t.expectEqual(@as(dc.UINT, 3), stencil.unnamed_0.Texture2DArray.FirstArraySlice);
    try t.expectEqual(@as(dc.DXGI_FORMAT, dc.DXGI_FORMAT_X24_TYPELESS_G8_UINT), stencil.Format);
    try t.expectEqual(stencil_mapping, stencil.Shader4ComponentMapping);
    const depth = textureSrvDesc(&arr, viewInfo(c.WGPUTextureViewDimension_2DArray, 0, 12, .depth));
    try t.expectEqual(@as(dc.DXGI_FORMAT, dc.DXGI_FORMAT_R24_UNORM_X8_TYPELESS), depth.Format);
    try t.expectEqual(@as(dc.UINT, 0), depth.unnamed_0.Texture2DArray.PlaneSlice);
    try t.expectEqual(@as(dc.D3D12_SRV_DIMENSION, dc.D3D12_SRV_DIMENSION_TEXTURECUBE), textureSrvDesc(&arr, viewInfo(c.WGPUTextureViewDimension_Cube, 0, 6, .depth)).ViewDimension);
    const cubes = textureSrvDesc(&arr, viewInfo(c.WGPUTextureViewDimension_Cube, 6, 6, .depth));
    try t.expectEqual(@as(dc.D3D12_SRV_DIMENSION, dc.D3D12_SRV_DIMENSION_TEXTURECUBEARRAY), cubes.ViewDimension);
    try t.expectEqual(@as(dc.UINT, 6), cubes.unnamed_0.TextureCubeArray.First2DArrayFace);
    try t.expectEqual(@as(dc.UINT, 1), cubes.unnamed_0.TextureCubeArray.NumCubes);
    try t.expectEqual(@as(dc.D3D12_SRV_DIMENSION, dc.D3D12_SRV_DIMENSION_TEXTURE1D), textureSrvDesc(&flat, viewInfo(c.WGPUTextureViewDimension_1D, 0, 1, .all)).ViewDimension);
    try t.expectEqual(@as(dc.D3D12_SRV_DIMENSION, dc.D3D12_SRV_DIMENSION_TEXTURE3D), textureSrvDesc(&flat, viewInfo(c.WGPUTextureViewDimension_3D, 0, 1, .all)).ViewDimension);
    const ms: d3d_texture.Texture = .{ .resource = &res, .view_format = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .samples = 4 };
    try t.expectEqual(@as(dc.D3D12_SRV_DIMENSION, dc.D3D12_SRV_DIMENSION_TEXTURE2DMS), textureSrvDesc(&ms, viewInfo(c.WGPUTextureViewDimension_2D, 0, 1, .all)).ViewDimension);
    // Storage views: one mip; a layer of an array is a one-layer array, a 3D one every slice.
    try t.expectEqual(@as(dc.D3D12_UAV_DIMENSION, dc.D3D12_UAV_DIMENSION_TEXTURE2D), textureUavDesc(&flat, viewInfo(c.WGPUTextureViewDimension_2D, 0, 1, .all)).ViewDimension);
    const layer = textureUavDesc(&arr, viewInfo(c.WGPUTextureViewDimension_2D, 5, 1, .all));
    try t.expectEqual(@as(dc.D3D12_UAV_DIMENSION, dc.D3D12_UAV_DIMENSION_TEXTURE2DARRAY), layer.ViewDimension);
    try t.expectEqual(@as(dc.UINT, 5), layer.unnamed_0.Texture2DArray.FirstArraySlice);
    try t.expectEqual(@as(dc.UINT, 1), layer.unnamed_0.Texture2DArray.MipSlice);
    try t.expectEqual(@as(dc.D3D12_UAV_DIMENSION, dc.D3D12_UAV_DIMENSION_TEXTURE1D), textureUavDesc(&flat, viewInfo(c.WGPUTextureViewDimension_1D, 0, 1, .all)).ViewDimension);
    try t.expectEqual(std.math.maxInt(u32), textureUavDesc(&flat, viewInfo(c.WGPUTextureViewDimension_3D, 0, 1, .all)).unnamed_0.Texture3D.WSize);
}
