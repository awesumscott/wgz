//! Vulkan's half of recording (`docs/design/d3d12-backend.md`, "Core and backends"): the commands `translate.zig` records, in
//! Vulkan 1.3 terms. Barriers are `synchronization2` (`vulkan/sync.zig` encodes each tracker change; the Vulkan 1.1 path emits
//! them with `vkCmdPipelineBarrier`), a render pass is dynamic
//! rendering (on the Vulkan 1.1 path a cached render pass object, `vulkan/render_pass.zig`), the viewport's y flips through a
//! negative height, and the texture states the core passes are image layouts.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const hal = @import("../hal.zig");
const state = @import("../state.zig");
const format = @import("../format.zig");
const texture = @import("../texture.zig");
const render_pipeline = @import("../render_pipeline.zig");
const query = @import("../query.zig");
const sync = @import("sync.zig");
const vk_device = @import("device.zig");
const vk_format = @import("format.zig");
const vk_texture = @import("texture.zig");
const vk_buffer = @import("buffer.zig");
const vk_pipeline = @import("pipeline.zig");
const vk_render_pass = @import("render_pass.zig");
const vk_layout = @import("layout.zig");

const vc = vk.c;
const Device = vk_device.Device;
const Commands = vk_device.Commands;
const Texture = texture.Texture;

/// Up to `capacity` barriers gathered for one command, emitted as one `vkCmdPipelineBarrier2`.
pub fn Barriers(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        batch: sync.Batch(capacity) = .{},

        /// Adds the barrier a buffer change needs, if any: a memory barrier, which names no buffer (the use itself needs nothing
        /// more than the change says).
        pub fn addBuffer(self: *Self, _: state.Usage, change: ?state.BufferChange, _: *const vk_buffer.Buffer) void {
            self.batch.add(sync.bufferBarrier(change));
        }

        /// Adds the barrier the buffers of one scope need together, if any.
        pub fn addScope(self: *Self, scope: *const BufferScope) void {
            self.batch.add(scope.barrier);
        }

        /// Adds the barrier a change of `tex` (the whole image) needs, if any.
        pub fn addTexture(self: *Self, change: ?state.TextureChange, tex: *const Texture) void {
            self.batch.addImage(sync.imageBarrier(change), tex.hal.?.vulkan.image, vk_format.imageAspects(tex.resolved.?));
        }
    };
}

/// The buffers of one scope, their barriers folded into one (`sync.mergeBarrier`).
pub const BufferScope = struct {
    barrier: ?sync.Barrier = null,

    /// Adds the barrier a buffer change needs, if any (a memory barrier, which names no buffer).
    pub fn add(self: *BufferScope, _: state.Usage, change: ?state.BufferChange, _: *const vk_buffer.Buffer) void {
        if (sync.bufferBarrier(change)) |b| self.barrier = sync.mergeBarrier(self.barrier, b);
    }
};

/// Emits the barriers of `b` (a `Barriers`) as one `vkCmdPipelineBarrier2`, or on the Vulkan 1.1 path one `vkCmdPipelineBarrier`
/// (`sync.toSync1`), if there are any.
pub fn emitBarriers(dev: *Device, cmd: Commands, b: anytype) void {
    const batch = &b.batch;
    if (batch.empty()) return;
    if (dev.fallback) {
        const capacity = batch.items.len;
        const s = sync.toSync1(capacity, batch);
        dev.fns.vkCmdPipelineBarrier.?(cmd, s.src_stage, s.dst_stage, 0, batch.len, &s.memory, 0, null, batch.image_len, &s.images);
        return;
    }
    const dependency: vc.VkDependencyInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .memoryBarrierCount = batch.len,
        .pMemoryBarriers = &batch.items,
        .imageMemoryBarrierCount = batch.image_len,
        .pImageMemoryBarriers = &batch.images,
    };
    dev.fns.vkCmdPipelineBarrier2.?(cmd, &dependency);
}

/// Makes the writes recorded so far visible to the host (for buffers the CPU maps to read after the submission completes).
pub fn hostVisible(dev: *Device, cmd: Commands) void {
    var b: Barriers(1) = .{};
    b.batch.add(.{
        .src_stage = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        .src_access = vc.VK_ACCESS_2_MEMORY_WRITE_BIT,
        .dst_stage = vc.VK_PIPELINE_STAGE_2_HOST_BIT,
        .dst_access = vc.VK_ACCESS_2_HOST_READ_BIT,
    });
    emitBarriers(dev, cmd, &b);
}

/// The layout a scope that uses a texture of `usage` as `usages` has it in.
pub fn scopeState(_: *const Device, usages: state.TextureUsages, usage: u64) u32 {
    return sync.scopeLayout(usages, vk_texture.sampledLayout(usage));
}

/// The usage a zero-fill has a texture in: `vkCmdClear*Image` wants every image as a transfer destination.
pub fn clearUsage(_: *const Device, _: *const Texture) state.TextureUsage {
    return .copy_dst;
}

// ---------------------------------------------------------------- copies and clears

/// Copies `size` bytes from `src` at `src_offset` to `dst` at `dst_offset`.
pub fn copyBuffer(dev: *Device, cmd: Commands, src: *const hal.Buffer, src_offset: u64, dst: *const hal.Buffer, dst_offset: u64, size: u64) void {
    const region: vc.VkBufferCopy = .{ .srcOffset = src_offset, .dstOffset = dst_offset, .size = size };
    dev.fns.vkCmdCopyBuffer.?(cmd, src.vulkan.buffer, dst.vulkan.buffer, 1, &region);
}

/// Zero-fills the run `run` of `tex`, in layout `layout`.
pub fn clearTexture(dev: *Device, cmd: Commands, tex: *const Texture, layout: u32, run: Texture.Run) void {
    const range: vc.VkImageSubresourceRange = .{
        .aspectMask = vk_texture.runAspectMask(tex.resolved.?, tex.aspect_count, run.aspect_index),
        .baseMipLevel = run.mip,
        .levelCount = 1,
        .baseArrayLayer = run.layer,
        .layerCount = run.layers,
    };
    const image = tex.hal.?.vulkan.image;
    if (tex.resolved.?.spec.isDepthStencil()) {
        const zero: vc.VkClearDepthStencilValue = .{ .depth = 0, .stencil = 0 };
        dev.fns.vkCmdClearDepthStencilImage.?(cmd, image, layout, &zero, 1, &range);
    } else {
        const zero: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
        dev.fns.vkCmdClearColorImage.?(cmd, image, layout, &zero, 1, &range);
    }
}

const BufferTextureCopy = hal.BufferTextureCopy;

/// Copies from `buf` into `tex`, which is in layout `layout`.
pub fn copyBufferToTexture(dev: *Device, cmd: Commands, buf: *const hal.Buffer, tex: *const Texture, layout: u32, copy: BufferTextureCopy) void {
    const region = vk_texture.bufferImageRegion(tex.info, tex.resolved.?, copy.region, copy.extent, copy.offset, copy.row_texels, copy.image_rows);
    dev.fns.vkCmdCopyBufferToImage.?(cmd, buf.vulkan.buffer, tex.hal.?.vulkan.image, layout, 1, &region);
}

/// Copies from `tex`, which is in layout `layout`, into `buf`.
pub fn copyTextureToBuffer(dev: *Device, cmd: Commands, tex: *const Texture, layout: u32, buf: *const hal.Buffer, copy: BufferTextureCopy) void {
    const region = vk_texture.bufferImageRegion(tex.info, tex.resolved.?, copy.region, copy.extent, copy.offset, copy.row_texels, copy.image_rows);
    dev.fns.vkCmdCopyImageToBuffer.?(cmd, tex.hal.?.vulkan.image, layout, buf.vulkan.buffer, 1, &region);
}

fn imageSubresource(region: texture.TexelRegion, tex: *const Texture, extent: texture.Triple) vc.VkImageSubresourceLayers {
    const is_3d = tex.info.dimension == c.WGPUTextureDimension_3D;
    return .{
        .aspectMask = vk_format.aspectMask(tex.resolved.?, region.aspect),
        .mipLevel = region.mip,
        .baseArrayLayer = if (is_3d) 0 else region.origin.z,
        .layerCount = if (is_3d) 1 else extent.z,
    };
}

fn imageOffset(region: texture.TexelRegion, tex: *const Texture) vc.VkOffset3D {
    const is_3d = tex.info.dimension == c.WGPUTextureDimension_3D;
    return .{ .x = @intCast(region.origin.x), .y = @intCast(region.origin.y), .z = if (is_3d) @intCast(region.origin.z) else 0 };
}

/// Copies `extent` from `src_region` of `src` (in `src_layout`) to `dst_region` of `dst` (in `dst_layout`).
pub fn copyTexture(dev: *Device, cmd: Commands, src: *const Texture, src_layout: u32, src_region: texture.TexelRegion, dst: *const Texture, dst_layout: u32, dst_region: texture.TexelRegion, extent: texture.Triple) void {
    const region: vc.VkImageCopy = .{
        .srcSubresource = imageSubresource(src_region, src, extent),
        .srcOffset = imageOffset(src_region, src),
        .dstSubresource = imageSubresource(dst_region, dst, extent),
        .dstOffset = imageOffset(dst_region, dst),
        .extent = .{ .width = extent.x, .height = extent.y, .depth = if (src.info.dimension == c.WGPUTextureDimension_3D) extent.z else 1 },
    };
    dev.fns.vkCmdCopyImage.?(cmd, src.hal.?.vulkan.image, src_layout, dst.hal.?.vulkan.image, dst_layout, 1, &region);
}

// ---------------------------------------------------------------- passes

fn loadOp(load: hal.PassDesc.Load) vc.VkAttachmentLoadOp {
    return if (load == .clear) vc.VK_ATTACHMENT_LOAD_OP_CLEAR else vc.VK_ATTACHMENT_LOAD_OP_LOAD;
}

fn storeOp(store: hal.PassDesc.Store) vc.VkAttachmentStoreOp {
    return switch (store) {
        .store => vc.VK_ATTACHMENT_STORE_OP_STORE,
        .discard => vc.VK_ATTACHMENT_STORE_OP_DONT_CARE,
        .none => vc.VK_ATTACHMENT_STORE_OP_NONE,
    };
}

/// The clear value of an attachment in the representation its format samples as: floats, or the integers of an integer format.
pub fn clearColor(r: format.Resolved, v: [4]f64) vc.VkClearColorValue {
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

/// Begins `pass`: dynamic rendering, or on the Vulkan 1.1 path a cached render pass and framebuffer (`vulkan/render_pass.zig`). A
/// render pass or framebuffer that cannot be made leaves the pass out, its draws with it, and fails the submission
/// (`Device.record_failure`).
pub fn beginPass(dev: *Device, cmd: Commands, pass: *const hal.PassDesc) void {
    if (dev.fallback) return beginRenderPass(dev, cmd, pass);
    var infos: [8]vc.VkRenderingAttachmentInfo = undefined;
    for (pass.colors, infos[0..pass.colors.len]) |att, *info| {
        info.* = .{
            .sType = vc.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = att.view.vulkan.handle,
            .imageLayout = att.state,
            .loadOp = loadOp(att.load),
            .storeOp = storeOp(att.store),
            .clearValue = .{ .color = clearColor(att.resolved, att.clear) },
        };
        if (att.resolve) |target| {
            info.resolveMode = vc.VK_RESOLVE_MODE_AVERAGE_BIT;
            info.resolveImageView = target.view.vulkan.handle;
            info.resolveImageLayout = target.state;
        }
    }
    var depth_info: vc.VkRenderingAttachmentInfo = undefined;
    var stencil_info: vc.VkRenderingAttachmentInfo = undefined;
    if (pass.depth) |d| {
        const base: vc.VkRenderingAttachmentInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO, .imageView = d.view.vulkan.handle, .imageLayout = d.state };
        depth_info = base;
        stencil_info = base;
        depth_info.loadOp = loadOp(d.depth_load);
        depth_info.storeOp = storeOp(d.depth_store);
        depth_info.clearValue = .{ .depthStencil = .{ .depth = d.depth_clear, .stencil = 0 } };
        stencil_info.loadOp = loadOp(d.stencil_load);
        stencil_info.storeOp = storeOp(d.stencil_store);
        stencil_info.clearValue = .{ .depthStencil = .{ .depth = 0, .stencil = d.stencil_clear } };
    }
    const rendering: vc.VkRenderingInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDERING_INFO,
        .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = pass.width, .height = pass.height } },
        .layerCount = 1,
        .colorAttachmentCount = @intCast(pass.colors.len),
        .pColorAttachments = &infos,
        .pDepthAttachment = if (pass.depth) |d| (if (d.has_depth) &depth_info else null) else null,
        .pStencilAttachment = if (pass.depth) |d| (if (d.has_stencil) &stencil_info else null) else null,
    };
    dev.fns.vkCmdBeginRendering.?(cmd, &rendering);
}

/// `beginPass` on the Vulkan 1.1 path.
fn beginRenderPass(dev: *Device, cmd: Commands, pass: *const hal.PassDesc) void {
    const key = vk_render_pass.keyOf(pass);
    const fb_key = vk_render_pass.framebufferKeyOf(pass);
    // After a failure the submission is lost anyway: no more objects are made for it.
    const made = if (dev.record_failure) |e| e else dev.passes.begin(dev.gpa, &dev.fns, dev.handle, &key, &fb_key);
    const render_pass, const framebuffer = made catch |e| {
        dev.record_failure = e;
        dev.pass_skipped = true;
        return;
    };
    var clears: [vk_render_pass.max_attachments]vc.VkClearValue = undefined;
    const info: vc.VkRenderPassBeginInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
        .renderPass = render_pass,
        .framebuffer = framebuffer,
        .renderArea = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = pass.width, .height = pass.height } },
        .clearValueCount = vk_render_pass.clearValues(pass, &clears),
        .pClearValues = &clears,
    };
    dev.fns.vkCmdBeginRenderPass.?(cmd, &info, vc.VK_SUBPASS_CONTENTS_INLINE);
}

/// Ends the render pass (dynamic rendering and a render pass object resolve and store by what `beginPass` was given).
pub fn endPass(dev: *Device, cmd: Commands, _: *const hal.PassDesc) void {
    if (!dev.fallback) return dev.fns.vkCmdEndRendering.?(cmd);
    if (dev.pass_skipped) {
        dev.pass_skipped = false;
        return;
    }
    dev.fns.vkCmdEndRenderPass.?(cmd);
}

/// The viewport of a WebGPU one: y flips through a negative height (core since Vulkan 1.1), so clip space needs no flip in the
/// shaders.
pub fn setViewport(dev: *Device, cmd: Commands, x: f32, y: f32, w: f32, h: f32, min_depth: f32, max_depth: f32) void {
    const viewport: vc.VkViewport = .{ .x = x, .y = y + h, .width = w, .height = -h, .minDepth = min_depth, .maxDepth = max_depth };
    dev.fns.vkCmdSetViewport.?(cmd, 0, 1, &viewport);
}

/// Sets the scissor rectangle.
pub fn setScissor(dev: *Device, cmd: Commands, x: u32, y: u32, w: u32, h: u32) void {
    const scissor: vc.VkRect2D = .{ .offset = .{ .x = @intCast(x), .y = @intCast(y) }, .extent = .{ .width = w, .height = h } };
    dev.fns.vkCmdSetScissor.?(cmd, 0, 1, &scissor);
}

/// Sets the stencil reference of both faces.
pub fn setStencilReference(dev: *Device, cmd: Commands, reference: u32) void {
    dev.fns.vkCmdSetStencilReference.?(cmd, vc.VK_STENCIL_FACE_FRONT_AND_BACK, reference);
}

// ---------------------------------------------------------------- pipelines, bindings, draws and dispatches

/// Binds a compute pipeline.
pub fn bindComputePipeline(dev: *Device, cmd: Commands, p: *const hal.ComputePipeline) void {
    dev.fns.vkCmdBindPipeline.?(cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, p.vulkan.handle);
}

/// Binds a render pipeline.
pub fn bindRenderPipeline(dev: *Device, cmd: Commands, p: *const hal.RenderPipeline) void {
    dev.fns.vkCmdBindPipeline.?(cmd, vc.VK_PIPELINE_BIND_POINT_GRAPHICS, p.vulkan.handle);
}

/// Binds `group` as group `index` of `layout`, for dispatches or for draws.
pub fn bindGroup(dev: *Device, cmd: Commands, compute: bool, layout: *const hal.PipelineLayout, index: u32, group: *const hal.BindGroup) void {
    const point: vc.VkPipelineBindPoint = if (compute) vc.VK_PIPELINE_BIND_POINT_COMPUTE else vc.VK_PIPELINE_BIND_POINT_GRAPHICS;
    dev.fns.vkCmdBindDescriptorSets.?(cmd, point, layout.vulkan.handle, index, 1, &group.vulkan.set, 0, null);
}

/// Sets the first `bytes.len` bytes of the immediates of `layout`: its push constants, for every stage of its range.
pub fn setImmediates(dev: *Device, cmd: Commands, _: bool, layout: *const hal.PipelineLayout, bytes: []const u8) void {
    dev.fns.vkCmdPushConstants.?(cmd, layout.vulkan.handle, vk_layout.immediate_stages, 0, @intCast(bytes.len), bytes.ptr);
}

/// Binds `buf` at `offset` as vertex buffer `slot`.
pub fn bindVertexBuffer(dev: *Device, cmd: Commands, slot: u32, buf: *const hal.Buffer, offset: u64) void {
    dev.fns.vkCmdBindVertexBuffers.?(cmd, slot, 1, &buf.vulkan.buffer, &offset);
}

/// Binds `buf` at `offset` as the index buffer of format `f`.
pub fn bindIndexBuffer(dev: *Device, cmd: Commands, buf: *const hal.Buffer, offset: u64, f: render_pipeline.IndexFormat) void {
    dev.fns.vkCmdBindIndexBuffer.?(cmd, buf.vulkan.buffer, offset, vk_pipeline.indexType(f));
}

/// Draws (nothing in a pass that could not begin).
pub fn draw(dev: *Device, cmd: Commands, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) void {
    if (dev.pass_skipped) return;
    dev.fns.vkCmdDraw.?(cmd, vertex_count, instance_count, first_vertex, first_instance);
}

/// Draws indexed (nothing in a pass that could not begin).
pub fn drawIndexed(dev: *Device, cmd: Commands, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void {
    if (dev.pass_skipped) return;
    dev.fns.vkCmdDrawIndexed.?(cmd, index_count, instance_count, first_index, base_vertex, first_instance);
}

/// Dispatches workgroups.
pub fn dispatch(dev: *Device, cmd: Commands, x: u32, y: u32, z: u32) void {
    dev.fns.vkCmdDispatch.?(cmd, x, y, z);
}

/// Draws the records of `d` (nothing in a pass that could not begin): `vkCmdDraw(Indexed)Indirect`, or with a count
/// `vkCmdDraw(Indexed)IndirectCount`, the records packed. Vulkan wants no system constants.
pub fn drawIndirect(dev: *Device, cmd: Commands, d: hal.IndirectDrawOf(vk_buffer.Buffer)) void {
    if (dev.pass_skipped) return;
    const stride: u32 = if (d.indexed) 20 else 16;
    if (d.count) |cnt| {
        const f = if (d.indexed) dev.fns.vkCmdDrawIndexedIndirectCount else dev.fns.vkCmdDrawIndirectCount;
        f.?(cmd, d.buffer.buffer, d.offset, cnt.buffer.buffer, cnt.offset, d.max, stride);
    } else {
        const f = if (d.indexed) dev.fns.vkCmdDrawIndexedIndirect else dev.fns.vkCmdDrawIndirect;
        f.?(cmd, d.buffer.buffer, d.offset, d.max, stride);
    }
}

/// Dispatches the workgroup counts in `buf` at `offset`.
pub fn dispatchIndirect(dev: *Device, cmd: Commands, buf: *const vk_buffer.Buffer, offset: u64, _: bool) void {
    dev.fns.vkCmdDispatchIndirect.?(cmd, buf.buffer, offset);
}

// ---------------------------------------------------------------- queries and labels

/// Writes the timestamp of query `index` of `set` at the point the commands reach: `ALL_COMMANDS` waits for everything recorded
/// before it, which is where WebGPU puts the start of a pass and, written after the pass, its end. The Vulkan 1.1 path writes it
/// with `vkCmdWriteTimestamp`, at the same stage.
pub fn writeTimestamp(dev: *Device, cmd: Commands, set: *const hal.QuerySet, index: u32) void {
    if (dev.fallback) return dev.fns.vkCmdWriteTimestamp.?(cmd, vc.VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, set.vulkan.pool, index);
    dev.fns.vkCmdWriteTimestamp2.?(cmd, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, set.vulkan.pool, index);
}

/// Starts occlusion query `index` of `set` inside the render pass, not precise: WebGPU promises only zero or not.
pub fn beginOcclusionQuery(dev: *Device, cmd: Commands, set: *const hal.QuerySet, index: u32) void {
    dev.fns.vkCmdBeginQuery.?(cmd, set.vulkan.pool, index, 0);
}

/// Ends occlusion query `index` of `set`, in the render pass that began it.
pub fn endOcclusionQuery(dev: *Device, cmd: Commands, set: *const hal.QuerySet, index: u32) void {
    dev.fns.vkCmdEndQuery.?(cmd, set.vulkan.pool, index);
}

/// Resets `count` queries of `set` from `first`: Vulkan wants a reset before every write, outside any render pass.
pub fn resetQueries(dev: *Device, cmd: Commands, set: *const hal.QuerySet, first: u32, count: u32) void {
    dev.fns.vkCmdResetQueryPool.?(cmd, set.vulkan.pool, first, count);
}

/// Copies `count` written queries of `set` from `first` to `dst` at `offset` as 64-bit values, waiting for them.
pub fn copyQueryResults(dev: *Device, cmd: Commands, set: *const hal.QuerySet, first: u32, count: u32, dst: *const hal.Buffer, offset: u64) void {
    dev.fns.vkCmdCopyQueryPoolResults.?(cmd, set.vulkan.pool, first, count, dst.vulkan.buffer, offset, query.result_bytes, vc.VK_QUERY_RESULT_64_BIT | vc.VK_QUERY_RESULT_WAIT_BIT);
}

/// Opens a debug label when the instance has `VK_EXT_debug_utils` (a no-op without it).
pub fn beginLabel(dev: *Device, cmd: Commands, name: [:0]const u8) void {
    const live = dev.instance;
    if (!live.debug_utils) return;
    const begin = live.fns.vkCmdBeginDebugUtilsLabelEXT orelse return;
    const label: vc.VkDebugUtilsLabelEXT = .{ .sType = vc.VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT, .pLabelName = name.ptr };
    begin(cmd, &label);
}

/// Closes the innermost debug label (a no-op without `VK_EXT_debug_utils`).
pub fn endLabel(dev: *Device, cmd: Commands) void {
    const live = dev.instance;
    if (!live.debug_utils) return;
    const end = live.fns.vkCmdEndDebugUtilsLabelEXT orelse return;
    end(cmd);
}

const testing = std.testing;

test "Vulkan zero-fills every texture as a transfer destination" {
    const dev: Device = undefined;
    const tex: Texture = undefined;
    try testing.expectEqual(state.TextureUsage.copy_dst, clearUsage(&dev, &tex));
}

test "clear colours take the representation the format samples as" {
    const formats = vk_format.formatsOf(&.{}, .{});
    const unorm = format.resolve(c.WGPUTextureFormat_RGBA8Unorm, &formats).?;
    const uint = format.resolve(c.WGPUTextureFormat_RGBA8Uint, &formats).?;
    const sint = format.resolve(c.WGPUTextureFormat_RGBA8Sint, &formats).?;
    try testing.expectEqual(@as(f32, 0.5), clearColor(unorm, .{ 0.5, 0, 0, 1 }).float32[0]);
    const u = clearColor(uint, .{ -1, 7.9, 1e20, std.math.nan(f64) }).uint32;
    try testing.expectEqual([4]u32{ 0, 7, std.math.maxInt(u32), 0 }, u);
    const s = clearColor(sint, .{ -1e20, -3.5, 1e20, std.math.nan(f64) }).int32;
    try testing.expectEqual([4]i32{ std.math.minInt(i32), -3, std.math.maxInt(i32), 0 }, s);
}
