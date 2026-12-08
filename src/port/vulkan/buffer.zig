//! Vulkan's half of a buffer (`docs/design/d3d12-backend.md`, "Core and backends"): a `VkBuffer` bound to memory from the device's
//! sub-allocator, which memory type each class of buffer takes, and the Vulkan usage of a WebGPU usage. Host-visible blocks stay
//! mapped, so a mappable buffer's bytes are a slice of the persistent mapping; non-coherent ones are flushed and invalidated by
//! the core through `Device.syncBuffer`.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const alloc = @import("../alloc.zig");
const hal = @import("../hal.zig");

const vc = vk.c;

/// A Vulkan buffer and the memory it is bound to.
pub const Buffer = struct {
    buffer: vc.VkBuffer,
    allocation: alloc.Allocation,
    host_coherent: bool,

    /// Whether the CPU's and the GPU's views of its memory agree without a flush or an invalidate.
    pub fn coherent(self: *const Buffer) bool {
        return self.host_coherent;
    }

    /// The CPU's view of the buffer's memory, or null when it is not host-visible.
    pub fn mapped(self: *const Buffer) ?[*]u8 {
        return self.allocation.mapped;
    }
};

/// The property flags a memory type of `class` must have, and the ones it should have if it can: device-local memory for the
/// GPU's own buffers, cached host-visible memory to read back, coherent host-visible memory to upload.
pub fn classFlags(class: hal.MemoryClass) struct { vc.VkMemoryPropertyFlags, vc.VkMemoryPropertyFlags } {
    const visible = vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT;
    return switch (class) {
        .device_local => .{ 0, vc.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT },
        .readback => .{ visible, vc.VK_MEMORY_PROPERTY_HOST_CACHED_BIT },
        .upload => .{ visible | vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, 0 },
    };
}

/// The memory type among `type_bits` (`VkMemoryRequirements.memoryTypeBits`) that has every `required` flag and, among those, the
/// most `preferred` ones (the lowest index on a tie); null when none has the required flags.
pub fn chooseMemoryType(props: *const vc.VkPhysicalDeviceMemoryProperties, type_bits: u32, required: vc.VkMemoryPropertyFlags, preferred: vc.VkMemoryPropertyFlags) ?u32 {
    var best: ?u32 = null;
    var best_score: u32 = 0;
    for (props.memoryTypes[0..props.memoryTypeCount], 0..) |ty, i| {
        if (type_bits & (@as(u32, 1) << @intCast(i)) == 0) continue;
        if (ty.propertyFlags & required != required) continue;
        const score = @popCount(ty.propertyFlags & preferred);
        if (best == null or score > best_score) {
            best = @intCast(i);
            best_score = score;
        }
    }
    return best;
}

/// The Vulkan usage of a WebGPU usage. Every buffer can be a transfer destination, for zero-init.
pub fn vkUsage(usage: u64) vc.VkBufferUsageFlags {
    var f: vc.VkBufferUsageFlags = vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    if (usage & c.WGPUBufferUsage_CopySrc != 0) f |= vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    if (usage & c.WGPUBufferUsage_Index != 0) f |= vc.VK_BUFFER_USAGE_INDEX_BUFFER_BIT;
    if (usage & c.WGPUBufferUsage_Vertex != 0) f |= vc.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT;
    if (usage & c.WGPUBufferUsage_Uniform != 0) f |= vc.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT;
    if (usage & c.WGPUBufferUsage_Storage != 0) f |= vc.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    // An indirect buffer is copied from too: the indirect pre-pass copies its arguments (`indirect.zig`).
    if (usage & c.WGPUBufferUsage_Indirect != 0) f |= vc.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT | vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    return f;
}
