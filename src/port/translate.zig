//! Records into Vulkan: the command streams of finished command buffers at submit time (under the device lock, in submission
//! order, so barriers are computed against the exact global state), and the copies and clears pending writes make.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const hal = @import("hal.zig");
const vk_texture = @import("vulkan/texture.zig");
const state = @import("state.zig");
const sync = @import("vulkan/sync.zig");
const encoder = @import("encoder.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const layout_mod = @import("layout.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");
const render_pipeline_mod = @import("render_pipeline.zig");
const query_mod = @import("query.zig");

const vc = vk.c;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;

const map_read: u64 = c.WGPUBufferUsage_MapRead;

fn vkBuffer(b: *const Buffer) vc.VkBuffer {
    return if (b.hal) |h| h.vulkan.buffer else null;
}

fn vkImage(t: *const Texture) vc.VkImage {
    return if (t.hal) |h| h.vulkan.image else null;
}

fn vkView(v: *const texture_mod.TextureView) vc.VkImageView {
    return if (v.hal) |h| h.vulkan.handle else null;
}

fn vkQueries(q: *const query_mod.QuerySet) vc.VkQueryPool {
    return if (q.hal) |h| h.vulkan.pool else null;
}

/// Emits the barriers of `batch` (a `sync.Batch`) as one `vkCmdPipelineBarrier2`, if there are any.
fn emit(dev: *Device, cmd: vc.VkCommandBuffer, batch: anytype) void {
    if (batch.empty()) return;
    const dependency: vc.VkDependencyInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEPENDENCY_INFO,
        .memoryBarrierCount = batch.len,
        .pMemoryBarriers = &batch.items,
        .imageMemoryBarrierCount = batch.image_len,
        .pImageMemoryBarriers = &batch.images,
    };
    dev.hal.vulkan.fns.vkCmdPipelineBarrier2.?(cmd, &dependency);
}

fn copyRegion(dev: *Device, cmd: vc.VkCommandBuffer, src: vc.VkBuffer, src_offset: u64, dst: vc.VkBuffer, dst_offset: u64, size: u64) void {
    const region: vc.VkBufferCopy = .{ .srcOffset = src_offset, .dstOffset = dst_offset, .size = size };
    dev.hal.vulkan.fns.vkCmdCopyBuffer.?(cmd, src, dst, 1, &region);
}

/// Records a copy from a staging buffer (written by the host, so it needs no barrier) into `dst` in the pending-writes buffer.
/// Caller has called `Device.notePendingUseLocked(dst)`.
pub fn copyFromStaging(dev: *Device, commands: hal.Commands, staging: *const hal.Buffer, dst: *Buffer, src_offset: u64, dst_offset: u64, size: u64) void {
    const cmd = commands.vulkan;
    var batch: sync.Batch(1) = .{};
    batch.add(sync.bufferBarrier(dst.tracker.use(.copy_dst)));
    emit(dev, cmd, &batch);
    copyRegion(dev, cmd, staging.vulkan.buffer, src_offset, vkBuffer(dst), dst_offset, size);
    if (dst.usage & map_read != 0) dev.pending.host_barrier = true;
}

/// The barrier for using `tex` as `usages` in one scope, added to `batch`; returns the layout the scope's commands see. The first
/// use of a surface texture also takes its acquire semaphore in as a wait of the submission these commands go out in.
fn textureScope(batch: anytype, tex: *Texture, usages: state.TextureUsages) vc.VkImageLayout {
    tex.useSurfaceLocked();
    const layout = scopeLayout(tex, usages);
    batch.addImage(sync.imageBarrier(tex.tracker.useScope(usages, layout)), vkImage(tex), vk_texture.imageAspects(tex.resolved.?));
    return layout;
}

/// The layout a scope that uses `tex` as `usages` has it in.
fn scopeLayout(tex: *const Texture, usages: state.TextureUsages) vc.VkImageLayout {
    return sync.scopeLayout(usages, vk_texture.sampledLayout(tex.info.usage));
}

const copy_dst_only = state.TextureUsages.initMany(&.{.copy_dst});
const copy_src_only = state.TextureUsages.initMany(&.{.copy_src});
const present_only = state.TextureUsages.initMany(&.{.present});

/// Zero-fills the uninitialised subresources of `r` (marking them initialised) with clears in `cmd`, just before the barrier of
/// the use that needs their contents. Does nothing for subresources already initialised. Caller holds the device mutex and `cmd`
/// is the next thing the queue runs for `tex`: the lazy-initialisation state is only meaningful in queue order.
pub fn ensureInit(dev: *Device, cmd: vc.VkCommandBuffer, tex: *Texture, r: Texture.SubRange) void {
    var runs: [16]Texture.Run = undefined;
    while (true) {
        const n = tex.takeUninitLocked(r, &runs);
        if (n == 0) return;
        var batch: sync.Batch(1) = .{};
        const layout = textureScope(&batch, tex, copy_dst_only);
        emit(dev, cmd, &batch);
        for (runs[0..n]) |run| {
            const range: vc.VkImageSubresourceRange = .{
                .aspectMask = vk_texture.runAspectMask(tex.resolved.?, tex.aspect_count, run.aspect_index),
                .baseMipLevel = run.mip,
                .levelCount = 1,
                .baseArrayLayer = run.layer,
                .layerCount = run.layers,
            };
            if (tex.resolved.?.spec.isDepthStencil()) {
                const zero: vc.VkClearDepthStencilValue = .{ .depth = 0, .stencil = 0 };
                dev.hal.vulkan.fns.vkCmdClearDepthStencilImage.?(cmd, vkImage(tex), layout, &zero, 1, &range);
            } else {
                const zero: vc.VkClearColorValue = .{ .uint32 = .{ 0, 0, 0, 0 } };
                dev.hal.vulkan.fns.vkCmdClearColorImage.?(cmd, vkImage(tex), layout, &zero, 1, &range);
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

/// Records a copy from a staging buffer into `tex` in the pending-writes buffer: `extent` at `region`, from rows of `row_texels`
/// texels and images of `image_rows` rows (zero meaning tightly packed). Caller has called `Device.notePendingTextureLocked(tex)`.
pub fn copyStagingToTexture(dev: *Device, commands: hal.Commands, staging: *const hal.Buffer, tex: *Texture, region: texture_mod.TexelRegion, extent: texture_mod.Triple, row_texels: u32, image_rows: u32) void {
    const cmd = commands.vulkan;
    const copy = vk_texture.bufferImageRegion(tex.info, tex.resolved.?, region, extent, 0, row_texels, image_rows);
    prepareWrite(dev, cmd, tex, region, extent);
    var batch: sync.Batch(1) = .{};
    const layout = textureScope(&batch, tex, copy_dst_only);
    emit(dev, cmd, &batch);
    dev.hal.vulkan.fns.vkCmdCopyBufferToImage.?(cmd, staging.vulkan.buffer, vkImage(tex), layout, 1, &copy);
}

/// Records the end of a surface texture's frame: a frame nothing drew into is zero-filled first (the presentation engine must not
/// show whatever the image held), then the image goes to `PRESENT_SRC`. `can_clear` says whether the swapchain's images can be
/// cleared (they were created with `TRANSFER_DST`). Caller holds the device mutex; `serial` is the submission's.
pub fn present(dev: *Device, commands: hal.Commands, tex: *Texture, can_clear: bool, serial: u64) void {
    const cmd = commands.vulkan;
    if (can_clear) ensureInit(dev, cmd, tex, .{ .mip = 0, .layer = 0, .layers = 1, .aspect = .all });
    var batch: sync.Batch(1) = .{};
    _ = textureScope(&batch, tex, present_only);
    emit(dev, cmd, &batch);
    tex.last_use_serial = serial;
}

/// Makes the writes recorded so far visible to the host (for buffers the CPU maps to read after the submission completes).
pub fn hostBarrier(dev: *Device, commands: hal.Commands) void {
    const cmd = commands.vulkan;
    var batch: sync.Batch(1) = .{};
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

/// The most distinct textures the draws of one pass bind: `RenderPassEncoder.setBindGroup` refuses more.
const max_bound_textures = bind_group_mod.max_bound_textures;

/// The most textures a pass touches: every color attachment, every resolve target, the depth-stencil attachment, and what is bound.
const max_pass_textures = 17 + max_bound_textures;

/// A texture and how a scope uses it.
const TextureUse = struct { tex: *Texture, usages: state.TextureUsages };

/// The textures one scope (a pass, a dispatch) uses, each once with the union of its usages, and the views whose subresources were
/// already initialised for it.
const ScopeTextures = struct {
    items: [max_pass_textures]TextureUse = undefined,
    count: usize = 0,
    viewed: [max_bound_textures]*const texture_mod.TextureView = undefined,
    viewed_count: usize = 0,

    /// Notes that the scope uses `tex` as `usage`.
    fn add(self: *ScopeTextures, tex: *Texture, usage: state.TextureUsage) void {
        for (self.items[0..self.count]) |*i| if (i.tex == tex) {
            i.usages.insert(usage);
            return;
        };
        if (self.count == self.items.len) return; // the encoder refuses a scope with more
        self.items[self.count] = .{ .tex = tex, .usages = .initOne(usage) };
        self.count += 1;
    }

    /// The layout the scope has `tex` in.
    fn layoutOf(self: *const ScopeTextures, tex: *const Texture) vc.VkImageLayout {
        var found: *const TextureUse = &self.items[0];
        for (self.items[0..self.count]) |*i| if (i.tex == tex) {
            found = i;
        };
        std.debug.assert(found.tex == tex); // every texture asked about was added
        return scopeLayout(found.tex, found.usages);
    }

    /// Whether `view` is seen for the first time (a view past the room for them is always new).
    fn newView(self: *ScopeTextures, view: *const texture_mod.TextureView) bool {
        for (self.viewed[0..self.viewed_count]) |v| if (v == view) return false;
        if (self.viewed_count < self.viewed.len) {
            self.viewed[self.viewed_count] = view;
            self.viewed_count += 1;
        }
        return true;
    }

    /// Notes what a texture binding does in `mode` and zero-fills the subresources of its view that nothing defined yet, which the
    /// shader may read (`ensureInit` records into `cmd`, ahead of the scope's barrier).
    fn bind(self: *ScopeTextures, dev: *Device, cmd: vc.VkCommandBuffer, t: bind_group_mod.TextureBinding, mode: bind_group_mod.ScopeMode) void {
        const tex = t.view.texture;
        var it = t.usages(mode).iterator();
        while (it.next()) |u| self.add(tex, u);
        if (self.newView(t.view)) ensureInit(dev, cmd, tex, t.range());
    }

    /// Adds the barrier of every texture to `batch`, which has room for one entry per texture and one more, and stamps the textures
    /// with `serial`.
    fn barriers(self: *ScopeTextures, batch: anytype, serial: u64) void {
        std.debug.assert(self.count < batch.items.len);
        for (self.items[0..self.count]) |i| {
            _ = textureScope(batch, i.tex, i.usages);
            i.tex.last_use_serial = serial;
        }
    }
};

/// The buffers and textures a pass's draws bind, each with the use it makes, noted once.
const PassUse = struct {
    dev: *Device,
    cmd: vc.VkCommandBuffer,
    textures: *ScopeTextures,
    barrier: ?sync.Barrier = null,
    seen: [64]struct { buffer: *Buffer, usage: state.Usage } = undefined,
    count: usize = 0,
    serial: u64,

    /// Notes that the pass uses `buffer` as `usage`: the barrier that use needs joins the pass's one, and the buffer is stamped
    /// with the submission's serial. A pair noted before changes nothing (a repeated write would only wait for itself).
    fn note(self: *PassUse, buffer: *Buffer, usage: state.Usage) void {
        for (self.seen[0..self.count]) |s| if (s.buffer == buffer and s.usage == usage) return;
        if (self.count < self.seen.len) {
            self.seen[self.count] = .{ .buffer = buffer, .usage = usage };
            self.count += 1;
        }
        if (sync.bufferBarrier(buffer.tracker.use(usage))) |b| self.barrier = sync.mergeBarrier(self.barrier, b);
        buffer.last_use_serial = self.serial;
    }

    /// Notes what one draw binds: the buffers and textures of its groups (as the stages of their layout entries use them), its
    /// vertex buffers and, for an indexed draw, the index buffer.
    fn draw(self: *PassUse, st: *const RenderState, indexed: bool) void {
        const p = st.pipeline orelse return;
        for (p.layout.?.groups, 0..) |_, i| {
            const group = st.groups[i] orelse continue;
            for (group.bound) |b| switch (b.res) {
                .buffer => |x| {
                    if (x.vertex) |u| self.note(x.buffer, u);
                    if (x.fragment) |u| self.note(x.buffer, u);
                },
                .texture => |x| self.textures.bind(self.dev, self.cmd, x, .render),
                .sampler => {},
            };
        }
        for (p.vertex, 0..) |layout, slot| {
            if (layout.attributes == 0) continue;
            if (st.vertex[slot]) |v| self.note(v.buffer, .vertex);
        }
        if (indexed) if (st.index) |ix| self.note(ix.buffer, .index);
    }
};

/// What the render pass being recorded has set, and what Vulkan has bound for it so far.
const RenderState = struct {
    pipeline: ?*render_pipeline_mod.RenderPipeline = null,
    groups: [layout_mod.max_groups]?*bind_group_mod.BindGroup = @splat(null),
    vertex: [render_pipeline_mod.max_vertex_buffers]?struct { buffer: *Buffer, offset: u64 } = @splat(null),
    index: ?struct { buffer: *Buffer, format: render_pipeline_mod.IndexFormat, offset: u64 } = null,
    bound_pipeline: vc.VkPipeline = null,
    bound_layout: vc.VkPipelineLayout = null,
    bound_sets: [layout_mod.max_groups]vc.VkDescriptorSet = @splat(null),
    bound_vertex: [render_pipeline_mod.max_vertex_buffers]struct { buffer: vc.VkBuffer, offset: u64 } = @splat(.{ .buffer = null, .offset = 0 }),
    bound_index: struct { buffer: vc.VkBuffer, type: vc.VkIndexType, offset: u64 } = .{ .buffer = null, .type = 0, .offset = 0 },
};

/// Gathers what the draws in `rest` (the commands after a pass's begin, up to its end) bind, by following the state they set: the
/// buffers' barrier is returned and the textures are noted in `textures`.
fn gatherPassUse(dev: *Device, cmd: vc.VkCommandBuffer, rest: []const encoder.Command, serial: u64, textures: *ScopeTextures) ?sync.Barrier {
    var gathered: PassUse = .{ .dev = dev, .cmd = cmd, .textures = textures, .serial = serial };
    var st: RenderState = .{};
    for (rest) |command| switch (command) {
        .end_render_pass => break,
        .set_render_pipeline => |p| st.pipeline = p,
        .set_bind_group => |g| st.groups[g.index] = g.group,
        .set_vertex_buffer => |v| st.vertex[v.slot] = .{ .buffer = v.buffer, .offset = v.offset },
        .set_index_buffer => |v| st.index = .{ .buffer = v.buffer, .format = v.format, .offset = v.offset },
        .draw => gathered.draw(&st, false),
        .draw_indexed => gathered.draw(&st, true),
        else => {},
    };
    return gathered.barrier;
}

/// The Vulkan viewport of a WebGPU one: y flips through a negative height (core since Vulkan 1.1), so clip space needs no flip in
/// the shaders.
fn vkViewport(x: f32, y: f32, w: f32, h: f32, min_depth: f32, max_depth: f32) vc.VkViewport {
    return .{ .x = x, .y = y + h, .width = w, .height = -h, .minDepth = min_depth, .maxDepth = max_depth };
}

/// The depth-stencil attachment of a pass, as Vulkan's rendering attachment infos: one per aspect the format has. A read-only aspect
/// is loaded and not stored; `layout` is the one the pass has the texture in. An aspect that is writable and holds nothing defined is cleared to zero in place of a load.
fn depthInfos(d: encoder.DepthAttachment, layout: vc.VkImageLayout, depth: *vc.VkRenderingAttachmentInfo, stencil: *vc.VkRenderingAttachmentInfo) void {
    const tex = d.view.texture;
    const base: vc.VkRenderingAttachmentInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO, .imageView = vkView(d.view), .imageLayout = layout };
    depth.* = base;
    stencil.* = base;
    const unwritten_depth = d.has_depth and !d.depth_read_only and !d.depth_clear and tex.isUninitLocked(attachmentRange(d.view, .depth));
    const unwritten_stencil = d.has_stencil and !d.stencil_read_only and !d.stencil_clear and tex.isUninitLocked(attachmentRange(d.view, .stencil));
    depth.loadOp = if (d.depth_read_only) vc.VK_ATTACHMENT_LOAD_OP_LOAD else loadOp(d.depth_clear or unwritten_depth);
    depth.storeOp = if (d.depth_read_only) vc.VK_ATTACHMENT_STORE_OP_NONE else if (d.depth_discard) vc.VK_ATTACHMENT_STORE_OP_DONT_CARE else vc.VK_ATTACHMENT_STORE_OP_STORE;
    depth.clearValue = .{ .depthStencil = .{ .depth = if (unwritten_depth) 0 else d.depth_clear_value, .stencil = 0 } };
    stencil.loadOp = if (d.stencil_read_only) vc.VK_ATTACHMENT_LOAD_OP_LOAD else loadOp(d.stencil_clear or unwritten_stencil);
    stencil.storeOp = if (d.stencil_read_only) vc.VK_ATTACHMENT_STORE_OP_NONE else if (d.stencil_discard) vc.VK_ATTACHMENT_STORE_OP_DONT_CARE else vc.VK_ATTACHMENT_STORE_OP_STORE;
    stencil.clearValue = .{ .depthStencil = .{ .depth = 0, .stencil = if (unwritten_stencil) 0 else d.stencil_clear_value } };
}

/// Records one render pass's start: the barriers of its attachments (one scope each texture) and of the buffers its draws bind (one
/// scope for the whole pass, `rest` being what the pass records), then `vkCmdBeginRendering`, then the state WebGPU starts a pass
/// with: the viewport and scissor of the whole attachments and a stencil reference of 0.
fn beginPass(dev: *Device, cmd: vc.VkCommandBuffer, pass: *const encoder.RenderPass, rest: []const encoder.Command, serial: u64) void {
    // A read-only aspect is only loaded, and a read-only layout cannot be cleared into: whatever it holds that nobody defined is
    // zero-filled before the pass.
    if (pass.depth) |d| {
        if (d.has_depth and d.depth_read_only) ensureInit(dev, cmd, d.view.texture, attachmentRange(d.view, .depth));
        if (d.has_stencil and d.stencil_read_only) ensureInit(dev, cmd, d.view.texture, attachmentRange(d.view, .stencil));
    }
    var textures: ScopeTextures = .{};
    for (pass.colors) |att| {
        textures.add(att.view.texture, .color_attachment);
        if (att.resolve) |target| textures.add(target.texture, .color_attachment);
    }
    if (pass.depth) |d| textures.add(d.view.texture, if (d.readOnly()) .depth_stencil_read else .depth_stencil_write);
    const buffers = gatherPassUse(dev, cmd, rest, serial, &textures);
    var batch: sync.Batch(max_pass_textures + 1) = .{};
    batch.add(buffers);
    textures.barriers(&batch, serial);
    emit(dev, cmd, &batch);
    var infos: [8]vc.VkRenderingAttachmentInfo = undefined;
    for (pass.colors, infos[0..pass.colors.len]) |att, *info| {
        const tex = att.view.texture;
        // Loading a subresource nobody has written (or that a pass discarded) reads zeros: a load becomes a clear to zero.
        const unwritten = !att.clear and tex.isUninitLocked(attachmentRange(att.view, .all));
        info.* = .{
            .sType = vc.VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO,
            .imageView = vkView(att.view),
            .imageLayout = textures.layoutOf(tex),
            .loadOp = loadOp(att.clear or unwritten),
            .storeOp = if (att.discard) vc.VK_ATTACHMENT_STORE_OP_DONT_CARE else vc.VK_ATTACHMENT_STORE_OP_STORE,
            .clearValue = .{ .color = clearColor(tex.resolved.?, if (unwritten) .{ 0, 0, 0, 0 } else att.clear_value) },
        };
        if (att.resolve) |target| {
            info.resolveMode = vc.VK_RESOLVE_MODE_AVERAGE_BIT;
            info.resolveImageView = vkView(target);
            info.resolveImageLayout = textures.layoutOf(target.texture);
        }
    }
    var depth_info: vc.VkRenderingAttachmentInfo = undefined;
    var stencil_info: vc.VkRenderingAttachmentInfo = undefined;
    if (pass.depth) |d| depthInfos(d, textures.layoutOf(d.view.texture), &depth_info, &stencil_info);
    // What the pass leaves behind: defined contents if stored, undefined (so uninitialised again) if discarded. A resolve target is
    // written whole, whatever happens to the multisampled attachment.
    for (pass.colors) |att| {
        att.view.texture.setInitLocked(attachmentRange(att.view, .all), !att.discard);
        if (att.resolve) |target| target.texture.setInitLocked(attachmentRange(target, .all), true);
    }
    if (pass.depth) |d| {
        if (d.has_depth and !d.depth_read_only) d.view.texture.setInitLocked(attachmentRange(d.view, .depth), !d.depth_discard);
        if (d.has_stencil and !d.stencil_read_only) d.view.texture.setInitLocked(attachmentRange(d.view, .stencil), !d.stencil_discard);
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
    beginTimestamps(dev, cmd, pass.timestamps, rest, serial);
    dev.hal.vulkan.fns.vkCmdBeginRendering.?(cmd, &rendering);
    const viewport = vkViewport(0, 0, @floatFromInt(pass.width), @floatFromInt(pass.height), 0, 1);
    dev.hal.vulkan.fns.vkCmdSetViewport.?(cmd, 0, 1, &viewport);
    const scissor: vc.VkRect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = .{ .width = pass.width, .height = pass.height } };
    dev.hal.vulkan.fns.vkCmdSetScissor.?(cmd, 0, 1, &scissor);
    dev.hal.vulkan.fns.vkCmdSetStencilReference.?(cmd, vc.VK_STENCIL_FACE_FRONT_AND_BACK, 0);
}

/// Writes the timestamp of query `index` of `set` at the point the pass's commands reach: `ALL_COMMANDS` waits for everything
/// recorded before it, which is where WebGPU puts the start of a pass and, written after the pass, its end.
fn writeTimestamp(dev: *Device, cmd: vc.VkCommandBuffer, set: *query_mod.QuerySet, index: u32) void {
    dev.hal.vulkan.fns.vkCmdWriteTimestamp2.?(cmd, vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT, vkQueries(set), index);
}

/// The query resets of one pass, merged into runs of adjacent queries of one set as they are added.
const PassResets = struct {
    dev: *Device,
    cmd: vc.VkCommandBuffer,
    serial: u64,
    run: ?struct { set: *query_mod.QuerySet, first: u32, count: u32 } = null,

    /// Resets query `index` of `set`, with the run before it when it extends it. The set is stamped with the submission's serial.
    fn add(self: *PassResets, set: *query_mod.QuerySet, index: u32) void {
        set.last_use_serial = self.serial;
        if (self.run) |*r| if (r.set == set and r.first + r.count == index) {
            r.count += 1;
            return;
        };
        self.flush();
        self.run = .{ .set = set, .first = index, .count = 1 };
    }

    /// Records the run being gathered.
    fn flush(self: *PassResets) void {
        const r = self.run orelse return;
        self.dev.hal.vulkan.fns.vkCmdResetQueryPool.?(self.cmd, vkQueries(r.set), r.first, r.count);
        self.run = null;
    }
};

/// Resets every query a pass writes, `ts` at its ends and the timestamps written inside it (`rest` being what the pass records),
/// and writes its beginning timestamp. Vulkan wants a query reset before every write and allows no reset inside a render pass,
/// so the resets all come before the pass; the encoder made sure the pass writes each query once.
fn beginTimestamps(dev: *Device, cmd: vc.VkCommandBuffer, ts: ?encoder.TimestampWrites, rest: []const encoder.Command, serial: u64) void {
    var resets: PassResets = .{ .dev = dev, .cmd = cmd, .serial = serial };
    if (ts) |w| {
        if (w.begin) |b| resets.add(w.set, b);
        if (w.end) |e| resets.add(w.set, e);
    }
    for (rest) |command| switch (command) {
        .end_render_pass, .end_compute_pass => break,
        .write_timestamp => |q| resets.add(q.set, q.index),
        else => {},
    };
    resets.flush();
    if (ts) |w| if (w.begin) |b| writeTimestamp(dev, cmd, w.set, b);
}

/// Records a `resolveQuerySet`: the queries the command buffer wrote are copied as 64-bit values, each run in one call, with the
/// copy waiting for them; the ones it did not write are zero-filled, since a copy that waits for a query nobody writes never ends.
fn resolveQueries(dev: *Device, cmd: vc.VkCommandBuffer, r: encoder.QueryResolve, serial: u64) void {
    var batch: sync.Batch(1) = .{};
    batch.add(sync.bufferBarrier(r.dst.tracker.use(.copy_dst)));
    emit(dev, cmd, &batch);
    const bytes = query_mod.result_bytes;
    var at: usize = 0;
    while (at < r.written.len) {
        var end = at + 1;
        while (end < r.written.len and r.written[end] == r.written[at]) end += 1;
        const offset = r.dst_offset + at * bytes;
        const run: u32 = @intCast(end - at);
        if (r.written[at]) {
            dev.hal.vulkan.fns.vkCmdCopyQueryPoolResults.?(cmd, vkQueries(r.set), r.first + @as(u32, @intCast(at)), run, vkBuffer(r.dst), offset, bytes, vc.VK_QUERY_RESULT_64_BIT | vc.VK_QUERY_RESULT_WAIT_BIT);
        } else {
            dev.hal.vulkan.fns.vkCmdFillBuffer.?(cmd, vkBuffer(r.dst), offset, run * bytes, 0);
        }
        at = end;
    }
    r.set.last_use_serial = serial;
    r.dst.last_use_serial = serial;
}

/// The one subresource an attachment view is, in `aspect` (a texture of a single aspect ignores it).
fn attachmentRange(view: *const texture_mod.TextureView, aspect: @import("format.zig").Aspect) Texture.SubRange {
    return .{ .mip = view.info.base_mip, .layer = view.info.base_layer, .layers = 1, .aspect = aspect };
}

/// Ends a render pass. A discarded attachment was stored with `DONT_CARE` and is already marked uninitialised; the next use that
/// reads it zero-fills it (see `ensureInit`), or the next pass that loads it clears it.
fn endPass(dev: *Device, cmd: vc.VkCommandBuffer) void {
    dev.hal.vulkan.fns.vkCmdEndRendering.?(cmd);
}

fn imageSubresource(region: texture_mod.TexelRegion, tex: *const Texture, extent: texture_mod.Triple) vc.VkImageSubresourceLayers {
    const is_3d = tex.info.dimension == c.WGPUTextureDimension_3D;
    return .{
        .aspectMask = @import("vulkan/format.zig").aspectMask(tex.resolved.?, region.aspect),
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

/// Records one dispatch: the barriers of every buffer the groups bind (one scope, folded into one barrier) and of every texture
/// (zero-filled first if nothing defined it), the pipeline and the descriptor sets that changed since the last dispatch, then the
/// dispatch itself.
fn dispatchCompute(dev: *Device, cmd: vc.VkCommandBuffer, st: *ComputeState, count: [3]u32, serial: u64) void {
    const p = st.pipeline.?;
    const l = p.layout.?;
    var merged: ?sync.Barrier = null;
    var textures: ScopeTextures = .{};
    for (l.groups, 0..) |_, i| for (st.groups[i].?.bound) |b| switch (b.res) {
        .buffer => |x| {
            const usage = x.compute orelse continue;
            if (sync.bufferBarrier(x.buffer.tracker.use(usage))) |barrier| merged = sync.mergeBarrier(merged, barrier);
            x.buffer.last_use_serial = serial;
        },
        .texture => |x| textures.bind(dev, cmd, x, .compute),
        .sampler => {},
    };
    var batch: sync.Batch(max_bound_textures + 1) = .{};
    batch.add(merged);
    textures.barriers(&batch, serial);
    emit(dev, cmd, &batch);
    if (st.bound_pipeline != p.handle) {
        dev.hal.vulkan.fns.vkCmdBindPipeline.?(cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, p.handle);
        st.bound_pipeline = p.handle;
    }
    bindSets(dev, cmd, vc.VK_PIPELINE_BIND_POINT_COMPUTE, l, &st.groups, &st.bound_layout, &st.bound_sets);
    dev.hal.vulkan.fns.vkCmdDispatch.?(cmd, count[0], count[1], count[2]);
}

/// Binds the descriptor sets of `groups` that differ from what `bound_sets` says is bound for `layout`; a different layout than
/// last time forgets them all.
fn bindSets(dev: *Device, cmd: vc.VkCommandBuffer, point: vc.VkPipelineBindPoint, layout: *const layout_mod.PipelineLayout, groups: *const [layout_mod.max_groups]?*bind_group_mod.BindGroup, bound_layout: *vc.VkPipelineLayout, bound_sets: *[layout_mod.max_groups]vc.VkDescriptorSet) void {
    if (bound_layout.* != layout.handle) {
        bound_layout.* = layout.handle;
        bound_sets.* = @splat(null);
    }
    for (layout.groups, 0..) |_, i| {
        const set = groups[i].?.set;
        if (bound_sets[i] == set) continue;
        dev.hal.vulkan.fns.vkCmdBindDescriptorSets.?(cmd, point, layout.handle, @intCast(i), 1, &set, 0, null);
        bound_sets[i] = set;
    }
}

/// Records one draw: the pipeline, descriptor sets, vertex buffers and index buffer that changed since the last draw, then the draw.
fn draw(dev: *Device, cmd: vc.VkCommandBuffer, st: *RenderState, comptime indexed: bool, args: anytype) void {
    const p = st.pipeline.?;
    if (st.bound_pipeline != p.handle) {
        dev.hal.vulkan.fns.vkCmdBindPipeline.?(cmd, vc.VK_PIPELINE_BIND_POINT_GRAPHICS, p.handle);
        st.bound_pipeline = p.handle;
    }
    bindSets(dev, cmd, vc.VK_PIPELINE_BIND_POINT_GRAPHICS, p.layout.?, &st.groups, &st.bound_layout, &st.bound_sets);
    for (p.vertex, 0..) |layout, slot| {
        if (layout.attributes == 0) continue;
        const v = st.vertex[slot].?;
        const buffer = vkBuffer(v.buffer);
        if (st.bound_vertex[slot].buffer == buffer and st.bound_vertex[slot].offset == v.offset) continue;
        dev.hal.vulkan.fns.vkCmdBindVertexBuffers.?(cmd, @intCast(slot), 1, &buffer, &v.offset);
        st.bound_vertex[slot] = .{ .buffer = buffer, .offset = v.offset };
    }
    if (indexed) {
        const ix = st.index.?;
        const buffer = vkBuffer(ix.buffer);
        const vk_type = ix.format.vkType();
        if (st.bound_index.buffer != buffer or st.bound_index.offset != ix.offset or st.bound_index.type != vk_type) {
            dev.hal.vulkan.fns.vkCmdBindIndexBuffer.?(cmd, buffer, ix.offset, vk_type);
            st.bound_index = .{ .buffer = buffer, .type = vk_type, .offset = ix.offset };
        }
        dev.hal.vulkan.fns.vkCmdDrawIndexed.?(cmd, args.index_count, args.instance_count, args.first_index, args.base_vertex, args.first_instance);
    } else {
        dev.hal.vulkan.fns.vkCmdDraw.?(cmd, args.vertex_count, args.instance_count, args.first_vertex, args.first_instance);
    }
}

/// Opens a debug label in `cmd` when the instance has `VK_EXT_debug_utils` (a no-op without it).
fn beginLabel(dev: *Device, cmd: vc.VkCommandBuffer, name: [:0]const u8) void {
    const live = &dev.instance().live().vulkan;
    if (!live.debug_utils) return;
    const begin = live.fns.vkCmdBeginDebugUtilsLabelEXT orelse return;
    const label: vc.VkDebugUtilsLabelEXT = .{ .sType = vc.VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT, .pLabelName = name.ptr };
    begin(cmd, &label);
}

/// Closes the innermost debug label (a no-op without `VK_EXT_debug_utils`).
fn endLabel(dev: *Device, cmd: vc.VkCommandBuffer) void {
    const live = &dev.instance().live().vulkan;
    if (!live.debug_utils) return;
    const end = live.fns.vkCmdEndDebugUtilsLabelEXT orelse return;
    end(cmd);
}

/// Records every command of `cbs` into `cmd`, tracking the state of the buffers and textures they use and stamping them with
/// `serial`. Returns whether a buffer the CPU may map to read was written (the caller then ends the buffer with a `hostBarrier`).
pub fn record(dev: *Device, commands: hal.Commands, cbs: []const *encoder.CommandBuffer, serial: u64) bool {
    const cmd = commands.vulkan;
    var host_visible_write = false;
    for (cbs) |cb| {
        var compute: ComputeState = .{};
        var render: RenderState = .{};
        var in_render = false;
        var pass_timestamps: ?encoder.TimestampWrites = null;
        for (cb.commands, 0..) |*command, at| switch (command.*) {
            .copy_buffer => |copy| {
                var batch: sync.Batch(2) = .{};
                batch.add(sync.bufferBarrier(copy.src.tracker.use(.copy_src)));
                batch.add(sync.bufferBarrier(copy.dst.tracker.use(.copy_dst)));
                emit(dev, cmd, &batch);
                copyRegion(dev, cmd, vkBuffer(copy.src), copy.src_offset, vkBuffer(copy.dst), copy.dst_offset, copy.size);
                copy.src.last_use_serial = serial;
                copy.dst.last_use_serial = serial;
                if (copy.dst.usage & map_read != 0) host_visible_write = true;
            },
            .copy_buffer_to_texture => |copy| {
                prepareWrite(dev, cmd, copy.texture, copy.region, copy.extent);
                var batch: sync.Batch(2) = .{};
                batch.add(sync.bufferBarrier(copy.buffer.tracker.use(.copy_src)));
                const layout = textureScope(&batch, copy.texture, copy_dst_only);
                emit(dev, cmd, &batch);
                const region = vk_texture.bufferImageRegion(copy.texture.info, copy.texture.resolved.?, copy.region, copy.extent, copy.offset, copy.row_texels, copy.image_rows);
                dev.hal.vulkan.fns.vkCmdCopyBufferToImage.?(cmd, vkBuffer(copy.buffer), vkImage(copy.texture), layout, 1, &region);
                copy.buffer.last_use_serial = serial;
                copy.texture.last_use_serial = serial;
            },
            .copy_texture_to_buffer => |copy| {
                ensureInit(dev, cmd, copy.texture, texture_mod.copyRange(copy.texture.info, copy.region, copy.extent));
                var batch: sync.Batch(2) = .{};
                batch.add(sync.bufferBarrier(copy.buffer.tracker.use(.copy_dst)));
                const layout = textureScope(&batch, copy.texture, copy_src_only);
                emit(dev, cmd, &batch);
                const region = vk_texture.bufferImageRegion(copy.texture.info, copy.texture.resolved.?, copy.region, copy.extent, copy.offset, copy.row_texels, copy.image_rows);
                dev.hal.vulkan.fns.vkCmdCopyImageToBuffer.?(cmd, vkImage(copy.texture), layout, vkBuffer(copy.buffer), 1, &region);
                copy.buffer.last_use_serial = serial;
                copy.texture.last_use_serial = serial;
                if (copy.buffer.usage & map_read != 0) host_visible_write = true;
            },
            .copy_texture_to_texture => |copy| {
                ensureInit(dev, cmd, copy.src, texture_mod.copyRange(copy.src.info, copy.src_region, copy.extent));
                prepareWrite(dev, cmd, copy.dst, copy.dst_region, copy.extent);
                var batch: sync.Batch(2) = .{};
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
                dev.hal.vulkan.fns.vkCmdCopyImage.?(cmd, vkImage(copy.src), src_layout, vkImage(copy.dst), dst_layout, 1, &region);
                copy.src.last_use_serial = serial;
                copy.dst.last_use_serial = serial;
            },
            .begin_render_pass => |*pass| {
                render = .{};
                in_render = true;
                pass_timestamps = pass.timestamps;
                beginPass(dev, cmd, pass, cb.commands[at + 1 ..], serial);
            },
            .end_render_pass => {
                in_render = false;
                endPass(dev, cmd);
                if (pass_timestamps) |ts| if (ts.end) |e| writeTimestamp(dev, cmd, ts.set, e);
                pass_timestamps = null;
            },
            .resolve_query_set => |r| resolveQueries(dev, cmd, r, serial),
            .begin_compute_pass => |ts| {
                compute = .{};
                pass_timestamps = ts;
                beginTimestamps(dev, cmd, ts, cb.commands[at + 1 ..], serial);
            },
            .end_compute_pass => {
                if (pass_timestamps) |ts| if (ts.end) |e| writeTimestamp(dev, cmd, ts.set, e);
                pass_timestamps = null;
            },
            .write_timestamp => |q| writeTimestamp(dev, cmd, q.set, q.index),
            .set_compute_pipeline => |p| compute.pipeline = p,
            .set_bind_group => |g| if (in_render) {
                render.groups[g.index] = g.group;
            } else {
                compute.groups[g.index] = g.group;
            },
            .dispatch => |d| dispatchCompute(dev, cmd, &compute, .{ d.x, d.y, d.z }, serial),
            .set_render_pipeline => |p| render.pipeline = p,
            .set_vertex_buffer => |v| render.vertex[v.slot] = .{ .buffer = v.buffer, .offset = v.offset },
            .set_index_buffer => |v| render.index = .{ .buffer = v.buffer, .format = v.format, .offset = v.offset },
            .set_viewport => |v| {
                const viewport = vkViewport(v.x, v.y, v.width, v.height, v.min_depth, v.max_depth);
                dev.hal.vulkan.fns.vkCmdSetViewport.?(cmd, 0, 1, &viewport);
            },
            .set_scissor => |r| {
                const scissor: vc.VkRect2D = .{ .offset = .{ .x = @intCast(r.x), .y = @intCast(r.y) }, .extent = .{ .width = r.width, .height = r.height } };
                dev.hal.vulkan.fns.vkCmdSetScissor.?(cmd, 0, 1, &scissor);
            },
            .set_stencil_reference => |ref| dev.hal.vulkan.fns.vkCmdSetStencilReference.?(cmd, vc.VK_STENCIL_FACE_FRONT_AND_BACK, ref),
            .draw => |d| draw(dev, cmd, &render, false, d),
            .draw_indexed => |d| draw(dev, cmd, &render, true, d),
            .push_debug_group => |name| beginLabel(dev, cmd, name),
            .pop_debug_group => endLabel(dev, cmd),
        };
    }
    return host_visible_write;
}
