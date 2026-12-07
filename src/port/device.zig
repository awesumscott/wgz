//! The device: `VkDevice`, its one queue, the timeline semaphore that numbers submissions, the memory sub-allocator, pending
//! writes, loss, `retire` and `poll`. The queue is a field of the device (`GetQueue` adds a public reference and `QueueRelease`
//! drops one).
//!
//! Locking: the device mutex guards the serials, the submissions, pending writes, the deferred frees, the allocator and the
//! state of every buffer. Callbacks fire with no lock held, GPU waits happen with no lock held (`poll` reads its target under the
//! lock, waits, then retires under the lock again), and references to objects are dropped with no lock held, because the last
//! one destroys the object, which takes the lock. The device mutex is never held while taking the instance mutex. The queue mutex
//! guards the `VkQueue`: whatever submits takes it before the device mutex (`lockForFlush`, or both at once as `Queue.submit` and
//! the present do) and holds it across `vkQueueSubmit2`; a present or the idle wait of a swapchain's destruction takes it alone.
//! The device mutex is never held while waiting for the queue, so a present that blocks in the driver stalls only the threads that
//! want the queue. The exception is a submit that fails with `DEVICE_LOST`, which waits for the queue to idle before the loss frees
//! what earlier submissions use.
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const alloc = @import("alloc.zig");
const adapter_mod = @import("adapter.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const translate = @import("translate.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");
const render_pipeline_mod = @import("render_pipeline.zig");
const surface_mod = @import("surface.zig");
const query_mod = @import("query.zig");
const Instance = @import("instance.zig").Instance;

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Adapter = adapter_mod.Adapter;
const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;
const TextureView = texture_mod.TextureView;
const BindGroup = bind_group_mod.BindGroup;
const ComputePipeline = pipeline_mod.ComputePipeline;
const RenderPipeline = render_pipeline_mod.RenderPipeline;
const QuerySet = query_mod.QuerySet;

/// How long `poll(true)` waits for a submission before it calls the device hung and lost, in milliseconds.
pub const default_hang_timeout_ms: u32 = 10_000;

/// What can fail while making a device.
pub const CreateError = vk.Error || Allocator.Error || error{MissingFunction};

/// What can go wrong submitting work: Vulkan failing. (The host memory it needs is reserved by the caller beforehand.)
pub const SubmitError = vk.Error;

/// An object a submission or pending write keeps alive until the GPU is done with it.
pub const Ref = union(enum) {
    buffer: *Buffer,
    texture: *Texture,
    view: *TextureView,
    bind_group: *BindGroup,
    compute_pipeline: *ComputePipeline,
    render_pipeline: *RenderPipeline,
    query_set: *QuerySet,

    /// Drops the reference. Never call with the device mutex held.
    pub fn release(self: Ref) void {
        switch (self) {
            .buffer => |b| object.release(b),
            .texture => |t| object.release(t),
            .view => |v| object.release(v),
            .bind_group => |g| object.release(g),
            .compute_pipeline => |p| object.release(p),
            .render_pipeline => |p| object.release(p),
            .query_set => |q| object.release(q),
        }
    }
};

/// A buffer, image or staging copy that is not free to destroy until `serial` has completed.
const Deferred = struct {
    serial: u64,
    resource: union(enum) { buffer: vc.VkBuffer, image: vc.VkImage, query_pool: vc.VkQueryPool },
    allocation: ?alloc.Allocation,
};

/// Work handed to the queue under one serial.
const Submission = struct {
    next: ?*Submission = null,
    serial: u64,
    /// The command buffers to recycle once it completes.
    cmds: [2]vc.VkCommandBuffer = .{ null, null },
    cmd_count: u8 = 0,
    /// Released (outside the lock) once it completes.
    refs: std.ArrayList(Ref) = .empty,
};

/// The `writeBuffer`/zero-init/mapped-at-creation copies not yet submitted. Their command buffer goes out first in the next
/// submission.
const PendingWrites = struct {
    cmd: vc.VkCommandBuffer = null,
    refs: std.ArrayList(Ref) = .empty,
    /// Whether a buffer the CPU may map to read is written, so the buffer ends with a host barrier.
    host_barrier: bool = false,
};

/// The device's queue. It is embedded in the device and has no reference count of its own.
pub const Queue = struct {
    object: object.Object,

    pub const kind: object.Kind = .queue;

    /// The device this queue belongs to.
    pub fn device(self: *Queue) *Device {
        return @alignCast(@fieldParentPtr("queue", self));
    }

    /// Nanoseconds per timestamp tick.
    pub fn timestampPeriod(self: *Queue) f32 {
        return self.device().adapter.desc.limits.timestampPeriod;
    }
};

/// A logical device.
pub const Device = struct {
    object: object.Object,
    /// References through public handles (the one `requestDevice` hands out, and each `GetQueue`). Every other reference is an
    /// internal one, in `object.refs` only. The last public release finishes the GPU's work so that the references its
    /// submissions hold on buffers (which hold the device) are dropped.
    public_refs: std.atomic.Value(u32) = .init(1),
    /// Tags this device's callbacks; unlike the address it is never reused.
    id: u64,
    adapter: *Adapter,
    handle: vc.VkDevice,
    fns: vk.DeviceFns,
    vk_queue: vc.VkQueue,
    queue: Queue,
    /// Guards `vk_queue`. Whoever submits takes it before `mutex` and keeps it across the submit; presenting and the idle wait before
    /// a swapchain is destroyed take it alone. Nothing waits for it while holding `mutex`, so a present that blocks in the driver
    /// does not hold up threads that only need the device.
    queue_mutex: object.Mutex = .{},
    /// Guards everything below that is not set once at creation.
    mutex: object.Mutex = .{},
    /// Counts submissions: `submitted` is the last serial handed to the queue, `completed` the last the GPU reached.
    timeline: vc.VkSemaphore,
    submitted: u64 = 0,
    completed: u64 = 0,
    hang_timeout_ms: u32 = default_hang_timeout_ms,
    /// The serial of the submission `fault.hangAfterSubmit` hangs (tests only): until the device is lost, its timeline reads below it.
    hung_at: std.atomic.Value(u64) = .init(std.math.maxInt(u64)),
    features: adapter_mod.FeatureSet,
    limits: adapter_mod.Limits,
    sink: errors.Sink,
    lost_info: c.WGPUDeviceLostCallbackInfo,
    /// Set once, by the first loss; later losses report nothing.
    lost: std.atomic.Value(bool) = .init(false),
    /// Set when the last public reference is gone. Nothing may start GPU work after that (nobody could retire it, and its
    /// references would keep the device alive for ever): `mapAsync` is aborted and a mapped-at-creation upload is dropped.
    closed: std.atomic.Value(bool) = .init(false),
    /// Set when the GPU itself is gone (`VK_ERROR_DEVICE_LOST`), so nothing it was using needs to outlive the loss. A device that
    /// is only declared lost because a submission did not complete in time is not dead: the GPU may still be running, and
    /// what it uses is freed when it says it is done (or when the device is destroyed, after it has drained).
    gpu_dead: std.atomic.Value(bool) = .init(false),

    cmd_pool: vc.VkCommandPool = null,
    /// Command buffers made from the pool, and the ones free for reuse (its capacity is kept at `cmd_total`).
    cmd_total: usize = 0,
    free_cmds: std.ArrayList(vc.VkCommandBuffer) = .empty,
    memory: alloc.Allocator = undefined,
    pending: PendingWrites = .{},
    /// Submissions in serial order, oldest first.
    sub_head: ?*Submission = null,
    sub_tail: ?*Submission = null,
    deferred: std.ArrayList(Deferred) = .empty,
    /// Vulkan buffers made by `createBufferLocked` and not yet destroyed; `deferred` has room for all of them.
    resources: usize = 0,
    /// Buffers whose `mapAsync` waits for a serial that has not completed yet.
    waiting_maps: std.ArrayList(*Buffer) = .empty,
    /// A loss found where nothing could deliver it, for the next `retire` to return.
    lost_report: ?events.Entry = null,
    /// The acquire semaphores the commands recorded since the last submission wait for: the slots, and the wait infos made from them
    /// (same length).
    waits: std.ArrayList(*surface_mod.Slot) = .empty,
    wait_infos: std.ArrayList(vc.VkSemaphoreSubmitInfo) = .empty,
    /// A wait could not be noted (out of memory while recording, where nothing can unwind): the next submission fails.
    waits_failed: bool = false,
    /// The descriptor pools bind groups take their sets from.
    pools: bind_group_mod.Pools = .{},

    pub const kind: object.Kind = .device;

    /// The instance this device was made under.
    pub fn instance(self: *const Device) *Instance {
        return self.adapter.instance;
    }

    /// The allocator for this device and everything under it.
    pub fn gpa(self: *const Device) Allocator {
        return self.instance().allocator();
    }

    /// Creates a device on `adapter` with the already validated `features` and `limits`. Takes a reference to the adapter.
    pub fn create(adapter: *Adapter, desc: *const c.WGPUDeviceDescriptor, features: adapter_mod.FeatureSet, limits: adapter_mod.Limits) CreateError!*Device {
        const inst = adapter.instance;
        const live = inst.live();
        const allocator = inst.allocator();
        const self = try allocator.create(Device);
        errdefer allocator.destroy(self);

        const handle = try createVkDevice(live, adapter);
        const getter: vk.DeviceGetter = .{ .gdpa = live.fns.vkGetDeviceProcAddr.? };
        var missing: []const u8 = "";
        const fns = vk.DeviceDispatch.load(handle, getter, &missing) catch |e| {
            if (getter.get(handle, "vkDestroyDevice")) |f| {
                const destroy_device: vc.PFN_vkDestroyDevice = @ptrCast(f);
                destroy_device.?(handle, null);
            }
            return e;
        };
        errdefer fns.vkDestroyDevice.?(handle, null);

        var queue: vc.VkQueue = null;
        fns.vkGetDeviceQueue.?(handle, adapter.desc.queue_family.?, 0, &queue);
        const timeline = try createTimeline(&fns, handle);
        errdefer fns.vkDestroySemaphore.?(handle, timeline, null);
        const pool_info: vc.VkCommandPoolCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
            .flags = vc.VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
            .queueFamilyIndex = adapter.desc.queue_family.?,
        };
        var cmd_pool: vc.VkCommandPool = null;
        try vk.call(fns.vkCreateCommandPool, .{ handle, &pool_info, null, &cmd_pool });
        errdefer fns.vkDestroyCommandPool.?(handle, cmd_pool, null);

        const mem = &adapter.desc.memory;
        var heap_sizes: [vc.VK_MAX_MEMORY_TYPES]u64 = undefined;
        for (mem.memoryTypes[0..mem.memoryTypeCount], heap_sizes[0..mem.memoryTypeCount]) |ty, *size| size.* = mem.memoryHeaps[ty.heapIndex].size;

        self.* = .{
            .object = .init(.device),
            .id = inst.nextId(),
            .adapter = adapter,
            .handle = handle,
            .fns = fns,
            .vk_queue = queue,
            .queue = .{ .object = .init(.queue) },
            .timeline = timeline,
            .features = features,
            .limits = limits,
            .sink = .{ .info = desc.uncapturedErrorCallbackInfo },
            .lost_info = desc.deviceLostCallbackInfo,
            .cmd_pool = cmd_pool,
        };
        self.memory = try alloc.Allocator.init(allocator, self.memoryBackend(), heap_sizes[0..mem.memoryTypeCount]);
        errdefer self.memory.deinit();
        try inst.registerDevice(self);
        object.retain(adapter);
        return self;
    }

    /// Frees the device once its last reference is gone: waits for the GPU, reports `Destroyed` to a loss callback that has not
    /// fired, and drops the adapter reference. By now no buffer references it, so no submission holds a reference either.
    pub fn destroy(self: *Device) void {
        const inst = self.instance();
        const adapter = self.adapter;
        inst.unregisterDevice(self);
        inst.forgetDevice(self.id);
        const was_lost = self.lost.load(.acquire);
        vk.call(self.fns.vkDeviceWaitIdle, .{self.handle}) catch {}; // returns at once on a device that is really lost
        const allocator = self.gpa();
        std.debug.assert(self.pending.refs.items.len == 0 and self.waiting_maps.items.len == 0);
        self.pending.refs.deinit(allocator);
        std.debug.assert(self.sub_head == null); // every submission holds references that keep the device alive
        for (self.deferred.items) |d| self.freeNow(d);
        self.deferred.deinit(allocator);
        self.waiting_maps.deinit(allocator);
        self.waits.deinit(allocator);
        self.wait_infos.deinit(allocator);
        self.free_cmds.deinit(allocator);
        self.memory.deinit();
        self.pools.deinit(self);
        self.fns.vkDestroyCommandPool.?(self.handle, self.cmd_pool, null);
        self.fns.vkDestroySemaphore.?(self.handle, self.timeline, null);
        self.fns.vkDestroyDevice.?(self.handle, null);
        if (!was_lost and self.lost_info.callback != null) {
            inst.deliver(.{
                .tag = self.id,
                .message = .init("the device was destroyed"),
                .payload = .{ .lost = .{ .info = self.lost_info, .reason = c.WGPUDeviceLostReason_Destroyed } },
            }, self.lostMode());
        }
        self.queue.object.poison();
        self.object.poison();
        allocator.destroy(self);
        object.release(adapter);
    }

    /// Adds a public reference (`GetQueue`).
    pub fn retainPublic(self: *Device) void {
        _ = self.public_refs.fetchAdd(1, .monotonic);
        object.retain(self);
    }

    /// Drops a public reference. The last one waits for the GPU and retires everything, which drops the references submissions
    /// hold (otherwise a device whose handles are all released but whose work never retires would live forever).
    pub fn releasePublic(self: *Device) void {
        if (self.public_refs.fetchSub(1, .acq_rel) == 1) self.quiesce();
        object.release(self);
    }

    /// Submits pending writes, waits for the GPU to finish (for at most the hang timeout) and retires.
    fn quiesce(self: *Device) void {
        var lost: ?events.Entry = null;
        var dropped: std.ArrayList(Ref) = .empty;
        const queue_held = self.lockForFlush();
        self.closed.store(true, .release);
        // Without room to submit them the pending writes are dropped: nothing will use the device after this.
        self.flushLocked() catch {
            dropped = self.dropPendingLocked();
        };
        const target: u64 = if (!self.gpu_dead.load(.acquire) and self.submitted > self.completed) self.submitted else 0;
        self.unlockForFlush(queue_held);
        for (dropped.items) |r| r.release();
        dropped.deinit(self.gpa());
        if (target != 0) lost = self.waitFor(target);
        if (self.retire()) |e| lost = lost orelse e;
        if (lost) |e| self.instance().deliver(e, self.lostMode());
    }

    /// How the loss callback fires. A callback with the zero mode `WGPU_DEVICE_LOST_CALLBACK_INFO_INIT` leaves is pumped like
    /// `AllowProcessEvents`; with no callback nothing is ever delivered, so the mode is not looked at.
    pub fn lostMode(self: *const Device) c.WGPUCallbackMode {
        return if (self.lost_info.mode == 0) c.WGPUCallbackMode_AllowProcessEvents else self.lost_info.mode;
    }

    /// Whether the device has been lost.
    pub fn isLost(self: *const Device) bool {
        return self.lost.load(.acquire);
    }

    /// Reports an uncaptured error from the call `op`, synchronously (nothing once the device is lost).
    pub fn fail(self: *Device, kind_: errors.Kind, comptime op: []const u8, comptime fmt: []const u8, args: anytype) void {
        self.sink.fail(object.handleOf(c.WGPUDevice, self), kind_, op, fmt, args);
    }

    /// Reports that creating the Vulkan object `what` for the call `op` failed with `e`: a lost GPU loses the device, anything else is
    /// an out-of-memory error of the call. Caller holds no lock; the object it was making is then invalid.
    pub fn failCreation(self: *Device, comptime op: []const u8, comptime what: []const u8, e: anyerror) void {
        if (e == error.DeviceLost) {
            var lost: ?events.Entry = null;
            self.mutex.lock();
            self.loseOnError("creating a " ++ what, e, &lost);
            self.mutex.unlock();
            if (lost) |entry| self.instance().deliver(entry, self.lostMode());
            return;
        }
        self.fail(.out_of_memory, op, "cannot create the " ++ what ++ ": {t}", .{e});
    }

    // ------------------------------------------------------------ loss

    /// Marks the device lost, once, and returns the report for the loss callback if one was given. The caller delivers it after
    /// releasing the device mutex (which it holds here).
    pub fn loseLocked(self: *Device, reason: c.WGPUDeviceLostReason, message: events.Message) ?events.Entry {
        if (self.lost.swap(true, .acq_rel)) return null;
        self.sink.lost.store(true, .release);
        if (self.lost_info.callback == null) return null;
        return .{ .tag = self.id, .message = message, .payload = .{ .lost = .{ .info = self.lost_info, .reason = reason, .device = object.handleOf(c.WGPUDevice, self) } } };
    }

    /// Loses the device because the Vulkan call `what` failed with `e`. Caller holds the mutex; the report (if any) goes in `out`.
    pub fn loseOnError(self: *Device, comptime what: []const u8, e: anyerror, out: *?events.Entry) void {
        if (e == error.DeviceLost) self.gpu_dead.store(true, .release);
        if (self.loseLocked(c.WGPUDeviceLostReason_Unknown, .print("the device was lost: " ++ what ++ " failed with {t}", .{e}))) |entry| {
            if (out.* == null) out.* = entry;
        }
    }

    // ------------------------------------------------------------ memory

    /// Vulkan's memory categories (`alloc.Category`): buffers, and optimal-tiling images, kept apart so that
    /// `bufferImageGranularity` never applies.
    const memory_linear: alloc.Category = 0;
    const memory_optimal: alloc.Category = 1;

    fn memoryBackend(self: *Device) alloc.Backend {
        return .{ .ctx = self, .allocate = backendAllocate, .free = backendFree };
    }

    fn backendAllocate(ctx: *anyopaque, memory_type: u32, size: u64, dedicated_for: u64, category: alloc.Category) vk.Error!alloc.Memory {
        const self: *Device = @ptrCast(@alignCast(ctx));
        const dedicated: vc.VkMemoryDedicatedAllocateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
            .buffer = if (category == memory_linear) vk.handleFrom(vc.VkBuffer, dedicated_for) else null,
            .image = if (category == memory_optimal) vk.handleFrom(vc.VkImage, dedicated_for) else null,
        };
        const info: vc.VkMemoryAllocateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .pNext = if (dedicated_for != 0) &dedicated else null,
            .allocationSize = size,
            .memoryTypeIndex = memory_type,
        };
        var memory: vc.VkDeviceMemory = null;
        try vk.call(self.fns.vkAllocateMemory, .{ self.handle, &info, null, &memory });
        const flags = self.adapter.desc.memory.memoryTypes[memory_type].propertyFlags;
        if (flags & vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT == 0) return .{ .handle = vk.handleBits(memory) };
        var mapped: ?*anyopaque = null;
        vk.call(self.fns.vkMapMemory, .{ self.handle, memory, 0, vc.VK_WHOLE_SIZE, 0, &mapped }) catch |e| {
            self.fns.vkFreeMemory.?(self.handle, memory, null);
            return e;
        };
        return .{ .handle = vk.handleBits(memory), .mapped = @ptrCast(mapped) };
    }

    fn backendFree(ctx: *anyopaque, memory: alloc.Memory) void {
        const self: *Device = @ptrCast(@alignCast(ctx));
        self.fns.vkFreeMemory.?(self.handle, vk.handleFrom(vc.VkDeviceMemory, memory.handle), null);
    }

    /// A buffer of `size` bytes with `usage`, bound to memory of the given class. Caller holds the mutex.
    pub fn createBufferLocked(self: *Device, size: u64, usage: vc.VkBufferUsageFlags, class: buffer_mod.MemoryClass) vk.Error!buffer_mod.Memory {
        // Every buffer made may end up in the deferred list; make room now so that freeing one can never fail.
        self.deferred.ensureTotalCapacity(self.gpa(), self.resources + 1) catch return error.OutOfHostMemory;
        const info: vc.VkBufferCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
            .size = size,
            .usage = usage,
            .sharingMode = vc.VK_SHARING_MODE_EXCLUSIVE,
        };
        var buf: vc.VkBuffer = null;
        try vk.call(self.fns.vkCreateBuffer, .{ self.handle, &info, null, &buf });
        errdefer self.fns.vkDestroyBuffer.?(self.handle, buf, null);

        var dedicated: vc.VkMemoryDedicatedRequirements = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS };
        var req: vc.VkMemoryRequirements2 = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2, .pNext = &dedicated };
        const req_info: vc.VkBufferMemoryRequirementsInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_BUFFER_MEMORY_REQUIREMENTS_INFO_2, .buffer = buf };
        self.fns.vkGetBufferMemoryRequirements2.?(self.handle, &req_info, &req);
        const required, const preferred = class.flags();
        const memory_type = buffer_mod.chooseMemoryType(&self.adapter.desc.memory, req.memoryRequirements.memoryTypeBits, required, preferred) orelse return error.OutOfDeviceMemory;
        const flags = self.adapter.desc.memory.memoryTypes[memory_type].propertyFlags;
        var need = req.memoryRequirements.size;
        var alignment = req.memoryRequirements.alignment;
        if (flags & vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT != 0 and flags & vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT == 0) {
            // Flushes and invalidates cover whole atoms; this buffer's atoms must be its own.
            const atom: u64 = @max(self.adapter.desc.limits.nonCoherentAtomSize, 1);
            alignment = @max(alignment, atom);
            need = std.mem.alignForward(u64, need, atom);
        }
        const allocation = try self.memory.alloc(.{
            .size = need,
            .alignment = alignment,
            .memory_type = memory_type,
            .category = memory_linear,
            .prefers_dedicated = dedicated.prefersDedicatedAllocation != 0 or dedicated.requiresDedicatedAllocation != 0,
            .resource = vk.handleBits(buf),
        });
        errdefer self.memory.free(allocation);
        const bind: vc.VkBindBufferMemoryInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_BIND_BUFFER_MEMORY_INFO,
            .buffer = buf,
            .memory = vk.handleFrom(vc.VkDeviceMemory, allocation.memory),
            .memoryOffset = allocation.offset,
        };
        try vk.call(self.fns.vkBindBufferMemory2, .{ self.handle, 1, &bind });
        self.resources += 1;
        return .{
            .buffer = buf,
            .allocation = allocation,
            .coherent = flags & vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT != 0,
        };
    }

    /// An image for `info` bound to device-local memory. Caller holds the mutex.
    pub fn createImageLocked(self: *Device, info: *const vc.VkImageCreateInfo) vk.Error!texture_mod.ImageMemory {
        // Like buffers: make room now so that freeing the image can never fail.
        self.deferred.ensureTotalCapacity(self.gpa(), self.resources + 1) catch return error.OutOfHostMemory;
        var image: vc.VkImage = null;
        try vk.call(self.fns.vkCreateImage, .{ self.handle, info, null, &image });
        errdefer self.fns.vkDestroyImage.?(self.handle, image, null);

        var dedicated: vc.VkMemoryDedicatedRequirements = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS };
        var req: vc.VkMemoryRequirements2 = .{ .sType = vc.VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2, .pNext = &dedicated };
        const req_info: vc.VkImageMemoryRequirementsInfo2 = .{ .sType = vc.VK_STRUCTURE_TYPE_IMAGE_MEMORY_REQUIREMENTS_INFO_2, .image = image };
        self.fns.vkGetImageMemoryRequirements2.?(self.handle, &req_info, &req);
        const required, const preferred = buffer_mod.MemoryClass.device_local.flags();
        const memory_type = buffer_mod.chooseMemoryType(&self.adapter.desc.memory, req.memoryRequirements.memoryTypeBits, required, preferred) orelse return error.OutOfDeviceMemory;
        const allocation = try self.memory.alloc(.{
            .size = req.memoryRequirements.size,
            .alignment = req.memoryRequirements.alignment,
            .memory_type = memory_type,
            .category = memory_optimal,
            .prefers_dedicated = dedicated.prefersDedicatedAllocation != 0 or dedicated.requiresDedicatedAllocation != 0,
            .resource = vk.handleBits(image),
        });
        errdefer self.memory.free(allocation);
        const bind: vc.VkBindImageMemoryInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_BIND_IMAGE_MEMORY_INFO,
            .image = image,
            .memory = vk.handleFrom(vc.VkDeviceMemory, allocation.memory),
            .memoryOffset = allocation.offset,
        };
        try vk.call(self.fns.vkBindImageMemory2, .{ self.handle, 1, &bind });
        self.resources += 1;
        return .{ .image = image, .allocation = allocation };
    }

    /// An image view for `info`. Views are destroyed with the last reference to them, which no submission holds any more.
    pub fn createViewLocked(self: *Device, info: *const vc.VkImageViewCreateInfo) vk.Error!vc.VkImageView {
        var view: vc.VkImageView = null;
        try vk.call(self.fns.vkCreateImageView, .{ self.handle, info, null, &view });
        return view;
    }

    fn freeNow(self: *Device, d: Deferred) void {
        switch (d.resource) {
            .buffer => |b| self.fns.vkDestroyBuffer.?(self.handle, b, null),
            .image => |i| self.fns.vkDestroyImage.?(self.handle, i, null),
            .query_pool => |p| self.fns.vkDestroyQueryPool.?(self.handle, p, null),
        }
        if (d.allocation) |a| self.memory.free(a);
        self.resources -= 1;
    }

    /// Destroys the Vulkan buffer and memory once `serial` has completed (at once if it has, or if the device is lost). Cannot
    /// fail: `createBufferLocked` kept room in the deferred list for every buffer it made. Caller holds the mutex.
    pub fn freeBufferLocked(self: *Device, mem: buffer_mod.Memory, serial: u64) void {
        self.deferFree(.{ .serial = serial, .resource = .{ .buffer = mem.buffer }, .allocation = mem.allocation });
    }

    /// The same for an image made by `createImageLocked`. Caller holds the mutex.
    pub fn freeImageLocked(self: *Device, mem: texture_mod.ImageMemory, serial: u64) void {
        self.deferFree(.{ .serial = serial, .resource = .{ .image = mem.image }, .allocation = mem.allocation });
    }

    /// A pool of `count` timestamp queries. Caller holds the mutex.
    pub fn createQueryPoolLocked(self: *Device, count: u32) vk.Error!vc.VkQueryPool {
        // Like buffers: make room now so that freeing the pool can never fail.
        self.deferred.ensureTotalCapacity(self.gpa(), self.resources + 1) catch return error.OutOfHostMemory;
        const info: vc.VkQueryPoolCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
            .queryType = vc.VK_QUERY_TYPE_TIMESTAMP,
            .queryCount = count,
        };
        var pool: vc.VkQueryPool = null;
        try vk.call(self.fns.vkCreateQueryPool, .{ self.handle, &info, null, &pool });
        self.resources += 1;
        return pool;
    }

    /// Destroys a pool made by `createQueryPoolLocked` once `serial` has completed (at once if it has). Caller holds the mutex.
    pub fn freeQueryPoolLocked(self: *Device, pool: vc.VkQueryPool, serial: u64) void {
        self.deferFree(.{ .serial = serial, .resource = .{ .query_pool = pool }, .allocation = null });
    }

    fn deferFree(self: *Device, d: Deferred) void {
        if (d.serial <= self.completed or self.gpu_dead.load(.acquire)) return self.freeNow(d);
        self.deferred.appendAssumeCapacity(d);
    }

    // ------------------------------------------------------------ command buffers and submission

    /// A command buffer in the recording state: a recycled one or a new one. Caller holds the mutex.
    pub fn beginCommandsLocked(self: *Device) vk.Error!vc.VkCommandBuffer {
        var cmd: vc.VkCommandBuffer = null;
        const recycled = self.free_cmds.pop();
        if (recycled) |old| {
            cmd = old;
        } else {
            self.free_cmds.ensureTotalCapacity(self.gpa(), self.cmd_total + 1) catch return error.OutOfHostMemory;
            const info: vc.VkCommandBufferAllocateInfo = .{
                .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                .commandPool = self.cmd_pool,
                .level = vc.VK_COMMAND_BUFFER_LEVEL_PRIMARY,
                .commandBufferCount = 1,
            };
            try vk.call(self.fns.vkAllocateCommandBuffers, .{ self.handle, &info, &cmd });
            self.cmd_total += 1;
        }
        errdefer self.free_cmds.appendAssumeCapacity(cmd);
        if (recycled != null) try vk.call(self.fns.vkResetCommandBuffer, .{ cmd, 0 });
        const begin: vc.VkCommandBufferBeginInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .flags = vc.VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        };
        try vk.call(self.fns.vkBeginCommandBuffer, .{ cmd, &begin });
        return cmd;
    }

    /// The command buffer pending writes record into, started if need be. Caller holds the mutex. Whatever records into it must
    /// give the buffers it touches `last_use_serial = submitted + 1` and add them to `pending.refs` (see `notePendingUse`).
    pub fn pendingCommandsLocked(self: *Device) vk.Error!vc.VkCommandBuffer {
        if (self.pending.cmd == null) self.pending.cmd = try self.beginCommandsLocked();
        return self.pending.cmd;
    }

    /// Records that pending writes use `buf`: it is retained until they retire and its last use is the next submission. Caller
    /// holds the mutex.
    pub fn notePendingUseLocked(self: *Device, buf: *Buffer) error{OutOfMemory}!void {
        try self.pending.refs.append(self.gpa(), .{ .buffer = buf });
        object.retain(buf);
        buf.last_use_serial = self.submitted + 1;
    }

    /// The same for a texture.
    pub fn notePendingTextureLocked(self: *Device, tex: *Texture) error{OutOfMemory}!void {
        try self.pending.refs.append(self.gpa(), .{ .texture = tex });
        object.retain(tex);
        tex.last_use_serial = self.submitted + 1;
    }

    /// A submission record, made before anything is recorded so that the submit cannot fail for want of one afterwards.
    pub fn newSubmission(self: *Device) error{OutOfMemory}!*Submission {
        const s = try self.gpa().create(Submission);
        s.* = .{ .serial = 0 };
        return s;
    }

    /// Frees a submission record that was not used.
    pub fn dropSubmission(self: *Device, s: *Submission) void {
        s.refs.deinit(self.gpa());
        self.gpa().destroy(s);
    }

    /// Ends the pending-writes buffer and `main` (recording, or null) and hands them to the queue as one submission under the
    /// next serial; `main_refs` and the pending writes' refs go with it (the caller reserved room for them in `pending.refs`).
    /// Caller holds the mutex, and on failure (nothing was submitted) loses the device. `node` is consumed either way.
    pub fn submitLocked(self: *Device, node: *Submission, main: vc.VkCommandBuffer, main_refs: *std.ArrayList(Ref)) SubmitError!void {
        return self.submitSignallingLocked(node, main, main_refs, null);
    }

    /// Makes `slot`'s acquire semaphore a wait of the next submission (the first use of a surface texture). Caller holds the mutex.
    /// This runs where commands are recorded and trackers already changed, so it cannot fail: running out of memory is remembered
    /// and fails the submission (which loses the device, as any failure past that point does).
    pub fn noteSurfaceWaitLocked(self: *Device, slot: *surface_mod.Slot) void {
        const info: vc.VkSemaphoreSubmitInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = slot.semaphore,
            .stageMask = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        };
        self.waits.append(self.gpa(), slot) catch {
            self.waits_failed = true;
            return;
        };
        self.wait_infos.append(self.gpa(), info) catch {
            self.waits_failed = true;
        };
    }

    /// As `submitLocked`, and the submission also signals the binary semaphore `signal` (a swapchain image's render-finished
    /// semaphore, which the present waits on). It waits for the acquire semaphores the recorded commands noted, which it then
    /// owns: their slots are free again once this submission's serial retires.
    pub fn submitSignallingLocked(self: *Device, node: *Submission, main: vc.VkCommandBuffer, main_refs: *std.ArrayList(Ref), signal: vc.VkSemaphore) SubmitError!void {
        errdefer self.dropSubmission(node);
        errdefer self.clearWaitsLocked();
        if (self.waits_failed) return error.OutOfHostMemory;
        var infos: [2]vc.VkCommandBufferSubmitInfo = undefined;
        var n: u8 = 0;
        for ([2]vc.VkCommandBuffer{ self.pending.cmd, main }) |cmd| {
            if (cmd == null) continue;
            if (cmd == self.pending.cmd and self.pending.host_barrier) translate.hostBarrier(self, cmd);
            try vk.call(self.fns.vkEndCommandBuffer, .{cmd});
            node.cmds[n] = cmd;
            infos[n] = .{ .sType = vc.VK_STRUCTURE_TYPE_COMMAND_BUFFER_SUBMIT_INFO, .commandBuffer = cmd };
            n += 1;
        }
        node.cmd_count = n;
        node.serial = self.submitted + 1;
        var signals: [2]vc.VkSemaphoreSubmitInfo = .{ .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = self.timeline,
            .value = node.serial,
            .stageMask = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        }, .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO,
            .semaphore = signal,
            .stageMask = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
        } };
        const info: vc.VkSubmitInfo2 = .{
            .sType = vc.VK_STRUCTURE_TYPE_SUBMIT_INFO_2,
            .waitSemaphoreInfoCount = @intCast(self.wait_infos.items.len),
            .pWaitSemaphoreInfos = self.wait_infos.items.ptr,
            .commandBufferInfoCount = n,
            .pCommandBufferInfos = &infos,
            .signalSemaphoreInfoCount = if (signal != null) 2 else 1,
            .pSignalSemaphoreInfos = &signals,
        };
        std.debug.assert(!self.queue_mutex.tryLock()); // the caller holds the queue, taken before the device mutex
        vk.call(self.fns.vkQueueSubmit2, .{ self.vk_queue, 1, &info, null }) catch |e| {
            // Whatever the queue still runs must finish before a loss frees what it uses. A lost GPU is idle at once; an injected
            // loss (`fault.failVk`) leaves the real one running earlier work. The only wait for the queue under the device mutex.
            if (e == error.DeviceLost) _ = self.fns.vkQueueWaitIdle.?(self.vk_queue);
            return e;
        };
        if (fault.submitHangs()) _ = self.hung_at.fetchMin(node.serial, .monotonic);
        for (self.waits.items) |slot| slot.consume(node.serial);
        self.clearWaitsLocked();
        self.submitted = node.serial;
        self.pending.refs.appendSliceAssumeCapacity(main_refs.items);
        main_refs.clearRetainingCapacity();
        node.refs = self.pending.refs;
        self.pending = .{};
        if (self.sub_tail) |tail| tail.next = node else self.sub_head = node;
        self.sub_tail = node;
    }

    /// Submits the pending writes alone, if there are any. Caller holds the mutex. A Vulkan failure loses the device (nothing
    /// reports it here: the report is kept for the next `retire`, so callers that cannot deliver need not care). Only the
    /// submission record can fail to allocate.
    pub fn flushLocked(self: *Device) error{OutOfMemory}!void {
        if (self.pending.cmd == null or self.lost.load(.acquire)) return;
        const node = try self.newSubmission();
        var none: std.ArrayList(Ref) = .empty;
        self.submitLocked(node, null, &none) catch |e| {
            if (self.loseLocked(c.WGPUDeviceLostReason_Unknown, .print("the device was lost: submitting pending writes failed with {t}", .{e}))) |entry| self.lost_report = entry;
        };
    }

    /// Throws away the pending writes without submitting them: their command buffer is recycled, the staging buffers they copy
    /// from are freed (nothing will read them) and the references they hold are returned for the caller to release with no lock
    /// held. Caller holds the mutex.
    fn dropPendingLocked(self: *Device) std.ArrayList(Ref) {
        const refs = self.pending.refs;
        self.clearWaitsLocked();
        if (self.pending.cmd != null) self.free_cmds.appendAssumeCapacity(self.pending.cmd);
        self.pending = .{};
        var i: usize = 0;
        while (i < self.deferred.items.len) {
            if (self.deferred.items[i].serial > self.submitted) self.freeNow(self.deferred.swapRemove(i)) else i += 1;
        }
        return refs;
    }

    // ------------------------------------------------------------ serials

    /// Reads the timeline and records how far the GPU got. Returns a loss report if reading failed. Caller holds the mutex.
    fn retireLocked(self: *Device) ?events.Entry {
        if (self.gpu_dead.load(.acquire)) return null;
        var value: u64 = 0;
        vk.call(self.fns.vkGetSemaphoreCounterValue, .{ self.handle, self.timeline, &value }) catch |e| {
            if (e == error.DeviceLost) self.gpu_dead.store(true, .release);
            return self.loseLocked(c.WGPUDeviceLostReason_Unknown, .print("the device was lost: vkGetSemaphoreCounterValue failed with {t}", .{e}));
        };
        if (!self.lost.load(.acquire)) value = @min(value, self.hung_at.load(.monotonic) - 1);
        self.completed = @max(self.completed, value);
        return null;
    }

    /// What the GPU is taken to have finished: what the timeline says, or everything once the GPU is dead.
    pub fn doneThrough(self: *const Device) u64 {
        return if (self.gpu_dead.load(.acquire)) std.math.maxInt(u64) else self.completed;
    }

    /// Reads the timeline so that `doneThrough` is current and returns a loss it found. Unlike `retire` it drops no references,
    /// so a caller that holds a lock of its own may use it. Caller holds the mutex.
    pub fn refreshLocked(self: *Device) ?events.Entry {
        return self.takeLostLocked(self.retireLocked());
    }

    /// Reads the timeline, then retires: recycles the command buffers of finished submissions, runs deferred frees, drops the
    /// references they held and moves finished maps to the ready list. Returns a loss report for the caller to deliver.
    pub fn retire(self: *Device) ?events.Entry {
        self.mutex.lock();
        const lost = self.takeLostLocked(self.retireLocked());
        const through = self.doneThrough();
        var done: ?*Submission = null;
        var done_tail: ?*Submission = null;
        while (self.sub_head) |s| {
            if (s.serial > through) break;
            self.sub_head = s.next;
            if (self.sub_head == null) self.sub_tail = null;
            s.next = null;
            for (s.cmds[0..s.cmd_count]) |cmd| self.free_cmds.appendAssumeCapacity(cmd);
            if (done_tail) |t| t.next = s else done = s;
            done_tail = s;
        }
        // A lost device never submits what is pending: its references go back with the rest.
        const abandoned_refs = if (self.lost.load(.acquire)) self.dropPendingLocked() else std.ArrayList(Ref).empty;
        var abandoned = abandoned_refs;
        var i: usize = 0;
        while (i < self.deferred.items.len) {
            if (self.deferred.items[i].serial <= through) self.freeNow(self.deferred.swapRemove(i)) else i += 1;
        }
        self.mutex.unlock();

        const allocator = self.gpa();
        for (abandoned.items) |r| r.release();
        abandoned.deinit(allocator);
        while (done) |s| {
            done = s.next;
            for (s.refs.items) |r| r.release();
            s.refs.deinit(allocator);
            allocator.destroy(s);
        }
        self.queueReadyMaps(if (self.lost.load(.acquire)) std.math.maxInt(u64) else through); // maps on a lost device resolve Aborted
        return lost;
    }

    /// Joins a loss found by `retireLocked` with one an earlier flush recorded.
    fn takeLostLocked(self: *Device, found: ?events.Entry) ?events.Entry {
        const earlier = self.lost_report;
        self.lost_report = null;
        return earlier orelse found;
    }

    /// Hands the maps waiting for a serial up to `through` to the instance, whose ready list fires them.
    fn queueReadyMaps(self: *Device, through: u64) void {
        while (true) {
            self.mutex.lock();
            const next = for (self.waiting_maps.items, 0..) |b, i| {
                if (b.map.pending.serial <= through) break self.waiting_maps.orderedRemove(i);
            } else null;
            const entry = if (next) |b| b.queueMapLocked() else null;
            self.mutex.unlock();
            const e = entry orelse return;
            self.instance().deliver(e.entry, e.mode);
        }
    }

    /// Waits until the GPU reaches serial `target`, for at most the hang timeout; a device that does not is lost. Takes no lock for
    /// the wait (other threads keep using the device meanwhile), only to record a loss; the report is returned for the caller to deliver.
    fn waitFor(self: *Device, target: u64) ?events.Entry {
        // A submission `fault.hangAfterSubmit` hangs is waited for as a value no submission signals, so the wait times out as a hung
        // GPU's would.
        var value = if (target >= self.hung_at.load(.monotonic) and !self.lost.load(.acquire)) std.math.maxInt(u64) else target;
        const info: vc.VkSemaphoreWaitInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO,
            .semaphoreCount = 1,
            .pSemaphores = &self.timeline,
            .pValues = &value,
        };
        const timeout_ms = fault.hangTimeout(self.hang_timeout_ms);
        const timeout_ns = @as(u64, timeout_ms) * std.time.ns_per_ms;
        vk.call(self.fns.vkWaitSemaphores, .{ self.handle, &info, timeout_ns }) catch |e| {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (e != error.Timeout) self.gpu_dead.store(true, .release);
            return self.loseLocked(c.WGPUDeviceLostReason_Unknown, switch (e) {
                error.Timeout => .print("the device hung: submission {d} did not complete within {d} ms", .{ target, timeout_ms }),
                else => .print("the device was lost: vkWaitSemaphores failed with {t}", .{e}),
            });
        };
        return null;
    }

    fn clearWaitsLocked(self: *Device) void {
        self.waits.clearRetainingCapacity();
        self.wait_infos.clearRetainingCapacity();
        self.waits_failed = false;
    }

    /// Whether work is no longer taken: the device is lost, or its last public reference is gone (nobody could poll it, so what it
    /// was given would never retire).
    pub fn refusesWork(self: *const Device) bool {
        return self.lost.load(.acquire) or self.closed.load(.acquire);
    }

    /// Locks the device mutex for a section that may submit the pending writes. The queue mutex goes first when there are any (the
    /// section is then entered with both); returns whether it was taken, for `unlockForFlush`.
    pub fn lockForFlush(self: *Device) bool {
        self.mutex.lock();
        if (self.pending.cmd == null) return false; // nothing to submit, and the section cannot add to it
        self.mutex.unlock();
        self.queue_mutex.lock();
        self.mutex.lock();
        return true;
    }

    /// Ends a section begun with `lockForFlush`.
    pub fn unlockForFlush(self: *Device, queue_held: bool) void {
        self.mutex.unlock();
        if (queue_held) self.queue_mutex.unlock();
    }

    /// Waits until the queue has finished everything it was given, presentation included: what must be true before a swapchain is
    /// destroyed. Holds only the queue mutex while it waits. A failure loses the device.
    pub fn waitQueueIdle(self: *Device) void {
        if (self.gpu_dead.load(.acquire)) return;
        self.queue_mutex.lock();
        const idle = vk.call(self.fns.vkQueueWaitIdle, .{self.vk_queue});
        self.queue_mutex.unlock();
        idle catch |e| {
            var lost: ?events.Entry = null;
            self.mutex.lock();
            self.loseOnError("vkQueueWaitIdle", e, &lost);
            self.mutex.unlock();
            if (lost) |entry| self.instance().deliver(entry, self.lostMode());
        };
    }

    /// `wgpuDevicePoll`: submits pending writes; with `wait`, blocks until everything submitted has completed; retires finished
    /// submissions and fires the callbacks tagged with this device. Returns whether nothing is outstanding (a lost device has
    /// nothing that can finish).
    pub fn poll(self: *Device, wait: bool) bool {
        const queue_held = self.lockForFlush();
        self.flushLocked() catch {}; // out of memory: the writes stay pending and go out with the next submission
        const target: u64 = if (wait and !self.lost.load(.acquire) and self.submitted > self.completed) self.submitted else 0;
        self.unlockForFlush(queue_held);
        var lost: ?events.Entry = if (target != 0) self.waitFor(target) else null;
        if (self.retire()) |e| lost = lost orelse e;
        self.mutex.lock();
        const idle = self.lost.load(.acquire) or self.submitted == self.completed;
        self.mutex.unlock();
        const inst = self.instance();
        if (lost) |e| inst.deliver(e, self.lostMode());
        inst.fireReady(self.id, null);
        return idle;
    }
};

fn createVkDevice(live: *const @import("instance.zig").Live, adapter: *const Adapter) vk.Error!vc.VkDevice {
    const f = adapter.desc.features;
    var v13: vc.VkPhysicalDeviceVulkan13Features = .{
        .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
        .synchronization2 = vc.VK_TRUE,
        .dynamicRendering = vc.VK_TRUE,
        .maintenance4 = vc.VK_TRUE,
        // Vulkan 1.3 requires all three; the SPIR-V from the WGSL front end relies on them (`spirv-emitter.md`).
        .robustImageAccess = vc.VK_TRUE,
        .shaderDemoteToHelperInvocation = vc.VK_TRUE,
        .shaderZeroInitializeWorkgroupMemory = vc.VK_TRUE,
    };
    var v12: vc.VkPhysicalDeviceVulkan12Features = .{
        .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
        .pNext = &v13,
        .timelineSemaphore = vc.VK_TRUE,
        .uniformBufferStandardLayout = vc.VK_TRUE,
    };
    var features: vc.VkPhysicalDeviceFeatures2 = .{
        .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
        .pNext = &v12,
        .features = .{
            .independentBlend = vc.VK_TRUE,
            .fragmentStoresAndAtomics = vc.VK_TRUE,
            .fullDrawIndexUint32 = vc.VK_TRUE,
            .depthBiasClamp = vc.VK_TRUE,
            .robustBufferAccess = vc.VK_TRUE,
            .samplerAnisotropy = @intFromBool(f.sampler_anisotropy),
            .shaderStorageImageExtendedFormats = @intFromBool(f.shader_storage_image_extended_formats),
            .shaderStorageImageWriteWithoutFormat = @intFromBool(f.shader_storage_image_write_without_format),
            .sampleRateShading = @intFromBool(f.sample_rate_shading),
        },
    };
    const priority: f32 = 1.0;
    const queue_info: vc.VkDeviceQueueCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = adapter.desc.queue_family.?,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    const swapchain = [_][*:0]const u8{"VK_KHR_swapchain"};
    const info: vc.VkDeviceCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = &features,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queue_info,
        .enabledExtensionCount = @intFromBool(adapter.desc.has_swapchain),
        .ppEnabledExtensionNames = @ptrCast(&swapchain),
    };
    var handle: vc.VkDevice = null;
    try vk.call(live.fns.vkCreateDevice, .{ adapter.physical, &info, null, &handle });
    return handle;
}

fn createTimeline(fns: *const vk.DeviceFns, device: vc.VkDevice) vk.Error!vc.VkSemaphore {
    var type_info: vc.VkSemaphoreTypeCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
        .semaphoreType = vc.VK_SEMAPHORE_TYPE_TIMELINE,
        .initialValue = 0,
    };
    const info: vc.VkSemaphoreCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &type_info };
    var semaphore: vc.VkSemaphore = null;
    try vk.call(fns.vkCreateSemaphore, .{ device, &info, null, &semaphore });
    return semaphore;
}
