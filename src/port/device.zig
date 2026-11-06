//! The device: `VkDevice`, its one queue, the timeline semaphore that numbers submissions, loss, and `poll`. The queue is a field
//! of the device (`GetQueue` adds a device reference and `QueueRelease` drops one).
//!
//! Locking: the device mutex guards the serials and everything shared that later slices add. It is never held while taking the
//! instance mutex, and callbacks fire with no lock held. `Instance.processEvents` holds the instance mutex while it calls
//! `retire`, which takes the device mutex, so that order (instance, then device) is the only nested one.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const adapter_mod = @import("adapter.zig");
const Instance = @import("instance.zig").Instance;

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Adapter = adapter_mod.Adapter;

/// How long `poll(true)` waits for a submission before it calls the device hung and lost, in milliseconds.
pub const default_hang_timeout_ms: u32 = 10_000;

/// What can fail while making a device.
pub const CreateError = vk.Error || Allocator.Error || error{MissingFunction};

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
    /// Tags this device's callbacks; unlike the address it is never reused.
    id: u64,
    adapter: *Adapter,
    handle: vc.VkDevice,
    fns: vk.DeviceFns,
    vk_queue: vc.VkQueue,
    queue: Queue,
    /// Guards the serials and the shared state later slices add.
    mutex: object.Mutex = .{},
    /// Counts submissions: `submitted` is the last serial handed to the queue, `completed` the last the GPU reached.
    timeline: vc.VkSemaphore,
    submitted: u64 = 0,
    completed: u64 = 0,
    hang_timeout_ms: u32 = default_hang_timeout_ms,
    features: adapter_mod.FeatureSet,
    limits: adapter_mod.Limits,
    sink: errors.Sink,
    lost_info: c.WGPUDeviceLostCallbackInfo,
    /// Set once, by the first loss; later losses report nothing.
    lost: std.atomic.Value(bool) = .init(false),

    pub const kind: object.Kind = .device;

    /// The instance this device was made under.
    pub fn instance(self: *const Device) *Instance {
        return self.adapter.instance;
    }

    /// Creates a device on `adapter` with the already validated `features` and `limits`. Takes a reference to the adapter.
    pub fn create(adapter: *Adapter, desc: *const c.WGPUDeviceDescriptor, features: adapter_mod.FeatureSet, limits: adapter_mod.Limits) CreateError!*Device {
        const inst = adapter.instance;
        const live = inst.live();
        const gpa = inst.allocator();
        const self = try gpa.create(Device);
        errdefer gpa.destroy(self);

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
        };
        try inst.registerDevice(self);
        object.retain(adapter);
        return self;
    }

    /// Frees the device once its last reference is gone: waits for the GPU, reports `Destroyed` to a loss callback that has not
    /// fired, and drops the adapter reference.
    pub fn destroy(self: *Device) void {
        const inst = self.instance();
        const adapter = self.adapter;
        inst.unregisterDevice(self);
        inst.forgetDevice(self.id);
        const was_lost = self.lost.load(.acquire);
        if (!was_lost) vk.call(self.fns.vkDeviceWaitIdle, .{self.handle}) catch {};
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
        inst.allocator().destroy(self);
        object.release(adapter);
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

    // ------------------------------------------------------------ loss

    /// Marks the device lost, once, and returns the report for the loss callback if one was given. The caller delivers it after
    /// releasing the device mutex (which it holds here).
    fn loseLocked(self: *Device, reason: c.WGPUDeviceLostReason, message: events.Message) ?events.Entry {
        if (self.lost.swap(true, .acq_rel)) return null;
        self.sink.lost.store(true, .release);
        if (self.lost_info.callback == null) return null;
        return .{ .tag = self.id, .message = message, .payload = .{ .lost = .{ .info = self.lost_info, .reason = reason, .device = object.handleOf(c.WGPUDevice, self) } } };
    }

    // ------------------------------------------------------------ serials

    /// Reads the timeline and records how far the GPU got. Returns a loss report if reading failed. Caller holds the mutex.
    fn retireLocked(self: *Device) ?events.Entry {
        if (self.lost.load(.acquire)) return null;
        var value: u64 = 0;
        vk.call(self.fns.vkGetSemaphoreCounterValue, .{ self.handle, self.timeline, &value }) catch |e| {
            return self.loseLocked(c.WGPUDeviceLostReason_Unknown, .print("the device was lost: vkGetSemaphoreCounterValue failed with {t}", .{e}));
        };
        self.completed = @max(self.completed, value);
        return null;
    }

    /// Reads the timeline and records how far the GPU got. Returns a loss report for the caller to queue, if reading failed.
    pub fn retire(self: *Device) ?events.Entry {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.retireLocked();
    }

    /// Waits until the GPU reaches serial `target`, for at most the hang timeout; a device that does not is lost. Takes no lock for
    /// the wait (other threads keep using the device meanwhile), only to record a loss; the report is returned for the caller to deliver.
    fn waitFor(self: *Device, target: u64) ?events.Entry {
        var value = target;
        const info: vc.VkSemaphoreWaitInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO,
            .semaphoreCount = 1,
            .pSemaphores = &self.timeline,
            .pValues = &value,
        };
        const timeout_ns = @as(u64, self.hang_timeout_ms) * std.time.ns_per_ms;
        vk.call(self.fns.vkWaitSemaphores, .{ self.handle, &info, timeout_ns }) catch |e| {
            self.mutex.lock();
            defer self.mutex.unlock();
            return self.loseLocked(c.WGPUDeviceLostReason_Unknown, switch (e) {
                error.Timeout => .print("the device hung: submission {d} did not complete within {d} ms", .{ target, self.hang_timeout_ms }),
                else => .print("the device was lost: vkWaitSemaphores failed with {t}", .{e}),
            });
        };
        return null;
    }

    /// `wgpuDevicePoll`: with `wait`, blocks until everything submitted has completed; retires finished submissions and fires the
    /// callbacks tagged with this device. Returns whether nothing is outstanding (a lost device has nothing that can finish).
    pub fn poll(self: *Device, wait: bool) bool {
        self.mutex.lock();
        const target: u64 = if (wait and !self.lost.load(.acquire) and self.submitted > self.completed) self.submitted else 0;
        self.mutex.unlock();
        var lost: ?events.Entry = if (target != 0) self.waitFor(target) else null;
        self.mutex.lock();
        if (lost == null and !self.lost.load(.acquire)) lost = self.retireLocked();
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
    };
    var v12: vc.VkPhysicalDeviceVulkan12Features = .{
        .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
        .pNext = &v13,
        .timelineSemaphore = vc.VK_TRUE,
    };
    var features: vc.VkPhysicalDeviceFeatures2 = .{
        .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,
        .pNext = &v12,
        .features = .{
            .independentBlend = vc.VK_TRUE,
            .fragmentStoresAndAtomics = vc.VK_TRUE,
            .fullDrawIndexUint32 = vc.VK_TRUE,
            .depthBiasClamp = vc.VK_TRUE,
            .samplerAnisotropy = @intFromBool(f.sampler_anisotropy),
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
