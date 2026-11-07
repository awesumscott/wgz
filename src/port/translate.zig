//! Records into Vulkan: the command streams of finished command buffers at submit time (under the device lock, in submission
//! order, so barriers are computed against the exact global state), and the copies pending writes make.
const std = @import("std");
const vk = @import("vk.zig");
const state = @import("state.zig");
const encoder = @import("encoder.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");

const vc = vk.c;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;

const map_read: u64 = @import("c").WGPUBufferUsage_MapRead;

/// Emits the barriers of `batch` (a `state.Batch`) as one `vkCmdPipelineBarrier2`, if there are any.
fn emit(dev: *Device, cmd: vc.VkCommandBuffer, batch: anytype) void {
    if (batch.len == 0) return;
    const dependency: vc.VkDependencyInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .memoryBarrierCount = batch.len,
        .pMemoryBarriers = &batch.items,
    };
    dev.fns.vkCmdPipelineBarrier2.?(cmd, &dependency);
}

fn copyRegion(dev: *Device, cmd: vc.VkCommandBuffer, src: vc.VkBuffer, src_offset: u64, dst: vc.VkBuffer, dst_offset: u64, size: u64) void {
    const region: vc.VkBufferCopy = .{ .srcOffset = src_offset, .dstOffset = dst_offset, .size = size };
    dev.fns.vkCmdCopyBuffer.?(cmd, src, dst, 1, &region);
}

/// Records a copy from a staging buffer (written by the host, so it needs no barrier) into `dst` in the pending-writes buffer.
/// Caller has called `Device.notePendingUseLocked(dst)`.
pub fn copyFromStaging(dev: *Device, cmd: vc.VkCommandBuffer, staging: vc.VkBuffer, dst: *Buffer, src_offset: u64, dst_offset: u64, size: u64) void {
    var batch: state.Batch(1) = .{};
    batch.add(dst.tracker.use(.copy_dst));
    emit(dev, cmd, &batch);
    copyRegion(dev, cmd, staging, src_offset, dst.vk_buffer, dst_offset, size);
    if (dst.usage & map_read != 0) dev.pending.host_barrier = true;
}

/// Makes the writes recorded so far visible to the host (for buffers the CPU maps to read after the submission completes).
pub fn hostBarrier(dev: *Device, cmd: vc.VkCommandBuffer) void {
    var batch: state.Batch(1) = .{};
    batch.add(.{
        .src_stage = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        .src_access = vc.VK_ACCESS_2_MEMORY_WRITE_BIT,
        .dst_stage = vc.VK_PIPELINE_STAGE_2_HOST_BIT,
        .dst_access = vc.VK_ACCESS_2_HOST_READ_BIT,
    });
    emit(dev, cmd, &batch);
}

/// Records every command of `cbs` into `cmd`, tracking the state of the buffers they use and stamping them with `serial`.
/// Returns whether a buffer the CPU may map to read was written (the caller then ends the buffer with a `hostBarrier`).
pub fn record(dev: *Device, cmd: vc.VkCommandBuffer, cbs: []const *encoder.CommandBuffer, serial: u64) bool {
    var host_visible_write = false;
    for (cbs) |cb| {
        for (cb.commands) |command| switch (command) {
            .copy_buffer => |copy| {
                var batch: state.Batch(2) = .{};
                batch.add(copy.src.tracker.use(.copy_src));
                batch.add(copy.dst.tracker.use(.copy_dst));
                emit(dev, cmd, &batch);
                copyRegion(dev, cmd, copy.src.vk_buffer, copy.src_offset, copy.dst.vk_buffer, copy.dst_offset, copy.size);
                copy.src.last_use_serial = serial;
                copy.dst.last_use_serial = serial;
                if (copy.dst.usage & map_read != 0) host_visible_write = true;
            },
        };
    }
    return host_visible_write;
}
