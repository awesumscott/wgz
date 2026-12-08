//! The device: the backend's device and queue (`hal.Device`), the serials that number submissions, pending writes, the deferred
//! frees, loss, `retire` and `poll`. The queue is a field of the device (`GetQueue` adds a public reference and `QueueRelease`
//! drops one).
//!
//! Locking: the device mutex guards the serials, the submissions, pending writes, the deferred frees, the allocator and the
//! state of every buffer. Callbacks fire with no lock held, GPU waits happen with no lock held (`poll` reads its target under the
//! lock, waits, then retires under the lock again), and references to objects are dropped with no lock held, because the last
//! one destroys the object, which takes the lock. The device mutex is never held while taking the instance mutex. The queue mutex
//! guards the backend's queue: whatever submits takes it before the device mutex (`lockForFlush`, or both at once as `Queue.submit`
//! and the present do) and holds it across the submit; a present or the idle wait of a swapchain's destruction takes it alone.
//! The device mutex is never held while waiting for the queue, so a present that blocks in the driver stalls only the threads that
//! want the queue. The exception is a submit that fails with `DEVICE_LOST`, which waits for the queue to idle before the loss frees
//! what earlier submissions use.
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const hal = @import("hal.zig");
const format = @import("format.zig");
const adapter_mod = @import("adapter.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const translate = @import("translate.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");
const render_pipeline_mod = @import("render_pipeline.zig");
const surface_mod = @import("surface.zig");
const query_mod = @import("query.zig");
const indirect = @import("indirect.zig");
const layout_mod = @import("layout.zig");
const pipeline_cache = @import("pipeline_cache.zig");
const abi = @import("shader_abi");
const Instance = @import("instance.zig").Instance;

const Allocator = std.mem.Allocator;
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
pub const CreateError = hal.Device.OpenError || Allocator.Error;

/// What can go wrong submitting work: the backend failing. (The host memory it needs is reserved by the caller beforehand.)
pub const SubmitError = hal.Error;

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

/// A buffer, texture, staging copy, query set or bind group of the device's own that is not free to destroy until `serial` has
/// completed.
const Deferred = struct {
    serial: u64,
    resource: union(enum) { buffer: hal.Buffer, texture: hal.Texture, query_set: hal.QuerySet, bind_group: struct { group: hal.BindGroup, need: layout_mod.Counts } },
};

/// Work handed to the queue under one serial.
const Submission = struct {
    next: ?*Submission = null,
    serial: u64,
    /// The command buffers to recycle once it completes.
    cmds: [2]hal.Commands = undefined,
    cmd_count: u8 = 0,
    /// Released (outside the lock) once it completes.
    refs: std.ArrayList(Ref) = .empty,
};

/// The `writeBuffer`/zero-init/mapped-at-creation copies not yet submitted. Their command buffer goes out first in the next
/// submission.
const PendingWrites = struct {
    cmd: ?hal.Commands = null,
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
        return self.device().adapter.hal.timestampPeriod();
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
    /// The backend's device and queue, guarded by `mutex` except for the queue, which `queue_mutex` guards.
    hal: hal.Device,
    queue: Queue,
    /// Guards the backend's queue. Whoever submits takes it before `mutex` and keeps it across the submit; presenting and the idle
    /// wait before a swapchain is destroyed take it alone. Nothing waits for it while holding `mutex`, so a present that blocks in
    /// the driver does not hold up threads that only need the device.
    queue_mutex: object.Mutex = .{},
    /// Guards everything below that is not set once at creation.
    mutex: object.Mutex = .{},
    /// Counts submissions: `submitted` is the last serial handed to the queue, `completed` the last the GPU reached.
    submitted: u64 = 0,
    completed: u64 = 0,
    hang_timeout_ms: u32 = default_hang_timeout_ms,
    /// The serial of the submission `fault.hangAfterSubmit` hangs (tests only): until the device is lost, its timeline reads below it.
    hung_at: std.atomic.Value(u64) = .init(std.math.maxInt(u64)),
    features: adapter_mod.FeatureSet,
    limits: adapter_mod.Limits,
    /// The native features' limits, each 0 without its feature.
    native_limits: adapter_mod.NativeLimits = .{},
    sink: errors.Sink,
    lost_info: c.WGPUDeviceLostCallbackInfo,
    /// Set once, by the first loss; later losses report nothing.
    lost: std.atomic.Value(bool) = .init(false),
    /// Set when the last public reference is gone. Nothing may start GPU work after that (nobody could retire it, and its
    /// references would keep the device alive for ever): `mapAsync` is aborted and a mapped-at-creation upload is dropped.
    closed: std.atomic.Value(bool) = .init(false),
    /// Set when the GPU itself is gone (`hal.Error.DeviceLost`), so nothing it was using needs to outlive the loss. A device that
    /// is only declared lost because a submission did not complete in time is not dead: the GPU may still be running, and
    /// what it uses is freed when it says it is done (or when the device is destroyed, after it has drained).
    gpu_dead: std.atomic.Value(bool) = .init(false),

    pending: PendingWrites = .{},
    /// Submissions in serial order, oldest first.
    sub_head: ?*Submission = null,
    sub_tail: ?*Submission = null,
    deferred: std.ArrayList(Deferred) = .empty,
    /// Buffers, textures and query sets made by the `create*Locked` calls and not yet destroyed; `deferred` has room for all of them.
    resources: usize = 0,
    /// Buffers whose `mapAsync` waits for a serial that has not completed yet.
    waiting_maps: std.ArrayList(*Buffer) = .empty,
    /// A loss found where nothing could deliver it, for the next `retire` to return.
    lost_report: ?events.Entry = null,
    /// The acquire semaphores the commands recorded since the last submission wait for (the backend notes the same waits,
    /// `hal.Device.noteWait`).
    waits: std.ArrayList(*surface_mod.Slot) = .empty,
    /// A wait could not be noted (out of memory while recording, where nothing can unwind): the next submission fails.
    waits_failed: bool = false,
    /// The pre-pass of indirect draws and dispatches, made at the first submission that needs it. Guarded by the mutex.
    prepass: indirect.Prepass = .{},
    /// When the device keeps a pipeline cache (`WgzDevicePipelineCache`), the `pipeline_cache.identityHash` of its adapter.
    pipeline_cache: ?u64 = null,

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
        const allocator = inst.allocator();
        const self = try allocator.create(Device);
        errdefer allocator.destroy(self);

        const backend = try hal.Device.open(allocator, &adapter.hal, features);
        self.* = .{
            .object = .init(.device),
            .id = inst.nextId(),
            .adapter = adapter,
            .hal = backend,
            .queue = .{ .object = .init(.queue) },
            .features = features,
            .native_limits = .{ .max_multi_draw_count = if (features.contains(.multi_draw_indirect)) adapter.hal.maxMultiDrawCount() else 0 },
            .limits = limits,
            .sink = .{ .info = desc.uncapturedErrorCallbackInfo },
            .lost_info = desc.deviceLostCallbackInfo,
        };
        self.hal.initMemory() catch |e| {
            self.hal.closeUnstarted();
            return e;
        };
        errdefer self.hal.close();
        if (cacheSeed(desc)) |seed| {
            const id = pipeline_cache.identityHash(adapter.hal.identity());
            self.hal.openPipelineCache(pipeline_cache.unwrap(id, seed) orelse &.{});
            self.pipeline_cache = id;
        }
        try inst.registerDevice(self);
        object.retain(adapter);
        return self;
    }

    /// The bytes of the `WgzDevicePipelineCache` chained to `desc` (empty for none), or null when there is none: the device keeps
    /// no cache.
    fn cacheSeed(desc: *const c.WGPUDeviceDescriptor) ?[]const u8 {
        var node: ?*const c.WGPUChainedStruct = desc.nextInChain;
        while (node) |n| : (node = n.next) {
            if (n.sType != abi.s_type_pipeline_cache) continue;
            const ext: *const abi.WgzDevicePipelineCache = @ptrCast(@alignCast(n));
            return if (ext.data) |p| p[0..ext.size] else &.{};
        }
        return null;
    }

    /// The device's pipeline cache as a consumer keeps it (`pipeline_cache.wrap`), allocated from `out`; empty when the device
    /// keeps none.
    pub fn pipelineCacheData(self: *Device, out: Allocator) Allocator.Error![]u8 {
        const id = self.pipeline_cache orelse return &.{};
        const data = try self.hal.pipelineCacheData(self.gpa());
        defer self.gpa().free(data);
        return pipeline_cache.wrap(out, id, data);
    }

    /// Frees the device once its last reference is gone: waits for the GPU, reports `Destroyed` to a loss callback that has not
    /// fired, and drops the adapter reference. By now no buffer references it, so a submission not retired yet holds no
    /// reference either (it ran an empty command buffer), and the wait has finished it.
    pub fn destroy(self: *Device) void {
        const inst = self.instance();
        const adapter = self.adapter;
        inst.unregisterDevice(self);
        inst.forgetDevice(self.id);
        const was_lost = self.lost.load(.acquire);
        self.hal.waitIdle(); // returns at once on a device that is really lost
        const allocator = self.gpa();
        std.debug.assert(self.pending.refs.items.len == 0 and self.waiting_maps.items.len == 0);
        self.pending.refs.deinit(allocator);
        while (self.sub_head) |s| {
            self.sub_head = s.next;
            std.debug.assert(s.refs.items.len == 0); // its references would keep the device alive
            for (s.cmds[0..s.cmd_count]) |cmd| self.hal.recycleCommands(cmd);
            self.dropSubmission(s);
        }
        self.sub_tail = null;
        self.prepass.deinit(self);
        for (self.deferred.items) |d| self.freeNow(d);
        self.deferred.deinit(allocator);
        self.waiting_maps.deinit(allocator);
        self.waits.deinit(allocator);
        self.hal.close();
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

    /// Reports that creating the backend object `what` for the call `op` failed with `e`: a lost GPU loses the device, anything else is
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

    /// Loses the device because `what` (what the core was doing, or the backend call `hal.Device.callName` names) failed with `e`.
    /// Caller holds the mutex; the report (if any) goes in `out`.
    pub fn loseOnError(self: *Device, what: []const u8, e: anyerror, out: *?events.Entry) void {
        if (e == error.DeviceLost) self.gpu_dead.store(true, .release);
        if (self.loseLocked(c.WGPUDeviceLostReason_Unknown, self.lostMessage(what, e))) |entry| {
            if (out.* == null) out.* = entry;
        }
    }

    /// The message of a loss because `what` failed with `e`: after `error.DeviceLost`, with why the driver says it removed the
    /// device (`hal.Device.removedReason`) when it says.
    pub fn lostMessage(self: *const Device, what: []const u8, e: anyerror) events.Message {
        var buf: [96]u8 = undefined;
        const why = if (e == error.DeviceLost) self.hal.removedReason(&buf) else null;
        return .print("the device was lost: {s} failed with {t}{s}{s}", .{ what, e, if (why != null) "; " else "", why orelse "" });
    }

    // ------------------------------------------------------------ resources

    /// Makes room in the deferred list for one more resource, so that freeing it can never fail. Caller holds the mutex.
    fn reserveResourceLocked(self: *Device) hal.Error!void {
        self.deferred.ensureTotalCapacity(self.gpa(), self.resources + 1) catch return error.OutOfHostMemory;
    }

    /// A buffer of `size` bytes for the WebGPU `usage`, in memory of `class`. Caller holds the mutex.
    pub fn createBufferLocked(self: *Device, size: u64, usage: u64, class: hal.MemoryClass) hal.Error!hal.Buffer {
        try self.reserveResourceLocked();
        const b = try self.hal.createBuffer(size, usage, class);
        self.resources += 1;
        return b;
    }

    /// A staging buffer of `size` bytes the CPU writes and copies read from. Caller holds the mutex.
    pub fn createStagingLocked(self: *Device, size: u64) hal.Error!hal.Buffer {
        try self.reserveResourceLocked();
        const b = try self.hal.createStagingBuffer(size);
        self.resources += 1;
        return b;
    }

    /// The image of a texture of `info` made of `r`, in device-local memory. Caller holds the mutex.
    pub fn createTextureLocked(self: *Device, info: texture_mod.Info, r: format.Resolved) hal.Error!hal.Texture {
        try self.reserveResourceLocked();
        const t = try self.hal.createTexture(info, r);
        self.resources += 1;
        return t;
    }

    /// A view of `info` on `tex`, an image of `r`. Views are destroyed with the last reference to them, which no submission holds
    /// any more.
    pub fn createViewLocked(self: *Device, tex: *const hal.Texture, info: texture_mod.ViewInfo, r: format.Resolved) hal.Error!hal.TextureView {
        return self.hal.createView(tex, info, r);
    }

    fn freeNow(self: *Device, d: Deferred) void {
        switch (d.resource) {
            .buffer => |b| self.hal.destroyBuffer(b),
            .texture => |t| self.hal.destroyTexture(t),
            .query_set => |q| self.hal.destroyQuerySet(q),
            .bind_group => |g| self.hal.destroyBindGroup(g.group, g.need),
        }
        self.resources -= 1;
    }

    /// Destroys a buffer and its memory once `serial` has completed (at once if it has, or if the device is lost). Cannot fail:
    /// `createBufferLocked` kept room in the deferred list for every buffer it made. Caller holds the mutex.
    pub fn freeBufferLocked(self: *Device, b: hal.Buffer, serial: u64) void {
        self.deferFree(.{ .serial = serial, .resource = .{ .buffer = b } });
    }

    /// The same for a texture's image made by `createTextureLocked`. Caller holds the mutex.
    pub fn freeTextureLocked(self: *Device, t: hal.Texture, serial: u64) void {
        self.deferFree(.{ .serial = serial, .resource = .{ .texture = t } });
    }

    /// A set of `count` queries of `query_type`. Caller holds the mutex.
    pub fn createQuerySetLocked(self: *Device, query_type: hal.QueryType, count: u32) hal.Error!hal.QuerySet {
        try self.reserveResourceLocked();
        const q = try self.hal.createQuerySet(query_type, count);
        self.resources += 1;
        return q;
    }

    /// Destroys a set made by `createQuerySetLocked` once `serial` has completed (at once if it has). Caller holds the mutex.
    pub fn freeQuerySetLocked(self: *Device, q: hal.QuerySet, serial: u64) void {
        self.deferFree(.{ .serial = serial, .resource = .{ .query_set = q } });
    }

    /// Makes room to free a bind group of the device's own later (`freeBindGroupLocked`), before it is made. Caller holds the
    /// mutex.
    pub fn reserveBindGroupLocked(self: *Device) hal.Error!void {
        try self.reserveResourceLocked();
        self.resources += 1;
    }

    /// Gives back a bind group of `need` descriptors, whose room `reserveBindGroupLocked` kept, once `serial` has completed. Caller
    /// holds the mutex.
    pub fn freeBindGroupLocked(self: *Device, g: hal.BindGroup, need: layout_mod.Counts, serial: u64) void {
        self.deferFree(.{ .serial = serial, .resource = .{ .bind_group = .{ .group = g, .need = need } } });
    }

    fn deferFree(self: *Device, d: Deferred) void {
        if (d.serial <= self.completed or self.gpu_dead.load(.acquire)) return self.freeNow(d);
        self.deferred.appendAssumeCapacity(d);
    }

    // ------------------------------------------------------------ command buffers and submission

    /// A command buffer in the recording state: a recycled one or a new one. Caller holds the mutex.
    pub fn beginCommandsLocked(self: *Device) hal.Error!hal.Commands {
        return self.hal.beginCommands();
    }

    /// The command buffer pending writes record into, started if need be. Caller holds the mutex. Whatever records into it must
    /// give the buffers it touches `last_use_serial = submitted + 1` and add them to `pending.refs` (see `notePendingUse`).
    pub fn pendingCommandsLocked(self: *Device) hal.Error!hal.Commands {
        if (self.pending.cmd == null) self.pending.cmd = try self.beginCommandsLocked();
        return self.pending.cmd.?;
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
    pub fn submitLocked(self: *Device, node: *Submission, main: ?hal.Commands, main_refs: *std.ArrayList(Ref)) SubmitError!void {
        return self.submitSignallingLocked(node, main, main_refs, null);
    }

    /// Makes `slot`'s acquire semaphore a wait of the next submission (the first use of a surface texture). Caller holds the mutex.
    /// This runs where commands are recorded and trackers already changed, so it cannot fail: running out of memory is remembered
    /// and fails the submission (which loses the device, as any failure past that point does).
    pub fn noteSurfaceWaitLocked(self: *Device, slot: *surface_mod.Slot) void {
        self.waits.append(self.gpa(), slot) catch {
            self.waits_failed = true;
            return;
        };
        self.hal.noteWait(slot.waitSemaphore()) catch {
            self.waits_failed = true;
        };
    }

    /// As `submitLocked`, and the submission also signals `signal` (a swapchain image's render-finished semaphore, which the present
    /// waits on). It waits for the acquire semaphores the recorded commands noted, which it then owns: their slots are free again
    /// once this submission's serial retires.
    pub fn submitSignallingLocked(self: *Device, node: *Submission, main: ?hal.Commands, main_refs: *std.ArrayList(Ref), signal: ?hal.Semaphore) SubmitError!void {
        errdefer self.dropSubmission(node);
        errdefer self.clearWaitsLocked();
        if (self.waits_failed) return error.OutOfHostMemory;
        if (self.pending.cmd) |cmd| if (self.pending.host_barrier) translate.hostBarrier(self, cmd);
        var n: u8 = 0;
        for ([2]?hal.Commands{ self.pending.cmd, main }) |cmd| {
            node.cmds[n] = cmd orelse continue;
            n += 1;
        }
        node.cmd_count = n;
        node.serial = self.submitted + 1;
        std.debug.assert(!self.queue_mutex.tryLock()); // the caller holds the queue, taken before the device mutex
        // On a loss the backend first waits for the queue to finish earlier work: the only wait for the queue under the device mutex.
        try self.hal.submit(node.cmds[0..n], node.serial, signal);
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

    /// Submits the pending writes alone, if there are any. Caller holds the mutex. A backend failure loses the device (nothing
    /// reports it here: the report is kept for the next `retire`, so callers that cannot deliver need not care). Only the
    /// submission record can fail to allocate.
    pub fn flushLocked(self: *Device) error{OutOfMemory}!void {
        if (self.pending.cmd == null or self.lost.load(.acquire)) return;
        const node = try self.newSubmission();
        var none: std.ArrayList(Ref) = .empty;
        self.submitLocked(node, null, &none) catch |e| {
            if (self.loseLocked(c.WGPUDeviceLostReason_Unknown, self.lostMessage("submitting pending writes", e))) |entry| self.lost_report = entry;
        };
    }

    /// Throws away the pending writes without submitting them: their command buffer is recycled, the staging buffers they copy
    /// from are freed (nothing will read them) and the references they hold are returned for the caller to release with no lock
    /// held. Caller holds the mutex.
    fn dropPendingLocked(self: *Device) std.ArrayList(Ref) {
        const refs = self.pending.refs;
        self.clearWaitsLocked();
        if (self.pending.cmd) |cmd| self.hal.recycleCommands(cmd);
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
        var value = self.hal.completed() catch |e| {
            if (e == error.DeviceLost) self.gpu_dead.store(true, .release);
            return self.loseLocked(c.WGPUDeviceLostReason_Unknown, self.lostMessage(self.hal.callName(.completed), e));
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
            for (s.cmds[0..s.cmd_count]) |cmd| self.hal.recycleCommands(cmd);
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
        const value = if (target >= self.hung_at.load(.monotonic) and !self.lost.load(.acquire)) std.math.maxInt(u64) else target;
        const timeout_ms = fault.hangTimeout(self.hang_timeout_ms);
        const timeout_ns = @as(u64, timeout_ms) * std.time.ns_per_ms;
        // No lock is held for the wait: the backend guards what of its own it reads (`hal.Device.wait`).
        self.hal.wait(value, timeout_ns) catch |e| {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (e != error.Timeout) self.gpu_dead.store(true, .release);
            return self.loseLocked(c.WGPUDeviceLostReason_Unknown, switch (e) {
                error.Timeout => .print("the device hung: submission {d} did not complete within {d} ms", .{ target, timeout_ms }),
                else => self.lostMessage(self.hal.callName(.wait), e),
            });
        };
        return null;
    }

    fn clearWaitsLocked(self: *Device) void {
        self.waits.clearRetainingCapacity();
        self.hal.clearWaits();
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
        const idle = self.hal.waitQueue();
        self.queue_mutex.unlock();
        idle catch |e| {
            var lost: ?events.Entry = null;
            self.mutex.lock();
            self.loseOnError(self.hal.callName(.wait_queue), e, &lost);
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
