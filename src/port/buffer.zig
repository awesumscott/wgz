//! Buffers: creation with zero-init and `mappedAtCreation`, mapping and the map state machine, `Destroy` and release.
//!
//! Memory: buffers without map usage go in `DEVICE_LOCAL` memory, `MAP_READ` in `HOST_VISIBLE` (cached preferred), `MAP_WRITE` in
//! `HOST_VISIBLE|HOST_COHERENT`. Host-visible blocks stay mapped, so `GetMappedRange` is a slice of the persistent mapping;
//! non-coherent ranges are invalidated when a read map completes and flushed on unmap. A `mappedAtCreation` buffer whose memory
//! is not host-visible maps a staging allocation instead, and `unmap` records the copy into pending writes.
//!
//! Map states: `unmapped`, `pending` (a `mapAsync` waiting for the GPU, or for its callback to fire) and `mapped`. The buffer owns
//! the callback of a pending map, so whoever takes it (the callback's turn, `unmap`, `Destroy` or the last public release) fires
//! it exactly once; the ready-list entry that may still be queued then finds nothing to do. All of it is guarded by the device
//! mutex, and callbacks fire after it is released.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const alloc = @import("alloc.zig");
const state_mod = @import("state.zig");
const translate = @import("translate.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Device = device_mod.Device;

// ---------------------------------------------------------------- memory

/// Where a buffer's memory should live.
pub const MemoryClass = enum {
    device_local,
    /// `MAP_READ`: the CPU reads what the GPU wrote.
    readback,
    /// `MAP_WRITE` and staging: the CPU writes, the GPU reads.
    upload,

    /// The property flags a memory type must have, and the ones it should have if it can.
    pub fn flags(self: MemoryClass) struct { vc.VkMemoryPropertyFlags, vc.VkMemoryPropertyFlags } {
        const visible = vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT;
        return switch (self) {
            .device_local => .{ 0, vc.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT },
            .readback => .{ visible, vc.VK_MEMORY_PROPERTY_HOST_CACHED_BIT },
            .upload => .{ visible | vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, 0 },
        };
    }
};

/// A Vulkan buffer and the memory it is bound to.
pub const Memory = struct {
    buffer: vc.VkBuffer,
    allocation: alloc.Allocation,
    coherent: bool,
};

/// The memory type among `type_bits` (`VkMemoryRequirements.memoryTypeBits`) that has every `required` flag and, among those, the
/// most `preferred` ones (the lowest index on a tie); null when none has the required flags.
pub fn chooseMemoryType(props: *const vc.VkPhysicalDeviceMemoryProperties, type_bits: u32, required: vc.VkMemoryPropertyFlags, preferred: vc.VkMemoryPropertyFlags) ?u32 {
    var best: ?u32 = null;
    var best_score: u32 = 0;
    for (props.memoryTypes[0..props.memoryTypeCount], 0..) |ty, i| {
        if (type_bits & (@as(u32, 1) << @intCast(i)) == 0) continue;
        if (ty.propertyFlags & required != required) continue;
        const score = @popCount(ty.propertyFlags & preferred);
        if (best == null or score > best_score) {
            best = @intCast(i);
            best_score = score;
        }
    }
    return best;
}

// ---------------------------------------------------------------- usage and validation

const usage_map_read: u64 = c.WGPUBufferUsage_MapRead;
const usage_map_write: u64 = c.WGPUBufferUsage_MapWrite;
const usage_copy_src: u64 = c.WGPUBufferUsage_CopySrc;
const usage_copy_dst: u64 = c.WGPUBufferUsage_CopyDst;
const known_usage: u64 = usage_map_read | usage_map_write | usage_copy_src | usage_copy_dst | c.WGPUBufferUsage_Index |
    c.WGPUBufferUsage_Vertex | c.WGPUBufferUsage_Uniform | c.WGPUBufferUsage_Storage | c.WGPUBufferUsage_Indirect | c.WGPUBufferUsage_QueryResolve;

/// The Vulkan usage of a WebGPU usage. Every buffer can be a transfer destination, for zero-init.
pub fn vkUsage(usage: u64) vc.VkBufferUsageFlags {
    var f: vc.VkBufferUsageFlags = vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    if (usage & usage_copy_src != 0) f |= vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    if (usage & c.WGPUBufferUsage_Index != 0) f |= vc.VK_BUFFER_USAGE_INDEX_BUFFER_BIT;
    if (usage & c.WGPUBufferUsage_Vertex != 0) f |= vc.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT;
    if (usage & c.WGPUBufferUsage_Uniform != 0) f |= vc.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT;
    if (usage & c.WGPUBufferUsage_Storage != 0) f |= vc.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    if (usage & c.WGPUBufferUsage_Indirect != 0) f |= vc.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT;
    return f;
}

/// Where a buffer with `usage` lives.
pub fn classOf(usage: u64) MemoryClass {
    if (usage & usage_map_read != 0) return .readback;
    if (usage & usage_map_write != 0) return .upload;
    return .device_local;
}

/// The size Vulkan is asked for: at least 4 and a multiple of 4, so zero-fill and the copies' alignment always work.
pub fn vkSize(size: u64) u64 {
    return std.mem.alignForward(u64, @max(size, 4), 4);
}

/// Why `usage` and `size` make no buffer (WebGPU's `createBuffer` rules), or null. The message is formatted into `buf`.
pub fn descriptorProblem(buf: []u8, usage: u64, size: u64, mapped_at_creation: bool, max_buffer_size: u64) ?[]const u8 {
    if (usage == 0) return "the usage is empty";
    if (usage & ~known_usage != 0) return std.fmt.bufPrint(buf, "the usage 0x{x} has bits that name no buffer usage", .{usage}) catch "the usage has unknown bits";
    if (usage & usage_map_read != 0 and usage & ~(usage_map_read | usage_copy_dst) != 0) return "MAP_READ can only be combined with COPY_DST";
    if (usage & usage_map_write != 0 and usage & ~(usage_map_write | usage_copy_src) != 0) return "MAP_WRITE can only be combined with COPY_SRC";
    if (mapped_at_creation and size % 4 != 0) return std.fmt.bufPrint(buf, "the size {d} is not a multiple of 4, which mappedAtCreation requires", .{size}) catch "the size is not a multiple of 4";
    if (size > max_buffer_size) return std.fmt.bufPrint(buf, "the size {d} is above the device's maxBufferSize {d}", .{ size, max_buffer_size }) catch "the size is above maxBufferSize";
    return null;
}

/// Why a map of `[offset, offset + size)` in `mode` cannot start on a buffer of `buffer_size` with `usage`, or null.
pub fn mapProblem(buf: []u8, usage: u64, buffer_size: u64, mode: u64, offset: u64, size: u64) ?[]const u8 {
    if (offset > buffer_size or size > buffer_size - offset) return std.fmt.bufPrint(buf, "the range {d}..{d} is not inside the buffer's {d} bytes", .{ offset, offset +| size, buffer_size }) catch "the range is outside the buffer";
    if (!errors.validation) return null;
    if (mode != c.WGPUMapMode_Read and mode != c.WGPUMapMode_Write) return "the mode must be exactly one of Read and Write";
    if (mode == c.WGPUMapMode_Read and usage & usage_map_read == 0) return "Read needs a buffer with the MAP_READ usage";
    if (mode == c.WGPUMapMode_Write and usage & usage_map_write == 0) return "Write needs a buffer with the MAP_WRITE usage";
    if (offset % 8 != 0) return std.fmt.bufPrint(buf, "the offset {d} is not a multiple of 8", .{offset}) catch "the offset is not a multiple of 8";
    if (size % 4 != 0) return std.fmt.bufPrint(buf, "the size {d} is not a multiple of 4", .{size}) catch "the size is not a multiple of 4";
    return null;
}

// ---------------------------------------------------------------- the object

const Sync = enum { flush, invalidate };

/// Flushes or invalidates `[offset, offset + size)` of an allocation in non-coherent memory, rounded out to `nonCoherentAtomSize`
/// (the allocation owns whole atoms, see `Device.createBufferLocked`, so the range never reaches a neighbour).
fn syncAllocation(dev: *Device, a: alloc.Allocation, offset: u64, size: u64, how: Sync) vk.Error!void {
    const atom: u64 = @max(dev.adapter.desc.limits.nonCoherentAtomSize, 1);
    const begin = std.mem.alignBackward(u64, a.offset + offset, atom);
    const end = @min(std.mem.alignForward(u64, a.offset + offset + size, atom), a.block_size);
    const range: vc.VkMappedMemoryRange = .{
        .sType = vc.VK_STRUCTURE_TYPE_MAPPED_MEMORY_RANGE,
        .memory = vk.handleFrom(vc.VkDeviceMemory, a.memory),
        .offset = begin,
        .size = end - begin,
    };
    switch (how) {
        .flush => try vk.call(dev.fns.vkFlushMappedMemoryRanges, .{ dev.handle, 1, &range }),
        .invalidate => try vk.call(dev.fns.vkInvalidateMappedMemoryRanges, .{ dev.handle, 1, &range }),
    }
}

/// How a mapped buffer may be used.
pub const MapMode = enum { read, write };

/// A `mapAsync` that has not resolved.
const Pending = struct {
    /// Tells this request's ready-list entry from an older one for the same buffer.
    token: u64,
    mode: MapMode,
    offset: u64,
    size: u64,
    info: c.WGPUBufferMapCallbackInfo,
    /// The serial that must complete before the map.
    serial: u64,
    /// Whether it left `Device.waiting_maps` for the ready list (the entry then holds the buffer reference).
    queued: bool,
};

/// A buffer mapped to the CPU.
const Mapped = struct {
    mode: MapMode,
    offset: u64,
    size: u64,
    /// Mapped at creation; a staging copy stands in for memory the CPU cannot see.
    staging: ?Memory,
};

const Map = union(enum) {
    unmapped,
    pending: Pending,
    mapped: Mapped,
};

/// A queued map callback, as `Device.queueReadyMaps` hands it to the instance.
pub const QueuedMap = struct { entry: events.Entry, mode: c.WGPUCallbackMode };

/// A buffer.
pub const Buffer = struct {
    object: object.Object,
    /// References through the public handle. The last one's release resolves a pending map as `Aborted`.
    public_refs: std.atomic.Value(u32) = .init(1),
    device: *Device,
    /// Never reused, unlike the address.
    id: u64,
    size: u64,
    usage: u64,

    // Guarded by `device.mutex`.
    vk_buffer: vc.VkBuffer = null,
    allocation: ?alloc.Allocation = null,
    coherent: bool = true,
    tracker: state_mod.BufferState = .{},
    /// The serial of the last submission (or pending write) that uses the buffer.
    last_use_serial: u64 = 0,
    map: Map = .unmapped,

    pub const kind: object.Kind = .buffer;

    /// A buffer for `desc`: valid, or invalid (with the descriptor's size) after reporting why. Only failing to allocate the
    /// struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUBufferDescriptor) Allocator.Error!*Buffer {
        const self = try dev.gpa().create(Buffer);
        self.* = .{ .object = .init(.buffer), .device = dev, .id = dev.instance().nextId(), .size = desc.size, .usage = desc.usage };
        object.retain(dev);
        var text: [256]u8 = undefined;
        var lost: ?events.Entry = null;
        var problem: ?struct { kind: errors.Kind, message: []const u8 } = null;
        if (dev.isLost()) {
            self.object.setState(.invalid);
        } else if (if (errors.validation) descriptorProblem(&text, desc.usage, desc.size, desc.mappedAtCreation != 0, dev.limits.maxBufferSize) else null) |m| {
            problem = .{ .kind = .validation, .message = m };
        } else {
            dev.mutex.lock();
            self.allocateLocked(desc.mappedAtCreation != 0) catch |e| {
                if (e == error.DeviceLost) {
                    dev.loseOnError("creating a buffer", e, &lost);
                } else {
                    problem = .{ .kind = .out_of_memory, .message = std.fmt.bufPrint(&text, "cannot create a buffer of {d} bytes: {t}", .{ desc.size, e }) catch "cannot create the buffer" };
                }
            };
            dev.mutex.unlock();
        }
        if (problem != null or lost != null) self.object.setState(.invalid);
        if (lost) |e| dev.instance().deliver(e, dev.lostMode());
        if (problem) |p| dev.fail(p.kind, "wgpuDeviceCreateBuffer", "{s}", .{p.message});
        return self;
    }

    /// Creates the Vulkan buffer and memory, zero-initialises it and applies `mappedAtCreation`. Caller holds the device mutex;
    /// on failure nothing is left behind.
    fn allocateLocked(self: *Buffer, mapped_at_creation: bool) (vk.Error || error{OutOfMemory})!void {
        const dev = self.device;
        const size = vkSize(self.size);
        const mem = try dev.createBufferLocked(size, vkUsage(self.usage), classOf(self.usage));
        errdefer dev.freeBufferLocked(mem, 0);
        const host_visible = mem.allocation.mapped != null;

        var staging: ?Memory = null;
        if (mapped_at_creation and !host_visible) {
            const s = try dev.createBufferLocked(size, vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT, .upload);
            @memset(s.allocation.mapped.?[0..size], 0);
            staging = s;
        }
        errdefer if (staging) |s| dev.freeBufferLocked(s, 0);

        // The fill is the last fallible step: once recorded, the buffer must live until the pending writes retire.
        if (host_visible) {
            @memset(mem.allocation.mapped.?[0..size], 0);
            // Non-coherent memory keeps the zeros in the CPU's cache until flushed; the first read map invalidates it.
            if (!mem.coherent) try syncAllocation(dev, mem.allocation, 0, size, .flush);
        } else if (staging == null) {
            const cmd = try dev.pendingCommandsLocked();
            try dev.notePendingUseLocked(self);
            dev.fns.vkCmdFillBuffer.?(cmd, mem.buffer, 0, size, 0);
            _ = self.tracker.use(.copy_dst);
        }
        self.vk_buffer = mem.buffer;
        self.allocation = mem.allocation;
        self.coherent = mem.coherent;
        if (mapped_at_creation) self.map = .{ .mapped = .{ .mode = .write, .offset = 0, .size = self.size, .staging = staging } };
    }

    /// Frees the buffer once its last reference is gone: nothing uses it any more, so its Vulkan objects go at the next retire.
    pub fn destroy(self: *Buffer) void {
        const dev = self.device;
        dev.mutex.lock();
        self.releaseResourcesLocked();
        dev.mutex.unlock();
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// Gives the Vulkan buffer and memory (and a staging copy) to the device's deferred frees. Caller holds the mutex.
    fn releaseResourcesLocked(self: *Buffer) void {
        const dev = self.device;
        if (self.map == .mapped) {
            if (self.map.mapped.staging) |s| dev.freeBufferLocked(s, 0);
            self.map = .unmapped;
        }
        if (self.allocation) |a| {
            dev.freeBufferLocked(.{ .buffer = self.vk_buffer, .allocation = a, .coherent = self.coherent }, self.last_use_serial);
            self.vk_buffer = null;
            self.allocation = null;
        }
    }

    /// `wgpuBufferRelease`: drops a public reference. The last one resolves a pending map as `Aborted` before the reference
    /// itself goes, as wgpu-native does.
    pub fn releasePublic(self: *Buffer) void {
        if (self.public_refs.fetchSub(1, .acq_rel) == 1) self.abortPending("the buffer was released");
        object.release(self);
    }

    /// `wgpuBufferDestroy`: the buffer is unusable from now on, its pending map aborts, and its memory is freed once the GPU is done.
    pub fn destroyNow(self: *Buffer) void {
        if (self.object.state() == .invalid) return;
        const dev = self.device;
        dev.mutex.lock();
        const taken = self.takePendingLocked();
        self.object.setState(.destroyed);
        self.releaseResourcesLocked();
        dev.mutex.unlock();
        self.fireAborted(taken, "the buffer was destroyed");
    }

    /// Why a call on this buffer cannot go ahead because of its state, or null. For `.valid` buffers only.
    pub fn stateProblem(self: *const Buffer) ?[]const u8 {
        return switch (self.object.state()) {
            .valid => null,
            .invalid => "the buffer is invalid",
            .destroyed => "the buffer was destroyed",
        };
    }

    // ------------------------------------------------------------ mapping

    /// `wgpuBufferMapAsync`. The callback never fires inside the call, except as `Error`/`Aborted` for a map that cannot start in
    /// `AllowSpontaneous` mode.
    pub fn mapAsync(self: *Buffer, mode: u64, offset: usize, size: usize, cb: c.WGPUBufferMapCallbackInfo) c.WGPUFuture {
        const dev = self.device;
        const inst = dev.instance();
        const future = inst.futures.make();
        var text: [256]u8 = undefined;
        const whole = size == std.math.maxInt(usize);

        const queue_held = dev.lockForFlush(); // starting a map submits the pending writes
        var message: ?[]const u8 = null;
        var status: c.WGPUMapAsyncStatus = c.WGPUMapAsyncStatus_Error;
        var kind_: errors.Kind = .validation;
        var queued: ?QueuedMap = null;
        var lost: ?events.Entry = null;
        if (dev.isLost() or dev.closed.load(.acquire)) {
            message = if (dev.isLost()) "the device is lost" else "the device was released";
            status = c.WGPUMapAsyncStatus_Aborted;
        } else if (self.stateProblem()) |m| {
            message = m;
        } else if (self.map != .unmapped) {
            message = "the buffer is already mapped or has a map pending";
        } else {
            const buf_size = self.size;
            const len: u64 = if (whole) (if (offset <= buf_size) buf_size - offset else 0) else size;
            message = mapProblem(&text, self.usage, buf_size, mode, offset, len);
            if (message == null) {
                if (self.beginMapLocked(if (mode == c.WGPUMapMode_Read) .read else .write, offset, len, cb, &lost)) |q| {
                    queued = q;
                } else |e| {
                    message = std.fmt.bufPrint(&text, "cannot start the map: {t}", .{e}) catch "cannot start the map";
                    kind_ = .out_of_memory;
                }
            }
        }
        // `message` may point into `text`, which outlives the unlock below.
        dev.unlockForFlush(queue_held);

        if (lost) |e| inst.deliver(e, dev.lostMode());
        if (message) |m| {
            if (status == c.WGPUMapAsyncStatus_Error) dev.fail(kind_, "wgpuBufferMapAsync", "{s}", .{m});
            inst.deliver(.{ .tag = dev.id, .message = .init(m), .payload = .{ .map_done = .{ .info = cb, .status = status } } }, cb.mode);
        } else if (queued) |q| {
            inst.deliver(q.entry, q.mode);
        }
        return future;
    }

    /// Starts a map: submits pending writes (they may be what the map waits for), takes the buffer's state and queues the map
    /// behind its serial, or as ready at once. Returns the ready entry if the serial is already done. Caller holds the mutex.
    fn beginMapLocked(self: *Buffer, mode: MapMode, offset: u64, size: u64, cb: c.WGPUBufferMapCallbackInfo, lost: *?events.Entry) error{OutOfMemory}!?QueuedMap {
        const dev = self.device;
        try dev.flushLocked();
        if (dev.lost_report) |r| {
            lost.* = r;
            dev.lost_report = null;
        }
        const serial = self.last_use_serial;
        const ready = serial <= dev.completed;
        if (!ready) try dev.waiting_maps.ensureUnusedCapacity(dev.gpa(), 1);
        self.map = .{ .pending = .{
            .token = dev.instance().nextId(),
            .mode = mode,
            .offset = offset,
            .size = size,
            .info = cb,
            .serial = serial,
            .queued = false,
        } };
        object.retain(self); // the map reference: held until the map resolves, then by the entry
        if (!ready) {
            dev.waiting_maps.appendAssumeCapacity(self);
            return null;
        }
        return self.queueMapLocked();
    }

    /// Turns the pending map into a ready-list entry, which takes over the map's buffer reference. Caller holds the mutex.
    pub fn queueMapLocked(self: *Buffer) QueuedMap {
        const p = &self.map.pending;
        p.queued = true;
        return .{
            .mode = p.info.mode,
            .entry = .{ .tag = self.device.id, .payload = .{ .map = .{ .ctx = self, .run = mapRun, .token = p.token } } },
        };
    }

    /// The ready-list entry's turn (or its cancellation): resolves the pending map it was made for, if that is still pending, and
    /// fires the callback. Drops the reference the entry held.
    fn mapRun(ctx: *anyopaque, token: u64, outcome: events.MapOutcome) void {
        const self: *Buffer = @ptrCast(@alignCast(ctx));
        defer object.release(self);
        const dev = self.device;
        var message: events.Message = .{};
        var status: c.WGPUMapAsyncStatus = c.WGPUMapAsyncStatus_Success;
        dev.mutex.lock();
        const p = switch (self.map) {
            .pending => |p| p,
            else => return dev.mutex.unlock(),
        };
        if (p.token != token) return dev.mutex.unlock();
        self.map = .unmapped;
        switch (outcome) {
            .ready => if (dev.isLost()) {
                status = c.WGPUMapAsyncStatus_Aborted;
                message = .init("the device is lost");
            } else if (self.finishMapLocked(p)) {
                status = c.WGPUMapAsyncStatus_Success;
            } else |e| {
                status = c.WGPUMapAsyncStatus_Error;
                message = .print("cannot invalidate the mapped range: {t}", .{e});
            },
            .cancelled => {
                status = c.WGPUMapAsyncStatus_CallbackCancelled;
                message = .init("the instance was released");
            },
            .oom => {
                status = c.WGPUMapAsyncStatus_Error;
                message = .init("out of memory");
            },
        }
        dev.mutex.unlock();
        if (p.info.callback) |cb| cb(status, message.view(), p.info.userdata1, p.info.userdata2);
    }

    /// The GPU is done with the buffer: it becomes mapped, its range invalidated if the memory is not coherent.
    fn finishMapLocked(self: *Buffer, p: Pending) vk.Error!void {
        if (p.mode == .read and !self.coherent) try self.syncRange(p.offset, p.size, .invalidate);
        self.map = .{ .mapped = .{ .mode = p.mode, .offset = p.offset, .size = p.size, .staging = null } };
    }

    /// Flushes or invalidates `[offset, offset + size)` of the buffer's non-coherent memory.
    fn syncRange(self: *Buffer, offset: u64, size: u64, how: Sync) vk.Error!void {
        return syncAllocation(self.device, self.allocation.?, offset, size, how);
    }

    /// A pending map taken out of its buffer, to be resolved with no lock held.
    const Taken = struct { info: c.WGPUBufferMapCallbackInfo, queued: bool };

    /// Takes the pending map, if any, leaving the buffer unmapped; it stops being waited for. Caller holds the mutex, and
    /// changes the buffer's state in the same critical section so that no map can start in between.
    fn takePendingLocked(self: *Buffer) ?Taken {
        const p = switch (self.map) {
            .pending => |p| p,
            else => return null,
        };
        self.map = .unmapped;
        if (!p.queued) {
            const i = std.mem.indexOfScalar(*Buffer, self.device.waiting_maps.items, self).?;
            _ = self.device.waiting_maps.orderedRemove(i);
        }
        return .{ .info = p.info, .queued = p.queued };
    }

    /// Fires the callback of a map taken by `takePendingLocked` as `Aborted`, with no lock held, and drops the map's reference.
    fn fireAborted(self: *Buffer, t: ?Taken, why: []const u8) void {
        const taken = t orelse return;
        if (taken.info.callback) |cb| {
            const message: events.Message = .init(why);
            cb(c.WGPUMapAsyncStatus_Aborted, message.view(), taken.info.userdata1, taken.info.userdata2);
        }
        // A queued entry holds its own reference and drops it when it finds the map gone.
        if (!taken.queued) object.release(self);
    }

    /// Resolves a pending map as `Aborted` (nothing if there is none). Fires its callback with no lock held.
    fn abortPending(self: *Buffer, why: []const u8) void {
        self.device.mutex.lock();
        const taken = self.takePendingLocked();
        self.device.mutex.unlock();
        self.fireAborted(taken, why);
    }

    /// `wgpuBufferUnmap`: ends a mapping, aborts a pending map, and for a buffer mapped at creation in memory the CPU cannot see
    /// uploads the staging copy.
    pub fn unmap(self: *Buffer) void {
        const dev = self.device;
        var lost: ?events.Entry = null;
        var problem: ?[]const u8 = null;
        var text: [128]u8 = undefined;
        dev.mutex.lock();
        if (self.stateProblem()) |m| {
            problem = if (self.object.state() == .invalid) m else null;
        } else if (self.map == .mapped) {
            const m = self.map.mapped;
            self.map = .unmapped;
            if (m.staging) |s| {
                if (dev.closed.load(.acquire)) {
                    dev.freeBufferLocked(s, 0); // nothing could send the copy; the buffer is going nowhere either
                } else self.uploadStagingLocked(s, &lost) catch |e| {
                    problem = std.fmt.bufPrint(&text, "cannot upload the initial contents: {t}", .{e}) catch "cannot upload the initial contents";
                };
            } else if (m.mode == .write and !self.coherent) {
                self.syncRange(m.offset, m.size, .flush) catch |e| {
                    problem = std.fmt.bufPrint(&text, "cannot flush the mapped range: {t}", .{e}) catch "cannot flush the mapped range";
                };
            }
        }
        const taken = self.takePendingLocked();
        dev.mutex.unlock();
        if (lost) |e| dev.instance().deliver(e, dev.lostMode());
        if (problem) |m| dev.fail(.validation, "wgpuBufferUnmap", "{s}", .{m});
        self.fireAborted(taken, "the buffer was unmapped");
    }

    /// Records the copy of the staging buffer of a buffer mapped at creation into pending writes, and frees the staging memory
    /// when that submission completes. Caller holds the mutex.
    fn uploadStagingLocked(self: *Buffer, staging: Memory, lost: *?events.Entry) (vk.Error || error{OutOfMemory})!void {
        const dev = self.device;
        errdefer dev.freeBufferLocked(staging, 0);
        const cmd = dev.pendingCommandsLocked() catch |e| {
            if (e == error.DeviceLost) dev.loseOnError("recording the upload", e, lost);
            return e;
        };
        try dev.notePendingUseLocked(self);
        translate.copyFromStaging(dev, cmd, staging.buffer, self, 0, 0, vkSize(self.size));
        dev.freeBufferLocked(staging, dev.submitted + 1);
    }

    /// `wgpuBufferGetMappedRange` / `GetConstMappedRange`: a pointer into the mapping, or null when the buffer is not mapped or
    /// the range is not inside the mapped one. `writable` asks for the mutable one, which a read mapping refuses.
    pub fn mappedRange(self: *Buffer, offset: usize, size: usize, writable: bool) ?[*]u8 {
        const dev = self.device;
        dev.mutex.lock();
        defer dev.mutex.unlock();
        const m = switch (self.map) {
            .mapped => |m| m,
            else => return null,
        };
        if (writable and m.mode == .read) return null;
        const end = m.offset + m.size;
        if (offset < m.offset or offset > end) return null;
        const len: u64 = if (size == std.math.maxInt(usize)) end - offset else size;
        if (len > end - offset) return null;
        if (errors.validation and (offset % 8 != 0 or len % 4 != 0)) return null;
        const base = (if (m.staging) |s| s.allocation.mapped else self.allocation.?.mapped).?;
        return base + offset;
    }
};
