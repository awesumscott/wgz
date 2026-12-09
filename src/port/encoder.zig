//! Command encoders and command buffers. An encoder records into a CPU command stream, validating each command as it goes; it
//! keeps its first error and ignores later commands, and `finish` reports that error and returns an invalid command buffer
//! (`docs/design/vulkan-backend.md`, "Validation and errors"). The stream is translated to Vulkan when the buffer is submitted.
//!
//! A render pass locks its encoder from `beginRenderPass` to the pass's `end`: any other command, or `finish`, while it is open is
//! an encoder error.
const std = @import("std");
const c = @import("c");
const object = @import("object.zig");
const carray = @import("carray.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const format = @import("format.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const layout_mod = @import("layout.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");
const render_pipeline_mod = @import("render_pipeline.zig");
const query_mod = @import("query.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;
const TextureView = texture_mod.TextureView;
const Ref = device_mod.Ref;
const Triple = texture_mod.Triple;
const TexelRegion = texture_mod.TexelRegion;
const BindGroup = bind_group_mod.BindGroup;
const ComputePipeline = pipeline_mod.ComputePipeline;
const RenderPipeline = render_pipeline_mod.RenderPipeline;
const IndexFormat = render_pipeline_mod.IndexFormat;
const QuerySet = query_mod.QuerySet;

/// `WGPU_WHOLE_SIZE`: a range of this size runs to the end of its buffer.
const whole_size = std.math.maxInt(u64);

/// A color attachment of a render pass, as recorded.
pub const ColorAttachment = struct {
    view: *TextureView,
    /// Clear at the start (else load).
    clear: bool,
    clear_value: [4]f64,
    /// Discard at the end (else store).
    discard: bool,
    /// The single-sampled view this multisampled attachment resolves into at the end of the pass.
    resolve: ?*TextureView = null,
};

/// The depth-stencil attachment of a render pass, as recorded. An aspect the format lacks has its flags false; a read-only one
/// is loaded and never stored.
pub const DepthAttachment = struct {
    view: *TextureView,
    has_depth: bool,
    has_stencil: bool,
    depth_clear: bool,
    depth_clear_value: f32,
    depth_discard: bool,
    depth_read_only: bool,
    stencil_clear: bool,
    stencil_clear_value: u32,
    stencil_discard: bool,
    stencil_read_only: bool,

    /// Whether every aspect the format has is read-only (the attachment stays in a read-only layout).
    pub fn readOnly(self: DepthAttachment) bool {
        return (!self.has_depth or self.depth_read_only) and (!self.has_stencil or self.stencil_read_only);
    }
};

/// Where a render pass writes timestamps, as recorded: a null index writes nothing at that end.
pub const TimestampWrites = struct {
    set: *QuerySet,
    begin: ?u32,
    end: ?u32,
};

/// A render pass, as recorded: its attachments and the extent they share.
pub const RenderPass = struct {
    colors: []const ColorAttachment,
    depth: ?DepthAttachment = null,
    width: u32,
    height: u32,
    samples: u32 = 1,
    timestamps: ?TimestampWrites = null,
    /// The occlusion query set the pass's `beginOcclusionQuery` writes (a reference is held).
    occlusion: ?*QuerySet = null,
};

/// A `resolveQuerySet`, as recorded. `written` has one entry per resolved query: whether something wrote it earlier in the command
/// buffer (the rest reads as zero, since a copy that waits for a query nobody wrote never finishes).
pub const QueryResolve = struct {
    set: *QuerySet,
    first: u32,
    written: []const bool,
    dst: *Buffer,
    dst_offset: u64,
};

/// A copy between a buffer and a texture, as recorded. `row_texels` and `image_rows` are zero for tightly packed data.
pub const BufferTextureCopy = struct {
    buffer: *Buffer,
    offset: u64,
    row_texels: u32,
    image_rows: u32,
    texture: *Texture,
    region: TexelRegion,
    extent: Triple,
};

/// One recorded command.
pub const Command = union(enum) {
    copy_buffer: struct { src: *Buffer, src_offset: u64, dst: *Buffer, dst_offset: u64, size: u64 },
    copy_buffer_to_texture: BufferTextureCopy,
    copy_texture_to_buffer: BufferTextureCopy,
    copy_texture_to_texture: struct { src: *Texture, src_region: TexelRegion, dst: *Texture, dst_region: TexelRegion, extent: Triple },
    begin_render_pass: RenderPass,
    end_render_pass,
    resolve_query_set: QueryResolve,
    /// Starts a compute pass, with the timestamps it writes at its start and end: nothing is bound yet.
    begin_compute_pass: ?TimestampWrites,
    /// Ends a compute pass (its end timestamp is written here).
    end_compute_pass,
    /// A timestamp written inside a pass (`timestamp_query_inside_passes`). The pass's start resets the query, as Vulkan allows no
    /// reset inside a render pass.
    write_timestamp: PassQuery,
    /// An occlusion query begun inside a render pass, reset (as a timestamp written inside one) at the pass's start.
    begin_occlusion_query: PassQuery,
    /// The end of the occlusion query begun last in the pass.
    end_occlusion_query: PassQuery,
    set_compute_pipeline: *ComputePipeline,
    set_bind_group: struct { index: u32, group: *BindGroup },
    /// Bytes of the pass's immediates from `offset`, held in the command (`len` of them, at most `max_immediate_size`, which
    /// the command's largest kinds are bigger than).
    set_immediates: Immediates,
    dispatch: struct { x: u32, y: u32, z: u32 },
    set_render_pipeline: *RenderPipeline,
    /// A vertex buffer range (the size is resolved).
    set_vertex_buffer: struct { slot: u32, buffer: *Buffer, offset: u64, size: u64 },
    /// An index buffer range (the size is resolved).
    set_index_buffer: struct { buffer: *Buffer, format: IndexFormat, offset: u64, size: u64 },
    set_viewport: struct { x: f32, y: f32, width: f32, height: f32, min_depth: f32, max_depth: f32 },
    set_scissor: struct { x: u32, y: u32, width: u32, height: u32 },
    set_stencil_reference: u32,
    draw: struct { vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32 },
    draw_indexed: struct { index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32 },
    /// A draw whose arguments the GPU reads from a buffer (`drawIndirect`).
    draw_indirect: Indirect,
    /// An indexed draw whose arguments the GPU reads from a buffer (`drawIndexedIndirect`).
    draw_indexed_indirect: Indirect,
    /// A dispatch whose workgroup counts the GPU reads from a buffer (`dispatchWorkgroupsIndirect`).
    dispatch_indirect: Indirect,
    /// A debug group label, owned by the command stream.
    push_debug_group: [:0]const u8,
    pop_debug_group,
};

/// A `setImmediates`, as recorded: `len` bytes at `offset` of the pass's immediates.
pub const Immediates = struct {
    offset: u32,
    len: u8,
    data: [layout_mod.max_immediate_size]u8,

    /// The bytes set.
    pub fn bytes(self: *const Immediates) []const u8 {
        return self.data[0..self.len];
    }
};

comptime {
    std.debug.assert(@sizeOf(Immediates) <= @sizeOf(RenderPass)); // holding the bytes makes no command bigger
}

/// Where an indirect draw or dispatch reads its arguments: at `offset` of `buffer` (a reference is held), `max` records packed (a
/// multi-draw's; 1 otherwise), of which a multi-draw with a `count` draws as many as the word there says, at most `max`.
pub const Indirect = struct {
    buffer: *Buffer,
    offset: u64,
    max: u32 = 1,
    count: ?IndirectCount = null,
};

/// Where a multi-draw reads how many records it draws (`multi_draw_indirect_count`): a word at `offset` of `buffer` (a reference is
/// held).
pub const IndirectCount = struct {
    buffer: *Buffer,
    offset: u64,
};

/// The calls that read their arguments from a buffer, each a record of WebGPU's indirect parameters: four 32-bit words for a draw,
/// five for an indexed draw, three for a dispatch.
pub const IndirectKind = enum {
    draw,
    draw_indexed,
    dispatch,

    /// The bytes of one record.
    pub fn size(self: IndirectKind) u32 {
        return switch (self) {
            .draw => 16,
            .draw_indexed => 20,
            .dispatch => 12,
        };
    }
};

/// Why `buf` cannot hold `bytes` of arguments at `offset` for a call on `dev`, or null. The state, the alignment and the bounds are
/// kept in every build, since the driver must read inside the buffer; the device and the usage are validation's.
pub fn indirectProblem(dev: *const Device, buf: *const Buffer, offset: u64, bytes: u64) ?events.Message {
    if (buf.stateProblem()) |m| return .print("the indirect buffer: {s}", .{m});
    if (offset % 4 != 0) return .print("the indirect offset {d} is not a multiple of 4", .{offset});
    if (offset > buf.size or bytes > buf.size - offset) return .print("the {d} bytes of arguments at offset {d} run past the indirect buffer's {d} bytes", .{ bytes, offset, buf.size });
    if (!errors.validation) return null;
    if (buf.device != dev) return .init("the indirect buffer belongs to another device than the encoder");
    if (buf.usage & c.WGPUBufferUsage_Indirect == 0) return .init("the indirect buffer lacks the INDIRECT usage");
    return null;
}

/// Why the groups `l` binds cannot be in one scope with `buf` read as indirect arguments, or null: a binding that writes the buffer
/// in `mode` conflicts with that read (WebGPU's usage scope validation; validation's).
pub fn indirectScopeConflict(l: *const layout_mod.PipelineLayout, groups: *const [layout_mod.max_groups]?*BindGroup, buf: *const Buffer, mode: bind_group_mod.ScopeMode) ?events.Message {
    if (!errors.validation) return null;
    for (l.groups, 0..) |_, i| for (groups[i].?.bound) |b| switch (b.res) {
        .buffer => |x| if (x.buffer == buf and x.writesIn(mode)) return .print("binding {d} of group {d} writes the indirect buffer, which the call reads", .{ b.binding, i }),
        else => {},
    };
    return null;
}

fn containsBuffer(list: []const *const Buffer, buf: *const Buffer) bool {
    return std.mem.indexOfScalar(*const Buffer, list, buf) != null;
}

/// The queries of `set` that passes recorded so far write.
const WrittenQueries = struct {
    set: *QuerySet,
    bits: []bool,
};

/// A query a pass writes: one of its own timestamp writes, a timestamp written inside it or an occlusion query.
pub const PassQuery = struct {
    set: *QuerySet,
    index: u32,
};

/// What stopped an encoder.
const Failure = struct {
    kind: errors.Kind,
    message: events.Message,
};

/// Why a buffer-to-buffer copy is not allowed, or null. `src_size` and `dst_size` are the buffers' sizes.
pub fn copyProblem(src: *const Buffer, src_offset: u64, dst: *const Buffer, dst_offset: u64, size: u64) ?events.Message {
    if (src.object.state() == .invalid) return .init("the source buffer is invalid");
    if (dst.object.state() == .invalid) return .init("the destination buffer is invalid");
    if (src_offset > src.size or size > src.size - src_offset) return .print("the copy of {d} bytes at offset {d} runs past the source buffer's {d} bytes", .{ size, src_offset, src.size });
    if (dst_offset > dst.size or size > dst.size - dst_offset) return .print("the copy of {d} bytes at offset {d} runs past the destination buffer's {d} bytes", .{ size, dst_offset, dst.size });
    if (!errors.validation) return null;
    if (src.usage & c.WGPUBufferUsage_CopySrc == 0) return .init("the source buffer lacks the COPY_SRC usage");
    if (dst.usage & c.WGPUBufferUsage_CopyDst == 0) return .init("the destination buffer lacks the COPY_DST usage");
    if (src.device != dst.device) return .init("the buffers belong to another device than the encoder");
    if (src_offset % 4 != 0 or dst_offset % 4 != 0 or size % 4 != 0) return .print("the offsets {d} and {d} and the size {d} must be multiples of 4", .{ src_offset, dst_offset, size });
    if (src == dst) return .init("the source and destination are the same buffer");
    return null;
}

/// The buffer side of a copy with a texture.
pub const BufferSide = struct {
    buffer: *const Buffer,
    layout: texture_mod.DataLayout,
};

/// The texture side of a copy (or of `writeTexture`).
pub const TextureSide = struct {
    texture: *const Texture,
    mip: u32,
    origin: Triple,
    aspect: c.WGPUTextureAspect,
};

/// Why a copy between a buffer and a texture is not allowed, or null. `dir` is `.to_buffer` for a texture-to-buffer copy.
pub fn bufferTextureProblem(dev: *const Device, b: BufferSide, t: TextureSide, extent: Triple, dir: format.Direction) ?events.Message {
    if (b.buffer.object.state() == .invalid) return .init("the buffer is invalid");
    if (t.texture.object.state() == .invalid) return .init("the texture is invalid");
    if (b.buffer.device != dev or t.texture.device != dev) return .init("the buffer or the texture belongs to another device than the encoder");
    const spec = t.texture.resolved.?.spec;
    if (t.texture.info.sample_count != 1) return .init("a multisampled texture is not copied to or from a buffer");
    if (errors.validation) {
        const want_buffer: u64 = if (dir == .to_buffer) c.WGPUBufferUsage_CopyDst else c.WGPUBufferUsage_CopySrc;
        const want_texture: u64 = if (dir == .to_buffer) c.WGPUTextureUsage_CopySrc else c.WGPUTextureUsage_CopyDst;
        if (b.buffer.usage & want_buffer == 0) return .print("the buffer lacks the {s} usage", .{if (dir == .to_buffer) "COPY_DST" else "COPY_SRC"});
        if (t.texture.info.usage & want_texture == 0) return .print("the texture lacks the {s} usage", .{if (dir == .to_buffer) "COPY_SRC" else "COPY_DST"});
    }
    const aspect = format.aspectOf(spec, t.aspect) orelse return .init("the texture's format has no such aspect");
    const texel = format.copyTexel(spec, aspect, dir) orelse return .print("the {s} format {s} cannot be copied {s} this way (a depth-stencil format is copied one aspect at a time, and not every aspect can be)", .{ if (spec.isDepthStencil()) "depth-stencil" else "color", spec.name, if (dir == .to_buffer) "to a buffer" else "from a buffer" });
    var text: [256]u8 = undefined;
    if (texture_mod.rangeProblem(&text, t.texture.info, .{ .mip = t.mip, .origin = t.origin, .aspect = aspect }, extent)) |m| return .init(m);
    if (texture_mod.layoutProblem(&text, b.layout, texel, extent, b.buffer.size, 256)) |m| return .init(m);
    if (errors.validation) {
        const align_to: u64 = if (spec.isDepthStencil()) 4 else texel;
        if (b.layout.offset % align_to != 0) return .print("the buffer offset {d} is not a multiple of {d}", .{ b.layout.offset, align_to });
    }
    return null;
}

/// Why a texture-to-texture copy is not allowed, or null.
pub fn textureTextureProblem(dev: *const Device, src: TextureSide, dst: TextureSide, extent: Triple) ?events.Message {
    if (src.texture.object.state() == .invalid) return .init("the source texture is invalid");
    if (dst.texture.object.state() == .invalid) return .init("the destination texture is invalid");
    if (src.texture.device != dev or dst.texture.device != dev) return .init("a texture belongs to another device than the encoder");
    const s = src.texture.info;
    const d = dst.texture.info;
    if (!format.copyCompatible(s.format, d.format)) return .init("the textures have different formats");
    if (s.dimension != d.dimension) return .init("the textures have different dimensions");
    if (s.sample_count != d.sample_count) return .init("the textures have different sample counts");
    if (s.sample_count != 1) return .init("the port does not copy multisampled textures");
    const spec = src.texture.resolved.?.spec;
    const src_aspect = format.aspectOf(spec, src.aspect) orelse return .init("the format has no such source aspect");
    const dst_aspect = format.aspectOf(spec, dst.aspect) orelse return .init("the format has no such destination aspect");
    if (errors.validation) {
        if (s.usage & c.WGPUTextureUsage_CopySrc == 0) return .init("the source texture lacks the COPY_SRC usage");
        if (d.usage & c.WGPUTextureUsage_CopyDst == 0) return .init("the destination texture lacks the COPY_DST usage");
        if (src_aspect != format.wholeAspect(spec) or dst_aspect != format.wholeAspect(spec)) return .init("a texture-to-texture copy names all aspects of the format");
    }
    var text: [256]u8 = undefined;
    if (texture_mod.rangeProblem(&text, s, .{ .mip = src.mip, .origin = src.origin, .aspect = src_aspect }, extent)) |m| return .print("source: {s}", .{m});
    if (texture_mod.rangeProblem(&text, d, .{ .mip = dst.mip, .origin = dst.origin, .aspect = dst_aspect }, extent)) |m| return .print("destination: {s}", .{m});
    if (spec.isDepthStencil() and (extent.x != s.mipWidth(src.mip) or extent.y != s.mipHeight(src.mip) or src.origin.x != 0 or src.origin.y != 0 or dst.origin.x != 0 or dst.origin.y != 0)) {
        return .init("a depth-stencil texture is copied whole");
    }
    if (src.texture == dst.texture and texture_mod.overlaps(s.dimension == c.WGPUTextureDimension_3D, .{ .mip = src.mip, .origin = src.origin, .aspect = src_aspect }, extent, .{ .mip = dst.mip, .origin = dst.origin, .aspect = dst_aspect }, extent)) {
        return .init("the source and destination are the same texels of one texture");
    }
    return null;
}

/// Why `tw` cannot be a pass's timestamp writes on `dev`, or null: the set is a usable timestamp set of the device, at least one
/// index is given, each is in range, and the two differ.
pub fn timestampWritesProblem(dev: *const Device, tw: *const c.WGPUPassTimestampWrites, comptime op: []const u8) ?events.Message {
    const handle = tw.querySet orelse return .init("the timestamp writes name no query set");
    const set: *const QuerySet = object.cast(QuerySet, handle, op);
    if (set.stateProblem()) |m| return .print("the timestamp writes' query set: {s}", .{m});
    if (set.device != dev) return .init("the timestamp writes' query set belongs to another device than the encoder");
    if (set.type != .timestamp) return .init("the timestamp writes' query set is not a timestamp set");
    const begin = tw.beginningOfPassWriteIndex;
    const end = tw.endOfPassWriteIndex;
    if (begin == query_mod.undefined_index and end == query_mod.undefined_index) return .init("the timestamp writes give neither a beginning nor an end index");
    if (begin != query_mod.undefined_index and begin >= set.count) return .print("the beginning index {d} is not below the query set's {d} queries", .{ begin, set.count });
    if (end != query_mod.undefined_index and end >= set.count) return .print("the end index {d} is not below the query set's {d} queries", .{ end, set.count });
    if (begin == end) return .print("the beginning and the end index are both {d}", .{begin});
    return null;
}

/// Why a render pass descriptor is not allowed, or null. A descriptor with something the port does not do yet is reported as such.
pub fn renderPassProblem(dev: *const Device, desc: *const c.WGPURenderPassDescriptor) ?events.Message {
    if (desc.timestampWrites) |tw| if (timestampWritesProblem(dev, tw, "wgpuCommandEncoderBeginRenderPass")) |m| return m;
    if (desc.occlusionQuerySet) |handle| {
        const set: *const QuerySet = object.cast(QuerySet, handle, "wgpuCommandEncoderBeginRenderPass");
        if (set.stateProblem()) |m| return .print("the occlusion query set: {s}", .{m});
        if (set.device != dev) return .init("the occlusion query set belongs to another device than the encoder");
        if (set.type != .occlusion) return .init("the occlusion query set is not an occlusion set");
    }
    if (desc.colorAttachmentCount == 0 and desc.depthStencilAttachment == null) return .init("a render pass has at least one attachment");
    if (desc.colorAttachmentCount > dev.limits.maxColorAttachments) return .print("{d} color attachments are above maxColorAttachments {d}", .{ desc.colorAttachmentCount, dev.limits.maxColorAttachments });
    var width: u32 = 0;
    var height: u32 = 0;
    var samples: u32 = 0;
    var bytes: u32 = 0;
    const colors = carray.slice(desc.colorAttachments, desc.colorAttachmentCount);
    for (colors, 0..) |att, i| {
        const view: *const TextureView = object.cast(TextureView, att.view, "wgpuCommandEncoderBeginRenderPass");
        if (view.object.state() == .invalid) return .print("color attachment {d} is an invalid texture view", .{i});
        if (view.texture.device != dev) return .print("color attachment {d} belongs to another device than the encoder", .{i});
        if (att.loadOp != c.WGPULoadOp_Load and att.loadOp != c.WGPULoadOp_Clear) return .print("color attachment {d} has no load op (Load or Clear)", .{i});
        if (att.storeOp != c.WGPUStoreOp_Store and att.storeOp != c.WGPUStoreOp_Discard) return .print("color attachment {d} has no store op (Store or Discard)", .{i});
        const spec = view.texture.resolved.?.spec;
        const dimension_ok = view.info.dimension == c.WGPUTextureViewDimension_2D or view.info.dimension == c.WGPUTextureViewDimension_3D;
        if (!dimension_ok or view.info.mip_count != 1 or view.info.layer_count != 1) return .print("color attachment {d} is not a single-level, single-layer 2D or 3D view", .{i});
        if (view.texture.info.dimension == c.WGPUTextureDimension_3D and att.depthSlice == texture_mod.undefined_u32) return .print("color attachment {d} is a 3D texture and needs a depth slice", .{i});
        if (view.texture.info.dimension != c.WGPUTextureDimension_3D and att.depthSlice != texture_mod.undefined_u32) return .print("color attachment {d} has a depth slice but is not a 3D texture", .{i});
        if (view.texture.info.dimension == c.WGPUTextureDimension_3D) return .init("3D color attachments arrive with a later slice of the port");
        if (i == 0) {
            width = view.width();
            height = view.height();
            samples = view.texture.info.sample_count;
        } else if (view.width() != width or view.height() != height) {
            return .print("color attachment {d} is {d}x{d}, the first is {d}x{d}", .{ i, view.width(), view.height(), width, height });
        } else if (view.texture.info.sample_count != samples) {
            return .print("color attachment {d} has {d} samples, the first has {d}", .{ i, view.texture.info.sample_count, samples });
        }
        if (att.resolveTarget) |target| if (resolveProblem(dev, view, object.cast(TextureView, target, "wgpuCommandEncoderBeginRenderPass"), colors[0..i])) |m| return .print("color attachment {d}: {s}", .{ i, m.text() });
        if (!errors.validation) continue;
        if (view.info.usage & c.WGPUTextureUsage_RenderAttachment == 0) return .print("color attachment {d} lacks the RENDER_ATTACHMENT usage", .{i});
        if (!spec.render or spec.isDepthStencil()) return .print("color attachment {d} has the format {s}, which is not a color render target", .{ i, spec.name });
        bytes += spec.texel;
        for (colors[0..i]) |earlier| {
            const other: *const TextureView = object.cast(TextureView, earlier.view, "wgpuCommandEncoderBeginRenderPass");
            if (other.texture == view.texture and other.info.base_mip == view.info.base_mip and other.info.base_layer == view.info.base_layer) return .print("color attachment {d} is the same texture subresource as an earlier attachment", .{i});
        }
    }
    if (errors.validation and bytes > dev.limits.maxColorAttachmentBytesPerSample) return .print("the attachments take {d} bytes per sample, above maxColorAttachmentBytesPerSample {d}", .{ bytes, dev.limits.maxColorAttachmentBytesPerSample });
    if (desc.depthStencilAttachment) |ds| {
        const shared: ?Shared = if (desc.colorAttachmentCount == 0) null else .{ .width = width, .height = height, .samples = samples };
        if (depthStencilProblem(dev, ds, shared)) |m| return .print("the depth-stencil attachment {s}", .{m.text()});
    }
    return null;
}

/// Why `target` cannot be where the multisampled color attachment `view` resolves to, or null. `earlier` are the color attachments
/// before it, which the target must not be a subresource of (a target is a single-sampled attachment of its own).
fn resolveProblem(dev: *const Device, view: *const TextureView, target: *const TextureView, earlier: []const c.WGPURenderPassColorAttachment) ?events.Message {
    if (target.object.state() == .invalid) return .init("has an invalid resolve target");
    if (target.texture.device != dev) return .init("has a resolve target of another device than the encoder");
    if (view.texture.info.sample_count == 1) return .init("has a resolve target but is not multisampled");
    if (target.texture.info.sample_count != 1) return .init("has a multisampled resolve target");
    if (target.info.dimension != c.WGPUTextureViewDimension_2D or target.info.mip_count != 1 or target.info.layer_count != 1) return .init("has a resolve target that is not a single-level, single-layer 2D view");
    if (target.width() != view.width() or target.height() != view.height()) return .print("is {d}x{d}, and its resolve target {d}x{d}", .{ view.width(), view.height(), target.width(), target.height() });
    if (target.texture.info.format != view.texture.info.format) return .init("has a resolve target of another format");
    if (!errors.validation) return null;
    if (target.info.usage & c.WGPUTextureUsage_RenderAttachment == 0) return .init("has a resolve target that lacks the RENDER_ATTACHMENT usage");
    if (!view.texture.resolved.?.caps.contains(.resolve)) return .print("has the format {s}, which does not resolve", .{view.texture.resolved.?.spec.name});
    for (earlier) |att| {
        const other: *const TextureView = object.cast(TextureView, att.view, "wgpuCommandEncoderBeginRenderPass");
        const same_target = other.texture == target.texture and other.info.base_mip == target.info.base_mip and other.info.base_layer == target.info.base_layer;
        const same_resolve = if (att.resolveTarget) |r| blk: {
            const ot: *const TextureView = object.cast(TextureView, r, "wgpuCommandEncoderBeginRenderPass");
            break :blk ot.texture == target.texture and ot.info.base_mip == target.info.base_mip and ot.info.base_layer == target.info.base_layer;
        } else false;
        if (same_target or same_resolve) return .init("has a resolve target that is the same texture subresource as an earlier attachment");
    }
    return null;
}

/// What the color attachments of a pass settle for the depth-stencil attachment: the extent and sample count they share.
const Shared = struct { width: u32, height: u32, samples: u32 };

/// Why a depth-stencil attachment is not allowed (the message continues "the depth-stencil attachment ..."), or null. `shared` is
/// the extent and sample count of the color attachments, or null when there are none.
fn depthStencilProblem(dev: *const Device, ds: *const c.WGPURenderPassDepthStencilAttachment, shared: ?Shared) ?events.Message {
    const view: *const TextureView = object.cast(TextureView, ds.view, "wgpuCommandEncoderBeginRenderPass");
    if (view.object.state() == .invalid) return .init("is an invalid texture view");
    if (view.texture.device != dev) return .init("belongs to another device than the encoder");
    const spec = view.texture.resolved.?.spec;
    if (!spec.isDepthStencil()) return .print("has the format {s}, which has no depth or stencil", .{spec.name});
    if (view.info.dimension != c.WGPUTextureViewDimension_2D or view.info.mip_count != 1 or view.info.layer_count != 1) return .init("is not a single-level, single-layer 2D view");
    if (view.info.aspect != format.wholeAspect(spec)) return .init("is a view of one aspect of its format, and a depth-stencil attachment shows them all");
    if (shared) |s| {
        if (view.width() != s.width or view.height() != s.height) return .print("is {d}x{d}, the color attachments {d}x{d}", .{ view.width(), view.height(), s.width, s.height });
        if (view.texture.info.sample_count != s.samples) return .print("has {d} samples, the color attachments {d}", .{ view.texture.info.sample_count, s.samples });
    }
    inline for (.{ .{ "depth", spec.aspects.depth, ds.depthReadOnly != 0, ds.depthLoadOp, ds.depthStoreOp }, .{ "stencil", spec.aspects.stencil, ds.stencilReadOnly != 0, ds.stencilLoadOp, ds.stencilStoreOp } }) |a| {
        const name = a[0];
        const present: bool = a[1];
        const read_only: bool = a[2];
        const load_op: c.WGPULoadOp = a[3];
        const store_op: c.WGPUStoreOp = a[4];
        if (!present) {
            if (errors.validation and (load_op != c.WGPULoadOp_Undefined or store_op != c.WGPUStoreOp_Undefined)) return .print("has " ++ name ++ " operations, and the format {s} has no " ++ name, .{spec.name});
        } else if (read_only) {
            if (errors.validation and (load_op != c.WGPULoadOp_Undefined or store_op != c.WGPUStoreOp_Undefined)) return .init("has " ++ name ++ " operations on a read-only aspect");
        } else {
            if (load_op != c.WGPULoadOp_Load and load_op != c.WGPULoadOp_Clear) return .init("has no " ++ name ++ " load op (Load or Clear)");
            if (store_op != c.WGPUStoreOp_Store and store_op != c.WGPUStoreOp_Discard) return .init("has no " ++ name ++ " store op (Store or Discard)");
        }
    }
    if (!errors.validation) return null;
    if (view.info.usage & c.WGPUTextureUsage_RenderAttachment == 0) return .init("lacks the RENDER_ATTACHMENT usage");
    if (spec.aspects.depth and ds.depthReadOnly == 0 and ds.depthLoadOp == c.WGPULoadOp_Clear and !(ds.depthClearValue >= 0 and ds.depthClearValue <= 1)) return .print("has the depth clear value {d}, which is not within 0 to 1", .{ds.depthClearValue});
    return null;
}

/// A command encoder.
pub const CommandEncoder = struct {
    object: object.Object,
    device: *Device,
    /// Holds the command stream; moves to the command buffer at `finish`.
    arena: std.heap.ArenaAllocator,
    commands: std.ArrayList(Command) = .empty,
    /// A reference on every object the commands use; moves to the command buffer at `finish`.
    refs: std.ArrayList(Ref) = .empty,
    failure: ?Failure = null,
    finished: bool = false,
    /// Whether a render pass is open (it holds the encoder's lock).
    pass_open: bool = false,
    /// What the open pass is (for messages): `render` or `compute`.
    pass_name: []const u8 = "render",
    /// Which queries of each query set the passes recorded so far write (in the arena), for `resolveQuerySet`.
    written: std.ArrayList(WrittenQueries) = .empty,
    /// The queries the open pass writes so far (in the arena): Vulkan writes a query once between resets, and the port resets a
    /// pass's queries once, before the pass.
    pass_queries: std.ArrayList(PassQuery) = .empty,

    pub const kind: object.Kind = .command_encoder;

    /// A new encoder (one reference) holding a reference to `dev`.
    pub fn create(dev: *Device) Allocator.Error!*CommandEncoder {
        const self = try dev.gpa().create(CommandEncoder);
        self.* = .{ .object = .init(.command_encoder), .device = dev, .arena = .init(dev.gpa()) };
        object.retain(dev);
        return self;
    }

    /// Frees the encoder; what it recorded and never finished is dropped.
    pub fn destroy(self: *CommandEncoder) void {
        const dev = self.device;
        for (self.refs.items) |r| r.release();
        self.refs.deinit(dev.gpa());
        self.arena.deinit();
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    fn stop(self: *CommandEncoder, kind_: errors.Kind, m: events.Message) void {
        if (self.failure == null) self.failure = .{ .kind = kind_, .message = m };
    }

    /// Whether the encoder takes commands: a finished one reports the misuse now, a failed one swallows them, and one with an open
    /// pass fails.
    fn accepts(self: *CommandEncoder, comptime op: []const u8) bool {
        if (self.finished) {
            self.device.fail(.validation, op, "the encoder was already finished", .{});
            return false;
        }
        if (self.pass_open and self.failure == null) {
            self.stop(.validation, .print(op ++ ": the encoder is locked by a {s} pass that has not ended", .{self.pass_name}));
            return false;
        }
        return self.failure == null;
    }

    /// Room for `n` more references and one more command.
    fn reserve(self: *CommandEncoder, n: usize) bool {
        self.refs.ensureUnusedCapacity(self.device.gpa(), n) catch {
            self.stop(.out_of_memory, .init("out of memory"));
            return false;
        };
        self.commands.ensureUnusedCapacity(self.arena.allocator(), 1) catch {
            self.stop(.out_of_memory, .init("out of memory"));
            return false;
        };
        return true;
    }

    /// `wgpuCommandEncoderCopyBufferToBuffer`.
    pub fn copyBufferToBuffer(self: *CommandEncoder, src: *Buffer, src_offset: u64, dst: *Buffer, dst_offset: u64, size: u64) void {
        if (!self.accepts("wgpuCommandEncoderCopyBufferToBuffer")) return;
        if (copyProblem(src, src_offset, dst, dst_offset, size)) |m| return self.stop(.validation, m);
        if (size == 0) return; // valid, and Vulkan has nothing to do
        if (!self.reserve(2)) return;
        self.commands.appendAssumeCapacity(.{ .copy_buffer = .{ .src = src, .src_offset = src_offset, .dst = dst, .dst_offset = dst_offset, .size = size } });
        object.retain(src);
        object.retain(dst);
        self.refs.appendAssumeCapacity(.{ .buffer = src });
        self.refs.appendAssumeCapacity(.{ .buffer = dst });
    }

    /// `wgpuCommandEncoderCopyBufferToTexture` and `...CopyTextureToBuffer`.
    pub fn copyBufferTexture(self: *CommandEncoder, comptime dir: format.Direction, buf: *Buffer, layout: texture_mod.DataLayout, side: TextureSide, extent: Triple) void {
        const op = if (dir == .to_buffer) "wgpuCommandEncoderCopyTextureToBuffer" else "wgpuCommandEncoderCopyBufferToTexture";
        if (!self.accepts(op)) return;
        if (bufferTextureProblem(self.device, .{ .buffer = buf, .layout = layout }, side, extent, dir)) |m| return self.stop(.validation, m);
        if (extent.x == 0 or extent.y == 0 or extent.z == 0) return; // valid, and there is nothing to copy
        const tex: *Texture = @constCast(side.texture);
        const spec = tex.resolved.?.spec;
        const aspect = format.aspectOf(spec, side.aspect).?;
        const texel = format.copyTexel(spec, aspect, dir).?;
        if (!self.reserve(2)) return;
        const copy: BufferTextureCopy = .{
            .buffer = buf,
            .offset = layout.offset,
            .row_texels = if (layout.bytes_per_row == texture_mod.undefined_u32 or (extent.y == 1 and extent.z == 1)) 0 else layout.bytes_per_row / texel,
            .image_rows = if (layout.rows_per_image == texture_mod.undefined_u32 or extent.z == 1) 0 else layout.rows_per_image,
            .texture = tex,
            .region = .{ .mip = side.mip, .origin = side.origin, .aspect = aspect },
            .extent = extent,
        };
        self.commands.appendAssumeCapacity(if (dir == .to_buffer) .{ .copy_texture_to_buffer = copy } else .{ .copy_buffer_to_texture = copy });
        object.retain(buf);
        object.retain(tex);
        self.refs.appendAssumeCapacity(.{ .buffer = buf });
        self.refs.appendAssumeCapacity(.{ .texture = tex });
    }

    /// `wgpuCommandEncoderCopyTextureToTexture`.
    pub fn copyTextureToTexture(self: *CommandEncoder, src: TextureSide, dst: TextureSide, extent: Triple) void {
        if (!self.accepts("wgpuCommandEncoderCopyTextureToTexture")) return;
        if (textureTextureProblem(self.device, src, dst, extent)) |m| return self.stop(.validation, m);
        if (extent.x == 0 or extent.y == 0 or extent.z == 0) return;
        const s: *Texture = @constCast(src.texture);
        const d: *Texture = @constCast(dst.texture);
        const spec = s.resolved.?.spec;
        const aspect = format.aspectOf(spec, src.aspect).?;
        if (!self.reserve(2)) return;
        self.commands.appendAssumeCapacity(.{ .copy_texture_to_texture = .{
            .src = s,
            .src_region = .{ .mip = src.mip, .origin = src.origin, .aspect = aspect },
            .dst = d,
            .dst_region = .{ .mip = dst.mip, .origin = dst.origin, .aspect = aspect },
            .extent = extent,
        } });
        object.retain(s);
        object.retain(d);
        self.refs.appendAssumeCapacity(.{ .texture = s });
        self.refs.appendAssumeCapacity(.{ .texture = d });
    }

    /// `wgpuCommandEncoderBeginRenderPass`: a pass encoder that records into this encoder until it ends. The result is a dead pass
    /// (it takes commands and ignores them) when the encoder cannot take it or the descriptor is invalid; the encoder then holds
    /// the error for `finish`.
    pub fn beginRenderPass(self: *CommandEncoder, desc: *const c.WGPURenderPassDescriptor) Allocator.Error!*RenderPassEncoder {
        const pass = try RenderPassEncoder.create(self);
        if (!self.accepts("wgpuCommandEncoderBeginRenderPass")) return pass;
        if (renderPassProblem(self.device, desc)) |m| {
            self.stop(.validation, m);
            return pass;
        }
        const n = desc.colorAttachmentCount;
        const colors = self.arena.allocator().alloc(ColorAttachment, n) catch {
            self.stop(.out_of_memory, .init("out of memory"));
            return pass;
        };
        var resolves: usize = 0;
        const given = carray.slice(desc.colorAttachments, n);
        for (given) |att| resolves += @intFromBool(att.resolveTarget != null);
        if (!self.reserve(n + resolves + @intFromBool(desc.depthStencilAttachment != null) + @intFromBool(desc.occlusionQuerySet != null) + 1)) return pass;
        self.pass_queries.clearRetainingCapacity();
        const timestamps = self.noteTimestamps(desc.timestampWrites, "wgpuCommandEncoderBeginRenderPass") orelse if (desc.timestampWrites != null) return pass else null;
        var width: u32 = 0;
        var height: u32 = 0;
        var samples: u32 = 1;
        for (given, colors, 0..) |att, *out, i| {
            const view = object.cast(TextureView, att.view, "wgpuCommandEncoderBeginRenderPass");
            out.* = .{
                .view = view,
                .clear = att.loadOp == c.WGPULoadOp_Clear,
                .clear_value = .{ att.clearValue.r, att.clearValue.g, att.clearValue.b, att.clearValue.a },
                .discard = att.storeOp == c.WGPUStoreOp_Discard,
            };
            if (i == 0) {
                width = view.width();
                height = view.height();
                samples = view.texture.info.sample_count;
            }
            object.retain(view);
            self.refs.appendAssumeCapacity(.{ .view = view });
            if (att.resolveTarget) |target| {
                const rv = object.cast(TextureView, target, "wgpuCommandEncoderBeginRenderPass");
                out.resolve = rv;
                object.retain(rv);
                self.refs.appendAssumeCapacity(.{ .view = rv });
            }
        }
        var depth: ?DepthAttachment = null;
        if (desc.depthStencilAttachment) |ds| {
            const view = object.cast(TextureView, ds.*.view, "wgpuCommandEncoderBeginRenderPass");
            const spec = view.texture.resolved.?.spec;
            depth = .{
                .view = view,
                .has_depth = spec.aspects.depth,
                .has_stencil = spec.aspects.stencil,
                .depth_clear = ds.*.depthLoadOp == c.WGPULoadOp_Clear,
                .depth_clear_value = if (ds.*.depthClearValue == ds.*.depthClearValue) ds.*.depthClearValue else 0, // NaN is the undefined value
                .depth_discard = ds.*.depthStoreOp == c.WGPUStoreOp_Discard,
                .depth_read_only = ds.*.depthReadOnly != 0,
                .stencil_clear = ds.*.stencilLoadOp == c.WGPULoadOp_Clear,
                .stencil_clear_value = ds.*.stencilClearValue,
                .stencil_discard = ds.*.stencilStoreOp == c.WGPUStoreOp_Discard,
                .stencil_read_only = ds.*.stencilReadOnly != 0,
            };
            if (n == 0) {
                width = view.width();
                height = view.height();
                samples = view.texture.info.sample_count;
            }
            object.retain(view);
            self.refs.appendAssumeCapacity(.{ .view = view });
        }
        const occlusion: ?*QuerySet = if (desc.occlusionQuerySet) |h| object.cast(QuerySet, h, "wgpuCommandEncoderBeginRenderPass") else null;
        if (occlusion) |set| {
            object.retain(set);
            self.refs.appendAssumeCapacity(.{ .query_set = set });
        }
        self.commands.appendAssumeCapacity(.{ .begin_render_pass = .{ .colors = colors, .depth = depth, .width = width, .height = height, .samples = samples, .timestamps = timestamps, .occlusion = occlusion } });
        self.pass_open = true;
        self.pass_name = "render";
        pass.recording = true;
        pass.colors = colors;
        pass.depth = depth;
        pass.samples = samples;
        pass.width = width;
        pass.height = height;
        pass.occlusion = occlusion;
        return pass;
    }

    /// Notes that a pass with `tw` writes its queries, keeping the set alive for the command buffer. Null (with the encoder failed)
    /// when the room is not there; callers pass null writes as null results too, which the caller tells apart by `tw`.
    fn noteTimestamps(self: *CommandEncoder, tw: ?*const c.WGPUPassTimestampWrites, comptime op: []const u8) ?TimestampWrites {
        const w = tw orelse return null;
        const set: *QuerySet = object.cast(QuerySet, w.querySet, op);
        const begin: ?u32 = if (w.beginningOfPassWriteIndex == query_mod.undefined_index) null else w.beginningOfPassWriteIndex;
        const end: ?u32 = if (w.endOfPassWriteIndex == query_mod.undefined_index) null else w.endOfPassWriteIndex;
        if (begin) |i| if (!self.notePassQuery(set, i)) return null;
        if (end) |i| if (!self.notePassQuery(set, i)) return null;
        object.retain(set);
        self.refs.appendAssumeCapacity(.{ .query_set = set });
        return .{ .set = set, .begin = begin, .end = end };
    }

    /// Notes that the open pass writes query `index` of `set`, for `resolveQuerySet` and for the pass's resets. False, with the
    /// encoder failed, when out of memory.
    fn notePassQuery(self: *CommandEncoder, set: *QuerySet, index: u32) bool {
        self.passQueryNoted(set, index) catch {
            self.stop(.out_of_memory, .init("out of memory"));
            return false;
        };
        return true;
    }

    /// The work of `notePassQuery`; fails when the arena cannot grow, before marking anything written.
    fn passQueryNoted(self: *CommandEncoder, set: *QuerySet, index: u32) Allocator.Error!void {
        const bits = try self.writtenBits(set);
        try self.pass_queries.append(self.arena.allocator(), .{ .set = set, .index = index });
        bits[index] = true;
    }

    /// Why the open pass cannot write a timestamp into query `index` of `set`, or null: the set is a usable timestamp set of the
    /// device (an occlusion set is no place for one, in every build: the driver would write into a pool of another type), the
    /// index is in it, and the pass writes no other timestamp into that query (Vulkan writes a query once between resets).
    fn passTimestampProblem(self: *const CommandEncoder, set: *const QuerySet, index: u32) ?events.Message {
        if (set.stateProblem()) |m| return .init(m);
        if (set.device != self.device) return .init("the query set belongs to another device than the encoder");
        if (set.type != .timestamp) return .init("the query set is not a timestamp set");
        if (index >= set.count) return .print("the index {d} is not below the query set's {d} queries", .{ index, set.count });
        for (self.pass_queries.items) |q| if (q.set == set and q.index == index) return .print("the pass already writes a timestamp into query {d}", .{index});
        return null;
    }

    /// Records `size` bytes of `data` at `offset` of the open pass's immediates, the work of both pass encoders' `setImmediates`;
    /// returns the 4-byte slots it sets (0 when it stopped the encoder). The feature and the range are checked in every build: the
    /// bytes go into a fixed 64-byte block. A pass without the feature cannot have made a pipeline that reads immediates, so the
    /// call stops there.
    fn recordImmediates(self: *CommandEncoder, comptime op: []const u8, offset: u32, data: ?*const anyopaque, size: usize) u32 {
        const dev = self.device;
        if (!dev.features.contains(.immediates)) {
            self.stop(.validation, .init(op ++ ": the device was not created with the feature immediates"));
            return 0;
        }
        if (offset % 4 != 0 or size % 4 != 0 or size > layout_mod.max_immediate_size or offset > layout_mod.max_immediate_size - size) {
            self.stop(.validation, .print(op ++ ": the range of {d} bytes at offset {d} is not 4-byte aligned inside the {d} bytes of immediates", .{ size, offset, layout_mod.max_immediate_size }));
            return 0;
        }
        if (size == 0) return 0;
        if (!self.reserve(0)) return 0;
        var command: Immediates = .{ .offset = offset, .len = @intCast(size), .data = undefined };
        @memcpy(command.data[0..size], @as([*]const u8, @ptrCast(data.?))[0..size]);
        self.commands.appendAssumeCapacity(.{ .set_immediates = command });
        const first = offset / 4;
        const count: u5 = @intCast(size / 4);
        return ((@as(u32, 1) << count) - 1) << @intCast(first);
    }

    /// Appends an indirect draw or dispatch reading `buf`, and a count buffer `count`, which it holds references on.
    fn recordIndirect(self: *CommandEncoder, command: Command, buf: *Buffer, count: ?*Buffer) void {
        if (!self.reserve(2)) return;
        self.commands.appendAssumeCapacity(command);
        for ([_]?*Buffer{ buf, count }) |held| if (held) |b| {
            object.retain(b);
            self.refs.appendAssumeCapacity(.{ .buffer = b });
        };
    }

    /// Records a timestamp written inside the open pass: the work of both pass encoders' `writeTimestamp`.
    fn writePassTimestamp(self: *CommandEncoder, comptime op: []const u8, set: *QuerySet, index: u32) void {
        if (self.passTimestampProblem(set, index)) |m| return self.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (!self.reserve(1)) return;
        if (!self.notePassQuery(set, index)) return;
        self.commands.appendAssumeCapacity(.{ .write_timestamp = .{ .set = set, .index = index } });
        object.retain(set);
        self.refs.appendAssumeCapacity(.{ .query_set = set });
    }

    /// The written flags of `set` in this encoder (made all false at the first use, in the arena).
    fn writtenBits(self: *CommandEncoder, set: *QuerySet) Allocator.Error![]bool {
        for (self.written.items) |w| if (w.set == set) return w.bits;
        return self.newWrittenBits(set);
    }

    /// Allocates the written flags of `set` in the arena and lists them.
    fn newWrittenBits(self: *CommandEncoder, set: *QuerySet) Allocator.Error![]bool {
        const a = self.arena.allocator();
        const bits = try a.alloc(bool, set.count);
        @memset(bits, false);
        try self.written.append(a, .{ .set = set, .bits = bits });
        return bits;
    }

    /// Why `resolveQuerySet` cannot take these arguments, or null.
    pub fn resolveProblem(self: *const CommandEncoder, set: *const QuerySet, first: u32, count: u32, dst: *const Buffer, dst_offset: u64) ?events.Message {
        if (set.stateProblem()) |m| return .init(m);
        if (dst.stateProblem()) |m| return .print("the destination: {s}", .{m});
        if (set.device != self.device or dst.device != self.device) return .init("the query set or the buffer belongs to another device than the encoder");
        if (first > set.count or count > set.count - first) return .print("the queries {d} to {d} are not inside the query set's {d} queries", .{ first, @as(u64, first) + count, set.count });
        if (!errors.validation) return null;
        if (dst.usage & c.WGPUBufferUsage_QueryResolve == 0) return .init("the destination buffer lacks the QUERY_RESOLVE usage");
        if (dst_offset % 256 != 0) return .print("the destination offset {d} is not a multiple of 256", .{dst_offset});
        const bytes = @as(u64, count) * query_mod.result_bytes;
        if (dst_offset > dst.size or bytes > dst.size - dst_offset) return .print("the {d} bytes of results at offset {d} run past the destination buffer's {d} bytes", .{ bytes, dst_offset, dst.size });
        return null;
    }

    /// A copy, in the arena, of the written flags of the queries `first` to `first + count` of `set` (`writtenBits`).
    fn writtenCopy(self: *CommandEncoder, set: *QuerySet, first: u32, count: u32) Allocator.Error![]bool {
        const bits = try self.writtenBits(set);
        return self.arena.allocator().dupe(bool, bits[first..][0..count]);
    }

    /// `wgpuCommandEncoderResolveQuerySet`: copies the timestamps of the queries `first` to `first + count` into `dst` at `dst_offset`,
    /// eight bytes each. A query no pass wrote earlier in this encoder reads as zero.
    pub fn resolveQuerySet(self: *CommandEncoder, set: *QuerySet, first: u32, count: u32, dst: *Buffer, dst_offset: u64) void {
        if (!self.accepts("wgpuCommandEncoderResolveQuerySet")) return;
        if (self.resolveProblem(set, first, count, dst, dst_offset)) |m| return self.stop(.validation, m);
        if (count == 0) return; // valid, and there is nothing to copy
        if (!self.reserve(2)) return;
        const written = self.writtenCopy(set, first, count) catch return self.stop(.out_of_memory, .init("out of memory"));
        self.commands.appendAssumeCapacity(.{ .resolve_query_set = .{ .set = set, .first = first, .written = written, .dst = dst, .dst_offset = dst_offset } });
        object.retain(set);
        object.retain(dst);
        self.refs.appendAssumeCapacity(.{ .query_set = set });
        self.refs.appendAssumeCapacity(.{ .buffer = dst });
    }

    /// `wgpuCommandEncoderBeginComputePass`: a pass encoder that records into this encoder until it ends, with the same rules as
    /// `beginRenderPass` for a pass that cannot start. Its timestamp writes follow a render pass's rules.
    pub fn beginComputePass(self: *CommandEncoder, desc: ?*const c.WGPUComputePassDescriptor) Allocator.Error!*ComputePassEncoder {
        const op = "wgpuCommandEncoderBeginComputePass";
        const pass = try ComputePassEncoder.create(self);
        if (!self.accepts(op)) return pass;
        const tw: ?*const c.WGPUPassTimestampWrites = if (desc) |d| d.timestampWrites else null;
        if (tw) |w| if (timestampWritesProblem(self.device, w, op)) |m| {
            self.stop(.validation, m);
            return pass;
        };
        if (!self.reserve(1)) return pass;
        self.pass_queries.clearRetainingCapacity();
        const timestamps = self.noteTimestamps(tw, op) orelse if (tw != null) return pass else null;
        self.commands.appendAssumeCapacity(.{ .begin_compute_pass = timestamps });
        self.pass_open = true;
        self.pass_name = "compute";
        pass.recording = true;
        return pass;
    }

    /// `wgpuCommandEncoderFinish`: a command buffer that holds the commands, or an invalid one after reporting the encoder's
    /// first error (or finishing twice).
    pub fn finish(self: *CommandEncoder) Allocator.Error!*CommandBuffer {
        const dev = self.device;
        if (self.finished) {
            dev.fail(.validation, "wgpuCommandEncoderFinish", "the encoder was already finished", .{});
            return CommandBuffer.createInvalid(dev);
        }
        self.finished = true;
        if (self.pass_open) self.stop(.validation, .print("a {s} pass has not ended", .{self.pass_name}));
        if (self.failure) |f| {
            dev.fail(f.kind, "wgpuCommandEncoderFinish", "{s}", .{f.message.text()});
            return CommandBuffer.createInvalid(dev);
        }
        const cb = try CommandBuffer.createInvalid(dev);
        cb.object.setState(.valid);
        cb.arena = self.arena;
        cb.commands = self.commands.items;
        cb.refs = self.refs;
        self.arena = .init(dev.gpa());
        self.written = .empty;
        self.pass_queries = .empty;
        self.commands = .empty;
        self.refs = .empty;
        return cb;
    }
};

/// The size of the range at `offset` of a buffer of `buffer_size` bytes when `size` is asked for (`WGPU_WHOLE_SIZE` runs to the end),
/// or null when the range runs past the buffer.
pub fn rangeSize(buffer_size: u64, offset: u64, size: u64) ?u64 {
    if (offset > buffer_size) return null;
    const n = if (size == whole_size) buffer_size - offset else size;
    return if (n > buffer_size - offset) null else n;
}

/// Why `pipeline` cannot be used in a pass with attachments `colors` and `depth` of `samples` samples, or null: the color formats, the
/// depth-stencil format (or having none) and the sample count all match, and the pipeline writes no aspect the pass holds read-only
/// (checked after the formats, so that it only ever sees a depth-stencil attachment of the pipeline's own format).
pub fn passFitProblem(pipeline: *const RenderPipeline, colors: []const ColorAttachment, depth: ?DepthAttachment, samples: u32) ?events.Message {
    const formats = pipeline.color_formats;
    if (formats.len != colors.len) return .print("the pipeline has {d} color targets and the pass {d} color attachments", .{ formats.len, colors.len });
    for (formats, colors, 0..) |f, att, i| {
        if (att.view.info.format != f) return .print("color target {d} of the pipeline is format {d} and the pass's attachment is format {d}", .{ i, f, att.view.info.format });
    }
    if (pipeline.depth_format) |f| {
        const d = depth orelse return .print("the pipeline has the depth-stencil format {d} and the pass has no depth-stencil attachment", .{f});
        if (d.view.texture.info.format != f) return .print("the pipeline's depth-stencil format is {d} and the pass's attachment is format {d}", .{ f, d.view.texture.info.format });
    } else if (depth != null) return .init("the pipeline has no depth-stencil state and the pass has a depth-stencil attachment");
    if (pipeline.samples != samples) return .print("the pipeline has {d} samples and the pass's attachments {d}", .{ pipeline.samples, samples });
    if (depth) |d| {
        if (pipeline.writes.depth and d.has_depth and d.depth_read_only) return .init("the pipeline writes depth and the pass holds it read-only");
        if (pipeline.writes.stencil and d.has_stencil and d.stencil_read_only) return .init("the pipeline writes stencil and the pass holds it read-only");
    }
    return null;
}

/// A run of vertices a plain draw reads.
pub const VertexRange = struct { first: u32, count: u32 };

/// A vertex buffer range bound in a pass.
pub const BoundVertex = struct { buffer: *Buffer, offset: u64, size: u64 };

/// An index buffer range bound in a pass.
pub const BoundIndex = struct { buffer: *Buffer, format: IndexFormat, offset: u64, size: u64 };

/// The vertex buffers `pipeline` reads that a draw of `count` vertices from `first_vertex` (none for an indexed draw, whose
/// vertices come from the index buffer) and `instances` instances from `first_instance` does not cover with what is bound, or null
/// when it is all covered. A slot without attributes needs no buffer.
pub fn vertexCoverageProblem(pipeline: *const RenderPipeline, bound: *const [render_pipeline_mod.max_vertex_buffers]?BoundVertex, vertices: ?VertexRange, first_instance: u32, instances: u32) ?events.Message {
    for (pipeline.vertex, 0..) |layout, slot| {
        if (layout.attributes == 0) continue;
        const vb = bound[slot] orelse return .print("vertex buffer {d} is not set", .{slot});
        const strides: u64 = if (layout.instance) @as(u64, first_instance) + instances else if (vertices) |v| @as(u64, v.first) + v.count else 0;
        if (strides == 0) continue;
        const need = (strides - 1) * layout.stride + layout.last_extent;
        if (need > vb.size) return .print("the draw reads {d} bytes of vertex buffer {d}, but the bound range has {d}", .{ need, slot, vb.size });
    }
    return null;
}

/// A render pass encoder. It records into its command encoder until `end`.
pub const RenderPassEncoder = struct {
    object: object.Object,
    encoder: *CommandEncoder,
    /// Whether the pass is the one holding the encoder's lock; a dead pass swallows everything.
    recording: bool = false,
    ended: bool = false,
    /// The attachments the pass was begun with (kept in the encoder's command stream) and the extent they share.
    colors: []const ColorAttachment = &.{},
    depth: ?DepthAttachment = null,
    samples: u32 = 1,
    width: u32 = 0,
    height: u32 = 0,
    /// What the pass has set so far (the encoder's references keep them alive).
    pipeline: ?*RenderPipeline = null,
    groups: [layout_mod.max_groups]?*BindGroup = @splat(null),
    vertex_buffers: [render_pipeline_mod.max_vertex_buffers]?BoundVertex = @splat(null),
    index_buffer: ?BoundIndex = null,
    /// The textures the bind groups set in this pass bind, each once (the pass's barriers are gathered in room for this many).
    bound_textures: [bind_group_mod.max_bound_textures]*const Texture = undefined,
    bound_texture_count: usize = 0,
    /// How many debug groups are open.
    debug_depth: u32 = 0,
    /// The pass's occlusion query set, and the query of it that is open (begun and not yet ended).
    occlusion: ?*QuerySet = null,
    occlusion_open: ?u32 = null,
    /// The 4-byte slots of immediates `setImmediates` has set in this pass.
    immediate_slots: u32 = 0,
    /// The buffers the pass's draws have bound for writing, and those its indirect draws have read, in the encoder's arena (in
    /// validating builds): a render pass is one usage scope, so a buffer is in both only by a conflict.
    scope_written: std.ArrayList(*const Buffer) = .empty,
    scope_indirect: std.ArrayList(*const Buffer) = .empty,

    pub const kind: object.Kind = .render_pass_encoder;

    /// A pass encoder (one reference) holding a reference to `enc`.
    pub fn create(enc: *CommandEncoder) Allocator.Error!*RenderPassEncoder {
        const self = try enc.device.gpa().create(RenderPassEncoder);
        self.* = .{ .object = .init(.render_pass_encoder), .encoder = enc };
        object.retain(enc);
        return self;
    }

    /// Whether the pass takes the command `op`: a live one does, one that ended reports the misuse to the encoder, a dead one or
    /// one whose encoder failed swallows it.
    fn live(self: *RenderPassEncoder, comptime op: []const u8) bool {
        const enc = self.encoder;
        if (self.ended) {
            enc.stop(.validation, .print(op ++ ": the pass has already ended", .{}));
            return false;
        }
        return self.recording and enc.failure == null;
    }

    /// `wgpuRenderPassEncoderSetPipeline`.
    pub fn setPipeline(self: *RenderPassEncoder, p: *RenderPipeline) void {
        const op = "wgpuRenderPassEncoderSetPipeline";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (p.stateProblem()) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m}));
        if (p.device != enc.device) return enc.stop(.validation, .init(op ++ ": the pipeline belongs to another device than the encoder"));
        if (errors.validation) if (passFitProblem(p, self.colors, self.depth, self.samples)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (!enc.reserve(1)) return;
        enc.commands.appendAssumeCapacity(.{ .set_render_pipeline = p });
        object.retain(p);
        enc.refs.appendAssumeCapacity(.{ .render_pipeline = p });
        self.pipeline = p;
    }

    /// `wgpuRenderPassEncoderSetBindGroup`. Dynamic offsets are not supported yet.
    pub fn setBindGroup(self: *RenderPassEncoder, index: u32, group: *BindGroup, offset_count: usize) void {
        const op = "wgpuRenderPassEncoderSetBindGroup";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (index >= enc.device.limits.maxBindGroups) return enc.stop(.validation, .print(op ++ ": the group index {d} is not below maxBindGroups {d}", .{ index, enc.device.limits.maxBindGroups }));
        if (group.stateProblem()) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m}));
        if (group.device != enc.device) return enc.stop(.validation, .init(op ++ ": the bind group belongs to another device than the encoder"));
        if (offset_count != 0) return enc.stop(.validation, .init(op ++ ": dynamic offsets are not supported by the port yet"));
        if (self.noteTextures(group)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (!enc.reserve(1)) return;
        enc.commands.appendAssumeCapacity(.{ .set_bind_group = .{ .index = index, .group = group } });
        object.retain(group);
        enc.refs.appendAssumeCapacity(.{ .bind_group = group });
        self.groups[index] = group;
    }

    /// Adds the textures `group` binds to the pass's set; a reason when the pass would bind more than the port gathers.
    pub fn noteTextures(self: *RenderPassEncoder, group: *const BindGroup) ?events.Message {
        for (group.bound) |b| {
            if (b.res != .texture) continue;
            const tex = b.res.texture.view.texture;
            if (std.mem.indexOfScalar(*const Texture, self.bound_textures[0..self.bound_texture_count], tex) != null) continue;
            if (self.bound_texture_count == self.bound_textures.len) return .print("the pass binds more than {d} different textures, which is as many as the port tracks", .{self.bound_textures.len});
            self.bound_textures[self.bound_texture_count] = tex;
            self.bound_texture_count += 1;
        }
        return null;
    }

    /// `wgpuRenderPassEncoderSetVertexBuffer`. A null buffer unbinds the slot.
    pub fn setVertexBuffer(self: *RenderPassEncoder, slot: u32, buf: ?*Buffer, offset: u64, size: u64) void {
        const op = "wgpuRenderPassEncoderSetVertexBuffer";
        if (!self.live(op)) return;
        const enc = self.encoder;
        const max_slots = @min(enc.device.limits.maxVertexBuffers, render_pipeline_mod.max_vertex_buffers);
        if (slot >= max_slots) return enc.stop(.validation, .print(op ++ ": the slot {d} is not below maxVertexBuffers {d}", .{ slot, max_slots }));
        const b = buf orelse {
            self.vertex_buffers[slot] = null;
            return;
        };
        if (b.stateProblem()) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m}));
        const range = rangeSize(b.size, offset, size) orelse return enc.stop(.validation, .print(op ++ ": the range of {d} bytes at offset {d} runs past the buffer's {d} bytes", .{ size, offset, b.size }));
        if (errors.validation) {
            if (b.device != enc.device) return enc.stop(.validation, .init(op ++ ": the buffer belongs to another device than the encoder"));
            if (b.usage & c.WGPUBufferUsage_Vertex == 0) return enc.stop(.validation, .init(op ++ ": the buffer lacks the VERTEX usage"));
            if (offset % 4 != 0) return enc.stop(.validation, .print(op ++ ": the offset {d} is not a multiple of 4", .{offset}));
        }
        if (!enc.reserve(1)) return;
        enc.commands.appendAssumeCapacity(.{ .set_vertex_buffer = .{ .slot = slot, .buffer = b, .offset = offset, .size = range } });
        object.retain(b);
        enc.refs.appendAssumeCapacity(.{ .buffer = b });
        self.vertex_buffers[slot] = .{ .buffer = b, .offset = offset, .size = range };
    }

    /// `wgpuRenderPassEncoderSetIndexBuffer`.
    pub fn setIndexBuffer(self: *RenderPassEncoder, b: *Buffer, fmt: c.WGPUIndexFormat, offset: u64, size: u64) void {
        const op = "wgpuRenderPassEncoderSetIndexBuffer";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (b.stateProblem()) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m}));
        const format_ = IndexFormat.from(fmt) orelse return enc.stop(.validation, .print(op ++ ": the index format {d} is not uint16 or uint32", .{fmt}));
        const range = rangeSize(b.size, offset, size) orelse return enc.stop(.validation, .print(op ++ ": the range of {d} bytes at offset {d} runs past the buffer's {d} bytes", .{ size, offset, b.size }));
        if (errors.validation) {
            if (b.device != enc.device) return enc.stop(.validation, .init(op ++ ": the buffer belongs to another device than the encoder"));
            if (b.usage & c.WGPUBufferUsage_Index == 0) return enc.stop(.validation, .init(op ++ ": the buffer lacks the INDEX usage"));
            if (offset % format_.size() != 0) return enc.stop(.validation, .print(op ++ ": the offset {d} is not a multiple of the index size {d}", .{ offset, format_.size() }));
        }
        if (!enc.reserve(1)) return;
        enc.commands.appendAssumeCapacity(.{ .set_index_buffer = .{ .buffer = b, .format = format_, .offset = offset, .size = range } });
        object.retain(b);
        enc.refs.appendAssumeCapacity(.{ .buffer = b });
        self.index_buffer = .{ .buffer = b, .format = format_, .offset = offset, .size = range };
    }

    /// `wgpuRenderPassEncoderSetViewport`. A negative height is Vulkan's flipped y; WebGPU has none, so translation applies it.
    pub fn setViewport(self: *RenderPassEncoder, x: f32, y: f32, w: f32, h: f32, min_depth: f32, max_depth: f32) void {
        const op = "wgpuRenderPassEncoderSetViewport";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (errors.validation) {
            // Written so that a NaN fails every comparison.
            const inside = x >= 0 and y >= 0 and w >= 0 and h >= 0 and x + w <= @as(f32, @floatFromInt(self.width)) and y + h <= @as(f32, @floatFromInt(self.height));
            if (!inside) return enc.stop(.validation, .print(op ++ ": the viewport {d},{d} {d}x{d} is not inside the {d}x{d} attachments", .{ x, y, w, h, self.width, self.height }));
            if (!(min_depth >= 0 and min_depth <= max_depth and max_depth <= 1)) return enc.stop(.validation, .print(op ++ ": the depth range {d} to {d} is not within 0 to 1", .{ min_depth, max_depth }));
        }
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .set_viewport = .{ .x = x, .y = y, .width = w, .height = h, .min_depth = min_depth, .max_depth = max_depth } });
    }

    /// `wgpuRenderPassEncoderSetScissorRect`. It has to lie inside the attachments, whatever the build: Vulkan takes signed offsets.
    pub fn setScissorRect(self: *RenderPassEncoder, x: u32, y: u32, w: u32, h: u32) void {
        const op = "wgpuRenderPassEncoderSetScissorRect";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (@as(u64, x) + w > self.width or @as(u64, y) + h > self.height) {
            return enc.stop(.validation, .print(op ++ ": the scissor rectangle {d},{d} {d}x{d} is not inside the {d}x{d} attachments", .{ x, y, w, h, self.width, self.height }));
        }
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .set_scissor = .{ .x = x, .y = y, .width = w, .height = h } });
    }

    /// `wgpuRenderPassEncoderSetImmediates`: `size` bytes of `data` at `offset` of the pass's immediates, for the draws after it.
    pub fn setImmediates(self: *RenderPassEncoder, offset: u32, data: ?*const anyopaque, size: usize) void {
        const op = "wgpuRenderPassEncoderSetImmediates";
        if (!self.live(op)) return;
        self.immediate_slots |= self.encoder.recordImmediates(op, offset, data, size);
    }

    /// `wgpuRenderPassEncoderSetStencilReference`.
    pub fn setStencilReference(self: *RenderPassEncoder, reference: u32) void {
        if (!self.live("wgpuRenderPassEncoderSetStencilReference")) return;
        const enc = self.encoder;
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .set_stencil_reference = reference });
    }

    /// Why the groups the pipeline `l` binds write a buffer an earlier indirect draw of the pass read as arguments (the pass is one
    /// usage scope; `bind_group.scopeConflict` sees one draw's groups), or null. Validation's.
    fn scopeWriteProblem(self: *const RenderPassEncoder, l: *const layout_mod.PipelineLayout) ?events.Message {
        if (!errors.validation) return null;
        for (l.groups, 0..) |_, i| for (self.groups[i].?.bound) |b| switch (b.res) {
            .buffer => |x| if (x.writesIn(.render) and containsBuffer(self.scope_indirect.items, x.buffer)) {
                return .print("binding {d} of group {d} writes a buffer that an earlier indirect draw of the pass reads", .{ b.binding, i });
            },
            else => {},
        };
        return null;
    }

    /// Notes the buffers the draw's groups bind for writing and the indirect buffers `read`, for the pass's later draws. False, with
    /// the encoder failed, when out of memory. Validation's.
    fn noteScope(self: *RenderPassEncoder, l: *const layout_mod.PipelineLayout, read: []const *const Buffer) bool {
        if (!errors.validation) return true;
        const a = self.encoder.arena.allocator();
        for (l.groups, 0..) |_, i| for (self.groups[i].?.bound) |b| switch (b.res) {
            .buffer => |x| if (x.writesIn(.render) and !containsBuffer(self.scope_written.items, x.buffer)) {
                self.scope_written.append(a, x.buffer) catch return self.noteFailed();
            },
            else => {},
        };
        for (read) |buf| if (!containsBuffer(self.scope_indirect.items, buf)) {
            self.scope_indirect.append(a, buf) catch return self.noteFailed();
        };
        return true;
    }

    fn noteFailed(self: *RenderPassEncoder) bool {
        self.encoder.stop(.out_of_memory, .init("out of memory"));
        return false;
    }

    /// Why a draw cannot be made with the pipeline, groups and buffers set so far, or null. `count` is the vertices of a plain draw
    /// from `first` or the indices of an indexed one. A draw of nothing is checked only for what is set.
    fn drawProblem(self: *RenderPassEncoder, indexed: bool, count: u32, first: u32, first_instance: u32, instances: u32) ?events.Message {
        const p = self.pipeline orelse return .init("no pipeline is set");
        if (groupsProblem(p.layout.?, &self.groups, .render)) |m| return m;
        if (self.scopeWriteProblem(p.layout.?)) |m| return m;
        if (errors.validation) if (immediatesProblem(p.immediate_slots, self.immediate_slots)) |m| return m;
        if (errors.validation) if (attachmentConflict(p.layout.?, &self.groups, self.colors, self.depth)) |m| return m;
        const something = count != 0 and instances != 0;
        if (something) {
            const vertices: ?VertexRange = if (indexed) null else .{ .first = first, .count = count };
            if (vertexCoverageProblem(p, &self.vertex_buffers, vertices, first_instance, instances)) |m| return m;
        }
        if (indexed) {
            const ib = self.index_buffer orelse return .init("no index buffer is set");
            if (errors.validation) if (p.strip_index) |strip| if (strip != ib.format) return .init("the pipeline's strip index format is not the index buffer's format");
            const bytes = (@as(u64, first) + count) * ib.format.size();
            if (something and bytes > ib.size) return .print("the draw reads {d} bytes of the index buffer, but the bound range has {d}", .{ bytes, ib.size });
        }
        return null;
    }

    /// `wgpuRenderPassEncoderDraw`. A draw of nothing is valid and records nothing.
    pub fn draw(self: *RenderPassEncoder, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) void {
        const op = "wgpuRenderPassEncoderDraw";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (self.drawProblem(false, vertex_count, first_vertex, first_instance, instance_count)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (!self.noteScope(self.pipeline.?.layout.?, &.{})) return;
        if (vertex_count == 0 or instance_count == 0) return;
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .draw = .{ .vertex_count = vertex_count, .instance_count = instance_count, .first_vertex = first_vertex, .first_instance = first_instance } });
    }

    /// `wgpuRenderPassEncoderDrawIndexed`. A draw of nothing is valid and records nothing.
    pub fn drawIndexed(self: *RenderPassEncoder, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void {
        const op = "wgpuRenderPassEncoderDrawIndexed";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (self.drawProblem(true, index_count, first_index, first_instance, instance_count)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (!self.noteScope(self.pipeline.?.layout.?, &.{})) return;
        if (index_count == 0 or instance_count == 0) return;
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .draw_indexed = .{ .index_count = index_count, .instance_count = instance_count, .first_index = first_index, .base_vertex = base_vertex, .first_instance = first_instance } });
    }

    /// `wgpuRenderPassEncoderDrawIndirect`: a draw whose four arguments (vertex count, instance count, first vertex, first
    /// instance) the GPU reads from `buf` at `offset`.
    pub fn drawIndirect(self: *RenderPassEncoder, buf: *Buffer, offset: u64) void {
        self.indirectDraw("wgpuRenderPassEncoderDrawIndirect", .draw, buf, offset);
    }

    /// `wgpuRenderPassEncoderDrawIndexedIndirect`: an indexed draw whose five arguments (index count, instance count, first index,
    /// base vertex, first instance) the GPU reads from `buf` at `offset`.
    pub fn drawIndexedIndirect(self: *RenderPassEncoder, buf: *Buffer, offset: u64) void {
        self.indirectDraw("wgpuRenderPassEncoderDrawIndexedIndirect", .draw_indexed, buf, offset);
    }

    /// Records an indirect draw of `kind` after checking the pass's state as a draw's (with every vertex buffer the pipeline reads
    /// set, its range being the GPU's to keep to) and the buffer as indirect arguments.
    fn indirectDraw(self: *RenderPassEncoder, comptime op: []const u8, comptime what: IndirectKind, buf: *Buffer, offset: u64) void {
        if (!self.live(op)) return;
        self.recordIndirectDraw(op, what, .{ .buffer = buf, .offset = offset });
    }

    /// A multi-draw (`ext.renderPassMultiDraw*`, under `multi_draw_indirect`, which the caller has checked): `max` records of `what`
    /// packed from `offset` of `buf`, of which a `count` says how many to draw. The most is kept within
    /// `nativeLimits().max_multi_draw_count` in every build (the pre-pass's scratch and the driver's count depend on it). A most of
    /// 0 draws nothing.
    pub fn multiDraw(self: *RenderPassEncoder, comptime op: []const u8, comptime what: IndirectKind, buf: *Buffer, offset: u64, max: u32, count: ?IndirectCount) void {
        if (!self.live(op)) return;
        const enc = self.encoder;
        const most = enc.device.native_limits.max_multi_draw_count;
        if (max > most) return enc.stop(.validation, .print(op ++ ": the count {d} is above nativeLimits().max_multi_draw_count {d}", .{ max, most }));
        self.recordIndirectDraw(op, what, .{ .buffer = buf, .offset = offset, .max = max, .count = count });
    }

    /// Records the indirect draw `i` of `what` after checking the pass's state as a draw's (with every vertex buffer the pipeline
    /// reads set, its range being the GPU's to keep to), its records' buffer and its count's as indirect arguments.
    fn recordIndirectDraw(self: *RenderPassEncoder, comptime op: []const u8, comptime what: IndirectKind, i: Indirect) void {
        const enc = self.encoder;
        const indexed = what == .draw_indexed;
        if (self.drawProblem(indexed, 0, 0, 0, 0)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        const p = self.pipeline.?;
        if (vertexCoverageProblem(p, &self.vertex_buffers, null, 0, 0)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (indirectProblem(enc.device, i.buffer, i.offset, @as(u64, what.size()) * i.max)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (indirectScopeConflict(p.layout.?, &self.groups, i.buffer, .render)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (i.count) |cnt| {
            if (indirectProblem(enc.device, cnt.buffer, cnt.offset, 4)) |m| return enc.stop(.validation, .print(op ++ ": the count buffer: {s}", .{m.text()}));
            if (indirectScopeConflict(p.layout.?, &self.groups, cnt.buffer, .render)) |m| return enc.stop(.validation, .print(op ++ ": the count buffer: {s}", .{m.text()}));
        }
        if (errors.validation) {
            if (containsBuffer(self.scope_written.items, i.buffer)) return enc.stop(.validation, .print(op ++ ": an earlier draw of the pass writes the buffer, which the call reads as indirect arguments", .{}));
            if (i.count) |cnt| if (containsBuffer(self.scope_written.items, cnt.buffer)) return enc.stop(.validation, .print(op ++ ": an earlier draw of the pass writes the count buffer, which the call reads", .{}));
        }
        const read: []const *const Buffer = if (i.count) |cnt| &.{ i.buffer, cnt.buffer } else &.{i.buffer};
        if (!self.noteScope(p.layout.?, read)) return;
        if (i.max == 0) return;
        enc.recordIndirect(@unionInit(Command, if (indexed) "draw_indexed_indirect" else "draw_indirect", i), i.buffer, if (i.count) |cnt| cnt.buffer else null);
    }

    /// `wgpuRenderPassEncoderPushDebugGroup`: the label is copied into the command stream.
    pub fn pushDebugGroup(self: *RenderPassEncoder, label: []const u8) void {
        const op = "wgpuRenderPassEncoderPushDebugGroup";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (!enc.reserve(0)) return;
        const copy = enc.arena.allocator().dupeSentinel(u8, label, 0) catch return enc.stop(.out_of_memory, .init("out of memory"));
        enc.commands.appendAssumeCapacity(.{ .push_debug_group = copy });
        self.debug_depth += 1;
    }

    /// `wgpuRenderPassEncoderPopDebugGroup`.
    pub fn popDebugGroup(self: *RenderPassEncoder) void {
        const op = "wgpuRenderPassEncoderPopDebugGroup";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (self.debug_depth == 0) return enc.stop(.validation, .init(op ++ ": no debug group is open"));
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.pop_debug_group);
        self.debug_depth -= 1;
    }

    /// Writes a timestamp into query `index` of `set` when the GPU reaches this point of the pass (`ext.renderPassWriteTimestamp`,
    /// under `timestamp_query_inside_passes`, which the caller has checked). The pass must write nothing else into that query.
    pub fn writeTimestamp(self: *RenderPassEncoder, set: *QuerySet, index: u32) void {
        const op = "wgzRenderPassWriteTimestamp";
        if (!self.live(op)) return;
        self.encoder.writePassTimestamp(op, set, index);
    }

    /// `wgpuRenderPassEncoderBeginOcclusionQuery`: starts query `index` of the pass's occlusion set. The pass must have one, the
    /// index must be in it, no other occlusion query may be open (they do not nest) and the pass must not have written that query
    /// already (a query is written once between resets, which come before the pass).
    pub fn beginOcclusionQuery(self: *RenderPassEncoder, index: u32) void {
        const op = "wgpuRenderPassEncoderBeginOcclusionQuery";
        if (!self.live(op)) return;
        const enc = self.encoder;
        const set = self.occlusion orelse return enc.stop(.validation, .init(op ++ ": the pass has no occlusion query set"));
        if (self.occlusion_open) |open| return enc.stop(.validation, .print(op ++ ": query {d} is still open (occlusion queries do not nest)", .{open}));
        if (index >= set.count) return enc.stop(.validation, .print(op ++ ": the index {d} is not below the query set's {d} queries", .{ index, set.count }));
        for (enc.pass_queries.items) |q| if (q.set == set and q.index == index) return enc.stop(.validation, .print(op ++ ": the pass already wrote query {d}", .{index}));
        if (!enc.reserve(0)) return;
        if (!enc.notePassQuery(set, index)) return;
        enc.commands.appendAssumeCapacity(.{ .begin_occlusion_query = .{ .set = set, .index = index } });
        self.occlusion_open = index;
    }

    /// `wgpuRenderPassEncoderEndOcclusionQuery`: ends the open occlusion query.
    pub fn endOcclusionQuery(self: *RenderPassEncoder) void {
        const op = "wgpuRenderPassEncoderEndOcclusionQuery";
        if (!self.live(op)) return;
        const enc = self.encoder;
        const index = self.occlusion_open orelse return enc.stop(.validation, .init(op ++ ": no occlusion query is open"));
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .end_occlusion_query = .{ .set = self.occlusion.?, .index = index } });
        self.occlusion_open = null;
    }

    /// `wgpuRenderPassEncoderEnd`: closes the pass and unlocks the encoder. A pass that ends inside a debug group is an error.
    pub fn end(self: *RenderPassEncoder) void {
        const enc = self.encoder;
        if (self.ended) {
            enc.stop(.validation, .init("wgpuRenderPassEncoderEnd: the pass has already ended"));
            return;
        }
        self.ended = true;
        if (!self.recording) return;
        enc.pass_open = false;
        if (enc.failure != null) return;
        if (self.debug_depth != 0) return enc.stop(.validation, .print("wgpuRenderPassEncoderEnd: {d} debug groups are still open", .{self.debug_depth}));
        if (self.occlusion_open) |open| return enc.stop(.validation, .print("wgpuRenderPassEncoderEnd: occlusion query {d} is still open", .{open}));
        // `beginRenderPass` reserved the room for the begin command only; the end command may need more.
        enc.commands.append(enc.arena.allocator(), .end_render_pass) catch enc.stop(.out_of_memory, .init("out of memory"));
    }

    /// Frees the pass; one that never ended leaves its encoder failed.
    pub fn destroy(self: *RenderPassEncoder) void {
        const enc = self.encoder;
        if (self.recording and !self.ended) {
            enc.stop(.validation, .init("a render pass was released without ending"));
            enc.pass_open = false;
        }
        self.object.poison();
        enc.device.gpa().destroy(self);
        object.release(enc);
    }
};

/// Why the textures the groups bind cannot be used in a pass with these attachments, or null: a subresource a pass writes as an
/// attachment may not be bound at all, and one it only reads (a read-only depth or stencil aspect) may be bound for reading.
pub fn attachmentConflict(l: *const layout_mod.PipelineLayout, groups: *const [layout_mod.max_groups]?*BindGroup, colors: []const ColorAttachment, depth: ?DepthAttachment) ?events.Message {
    for (l.groups, 0..) |_, i| {
        const bg = groups[i] orelse continue;
        for (bg.bound) |b| {
            if (b.res != .texture) continue;
            const t = b.res.texture;
            const tex = t.view.texture;
            const bound = t.range();
            for (colors) |att| {
                const views = [2]?*const TextureView{ att.view, att.resolve };
                for (views) |maybe| {
                    const v = maybe orelse continue;
                    if (v.texture != tex) continue;
                    if (bind_group_mod.rangesOverlap(bound, attachmentRange(v, .all))) return .print("binding {d} of group {d} binds a texture subresource that is also a color attachment of the pass", .{ b.binding, i });
                }
            }
            if (depth) |d| if (d.view.texture == tex) {
                const aspects = [2]struct { aspect: format.Aspect, present: bool, writable: bool }{
                    .{ .aspect = .depth, .present = d.has_depth, .writable = d.has_depth and !d.depth_read_only },
                    .{ .aspect = .stencil, .present = d.has_stencil, .writable = d.has_stencil and !d.stencil_read_only },
                };
                for (aspects) |a| {
                    if (!a.present or !(a.writable or t.writesIn(.render))) continue;
                    if (bind_group_mod.rangesOverlap(bound, attachmentRange(d.view, a.aspect))) return .print("binding {d} of group {d} binds a texture subresource that the pass's depth-stencil attachment uses in a way that conflicts", .{ b.binding, i });
                }
            };
        }
    }
    return null;
}

/// The one subresource an attachment view is (a texture of a single aspect ignores `aspect`).
fn attachmentRange(view: *const TextureView, aspect: format.Aspect) Texture.SubRange {
    return .{ .mip = view.info.base_mip, .layer = view.info.base_layer, .layers = 1, .aspect = aspect };
}

/// Why the groups set so far cannot serve `l`, or null: a group the pipeline layout needs that is not set is always a problem (the
/// set must exist to be bound); the rest is checked in validating builds.
pub fn groupsProblem(l: *const layout_mod.PipelineLayout, groups: *const [layout_mod.max_groups]?*BindGroup, mode: bind_group_mod.ScopeMode) ?events.Message {
    var set: [layout_mod.max_groups]*const BindGroup = undefined;
    for (l.groups, 0..) |g, i| {
        const bg = groups[i] orelse return .print("bind group {d} is not set", .{i});
        set[i] = bg;
        if (errors.validation and !layout_mod.equivalent(bg.layout.?.entries, g.entries)) return .print("the layout of bind group {d} is not the one the pipeline layout has at that index", .{i});
    }
    // The barriers of what a dispatch or draw binds are gathered in fixed room.
    if (bind_group_mod.textureCount(set[0..l.groups.len]) > bind_group_mod.max_bound_textures) return .print("more than {d} different textures are bound at once, which is as many as the port tracks", .{bind_group_mod.max_bound_textures});
    if (!errors.validation) return null;
    return bind_group_mod.scopeConflict(set[0..l.groups.len], mode);
}

/// Why a pipeline that reads the immediate slots `reads` cannot draw or dispatch in a pass that has set `set`, or null: every slot
/// it reads must have been set (WebGPU's "Validate immediate data").
pub fn immediatesProblem(reads: u32, set: u32) ?events.Message {
    const missing = reads & ~set;
    if (missing == 0) return null;
    return .print("the pipeline reads the bytes of immediates from {d}, which setImmediates has not set in this pass", .{@ctz(missing) * 4});
}

/// Why the dispatch of `x` by `y` by `z` workgroups cannot be made with `pipeline` and the groups set so far, or null.
pub fn dispatchProblem(pipeline: *const ComputePipeline, groups: *const [layout_mod.max_groups]?*BindGroup, limits: *const c.WGPULimits, x: u32, y: u32, z: u32) ?events.Message {
    if (groupsProblem(pipeline.layout.?, groups, .compute)) |m| return m;
    if (!errors.validation) return null;
    if (x > limits.maxComputeWorkgroupsPerDimension or y > limits.maxComputeWorkgroupsPerDimension or z > limits.maxComputeWorkgroupsPerDimension) {
        return .print("{d}x{d}x{d} workgroups are above maxComputeWorkgroupsPerDimension {d} on an axis", .{ x, y, z, limits.maxComputeWorkgroupsPerDimension });
    }
    return null;
}

/// A compute pass encoder. It records into its command encoder until `end`.
pub const ComputePassEncoder = struct {
    object: object.Object,
    encoder: *CommandEncoder,
    /// Whether the pass is the one holding the encoder's lock; a dead pass swallows everything.
    recording: bool = false,
    ended: bool = false,
    /// What the pass has set so far (the encoder's references keep them alive).
    pipeline: ?*ComputePipeline = null,
    groups: [layout_mod.max_groups]?*BindGroup = @splat(null),
    /// The 4-byte slots of immediates `setImmediates` has set in this pass.
    immediate_slots: u32 = 0,

    pub const kind: object.Kind = .compute_pass_encoder;

    /// A pass encoder (one reference) holding a reference to `enc`.
    pub fn create(enc: *CommandEncoder) Allocator.Error!*ComputePassEncoder {
        const self = try enc.device.gpa().create(ComputePassEncoder);
        self.* = .{ .object = .init(.compute_pass_encoder), .encoder = enc };
        object.retain(enc);
        return self;
    }

    /// Whether the pass takes the command `op`: a live one does, one that ended reports the misuse to the encoder, a dead one or
    /// one whose encoder failed swallows it.
    fn live(self: *ComputePassEncoder, comptime op: []const u8) bool {
        const enc = self.encoder;
        if (self.ended) {
            enc.stop(.validation, .print(op ++ ": the pass has already ended", .{}));
            return false;
        }
        return self.recording and enc.failure == null;
    }

    /// `wgpuComputePassEncoderSetPipeline`.
    pub fn setPipeline(self: *ComputePassEncoder, p: *ComputePipeline) void {
        const op = "wgpuComputePassEncoderSetPipeline";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (p.stateProblem()) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m}));
        if (p.device != enc.device) return enc.stop(.validation, .init(op ++ ": the pipeline belongs to another device than the encoder"));
        if (!enc.reserve(1)) return;
        enc.commands.appendAssumeCapacity(.{ .set_compute_pipeline = p });
        object.retain(p);
        enc.refs.appendAssumeCapacity(.{ .compute_pipeline = p });
        self.pipeline = p;
    }

    /// `wgpuComputePassEncoderSetBindGroup`. Dynamic offsets are not supported yet.
    pub fn setBindGroup(self: *ComputePassEncoder, index: u32, group: *BindGroup, offset_count: usize) void {
        const op = "wgpuComputePassEncoderSetBindGroup";
        if (!self.live(op)) return;
        const enc = self.encoder;
        if (index >= enc.device.limits.maxBindGroups) return enc.stop(.validation, .print(op ++ ": the group index {d} is not below maxBindGroups {d}", .{ index, enc.device.limits.maxBindGroups }));
        if (group.stateProblem()) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m}));
        if (group.device != enc.device) return enc.stop(.validation, .init(op ++ ": the bind group belongs to another device than the encoder"));
        if (offset_count != 0) return enc.stop(.validation, .init(op ++ ": dynamic offsets are not supported by the port yet"));
        if (!enc.reserve(1)) return;
        enc.commands.appendAssumeCapacity(.{ .set_bind_group = .{ .index = index, .group = group } });
        object.retain(group);
        enc.refs.appendAssumeCapacity(.{ .bind_group = group });
        self.groups[index] = group;
    }

    /// `wgpuComputePassEncoderSetImmediates`: `size` bytes of `data` at `offset` of the pass's immediates, for the dispatches after
    /// it.
    pub fn setImmediates(self: *ComputePassEncoder, offset: u32, data: ?*const anyopaque, size: usize) void {
        const op = "wgpuComputePassEncoderSetImmediates";
        if (!self.live(op)) return;
        self.immediate_slots |= self.encoder.recordImmediates(op, offset, data, size);
    }

    /// `wgpuComputePassEncoderDispatchWorkgroups`. A dispatch of no workgroups is valid and records nothing.
    pub fn dispatch(self: *ComputePassEncoder, x: u32, y: u32, z: u32) void {
        const op = "wgpuComputePassEncoderDispatchWorkgroups";
        if (!self.live(op)) return;
        const enc = self.encoder;
        const p = self.pipeline orelse return enc.stop(.validation, .init(op ++ ": no pipeline is set"));
        if (dispatchProblem(p, &self.groups, &enc.device.limits, x, y, z)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (errors.validation) if (immediatesProblem(p.immediate_slots, self.immediate_slots)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (x == 0 or y == 0 or z == 0) return;
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .dispatch = .{ .x = x, .y = y, .z = z } });
    }

    /// `wgpuComputePassEncoderDispatchWorkgroupsIndirect`: a dispatch whose three workgroup counts the GPU reads from `buf` at
    /// `offset`. Counts above `maxComputeWorkgroupsPerDimension` dispatch nothing (the GPU's check, `indirect.zig`).
    pub fn dispatchIndirect(self: *ComputePassEncoder, buf: *Buffer, offset: u64) void {
        const op = "wgpuComputePassEncoderDispatchWorkgroupsIndirect";
        if (!self.live(op)) return;
        const enc = self.encoder;
        const p = self.pipeline orelse return enc.stop(.validation, .init(op ++ ": no pipeline is set"));
        if (dispatchProblem(p, &self.groups, &enc.device.limits, 1, 1, 1)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (errors.validation) if (immediatesProblem(p.immediate_slots, self.immediate_slots)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (indirectProblem(enc.device, buf, offset, IndirectKind.dispatch.size())) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (indirectScopeConflict(p.layout.?, &self.groups, buf, .compute)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        enc.recordIndirect(.{ .dispatch_indirect = .{ .buffer = buf, .offset = offset } }, buf, null);
    }

    /// `wgpuComputePassEncoderEnd`: closes the pass and unlocks the encoder.
    pub fn end(self: *ComputePassEncoder) void {
        const enc = self.encoder;
        if (self.ended) {
            enc.stop(.validation, .init("wgpuComputePassEncoderEnd: the pass has already ended"));
            return;
        }
        self.ended = true;
        if (!self.recording) return;
        enc.pass_open = false;
        if (enc.failure != null) return;
        // `beginComputePass` reserved the room for the begin command only; the end command may need more.
        enc.commands.append(enc.arena.allocator(), .end_compute_pass) catch enc.stop(.out_of_memory, .init("out of memory"));
    }

    /// Writes a timestamp into query `index` of `set` when the GPU reaches this point of the pass (`ext.computePassWriteTimestamp`,
    /// under `timestamp_query_inside_passes`, which the caller has checked). The pass must write nothing else into that query.
    pub fn writeTimestamp(self: *ComputePassEncoder, set: *QuerySet, index: u32) void {
        const op = "wgzComputePassWriteTimestamp";
        if (!self.live(op)) return;
        self.encoder.writePassTimestamp(op, set, index);
    }

    /// Frees the pass; one that never ended leaves its encoder failed.
    pub fn destroy(self: *ComputePassEncoder) void {
        const enc = self.encoder;
        if (self.recording and !self.ended) {
            enc.stop(.validation, .init("a compute pass was released without ending"));
            enc.pass_open = false;
        }
        self.object.poison();
        enc.device.gpa().destroy(self);
        object.release(enc);
    }
};

/// A finished command buffer. Valid ones hold the commands until they are submitted; invalid ones (from an encoder that
/// failed) hold nothing.
pub const CommandBuffer = struct {
    object: object.Object,
    device: *Device,
    arena: std.heap.ArenaAllocator,
    commands: []const Command = &.{},
    refs: std.ArrayList(Ref) = .empty,
    /// Set (under the device mutex) when the buffer is submitted; it can be submitted once.
    submitted: bool = false,

    pub const kind: object.Kind = .command_buffer;

    fn createInvalid(dev: *Device) Allocator.Error!*CommandBuffer {
        const self = try dev.gpa().create(CommandBuffer);
        self.* = .{ .object = .init(.command_buffer), .device = dev, .arena = .init(dev.gpa()) };
        self.object.setState(.invalid);
        object.retain(dev);
        return self;
    }

    /// Frees the buffer; the references of commands that were never submitted go back.
    pub fn destroy(self: *CommandBuffer) void {
        const dev = self.device;
        for (self.refs.items) |r| r.release();
        self.refs.deinit(dev.gpa());
        self.arena.deinit();
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }
};
