//! Queue operations: `writeBuffer` through staging and pending writes, and `submit`.
//!
//! `submit` validates every command buffer of the call first (an invalid, already submitted or destroyed-resource one makes it
//! an error that submits nothing from the call), then translates them under the device lock into one backend command buffer and
//! hands it to the queue, together with the pending writes, under the next serial. A backend failure after that point loses the
//! device. Errors and loss reports are delivered after the lock is released.
const std = @import("std");
const c = @import("c");
const hal = @import("hal.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const translate = @import("translate.zig");
const indirect = @import("indirect.zig");
const encoder = @import("encoder.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const format = @import("format.zig");

const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;
const CommandBuffer = encoder.CommandBuffer;

/// Something to report once the lock is released.
const Report = struct {
    kind: errors.Kind,
    message: events.Message,
};

/// Why `writeBuffer` cannot write, or null.
pub fn writeProblem(buf: *const Buffer, dev: *const Device, offset: u64, size: u64) ?events.Message {
    if (buf.stateProblem()) |m| return .init(m);
    if (buf.map != .unmapped) return .init("the buffer is mapped or has a map pending");
    if (offset > buf.size or size > buf.size - offset) return .print("the write of {d} bytes at offset {d} runs past the buffer's {d} bytes", .{ size, offset, buf.size });
    if (!errors.validation) return null;
    if (buf.device != dev) return .init("the buffer belongs to another device");
    if (buf.usage & c.WGPUBufferUsage_CopyDst == 0) return .init("the buffer lacks the COPY_DST usage");
    if (offset % 4 != 0 or size % 4 != 0) return .print("the offset {d} and the size {d} must be multiples of 4", .{ offset, size });
    return null;
}

/// `wgpuQueueWriteBuffer`: copies `data` into a staging buffer now and records the copy into the device's pending writes, which the
/// next submission (or `poll`, or `mapAsync`) sends to the queue first.
pub fn writeBuffer(dev: *Device, buf: *Buffer, offset: u64, data: []const u8) void {
    var report: ?Report = null;
    var lost: ?events.Entry = null;
    dev.mutex.lock();
    if (dev.refusesWork()) {
        dev.mutex.unlock();
        return;
    }
    if (writeProblem(buf, dev, offset, data.len)) |m| {
        report = .{ .kind = .validation, .message = m };
    } else if (data.len != 0) {
        writeLocked(dev, buf, offset, data) catch |e| switch (e) {
            error.DeviceLost => dev.loseOnError("recording a buffer write", e, &lost),
            else => report = .{ .kind = .out_of_memory, .message = .print("cannot write the buffer: {t}", .{e}) },
        };
    }
    dev.mutex.unlock();
    if (lost) |e| dev.instance().deliver(e, dev.lostMode());
    if (report) |r| dev.fail(r.kind, "wgpuQueueWriteBuffer", "{s}", .{r.message.text()});
}

fn writeLocked(dev: *Device, buf: *Buffer, offset: u64, data: []const u8) (hal.Error || error{OutOfMemory})!void {
    const staging = try dev.createStagingLocked(buffer_mod.paddedSize(data.len));
    errdefer dev.freeBufferLocked(staging, 0);
    @memcpy(staging.mapped().?[0..data.len], data);
    const cmd = try dev.pendingCommandsLocked();
    try dev.notePendingUseLocked(buf);
    translate.copyFromStaging(dev, cmd, &staging, buf, 0, offset, data.len);
    dev.freeBufferLocked(staging, dev.submitted + 1); // the serial of the submission that sends the copy
}

/// Why `wgpuQueueWriteTexture` cannot write, or null. `texel` is the bytes per texel of the aspect, known once the aspect is.
pub fn writeTextureProblem(dev: *const Device, side: encoder.TextureSide, data_len: u64, layout: texture_mod.DataLayout, extent: texture_mod.Triple) ?events.Message {
    const tex = side.texture;
    if (tex.stateProblem()) |m| return .init(m);
    if (tex.device != dev) return .init("the texture belongs to another device");
    if (errors.validation and tex.info.usage & c.WGPUTextureUsage_CopyDst == 0) return .init("the texture lacks the COPY_DST usage");
    const spec = tex.resolved.?.spec;
    if (tex.info.sample_count != 1) return .init("a multisampled texture is not written");
    const aspect = format.aspectOf(spec, side.aspect) orelse return .init("the texture's format has no such aspect");
    const texel = format.copyTexel(spec, aspect, .from_buffer) orelse return .print("the format {s} cannot be written this way (a depth-stencil format is written one aspect at a time, and not every aspect can be)", .{spec.name});
    var text: [256]u8 = undefined;
    if (texture_mod.rangeProblem(&text, tex.info, .{ .mip = side.mip, .origin = side.origin, .aspect = aspect }, extent)) |m| return .init(m);
    if (texture_mod.layoutProblem(&text, layout, texel, extent, data_len, 1)) |m| return .init(m);
    return null;
}

/// `wgpuQueueWriteTexture`: repacks `data` tightly into a staging buffer now and records the copy into the device's pending writes.
pub fn writeTexture(dev: *Device, side: encoder.TextureSide, data: []const u8, layout: texture_mod.DataLayout, extent: texture_mod.Triple) void {
    var report: ?Report = null;
    var lost: ?events.Entry = null;
    dev.mutex.lock();
    if (dev.refusesWork()) {
        dev.mutex.unlock();
        return;
    }
    if (writeTextureProblem(dev, side, data.len, layout, extent)) |m| {
        report = .{ .kind = .validation, .message = m };
    } else if (extent.x != 0 and extent.y != 0 and extent.z != 0) {
        writeTextureLocked(dev, side, data, layout, extent) catch |e| switch (e) {
            error.DeviceLost => dev.loseOnError("recording a texture write", e, &lost),
            else => report = .{ .kind = .out_of_memory, .message = .print("cannot write the texture: {t}", .{e}) },
        };
    }
    dev.mutex.unlock();
    if (lost) |e| dev.instance().deliver(e, dev.lostMode());
    if (report) |r| dev.fail(r.kind, "wgpuQueueWriteTexture", "{s}", .{r.message.text()});
}

fn writeTextureLocked(dev: *Device, side: encoder.TextureSide, data: []const u8, layout: texture_mod.DataLayout, extent: texture_mod.Triple) (hal.Error || error{OutOfMemory})!void {
    const tex: *Texture = @constCast(side.texture);
    const r = tex.resolved.?;
    const aspect = format.aspectOf(r.spec, side.aspect).?;
    const texel: u64 = format.copyTexel(r.spec, aspect, .from_buffer).?;
    const row_bytes = @as(u64, extent.x) * texel;
    // Rows packed tightly, or at the pitch the backend copies from.
    const pitch = std.mem.alignForward(u64, row_bytes, dev.hal.stagingRowAlignment());
    const total = pitch * extent.y * extent.z;
    const src_row: u64 = if (layout.bytes_per_row == texture_mod.undefined_u32) row_bytes else layout.bytes_per_row;
    const src_rows: u64 = if (layout.rows_per_image == texture_mod.undefined_u32) extent.y else layout.rows_per_image;
    const staging = try dev.createStagingLocked(buffer_mod.paddedSize(total));
    errdefer dev.freeBufferLocked(staging, 0);
    const out = staging.mapped().?;
    var z: u64 = 0;
    while (z < extent.z) : (z += 1) {
        var y: u64 = 0;
        while (y < extent.y) : (y += 1) {
            const from = layout.offset + z * src_rows * src_row + y * src_row;
            @memcpy(out[(z * extent.y + y) * pitch ..][0..row_bytes], data[from..][0..row_bytes]);
        }
    }
    const cmd = try dev.pendingCommandsLocked();
    try dev.notePendingTextureLocked(tex);
    const texels: texture_mod.TexelRegion = .{ .mip = side.mip, .origin = side.origin, .aspect = aspect };
    // Tightly packed staging data has strides of zero, and no more is needed for one row or one image; padded rows name theirs.
    const row_texels: u32 = if (pitch != row_bytes) @intCast(pitch / texel) else if (extent.y == 1 and extent.z == 1) 0 else extent.x;
    translate.copyStagingToTexture(dev, cmd, &staging, tex, texels, extent, row_texels, if (extent.z == 1) 0 else extent.y);
    dev.freeBufferLocked(staging, dev.submitted + 1); // the serial of the submission that sends the copy
}

/// The first reason the command buffers of a submit cannot all be submitted, or null.
pub fn submitProblem(dev: *const Device, cbs: []const *CommandBuffer) ?events.Message {
    for (cbs, 0..) |cb, i| {
        if (cb.object.state() == .invalid) return .init("a command buffer is invalid (its encoder reported an error at finish)");
        if (cb.device != dev) return .init("a command buffer belongs to another device");
        if (cb.submitted or std.mem.indexOfScalar(*CommandBuffer, cbs[0..i], cb) != null) return .init("a command buffer was already submitted");
        for (cb.commands) |command| switch (command) {
            .copy_buffer => |copy| {
                if (bufferProblem(copy.src)) |m| return m;
                if (bufferProblem(copy.dst)) |m| return m;
            },
            .copy_buffer_to_texture, .copy_texture_to_buffer => |copy| {
                if (bufferProblem(copy.buffer)) |m| return m;
                if (textureProblem(copy.texture)) |m| return m;
            },
            .copy_texture_to_texture => |copy| {
                if (textureProblem(copy.src)) |m| return m;
                if (textureProblem(copy.dst)) |m| return m;
            },
            .begin_render_pass => |pass| {
                for (pass.colors) |att| {
                    if (att.view.stateProblem()) |m| return .print("a render pass uses a texture view, but {s}", .{m});
                    if (att.resolve) |r| if (r.stateProblem()) |m| return .print("a render pass uses a texture view, but {s}", .{m});
                }
                if (pass.depth) |d| if (d.view.stateProblem()) |m| return .print("a render pass uses a texture view, but {s}", .{m});
                if (pass.timestamps) |ts| if (ts.set.stateProblem()) |m| return .print("a render pass writes timestamps, but {s}", .{m});
                if (pass.occlusion) |set| if (set.stateProblem()) |m| return .print("a render pass writes occlusion queries, but {s}", .{m});
            },
            .resolve_query_set => |r| {
                if (r.set.stateProblem()) |m| return .print("a command resolves a query set, but {s}", .{m});
                if (bufferProblem(r.dst)) |m| return m;
            },
            .set_vertex_buffer => |v| if (bufferProblem(v.buffer)) |m| return m,
            .set_index_buffer => |v| if (bufferProblem(v.buffer)) |m| return m,
            .draw_indirect, .draw_indexed_indirect, .dispatch_indirect => |ind| {
                if (bufferProblem(ind.buffer)) |m| return m;
                if (ind.count) |cnt| if (bufferProblem(cnt.buffer)) |m| return m;
            },
            .begin_compute_pass => |timestamps| if (timestamps) |ts| if (ts.set.stateProblem()) |m| return .print("a compute pass writes timestamps, but {s}", .{m}),
            .write_timestamp => |q| if (q.set.stateProblem()) |m| return .print("a pass writes a timestamp, but {s}", .{m}),
            .end_render_pass, .end_compute_pass, .set_compute_pipeline, .dispatch, .set_immediates, .begin_occlusion_query, .end_occlusion_query => {},
            .set_render_pipeline, .set_viewport, .set_scissor, .set_stencil_reference, .draw, .draw_indexed, .push_debug_group, .pop_debug_group => {},
            .set_bind_group => |g| if (g.group.useProblem()) |m| return m,
        };
    }
    return null;
}

fn bufferProblem(buf: *const Buffer) ?events.Message {
    if (buf.stateProblem()) |m| return .print("a command uses a buffer, but {s}", .{m});
    if (buf.map != .unmapped) return .init("a command uses a buffer that is mapped or has a map pending");
    return null;
}

fn textureProblem(tex: *const Texture) ?events.Message {
    if (tex.stateProblem()) |m| return .print("a command uses a texture, but {s}", .{m});
    return null;
}

/// `wgpuQueueSubmit`. Nothing from the call is submitted when any command buffer is unusable. With no command buffers it still
/// sends the pending writes, which keeps queue order.
pub fn submit(dev: *Device, cbs: []const *CommandBuffer) void {
    var report: ?Report = null;
    var lost: ?events.Entry = null;
    var leftover: std.ArrayList(device_mod.Ref) = .empty;
    const gpa = dev.gpa();
    defer leftover.deinit(gpa);

    // What the GPU has finished is retired first, so an app that never polls does not pile submissions up.
    if (dev.retire()) |entry| dev.instance().deliver(entry, dev.lostMode());
    dev.queue_mutex.lock(); // before the device mutex, which never waits for the queue
    dev.mutex.lock();
    if (dev.refusesWork()) {
        dev.mutex.unlock();
        dev.queue_mutex.unlock();
        return;
    }
    if (submitProblem(dev, cbs)) |m| {
        report = .{ .kind = .validation, .message = m };
    } else if (submitLocked(dev, cbs, &leftover)) |_| {} else |e| {
        switch (e) {
            error.OutOfMemory => report = .{ .kind = .out_of_memory, .message = .init("out of memory") },
            else => dev.loseOnError(dev.hal.callName(.submit), e, &lost),
        }
    }
    if (dev.lost_report) |r| {
        lost = lost orelse r;
        dev.lost_report = null;
    }
    dev.mutex.unlock();
    dev.queue_mutex.unlock();

    for (leftover.items) |r| r.release();
    if (lost) |e| dev.instance().deliver(e, dev.lostMode());
    if (report) |r| dev.fail(r.kind, "wgpuQueueSubmit", "{s}", .{r.message.text()});
}

/// Translates and submits. Returns null on success, else why not. Caller holds the mutex. On a backend failure the command buffers
/// are consumed (the device is lost) and their references go to `leftover`.
fn submitLocked(dev: *Device, cbs: []const *CommandBuffer, leftover: *std.ArrayList(device_mod.Ref)) (device_mod.SubmitError || error{OutOfMemory})!void {
    if (cbs.len == 0) return dev.flushLocked();
    const gpa = dev.gpa();
    var total: usize = 0;
    for (cbs) |cb| total += cb.refs.items.len;
    const node = try dev.newSubmission();
    var node_ours = true; // `Device.submitLocked` takes it over, success or not
    errdefer if (node_ours) dev.dropSubmission(node);
    try leftover.ensureTotalCapacity(gpa, total);
    try dev.pending.refs.ensureUnusedCapacity(gpa, total);
    // The indirect pre-pass's pipeline and scratch, made or grown now, while a failure can still unwind.
    var words: u32 = 0;
    for (cbs) |cb| words = @max(words, indirect.scratchWords(dev, cb.commands));
    dev.prepass.prepare(dev, words, dev.submitted) catch |e| return switch (e) {
        error.OutOfHostMemory, error.OutOfDeviceMemory => error.OutOfMemory,
        else => |other| other,
    };

    // From here on the trackers change, so a failure loses the device instead of unwinding.
    const cmd = try dev.beginCommandsLocked();
    const serial = dev.submitted + 1;
    if (translate.record(dev, cmd, cbs, serial)) translate.hostBarrier(dev, cmd);
    for (cbs) |cb| {
        leftover.appendSliceAssumeCapacity(cb.refs.items);
        cb.refs.clearRetainingCapacity();
        cb.submitted = true;
    }
    node_ours = false;
    try dev.submitLocked(node, cmd, leftover);
    // The command buffers' streams are no longer needed.
    for (cbs) |cb| {
        cb.arena.deinit();
        cb.arena = .init(dev.gpa());
        cb.commands = &.{};
    }
}
