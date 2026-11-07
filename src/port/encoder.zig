//! Command encoders and command buffers. An encoder records into a CPU command stream, validating each command as it goes; it
//! keeps its first error and ignores later commands, and `finish` reports that error and returns an invalid command buffer
//! (`docs/design/vulkan-backend.md`, "Validation and errors"). The stream is translated to Vulkan when the buffer is submitted.
const std = @import("std");
const c = @import("c");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const Ref = device_mod.Ref;

/// One recorded command.
pub const Command = union(enum) {
    copy_buffer: struct { src: *Buffer, src_offset: u64, dst: *Buffer, dst_offset: u64, size: u64 },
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

    /// Whether the encoder takes commands: a finished one reports the misuse now, a failed one swallows them.
    fn accepts(self: *CommandEncoder, comptime op: []const u8) bool {
        if (self.finished) {
            self.device.fail(.validation, op, "the encoder was already finished", .{});
            return false;
        }
        return self.failure == null;
    }

    /// `wgpuCommandEncoderCopyBufferToBuffer`.
    pub fn copyBufferToBuffer(self: *CommandEncoder, src: *Buffer, src_offset: u64, dst: *Buffer, dst_offset: u64, size: u64) void {
        if (!self.accepts("wgpuCommandEncoderCopyBufferToBuffer")) return;
        if (copyProblem(src, src_offset, dst, dst_offset, size)) |m| return self.stop(.validation, m);
        if (size == 0) return; // valid, and Vulkan has nothing to do
        const gpa = self.device.gpa();
        self.refs.ensureUnusedCapacity(gpa, 2) catch return self.stop(.out_of_memory, .init("out of memory"));
        self.commands.append(self.arena.allocator(), .{ .copy_buffer = .{ .src = src, .src_offset = src_offset, .dst = dst, .dst_offset = dst_offset, .size = size } }) catch
            return self.stop(.out_of_memory, .init("out of memory"));
        object.retain(src);
        object.retain(dst);
        self.refs.appendAssumeCapacity(.{ .buffer = src });
        self.refs.appendAssumeCapacity(.{ .buffer = dst });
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
