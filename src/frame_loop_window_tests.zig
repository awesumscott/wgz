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
const Headless = @import("headless.zig");
const input = @import("wgz_input");
const frame_loop = @import("frame_loop.zig");
const sync = @import("wgz_input").sync;
const surface = @import("surface.zig");

/// How the loop under test is driven: `.spawned` is `FrameLoop.start` (the loop's own thread), `.caller` is `FrameLoop.run` on a
/// thread the test starts for it (so the test thread stays free to pump the window, as a host's window thread does).
pub const Mode = enum { spawned, caller };

/// Starts and ends a loop in either mode; `end` is idempotent.
pub const Runner = struct {
    helper: ?std.Thread = null,

    fn go(loop: *frame_loop.FrameLoop) void {
        loop.run() catch {};
    }

    /// Starts the loop and returns once it is running.
    pub fn begin(self: *Runner, loop: *frame_loop.FrameLoop, mode: Mode) !void {
        switch (mode) {
            .spawned => try loop.start(),
            .caller => {
                self.helper = try std.Thread.spawn(.{}, go, .{loop});
                const t0 = sync.nowNs();
                while (!loop.isRunning()) {
                    if (sync.nowNs() - t0 > 5_000_000_000) return error.Timeout;
                    sync.sleepMs(1);
                }
            },
        }
    }

    /// Stops the loop and waits for it to finish.
    pub fn end(self: *Runner, loop: *frame_loop.FrameLoop) void {
        loop.stop();
        if (self.helper) |t| t.join();
        self.helper = null;
    }
};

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

/// Waits until an idle-gated loop has nothing in flight and nothing owed, and returns the frames presented by then. A tick that declined
/// to draw while no frame was owed (`skippedCount` rose) proves that every frame before it has been presented; a frame count that
/// has not moved across such a tick therefore cannot move again without a new cause. It counts events rather than elapsed time, so a
/// slow machine only makes it take longer. The loop needs an `on_tick` that answers `.idle` or `.poll` when nothing is dirty.
pub fn settle(loop: *frame_loop.FrameLoop, deadline_ms: u64) !u64 {
    const t0 = sync.nowNs();
    while (sync.nowNs() - t0 < deadline_ms * 1_000_000) {
        const f = loop.frameCount();
        const s = loop.skippedCount();
        loop.wake();
        while (loop.skippedCount() == s and sync.nowNs() - t0 < deadline_ms * 1_000_000) sync.sleepMs(1);
        if (loop.skippedCount() != s and loop.frameCount() == f) return f;
    }
    return error.Timeout;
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

pub fn renders(comptime W: type, comptime mode: Mode) !void {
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
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = clearFrame, .input = win.queue() });
    var runner: Runner = .{};
    try runner.begin(&loop, mode);
    defer runner.end(&loop);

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

    runner.end(&loop);
    try std.testing.expect(!loop.isRunning());
    var saw_stopped = false;
    while (loop.pollEvent()) |ev| if (ev == .stopped) {
        saw_stopped = true;
    };
    try std.testing.expect(saw_stopped);
}

/// `FrameLoop.deinit` detaches the loop from the window's input queue, so the loop can be freed while the window lives on and
/// pushes (a resize publishes `metrics`): the pushes after it must not wake the freed loop.
pub fn freedBeforeWindow(comptime W: type) !void {
    const alloc = std.testing.allocator;
    var win = try W.open(alloc, 320, 200);
    defer win.close();

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try win.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    const loop = try alloc.create(frame_loop.FrameLoop);
    loop.* = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = clearFrame, .input = win.queue() });
    try loop.start();
    try std.testing.expect(waitFrames(loop, 1, 10_000));
    loop.deinit();
    try std.testing.expectEqual(@as(?*sync.Waker, null), win.queue().waker.load(.acquire));
    alloc.destroy(loop);

    // The window goes on: a resize pushes its metrics into the queue the freed loop was woken by.
    const before = win.queue().pushedTotal();
    win.resize(400, 240);
    const t0 = sync.nowNs();
    while (win.queue().pushedTotal() == before and sync.nowNs() - t0 < 5_000_000_000) {
        _ = win.pump();
        sync.sleepMs(5);
    }
    try std.testing.expect(win.queue().pushedTotal() > before);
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

pub fn idles(comptime W: type, comptime mode: Mode) !void {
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
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: Gate = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = Gate.frame, .on_tick = Gate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 1000, .poll_ms = 20 });
    var runner: Runner = .{};
    try runner.begin(&loop, mode);
    defer runner.end(&loop);

    // The first frame is owed (fresh swapchain); after it the idle answer holds the loop still.
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    const frames0 = try settle(&loop, 10_000);
    const ticks0 = gate.ticks.load(.acquire);
    const idle_start = sync.nowNs();
    sync.sleepMs(600);
    const idle_ns: u64 = @intCast(sync.nowNs() - idle_start);
    try std.testing.expectEqual(frames0, loop.frameCount());
    // idle_ms is 1 s: one safety tick per second of the window the host measured, plus one for a wait already running. Counted
    // from the measured length, a slow sleep under load cannot fail it.
    const idle_ticks = gate.ticks.load(.acquire) - ticks0;
    const max_idle_ticks: u64 = idle_ns / 1_000_000_000 + 1;
    if (idle_ticks > max_idle_ticks) {
        std.debug.print("idle loop ticked {d} times in {d} ms, at most {d} allowed\n", .{ idle_ticks, idle_ns / 1_000_000, max_idle_ticks });
        return error.TestUnexpectedResult;
    }

    // A posted command wakes the sleeper immediately.
    const t1 = gate.ticks.load(.acquire);
    var called = std.atomic.Value(bool).init(false);
    try std.testing.expect(loop.post(.{ .call = .{ .func = markCalled, .ctx = &called } }));
    // Wait on the condition, not a fixed pause: under kcov the loop thread can be slow to get scheduled.
    const t_call = sync.nowNs();
    while ((!called.load(.acquire) or gate.ticks.load(.acquire) <= t1) and sync.nowNs() - t_call < 5_000_000_000) sync.sleepMs(2);
    try std.testing.expect(called.load(.acquire));
    try std.testing.expect(gate.ticks.load(.acquire) > t1);
    try std.testing.expectEqual(frames0, loop.frameCount());

    // Polling ticks keep coming without frames.
    gate.answer.store(2, .release);
    loop.wake();
    const t2 = gate.ticks.load(.acquire);
    // poll_ms is 20, so five ticks take about 100 ms; the deadline is generous so that load cannot fail it, while a loop that
    // idled instead (one tick a second) still would.
    const poll_start = sync.nowNs();
    while (gate.ticks.load(.acquire) - t2 < 5 and sync.nowNs() - poll_start < 5_000_000_000) sync.sleepMs(2);
    const poll_ticks = gate.ticks.load(.acquire) - t2;
    if (poll_ticks < 5) {
        std.debug.print("polling loop made {d} ticks in {d} ms, at least 5 wanted\n", .{ poll_ticks, @divTrunc(sync.nowNs() - poll_start, 1_000_000) });
        return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(frames0, loop.frameCount());

    // Render answers draw frames again.
    gate.answer.store(0, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, frames0 + 2, 10_000));

    // A resize owes a frame even when the tick says idle.
    gate.answer.store(1, .release);
    // Two ticks after the switch have certainly read the idle answer, so no frame is still in flight when f1 is taken.
    const t_sw = gate.ticks.load(.acquire);
    loop.wake();
    const sw_start = sync.nowNs();
    while (gate.ticks.load(.acquire) < t_sw + 2 and sync.nowNs() - sw_start < 5_000_000_000) sync.sleepMs(2);
    try std.testing.expect(gate.ticks.load(.acquire) >= t_sw + 2);
    const f1 = loop.frameCount();
    win.resize(400, 240);
    const t0 = sync.nowNs();
    while (sync.nowNs() - t0 < 10_000_000_000 and loop.frameCount() <= f1) {
        _ = win.pump();
        sync.sleepMs(5);
    }
    try std.testing.expect(loop.frameCount() > f1);
    try std.testing.expect(loop.skippedCount() > 0);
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

pub fn retriesOwed(comptime W: type, comptime mode: Mode) !void {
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
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: DirtyGate = .{};
    // idle_ms is a minute: only a wake or the owed-frame retry can produce the frame inside the deadline.
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = DirtyGate.frame, .on_tick = DirtyGate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 60_000 });
    var runner: Runner = .{};
    try runner.begin(&loop, mode);
    defer runner.end(&loop);
    defer gpu.fault.reset();
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    _ = try settle(&loop, 10_000);

    // The acquire after the next tick answer times out (as it does for an occluded window or a busy GPU).
    gpu.fault.reset();
    gpu.fault.failNextOf(.surface_acquire);
    gate.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, 2, 10_000));
    try std.testing.expect(gpu.fault.injected());
    try std.testing.expectEqual(gpu.fault.Kind.surface_acquire, gpu.fault.injectedKind());

    // The acquire succeeds but the view of the texture cannot be created: the frame is still owed.
    _ = try settle(&loop, 10_000);
    gpu.fault.reset();
    gpu.fault.failNextOf(.texture_view);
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
    try std.testing.expectEqual(@as(u64, 3), try settle(&loop, 10_000));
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

pub fn driverFaults(comptime W: type, comptime mode: Mode) !void {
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
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: DirtyGate = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = DirtyGate.frame, .on_tick = DirtyGate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 60_000 });
    var runner: Runner = .{};
    try runner.begin(&loop, mode);
    defer runner.end(&loop);
    defer gpu.fault.reset();
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    _ = try settle(&loop, 10_000);
    _ = surfaceProblems(&loop);

    // The driver says the swapchain is out of date, then that the surface is lost: each time the loop reconfigures and retries.
    for ([_]gpu.fault.AcquireFailure{ .out_of_date, .surface_lost }, 2..) |how, n| {
        _ = try settle(&loop, 10_000);
        gpu.fault.reset();
        gpu.fault.failDriver(.{ .acquire = how }, 0);
        gate.dirty.store(true, .release);
        loop.wake();
        try std.testing.expect(waitFrames(&loop, n, 10_000));
        try std.testing.expect(gpu.fault.driverInjected());
        const seen = surfaceProblems(&loop);
        try std.testing.expectEqual(@as(usize, @intFromBool(how == .out_of_date)), seen.outdated);
        try std.testing.expectEqual(@as(usize, @intFromBool(how == .surface_lost)), seen.lost);
    }

    // Vulkan rejects the present as out of date: that frame is gone, and the next one is acquired after a reconfigure. DXGI
    // never says out of date: on D3D12 the fault is a device removed once the present is made, which loses the device.
    _ = try settle(&loop, 10_000);
    gpu.fault.reset();
    gpu.fault.failDriver(.present, 0);
    gate.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, 4, 10_000));
    try std.testing.expect(gpu.fault.driverInjected());
    if (adapter.info().backend == .d3d12) return;
    gate.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitFrames(&loop, 5, 10_000));
    try std.testing.expectEqual(@as(usize, 1), surfaceProblems(&loop).outdated);

    try std.testing.expectEqual(@as(u64, 5), try settle(&loop, 10_000));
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
pub fn invalidates(comptime W: type, comptime mode: Mode) !void {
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
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var gate: ForcedGate = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = ForcedGate.frame, .on_tick = ForcedGate.tick, .userdata = &gate, .input = win.queue(), .idle_ms = 60_000 });
    var runner: Runner = .{};
    try runner.begin(&loop, mode);
    defer runner.end(&loop);

    // The fresh swapchain owes the first frame, and a driver may owe one more (a suboptimal present reconfigures); then the idle
    // answer holds the loop still.
    try std.testing.expect(waitFrames(&loop, 1, 10_000));
    const frames = try settle(&loop, 10_000);
    var forced: u64 = gate.forced.load(.acquire);
    // The owed frame's tick is forced once per acquire: an acquire the presentation engine lets time out (a compositor slower
    // than the bound, as a locked session's is) is retried with another forced tick, and still yields one frame.
    defer gpu.fault.reset();
    gpu.fault.reset();

    loop.invalidate();
    try std.testing.expect(waitFrames(&loop, frames + 1, 10_000));
    try std.testing.expectEqual(frames + 1, try settle(&loop, 10_000));
    forced += gpu.fault.createdOf(.surface_acquire);
    try std.testing.expectEqual(forced, @as(u64, gate.forced.load(.acquire)));

    // And again from another thread: the loop sleeps in a 60 s idle wait, so only the invalidate can have woken it.
    gpu.fault.reset();
    const t = try std.Thread.spawn(.{}, frame_loop.FrameLoop.invalidate, .{&loop});
    t.join();
    try std.testing.expect(waitFrames(&loop, frames + 2, 10_000));
    try std.testing.expectEqual(frames + 2, try settle(&loop, 10_000));
    try std.testing.expect(gpu.fault.createdOf(.surface_acquire) >= 1);
    try std.testing.expectEqual(forced + gpu.fault.createdOf(.surface_acquire), @as(u64, gate.forced.load(.acquire)));
}

/// A tick and a frame that fail when told to, and a command handler that counts.
const Probe = struct {
    tick_fails: std.atomic.Value(bool) = .init(false),
    frame_fails: std.atomic.Value(bool) = .init(false),
    dirty: std.atomic.Value(bool) = .init(false),
    commands: std.atomic.Value(u32) = .init(0),
    last_command: std.atomic.Value(u64) = .init(0),

    fn tick(p: ?*anyopaque, _: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *Probe = @ptrCast(@alignCast(p.?));
        if (self.tick_fails.swap(false, .acq_rel)) return error.TickFailed;
        return if (self.dirty.swap(false, .acq_rel)) .render else .idle;
    }
    fn frame(p: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
        const self: *Probe = @ptrCast(@alignCast(p.?));
        if (self.frame_fails.swap(false, .acq_rel)) return error.FrameFailed;
        return clearFrame(null, f);
    }
    fn command(p: ?*anyopaque, _: *frame_loop.FrameLoop, tag: u32, a: u64, b: u64) void {
        const self: *Probe = @ptrCast(@alignCast(p.?));
        self.last_command.store(@as(u64, tag) << 32 | a + b, .release);
        _ = self.commands.fetchAdd(1, .acq_rel);
    }
};

/// Polls the loop's events until `want` accepts one (the others are dropped) or `deadline_ms` has passed.
fn waitEvent(loop: *frame_loop.FrameLoop, comptime want: fn (frame_loop.Event) bool, deadline_ms: u64) bool {
    const t0 = sync.nowNs();
    while (sync.nowNs() - t0 < deadline_ms * 1_000_000) {
        while (loop.pollEvent()) |ev| if (want(ev)) return true;
        sync.sleepMs(5);
    }
    return false;
}

const Want = struct {
    fn presentMode(ev: frame_loop.Event) bool {
        return ev == .reconfigured and ev.reconfigured.reason == .present_mode;
    }
    fn tickError(ev: frame_loop.Event) bool {
        return ev == .frame_error and std.mem.eql(u8, ev.frame_error, "TickFailed");
    }
    fn frameError(ev: frame_loop.Event) bool {
        return ev == .frame_error and std.mem.eql(u8, ev.frame_error, "FrameFailed");
    }
    fn gpuError(ev: frame_loop.Event) bool {
        // `gpuMessage` borrows from the event it is called on, so call it on one that outlives the comparison.
        const e = ev;
        return e == .gpu_error and e.gpu_error.kind == .validation and std.mem.eql(u8, e.gpuMessage(), "bad thing");
    }
    fn restored(ev: frame_loop.Event) bool {
        return ev == .reconfigured and ev.reconfigured.width == 320 and ev.reconfigured.height == 200 and ev.reconfigured.reason == .resize;
    }
    fn surfaceFailed(ev: frame_loop.Event) bool {
        return ev == .surface_problem and ev.surface_problem == .failed;
    }
};

/// The loop's host interface: a present mode command, a user command, a failing tick and a failing frame (each reported, and the
/// frame still presented), a device error forwarded as an event, and a window sized to nothing and back.
pub fn commandsAndErrors(comptime W: type, comptime mode: Mode) !void {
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
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var probe: Probe = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = Probe.frame, .on_tick = Probe.tick, .on_command = Probe.command, .userdata = &probe, .input = win.queue(), .idle_ms = 60_000 });
    var runner: Runner = .{};
    try runner.begin(&loop, mode);
    defer runner.end(&loop);
    try std.testing.expect(waitFrames(&loop, 1, 10_000));

    try std.testing.expect(loop.post(.{ .set_present_mode = .fifo }));
    try std.testing.expect(waitEvent(&loop, Want.presentMode, 10_000));

    try std.testing.expect(loop.post(.{ .user = .{ .tag = 7, .a = 1, .b = 2 } }));
    const t0 = sync.nowNs();
    while (probe.commands.load(.acquire) == 0 and sync.nowNs() - t0 < 10_000_000_000) sync.sleepMs(5);
    try std.testing.expectEqual(@as(u32, 1), probe.commands.load(.acquire));
    try std.testing.expectEqual(@as(u64, 7) << 32 | 3, probe.last_command.load(.acquire));

    // A tick that fails is reported and the frame is drawn anyway; so is one whose frame callback fails.
    var frames = loop.frameCount();
    probe.tick_fails.store(true, .release);
    loop.wake();
    try std.testing.expect(waitEvent(&loop, Want.tickError, 10_000));
    try std.testing.expect(waitFrames(&loop, frames + 1, 10_000));
    frames = loop.frameCount();
    probe.frame_fails.store(true, .release);
    probe.dirty.store(true, .release);
    loop.wake();
    try std.testing.expect(waitEvent(&loop, Want.frameError, 10_000));
    try std.testing.expect(waitFrames(&loop, frames + 1, 10_000));

    frame_loop.FrameLoop.gpuErrorCallback(.validation, "bad thing", &loop);
    try std.testing.expect(waitEvent(&loop, Want.gpuError, 10_000));

    // A minimised window has no swapchain; restoring it makes one at the old size and a frame is owed again.
    // The size slot is latest-wins, so the restore must wait until the loop has taken the 0 x 0 out of it.
    loop.resize(.{ .width = 0, .height = 0 });
    const t_slot = sync.nowNs();
    while (loop.mailbox.metricsPending() and sync.nowNs() - t_slot < 10_000_000_000) sync.sleepMs(1);
    try std.testing.expect(!loop.mailbox.metricsPending());
    frames = loop.frameCount();
    loop.resize(.{ .width = 320, .height = 200 });
    try std.testing.expect(waitEvent(&loop, Want.restored, 10_000));
    try std.testing.expect(waitFrames(&loop, frames + 1, 10_000));
}

/// A swapchain the surface cannot make (a usage it lacks) leaves the surface unconfigured: every acquire fails, which the loop
/// reports as a problem and retries from a clean configure, without spinning (port only: wgpu-native aborts on the invalid usage).
pub fn unconfigurable(comptime W: type, comptime mode: Mode) !void {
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
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = clearFrame, .usage = .{ .storage_binding = true }, .input = win.queue() });
    var runner: Runner = .{};
    try runner.begin(&loop, mode);
    defer runner.end(&loop);
    try std.testing.expect(waitEvent(&loop, Want.surfaceFailed, 10_000));
    try std.testing.expectEqual(@as(u64, 0), loop.frameCount());
}

/// Records which thread ran each callback.
const Tids = struct {
    tick_tid: std.atomic.Value(u64) = .init(0),
    frame_tid: std.atomic.Value(u64) = .init(0),
    command_tid: std.atomic.Value(u64) = .init(0),
    closure_tid: std.atomic.Value(u64) = .init(0),
    /// The thread every callback must run on (0: not checked).
    expected: std.atomic.Value(u64) = .init(0),
    /// Calls on another thread than `expected`, over every call of every kind.
    wrong: std.atomic.Value(u32) = .init(0),
    fn tid() u64 {
        return @intCast(std.Thread.getCurrentId());
    }
    fn note(self: *Tids, slot: *std.atomic.Value(u64)) void {
        slot.store(tid(), .release);
        const want = self.expected.load(.acquire);
        if (want != 0 and want != tid()) _ = self.wrong.fetchAdd(1, .monotonic);
    }
    fn tick(p: ?*anyopaque, _: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *Tids = @ptrCast(@alignCast(p.?));
        self.note(&self.tick_tid);
        return .render;
    }
    fn onFrame(p: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
        const self: *Tids = @ptrCast(@alignCast(p.?));
        self.note(&self.frame_tid);
        return clearFrame(null, f);
    }
    fn onCommand(p: ?*anyopaque, _: *frame_loop.FrameLoop, _: u32, _: u64, _: u64) void {
        const self: *Tids = @ptrCast(@alignCast(p.?));
        self.note(&self.command_tid);
    }
    fn onClosure(p: ?*anyopaque, _: *frame_loop.FrameLoop) void {
        const self: *Tids = @ptrCast(@alignCast(p.?));
        self.note(&self.closure_tid);
    }
};

/// A thread other than the one inside `run`: posts work, checks what `run` and `start` do while it runs, then stops the loop.
const Driver = struct {
    loop: *frame_loop.FrameLoop,
    tids: *Tids,
    tid: std.atomic.Value(u64) = .init(0),
    run_again: ?anyerror = null,
    start_again: ?anyerror = null,
    saw_started: bool = false,
    saw_stopped: bool = false,
    ok: bool = false,

    fn go(self: *Driver) void {
        self.tid.store(Tids.tid(), .release);
        const l = self.loop;
        // Whatever path leaves this function, the loop is stopped: a test that fails must not leave `run` blocking the test thread.
        defer l.stop();
        if (!waitFrames(l, 2, 10_000)) return;
        _ = l.post(.{ .call = .{ .func = Tids.onClosure, .ctx = self.tids } });
        _ = l.post(.{ .user = .{ .tag = 1 } });
        l.invalidate();
        l.resize(.{ .width = 240, .height = 150 });
        const t0 = sync.nowNs();
        while (sync.nowNs() - t0 < 10_000_000_000) {
            if (self.tids.closure_tid.load(.acquire) != 0 and self.tids.command_tid.load(.acquire) != 0) break;
            sync.sleepMs(2);
        }
        l.run() catch |e| {
            self.run_again = e;
        };
        l.start() catch |e| {
            self.start_again = e;
        };
        l.stop();
        while (l.pollEvent()) |ev| switch (ev) {
            .started => self.saw_started = true,
            .stopped => self.saw_stopped = true,
            else => {},
        };
        self.ok = true;
    }
};

/// `FrameLoop.run` on the calling thread: every callback runs on it, another thread posts, resizes and stops it, `run` returns
/// once stopped, and a second `run` or `start` while it runs is refused.
pub fn callerThread(comptime W: type) !void {
    const alloc = std.testing.allocator;
    var win = try W.open(alloc, 320, 200);
    defer win.close();

    var loop: frame_loop.FrameLoop = .{};
    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try win.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(Headless.adapterOptions());
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;

    var tids: Tids = .{};
    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = win.metrics(), .on_frame = Tids.onFrame, .on_tick = Tids.tick, .on_command = Tids.onCommand, .userdata = &tids, .input = win.queue() });
    var driver: Driver = .{ .loop = &loop, .tids = &tids };
    tids.expected.store(Tids.tid(), .release);
    const t = try std.Thread.spawn(.{}, Driver.go, .{&driver});

    try loop.run();
    t.join();

    const me = Tids.tid();
    try std.testing.expect(driver.ok);
    try std.testing.expect(driver.tid.load(.acquire) != me);
    try std.testing.expectEqual(me, tids.tick_tid.load(.acquire));
    try std.testing.expectEqual(me, tids.frame_tid.load(.acquire));
    try std.testing.expectEqual(me, tids.command_tid.load(.acquire));
    try std.testing.expectEqual(me, tids.closure_tid.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), tids.wrong.load(.acquire));
    try std.testing.expect(loop.frameCount() >= 2);
    try std.testing.expect(!loop.isRunning());
    try std.testing.expectEqual(@as(?anyerror, error.AlreadyRunning), driver.run_again);
    try std.testing.expectEqual(@as(?anyerror, error.AlreadyRunning), driver.start_again);
    try std.testing.expect(driver.saw_started and driver.saw_stopped);

    // The loop can run again on this thread after a stop.
    const t2 = try std.Thread.spawn(.{}, struct {
        fn f(l: *frame_loop.FrameLoop) void {
            _ = waitFrames(l, l.frameCount() + 1, 10_000);
            l.stop();
        }
    }.f, .{&loop});
    try loop.run();
    t2.join();
    try std.testing.expect(!loop.isRunning());
}

/// A window, its surface and a device, open for the duration of a test (`open` in place: the metrics hook points at `loop`).
fn Env(comptime W: type) type {
    return struct {
        win: W = undefined,
        loop: frame_loop.FrameLoop = .{},
        hook: Hook = undefined,
        instance: gpu.Instance = undefined,
        surf: surface.Surface = undefined,
        adapter: gpu.Adapter = undefined,
        device: gpu.Device = undefined,
        fmt: gpu.TextureFormat = undefined,

        const Self = @This();

        fn open(self: *Self) !void {
            self.win = try W.open(std.testing.allocator, 320, 200);
            errdefer self.win.close();
            self.hook = .{ .loop = &self.loop };
            self.win.setMetricsHook(Hook.onMetrics, &self.hook);
            self.instance = try gpu.Instance.init();
            errdefer self.instance.deinit();
            self.surf = try self.win.createSurface(self.instance);
            errdefer self.surf.deinit();
            self.adapter = try self.instance.requestAdapter(Headless.adapterOptions());
            errdefer self.adapter.deinit();
            self.device = try self.adapter.requestDevice(self.instance, .{ .on_error = frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &self.loop });
            errdefer self.device.deinit();
            self.fmt = self.surf.preferredFormat(self.adapter) orelse return error.NoFormat;
        }

        fn close(self: *Self) void {
            self.device.deinit();
            self.adapter.deinit();
            self.surf.deinit();
            self.instance.deinit();
            self.win.close();
        }

        fn options(self: *Self) frame_loop.Options {
            return .{ .surface = self.surf, .device = self.device, .format = self.fmt, .metrics = self.win.metrics(), .on_frame = clearFrame, .input = self.win.queue() };
        }
    };
}

/// Stop requested while the loop sleeps in a long idle wait: it must wake at once. The tick answers `.idle` and `idle_ms` is a minute,
/// so a stop that did not wake the sleeper takes about a minute; the bound is 5 s, far above any scheduling delay under load.
pub fn stopWakesIdle(comptime W: type, comptime mode: Mode) !void {
    var env: Env(W) = .{};
    try env.open();
    defer env.close();
    var gate: DirtyGate = .{};
    var o = env.options();
    o.on_frame = DirtyGate.frame;
    o.on_tick = DirtyGate.tick;
    o.userdata = &gate;
    o.idle_ms = 60_000;
    env.loop.init(o);
    var runner: Runner = .{};
    try runner.begin(&env.loop, mode);
    defer runner.end(&env.loop);
    try std.testing.expect(waitFrames(&env.loop, 1, 10_000));
    // Settled means a tick has declined to draw, so the loop is now in (or entering) its 60 s sleep.
    _ = try settle(&env.loop, 10_000);
    const s0 = sync.nowNs();
    runner.end(&env.loop);
    const stop_ns: u64 = @intCast(sync.nowNs() - s0);
    if (stop_ns >= 5_000_000_000) {
        std.debug.print("stop took {d} ms from an idle wait of idle_ms 60000\n", .{stop_ns / 1_000_000});
        return error.TestUnexpectedResult;
    }
}

/// Where a host quits the loop from, and how.
const Quit = enum { tick_stop, tick_request_stop, frame_request_stop, closure_stop };

/// A loop that quits itself: `after` ticks (or frames) in, the callback named by `how` stops it.
const Quitter = struct {
    how: Quit,
    after: u32 = 5,
    ticks: std.atomic.Value(u32) = .init(0),
    frames: std.atomic.Value(u32) = .init(0),

    fn tick(p: ?*anyopaque, t: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *Quitter = @ptrCast(@alignCast(p.?));
        const n = self.ticks.fetchAdd(1, .monotonic) + 1;
        if (n == self.after) switch (self.how) {
            .tick_stop => t.loop.stop(),
            .tick_request_stop => t.loop.requestStop(),
            else => {},
        };
        return if (self.how == .frame_request_stop) .render else .poll;
    }
    fn frame(p: ?*anyopaque, f: *frame_loop.Frame) anyerror!void {
        const self: *Quitter = @ptrCast(@alignCast(p.?));
        const n = self.frames.fetchAdd(1, .monotonic) + 1;
        if (self.how == .frame_request_stop and n == self.after) f.loop.requestStop();
        return clearFrame(null, f);
    }
    fn closure(_: ?*anyopaque, l: *frame_loop.FrameLoop) void {
        l.stop();
    }
};

/// The quit path of a host (prism): a callback running on the loop's own thread stops the loop, from `on_tick` with `stop` and with
/// `requestStop`, from `on_frame`, and from a posted closure. The loop must finish (`run` returns, the spawned thread exits), queue
/// `stopped` and no longer be running, in either mode.
pub fn quitsFromCallbacks(comptime W: type, comptime mode: Mode) !void {
    inline for (comptime std.enums.values(Quit)) |how| {
        var env: Env(W) = .{};
        try env.open();
        defer env.close();
        var q: Quitter = .{ .how = how };
        var o = env.options();
        o.on_frame = Quitter.frame;
        o.on_tick = Quitter.tick;
        o.userdata = &q;
        o.poll_ms = 5;
        env.loop.init(o);
        var runner: Runner = .{};
        try runner.begin(&env.loop, mode);
        defer runner.end(&env.loop);
        if (how == .closure_stop) {
            try std.testing.expect(waitFrames(&env.loop, 1, 10_000));
            try std.testing.expect(env.loop.post(.{ .call = .{ .func = Quitter.closure, .ctx = &q } }));
        }
        // The loop ends by itself; wait for the end of the run (the state is idle again), not for a stop of the test's own.
        const t0 = sync.nowNs();
        while (env.loop.mailbox.state.load(.acquire) != .idle and sync.nowNs() - t0 < 20_000_000_000) sync.sleepMs(2);
        try std.testing.expectEqual(frame_loop.RunState.idle, env.loop.mailbox.state.load(.acquire));
        try std.testing.expect(!env.loop.isRunning());
        switch (how) {
            .tick_stop, .tick_request_stop => try std.testing.expectEqual(q.after, q.ticks.load(.acquire)),
            .frame_request_stop => try std.testing.expectEqual(@as(u64, q.after), env.loop.frameCount()),
            .closure_stop => {},
        }
        runner.end(&env.loop); // joins the thread: `run` has returned
        var saw_stopped = false;
        while (env.loop.pollEvent()) |ev| if (ev == .stopped) {
            saw_stopped = true;
        };
        try std.testing.expect(saw_stopped);
    }
}

/// A tick that sets the poll interval and records when it ran and what interval it found.
const Pacer = struct {
    stamps: [32]i96 = undefined,
    seen: [32]u64 = undefined,
    n: std.atomic.Value(u32) = .init(0),
    const first_ns: u64 = 7_000_000;
    const second_ns: u64 = 40_000_000;
    const switch_at = 20;

    fn tick(p: ?*anyopaque, t: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *Pacer = @ptrCast(@alignCast(p.?));
        const i = self.n.load(.monotonic);
        if (i < self.stamps.len) {
            self.stamps[i] = sync.nowNs();
            self.seen[i] = t.poll_ns;
            t.poll_ns = if (i < switch_at) first_ns else second_ns;
            self.n.store(i + 1, .release);
        }
        return .poll;
    }
    fn median(self: *const Pacer, from: usize, to: usize) i96 {
        var d: [32]i96 = undefined;
        for (from..to) |i| d[i - from] = self.stamps[i] - self.stamps[i - 1];
        std.mem.sort(i96, d[0 .. to - from], {}, std.sort.asc(i96));
        return d[(to - from) / 2];
    }
};

/// `Tick.poll_ns`: the tick finds `Options.poll_ms` converted, sets 7 ms, and the polling ticks that follow come at about that pace;
/// it then sets 40 ms and they slow down. Medians with wide bounds: a loaded machine delays ticks but cannot make them early, and
/// `poll_ms` is 500 so an interval that was ignored would fail the upper bound by a wide margin.
pub fn pollPacing(comptime W: type, comptime mode: Mode) !void {
    var env: Env(W) = .{};
    try env.open();
    defer env.close();
    var pacer: Pacer = .{};
    var o = env.options();
    o.on_tick = Pacer.tick;
    o.userdata = &pacer;
    o.poll_ms = 500;
    env.loop.init(o);
    var runner: Runner = .{};
    try runner.begin(&env.loop, mode);
    defer runner.end(&env.loop);
    const t0 = sync.nowNs();
    while (pacer.n.load(.acquire) < pacer.stamps.len and sync.nowNs() - t0 < 30_000_000_000) sync.sleepMs(5);
    try std.testing.expectEqual(@as(u32, pacer.stamps.len), pacer.n.load(.acquire));
    runner.end(&env.loop);

    try std.testing.expectEqual(@as(u64, 500_000_000), pacer.seen[0]);
    try std.testing.expectEqual(Pacer.first_ns, pacer.seen[1]);
    try std.testing.expectEqual(Pacer.second_ns, pacer.seen[Pacer.switch_at + 1]);
    // The first ticks are around the first frame (a fresh swapchain): leave them out.
    const fast = pacer.median(3, Pacer.switch_at);
    const slow = pacer.median(Pacer.switch_at + 2, pacer.stamps.len);
    if (fast < 4_000_000 or fast > 150_000_000 or slow < 30_000_000 or slow > 400_000_000) {
        std.debug.print("poll medians: {d} us at 7 ms, {d} us at 40 ms\n", .{ @divTrunc(fast, 1000), @divTrunc(slow, 1000) });
        return error.TestUnexpectedResult;
    }
}

/// A tick for a minimised window: polls every `poll` while zero-sized and counts those ticks and the close requests it drains.
const Minimised = struct {
    zero_ticks: std.atomic.Value(u32) = .init(0),
    closes: std.atomic.Value(u32) = .init(0),
    forced_while_zero: std.atomic.Value(u32) = .init(0),
    answer: std.atomic.Value(frame_loop.TickResult) = .init(.poll),
    const poll: u64 = 5_000_000;

    fn tick(p: ?*anyopaque, t: *frame_loop.Tick) anyerror!frame_loop.TickResult {
        const self: *Minimised = @ptrCast(@alignCast(p.?));
        if (t.width != 0) return .idle;
        _ = self.zero_ticks.fetchAdd(1, .acq_rel);
        if (t.forced) _ = self.forced_while_zero.fetchAdd(1, .acq_rel);
        if (t.input) |q| while (q.pop()) |ev| if (ev == .close_request) {
            _ = self.closes.fetchAdd(1, .acq_rel);
        };
        t.poll_ns = poll;
        return self.answer.load(.acquire);
    }
};

/// A minimised (zero-sized) window keeps ticking without rendering, so a host still sees a close from the taskbar and its
/// per-iteration work goes on. `idle_ms` is a minute, so ticks that keep coming at a `.poll` answer come from the tick's pacing,
/// and a close request ending a `.render` wait comes from the push's wake. A `.render` answer has no surface to draw on: it renders
/// nothing and does not spin (fewer than 50 ticks in 300 ms against thousands for a loop that did not wait). Restoring the
/// size reconfigures and presents.
pub fn minimisedTicks(comptime W: type, comptime mode: Mode) !void {
    var env: Env(W) = .{};
    try env.open();
    defer env.close();
    var m: Minimised = .{};
    var o = env.options();
    o.on_tick = Minimised.tick;
    o.userdata = &m;
    o.idle_ms = 60_000;
    env.loop.init(o);
    var runner: Runner = .{};
    try runner.begin(&env.loop, mode);
    defer runner.end(&env.loop);
    try std.testing.expect(waitFrames(&env.loop, 1, 10_000));

    env.loop.resize(.{ .width = 0, .height = 0 });
    const t0 = sync.nowNs();
    while (m.zero_ticks.load(.acquire) < 10 and sync.nowNs() - t0 < 10_000_000_000) sync.sleepMs(2);
    try std.testing.expect(m.zero_ticks.load(.acquire) >= 10);
    const frames = env.loop.frameCount();

    m.answer.store(.render, .release);
    env.loop.wake();
    sync.sleepMs(50);
    const before = m.zero_ticks.load(.acquire);
    sync.sleepMs(300);
    try std.testing.expect(m.zero_ticks.load(.acquire) - before < 50);

    try std.testing.expect(env.win.queue().push(.close_request));
    const t1 = sync.nowNs();
    while (m.closes.load(.acquire) == 0 and sync.nowNs() - t1 < 5_000_000_000) sync.sleepMs(2);
    try std.testing.expectEqual(@as(u32, 1), m.closes.load(.acquire));
    try std.testing.expectEqual(frames, env.loop.frameCount());
    try std.testing.expectEqual(@as(u32, 0), m.forced_while_zero.load(.acquire));

    env.loop.resize(.{ .width = 320, .height = 200 });
    try std.testing.expect(waitFrames(&env.loop, frames + 1, 10_000));
}
