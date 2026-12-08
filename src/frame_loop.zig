//! Desktop render-thread frame loop (native only).
//!
//! Zig owns the loop: a render thread (spawned by `FrameLoop.start`, or the caller's own thread inside `FrameLoop.run`) acquires the surface texture, calls the per-frame
//! callback (update + encode + submit) and presents. With `Options.on_tick` the loop is idle-gated: the tick runs the
//! host's update and says whether a frame is due; when it is not, the thread sleeps on the mailbox's `Waker` (woken by
//! `post`, `resize`, `requestStop`, input pushes and `FrameLoop.wake`) instead of acquiring and presenting every vsync. Hosts never touch the GPU surface; they only
//! enqueue work (`post`, `resize`) and drain events (`pollEvent`). Window-system message pumping
//! stays on the window's own thread (see `surface_win32`), which feeds `resize` from its
//! metrics hook.
//!
//! Owed frames: once a tick answers `.render` (or a surface was just (re)configured) a frame is owed until one is
//! presented. A failed acquire (timeout, outdated, lost, failed) or a failed texture view never drops it: the loop
//! retries with a short bounded backoff (1 to 16 ms, interruptible by `wake`/`requestStop`), reconfiguring first when the
//! surface is outdated or lost, and the retry ticks with `Tick.forced` set and renders whatever the tick answers. A host
//! whose tick consumes its dirty state to answer `.render` therefore needs no second wake to get that frame on screen.
//! Wakes are never lost either: `Waker` latches a wake that arrives while the loop is between deciding to idle and sleeping.
//!
//! Pacing: a `.poll` answer sleeps `Tick.poll_ns` (initially `Options.poll_ns`, or `Options.poll_ms` converted), which the tick may change for
//! the following waits, so a host can follow the display's refresh interval.
//!
//! Threading summary:
//! - host/window threads: `start`, `stop`, `post`, `resize`, `pollEvent` (all thread-safe)
//! - render thread: owns the surface, device submission, `on_tick`, `on_frame` and posted closures. It is the thread `start`
//!   spawns, or, with `run`, the thread that called `run`; the two share one loop body, so everything else is identical.
//! - `Mailbox` is the only shared state: bounded command queue, bounded event queue, and a
//!   latest-wins slot for size/DPI so a drag-resize can never overflow or lose its final size.
const std = @import("std");
const gpu = @import("gpu.zig");
const input = @import("wgz_input");
const surface = @import("surface.zig");
const sync = @import("wgz_input").sync;

/// Host to render-thread command. Processed in FIFO order at the top of each frame.
pub const Command = union(enum) {
    /// Changes vsync behaviour (reconfigures the surface).
    set_present_mode: surface.PresentMode,
    /// Runs `func` on the render thread between frames (a "closure": capture state through `ctx`).
    call: struct { func: *const fn (ctx: ?*anyopaque, loop: *FrameLoop) void, ctx: ?*anyopaque },
    /// Opaque tagged command delivered to `Options.on_command`.
    user: struct { tag: u32, a: u64 = 0, b: u64 = 0 },
};

/// Why the surface was reconfigured.
pub const ReconfigureReason = enum { initial, resize, present_mode, outdated, lost, suboptimal };

/// Render-thread to host event.
pub const Event = union(enum) {
    /// The render thread is running.
    started,
    /// The render thread exited cleanly.
    stopped,
    /// The surface was (re)configured at this size.
    reconfigured: struct { width: u32, height: u32, reason: ReconfigureReason },
    /// A frame could not be acquired (informational; the loop recovers by reconfiguring or retrying).
    surface_problem: surface.AcquireStatus,
    /// `on_frame` or a posted closure failed (static error name).
    frame_error: []const u8,
    /// Uncaptured device error, forwarded by `FrameLoop.gpuErrorCallback`.
    gpu_error: struct { kind: gpu.ErrorType, len: u8, msg: [159]u8 },
    /// Event produced by the engine through `Frame.emit`.
    user: struct { tag: u32, a: u64 = 0, b: u64 = 0 },

    /// The message of a `gpu_error` event.
    pub fn gpuMessage(self: *const Event) []const u8 {
        return switch (self.*) {
            .gpu_error => |*g| g.msg[0..g.len],
            else => "",
        };
    }
};

/// Where a loop is in its life. One atomic word, changed only by compare-exchange, so a stop and a claim can never overwrite each
/// other: `idle` to `running` is the claim, `running` to `stopping` is a stop request, and the run ends by storing `idle`.
pub const RunState = enum(u8) { idle, running, stopping };

/// Cross-thread state: command queue, event queue, latest-wins metrics slot and the run flag.
/// Usable without a GPU, so it is unit-tested on every host.
pub const Mailbox = struct {
    commands: sync.BoundedQueue(Command, 256) = .{},
    events: sync.BoundedQueue(Event, 256) = .{},
    state: std.atomic.Value(RunState) = .init(.idle),
    slot_lock: sync.SpinLock = .{},
    slot: ?input.Metrics = null,
    /// Wakes the idle render thread (see `Options.on_tick`).
    waker: sync.Waker = .{},
    /// A frame was asked for (`invalidate`) and not yet taken by the render thread.
    invalid: std.atomic.Value(bool) = .init(false),

    /// Host side: enqueue a command. False when the queue is full (nothing was queued).
    pub fn post(self: *Mailbox, cmd: Command) bool {
        if (!self.commands.push(cmd)) return false;
        self.waker.wake();
        return true;
    }
    /// Host side: owe a frame, whatever the tick says, and wake the render thread. Repeated calls before it runs coalesce.
    pub fn invalidate(self: *Mailbox) void {
        self.invalid.store(true, .release);
        self.waker.wake();
    }
    /// Render side: whether a frame was asked for since the last call, consuming it.
    pub fn takeInvalid(self: *Mailbox) bool {
        return self.invalid.swap(false, .acq_rel);
    }
    /// Host side: publish the latest size/DPI; earlier unconsumed values are superseded.
    pub fn resize(self: *Mailbox, m: input.Metrics) void {
        {
            self.slot_lock.lock();
            defer self.slot_lock.unlock();
            self.slot = m;
        }
        self.waker.wake();
    }
    /// Host side: next event, if any.
    pub fn pollEvent(self: *Mailbox) ?Event {
        return self.events.pop();
    }
    /// Render side: next command.
    pub fn nextCommand(self: *Mailbox) ?Command {
        return self.commands.pop();
    }
    /// Whether a published size/DPI has not been taken by the render side yet.
    pub fn metricsPending(self: *Mailbox) bool {
        self.slot_lock.lock();
        defer self.slot_lock.unlock();
        return self.slot != null;
    }
    /// Render side: takes the pending size/DPI, if one was published since the last call.
    pub fn takeMetrics(self: *Mailbox) ?input.Metrics {
        self.slot_lock.lock();
        defer self.slot_lock.unlock();
        defer self.slot = null;
        return self.slot;
    }
    /// Render side (or any thread): publish an event. False when the queue is full.
    pub fn emit(self: *Mailbox, ev: Event) bool {
        return self.events.push(ev);
    }
};

/// What `Options.on_frame` receives each frame.
pub const Frame = struct {
    loop: *FrameLoop,
    device: gpu.Device,
    queue: gpu.Queue,
    /// Texture to render into (view covers the whole surface texture).
    texture: gpu.Texture,
    view: gpu.TextureView,
    format: gpu.TextureFormat,
    width: u32,
    height: u32,
    /// UI scale (dpi / 96 on Windows, devicePixelRatio on the web).
    scale: f32,
    /// Frames presented so far (0 for the first).
    index: u64,
    /// Seconds since the loop started, and since the previous frame.
    time_s: f64,
    dt_s: f64,
    /// The window's input queue when `Options.input` was given; drain it here.
    input: ?*input.InputQueue,

    /// Publishes an engine event to the host.
    pub fn emit(self: *const Frame, tag: u32, a: u64, b: u64) void {
        _ = self.loop.mailbox.emit(.{ .user = .{ .tag = tag, .a = a, .b = b } });
    }
};

/// What `Options.on_tick` receives before each frame decision.
pub const Tick = struct {
    loop: *FrameLoop,
    /// The surface size. 0 while the window is minimised (zero-sized): the tick still runs, at its `.poll` pacing or on wakes, but
    /// nothing is rendered whatever it answers, and `forced` is false; restoring the size reconfigures and owes a frame.
    width: u32,
    height: u32,
    /// UI scale (dpi / 96 on Windows, devicePixelRatio on the web).
    scale: f32,
    /// Seconds since the previous tick. Large after an idle spell: clamp it before animating.
    dt_s: f64,
    /// The window's input queue when `Options.input` was given; drain it here.
    input: ?*input.InputQueue,
    /// A frame is owed whatever the answer (the surface was just (re)configured, `FrameLoop.invalidate` was called, or the last frame
    /// did not complete: its acquire or view failed and it is being retried).
    forced: bool,
    /// The sleep after a `.poll` answer, in nanoseconds: `Options.poll_ns`, or `Options.poll_ms` converted. A tick may set it, and the
    /// loop uses the new value for this wait and the ones after it (until a tick sets another), so a host can pace the loop by the
    /// display's refresh interval (`Metrics.refresh_ns`) and follow it to another monitor. Clamped to `min_poll_ns` .. `max_poll_ns`.
    poll_ns: u64,
};

/// The shortest `Tick.poll_ns` the loop honours; below it a tick would turn the poll sleep into a spin.
pub const min_poll_ns: u64 = 100_000;
/// The longest `Tick.poll_ns` the loop honours.
pub const max_poll_ns: u64 = 1_000_000_000;

/// What a tick decided (shared with the web host).
pub const TickResult = @import("tick.zig").TickResult;

/// Per-iteration update. Runs on the render thread before the surface is acquired; its answer gates the frame.
pub const TickFn = *const fn (userdata: ?*anyopaque, tick: *Tick) anyerror!TickResult;

/// Frame callback: update, encode and submit. Errors are reported as `frame_error` events.
pub const FrameFn = *const fn (userdata: ?*anyopaque, frame: *Frame) anyerror!void;
/// Handler for `Command.user`, run on the render thread.
pub const CommandFn = *const fn (userdata: ?*anyopaque, loop: *FrameLoop, tag: u32, a: u64, b: u64) void;

/// Loop configuration.
pub const Options = struct {
    surface: surface.Surface,
    device: gpu.Device,
    format: gpu.TextureFormat,
    /// Initial size/DPI (use the window's current metrics).
    metrics: input.Metrics,
    present_mode: surface.PresentMode = .fifo,
    /// Usage of the surface textures; add `copy_dst` to copy a frame rendered elsewhere into the window (pixel capture).
    usage: gpu.TextureUsage = .{ .render_attachment = true },
    on_frame: FrameFn,
    /// Idle gate. When set, the loop calls it every iteration and only acquires, renders and presents when it answers
    /// `.render` (or a frame is owed after a reconfigure). When null the loop renders every iteration (every vsync).
    on_tick: ?TickFn = null,
    /// Longest sleep after an `.idle` answer, and while the window is zero-sized: a safety net for wakes that never came.
    idle_ms: u32 = 250,
    /// Sleep after a `.poll` answer, in whole milliseconds. Ignored when `poll_ns` is not 0.
    poll_ms: u32 = 33,
    /// Sleep after a `.poll` answer, in nanoseconds, when not 0 (it overrides `poll_ms`): the initial value of `Tick.poll_ns`, which
    /// a tick can change for the waits that follow. A host pacing by the display sets it from `Metrics.refresh_ns`.
    poll_ns: u64 = 0,
    on_command: ?CommandFn = null,
    userdata: ?*anyopaque = null,
    /// Window input queue exposed to `on_frame` (does not change who may drain it).
    input: ?*input.InputQueue = null,
};

/// The render loop. Create with `var loop: FrameLoop = .{}`, then `init`, `start`; the address must
/// stay fixed while running. `gpuErrorCallback` may be handed to the device before `init`.
pub const FrameLoop = struct {
    mailbox: Mailbox = .{},
    opts: Options = undefined,
    thread: ?std.Thread = null,
    /// The thread inside the loop body while a run owns the loop (0 otherwise), so `stop` called from it does not wait for itself.
    run_tid: std.atomic.Value(u64) = .init(0),
    frames: std.atomic.Value(u64) = .init(0),
    /// Iterations whose tick declined to draw.
    skipped: std.atomic.Value(u64) = .init(0),
    queue: gpu.Queue = undefined,
    /// The input queue whose pushes wake the loop (`Options.input` at the last `init`), detached again by `deinit`.
    woken_by: ?*input.InputQueue = null,

    /// Stores the options and attaches the loop's waker to `Options.input` (moving it off the queue an earlier `init` gave). No
    /// GPU work happens until `start`.
    pub fn init(self: *FrameLoop, opts: Options) void {
        self.detachInput();
        self.opts = opts;
        if (opts.input) |q| q.setWaker(&self.mailbox.waker);
        self.woken_by = opts.input;
    }

    fn detachInput(self: *FrameLoop) void {
        if (self.woken_by) |q| q.releaseWaker(&self.mailbox.waker);
        self.woken_by = null;
    }

    fn claim(self: *FrameLoop) !void {
        if (self.mailbox.state.cmpxchgStrong(.idle, .running, .acq_rel, .acquire) != null) return error.AlreadyRunning;
    }

    /// Spawns the render thread. Fails with `error.AlreadyRunning` if the loop is running (spawned or in `run`) or a finished
    /// spawned thread has not been joined by `stop`.
    pub fn start(self: *FrameLoop) !void {
        if (self.thread != null) return error.AlreadyRunning;
        try self.claim();
        errdefer self.release();
        self.thread = try gpu.fault.spawn(.{}, body, .{self});
    }

    /// Runs the loop on the calling thread and blocks until it is stopped; `on_tick`, `on_frame`, posted closures and
    /// `on_command` then all run on this thread. Everything else is as for `start`: other threads `post`, `resize`, `invalidate`,
    /// `wake` and `pollEvent`, and `requestStop` or `stop` ends it (so does `requestStop` from a callback, which is how a host's
    /// tick quits). Fails with `error.AlreadyRunning`, without running, if the loop is already running. On return the surface is
    /// unconfigured and `stopped` is queued; the loop can be run again. A stop requested before `run` has claimed the loop is
    /// not remembered; a host that may be stopped that early should wait for `isRunning` first.
    pub fn run(self: *FrameLoop) error{AlreadyRunning}!void {
        if (self.thread != null) return error.AlreadyRunning;
        try self.claim();
        body(self);
    }

    fn body(self: *FrameLoop) void {
        self.run_tid.store(@intCast(std.Thread.getCurrentId()), .release);
        self.loopBody();
        self.run_tid.store(0, .release);
        self.release();
    }

    fn keepRunning(self: *const FrameLoop) bool {
        return self.mailbox.state.load(.acquire) == .running;
    }

    fn claimed(self: *const FrameLoop) bool {
        return self.mailbox.state.load(.acquire) != .idle;
    }

    fn release(self: *FrameLoop) void {
        self.mailbox.state.store(.idle, .release);
    }

    /// Asks the loop to exit after the current frame; does not wait. Safe from the render thread. Only a run that has claimed the
    /// loop is asked: with none running it does nothing (a stop is not remembered for a later `start` or `run`).
    pub fn requestStop(self: *FrameLoop) void {
        _ = self.mailbox.state.cmpxchgStrong(.running, .stopping, .acq_rel, .acquire);
        self.mailbox.waker.wake();
    }

    /// Wakes an idle render thread so its next tick runs now. Safe from any thread; hosts call it when state the tick reads changed.
    pub fn wake(self: *FrameLoop) void {
        self.mailbox.waker.wake();
    }

    /// Owes a frame: the next tick runs at once with `Tick.forced` set and a frame is rendered whatever it answers, then the loop
    /// idles again. For a window whose contents the system discarded (an X server without a compositor sends `Expose`). Safe from
    /// any thread; calls that arrive before the render thread runs make one frame.
    pub fn invalidate(self: *FrameLoop) void {
        self.mailbox.invalidate();
    }

    /// Ticks that declined to draw since `start` (always 0 without `Options.on_tick`).
    pub fn skippedCount(self: *const FrameLoop) u64 {
        return self.skipped.load(.monotonic);
    }

    /// Stops the loop and waits until it has finished: joins the spawned thread, or waits for a `run` on another thread to
    /// return. Idempotent. From the render thread (a callback of a `run` or spawned loop) it only requests the stop, as a join
    /// there could never finish.
    pub fn stop(self: *FrameLoop) void {
        self.requestStop();
        if (self.run_tid.load(.acquire) == @as(u64, @intCast(std.Thread.getCurrentId()))) return;
        if (self.thread) |t| t.join();
        self.thread = null;
        while (self.mailbox.state.load(.acquire) == .stopping) sync.sleepMs(1);
    }

    /// Stops the loop and detaches it from `Options.input`: when it returns, that queue's pushes no longer touch the loop, so the
    /// loop may be freed while the window lives on (a waker another loop attached to the queue since stays). Idempotent; `init`
    /// again before the next `start`. The surface and device stay owned by the caller.
    pub fn deinit(self: *FrameLoop) void {
        self.stop();
        self.detachInput();
    }

    /// Host side: enqueue a command (false if the queue is full).
    pub fn post(self: *FrameLoop, cmd: Command) bool {
        return self.mailbox.post(cmd);
    }
    /// Host side: report a new window size/DPI. Latest wins; cheap enough to call from every WM_SIZE.
    pub fn resize(self: *FrameLoop, m: input.Metrics) void {
        self.mailbox.resize(m);
    }
    /// Host side: next event, if any.
    pub fn pollEvent(self: *FrameLoop) ?Event {
        return self.mailbox.pollEvent();
    }
    /// Frames presented so far.
    pub fn frameCount(self: *const FrameLoop) u64 {
        return self.frames.load(.monotonic);
    }
    /// True from `start` or `run` until the loop has stopped (stop requested or `stopped` emitted).
    pub fn isRunning(self: *const FrameLoop) bool {
        return self.keepRunning();
    }

    /// `gpu.ErrorCallback` that forwards uncaptured device errors as `gpu_error` events.
    /// Pass `on_error = FrameLoop.gpuErrorCallback, on_error_ctx = &loop` to `Adapter.requestDevice`.
    pub fn gpuErrorCallback(kind: gpu.ErrorType, message: []const u8, ctx: ?*anyopaque) void {
        const self: *FrameLoop = @ptrCast(@alignCast(ctx.?));
        var g: @FieldType(Event, "gpu_error") = .{ .kind = kind, .len = 0, .msg = undefined };
        const n = @min(message.len, g.msg.len);
        @memcpy(g.msg[0..n], message[0..n]);
        g.len = @intCast(n);
        _ = self.mailbox.emit(.{ .gpu_error = g });
    }

    const max_failures: u5 = 4;

    /// Pause before retrying an owed frame: 1, 2, 4, 8, then 16 ms. Sleeps on the waker, so a stop (or any wake) cuts it short.
    fn retryPause(mb: *Mailbox, failures: *u5) void {
        const ms = @as(u32, 1) << failures.*;
        if (failures.* < max_failures) failures.* += 1;
        _ = mb.waker.waitMs(ms);
    }

    /// Runs `on_tick` once and takes the poll interval it leaves. A failing tick is reported and answers `.render`.
    fn tick(self: *FrameLoop, cur: input.Metrics, forced: bool, last_tick_ns: *i96, poll_ns: *u64) TickResult {
        const o = &self.opts;
        const tick_ns = sync.nowNs();
        var t: Tick = .{
            .loop = self,
            .width = cur.width,
            .height = cur.height,
            .scale = cur.scale,
            .dt_s = @as(f64, @floatFromInt(tick_ns - last_tick_ns.*)) / 1e9,
            .input = o.input,
            .forced = forced,
            .poll_ns = poll_ns.*,
        };
        last_tick_ns.* = tick_ns;
        const res = o.on_tick.?(o.userdata, &t) catch |e| blk: {
            _ = self.mailbox.emit(.{ .frame_error = @errorName(e) });
            break :blk TickResult.render;
        };
        poll_ns.* = std.math.clamp(t.poll_ns, min_poll_ns, max_poll_ns);
        return res;
    }

    fn loopBody(self: *FrameLoop) void {
        const o = &self.opts;
        const mb = &self.mailbox;
        self.queue = o.device.queue();
        defer self.queue.deinit();
        _ = mb.emit(.started);

        var present_mode = o.present_mode;
        var cur = o.metrics;
        var configured = false;
        var reason: ReconfigureReason = .initial;
        var need_cfg = true;
        var last_suboptimal_cfg: i96 = 0;
        const start_ns = sync.nowNs();
        var last_ns = start_ns;
        var last_tick_ns = start_ns;
        // A frame is owed until one is presented: set by every (re)configure, whose swapchain holds no picture.
        var owe_frame = true;
        // Consecutive frames that failed before presenting; paces the retries (1, 2, 4 ... 16 ms) so a window that cannot present does not spin.
        var failures: u5 = 0;

        // The pause after a `.poll` answer: a tick may change it (`Tick.poll_ns`).
        var poll_ns: u64 = std.math.clamp(if (o.poll_ns != 0) o.poll_ns else @as(u64, o.poll_ms) * 1_000_000, min_poll_ns, max_poll_ns);
        while (self.keepRunning()) {
            // Commands first, in order.
            while (mb.nextCommand()) |cmd| switch (cmd) {
                .set_present_mode => |pm| {
                    present_mode = pm;
                    need_cfg = true;
                    reason = .present_mode;
                },
                .call => |cl| cl.func(cl.ctx, self),
                .user => |u| if (o.on_command) |f| f(o.userdata, self, u.tag, u.a, u.b),
            };
            if (!self.keepRunning()) break;
            if (mb.takeInvalid()) owe_frame = true;
            if (mb.takeMetrics()) |m| {
                if (m.width != cur.width or m.height != cur.height) {
                    need_cfg = true;
                    reason = .resize;
                }
                cur = m;
            }

            // A zero-sized window (minimised) has no swapchain. The tick still runs, so the host sees its input (a close from the
            // taskbar) and does its per-iteration work, but nothing is acquired or presented: a `.poll` answer waits `poll_ns`,
            // anything else waits for a wake (a resize back, an input push) or `idle_ms`.
            if (cur.width == 0 or cur.height == 0) {
                if (configured) {
                    o.surface.unconfigure();
                    configured = false;
                    need_cfg = true;
                }
                const res = if (o.on_tick != null) self.tick(cur, false, &last_tick_ns, &poll_ns) else TickResult.idle;
                if (res == .poll) _ = mb.waker.waitNs(poll_ns) else _ = mb.waker.waitMs(o.idle_ms);
                continue;
            }
            if (need_cfg or !configured) {
                o.surface.configure(.{ .device = o.device, .format = o.format, .width = cur.width, .height = cur.height, .usage = o.usage, .present_mode = present_mode });
                configured = true;
                need_cfg = false;
                _ = mb.emit(.{ .reconfigured = .{ .width = cur.width, .height = cur.height, .reason = reason } });
                owe_frame = true;
            }

            if (o.on_tick != null) {
                const res = self.tick(cur, owe_frame, &last_tick_ns, &poll_ns);
                if (res != .render and !owe_frame) {
                    _ = self.skipped.fetchAdd(1, .monotonic);
                    if (res == .poll) {
                        _ = o.device.poll(false);
                        _ = mb.waker.waitNs(poll_ns);
                    } else _ = mb.waker.waitMs(o.idle_ms);
                    continue;
                }
            }

            // From here a frame is owed until one is presented: the tick may have consumed the host's dirty state to
            // answer `.render`, so a failed acquire or view must be retried, not forgotten.
            owe_frame = true;
            const fr = o.surface.acquire();
            switch (fr.status) {
                .ok => {},
                .suboptimal => {
                    // Render this frame; reconfigure at most once a second so a permanently
                    // suboptimal surface cannot cause a reconfigure storm.
                    const now = sync.nowNs();
                    if (now - last_suboptimal_cfg > 1_000_000_000) {
                        last_suboptimal_cfg = now;
                        need_cfg = true;
                        reason = .suboptimal;
                    }
                },
                .timeout => {
                    fr.deinit();
                    retryPause(mb, &failures);
                    continue;
                },
                .outdated, .lost => {
                    fr.deinit();
                    _ = mb.emit(.{ .surface_problem = fr.status });
                    need_cfg = true;
                    reason = if (fr.status == .lost) .lost else .outdated;
                    retryPause(mb, &failures);
                    continue;
                },
                .failed => {
                    fr.deinit();
                    _ = mb.emit(.{ .surface_problem = .failed });
                    // Likely unconfigured or out of memory: retry from a clean configure.
                    need_cfg = true;
                    reason = .lost;
                    failures = max_failures;
                    retryPause(mb, &failures);
                    continue;
                },
            }
            // A successful acquire (`ok` or `suboptimal`) always carries a texture.
            const tex = fr.texture.?;
            defer fr.deinit();
            const view = tex.createView(.{}) catch {
                _ = mb.emit(.{ .frame_error = "CreateFailed" });
                retryPause(mb, &failures);
                continue;
            };
            defer view.deinit();

            const now_ns = sync.nowNs();
            var frame: Frame = .{
                .loop = self,
                .device = o.device,
                .queue = self.queue,
                .texture = tex,
                .view = view,
                .format = o.format,
                .width = cur.width,
                .height = cur.height,
                .scale = cur.scale,
                .index = self.frames.load(.monotonic),
                .time_s = @as(f64, @floatFromInt(now_ns - start_ns)) / 1e9,
                .dt_s = @as(f64, @floatFromInt(now_ns - last_ns)) / 1e9,
                .input = o.input,
            };
            last_ns = now_ns;
            o.on_frame(o.userdata, &frame) catch |e| {
                _ = mb.emit(.{ .frame_error = @errorName(e) });
            };
            o.surface.present();
            owe_frame = false;
            failures = 0;
            _ = self.frames.fetchAdd(1, .monotonic);
            _ = o.device.poll(false);
        }
        if (configured) o.surface.unconfigure();
        _ = o.device.poll(true);
        _ = mb.emit(.stopped);
    }
};

test "mailbox: commands are FIFO and bounded" {
    var mb: Mailbox = .{};
    try std.testing.expect(mb.nextCommand() == null);
    try std.testing.expect(mb.post(.{ .set_present_mode = .immediate }));
    try std.testing.expect(mb.post(.{ .user = .{ .tag = 7, .a = 1, .b = 2 } }));
    const c1 = mb.nextCommand().?;
    try std.testing.expectEqual(surface.PresentMode.immediate, c1.set_present_mode);
    const c2 = mb.nextCommand().?;
    try std.testing.expectEqual(@as(u32, 7), c2.user.tag);
    try std.testing.expect(mb.nextCommand() == null);
    for (0..256) |_| try std.testing.expect(mb.post(.{ .user = .{ .tag = 0 } }));
    try std.testing.expect(!mb.post(.{ .user = .{ .tag = 0 } }));
    try std.testing.expectEqual(@as(u64, 1), mb.commands.dropped());
}

test "mailbox: invalidate coalesces into one owed frame and wakes the render thread" {
    var mb: Mailbox = .{};
    try std.testing.expect(!mb.takeInvalid());
    mb.invalidate();
    mb.invalidate();
    try std.testing.expect(mb.waker.waitMs(0)); // woken
    try std.testing.expect(mb.takeInvalid());
    try std.testing.expect(!mb.takeInvalid());
}

test "mailbox: resize slot is latest-wins and consumed once" {
    var mb: Mailbox = .{};
    try std.testing.expect(mb.takeMetrics() == null);
    mb.resize(.{ .width = 100, .height = 50 });
    mb.resize(.{ .width = 200, .height = 80, .scale = 1.5 });
    const m = mb.takeMetrics().?;
    try std.testing.expectEqual(@as(u32, 200), m.width);
    try std.testing.expectEqual(@as(f32, 1.5), m.scale);
    try std.testing.expect(mb.takeMetrics() == null);
}

test "mailbox: events cross threads and closures run on the consumer thread" {
    const Ctx = struct {
        loop: FrameLoop = .{},
        ran_on: std.atomic.Value(u64) = .init(0),
        fn closure(p: ?*anyopaque, _: *FrameLoop) void {
            const self: *@This() = @ptrCast(@alignCast(p.?));
            self.ran_on.store(tid(), .release);
        }
        fn tid() u64 {
            return @intCast(std.Thread.getCurrentId());
        }
        // Stand-in render thread: runs closures, echoes user commands as events, exits on tag 99.
        fn worker(self: *@This()) void {
            while (true) {
                const cmd = self.loop.mailbox.nextCommand() orelse {
                    std.Thread.yield() catch {};
                    continue;
                };
                switch (cmd) {
                    .call => |cl| cl.func(cl.ctx, &self.loop),
                    .user => |u| {
                        _ = self.loop.mailbox.emit(.{ .user = .{ .tag = u.tag, .a = u.a + 1 } });
                        if (u.tag == 99) return;
                    },
                    .set_present_mode => {},
                }
            }
        }
    };
    var ctx: Ctx = .{};
    const t = try std.Thread.spawn(.{}, Ctx.worker, .{&ctx});
    // Let the worker find an empty mailbox first so its idle yield path runs.
    std.Io.sleep(std.testing.io, .fromMilliseconds(20), .awake) catch {};
    try std.testing.expect(ctx.loop.post(.{ .call = .{ .func = Ctx.closure, .ctx = &ctx } }));
    for (0..10) |i| try std.testing.expect(ctx.loop.post(.{ .user = .{ .tag = @intCast(i), .a = i } }));
    try std.testing.expect(ctx.loop.post(.{ .user = .{ .tag = 99 } }));
    t.join();
    const worker_tid = ctx.ran_on.load(.acquire);
    try std.testing.expect(worker_tid != 0 and worker_tid != Ctx.tid());
    var n: u32 = 0;
    while (ctx.loop.pollEvent()) |ev| : (n += 1) {
        if (n < 10) try std.testing.expectEqual(@as(u64, n + 1), ev.user.a);
    }
    try std.testing.expectEqual(@as(u32, 11), n);
}

/// Options for a loop that is initialised but never started: `init` and `deinit` touch nothing but `input`.
fn unstartedOptions(q: ?*input.InputQueue) Options {
    return .{ .surface = undefined, .device = undefined, .format = .bgra8_unorm, .metrics = .{ .width = 0, .height = 0 }, .on_frame = undefined, .input = q };
}

test "frame loop: deinit detaches the loop from its input queue, so the loop can go while the window still pushes" {
    var q: input.InputQueue = .{};
    const loop = try std.testing.allocator.create(FrameLoop);
    loop.* = .{};
    loop.init(unstartedOptions(&q));
    try std.testing.expect(q.push(.{ .focus = true }));
    try std.testing.expect(loop.mailbox.waker.waitMs(0)); // attached: a push wakes it
    loop.deinit();
    try std.testing.expectEqual(@as(?*sync.Waker, null), q.waker.load(.acquire));
    std.testing.allocator.destroy(loop);
    try std.testing.expect(q.push(.{ .focus = false })); // would wake freed memory
}

test "frame loop: deinit leaves a waker another loop attached since, and init moves the loop to a new queue" {
    var q1: input.InputQueue = .{};
    var q2: input.InputQueue = .{};
    var a: FrameLoop = .{};
    var b: FrameLoop = .{};
    a.init(unstartedOptions(&q1));
    a.init(unstartedOptions(&q2)); // the first queue no longer wakes it
    try std.testing.expectEqual(@as(?*sync.Waker, null), q1.waker.load(.acquire));
    b.init(unstartedOptions(&q2)); // the queue is b's now
    a.deinit();
    try std.testing.expectEqual(@as(?*sync.Waker, &b.mailbox.waker), q2.waker.load(.acquire));
    b.deinit();
    try std.testing.expectEqual(@as(?*sync.Waker, null), q2.waker.load(.acquire));
    var never: FrameLoop = .{};
    never.deinit(); // a loop never initialised has nothing to detach
}

test "frame loop: a thread that cannot be spawned fails start and leaves the loop free" {
    const fault = gpu.fault;
    fault.reset();
    defer fault.reset();
    var loop: FrameLoop = .{};
    fault.failAfter(0);
    try std.testing.expectError(error.SystemResources, loop.start());
    try std.testing.expect(!loop.isRunning());
    try std.testing.expect(loop.thread == null);
    try loop.claim(); // not left claimed: a later start or run is not refused
    loop.release();
}

test "frame loop: a stop that arrives right after a claim always ends the run (no lost stop)" {
    const Runner = struct {
        loop: *FrameLoop,
        abort: std.atomic.Value(bool) = .init(false),
        // Stand-in for `body` without a GPU: the claim, a loop that watches the run state, the release.
        fn run(self: *@This()) void {
            self.loop.claim() catch return;
            while (self.loop.keepRunning() and !self.abort.load(.acquire)) std.Thread.yield() catch {};
            self.loop.release();
        }
    };
    var loop: FrameLoop = .{};
    var r: Runner = .{ .loop = &loop };
    for (0..20_000) |i| {
        const t = try std.Thread.spawn(.{}, Runner.run, .{&r});
        // A stop is only owed once the run has claimed the loop (an earlier one is not remembered).
        while (!loop.claimed()) std.Thread.yield() catch {};
        for (0..i % 64) |_| std.atomic.spinLoopHint();
        loop.requestStop();
        const t0 = sync.nowNs();
        while (loop.claimed() and sync.nowNs() - t0 < 5_000_000_000) std.Thread.yield() catch {};
        const stuck = loop.claimed();
        r.abort.store(true, .release);
        t.join();
        r.abort.store(false, .release);
        try std.testing.expect(!stuck);
    }
}
