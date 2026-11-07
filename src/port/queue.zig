//! Queue operations: `writeBuffer` through staging and pending writes, and `submit`.
//!
//! `submit` validates every command buffer of the call first (an invalid, already submitted or destroyed-resource one makes it
//! an error that submits nothing from the call), then translates them under the device lock into one Vulkan command buffer and
//! hands it to the queue, together with the pending writes, under the next serial. A Vulkan failure after that point loses the
//! device. Errors and loss reports are delivered after the lock is released.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const translate = @import("translate.zig");
const encoder = @import("encoder.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");

const vc = vk.c;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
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
    if (dev.isLost()) {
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

fn writeLocked(dev: *Device, buf: *Buffer, offset: u64, data: []const u8) (vk.Error || error{OutOfMemory})!void {
    const staging = try dev.createBufferLocked(buffer_mod.vkSize(data.len), vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, .upload);
    errdefer dev.freeBufferLocked(staging, 0);
    @memcpy(staging.allocation.mapped.?[0..data.len], data);
    const cmd = try dev.pendingCommandsLocked();
    try dev.notePendingUseLocked(buf);
    translate.copyFromStaging(dev, cmd, staging.buffer, buf, 0, offset, data.len);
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
        };
    }
    return null;
}

fn bufferProblem(buf: *const Buffer) ?events.Message {
    if (buf.stateProblem()) |m| return .print("a command uses a buffer, but {s}", .{m});
    if (buf.map != .unmapped) return .init("a command uses a buffer that is mapped or has a map pending");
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

    dev.mutex.lock();
    if (dev.isLost()) {
        dev.mutex.unlock();
        return;
    }
    if (submitProblem(dev, cbs)) |m| {
        report = .{ .kind = .validation, .message = m };
    } else if (submitLocked(dev, cbs, &leftover)) |_| {} else |e| {
        switch (e) {
            error.OutOfMemory => report = .{ .kind = .out_of_memory, .message = .init("out of memory") },
            else => dev.loseOnError("vkQueueSubmit2", e, &lost),
        }
    }
    if (dev.lost_report) |r| {
        lost = lost orelse r;
        dev.lost_report = null;
    }
    dev.mutex.unlock();

    for (leftover.items) |r| r.release();
    if (lost) |e| dev.instance().deliver(e, dev.lostMode());
    if (report) |r| dev.fail(r.kind, "wgpuQueueSubmit", "{s}", .{r.message.text()});
}

/// Translates and submits. Returns null on success, else why not. Caller holds the mutex. On a Vulkan failure the command buffers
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
