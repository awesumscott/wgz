//! Test-only GPU (and thread) fault injection. wgpu reports failed creations as a null handle (which the wrappers turn into
//! `error.CreateFailed` / `NoAdapter` / `NoDevice`) or, for invalid descriptors, as a valid-looking error object plus an
//! uncaptured-error callback. Neither can be provoked on demand, so each wrapper asks `hit` before calling into wgpu and
//! returns the same error it would for a null handle when told to. Nothing was created, so there is nothing to release.
//!
//! Compiled into test builds only (`builtin.is_test` is per compilation, so dependents' test executables get it too);
//! in any other build `hit` and `stall` are constant false, `spinLimit` returns its argument, and no state is emitted.
//!
//! A sweep arms `failAfter(k)`, runs the operation, checks `injected()` (false means the operation made fewer than k+1
//! creations, so the sweep is done), then `reset()`s. Counters are atomic: creations from other threads count, in
//! whatever order they arrive.
//!
//! The Zig port (`-Dgpu-impl=port`) is one compilation with the tests and raises faults inside itself too: `failVk` fails a
//! Vulkan call where the port makes it, `hangAfterSubmit` and `hangTimeoutMs` make a submission hang, and `failHostAlloc` fails
//! an allocation of the port's instance allocator. Each has a counter and flag of its own; wgpu-native ignores them.
const std = @import("std");
const builtin = @import("builtin");

/// Which wrapper a creation came from.
pub const Kind = enum { thread, instance, adapter, device, buffer, texture, texture_view, sampler, shader_module, bind_group_layout, bind_group, pipeline_layout, render_pipeline, compute_pipeline, query_set, command_encoder, render_pass, compute_pass, command_buffer, surface_acquire };

const none = std.math.maxInt(u64);
var seen: std.atomic.Value(u64) = .init(0);
var target: std.atomic.Value(u64) = .init(none);
var fired: std.atomic.Value(bool) = .init(false);
var last: std.atomic.Value(u8) = .init(0);
var stall_next: std.atomic.Value(bool) = .init(false);
var live_count: std.atomic.Value(i64) = .init(0);
var spin_cap: std.atomic.Value(u64) = .init(0);
var vk_armed: std.atomic.Value(u8) = .init(0);
var vk_acquire: std.atomic.Value(u8) = .init(0);
var vk_seen: std.atomic.Value(u64) = .init(0);
var vk_target: std.atomic.Value(u64) = .init(none);
var vk_fired: std.atomic.Value(bool) = .init(false);
var hang_target: std.atomic.Value(u64) = .init(none);
var submits_seen: std.atomic.Value(u64) = .init(0);
var hang_ms: std.atomic.Value(u32) = .init(0);
var host_seen: std.atomic.Value(u64) = .init(0);
var host_target: std.atomic.Value(u64) = .init(none);
var host_fired: std.atomic.Value(bool) = .init(false);

/// `std.Thread.spawn`, except that the armed creation fails with `error.SystemResources` (as the OS would when out of threads).
/// Thread failures cannot be reached with a failing allocator, which is not thread safe.
pub fn spawn(config: std.Thread.SpawnConfig, comptime function: anytype, args: anytype) std.Thread.SpawnError!std.Thread {
    if (hit(.thread)) return error.SystemResources;
    return std.Thread.spawn(config, function, args);
}

/// Called by a wrapper before it creates `kind`; true means "fail this creation".
pub fn hit(kind: Kind) bool {
    if (comptime !builtin.is_test) return false;
    const n = seen.fetchAdd(1, .monotonic);
    if (n != target.load(.monotonic)) return false;
    last.store(@backingInt(kind), .monotonic);
    fired.store(true, .release);
    return true;
}

/// Makes the creation after `n` successful ones (counted from the last `reset`) fail, once.
pub fn failAfter(n: u64) void {
    target.store(n, .monotonic);
}

/// Whether the armed failure has fired.
pub fn injected() bool {
    return fired.load(.acquire);
}

/// The kind of the creation that failed. Only meaningful after `injected()`.
pub fn injectedKind() Kind {
    return @fromBackingInt(@intCast(last.load(.monotonic)));
}

/// Creations seen since the last `reset`, failed or not.
pub fn created() u64 {
    return seen.load(.monotonic);
}

/// Disarms and zeroes every counter and flag, including `stallNext`, `limitSpins` and the port's faults.
pub fn reset() void {
    target.store(none, .monotonic);
    seen.store(0, .monotonic);
    fired.store(false, .monotonic);
    stall_next.store(false, .monotonic);
    spin_cap.store(0, .monotonic);
    vk_armed.store(0, .monotonic);
    vk_seen.store(0, .monotonic);
    vk_target.store(none, .monotonic);
    vk_fired.store(false, .monotonic);
    hang_target.store(none, .monotonic);
    submits_seen.store(0, .monotonic);
    hang_ms.store(0, .monotonic);
    host_seen.store(0, .monotonic);
    host_target.store(none, .monotonic);
    host_fired.store(false, .monotonic);
}

/// Makes the next blocking request or map stop pumping events, so its callback stays pending, the wrapper's timeout loop runs to its limit and the callback can only fire after the wrapper has returned.
pub fn stallNext() void {
    stall_next.store(true, .monotonic);
}

/// Consumed by the blocking helpers: true once after `stallNext`.
pub fn stall() bool {
    if (comptime !builtin.is_test) return false;
    return stall_next.swap(false, .monotonic);
}

/// Lowers every timeout loop's spin limit to `n` so a stalled wait gives up quickly.
pub fn limitSpins(n: u64) void {
    spin_cap.store(n, .monotonic);
}

/// A timeout loop's spin limit: `default`, or the `limitSpins` cap in tests.
pub fn spinLimit(default: u64) u64 {
    if (comptime !builtin.is_test) return default;
    const cap = spin_cap.load(.monotonic);
    return if (cap == 0) default else cap;
}

/// Called by the wrappers for every handle they hand out.
pub fn made() void {
    if (comptime !builtin.is_test) return;
    _ = live_count.fetchAdd(1, .monotonic);
}

/// Called by the wrappers' `deinit`s.
pub fn dropped() void {
    if (comptime !builtin.is_test) return;
    _ = live_count.fetchSub(1, .monotonic);
}

/// Handles created through the wrappers and not yet `deinit`ed (queues, which are borrowed from the device, are not counted).
/// Never reset, so compare before and after: a leak shows as a difference.
pub fn live() i64 {
    return live_count.load(.monotonic);
}

// ---------------------------------------------------------------- the port's faults

/// A Vulkan call the port can be made to fail, by what it fails with.
pub const VkOp = enum(u8) {
    /// `vkAllocateMemory`: `OUT_OF_DEVICE_MEMORY`.
    allocate_memory = 1,
    /// Creating a buffer, image, view, sampler, shader module, pipeline, descriptor pool or set, query pool or swapchain:
    /// `OUT_OF_HOST_MEMORY`.
    create_object,
    /// `vkQueueSubmit2`: `DEVICE_LOST`, without submitting.
    queue_submit,
    /// `vkAcquireNextImageKHR`: `OUT_OF_DATE_KHR` or `SURFACE_LOST_KHR` (`AcquireFailure`), acquiring nothing.
    acquire,
    /// `vkQueuePresentKHR`: the present happens, then answers `OUT_OF_DATE_KHR` (a rejected present still consumes its wait).
    present,
};

/// What a failed acquire answers.
pub const AcquireFailure = enum(u8) { out_of_date, surface_lost };

/// A `failVk` fault: the op, and for `acquire` what it answers.
pub const VkFault = union(VkOp) {
    allocate_memory,
    create_object,
    queue_submit,
    acquire: AcquireFailure,
    present,
};

/// Makes the port's call of `fault`'s op after `n` successful ones (counted from now; calls of other ops do not
/// count) fail, once.
pub fn failVk(fault: VkFault, n: u64) void {
    vk_seen.store(0, .monotonic);
    vk_fired.store(false, .monotonic);
    vk_acquire.store(switch (fault) {
        .acquire => |a| @backingInt(a),
        else => 0,
    }, .monotonic);
    vk_target.store(n, .monotonic);
    vk_armed.store(@backingInt(std.meta.activeTag(fault)), .monotonic);
}

/// Called by the port before a Vulkan call of `op`: the fault to raise instead of (or, for `present`, after) the call, or null.
pub fn vkHit(op: VkOp) ?VkFault {
    if (comptime !builtin.is_test) return null;
    if (vk_armed.load(.monotonic) != @backingInt(op)) return null;
    if (vk_seen.fetchAdd(1, .monotonic) != vk_target.load(.monotonic)) return null;
    vk_fired.store(true, .release);
    return switch (op) {
        .allocate_memory => .allocate_memory,
        .create_object => .create_object,
        .queue_submit => .queue_submit,
        .acquire => .{ .acquire = @fromBackingInt(vk_acquire.load(.monotonic)) },
        .present => .present,
    };
}

/// Whether the `failVk` fault has fired.
pub fn vkInjected() bool {
    return vk_fired.load(.acquire);
}

/// Calls of the armed `failVk` op seen since it was armed, failed or not.
pub fn vkCalls() u64 {
    return vk_seen.load(.monotonic);
}

/// Makes the port take the submission after `n` successful ones (counted from now) as never completing: its
/// reading of the timeline stays below that submission's serial, so `poll(true)` waits out the hang timeout and loses the device.
/// The GPU really finishes the work; once the device is lost the port reads the timeline as it is again, so what the work used
/// is freed as usual.
pub fn hangAfterSubmit(n: u64) void {
    submits_seen.store(0, .monotonic);
    hang_target.store(n, .monotonic);
}

/// Called by the port after each successful submission: whether this is the one that hangs.
pub fn submitHangs() bool {
    if (comptime !builtin.is_test) return false;
    return submits_seen.fetchAdd(1, .monotonic) == hang_target.load(.monotonic);
}

/// Lowers the port's hang timeout (10 s) to `ms`; 0 restores it.
pub fn hangTimeoutMs(ms: u32) void {
    hang_ms.store(ms, .monotonic);
}

/// The hang timeout the port uses: `default`, or the `hangTimeoutMs` value in tests.
pub fn hangTimeout(default: u32) u32 {
    if (comptime !builtin.is_test) return default;
    const ms = hang_ms.load(.monotonic);
    return if (ms == 0) default else ms;
}

/// Makes the port's instance allocator fail its allocation after `n` successful ones (counted from now), once.
pub fn failHostAlloc(n: u64) void {
    host_seen.store(0, .monotonic);
    host_fired.store(false, .monotonic);
    host_target.store(n, .monotonic);
}

/// Called by the port's instance allocator before each allocation: true means "fail it".
pub fn hostAllocHit() bool {
    if (comptime !builtin.is_test) return false;
    if (host_seen.fetchAdd(1, .monotonic) != host_target.load(.monotonic)) return false;
    host_fired.store(true, .release);
    return true;
}

/// Whether the `failHostAlloc` fault has fired.
pub fn hostAllocInjected() bool {
    return host_fired.load(.acquire);
}
