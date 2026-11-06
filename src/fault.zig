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

/// Disarms and zeroes every counter and flag, including `stallNext` and `limitSpins`.
pub fn reset() void {
    target.store(none, .monotonic);
    seen.store(0, .monotonic);
    fired.store(false, .monotonic);
    stall_next.store(false, .monotonic);
    spin_cap.store(0, .monotonic);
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
