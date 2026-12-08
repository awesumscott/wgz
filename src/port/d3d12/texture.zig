//! D3D12's half of textures and views (`docs/design/d3d12-backend.md`, "Memory" and "Formats"): a texture is a placed resource in
//! an `ID3D12Heap` of the textures' or the render and depth textures' category, or a swapchain's back buffer; a view that can be
//! an attachment is a render-target or depth-stencil view in one of the device's CPU-only heaps, whose slots come from
//! `alloc.Ranges`. Shader views are written where they are bound (B5), from the view's description.
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const alloc = @import("../alloc.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const texture = @import("../texture.zig");
const sync = @import("sync.zig");
const d3d_format = @import("format.zig");

const dc = d3d.c;
const Dxgi = d3d_format.Dxgi;

/// A texture's resource and what its subresources and views are made from.
pub const Texture = struct {
    resource: *dc.ID3D12Resource,
    /// The memory of a texture the device made; null for a swapchain's back buffer, which the swapchain owns.
    allocation: ?alloc.Allocation = null,
    /// How its subresources are numbered.
    shape: sync.Shape = .{},
    /// The format its views read it as (`d3d12/format.zig`, `view`).
    view_format: Dxgi,
    dimension: c.WGPUTextureDimension = c.WGPUTextureDimension_2D,
    samples: u32 = 1,

    /// Whether the device made it (and frees it), as opposed to a swapchain's back buffer it only names.
    pub fn owned(self: *const Texture) bool {
        return self.allocation != null;
    }

    /// Whether it has array layers to name (a 2D texture made with more than one).
    pub fn layered(self: *const Texture) bool {
        return self.shape.layers > 1;
    }
};

/// Which of the device's CPU-only heaps a view's descriptor is in.
pub const Heap = enum { none, rtv, dsv };

/// A view: the resource it names, and its render-target or depth-stencil view when it can be an attachment.
pub const TextureView = struct {
    resource: *dc.ID3D12Resource,
    heap: Heap = .rtv,
    slot: u32 = 0,
    handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE = .{},
    /// The subresource an attachment view shows (its first plane's), and how far its second plane's is from it.
    sub: u32 = 0,
    plane_stride: u32 = 0,
    /// A depth-stencil view's description, from which a pass that holds an aspect read-only writes the read-only view it sets.
    dsv: dc.D3D12_DEPTH_STENCIL_VIEW_DESC = .{},
};

/// How many render-target views, and how many depth-stencil views, one heap of the device holds: one per back buffer of every
/// swapchain and one per attachment view, and the ones each clear and read-only pass borrow. A full heap takes another as big.
pub const rtv_capacity = 1024;
pub const dsv_capacity = 1024;

/// One of the device's kinds of CPU-only descriptors (render-target or depth-stencil views): a chain of heaps of `capacity`
/// descriptors each, which takes a heap more when every one is full, as WebGPU puts no bound on live views. Slot `s` is in heap
/// `s / capacity`. Guarded by the device mutex, as every view is made and freed under it.
pub const CpuHeap = struct {
    gpa: std.mem.Allocator,
    device: *dc.ID3D12Device,
    kind: dc.D3D12_DESCRIPTOR_HEAP_TYPE,
    capacity: u32,
    increment: u32,
    heaps: std.ArrayList(Block) = .empty,

    const Block = struct {
        heap: *dc.ID3D12DescriptorHeap,
        start: dc.SIZE_T,
        slots: alloc.Ranges,
    };

    /// Makes the first heap, of `capacity` descriptors of `kind` on `device`. A failure leaves nothing behind.
    pub fn init(gpa: std.mem.Allocator, device: *dc.ID3D12Device, kind: dc.D3D12_DESCRIPTOR_HEAP_TYPE, capacity: u32) (hal.Error || std.mem.Allocator.Error)!CpuHeap {
        var self: CpuHeap = .{ .gpa = gpa, .device = device, .kind = kind, .capacity = capacity, .increment = d3d.invoke(device, "GetDescriptorHandleIncrementSize", .{kind}) };
        errdefer self.heaps.deinit(gpa);
        try self.grow();
        return self;
    }

    /// Adds a heap. A failure leaves the chain as it was.
    fn grow(self: *CpuHeap) (hal.Error || std.mem.Allocator.Error)!void {
        try self.heaps.ensureUnusedCapacity(self.gpa, 1);
        const desc: dc.D3D12_DESCRIPTOR_HEAP_DESC = .{ .Type = self.kind, .NumDescriptors = self.capacity };
        var raw: ?*anyopaque = null;
        try d3d.call(self.device, "CreateDescriptorHeap", .{ &desc, &d3d.iid.ID3D12DescriptorHeap, &raw });
        const heap: *dc.ID3D12DescriptorHeap = @ptrCast(@alignCast(raw.?));
        errdefer d3d.release(heap);
        var start: dc.D3D12_CPU_DESCRIPTOR_HANDLE = undefined;
        _ = d3d.invoke(heap, "GetCPUDescriptorHandleForHeapStart", .{&start});
        self.heaps.appendAssumeCapacity(.{ .heap = heap, .start = start.ptr, .slots = try .init(self.gpa, self.capacity) });
    }

    /// Releases the heaps; every view in them is gone.
    pub fn deinit(self: *CpuHeap) void {
        for (self.heaps.items) |*h| {
            h.slots.deinit();
            d3d.release(h.heap);
        }
        self.heaps.deinit(self.gpa);
    }

    /// The handle of slot `slot`.
    pub fn handle(self: *const CpuHeap, slot: u32) dc.D3D12_CPU_DESCRIPTOR_HANDLE {
        const h = &self.heaps.items[slot / self.capacity];
        return .{ .ptr = h.start + @as(dc.SIZE_T, slot % self.capacity) * self.increment };
    }

    /// A free slot, in a new heap when every one is full (`OutOfHostMemory` or the heap's creation failure when it cannot be had).
    pub fn take(self: *CpuHeap) hal.Error!u32 {
        for (self.heaps.items, 0..) |*h, i| {
            const at = h.slots.alloc(1, 1) catch continue;
            return @intCast(i * self.capacity + at);
        }
        self.grow() catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfHostMemory,
            else => |x| x,
        };
        const last = self.heaps.items.len - 1;
        return @intCast(last * self.capacity + try self.heaps.items[last].slots.alloc(1, 1));
    }

    /// Frees slot `slot`.
    pub fn free(self: *CpuHeap, slot: u32) void {
        self.heaps.items[slot / self.capacity].slots.free(slot % self.capacity, 1);
    }

    /// The slots free in all the heaps.
    pub fn freeCount(self: *const CpuHeap) u64 {
        var n: u64 = 0;
        for (self.heaps.items) |*h| n += h.slots.freeCount();
        return n;
    }

    /// A render-target view of mip `mip` of the 2D `resource` (a back buffer), its texels read as `f`, in a new slot.
    pub fn make(self: *CpuHeap, device: *dc.ID3D12Device, resource: *dc.ID3D12Resource, f: Dxgi, mip: u32) hal.Error!TextureView {
        const slot = try self.take();
        const h = self.handle(slot);
        var desc: dc.D3D12_RENDER_TARGET_VIEW_DESC = .{ .Format = f, .ViewDimension = dc.D3D12_RTV_DIMENSION_TEXTURE2D };
        desc.unnamed_0.Texture2D = .{ .MipSlice = mip, .PlaneSlice = 0 };
        d3d.invoke(device, "CreateRenderTargetView", .{ resource, &desc, h });
        return .{ .resource = resource, .heap = .rtv, .slot = slot, .handle = h };
    }
};

/// The DXGI format a texture of `r` is viewed as (`format.Resolved.native`).
pub fn viewFormat(r: format.Resolved) Dxgi {
    return @intCast(r.native);
}

const usage_storage: u64 = c.WGPUTextureUsage_StorageBinding;
const usage_attachment: u64 = c.WGPUTextureUsage_RenderAttachment;

/// The resource description of a texture of `info` made of `r`: a colour texture that can be an attachment is a render target, a
/// depth texture always a depth-stencil one (so that it is zero-filled by a clear), a storage texture an unordered-access one.
pub fn description(info: texture.Info, r: format.Resolved) dc.D3D12_RESOURCE_DESC {
    const v = viewFormat(r);
    var flags: dc.D3D12_RESOURCE_FLAGS = dc.D3D12_RESOURCE_FLAG_NONE;
    if (d3d_format.isDepth(v)) {
        flags |= dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL;
    } else if (info.usage & usage_attachment != 0) flags |= dc.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    if (info.usage & usage_storage != 0) flags |= dc.D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    return .{
        .Dimension = switch (info.dimension) {
            c.WGPUTextureDimension_1D => dc.D3D12_RESOURCE_DIMENSION_TEXTURE1D,
            c.WGPUTextureDimension_3D => dc.D3D12_RESOURCE_DIMENSION_TEXTURE3D,
            else => dc.D3D12_RESOURCE_DIMENSION_TEXTURE2D,
        },
        .Alignment = 0,
        .Width = info.width,
        .Height = if (info.dimension == c.WGPUTextureDimension_1D) 1 else info.height,
        .DepthOrArraySize = @intCast(info.depth_or_layers),
        .MipLevels = @intCast(info.mip_levels),
        .Format = d3d_format.resource(v),
        .SampleDesc = .{ .Count = info.sample_count, .Quality = 0 },
        .Layout = dc.D3D12_TEXTURE_LAYOUT_UNKNOWN,
        .Flags = flags,
    };
}

/// Whether a texture of `desc` is a render or depth target, which heap tier 1 keeps apart from the other textures.
pub fn isTarget(desc: *const dc.D3D12_RESOURCE_DESC) bool {
    return desc.Flags & (dc.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL) != 0;
}

/// The texture of `info` made of `r` on `resource` (in `allocation`), with its subresources' shape.
pub fn of(resource: *dc.ID3D12Resource, allocation: ?alloc.Allocation, info: texture.Info, r: format.Resolved) Texture {
    const v = viewFormat(r);
    return .{
        .resource = resource,
        .allocation = allocation,
        .shape = .{ .mips = info.mip_levels, .layers = info.layers(), .planes = d3d_format.planes(v) },
        .view_format = v,
        .dimension = info.dimension,
        .samples = info.sample_count,
    };
}

/// The render-target view of mip `mip`, layers `first` to `first + count`, of `tex`: every depth slice of a 3D texture's mip.
pub fn rtvDesc(tex: *const Texture, mip: u32, first: u32, count: u32) dc.D3D12_RENDER_TARGET_VIEW_DESC {
    var desc: dc.D3D12_RENDER_TARGET_VIEW_DESC = .{ .Format = tex.view_format };
    if (tex.samples > 1) {
        desc.ViewDimension = dc.D3D12_RTV_DIMENSION_TEXTURE2DMS;
    } else if (tex.dimension == c.WGPUTextureDimension_3D) {
        desc.ViewDimension = dc.D3D12_RTV_DIMENSION_TEXTURE3D;
        desc.unnamed_0.Texture3D = .{ .MipSlice = mip, .FirstWSlice = 0, .WSize = std.math.maxInt(u32) };
    } else if (tex.layered()) {
        desc.ViewDimension = dc.D3D12_RTV_DIMENSION_TEXTURE2DARRAY;
        desc.unnamed_0.Texture2DArray = .{ .MipSlice = mip, .FirstArraySlice = first, .ArraySize = count, .PlaneSlice = 0 };
    } else {
        desc.ViewDimension = dc.D3D12_RTV_DIMENSION_TEXTURE2D;
        desc.unnamed_0.Texture2D = .{ .MipSlice = mip, .PlaneSlice = 0 };
    }
    return desc;
}

/// The depth-stencil view of mip `mip`, layers `first` to `first + count`, of `tex`.
pub fn dsvDesc(tex: *const Texture, mip: u32, first: u32, count: u32) dc.D3D12_DEPTH_STENCIL_VIEW_DESC {
    var desc: dc.D3D12_DEPTH_STENCIL_VIEW_DESC = .{ .Format = tex.view_format };
    if (tex.samples > 1) {
        desc.ViewDimension = dc.D3D12_DSV_DIMENSION_TEXTURE2DMS;
    } else if (tex.layered()) {
        desc.ViewDimension = dc.D3D12_DSV_DIMENSION_TEXTURE2DARRAY;
        desc.unnamed_0.Texture2DArray = .{ .MipSlice = mip, .FirstArraySlice = first, .ArraySize = count };
    } else {
        desc.ViewDimension = dc.D3D12_DSV_DIMENSION_TEXTURE2D;
        desc.unnamed_0.Texture2D = .{ .MipSlice = mip };
    }
    return desc;
}

/// The view of `info` on `tex`: with a render-target or depth-stencil view in `rtvs` or `dsvs` when it can be an attachment (a 2D
/// view of one mip and layer whose usage has `RENDER_ATTACHMENT`), else just the resource.
pub fn createView(rtvs: *CpuHeap, dsvs: *CpuHeap, device: *dc.ID3D12Device, tex: *const Texture, info: texture.ViewInfo) hal.Error!TextureView {
    const attachment = info.usage & usage_attachment != 0 and info.mip_count == 1 and info.layer_count == 1 and tex.dimension == c.WGPUTextureDimension_2D;
    if (!attachment) return .{ .resource = tex.resource, .heap = .none };
    if (d3d_format.isDepth(tex.view_format)) {
        const slot = try dsvs.take();
        const h = dsvs.handle(slot);
        const desc = dsvDesc(tex, info.base_mip, info.base_layer, 1);
        d3d.invoke(device, "CreateDepthStencilView", .{ tex.resource, &desc, h });
        return .{ .resource = tex.resource, .heap = .dsv, .slot = slot, .handle = h, .sub = tex.shape.index(info.base_mip, info.base_layer, 0), .plane_stride = tex.shape.mips * tex.shape.layers, .dsv = desc };
    }
    const slot = try rtvs.take();
    const h = rtvs.handle(slot);
    const desc = rtvDesc(tex, info.base_mip, info.base_layer, 1);
    d3d.invoke(device, "CreateRenderTargetView", .{ tex.resource, &desc, h });
    return .{ .resource = tex.resource, .heap = .rtv, .slot = slot, .handle = h, .sub = tex.shape.index(info.base_mip, info.base_layer, 0) };
}

/// Frees the descriptor of `view`, if it has one.
pub fn destroyView(rtvs: *CpuHeap, dsvs: *CpuHeap, view: TextureView) void {
    switch (view.heap) {
        .none => {},
        .rtv => rtvs.free(view.slot),
        .dsv => dsvs.free(view.slot),
    }
}

// ---------------------------------------------------------------- tests

const t = std.testing;

fn infoOf(dimension: c.WGPUTextureDimension, depth_or_layers: u32, usage: u64, samples: u32, f: c.WGPUTextureFormat) texture.Info {
    return .{ .dimension = dimension, .width = 8, .height = 4, .depth_or_layers = depth_or_layers, .mip_levels = if (samples == 1) 3 else 1, .sample_count = samples, .format = f, .usage = usage };
}

fn resolved(f: c.WGPUTextureFormat) format.Resolved {
    const s = format.spec(f).?;
    return .{ .spec = s, .native = d3d_format.view(f).?, .caps = .empty };
}

test "a texture's resource: its dimension, sizes and flags, a depth texture typeless and always a depth target" {
    const rgba = c.WGPUTextureFormat_RGBA8Unorm;
    const flat = description(infoOf(c.WGPUTextureDimension_2D, 6, c.WGPUTextureUsage_CopyDst, 1, rgba), resolved(rgba));
    try t.expectEqual(@as(dc.D3D12_RESOURCE_DIMENSION, dc.D3D12_RESOURCE_DIMENSION_TEXTURE2D), flat.Dimension);
    try t.expectEqual(@as(u16, 6), flat.DepthOrArraySize);
    try t.expectEqual(@as(u16, 3), flat.MipLevels);
    try t.expectEqual(@as(dc.D3D12_RESOURCE_FLAGS, dc.D3D12_RESOURCE_FLAG_NONE), flat.Flags);
    try t.expect(!isTarget(&flat));
    const target = description(infoOf(c.WGPUTextureDimension_2D, 1, usage_attachment | usage_storage, 4, rgba), resolved(rgba));
    try t.expectEqual(@as(dc.D3D12_RESOURCE_FLAGS, dc.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | dc.D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS), target.Flags);
    try t.expectEqual(@as(dc.UINT, 4), target.SampleDesc.Count);
    try t.expect(isTarget(&target));
    const line = description(infoOf(c.WGPUTextureDimension_1D, 1, c.WGPUTextureUsage_CopyDst, 1, rgba), resolved(rgba));
    try t.expectEqual(@as(dc.D3D12_RESOURCE_DIMENSION, dc.D3D12_RESOURCE_DIMENSION_TEXTURE1D), line.Dimension);
    try t.expectEqual(@as(dc.UINT, 1), line.Height);
    try t.expectEqual(@as(dc.D3D12_RESOURCE_DIMENSION, dc.D3D12_RESOURCE_DIMENSION_TEXTURE3D), description(infoOf(c.WGPUTextureDimension_3D, 5, 0, 1, rgba), resolved(rgba)).Dimension);
    const depth = description(infoOf(c.WGPUTextureDimension_2D, 1, c.WGPUTextureUsage_CopyDst, 1, c.WGPUTextureFormat_Depth32Float), resolved(c.WGPUTextureFormat_Depth32Float));
    try t.expectEqual(@as(Dxgi, dc.DXGI_FORMAT_R32_TYPELESS), depth.Format);
    try t.expectEqual(@as(dc.D3D12_RESOURCE_FLAGS, dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL), depth.Flags);
}

test "a texture's subresources count its mips, layers (one for 3D) and planes, and its attachment views name what they show" {
    var fake_resource: dc.ID3D12Resource = undefined;
    const ds = c.WGPUTextureFormat_Depth24PlusStencil8;
    const arr = of(&fake_resource, null, infoOf(c.WGPUTextureDimension_2D, 4, 0, 1, ds), resolved(ds));
    try t.expectEqual(sync.Shape{ .mips = 3, .layers = 4, .planes = 2 }, arr.shape);
    try t.expect(!arr.owned() and arr.layered());
    const d = dsvDesc(&arr, 1, 2, 1);
    try t.expectEqual(@as(dc.D3D12_DSV_DIMENSION, dc.D3D12_DSV_DIMENSION_TEXTURE2DARRAY), d.ViewDimension);
    try t.expectEqual(@as(dc.UINT, 2), d.unnamed_0.Texture2DArray.FirstArraySlice);
    try t.expectEqual(@as(Dxgi, dc.DXGI_FORMAT_D24_UNORM_S8_UINT), d.Format);
    const rgba = c.WGPUTextureFormat_RGBA8Unorm;
    const vol = of(&fake_resource, null, infoOf(c.WGPUTextureDimension_3D, 5, 0, 1, rgba), resolved(rgba));
    try t.expectEqual(@as(u32, 1), vol.shape.layers);
    const r3 = rtvDesc(&vol, 2, 0, 1);
    try t.expectEqual(@as(dc.D3D12_RTV_DIMENSION, dc.D3D12_RTV_DIMENSION_TEXTURE3D), r3.ViewDimension);
    try t.expectEqual(@as(dc.UINT, 2), r3.unnamed_0.Texture3D.MipSlice);
    const ms = of(&fake_resource, null, infoOf(c.WGPUTextureDimension_2D, 1, 0, 4, rgba), resolved(rgba));
    try t.expectEqual(@as(dc.D3D12_RTV_DIMENSION, dc.D3D12_RTV_DIMENSION_TEXTURE2DMS), rtvDesc(&ms, 0, 0, 1).ViewDimension);
    try t.expectEqual(@as(dc.D3D12_DSV_DIMENSION, dc.D3D12_DSV_DIMENSION_TEXTURE2DMS), dsvDesc(&ms, 0, 0, 1).ViewDimension);
    const flat = of(&fake_resource, null, infoOf(c.WGPUTextureDimension_2D, 1, 0, 1, rgba), resolved(rgba));
    try t.expectEqual(@as(dc.D3D12_RTV_DIMENSION, dc.D3D12_RTV_DIMENSION_TEXTURE2D), rtvDesc(&flat, 1, 0, 1).ViewDimension);
    try t.expectEqual(@as(dc.D3D12_DSV_DIMENSION, dc.D3D12_DSV_DIMENSION_TEXTURE2D), dsvDesc(&flat, 1, 0, 1).ViewDimension);
}
