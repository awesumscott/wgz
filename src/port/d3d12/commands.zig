//! D3D12's half of recording (`docs/design/d3d12-backend.md`, "Core and backends"): the commands `translate.zig` records, in
//! D3D12 terms. Barriers are legacy `ResourceBarrier`s (`d3d12/sync.zig` encodes each change), a render pass is
//! `OMSetRenderTargets` with its clears before and its discards after, and the texture states the core passes are
//! `D3D12_RESOURCE_STATES`. WebGPU's viewport and framebuffer coordinates are D3D's, so nothing flips.
const std = @import("std");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const state = @import("../state.zig");
const texture = @import("../texture.zig");
const sync = @import("sync.zig");
const d3d_device = @import("device.zig");
const d3d_buffer = @import("buffer.zig");

const dc = d3d.c;
const Device = d3d_device.Device;
const Commands = d3d_device.Commands;

/// The D3D12 barrier of `b` on `resource`, of every subresource.
pub fn resourceBarrier(b: sync.Barrier, resource: *dc.ID3D12Resource) dc.D3D12_RESOURCE_BARRIER {
    var out: dc.D3D12_RESOURCE_BARRIER = .{};
    switch (b) {
        .transition => |tr| {
            out.Type = dc.D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
            out.unnamed_0.Transition = .{ .pResource = resource, .Subresource = dc.D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES, .StateBefore = tr.before, .StateAfter = tr.after };
        },
        .uav => {
            out.Type = dc.D3D12_RESOURCE_BARRIER_TYPE_UAV;
            out.unnamed_0.UAV = .{ .pResource = resource };
        },
    }
    return out;
}

/// Up to `capacity` barriers gathered for one command, emitted as one `ResourceBarrier`. A buffer's is known only in the command
/// list it is emitted into, so its use is kept until then.
pub fn Barriers(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        items: [capacity]dc.D3D12_RESOURCE_BARRIER = undefined,
        len: u32 = 0,
        buffers: [capacity]BufferUse = undefined,
        buffer_len: u32 = 0,

        /// Keeps the use `usage` of `buf` for the command list the batch is emitted into (the tracker's change is Vulkan's: D3D12
        /// returns a buffer to `COMMON` after every list).
        pub fn addBuffer(self: *Self, usage: state.Usage, _: ?state.BufferChange, buf: *const d3d_buffer.Buffer) void {
            self.buffers[self.buffer_len] = .{ .buffer = buf, .usage = usage };
            self.buffer_len += 1;
        }

        /// Adds nothing: the buffers of a scope are a draw's or a dispatch's (B5 to B7), and there are none yet.
        pub fn addScope(_: *Self, _: *const BufferScope) void {}

        /// Adds the barrier a change of `tex` (every subresource) needs, if any.
        pub fn addTexture(self: *Self, change: ?state.TextureChange, tex: *const texture.Texture) void {
            const b = sync.textureBarrier(change) orelse return;
            self.items[self.len] = resourceBarrier(b, tex.hal.?.d3d12.resource);
            self.len += 1;
        }
    };
}

/// A buffer and how a command uses it.
pub const BufferUse = struct { buffer: *const d3d_buffer.Buffer, usage: state.Usage };

/// The buffers of one scope: a draw's or a dispatch's, which bind them (B5 to B7), so none yet.
pub const BufferScope = struct {};

/// Emits the barriers of `b` (a `Barriers`) as one `ResourceBarrier`, if there are any: its buffers' in `cmd`, then its textures'.
pub fn emitBarriers(_: *Device, cmd: Commands, b: anytype) void {
    for (b.buffers[0..b.buffer_len]) |u| {
        const step = u.buffer.step(cmd.epoch, u.usage) orelse continue;
        b.items[b.len] = resourceBarrier(step, u.buffer.resource);
        b.len += 1;
    }
    b.buffer_len = 0;
    if (b.len == 0) return;
    d3d.invoke(cmd.list, "ResourceBarrier", .{ b.len, &b.items });
}

/// Copies `size` bytes from `src` at `src_offset` to `dst` at `dst_offset`.
pub fn copyBuffer(_: *Device, cmd: Commands, src: *const hal.Buffer, src_offset: u64, dst: *const hal.Buffer, dst_offset: u64, size: u64) void {
    d3d.invoke(cmd.list, "CopyBufferRegion", .{ dst.d3d12.resource, dst_offset, src.d3d12.resource, src_offset, size });
}

/// Zero-fills `[offset, offset + size)` of `b` by copies from the device's zeroed upload buffer. A copy needs `COPY_DEST`, which
/// this takes itself (the core asks no barrier for a zero-fill).
pub fn clearBuffer(dev: *Device, cmd: Commands, b: *const d3d_buffer.Buffer, offset: u64, size: u64) void {
    if (b.step(cmd.epoch, .copy_dst)) |step| {
        const barrier = resourceBarrier(step, b.resource);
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

/// The usage a zero-fill has a texture in: a render target is cleared as one (every texture is a swapchain's before B4).
pub fn clearUsage(_: *const Device, _: *const texture.Texture) state.TextureUsage {
    return .color_attachment;
}

const zero: [4]f32 = @splat(0);

/// Zero-fills `tex` (a render target, in `RENDER_TARGET`) through its own view.
pub fn clearTexture(_: *Device, cmd: Commands, tex: *const texture.Texture, _: u32, _: texture.Texture.Run) void {
    d3d.invoke(cmd.list, "ClearRenderTargetView", .{ tex.hal.?.d3d12.rtv, &zero, @as(dc.UINT, 0), null });
}

// ---------------------------------------------------------------- passes

/// Begins `pass`: its colour attachments are cleared if they start so, then set as the render targets. The core moved them to
/// `RENDER_TARGET` before. A depth-stencil attachment needs a depth texture, which arrives with B4.
pub fn beginPass(_: *Device, cmd: Commands, pass: *const hal.PassDesc) void {
    var targets: [8]dc.D3D12_CPU_DESCRIPTOR_HANDLE = undefined;
    for (pass.colors, targets[0..pass.colors.len]) |att, *h| {
        h.* = att.view.d3d12.handle;
        if (att.load == .clear) {
            const color = [4]f32{ @floatCast(att.clear[0]), @floatCast(att.clear[1]), @floatCast(att.clear[2]), @floatCast(att.clear[3]) };
            d3d.invoke(cmd.list, "ClearRenderTargetView", .{ h.*, &color, @as(dc.UINT, 0), null });
        }
    }
    d3d.invoke(cmd.list, "OMSetRenderTargets", .{ @as(dc.UINT, @intCast(pass.colors.len)), &targets, @as(dc.WINBOOL, 0), null });
}

/// Ends `pass`: an attachment it does not store is discarded.
pub fn endPass(_: *Device, cmd: Commands, pass: *const hal.PassDesc) void {
    for (pass.colors) |att| {
        if (att.store == .discard) d3d.invoke(cmd.list, "DiscardResource", .{ att.view.d3d12.resource, null });
    }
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
