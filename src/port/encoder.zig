//! Command encoders and command buffers. An encoder records into a CPU command stream, validating each command as it goes; it
//! keeps its first error and ignores later commands, and `finish` reports that error and returns an invalid command buffer
//! (`docs/design/vulkan-backend.md`, "Validation and errors"). The stream is translated to Vulkan when the buffer is submitted.
//!
//! A render pass locks its encoder from `beginRenderPass` to the pass's `end`: any other command, or `finish`, while it is open is
//! an encoder error.
const std = @import("std");
const c = @import("c");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const format = @import("format.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const layout_mod = @import("layout.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");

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

/// A color attachment of a render pass, as recorded.
pub const ColorAttachment = struct {
    view: *TextureView,
    /// Clear at the start (else load).
    clear: bool,
    clear_value: [4]f64,
    /// Discard at the end (else store).
    discard: bool,
};

/// A render pass, as recorded: its attachments and the extent they share.
pub const RenderPass = struct {
    colors: []const ColorAttachment,
    width: u32,
    height: u32,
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
    /// Starts a compute pass: nothing is bound yet.
    begin_compute_pass,
    set_compute_pipeline: *ComputePipeline,
    set_bind_group: struct { index: u32, group: *BindGroup },
    dispatch: struct { x: u32, y: u32, z: u32 },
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

/// Why a render pass descriptor is not allowed, or null. A descriptor with something the port does not do yet is reported as such.
pub fn renderPassProblem(dev: *const Device, desc: *const c.WGPURenderPassDescriptor) ?events.Message {
    if (desc.depthStencilAttachment != null) return .init("depth-stencil attachments arrive with slice c3 of the port");
    if (desc.timestampWrites != null) return .init("timestamp writes arrive with slice c5 of the port");
    if (desc.colorAttachmentCount == 0) return .init("a render pass has at least one attachment");
    if (desc.colorAttachmentCount > dev.limits.maxColorAttachments) return .print("{d} color attachments are above maxColorAttachments {d}", .{ desc.colorAttachmentCount, dev.limits.maxColorAttachments });
    var width: u32 = 0;
    var height: u32 = 0;
    var bytes: u32 = 0;
    for (desc.colorAttachments[0..desc.colorAttachmentCount], 0..) |att, i| {
        const view: *const TextureView = object.cast(TextureView, att.view, "wgpuCommandEncoderBeginRenderPass");
        if (view.object.state() == .invalid) return .print("color attachment {d} is an invalid texture view", .{i});
        if (view.texture.device != dev) return .print("color attachment {d} belongs to another device than the encoder", .{i});
        if (att.resolveTarget != null) return .init("resolve targets arrive with slice c3 of the port");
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
        } else if (view.width() != width or view.height() != height) {
            return .print("color attachment {d} is {d}x{d}, the first is {d}x{d}", .{ i, view.width(), view.height(), width, height });
        }
        if (!errors.validation) continue;
        if (view.info.usage & c.WGPUTextureUsage_RenderAttachment == 0) return .print("color attachment {d} lacks the RENDER_ATTACHMENT usage", .{i});
        if (!spec.render or spec.isDepthStencil()) return .print("color attachment {d} has the format {s}, which is not a color render target", .{ i, spec.name });
        bytes += spec.texel;
        for (desc.colorAttachments[0..i]) |earlier| {
            const other: *const TextureView = object.cast(TextureView, earlier.view, "wgpuCommandEncoderBeginRenderPass");
            if (other.texture == view.texture and other.info.base_mip == view.info.base_mip and other.info.base_layer == view.info.base_layer) return .print("color attachment {d} is the same texture subresource as an earlier attachment", .{i});
        }
    }
    if (errors.validation and bytes > dev.limits.maxColorAttachmentBytesPerSample) return .print("the attachments take {d} bytes per sample, above maxColorAttachmentBytesPerSample {d}", .{ bytes, dev.limits.maxColorAttachmentBytesPerSample });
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
        if (!self.reserve(n)) return pass;
        var width: u32 = 0;
        var height: u32 = 0;
        for (desc.colorAttachments[0..n], colors, 0..) |att, *out, i| {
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
            }
            object.retain(view);
            self.refs.appendAssumeCapacity(.{ .view = view });
        }
        self.commands.appendAssumeCapacity(.{ .begin_render_pass = .{ .colors = colors, .width = width, .height = height } });
        self.pass_open = true;
        self.pass_name = "render";
        pass.recording = true;
        return pass;
    }

    /// `wgpuCommandEncoderBeginComputePass`: a pass encoder that records into this encoder until it ends, with the same rules as
    /// `beginRenderPass` for a pass that cannot start.
    pub fn beginComputePass(self: *CommandEncoder, desc: ?*const c.WGPUComputePassDescriptor) Allocator.Error!*ComputePassEncoder {
        const pass = try ComputePassEncoder.create(self);
        if (!self.accepts("wgpuCommandEncoderBeginComputePass")) return pass;
        if (desc) |d| if (d.timestampWrites != null) {
            self.stop(.validation, .init("timestamp writes arrive with slice c5 of the port"));
            return pass;
        };
        if (!self.reserve(0)) return pass;
        self.commands.appendAssumeCapacity(.begin_compute_pass);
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
        self.commands = .empty;
        self.refs = .empty;
        return cb;
    }
};

/// A render pass encoder. It records into its command encoder until `end`.
pub const RenderPassEncoder = struct {
    object: object.Object,
    encoder: *CommandEncoder,
    /// Whether the pass is the one holding the encoder's lock; a dead pass swallows everything.
    recording: bool = false,
    ended: bool = false,

    pub const kind: object.Kind = .render_pass_encoder;

    /// A pass encoder (one reference) holding a reference to `enc`.
    pub fn create(enc: *CommandEncoder) Allocator.Error!*RenderPassEncoder {
        const self = try enc.device.gpa().create(RenderPassEncoder);
        self.* = .{ .object = .init(.render_pass_encoder), .encoder = enc };
        object.retain(enc);
        return self;
    }

    /// `wgpuRenderPassEncoderEnd`: closes the pass and unlocks the encoder.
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

/// Why the dispatch of `x` by `y` by `z` workgroups cannot be made with `pipeline` and the groups set so far, or null. A group the
/// pipeline layout needs that is not set is always a problem (the set must exist to be bound); the rest is checked in validating builds.
pub fn dispatchProblem(pipeline: *const ComputePipeline, groups: *const [layout_mod.max_groups]?*BindGroup, limits: *const c.WGPULimits, x: u32, y: u32, z: u32) ?events.Message {
    const l = pipeline.layout.?;
    var set: [layout_mod.max_groups]*const BindGroup = undefined;
    for (l.groups, 0..) |g, i| {
        const bg = groups[i] orelse return .print("bind group {d} is not set", .{i});
        set[i] = bg;
        if (errors.validation and !layout_mod.equivalent(bg.layout.?.entries, g.entries)) return .print("the layout of bind group {d} is not the one the pipeline layout has at that index", .{i});
    }
    if (!errors.validation) return null;
    if (x > limits.maxComputeWorkgroupsPerDimension or y > limits.maxComputeWorkgroupsPerDimension or z > limits.maxComputeWorkgroupsPerDimension) {
        return .print("{d}x{d}x{d} workgroups are above maxComputeWorkgroupsPerDimension {d} on an axis", .{ x, y, z, limits.maxComputeWorkgroupsPerDimension });
    }
    return bind_group_mod.scopeConflict(set[0..l.groups.len]);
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

    /// `wgpuComputePassEncoderDispatchWorkgroups`. A dispatch of no workgroups is valid and records nothing.
    pub fn dispatch(self: *ComputePassEncoder, x: u32, y: u32, z: u32) void {
        const op = "wgpuComputePassEncoderDispatchWorkgroups";
        if (!self.live(op)) return;
        const enc = self.encoder;
        const p = self.pipeline orelse return enc.stop(.validation, .init(op ++ ": no pipeline is set"));
        if (dispatchProblem(p, &self.groups, &enc.device.limits, x, y, z)) |m| return enc.stop(.validation, .print(op ++ ": {s}", .{m.text()}));
        if (x == 0 or y == 0 or z == 0) return;
        if (!enc.reserve(0)) return;
        enc.commands.appendAssumeCapacity(.{ .dispatch = .{ .x = x, .y = y, .z = z } });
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
