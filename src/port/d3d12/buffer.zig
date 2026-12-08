//! D3D12's half of a buffer (`docs/design/d3d12-backend.md`, "Memory"): a placed resource in an `ID3D12Heap` from the device's
//! sub-allocator (`alloc.zig`), whose memory types are the heap types (`DEFAULT` for the GPU's own buffers, `UPLOAD` to write,
//! `READBACK` to read) and whose categories are heap tier 1's (buffers, textures, render or depth textures). A heap cannot be
//! mapped, so a buffer the CPU sees maps itself once, for its life; that memory is coherent.
//!
//! D3D12 returns a buffer of the GPU's own to `COMMON` when an `ExecuteCommandLists` finishes, and the backend executes one list
//! per call, so a buffer's state is kept per command list (`epoch`): a list that has not used it yet finds it in `COMMON`.
//! Upload and readback buffers stay in the one state their heap allows and take no barrier.
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const alloc = @import("../alloc.zig");
const hal = @import("../hal.zig");
const sync = @import("sync.zig");
const state = @import("../state.zig");

const dc = d3d.c;

/// The memory types the device's sub-allocator knows, which are D3D12's heap types.
pub const MemoryType = enum(u32) {
    default,
    upload,
    readback,

    /// The heap type.
    pub fn heapType(self: MemoryType) dc.D3D12_HEAP_TYPE {
        return switch (self) {
            .default => dc.D3D12_HEAP_TYPE_DEFAULT,
            .upload => dc.D3D12_HEAP_TYPE_UPLOAD,
            .readback => dc.D3D12_HEAP_TYPE_READBACK,
        };
    }

    /// The memory type of a buffer of `class`.
    pub fn of(class: hal.MemoryClass) MemoryType {
        return switch (class) {
            .device_local => .default,
            .upload => .upload,
            .readback => .readback,
        };
    }

    /// The state a buffer is created in and, for upload and readback, keeps.
    pub fn initialState(self: MemoryType) sync.States {
        return switch (self) {
            .default => sync.common,
            .upload => sync.generic_read,
            .readback => sync.copy_dest,
        };
    }
};

/// The sub-allocator's categories: heap tier 1's separation, kept on every tier so there is one path.
pub const Category = enum(alloc.Category) {
    buffer,
    texture,
    target,

    /// The heap flags of the category.
    pub fn heapFlags(self: Category) dc.D3D12_HEAP_FLAGS {
        return switch (self) {
            .buffer => dc.D3D12_HEAP_FLAG_ALLOW_ONLY_BUFFERS,
            .texture => dc.D3D12_HEAP_FLAG_ALLOW_ONLY_NON_RT_DS_TEXTURES,
            .target => dc.D3D12_HEAP_FLAG_ALLOW_ONLY_RT_DS_TEXTURES,
        };
    }

    /// What a heap of the category is aligned on: a multisampled texture's 4 MiB for render and depth textures, which are the only
    /// multisampled ones, else 64 KiB.
    pub fn alignment(self: Category) u64 {
        return if (self == .target) dc.D3D12_DEFAULT_MSAA_RESOURCE_PLACEMENT_ALIGNMENT else placement;
    }
};

/// Where a placed resource and a heap are aligned.
pub const placement: u64 = dc.D3D12_DEFAULT_RESOURCE_PLACEMENT_ALIGNMENT;

/// A buffer's resource width for `size` bytes: a multiple of 256, which a constant-buffer view needs (B5), and at least that.
pub fn width(size: u64) u64 {
    return std.mem.alignForward(u64, @max(size, 1), 256);
}

/// The resource description of a buffer `bytes` wide, a UAV when the WebGPU `usage` has storage.
pub fn description(bytes: u64, usage: u64) dc.D3D12_RESOURCE_DESC {
    return .{
        .Dimension = dc.D3D12_RESOURCE_DIMENSION_BUFFER,
        .Alignment = 0,
        .Width = bytes,
        .Height = 1,
        .DepthOrArraySize = 1,
        .MipLevels = 1,
        .Format = dc.DXGI_FORMAT_UNKNOWN,
        .SampleDesc = .{ .Count = 1, .Quality = 0 },
        .Layout = dc.D3D12_TEXTURE_LAYOUT_ROW_MAJOR,
        .Flags = if (usage & c.WGPUBufferUsage_Storage != 0) dc.D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS else dc.D3D12_RESOURCE_FLAG_NONE,
    };
}

/// A buffer: its resource, its memory, the CPU's view of it, and its state in the command list being recorded.
pub const Buffer = struct {
    resource: *dc.ID3D12Resource,
    /// The resource's width (`width`), which a vertex or index buffer view of it reaches to.
    size: u64,
    allocation: alloc.Allocation,
    /// The persistent mapping of an upload or readback buffer.
    bytes: ?[*]u8,
    /// Its heap type: a buffer of the GPU's own moves between states, upload and readback buffers do not.
    kind: MemoryType,
    /// The command list (`CommandList.epoch`) the state is of, and the state. Guarded by the device mutex, under which every
    /// command is recorded.
    track: *Track,

    /// What `track` points at.
    pub const Track = struct { epoch: u64 = 0, state: sync.States = sync.common };

    /// D3D12 memory the CPU maps is coherent.
    pub fn coherent(_: *const Buffer) bool {
        return true;
    }

    /// The CPU's view of the buffer's bytes, or null for a buffer of the GPU's own.
    pub fn mapped(self: *const Buffer) ?[*]u8 {
        return self.bytes;
    }

    /// The barrier the use `u` of the buffer in the list `epoch` needs, if any, with the state recorded.
    pub fn step(self: *const Buffer, epoch: u64, u: state.Usage) ?sync.Barrier {
        if (self.kind != .default) return null;
        const kept = self.track;
        const current = if (kept.epoch == epoch) kept.state else sync.common;
        const s = sync.bufferStep(current, u);
        kept.* = .{ .epoch = epoch, .state = s.after };
        return s.barrier;
    }
};

/// The `SizeInBytes` of a vertex or index buffer view of a buffer `size` bytes wide from `offset`: to the buffer's end, clamped to
/// the largest a view's `UINT` holds. A buffer can be larger (`maxBufferSize`); vertex fetch past the clamp is outside the view,
/// which D3D12 reads as zero, as it does past a buffer's end.
pub fn viewSize(size: u64, offset: u64) u32 {
    return @intCast(@min(size - offset, std.math.maxInt(u32)));
}

const t = std.testing;

test "a buffer is a multiple of 256 bytes wide, a UAV with storage, and each class has its heap type and pinned state" {
    try t.expectEqual(@as(u64, 256), width(0));
    try t.expectEqual(@as(u64, 256), width(4));
    try t.expectEqual(@as(u64, 512), width(257));
    try t.expectEqual(@as(dc.D3D12_RESOURCE_FLAGS, dc.D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS), description(256, c.WGPUBufferUsage_Storage).Flags);
    try t.expectEqual(@as(dc.D3D12_RESOURCE_FLAGS, dc.D3D12_RESOURCE_FLAG_NONE), description(256, c.WGPUBufferUsage_Uniform).Flags);
    try t.expectEqual(MemoryType.readback, MemoryType.of(.readback));
    try t.expectEqual(@as(dc.D3D12_HEAP_TYPE, dc.D3D12_HEAP_TYPE_UPLOAD), MemoryType.of(.upload).heapType());
    try t.expectEqual(sync.copy_dest, MemoryType.readback.initialState());
    try t.expectEqual(sync.common, MemoryType.of(.device_local).initialState());
    try t.expectEqual(@as(dc.D3D12_HEAP_FLAGS, dc.D3D12_HEAP_FLAG_ALLOW_ONLY_RT_DS_TEXTURES), Category.target.heapFlags());
    try t.expectEqual(@as(dc.D3D12_HEAP_FLAGS, dc.D3D12_HEAP_FLAG_ALLOW_ONLY_NON_RT_DS_TEXTURES), Category.texture.heapFlags());
}

test "a vertex or index buffer view reaches to the buffer's end, clamped to the 4 GiB a view's UINT size holds" {
    try t.expectEqual(@as(u32, 768), viewSize(1024, 256));
    try t.expectEqual(@as(u32, (4 << 30) - 4096), viewSize(4 << 30, 4096));
    try t.expectEqual(std.math.maxInt(u32), viewSize(5 << 30, 0));
    try t.expectEqual(std.math.maxInt(u32), viewSize(5 << 30, 256));
}
