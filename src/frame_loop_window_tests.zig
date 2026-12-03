//! The frame loop on a hidden window, with resizes, a posted closure and clean stop, shared by every window backend: the Win32
//! tests (`frame_loop_win32_tests.zig`) and the Linux ones (`linux/frame_loop_tests.zig`) run the same bodies over their own
//! adapter. An adapter `W` is a type with
//!
//! - `open(alloc, width, height) !W`: a hidden top-level window with a child that fills it,
//! - `close(*W)`, which destroys them (after the surface is released),
//! - `setMetricsHook(*W, hook, ctx)`, `metrics(*const W)`, `queue(*W) *input.InputQueue`,
//! - `createSurface(*W, instance) gpu.Error!surface.Surface`,
//! - `resize(*W, width, height)` of the client area and `pump(*W) bool` of the window thread.
const std = @import("std");
const gpu = @import("gpu.zig");
const input = @import("input.zig");
const frame_loop = @import("frame_loop.zig");
const sync = @import("sync.zig");

fn clearFrame(_: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
    const enc = try f.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(f.view, .{ .r = 0.2, .g = 0.2, .b = 0.6, .a = 1 })} });
    pass.end();
    pass.deinit();
    const cb = try enc.finish();
    defer cb.deinit();
    f.queue.submit(&.{cb});
}

/// Waits (up to `deadline_ms`) until the loop has presented at least `n` frames. The first GPU work after an idle spell can take
/// several hundred milliseconds on a real D3D12 device (measured 300 to 510 ms for a frame and 475 ms for a surface configure),
/// so tests wait on the condition with a generous deadline rather than a fixed sleep.
pub fn waitFrames(loop: *const frame_loop.FrameLoop, n: u64, deadline_ms: u64) bool {
    const t0 = sync.nowNs();
    while (sync.nowNs() - t0 < deadline_ms * 1_000_000) {
        if (loop.frameCount() >= n) return true;
        sync.sleepMs(5);
    }
    return loop.frameCount() >= n;
}

const Hook = struct {
    loop: *frame_loop.FrameLoop,
    fn onMetrics(ctx: ?*anyopaque, m: input.Metrics) void {
        const self: *Hook = @ptrCast(@alignCast(ctx.?));
        self.loop.resize(m);
    }
};

fn markCalled(p: ?*anyopaque, _: *frame_loop.FrameLoop) void {
    const flag: *std.atomic.Value(bool) = @ptrCast(@alignCast(p.?));
    flag.store(true, .release);
}

pub fn renders(comptime W: type) !void {
    const alloc = std.testing.allocator;
    var win = try W.open(alloc, 320, 200);
    defer win.close();

    var loop: frame_loop.FrameLoop = .{};
    var hook: Hook = .{ .loop = &loop };
    win.setMetricsHook(Hook.onMetrics, &hook);

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try win.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = clearFrame, .input = win.queue() });
    try loop.start();
    defer loop.stop();

    var called = std.atomic.Value(bool).init(false);
    try std.testing.expect(loop.post(.{ .call = .{ .func = markCalled, .ctx = &called } }));

    // Resize the window (on this, the window thread) while the render thread is running.
    const sizes = [_][2]u32{ .{ 400, 240 }, .{ 500, 300 }, .{ 360, 220 } };
    for (sizes) |s| {
        win.resize(s[0], s[1]);
        const t0 = sync.nowNs();
        while (sync.nowNs() - t0 < 150_000_000) {
            _ = win.pump();
            sync.sleepMs(5);
        }
    }

    var saw_started = false;
    var last_cfg: [2]u32 = .{ 0, 0 };
    var errors: usize = 0;
    // A reconfigure can take several hundred ms on a real device (latest size wins meanwhile), so wait for the final size.
    const t_wait = sync.nowNs();
    while (sync.nowNs() - t_wait < 10_000_000_000) {
        while (loop.pollEvent()) |ev| switch (ev) {
            .started => saw_started = true,
            .reconfigured => |r| last_cfg = .{ r.width, r.height },
            .frame_error, .gpu_error => errors += 1,
            else => {},
        };
        if (last_cfg[0] == 360 and last_cfg[1] == 220 and loop.frameCount() > 3) break;
        sync.sleepMs(5);
    }
    try std.testing.expect(saw_started);
    try std.testing.expect(called.load(.acquire));
    try std.testing.expect(loop.frameCount() > 3);
    try std.testing.expectEqual(@as(u32, 360), last_cfg[0]);
    try std.testing.expectEqual(@as(u32, 220), last_cfg[1]);
    try std.testing.expectEqual(@as(usize, 0), errors);

    loop.stop();
    try std.testing.expect(!loop.isRunning());
    var saw_stopped = false;
    while (loop.pollEvent()) |ev| if (ev == .stopped) {
        saw_stopped = true;
    };
    try std.testing.expect(saw_stopped);
}

const Gate = struct {
    answer: std.atomic.Value(u8) = .init(1), // 0 render, 1 idle, 2 poll
    ticks: std.atomic.Value(u32) = .init(0),
    fn tick(p: ?*anyopaque, _: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *Gate = @ptrCast(@alignCast(p.?));
        _ = self.ticks.fetchAdd(1, .monotonic);
        return switch (self.answer.load(.acquire)) {
            0 => .render,
            1 => .idle,
            else => .poll,
        };
    }
    fn frame(p: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
        _ = p;
        return clearFrame(null, f);
    }
};

pub fn idles(comptime W: type) !void {
    const alloc = std.testing.allocator;
    var win = try W.open(alloc, 320, 200);
    defer win.close();

    var loop: frame_loop.FrameLoop = .{};
    var hook: Hook = .{ .loop = &loop };
    win.setMetricsHook(Hook.onMetrics, &hook);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try win.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: Gate = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = Gate.frame, .on_tick = Gate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 1000, .poll_ms = 20 });
    try loop.start();
    defer loop.stop();

    // The first frame is owed (fresh swapchain); after it the idle answer holds the loop still.
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    sync.sleepMs(400);
    try std.testing.expectEqual(@as(u64, 1), loop.frameCount());
    const frames0 = loop.frameCount();
    const ticks0 = gate.ticks.load(.acquire);
    sync.sleepMs(600);
    try std.testing.expectEqual(frames0, loop.frameCount());
    try std.testing.expect(gate.ticks.load(.acquire) - ticks0 <= 1); // idle_ms is 1 s: at most one safety tick

    // A posted command wakes the sleeper immediately.
    const t1 = gate.ticks.load(.acquire);
    var called = std.atomic.Value(bool).init(false);
    try std.testing.expect(loop.post(.{ .call = .{ .func = markCalled, .ctx = &called } }));
    sync.sleepMs(100);
    try std.testing.expect(called.load(.acquire));
    try std.testing.expect(gate.ticks.load(.acquire) > t1);
    try std.testing.expectEqual(frames0, loop.frameCount());

    // Polling ticks keep coming without frames.
    gate.answer.store(2, .release);
    loop.wake();
    const t2 = gate.ticks.load(.acquire);
    sync.sleepMs(300);
    try std.testing.expect(gate.ticks.load(.acquire) - t2 >= 5);
    try std.testing.expectEqual(frames0, loop.frameCount());

    // Render answers draw frames again.
    gate.answer.store(0, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, frames0 + 2, 10_000));

    // A resize owes a frame even when the tick says idle.
    gate.answer.store(1, .release);
    sync.sleepMs(100);
    const f1 = loop.frameCount();
    win.resize(400, 240);
    const t0 = sync.nowNs();
    while (sync.nowNs() - t0 < 10_000_000_000 and loop.frameCount() <= f1) {
        _ = win.pump();
        sync.sleepMs(5);
    }
    try std.testing.expect(loop.frameCount() > f1);
    try std.testing.expect(loop.skippedCount() > 0);

    // Stop wakes a loop sleeping in a long idle wait.
    const s0 = sync.nowNs();
    loop.stop();
    try std.testing.expect(sync.nowNs() - s0 < 500_000_000);
}

/// A tick that consumes a dirty flag, as a dirty-gated host does: it answers `.render` once per mark and not again.
pub const DirtyGate = struct {
    dirty: std.atomic.Value(bool) = .init(false),
    pub fn tick(p: ?*anyopaque, _: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *DirtyGate = @ptrCast(@alignCast(p.?));
        return if (self.dirty.swap(false, .acq_rel)) .render else .idle;
    }
    pub fn frame(_: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
        return clearFrame(null, f);
    }
};

pub fn retriesOwed(comptime W: type) !void {
    const alloc = std.testing.allocator;
    var win = try W.open(alloc, 320, 200);
    defer win.close();

    var loop: frame_loop.FrameLoop = .{};
    var hook: Hook = .{ .loop = &loop };
    win.setMetricsHook(Hook.onMetrics, &hook);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try win.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: DirtyGate = .{};
    // idle_ms is a minute: only a wake or the owed-frame retry can produce the frame inside the deadline.
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = DirtyGate.frame, .on_tick = DirtyGate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 60_000 });
    try loop.start();
    defer loop.stop();
    defer gpu.fault.reset();
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    sync.sleepMs(100);

    // The acquire after the next tick answer times out (as it does for an occluded window or a busy GPU).
    gpu.fault.reset();
    gpu.fault.failAfter(0);
    gate.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, 2, 10_000));
    try std.testing.expect(gpu.fault.injected());
    try std.testing.expectEqual(gpu.fault.Kind.surface_acquire, gpu.fault.injectedKind());

    // The acquire succeeds but the view of the texture cannot be created: the frame is still owed.
    gpu.fault.reset();
    gpu.fault.failAfter(1);
    gate.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, 3, 10_000));
    try std.testing.expect(gpu.fault.injected());
    try std.testing.expectEqual(gpu.fault.Kind.texture_view, gpu.fault.injectedKind());
    var errors: usize = 0;
    while (loop.pollEvent()) |ev| switch (ev) {
        .frame_error => errors += 1,
        else => {},
    };
    try std.testing.expectEqual(@as(usize, 1), errors);

    // Once presented nothing is owed any more: an idle answer holds the loop still.
    sync.sleepMs(200);
    try std.testing.expectEqual(@as(u64, 3), loop.frameCount());
}

const Problems = struct { outdated: usize = 0, lost: usize = 0 };

/// The surface problems the loop has reported since the last call, counted per status.
fn surfaceProblems(loop: *frame_loop.FrameLoop) Problems {
    var out: Problems = .{};
    while (loop.pollEvent()) |ev| switch (ev) {
        .surface_problem => |s| switch (s) {
            .outdated => out.outdated += 1,
            .lost => out.lost += 1,
            else => {},
        },
        else => {},
    };
    return out;
}

pub fn driverFaults(comptime W: type) !void {
    if (gpu.impl != .port) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var win = try W.open(alloc, 320, 200);
    defer win.close();

    var loop: frame_loop.FrameLoop = .{};
    var hook: Hook = .{ .loop = &loop };
    win.setMetricsHook(Hook.onMetrics, &hook);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try win.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: DirtyGate = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = DirtyGate.frame, .on_tick = DirtyGate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 60_000 });
    try loop.start();
    defer loop.stop();
    defer gpu.fault.reset();
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    sync.sleepMs(100);
    _ = surfaceProblems(&loop);

    // The driver says the swapchain is out of date, then that the surface is lost: each time the loop reconfigures and retries.
    for ([_]gpu.fault.AcquireFailure{ .out_of_date, .surface_lost }, 2..) |how, n| {
        gpu.fault.reset();
        gpu.fault.failVk(.{ .acquire = how }, 0);
        gate.dirty.store(true, .release);
        loop.wake();
        try std.testing.expect(waitFrames(&loop, n, 10_000));
        try std.testing.expect(gpu.fault.vkInjected());
        const seen = surfaceProblems(&loop);
        try std.testing.expectEqual(@as(usize, @intFromBool(how == .out_of_date)), seen.outdated);
        try std.testing.expectEqual(@as(usize, @intFromBool(how == .surface_lost)), seen.lost);
    }

    // The present is rejected as out of date: that frame is gone, and the next one is acquired after a reconfigure.
    gpu.fault.reset();
    gpu.fault.failVk(.present, 0);
    gate.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, 4, 10_000));
    try std.testing.expect(gpu.fault.vkInjected());
    gate.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, 5, 10_000));
    try std.testing.expectEqual(@as(usize, 1), surfaceProblems(&loop).outdated);

    sync.sleepMs(200);
    try std.testing.expectEqual(@as(u64, 5), loop.frameCount());
}

/// An idle tick that counts the ticks that came with a frame owed.
const ForcedGate = struct {
    forced: std.atomic.Value(u32) = .init(0),
    fn tick(p: ?*anyopaque, t: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *ForcedGate = @ptrCast(@alignCast(p.?));
        if (t.forced) _ = self.forced.fetchAdd(1, .monotonic);
        return .idle;
    }
    fn frame(_: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
        return clearFrame(null, f);
    }
};

/// `FrameLoop.invalidate` on an idle loop yields exactly one forced frame, from the window thread and from another one. (That calls
/// made before the render thread runs coalesce is `Mailbox`'s own test: here the thread may well run between two calls.)
pub fn invalidates(comptime W: type) !void {
    const alloc = std.testing.allocator;
    var win = try W.open(alloc, 320, 200);
    defer win.close();

    var loop: frame_loop.FrameLoop = .{};
    var hook: Hook = .{ .loop = &loop };
    win.setMetricsHook(Hook.onMetrics, &hook);
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try win.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: ForcedGate = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = ForcedGate.frame, .on_tick = ForcedGate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 60_000 });
    try loop.start();
    defer loop.stop();

    // The fresh swapchain owes the first frame, and a driver may owe one more (a suboptimal present reconfigures); then the idle
    // answer holds the loop still.
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    var frames = loop.frameCount();
    for (0..20) |_| {
        sync.sleepMs(300);
        if (loop.frameCount() == frames) break;
        frames = loop.frameCount();
    }
    try std.testing.expectEqual(frames, loop.frameCount());
    const forced = gate.forced.load(.acquire);

    loop.invalidate();
    try std.testing.expect(waitFrames(&loop, frames + 1, 10_000));
    sync.sleepMs(300);
    try std.testing.expectEqual(frames + 1, loop.frameCount());
    try std.testing.expectEqual(forced + 1, gate.forced.load(.acquire));

    // And again from another thread: the loop sleeps in a 60 s idle wait, so only the invalidate can have woken it.
    const t = try std.Thread.spawn(.{}, frame_loop.FrameLoop.invalidate, .{&loop});
    t.join();
    try std.testing.expect(waitFrames(&loop, frames + 2, 10_000));
    sync.sleepMs(300);
    try std.testing.expectEqual(frames + 2, loop.frameCount());
    try std.testing.expectEqual(forced + 2, gate.forced.load(.acquire));
}
