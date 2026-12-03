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
const layout_mod = @import("layout.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");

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

/// The barrier for using `tex` as `usages` in one scope, added to `batch`; returns the layout the scope's commands see. The first
/// use of a surface texture also takes its acquire semaphore in as a wait of the submission these commands go out in.
fn textureScope(batch: anytype, tex: *Texture, usages: state.TextureUsages) vc.VkImageLayout {
    tex.useSurfaceLocked();
    batch.addImage(tex.tracker.useScope(usages), tex.image, tex.imageAspects());
    return state.TextureState.scopeLayout(usages);
}

const copy_dst_only = state.TextureUsages.initMany(&.{.copy_dst});
const copy_src_only = state.TextureUsages.initMany(&.{.copy_src});
const attachment_only = state.TextureUsages.initMany(&.{.color_attachment});
const present_only = state.TextureUsages.initMany(&.{.present});

/// Zero-fills the uninitialised subresources of `r` (marking them initialised) with clears in `cmd`, just before the barrier of
/// the use that needs their contents. Does nothing for subresources already initialised. Caller holds the device mutex and `cmd`
/// is the next thing the queue runs for `tex`: the lazy-initialisation state is only meaningful in queue order.
pub fn ensureInit(dev: *Device, cmd: vc.VkCommandBuffer, tex: *Texture, r: Texture.SubRange) void {
    var runs: [16]Texture.Run = undefined;
    while (true) {
        const n = tex.takeUninitLocked(r, &runs);
        if (n == 0) return;
        var batch: state.Batch(1) = .{};
        const layout = textureScope(&batch, tex, copy_dst_only);
        emit(dev, cmd, &batch);
        for (runs[0..n]) |run| {
            const range: vc.VkImageSubresourceRange = .{
                .aspectMask = tex.runAspectMask(run.aspect_index),
                .baseMipLevel = run.mip,
                .levelCount = 1,
                .baseArrayLayer = run.layer,
                .layerCount = run.layers,
            };
            if (tex.resolved.?.spec.isDepthStencil()) {
                const zero: vc.VkClearDepthStencilValue = .{ .depth = 0, .stencil = 0 };
                dev.fns.vkCmdClearDepthStencilImage.?(cmd, tex.image, layout, &zero, 1, &range);
            } else {
                const zero: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
                dev.fns.vkCmdClearColorImage.?(cmd, tex.image, layout, &zero, 1, &range);
            }
        }
        if (n < runs.len) return;
    }
}

/// Prepares the subresources a copy of `extent` at `region` writes: a copy that overwrites them whole just initialises them, a
/// partial one zero-fills the rest first.
pub fn prepareWrite(dev: *Device, cmd: vc.VkCommandBuffer, tex: *Texture, region: texture_mod.TexelRegion, extent: texture_mod.Triple) void {
    const range = texture_mod.copyRange(tex.info, region, extent);
    if (texture_mod.coversWhole(tex.info, region, extent)) return tex.setInitLocked(range, true);
    ensureInit(dev, cmd, tex, range);
}

/// Records a copy from a staging buffer into `tex` in the pending-writes buffer. Caller has called
/// `Device.notePendingTextureLocked(tex)`.
pub fn copyStagingToTexture(dev: *Device, cmd: vc.VkCommandBuffer, staging: vc.VkBuffer, tex: *Texture, copy: vc.VkBufferImageCopy, region: texture_mod.TexelRegion, extent: texture_mod.Triple) void {
    prepareWrite(dev, cmd, tex, region, extent);
    var batch: state.Batch(1) = .{};
    const layout = textureScope(&batch, tex, copy_dst_only);
    emit(dev, cmd, &batch);
    dev.fns.vkCmdCopyBufferToImage.?(cmd, staging, tex.image, layout, 1, &copy);
}

/// Records the end of a surface texture's frame: a frame nothing drew into is zero-filled first (the presentation engine must not
/// show whatever the image held), then the image goes to `PRESENT_SRC`. `can_clear` says whether the swapchain's images can be
/// cleared (they were created with `TRANSFER_DST`). Caller holds the device mutex; `serial` is the submission's.
pub fn present(dev: *Device, cmd: vc.VkCommandBuffer, tex: *Texture, can_clear: bool, serial: u64) void {
    if (can_clear) ensureInit(dev, cmd, tex, .{ .mip = 0, .layer = 0, .layers = 1, .aspect = .all });
    var batch: state.Batch(1) = .{};
    _ = textureScope(&batch, tex, present_only);
    emit(dev, cmd, &batch);
    tex.last_use_serial = serial;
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
        const tex = att.view.texture;
        // Loading a subresource nobody has written (or that a pass discarded) reads zeros: a load becomes a clear to zero.
        const unwritten = !att.clear and tex.isUninitLocked(attachmentRange(att.view));
        info.* = .{
            .sType = vc.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = att.view.handle,
            .imageLayout = vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            .loadOp = loadOp(att.clear or unwritten),
            .storeOp = if (att.discard) vc.VK_ATTACHMENT_STORE_OP_DONT_CARE else vc.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = clearColor(tex.resolved.?, if (unwritten) .{ 0, 0, 0, 0 } else att.clear_value) },
        };
    }
    // What the pass leaves behind: defined contents if stored, undefined (so uninitialised again) if discarded.
    for (pass.colors) |att| att.view.texture.setInitLocked(attachmentRange(att.view), !att.discard);
    const rendering: vc.VkRenderingInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO,
        .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = pass.width, .height = pass.height } },
        .layerCount = 1,
        .colorAttachmentCount = @intCast(pass.colors.len),
        .pColorAttachments = &infos,
    };
    dev.fns.vkCmdBeginRendering.?(cmd, &rendering);
}

/// The one subresource a color attachment view is.
fn attachmentRange(view: *const texture_mod.TextureView) Texture.SubRange {
    return .{ .mip = view.info.base_mip, .layer = view.info.base_layer, .layers = 1, .aspect = .all };
}

/// Ends a render pass. A discarded attachment was stored with `DONT_CARE` and is already marked uninitialised; the next use that
/// reads it zero-fills it (see `ensureInit`), or the next pass that loads it clears it.
fn endPass(dev: *Device, cmd: vc.VkCommandBuffer) void {
    dev.fns.vkCmdEndRendering.?(cmd);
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

/// What the compute pass being recorded has set, and what Vulkan has bound for it so far.
const ComputeState = struct {
    pipeline: ?*pipeline_mod.ComputePipeline = null,
    groups: [layout_mod.max_groups]?*bind_group_mod.BindGroup = @splat(null),
    bound_pipeline: vc.VkPipeline = null,
    bound_layout: vc.VkPipelineLayout = null,
    bound_sets: [layout_mod.max_groups]vc.VkDescriptorSet = @splat(null),
};

/// The barrier that does what both `a` and `b` do.
fn mergeBarrier(a: ?state.Barrier, b: state.Barrier) state.Barrier {
    const x = a orelse return b;
    return .{
        .src_stage = x.src_stage | b.src_stage,
        .src_access = x.src_access | b.src_access,
        .dst_stage = x.dst_stage | b.dst_stage,
        .dst_access = x.dst_access | b.dst_access,
    };
}

/// Records one dispatch: the barriers of every buffer the groups bind (one scope, folded into one barrier), the pipeline and the
/// descriptor sets that changed since the last dispatch, then the dispatch itself.
fn dispatchCompute(dev: *Device, cmd: vc.VkCommandBuffer, st: *ComputeState, count: [3]u32, serial: u64) void {
    const p = st.pipeline.?;
    const l = p.layout.?;
    var merged: ?state.Barrier = null;
    for (l.groups, 0..) |_, i| for (st.groups[i].?.bound) |b| {
        const usage = b.compute orelse continue;
        if (b.buffer.tracker.use(usage)) |barrier| merged = mergeBarrier(merged, barrier);
        b.buffer.last_use_serial = serial;
    };
    var batch: state.Batch(1) = .{};
    batch.add(merged);
    emit(dev, cmd, &batch);
    if (st.bound_pipeline != p.handle) {
        dev.fns.vkCmdBindPipeline.?(cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, p.handle);
        st.bound_pipeline = p.handle;
    }
    if (st.bound_layout != l.handle) {
        st.bound_layout = l.handle;
        st.bound_sets = @splat(null);
    }
    for (l.groups, 0..) |_, i| {
        const set = st.groups[i].?.set;
        if (st.bound_sets[i] == set) continue;
        dev.fns.vkCmdBindDescriptorSets.?(cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, l.handle, @intCast(i), 1, &set, 0, null);
        st.bound_sets[i] = set;
    }
    dev.fns.vkCmdDispatch.?(cmd, count[0], count[1], count[2]);
}

/// Records every command of `cbs` into `cmd`, tracking the state of the buffers and textures they use and stamping them with
/// `serial`. Returns whether a buffer the CPU may map to read was written (the caller then ends the buffer with a `hostBarrier`).
pub fn record(dev: *Device, cmd: vc.VkCommandBuffer, cbs: []const *encoder.CommandBuffer, serial: u64) bool {
    var host_visible_write = false;
    for (cbs) |cb| {
        var compute: ComputeState = .{};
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
                prepareWrite(dev, cmd, copy.texture, copy.region, copy.extent);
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
                ensureInit(dev, cmd, copy.texture, texture_mod.copyRange(copy.texture.info, copy.region, copy.extent));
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
                ensureInit(dev, cmd, copy.src, texture_mod.copyRange(copy.src.info, copy.src_region, copy.extent));
                prepareWrite(dev, cmd, copy.dst, copy.dst_region, copy.extent);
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
            .begin_render_pass => |*pass| beginPass(dev, cmd, pass, serial),
            .end_render_pass => endPass(dev, cmd),
            .begin_compute_pass => compute = .{},
            .set_compute_pipeline => |p| compute.pipeline = p,
            .set_bind_group => |g| compute.groups[g.index] = g.group,
            .dispatch => |d| dispatchCompute(dev, cmd, &compute, .{ d.x, d.y, d.z }, serial),
        };
    }
    return host_visible_write;
}
