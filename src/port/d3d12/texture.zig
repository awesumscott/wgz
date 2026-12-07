//! D3D12's half of textures and views (`docs/design/d3d12-backend.md`, "Device, adapters and surfaces"): until textures land
//! (B4) the only textures are a swapchain's back buffers, and a view is a render-target view in the device's CPU-only RTV heap,
//! whose slots come from `alloc.Ranges`.
const std = @import("std");
const d3d = @import("../d3d12.zig");
const alloc = @import("../alloc.zig");
const hal = @import("../hal.zig");
const format = @import("../format.zig");
const texture = @import("../texture.zig");

const dc = d3d.c;

/// A texture's resource and the render-target view that zero-fills it.
pub const Texture = struct {
    resource: *dc.ID3D12Resource,
    rtv: dc.D3D12_CPU_DESCRIPTOR_HANDLE,

    /// Whether the device made it: never yet, the only textures are a swapchain's back buffers (B4 makes the others).
    pub fn owned(_: *const Texture) bool {
        return false;
    }
};

/// A render-target view: its slot of the device's RTV heap, and the resource it names.
pub const TextureView = struct {
    resource: *dc.ID3D12Resource,
    slot: u32,
    handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE,
};

/// How many render-target views a device holds at once: one per back buffer of every swapchain and one per view.
pub const rtv_capacity = 1024;

/// The device's CPU-only heap of render-target views.
pub const RtvHeap = struct {
    heap: *dc.ID3D12DescriptorHeap,
    start: dc.SIZE_T,
    increment: u32,
    slots: alloc.Ranges,

    /// Makes the heap on `device`. A failure leaves nothing behind.
    pub fn init(gpa: std.mem.Allocator, device: *dc.ID3D12Device) (hal.Error || std.mem.Allocator.Error)!RtvHeap {
        const desc: dc.D3D12_DESCRIPTOR_HEAP_DESC = .{ .Type = dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV, .NumDescriptors = rtv_capacity };
        var raw: ?*anyopaque = null;
        try d3d.call(device, "CreateDescriptorHeap", .{ &desc, &d3d.iid.ID3D12DescriptorHeap, &raw });
        const heap: *dc.ID3D12DescriptorHeap = @ptrCast(@alignCast(raw.?));
        errdefer d3d.release(heap);
        var start: dc.D3D12_CPU_DESCRIPTOR_HANDLE = undefined;
        _ = d3d.invoke(heap, "GetCPUDescriptorHandleForHeapStart", .{&start});
        return .{
            .heap = heap,
            .start = start.ptr,
            .increment = d3d.invoke(device, "GetDescriptorHandleIncrementSize", .{dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV}),
            .slots = try .init(gpa, rtv_capacity),
        };
    }

    /// Releases the heap; every view in it is gone.
    pub fn deinit(self: *RtvHeap) void {
        self.slots.deinit();
        d3d.release(self.heap);
    }

    /// The handle of slot `slot`.
    pub fn handle(self: *const RtvHeap, slot: u32) dc.D3D12_CPU_DESCRIPTOR_HANDLE {
        return .{ .ptr = self.start + @as(dc.SIZE_T, slot) * self.increment };
    }

    /// A render-target view of mip `mip` of the 2D `resource`, its texels read as `f`, in a new slot (`PoolFull` with none left).
    pub fn make(self: *RtvHeap, device: *dc.ID3D12Device, resource: *dc.ID3D12Resource, f: dc.DXGI_FORMAT, mip: u32) hal.Error!TextureView {
        const slot: u32 = @intCast(try self.slots.alloc(1, 1));
        const h = self.handle(slot);
        var desc: dc.D3D12_RENDER_TARGET_VIEW_DESC = .{ .Format = f, .ViewDimension = dc.D3D12_RTV_DIMENSION_TEXTURE2D };
        desc.unnamed_0.Texture2D = .{ .MipSlice = mip, .PlaneSlice = 0 };
        d3d.invoke(device, "CreateRenderTargetView", .{ resource, &desc, h });
        return .{ .resource = resource, .slot = slot, .handle = h };
    }

    /// Frees the slot of `view`.
    pub fn free(self: *RtvHeap, view: TextureView) void {
        self.slots.free(view.slot, 1);
    }
};

/// The DXGI format a texture of `r` is viewed as (`format.Resolved.native`).
pub fn viewFormat(r: format.Resolved) dc.DXGI_FORMAT {
    return @intCast(r.native);
}

/// The view of `info` on `tex`: a render-target view of its base mip (every texture is a swapchain's render target before B4).
pub fn createView(rtvs: *RtvHeap, device: *dc.ID3D12Device, tex: *const Texture, info: texture.ViewInfo, r: format.Resolved) hal.Error!TextureView {
    return rtvs.make(device, tex.resource, viewFormat(r), info.base_mip);
}
