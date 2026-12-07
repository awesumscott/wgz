//! The Vulkan 1.1 path's half of the queue's `completed` and `wait` (`docs/design/android.md`, "Vulkan 1.1 path", G3): a fence per
//! submission in place of the timeline semaphore. The core keeps the serials, retirement and the hang timeout; this keeps which
//! fence each submitted serial signals and the last serial known finished. A fence signal covers every earlier submission to the
//! queue, so the fences are read oldest first and the first unsignalled one ends the reading.
//!
//! `submit` runs under the core's queue lock, `completed` under its device lock and `wait` under none, so the bookkeeping has a
//! lock of its own. A fence is reset and submitted again only once its serial is finished and no `wait` is inside
//! `vkWaitForFences` on it: each wait pins the one fence it waits on, so overlapping waits keep every other fence reusable.
const std = @import("std");
const vk = @import("../vk.zig");
const hal = @import("../hal.zig");
const object = @import("../object.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;

/// A submitted serial, the fence its submission signals, and the waits inside `vkWaitForFences` on that fence, which keep it from
/// being reused.
const Entry = struct { serial: u64, fence: vc.VkFence, waiters: u32 = 0 };

/// The fences of one device.
pub const Fences = struct {
    mutex: object.Mutex = .{},
    /// Submitted fences not yet reused, oldest first.
    inflight: std.ArrayList(Entry) = .empty,
    /// Fences free to submit again; each is reset first. Both lists keep room for every fence made, so moving one between them
    /// allocates nothing.
    free: std.ArrayList(vc.VkFence) = .empty,
    /// How many fences were made.
    total: usize = 0,
    /// The last serial known finished.
    done: u64 = 0,

    /// A fence for the next submission: a free one, reset, or a new one. Hand it to `submitted` once the submission is made, or
    /// back with `unused` if it was not.
    pub fn take(self: *Fences, gpa: Allocator, fns: *const vk.DeviceFns, device: vc.VkDevice) hal.Error!vc.VkFence {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.free.pop()) |fence| {
            vk.call(fns.vkResetFences, .{ device, 1, &fence }) catch |e| {
                self.free.appendAssumeCapacity(fence);
                return e;
            };
            return fence;
        }
        self.inflight.ensureTotalCapacity(gpa, self.total + 1) catch return error.OutOfHostMemory;
        self.free.ensureTotalCapacity(gpa, self.total + 1) catch return error.OutOfHostMemory;
        const info: vc.VkFenceCreateInfo = .{ .sType = vc.VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
        var fence: vc.VkFence = null;
        try vk.call(fns.vkCreateFence, .{ device, &info, null, &fence });
        self.total += 1;
        return fence;
    }

    /// Records that the submission of `serial` signals `fence` (from `take`).
    pub fn submitted(self: *Fences, serial: u64, fence: vc.VkFence) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.inflight.appendAssumeCapacity(.{ .serial = serial, .fence = fence });
    }

    /// Takes back a fence from `take` that no submission took.
    pub fn unused(self: *Fences, fence: vc.VkFence) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.free.appendAssumeCapacity(fence);
    }

    /// The last serial the GPU finished: the newest of the fences read signalled, oldest first.
    pub fn completed(self: *Fences, fns: *const vk.DeviceFns, device: vc.VkDevice) hal.Error!u64 {
        self.mutex.lock();
        defer self.mutex.unlock();
        for (self.inflight.items) |e| {
            if (e.serial <= self.done) continue;
            vk.call(fns.vkGetFenceStatus, .{ device, e.fence }) catch |err| switch (err) {
                error.NotReady => break,
                else => return err,
            };
            self.done = e.serial;
        }
        self.reuseLocked();
        return self.done;
    }

    /// Waits until the GPU finishes `serial`, for at most `timeout_ns`. A serial not submitted yet cannot finish before the ones
    /// that were: the newest submission is waited for (so a loss is still seen), and the answer is `error.Timeout`.
    pub fn wait(self: *Fences, fns: *const vk.DeviceFns, device: vc.VkDevice, serial: u64, timeout_ns: u64) hal.Error!void {
        self.mutex.lock();
        if (serial <= self.done) {
            self.mutex.unlock();
            return;
        }
        const newest = self.inflight.getLastOrNull() orelse {
            self.mutex.unlock();
            return error.Timeout;
        };
        const target = for (self.inflight.items) |e| {
            if (e.serial >= serial) break e;
        } else newest;
        self.entry(target.serial).waiters += 1;
        self.mutex.unlock();

        const result = vk.call(fns.vkWaitForFences, .{ device, 1, &target.fence, vc.VK_TRUE, timeout_ns });
        self.mutex.lock();
        self.entry(target.serial).waiters -= 1;
        if (result) |_| self.done = @max(self.done, target.serial) else |_| {}
        self.mutex.unlock();
        _ = try result;
        if (target.serial < serial) return error.Timeout;
    }

    /// The in-flight entry of `serial`, which a wait has pinned (so it is still there). Caller holds the mutex.
    fn entry(self: *Fences, serial: u64) *Entry {
        var i: usize = 0;
        while (self.inflight.items[i].serial != serial) i += 1;
        return &self.inflight.items[i];
    }

    /// Moves the fences of finished serials to the free list, except those a `wait` is waiting on, which stay in flight (in order)
    /// until it is over. Caller holds the mutex.
    fn reuseLocked(self: *Fences) void {
        var kept: usize = 0;
        for (self.inflight.items) |e| {
            if (e.serial <= self.done and e.waiters == 0) {
                self.free.appendAssumeCapacity(e.fence);
            } else {
                self.inflight.items[kept] = e;
                kept += 1;
            }
        }
        self.inflight.shrinkRetainingCapacity(kept);
    }

    /// Destroys every fence and frees the lists. The device is idle.
    pub fn deinit(self: *Fences, gpa: Allocator, fns: *const vk.DeviceFns, device: vc.VkDevice) void {
        for (self.inflight.items) |e| fns.vkDestroyFence.?(device, e.fence, null);
        for (self.free.items) |f| fns.vkDestroyFence.?(device, f, null);
        self.inflight.deinit(gpa);
        self.free.deinit(gpa);
        self.* = .{};
    }
};
