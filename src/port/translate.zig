//! Records into Vulkan: the command streams of finished command buffers at submit time (under the device lock, in submission
//! order, so barriers are computed against the exact global state), and the copies and clears pending writes make.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const state = @import("state.zig");
const encoder = @import("encoder.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");

const vc = vk.c;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;

const map_read: u64 = c.WGPUBufferUsage_MapRead;

/// Emits the barriers of `batch` (a `state.Batch`) as one `vkCmdPipelineBarrier2`, if there are any.
fn emit(dev: *Device, cmd: vc.VkCommandBuffer, batch: anytype) void {
    if (batch.empty()) return;
    const dependency: vc.VkDependencyInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .memoryBarrierCount = batch.len,
        .pMemoryBarriers = &batch.items,
        .imageMemoryBarrierCount = batch.image_len,
        .pImageMemoryBarriers = &batch.images,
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

/// The barrier for using `tex` as `usages` in one scope, added to `batch`; returns the layout the scope's commands see.
fn textureScope(batch: anytype, tex: *Texture, usages: state.TextureUsages) vc.VkImageLayout {
    batch.addImage(tex.tracker.useScope(usages), tex.image, tex.imageAspects());
    return state.TextureState.scopeLayout(usages);
}

const copy_dst_only = state.TextureUsages.initMany(&.{.copy_dst});
const copy_src_only = state.TextureUsages.initMany(&.{.copy_src});
const attachment_only = state.TextureUsages.initMany(&.{.color_attachment});

/// Zero-fills a new texture with a clear in the pending-writes buffer. Caller has called `Device.notePendingTextureLocked(tex)`.
pub fn zeroTexture(dev: *Device, cmd: vc.VkCommandBuffer, tex: *Texture) void {
    var batch: state.Batch(1) = .{};
    _ = textureScope(&batch, tex, copy_dst_only);
    emit(dev, cmd, &batch);
    const range: vc.VkImageSubresourceRange = .{
        .aspectMask = tex.imageAspects(),
        .baseMipLevel = 0,
        .levelCount = vc.VK_REMAINING_MIP_LEVELS,
        .baseArrayLayer = 0,
        .layerCount = vc.VK_REMAINING_ARRAY_LAYERS,
    };
    if (tex.resolved.?.spec.isDepthStencil()) {
        const zero: vc.VkClearDepthStencilValue = .{ .depth = 0, .stencil = 0 };
        dev.fns.vkCmdClearDepthStencilImage.?(cmd, tex.image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &zero, 1, &range);
    } else {
        const zero: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
        dev.fns.vkCmdClearColorImage.?(cmd, tex.image, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &zero, 1, &range);
    }
}

/// Records a copy from a staging buffer into `tex` in the pending-writes buffer. Caller has called
/// `Device.notePendingTextureLocked(tex)`.
pub fn copyStagingToTexture(dev: *Device, cmd: vc.VkCommandBuffer, staging: vc.VkBuffer, tex: *Texture, region: vc.VkBufferImageCopy) void {
    var batch: state.Batch(1) = .{};
    const layout = textureScope(&batch, tex, copy_dst_only);
    emit(dev, cmd, &batch);
    dev.fns.vkCmdCopyBufferToImage.?(cmd, staging, tex.image, layout, 1, &region);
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

fn loadOp(clear: bool) vc.VkAttachmentLoadOp {
    return if (clear) vc.VK_ATTACHMENT_LOAD_OP_CLEAR else vc.VK_ATTACHMENT_LOAD_OP_LOAD;
}

/// The clear value of an attachment in the representation its format samples as: floats, or the integers of an integer format.
fn clearColor(r: @import("format.zig").Resolved, v: [4]f64) vc.VkClearColorValue {
    return switch (r.spec.sample) {
        .uint => .{ .uint32 = .{ toU32(v[0]), toU32(v[1]), toU32(v[2]), toU32(v[3]) } },
        .sint => .{ .int32 = .{ toI32(v[0]), toI32(v[1]), toI32(v[2]), toI32(v[3]) } },
        else => .{ .float32 = .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]), @floatCast(v[3]) } },
    };
}

fn toU32(v: f64) u32 {
    if (!(v > 0)) return 0; // also NaN
    return if (v >= 4294967295.0) std.math.maxInt(u32) else @intFromFloat(v);
}

fn toI32(v: f64) i32 {
    if (!(v == v)) return 0;
    if (v >= 2147483647.0) return std.math.maxInt(i32);
    if (v <= -2147483648.0) return std.math.minInt(i32);
    return @intFromFloat(v);
}

/// Records one render pass's start: the barriers of its attachments (one scope each texture), then `vkCmdBeginRendering`.
fn beginPass(dev: *Device, cmd: vc.VkCommandBuffer, pass: *const encoder.RenderPass, serial: u64) void {
    var batch: state.Batch(8) = .{};
    var seen: [8]*Texture = undefined;
    var seen_count: usize = 0;
    for (pass.colors) |att| {
        const tex = att.view.texture;
        const known = for (seen[0..seen_count]) |s| {
            if (s == tex) break true;
        } else false;
        if (known) continue;
        seen[seen_count] = tex;
        seen_count += 1;
        _ = textureScope(&batch, tex, attachment_only);
        tex.last_use_serial = serial;
    }
    emit(dev, cmd, &batch);
    var infos: [8]vc.VkRenderingAttachmentInfo = undefined;
    for (pass.colors, infos[0..pass.colors.len]) |att, *info| {
        info.* = .{
            .sType = vc.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = att.view.handle,
            .imageLayout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = loadOp(att.clear),
            // A discarded attachment is zeroed after the pass (see `endPass`), so Vulkan may drop it.
            .storeOp = if (att.discard) vc.VK_ATTACHMENT_STORE_OP_DONT_CARE else vc.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = clearColor(att.view.texture.resolved.?, att.clear_value) },
        };
    }
    const rendering: vc.VkRenderingInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO,
        .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = pass.width, .height = pass.height } },
        .layerCount = 1,
        .colorAttachmentCount = @intCast(pass.colors.len),
        .pColorAttachments = &infos,
    };
    dev.fns.vkCmdBeginRendering.?(cmd, &rendering);
}

/// Ends a render pass. WebGPU reads a discarded attachment back as zeros (the subresource counts as uninitialised and is cleared
/// before its next use), so each one is cleared here.
fn endPass(dev: *Device, cmd: vc.VkCommandBuffer, pass: *const encoder.RenderPass) void {
    dev.fns.vkCmdEndRendering.?(cmd);
    for (pass.colors) |att| {
        if (!att.discard) continue;
        const tex = att.view.texture;
        var batch: state.Batch(1) = .{};
        const layout = textureScope(&batch, tex, copy_dst_only);
        emit(dev, cmd, &batch);
        const range: vc.VkImageSubresourceRange = .{ .aspectMask = vc.VK_IMAGE_ASPECT_COLOR_BIT, .baseMipLevel = att.view.info.base_mip, .levelCount = 1, .baseArrayLayer = att.view.info.base_layer, .layerCount = 1 };
        const zero: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
        dev.fns.vkCmdClearColorImage.?(cmd, tex.image, layout, &zero, 1, &range);
    }
}

fn imageSubresource(region: texture_mod.TexelRegion, tex: *const Texture, extent: texture_mod.Triple) vc.VkImageSubresourceLayers {
    const is_3d = tex.info.dimension == c.WGPUTextureDimension_3D;
    return .{
        .aspectMask = @import("format.zig").vkAspectMask(tex.resolved.?, region.aspect),
        .mipLevel = region.mip,
        .baseArrayLayer = if (is_3d) 0 else region.origin.z,
        .layerCount = if (is_3d) 1 else extent.z,
    };
}

fn imageOffset(region: texture_mod.TexelRegion, tex: *const Texture) vc.VkOffset3D {
    const is_3d = tex.info.dimension == c.WGPUTextureDimension_3D;
    return .{ .x = @intCast(region.origin.x), .y = @intCast(region.origin.y), .z = if (is_3d) @intCast(region.origin.z) else 0 };
}

/// Records every command of `cbs` into `cmd`, tracking the state of the buffers and textures they use and stamping them with
/// `serial`. Returns whether a buffer the CPU may map to read was written (the caller then ends the buffer with a `hostBarrier`).
pub fn record(dev: *Device, cmd: vc.VkCommandBuffer, cbs: []const *encoder.CommandBuffer, serial: u64) bool {
    var host_visible_write = false;
    for (cbs) |cb| {
        var open_pass: ?*const encoder.RenderPass = null;
        for (cb.commands) |*command| switch (command.*) {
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
            .copy_buffer_to_texture => |copy| {
                var batch: state.Batch(2) = .{};
                batch.add(copy.buffer.tracker.use(.copy_src));
                const layout = textureScope(&batch, copy.texture, copy_dst_only);
                emit(dev, cmd, &batch);
                const region = texture_mod.bufferImageRegion(copy.texture.info, copy.texture.resolved.?, copy.region, copy.extent, copy.offset, copy.row_texels, copy.image_rows);
                dev.fns.vkCmdCopyBufferToImage.?(cmd, copy.buffer.vk_buffer, copy.texture.image, layout, 1, &region);
                copy.buffer.last_use_serial = serial;
                copy.texture.last_use_serial = serial;
            },
            .copy_texture_to_buffer => |copy| {
                var batch: state.Batch(2) = .{};
                batch.add(copy.buffer.tracker.use(.copy_dst));
                const layout = textureScope(&batch, copy.texture, copy_src_only);
                emit(dev, cmd, &batch);
                const region = texture_mod.bufferImageRegion(copy.texture.info, copy.texture.resolved.?, copy.region, copy.extent, copy.offset, copy.row_texels, copy.image_rows);
                dev.fns.vkCmdCopyImageToBuffer.?(cmd, copy.texture.image, layout, copy.buffer.vk_buffer, 1, &region);
                copy.buffer.last_use_serial = serial;
                copy.texture.last_use_serial = serial;
                if (copy.buffer.usage & map_read != 0) host_visible_write = true;
            },
            .copy_texture_to_texture => |copy| {
                var batch: state.Batch(2) = .{};
                var src_layout: vc.VkImageLayout = undefined;
                var dst_layout: vc.VkImageLayout = undefined;
                if (copy.src == copy.dst) {
                    // One texture on both sides: one scope that wants two layouts, so it is GENERAL for both.
                    src_layout = textureScope(&batch, copy.src, state.TextureUsages.initMany(&.{ .copy_src, .copy_dst }));
                    dst_layout = src_layout;
                } else {
                    src_layout = textureScope(&batch, copy.src, copy_src_only);
                    dst_layout = textureScope(&batch, copy.dst, copy_dst_only);
                }
                emit(dev, cmd, &batch);
                const region: vc.VkImageCopy = .{
                    .srcSubresource = imageSubresource(copy.src_region, copy.src, copy.extent),
                    .srcOffset = imageOffset(copy.src_region, copy.src),
                    .dstSubresource = imageSubresource(copy.dst_region, copy.dst, copy.extent),
                    .dstOffset = imageOffset(copy.dst_region, copy.dst),
                    .extent = .{ .width = copy.extent.x, .height = copy.extent.y, .depth = if (copy.src.info.dimension == c.WGPUTextureDimension_3D) copy.extent.z else 1 },
                };
                dev.fns.vkCmdCopyImage.?(cmd, copy.src.image, src_layout, copy.dst.image, dst_layout, 1, &region);
                copy.src.last_use_serial = serial;
                copy.dst.last_use_serial = serial;
            },
            .begin_render_pass => |*pass| {
                beginPass(dev, cmd, pass, serial);
                open_pass = pass;
            },
            .end_render_pass => {
                endPass(dev, cmd, open_pass.?);
                open_pass = null;
            },
        };
    }
    return host_visible_write;
}
