//! D3D12's half of recording (`docs/design/d3d12-backend.md`, "Core and backends"): the commands `translate.zig` records, in
//! D3D12 terms. Barriers are legacy `ResourceBarrier`s (`d3d12/sync.zig` encodes each change, per subresource where a scope left
//! parts of a texture in other states), a render pass is `OMSetRenderTargets` with its clears before and its resolves and discards
//! after, and the texture states the core passes are `D3D12_RESOURCE_STATES`. Copies between buffers and textures name the buffer's
//! side as re-based footprints (`d3d12/copy.zig`). WebGPU's viewport and framebuffer coordinates are D3D's, so nothing flips. A
//! draw sets what D3D12 keeps on the list rather than in a pipeline state (topology, vertex buffer strides, the system constants),
//! and timestamps are `EndQuery` on a timestamp heap, copied out with `ResolveQueryData`.
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const state = @import("../state.zig");
const format = @import("../format.zig");
const texture = @import("../texture.zig");
const sync = @import("sync.zig");
const d3d_device = @import("device.zig");
const d3d_buffer = @import("buffer.zig");
const d3d_texture = @import("texture.zig");
const d3d_format = @import("format.zig");
const d3d_copy = @import("copy.zig");
const render_pipeline = @import("../render_pipeline.zig");

const dc = d3d.c;
const Device = d3d_device.Device;
const Commands = d3d_device.Commands;

/// The D3D12 barrier of `b` on subresource `sub` (or `sync.all_subresources`) of `resource`.
pub fn resourceBarrier(b: sync.Barrier, resource: *dc.ID3D12Resource, sub: u32) dc.D3D12_RESOURCE_BARRIER {
    var out: dc.D3D12_RESOURCE_BARRIER = .{};
    switch (b) {
        .transition => |tr| {
            out.Type = dc.D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
            out.unnamed_0.Transition = .{ .pResource = resource, .Subresource = sub, .StateBefore = tr.before, .StateAfter = tr.after };
        },
        .uav => {
            out.Type = dc.D3D12_RESOURCE_BARRIER_TYPE_UAV;
            out.unnamed_0.UAV = .{ .pResource = resource };
        },
    }
    return out;
}

/// Up to `capacity` buffer uses and texture changes gathered for one command, emitted together (`emitBarriers`). A buffer's barrier
/// is known only in the command list it is emitted into, and a texture's may be one per subresource, so both are kept until then.
pub fn Barriers(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        buffers: [capacity]BufferUse = undefined,
        buffer_len: u32 = 0,
        textures: [capacity]TextureChange = undefined,
        texture_len: u32 = 0,

        /// Keeps the use `usage` of `buf` for the command list the batch is emitted into (the tracker's change is Vulkan's: D3D12
        /// returns a buffer to `COMMON` after every list).
        pub fn addBuffer(self: *Self, usage: state.Usage, _: ?state.BufferChange, buf: *const d3d_buffer.Buffer) void {
            self.buffers[self.buffer_len] = .{ .buffer = buf, .usage = usage };
            self.buffer_len += 1;
        }

        /// Keeps the buffer uses of a scope, as `addBuffer` keeps one.
        pub fn addScope(self: *Self, scope: *const BufferScope) void {
            for (scope.uses[0..scope.len]) |u| {
                self.buffers[self.buffer_len] = u;
                self.buffer_len += 1;
            }
        }

        /// Keeps a change of `tex`, if there is one.
        pub fn addTexture(self: *Self, change: ?state.TextureChange, tex: *const texture.Texture) void {
            const ch = change orelse return;
            self.textures[self.texture_len] = .{ .change = ch, .texture = &tex.hal.?.d3d12 };
            self.texture_len += 1;
        }
    };
}

/// A buffer and how a command uses it.
pub const BufferUse = struct { buffer: *const d3d_buffer.Buffer, usage: state.Usage };

/// A texture and the tracker's change of it.
pub const TextureChange = struct { change: state.TextureChange, texture: *const d3d_texture.Texture };

/// The most buffer uses one scope holds before it records them: a dispatch binds at most `maxUniformBuffersPerShaderStage` plus
/// `maxStorageBuffersPerShaderStage` buffers (20 at the limits D3D12 reports), a render pass's draws as many as they like.
pub const max_scope_buffers = 64;

/// The buffers of one scope (a dispatch's or a render pass's, whose commands bind them), each use once: D3D12 names each buffer in
/// its barrier, so they are kept until the batch is emitted, as `Barriers.addBuffer` keeps one. A scope with no room left records
/// the barriers of what it holds into its command list then: they belong before the scope's commands, as the batch's do, and a
/// buffer's state is the list's (`d3d12/buffer.zig`), so a later use of the same buffer in the scope joins the state they left.
pub const BufferScope = struct {
    cmd: Commands,
    uses: [max_scope_buffers]BufferUse = undefined,
    len: u32 = 0,

    /// An empty scope gathered for `cmd`.
    pub fn init(cmd: Commands) BufferScope {
        return .{ .cmd = cmd };
    }

    /// Keeps the use `usage` of `buf` unless the scope has it (the tracker's change is Vulkan's, as in `Barriers.addBuffer`).
    pub fn add(self: *BufferScope, usage: state.Usage, _: ?state.BufferChange, buf: *const d3d_buffer.Buffer) void {
        for (self.uses[0..self.len]) |u| if (u.buffer == buf and u.usage == usage) return;
        if (self.len == self.uses.len) {
            var out: Batch = .{ .list = self.cmd.list };
            pushBuffers(&out, self.cmd, self.uses[0..self.len]);
            out.flush();
            self.len = 0;
        }
        self.uses[self.len] = .{ .buffer = buf, .usage = usage };
        self.len += 1;
    }
};

/// Adds to `out` the barriers the buffer uses `uses` need in `cmd`.
fn pushBuffers(out: *Batch, cmd: Commands, uses: []const BufferUse) void {
    for (uses) |u| {
        const step = u.buffer.step(cmd.epoch, u.usage) orelse continue;
        out.push(resourceBarrier(step, u.buffer.resource, sync.all_subresources));
    }
}

/// Barriers gathered into `ResourceBarrier` calls of up to 64.
const Batch = struct {
    list: *dc.ID3D12GraphicsCommandList,
    items: [64]dc.D3D12_RESOURCE_BARRIER = undefined,
    len: u32 = 0,
    /// The resource `add` names.
    resource: *dc.ID3D12Resource = undefined,

    fn push(self: *Batch, b: dc.D3D12_RESOURCE_BARRIER) void {
        if (self.len == self.items.len) self.flush();
        self.items[self.len] = b;
        self.len += 1;
    }

    /// `sync.textureBarriers`' sink, on `resource`.
    pub fn add(self: *Batch, sub: u32, b: sync.Barrier) void {
        self.push(resourceBarrier(b, self.resource, sub));
    }

    fn flush(self: *Batch) void {
        if (self.len == 0) return;
        d3d.invoke(self.list, "ResourceBarrier", .{ self.len, &self.items });
        self.len = 0;
    }
};

/// Emits the barriers of `b` (a `Barriers`), if there are any: its buffers' in `cmd`, then its textures'.
pub fn emitBarriers(_: *Device, cmd: Commands, b: anytype) void {
    var out: Batch = .{ .list = cmd.list };
    pushBuffers(&out, cmd, b.buffers[0..b.buffer_len]);
    for (b.textures[0..b.texture_len]) |tc| {
        out.resource = tc.texture.resource;
        sync.textureBarriers(tc.change, tc.texture.shape, &out);
    }
    b.buffer_len = 0;
    b.texture_len = 0;
    out.flush();
}

/// Copies `size` bytes from `src` at `src_offset` to `dst` at `dst_offset`.
pub fn copyBuffer(_: *Device, cmd: Commands, src: *const hal.Buffer, src_offset: u64, dst: *const hal.Buffer, dst_offset: u64, size: u64) void {
    d3d.invoke(cmd.list, "CopyBufferRegion", .{ dst.d3d12.resource, dst_offset, src.d3d12.resource, src_offset, size });
}

/// Zero-fills `[offset, offset + size)` of `b` by copies from the device's zeroed upload buffer. A copy needs `COPY_DEST`, which
/// this takes itself (the core asks no barrier for a zero-fill).
pub fn clearBuffer(dev: *Device, cmd: Commands, b: *const d3d_buffer.Buffer, offset: u64, size: u64) void {
    if (b.step(cmd.epoch, .copy_dst)) |step| {
        const barrier = resourceBarrier(step, b.resource, sync.all_subresources);
        d3d.invoke(cmd.list, "ResourceBarrier", .{ @as(dc.UINT, 1), &barrier });
    }
    var done: u64 = 0;
    while (done < size) {
        const n = @min(size - done, d3d_device.zero_bytes);
        d3d.invoke(cmd.list, "CopyBufferRegion", .{ b.resource, offset + done, dev.zeros, @as(u64, 0), n });
        done += n;
    }
}

/// The state a scope that uses a texture as `usages` puts it in.
pub fn scopeState(_: *const Device, usages: state.TextureUsages, _: u64) u32 {
    return sync.scopeState(usages);
}

/// The usage a zero-fill has `tex` in: a depth texture (always a depth target) is cleared as one, a colour texture that can be an
/// attachment as a render target, any other is a copy destination.
pub fn clearUsage(_: *const Device, tex: *const texture.Texture) state.TextureUsage {
    if (tex.resolved.?.spec.isDepthStencil()) return .depth_stencil_write;
    if (tex.info.usage & c.WGPUTextureUsage_RenderAttachment != 0) return .color_attachment;
    return .copy_dst;
}

const zero: [4]f32 = @splat(0);

/// Zero-fills the run `run` of `tex`, which is in state `st` (`clearUsage`'s): through a depth-stencil or render-target view the
/// device's scratch slot holds while the clear is recorded, else by copies from the device's zeroed upload buffer.
pub fn clearTexture(dev: *Device, cmd: Commands, tex: *const texture.Texture, st: u32, run: texture.Texture.Run) void {
    const h = &tex.hal.?.d3d12;
    if (st == sync.depth_write) {
        const desc = d3d_texture.dsvDesc(h, run.mip, run.layer, run.layers);
        const handle = dev.dsvs.handle(dev.scratch_dsv);
        d3d.invoke(dev.device, "CreateDepthStencilView", .{ h.resource, &desc, handle });
        const spec = tex.resolved.?.spec;
        const stencil = if (tex.aspect_count == 2) run.aspect_index == 1 else !spec.aspects.depth;
        const flags: dc.D3D12_CLEAR_FLAGS = if (stencil) dc.D3D12_CLEAR_FLAG_STENCIL else dc.D3D12_CLEAR_FLAG_DEPTH;
        d3d.invoke(cmd.list, "ClearDepthStencilView", .{ handle, flags, @as(f32, 0), @as(u8, 0), @as(dc.UINT, 0), null });
        return;
    }
    if (st == sync.render_target) {
        const desc = d3d_texture.rtvDesc(h, run.mip, run.layer, run.layers);
        const handle = dev.rtvs.handle(dev.scratch_rtv);
        d3d.invoke(dev.device, "CreateRenderTargetView", .{ h.resource, &desc, handle });
        d3d.invoke(cmd.list, "ClearRenderTargetView", .{ handle, &zero, @as(dc.UINT, 0), null });
        return;
    }
    // A copy from zeros, as many rows at a time as the zeroed buffer holds.
    const info = tex.info;
    const texel: u32 = tex.resolved.?.spec.texel;
    const w = info.mipWidth(run.mip);
    const pitch = std.mem.alignForward(u32, w * texel, d3d_copy.pitch_alignment);
    const rows_per: u32 = @intCast(d3d_device.zero_bytes / pitch);
    var layer = run.layer;
    while (layer < run.layer + run.layers) : (layer += 1) {
        const dst = subresource(h, h.shape.index(run.mip, layer, 0));
        var z: u32 = 0;
        while (z < info.mipDepth(run.mip)) : (z += 1) {
            var y: u32 = 0;
            while (y < info.mipHeight(run.mip)) : (y += rows_per) {
                const n = @min(rows_per, info.mipHeight(run.mip) - y);
                const src = footprint(dev.zeros, 0, h.view_format, w, n, pitch);
                d3d.invoke(cmd.list, "CopyTextureRegion", .{ &dst, @as(dc.UINT, 0), y, z, &src, null });
            }
        }
    }
}

/// The copy location of subresource `sub` of `tex`.
fn subresource(tex: *const d3d_texture.Texture, sub: u32) dc.D3D12_TEXTURE_COPY_LOCATION {
    var loc: dc.D3D12_TEXTURE_COPY_LOCATION = .{ .pResource = tex.resource, .Type = dc.D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX };
    loc.unnamed_0.SubresourceIndex = sub;
    return loc;
}

/// The copy location of a footprint of `buffer`: `width` by `height` texels of `f` at `offset` in rows of `pitch` bytes.
fn footprint(buffer: *dc.ID3D12Resource, offset: u64, f: d3d_format.Dxgi, width: u32, height: u32, pitch: u32) dc.D3D12_TEXTURE_COPY_LOCATION {
    var loc: dc.D3D12_TEXTURE_COPY_LOCATION = .{ .pResource = buffer, .Type = dc.D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT };
    loc.unnamed_0.PlacedFootprint = .{ .Offset = offset, .Footprint = .{ .Format = f, .Width = width, .Height = height, .Depth = 1, .RowPitch = pitch } };
    return loc;
}

/// Bytes per texel of `aspect` of format `s` in a buffer: a colour format's, the stencil's one, the depth's two or four.
fn copyBytes(s: *const format.Spec, aspect: format.Aspect) u32 {
    if (s.aspects.color) return s.texel;
    if (aspect == .stencil or !s.aspects.depth) return 1;
    return if (s.format == c.WGPUTextureFormat_Depth16Unorm) 2 else 4;
}

const BufferTextureCopy = hal.BufferTextureCopy;

/// Records a copy between `buf` and `tex`, into the texture when `to_texture`: per image (an array layer, or a depth slice of a 3D
/// texture), one or two `CopyTextureRegion`s with the buffer's side re-based (`d3d12/copy.zig`).
fn bufferTexture(cmd: Commands, to_texture: bool, buf: *dc.ID3D12Resource, tex: *const texture.Texture, copy: BufferTextureCopy) void {
    const h = &tex.hal.?.d3d12;
    const spec = tex.resolved.?.spec;
    const plane = d3d_format.planeOf(spec, copy.region.aspect);
    const f = d3d_format.copyFormat(h.view_format, plane);
    const texel = copyBytes(spec, copy.region.aspect);
    const e = copy.extent;
    const o = copy.region.origin;
    const pitch = d3d_copy.pitchOf(copy.row_texels, e.x, texel);
    const rows: u64 = if (copy.image_rows != 0) copy.image_rows else e.y;
    const three_d = tex.info.dimension == c.WGPUTextureDimension_3D;
    var i: u32 = 0;
    while (i < e.z) : (i += 1) {
        const layer = if (three_d) 0 else o.z + i;
        const z = if (three_d) o.z + i else 0;
        const sub = subresource(h, h.shape.index(copy.region.mip, layer, plane));
        var out: [2]d3d_copy.Piece = undefined;
        for (d3d_copy.pieces(copy.offset + i * rows * pitch, pitch, texel, e.x, e.y, &out)) |p| {
            const foot = footprint(buf, p.offset, f, p.width, p.height, p.pitch);
            if (to_texture) {
                const box: dc.D3D12_BOX = .{ .left = p.left, .top = p.top, .front = 0, .right = p.right, .bottom = p.bottom, .back = 1 };
                d3d.invoke(cmd.list, "CopyTextureRegion", .{ &sub, o.x + p.x, o.y, z, &foot, &box });
            } else {
                const x = o.x + p.x;
                const box: dc.D3D12_BOX = .{ .left = x, .top = o.y, .front = z, .right = x + (p.right - p.left), .bottom = o.y + e.y, .back = z + 1 };
                d3d.invoke(cmd.list, "CopyTextureRegion", .{ &foot, p.left, p.top, @as(dc.UINT, 0), &sub, &box });
            }
        }
    }
}

/// Copies from `buf` into `tex`, which is in `COPY_DEST`.
pub fn copyBufferToTexture(_: *Device, cmd: Commands, buf: *const hal.Buffer, tex: *const texture.Texture, _: u32, copy: BufferTextureCopy) void {
    bufferTexture(cmd, true, buf.d3d12.resource, tex, copy);
}

/// Copies from `tex`, which is in `COPY_SOURCE`, into `buf`.
pub fn copyTextureToBuffer(_: *Device, cmd: Commands, tex: *const texture.Texture, _: u32, buf: *const hal.Buffer, copy: BufferTextureCopy) void {
    bufferTexture(cmd, false, buf.d3d12.resource, tex, copy);
}

/// Copies `extent` from `src_region` of `src` to `dst_region` of `dst` (each in its copy state, the same texture's subresources in
/// theirs): per array layer and plane, a box, or the whole subresource for a depth-stencil or multisampled texture, which D3D12
/// copies only so.
pub fn copyTexture(_: *Device, cmd: Commands, src: *const texture.Texture, _: u32, src_region: texture.TexelRegion, dst: *const texture.Texture, _: u32, dst_region: texture.TexelRegion, extent: texture.Triple) void {
    const s = &src.hal.?.d3d12;
    const d = &dst.hal.?.d3d12;
    const spec = src.resolved.?.spec;
    const three_d = src.info.dimension == c.WGPUTextureDimension_3D;
    const whole = spec.isDepthStencil() or src.info.sample_count != 1;
    const both = spec.aspects.depth and spec.aspects.stencil and src_region.aspect == .all;
    const first_plane = d3d_format.planeOf(spec, src_region.aspect);
    const last_plane = if (both) 1 else first_plane;
    const so = src_region.origin;
    const do = dst_region.origin;
    const layers = if (three_d) 1 else extent.z;
    var i: u32 = 0;
    while (i < layers) : (i += 1) {
        const sl = if (three_d) 0 else so.z + i;
        const dl = if (three_d) 0 else do.z + i;
        var plane = first_plane;
        while (plane <= last_plane) : (plane += 1) {
            const from = subresource(s, s.shape.index(src_region.mip, sl, plane));
            const to = subresource(d, d.shape.index(dst_region.mip, dl, plane));
            if (whole) {
                d3d.invoke(cmd.list, "CopyTextureRegion", .{ &to, @as(dc.UINT, 0), @as(dc.UINT, 0), @as(dc.UINT, 0), &from, null });
                continue;
            }
            const sz = if (three_d) so.z else 0;
            const box: dc.D3D12_BOX = .{ .left = so.x, .top = so.y, .front = sz, .right = so.x + extent.x, .bottom = so.y + extent.y, .back = sz + (if (three_d) extent.z else 1) };
            d3d.invoke(cmd.list, "CopyTextureRegion", .{ &to, do.x, do.y, if (three_d) do.z else 0, &from, &box });
        }
    }
}

// ---------------------------------------------------------------- passes

/// Begins `pass`: its attachments are cleared where they start so, then set as the render targets and the depth-stencil view, and
/// the blend constant is WebGPU's start value, zero. The core moved them to their states before (a depth-stencil attachment to
/// `DEPTH_WRITE`, or to `DEPTH_READ` when the pass writes neither aspect). An aspect the pass only reads, or that the WebGPU format
/// lacks, is set read-only, through a view with the read-only flag that the device's `pass_dsv` slot holds while
/// `OMSetRenderTargets` is recorded.
pub fn beginPass(dev: *Device, cmd: Commands, pass: *const hal.PassDesc) void {
    var targets: [8]dc.D3D12_CPU_DESCRIPTOR_HANDLE = undefined;
    for (pass.colors, targets[0..pass.colors.len]) |att, *h| {
        h.* = att.view.d3d12.handle;
        if (att.load == .clear) {
            const color = [4]f32{ @floatCast(att.clear[0]), @floatCast(att.clear[1]), @floatCast(att.clear[2]), @floatCast(att.clear[3]) };
            d3d.invoke(cmd.list, "ClearRenderTargetView", .{ h.*, &color, @as(dc.UINT, 0), null });
        }
    }
    var dsv: dc.D3D12_CPU_DESCRIPTOR_HANDLE = undefined;
    const depth = if (pass.depth) |d| blk: {
        const v = &d.view.d3d12;
        dsv = v.handle;
        var clear: dc.D3D12_CLEAR_FLAGS = 0;
        if (d.has_depth and d.depth_load == .clear) clear |= dc.D3D12_CLEAR_FLAG_DEPTH;
        if (d.has_stencil and d.stencil_load == .clear) clear |= dc.D3D12_CLEAR_FLAG_STENCIL;
        if (clear != 0) d3d.invoke(cmd.list, "ClearDepthStencilView", .{ dsv, clear, d.depth_clear, @as(u8, @truncate(d.stencil_clear)), @as(dc.UINT, 0), null });
        // A depth plane a stencil format has but WebGPU does not (`stencil8`'s) is never written either.
        var read_only: dc.D3D12_DSV_FLAGS = 0;
        if (!d.has_depth or d.depth_store == .none) read_only |= dc.D3D12_DSV_FLAG_READ_ONLY_DEPTH;
        if (d.has_stencil and d.stencil_store == .none) read_only |= dc.D3D12_DSV_FLAG_READ_ONLY_STENCIL;
        if (read_only != 0) {
            var desc = v.dsv;
            desc.Flags = read_only;
            dsv = dev.dsvs.handle(dev.pass_dsv);
            d3d.invoke(dev.device, "CreateDepthStencilView", .{ v.resource, &desc, dsv });
        }
        break :blk true;
    } else false;
    d3d.invoke(cmd.list, "OMSetRenderTargets", .{ @as(dc.UINT, @intCast(pass.colors.len)), &targets, @as(dc.WINBOOL, 0), if (depth) &dsv else null });
    const zeros: [4]f32 = @splat(0);
    d3d.invoke(cmd.list, "OMSetBlendFactor", .{&zeros});
}

/// A transition of subresource `sub` of `resource` from `before` to `after`.
fn transition(resource: *dc.ID3D12Resource, sub: u32, before: sync.States, after: sync.States) dc.D3D12_RESOURCE_BARRIER {
    return resourceBarrier(.{ .transition = .{ .before = before, .after = after } }, resource, sub);
}

/// Ends `pass`: each multisampled attachment is resolved into its target (the target discarded first, which initializes a placed
/// one, and both taken to the resolve states and back to `RENDER_TARGET` around it, so the tracker's states stay theirs), then an
/// attachment or aspect it does not store is discarded, the subresource its view shows of that plane.
pub fn endPass(_: *Device, cmd: Commands, pass: *const hal.PassDesc) void {
    for (pass.colors) |att| {
        const target = att.resolve orelse continue;
        const src = &att.view.d3d12;
        const dst = &target.view.d3d12;
        const rt = sync.render_target;
        // A placed render target must be initialized by a discard, clear or copy before a resolve writes it (the debug layer
        // says so of one nothing wrote yet); the resolve writes all of it, so a discard is that.
        discard(cmd, dst, 0);
        const to = [2]dc.D3D12_RESOURCE_BARRIER{ transition(src.resource, src.sub, rt, sync.resolve_source), transition(dst.resource, dst.sub, rt, sync.resolve_dest) };
        d3d.invoke(cmd.list, "ResourceBarrier", .{ @as(dc.UINT, 2), &to });
        d3d.invoke(cmd.list, "ResolveSubresource", .{ dst.resource, dst.sub, src.resource, src.sub, @as(dc.DXGI_FORMAT, @intCast(att.resolved.native)) });
        const back = [2]dc.D3D12_RESOURCE_BARRIER{ transition(src.resource, src.sub, sync.resolve_source, rt), transition(dst.resource, dst.sub, sync.resolve_dest, rt) };
        d3d.invoke(cmd.list, "ResourceBarrier", .{ @as(dc.UINT, 2), &back });
    }
    for (pass.colors) |att| if (att.store == .discard) discard(cmd, &att.view.d3d12, 0);
    if (pass.depth) |d| {
        if (d.has_depth and d.depth_store == .discard) discard(cmd, &d.view.d3d12, 0);
        // A stencil format's stencil is its last plane (`stencil8` is D24S8's).
        if (d.has_stencil and d.stencil_store == .discard) discard(cmd, &d.view.d3d12, d3d_format.planes(@intCast(d.resolved.native)) - 1);
    }
}

/// Discards plane `plane` of the subresource view `v` shows.
fn discard(cmd: Commands, v: *const d3d_texture.TextureView, plane: u32) void {
    const region: dc.D3D12_DISCARD_REGION = .{ .NumRects = 0, .pRects = null, .FirstSubresource = v.sub + plane * v.plane_stride, .NumSubresources = 1 };
    d3d.invoke(cmd.list, "DiscardResource", .{ v.resource, &region });
}

/// Sets the viewport, which is WebGPU's as it is.
pub fn setViewport(_: *Device, cmd: Commands, x: f32, y: f32, w: f32, h: f32, min_depth: f32, max_depth: f32) void {
    const v: dc.D3D12_VIEWPORT = .{ .TopLeftX = x, .TopLeftY = y, .Width = w, .Height = h, .MinDepth = min_depth, .MaxDepth = max_depth };
    d3d.invoke(cmd.list, "RSSetViewports", .{ @as(dc.UINT, 1), &v });
}

/// Sets the scissor rectangle.
pub fn setScissor(_: *Device, cmd: Commands, x: u32, y: u32, w: u32, h: u32) void {
    const r: dc.D3D12_RECT = .{ .left = @intCast(x), .top = @intCast(y), .right = @intCast(x + w), .bottom = @intCast(y + h) };
    d3d.invoke(cmd.list, "RSSetScissorRects", .{ @as(dc.UINT, 1), &r });
}

/// Sets the stencil reference.
pub fn setStencilReference(_: *Device, cmd: Commands, reference: u32) void {
    d3d.invoke(cmd.list, "OMSetStencilRef", .{reference});
}

// ---------------------------------------------------------------- dispatches

/// Binds a compute pipeline: its state, and its root signature when the list has another. Another root signature forgets the tables
/// set under the last; the core binds a pipeline before its groups, and binds them all again when the layout changes. The same one
/// is not set again, so the tables set under it stay.
pub fn bindComputePipeline(_: *Device, cmd: Commands, p: *const hal.ComputePipeline) void {
    const cp = &p.d3d12;
    setState(cmd, cp.state);
    if (cmd.compute_root != cp.root) {
        d3d.invoke(cmd.list, "SetComputeRootSignature", .{cp.root});
        cmd.compute_root = cp.root;
    }
    cmd.dispatch_constants = cp.dispatch_constants;
    cmd.compute_signature = cp.signature;
}

/// Records a dispatch of `x` by `y` by `z` workgroups, with `num_workgroups` set in the system constants first when the bound
/// pipeline's shader reads it.
pub fn dispatch(_: *Device, cmd: Commands, x: u32, y: u32, z: u32) void {
    if (cmd.dispatch_constants) |param| {
        const count = [3]u32{ x, y, z };
        d3d.invoke(cmd.list, "SetComputeRoot32BitConstants", .{ @as(dc.UINT, param), @as(dc.UINT, 3), @as(?*const anyopaque, &count), @as(dc.UINT, 0) });
    }
    d3d.invoke(cmd.list, "Dispatch", .{ x, y, z });
}

/// Dispatches the workgroup counts in `buf` at `offset`: `ExecuteIndirect` of one record, led by the system constants (`constants`,
/// with the pipeline's signature) or not (the device's).
pub fn dispatchIndirect(dev: *Device, cmd: Commands, buf: *const d3d_buffer.Buffer, offset: u64, constants: bool) void {
    const sig = if (constants) cmd.compute_signature.? else dev.signatures[2];
    d3d.invoke(cmd.list, "ExecuteIndirect", .{ sig, @as(dc.UINT, 1), buf.resource, offset, @as(?*dc.ID3D12Resource, null), @as(u64, 0) });
}

/// Sets the pipeline state `pso` unless it is the one set (a list has one, for dispatches and draws alike).
fn setState(cmd: Commands, pso: *dc.ID3D12PipelineState) void {
    if (cmd.pso == pso) return;
    d3d.invoke(cmd.list, "SetPipelineState", .{pso});
    cmd.pso = pso;
}

// ---------------------------------------------------------------- draws

/// Binds a render pipeline: its state (a strip pipeline's variant is chosen at the indexed draw), its root signature when the list
/// has another (as `bindComputePipeline`), and its topology. The vertex buffers bound are set again at the next draw, with its
/// strides.
pub fn bindRenderPipeline(_: *Device, cmd: Commands, p: *const hal.RenderPipeline) void {
    const rp = &p.d3d12;
    setState(cmd, rp.state);
    if (cmd.graphics_root != rp.root) {
        d3d.invoke(cmd.list, "SetGraphicsRootSignature", .{rp.root});
        cmd.graphics_root = rp.root;
    }
    d3d.invoke(cmd.list, "IASetPrimitiveTopology", .{rp.topology});
    cmd.pipeline = rp;
    for (cmd.vertex, 0..) |v, slot| {
        if (v.address != 0) cmd.vertex_dirty |= @as(u32, 1) << @intCast(slot);
    }
}

/// Binds `buf` from `offset` as vertex buffer `slot`, set at the next draw with the bound pipeline's stride.
pub fn bindVertexBuffer(_: *Device, cmd: Commands, slot: u32, buf: *const hal.Buffer, offset: u64) void {
    const b = &buf.d3d12;
    cmd.vertex[slot] = .{ .address = d3d.invoke(b.resource, "GetGPUVirtualAddress", .{}) + offset, .size = d3d_buffer.viewSize(b.size, offset) };
    cmd.vertex_dirty |= @as(u32, 1) << @intCast(slot);
}

/// Binds `buf` from `offset` as the index buffer, of format `f`.
pub fn bindIndexBuffer(_: *Device, cmd: Commands, buf: *const hal.Buffer, offset: u64, f: render_pipeline.IndexFormat) void {
    const b = &buf.d3d12;
    const view: dc.D3D12_INDEX_BUFFER_VIEW = .{
        .BufferLocation = d3d.invoke(b.resource, "GetGPUVirtualAddress", .{}) + offset,
        .SizeInBytes = d3d_buffer.viewSize(b.size, offset),
        .Format = if (f == .uint16) dc.DXGI_FORMAT_R16_UINT else dc.DXGI_FORMAT_R32_UINT,
    };
    d3d.invoke(cmd.list, "IASetIndexBuffer", .{&view});
    cmd.index_format = f;
}

/// Sets the vertex buffers bound since the last draw, or whose stride the pipeline changed.
fn setVertexBuffers(cmd: Commands) void {
    const p = cmd.pipeline.?;
    while (cmd.vertex_dirty != 0) {
        const slot = @ctz(cmd.vertex_dirty);
        cmd.vertex_dirty &= cmd.vertex_dirty - 1;
        const v = cmd.vertex[slot];
        const view: dc.D3D12_VERTEX_BUFFER_VIEW = .{ .BufferLocation = v.address, .SizeInBytes = v.size, .StrideInBytes = p.strides[slot] };
        d3d.invoke(cmd.list, "IASetVertexBuffers", .{ @as(dc.UINT, slot), @as(dc.UINT, 1), &view });
    }
}

/// Sets the system constants of a vertex shader that reads `vertex_index` or `instance_index`: what D3D's `SV_VertexID` and
/// `SV_InstanceID` leave out of WGSL's, the first vertex (an indexed draw's base vertex) and the first instance.
fn setDrawConstants(cmd: Commands, first_vertex: u32, first_instance: u32) void {
    const param = cmd.pipeline.?.draw_constants orelse return;
    const words = [2]u32{ first_vertex, first_instance };
    d3d.invoke(cmd.list, "SetGraphicsRoot32BitConstants", .{ @as(dc.UINT, param), @as(dc.UINT, 2), @as(?*const anyopaque, &words), @as(dc.UINT, 0) });
}

/// Records a draw.
pub fn draw(_: *Device, cmd: Commands, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) void {
    setVertexBuffers(cmd);
    setDrawConstants(cmd, first_vertex, first_instance);
    d3d.invoke(cmd.list, "DrawInstanced", .{ vertex_count, instance_count, first_vertex, first_instance });
}

/// Records an indexed draw, with the pipeline's state that cuts strips at the bound index format's largest index.
pub fn drawIndexed(_: *Device, cmd: Commands, index_count: u32, instance_count: u32, first_index: u32, base_vertex: i32, first_instance: u32) void {
    setState(cmd, cmd.pipeline.?.stateFor(cmd.index_format));
    setVertexBuffers(cmd);
    setDrawConstants(cmd, @bitCast(base_vertex), first_instance);
    d3d.invoke(cmd.list, "DrawIndexedInstanced", .{ index_count, instance_count, first_index, base_vertex, first_instance });
}

/// Draws the records of `d` (indexed or not, as `drawIndexed` sets up for one): `ExecuteIndirect` of at most `d.max` records and
/// the count buffer, each led by the system constants (`d.constants`, with the pipeline's signature) or not (the device's).
pub fn drawIndirect(dev: *Device, cmd: Commands, d: hal.IndirectDrawOf(d3d_buffer.Buffer)) void {
    const p = cmd.pipeline.?;
    if (d.indexed) setState(cmd, p.stateFor(cmd.index_format));
    setVertexBuffers(cmd);
    const k: usize = @intFromBool(d.indexed);
    const sig = if (d.constants) p.signatures.?[k] else dev.signatures[k];
    const count: ?*dc.ID3D12Resource = if (d.count) |cnt| cnt.buffer.resource else null;
    const count_offset: u64 = if (d.count) |cnt| cnt.offset else 0;
    d3d.invoke(cmd.list, "ExecuteIndirect", .{ sig, @as(dc.UINT, d.max), d.buffer.resource, d.offset, count, count_offset });
}

// ---------------------------------------------------------------- queries

/// Writes timestamp `index` of `set` once everything recorded before it is done.
pub fn writeTimestamp(_: *Device, cmd: Commands, set: *const hal.QuerySet, index: u32) void {
    d3d.invoke(cmd.list, "EndQuery", .{ set.d3d12.heap, dc.D3D12_QUERY_TYPE_TIMESTAMP, index });
}

/// Starts occlusion query `index` of `set` as a binary occlusion query: WebGPU promises only zero or not, which D3D12 answers as
/// 0 or 1.
pub fn beginOcclusionQuery(_: *Device, cmd: Commands, set: *const hal.QuerySet, index: u32) void {
    d3d.invoke(cmd.list, "BeginQuery", .{ set.d3d12.heap, dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION, index });
}

/// Ends occlusion query `index` of `set`.
pub fn endOcclusionQuery(_: *Device, cmd: Commands, set: *const hal.QuerySet, index: u32) void {
    d3d.invoke(cmd.list, "EndQuery", .{ set.d3d12.heap, dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION, index });
}

/// The query type the queries of `set` are written and resolved as.
fn queryType(set: *const hal.QuerySet) dc.D3D12_QUERY_TYPE {
    return if (set.d3d12.kind == .occlusion) dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION else dc.D3D12_QUERY_TYPE_TIMESTAMP;
}

/// Nothing: a D3D12 query needs no reset before it is written again.
pub fn resetQueries(_: *Device, _: Commands, _: *const hal.QuerySet, _: u32, _: u32) void {}

/// Copies `count` written queries of `set` from `first` into `dst` at `offset` (in `COPY_DEST`), 64 bits each.
pub fn copyQueryResults(_: *Device, cmd: Commands, set: *const hal.QuerySet, first: u32, count: u32, dst: *const hal.Buffer, offset: u64) void {
    d3d.invoke(cmd.list, "ResolveQueryData", .{ set.d3d12.heap, queryType(set), first, count, dst.d3d12.resource, offset });
}
