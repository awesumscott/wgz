//! The instance: each backend's instance (`hal.Instances`), the adapter list (every running backend's), the ready-callback list
//! and the allocator every object below it uses. It owns the allocator, so the Debug leak check runs when the last reference to
//! anything under the instance is dropped.
//!
//! A backend that does not come up (for Vulkan: a missing loader, one older than 1.1 or a failed `vkCreateInstance`) does not fail
//! `wgpuCreateInstance`: a `requestAdapter` that only it could answer gets `Unavailable` and its reason, so an exe on a machine
//! without it still starts.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const fault = @import("fault");
const object = @import("object.zig");
const events = @import("events.zig");
const hal = @import("hal.zig");
const adapter_mod = @import("adapter.zig");
const Device = @import("device.zig").Device;
const Surface = @import("surface.zig").Surface;

const Allocator = std.mem.Allocator;

/// Where each backend's entry points come from.
pub const Source = hal.Source;

/// Whether `value` of a validation variable (`WGZ_VK_VALIDATION`, `WGZ_D3D12_DEBUG`) asks for it: `1`.
pub fn validationWanted(value: ?[]const u8) bool {
    const v = value orelse return false;
    return std.mem.eql(u8, v, "1");
}

/// The root object.
pub const Instance = struct {
    object: object.Object,
    /// Allocates the instance itself; with `use_debug_allocator` it also backs the leak-checking allocator.
    parent: Allocator,
    debug_allocator: if (object.checked) std.heap.DebugAllocator(.{}) else void,
    use_debug_allocator: bool,
    /// Guards the adapter list, the ready list and the device list.
    mutex: object.Mutex = .{},
    /// The backends' instances; the adapters point into it, so it stays here.
    backends: hal.Instances,
    /// The adapters, once enumerated.
    adapters: []hal.Adapter = &.{},
    enumerated: bool = false,
    /// Why each backend that could not enumerate failed (`enumerate`).
    enumeration_failures: hal.EnumerationFailures = .initFill(null),
    ready: events.Ready = .{},
    futures: events.Futures = .{},
    /// Every live device, so `processEvents` can retire their submissions.
    devices: std.ArrayList(*Device) = .empty,
    /// References held through the public handle (`wgpuInstanceRelease`). The adapters and devices under the instance hold
    /// internal ones, in `object.refs` only: when the last public reference goes, queued callbacks that nobody can pump any more
    /// are cancelled, which also releases the adapters and devices they carry.
    public_refs: std.atomic.Value(u32) = .init(1),
    /// Source of the ids that tag device callbacks (never 0, never reused).
    last_id: std.atomic.Value(u64) = .init(0),

    pub const kind: object.Kind = .instance;

    /// A new instance (one reference). With `use_debug_allocator` (Debug builds only) every object under it allocates through a
    /// leak-checking allocator whose report runs when the instance is destroyed. Only a failure to allocate the struct fails.
    pub fn create(parent: Allocator, use_debug_allocator: bool, source: Source, validation: hal.Validation) Allocator.Error!*Instance {
        const self = try parent.create(Instance);
        const debug = object.checked and use_debug_allocator;
        self.* = .{
            .object = .init(.instance),
            .parent = parent,
            .debug_allocator = if (object.checked) .{ .backing_allocator = parent } else {},
            .use_debug_allocator = debug,
            .backends = .{},
        };
        self.backends = hal.Instances.bringUp(self.allocator(), source, validation);
        return self;
    }

    /// The allocator for this instance and everything under it. Test builds route it through `fault.failHostAlloc`.
    pub fn allocator(self: *Instance) Allocator {
        if (builtin.is_test) return .{ .ptr = self, .vtable = &faulty_vtable };
        return self.backing();
    }

    /// The allocator under `allocator`'s fault seam.
    fn backing(self: *Instance) Allocator {
        if (object.checked and self.use_debug_allocator) return self.debug_allocator.allocator();
        return self.parent;
    }

    const faulty_vtable: Allocator.VTable = .{ .alloc = faultyAlloc, .resize = faultyResize, .remap = faultyRemap, .free = faultyFree };

    fn faultyAlloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        if (fault.hostAllocHit()) return null;
        const inner = backingOf(ctx);
        return inner.vtable.alloc(inner.ptr, len, alignment, ret_addr);
    }

    fn faultyResize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const inner = backingOf(ctx);
        return inner.vtable.resize(inner.ptr, memory, alignment, new_len, ret_addr);
    }

    fn faultyRemap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const inner = backingOf(ctx);
        return inner.vtable.remap(inner.ptr, memory, alignment, new_len, ret_addr);
    }

    fn faultyFree(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const inner = backingOf(ctx);
        inner.vtable.free(inner.ptr, memory, alignment, ret_addr);
    }

    fn backingOf(ctx: *anyopaque) Allocator {
        const self: *Instance = @ptrCast(@alignCast(ctx));
        return self.backing();
    }

    /// A fresh id for tagging a device's callbacks.
    pub fn nextId(self: *Instance) u64 {
        return self.last_id.fetchAdd(1, .monotonic) + 1;
    }

    /// `wgpuInstanceRelease`: drops a public reference. The last one cancels every queued callback (nobody holds a handle to pump
    /// them), then drops the reference itself; the instance lives on until the adapters and devices under it are gone.
    pub fn releasePublic(self: *Instance) void {
        if (self.public_refs.fetchSub(1, .acq_rel) == 1) self.cancelQueued();
        object.release(self);
    }

    /// Fires every queued callback as cancelled (a loss report as it is) and frees what they carry.
    fn cancelQueued(self: *Instance) void {
        while (true) {
            self.mutex.lock();
            const next = self.ready.take(0, self.ready.mark());
            self.mutex.unlock();
            abandon(next orelse return, .cancelled);
        }
    }

    /// Frees the instance, whose last reference is gone; by then nothing is queued, since a callback is queued only while a
    /// public reference exists and carries a reference of its own.
    pub fn destroy(self: *Instance) void {
        std.debug.assert(self.devices.items.len == 0);
        std.debug.assert(self.ready.list.items.len == 0);
        const gpa = self.allocator();
        gpa.free(self.adapters);
        self.devices.deinit(gpa);
        self.ready.deinit(gpa);
        self.backends.destroy();
        const parent = self.parent;
        self.object.poison();
        if (object.checked and self.use_debug_allocator) {
            if (self.debug_allocator.deinit() == .leak) @panic("wgz port: objects leaked under the instance (listed above)");
        }
        parent.destroy(self);
    }

    // ------------------------------------------------------------ devices

    /// Adds `d` to the devices `processEvents` retires.
    pub fn registerDevice(self: *Instance, d: *Device) Allocator.Error!void {
        self.mutex.lock();
        defer self.mutex.unlock();
        try self.devices.append(self.allocator(), d);
    }

    /// Detaches the waiting loss reports of the device `id` from its handle, which is about to be freed.
    pub fn forgetDevice(self: *Instance, id: u64) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.ready.forgetDevice(id);
    }

    /// Removes `d`; after this `processEvents` no longer touches it.
    pub fn unregisterDevice(self: *Instance, d: *Device) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        const i = std.mem.indexOfScalar(*Device, self.devices.items, d).?;
        _ = self.devices.swapRemove(i);
    }

    // ------------------------------------------------------------ adapters

    /// Enumerates the adapters once. A backend whose enumeration failed gives none, and `enumeration_failures` says why; when
    /// nothing came of it at all and a backend failed, the next request enumerates again. Caller holds the mutex.
    fn enumerate(self: *Instance) std.mem.Allocator.Error!void {
        if (self.enumerated) return;
        self.allocator().free(self.adapters);
        self.adapters = &.{};
        self.adapters = try self.backends.enumerate(self.allocator(), &self.enumeration_failures);
        self.enumerated = self.adapters.len != 0 or self.enumerationFailure(null) == null;
    }

    /// The backend whose enumeration failed, and why: `named`, or the first that failed when null.
    fn enumerationFailure(self: *const Instance, named: ?hal.Backend) ?struct { backend: hal.Backend, err: anyerror } {
        for (std.enums.values(hal.Backend)) |b| {
            if (named != null and named.? != b) continue;
            if (self.enumeration_failures.get(b)) |e| return .{ .backend = b, .err = e };
        }
        return null;
    }

    /// The adapters and a `compatibleSurface`, for `Request.presents`.
    const Compatible = struct {
        adapters: []const hal.Adapter,
        surface: *const hal.Surface,

        /// Whether adapter `i` can present to the surface: a device of it can present at all, and the surface is in its backend.
        fn can(ctx: *const anyopaque, i: usize) bool {
            const self: *const Compatible = @ptrCast(@alignCast(ctx));
            const a = &self.adapters[i];
            return a.presentLack() == null and a.surfaceCaps(self.surface) != null;
        }
    };

    /// Chooses an adapter for `options` and records the answer in `entry`.
    fn resolveAdapter(self: *Instance, options: ?*const c.WGPURequestAdapterOptions, entry: *events.Entry) void {
        const result = &entry.payload.adapter;
        self.mutex.lock();
        defer self.mutex.unlock();
        const o: c.WGPURequestAdapterOptions = if (options) |p| p.* else .{};
        const named = hal.backendOf(o.backendType);
        if (!self.backends.anyLive() or (named != null and !self.backends.isLive(named.?))) {
            entry.message = self.backends.whyNot(named);
            result.status = c.WGPURequestAdapterStatus_Unavailable;
            return;
        }
        self.enumerate() catch |e| {
            entry.message = .print("cannot enumerate the adapters: {t}", .{e});
            result.status = c.WGPURequestAdapterStatus_Error;
            return;
        };
        // A request for a backend that could not enumerate says why; one for any backend chooses among those that could.
        if (named != null) if (self.enumerationFailure(named)) |f| {
            entry.message = .print("cannot enumerate the {s} adapters: {t}", .{ hal.backendName(f.backend), f.err });
            result.status = c.WGPURequestAdapterStatus_Error;
            return;
        };
        var req: adapter_mod.Request = .{
            .low_power = o.powerPreference == c.WGPUPowerPreference_LowPower,
            .force_fallback = o.forceFallbackAdapter != 0,
            .backend = o.backendType,
        };
        var compatible: Compatible = undefined;
        if (o.compatibleSurface) |s| {
            const surface = object.cast(Surface, s, "wgpuInstanceRequestAdapter");
            if (surface.native.instance != self) {
                entry.message = .init("the compatible surface belongs to another instance");
                return;
            }
            compatible = .{ .adapters = self.adapters, .surface = &surface.native.hal };
            req.presents = .{ .ctx = &compatible, .can = Compatible.can };
        }
        const i = adapter_mod.select(self.adapters, req) catch |e| {
            // No adapter of the backends that enumerated fits: a backend that could not enumerate may have had one.
            if (e == error.NoAdapter) if (self.enumerationFailure(null)) |f| {
                entry.message = .print("cannot enumerate the {s} adapters: {t}", .{ hal.backendName(f.backend), f.err });
                result.status = c.WGPURequestAdapterStatus_Error;
                return;
            };
            var plain = req;
            plain.presents = null;
            entry.message = switch (e) {
                error.BackendUnavailable => .print("the {s} backend is not available; the port was built with {s}", .{ backendName(o.backendType), hal.built_with }),
                error.NoAdapter => if (req.presents != null and (if (adapter_mod.select(self.adapters, plain)) |_| true else |_| false))
                    .init("no adapter can present to the compatible surface")
                else if (adapter_mod.limitRejection(self.adapters)) |r|
                    .print("{s} is below WebGPU's minimum for {s}, so it is not a WebGPU adapter", .{ self.adapters[r.index].candidate().name, r.limit })
                else if (o.forceFallbackAdapter != 0)
                    .init("no software adapter (a CPU device type)")
                else if (adapter_mod.requirementRejection(self.adapters)) |r|
                    .print("{s} cannot run the port: {s}", .{ self.adapters[r.index].candidate().name, r.reason })
                else
                    .init("no adapter with the features the port needs"),
            };
            result.status = c.WGPURequestAdapterStatus_Unavailable;
            return;
        };
        const a = adapter_mod.Adapter.create(self, &self.adapters[i]) catch {
            entry.message = .init("out of memory");
            return;
        };
        result.adapter = object.handleOf(c.WGPUAdapter, a);
        result.status = c.WGPURequestAdapterStatus_Success;
    }

    /// The `wgpuInstanceRequestAdapter` body: the answer is computed now and delivered by the callback mode.
    pub fn requestAdapter(self: *Instance, options: ?*const c.WGPURequestAdapterOptions, cb: c.WGPURequestAdapterCallbackInfo) c.WGPUFuture {
        const future = self.futures.make();
        var entry: events.Entry = .{ .payload = .{ .adapter = .{ .info = cb, .status = c.WGPURequestAdapterStatus_Error, .adapter = null } } };
        self.resolveAdapter(options, &entry);
        self.deliver(entry, cb.mode);
        return future;
    }

    // ------------------------------------------------------------ callbacks

    /// Queues `entry` or fires it, per its callback `mode`.
    pub fn deliver(self: *Instance, entry: events.Entry, mode: c.WGPUCallbackMode) void {
        switch (events.route(mode)) {
            .immediately => events.fire(&entry),
            .queue => self.enqueue(entry),
            .unsupported => {
                if (object.checked) @panic("wgz port: only AllowProcessEvents and AllowSpontaneous callbacks can fire; there is no wgpuInstanceWaitAny");
                self.enqueue(entry);
            },
        }
    }

    fn enqueue(self: *Instance, entry: events.Entry) void {
        if (self.public_refs.load(.acquire) == 0) return abandon(entry, .cancelled); // no handle left to pump it
        self.mutex.lock();
        const pushed = self.ready.push(self.allocator(), entry);
        self.mutex.unlock();
        pushed catch abandon(entry, .oom);
    }

    /// Fires the ready callbacks that arrived before `limit` (null: before now) and that `only` allows, with no lock held.
    pub fn fireReady(self: *Instance, only: u64, limit: ?u64) void {
        self.mutex.lock();
        const cut = limit orelse self.ready.mark();
        self.mutex.unlock();
        while (true) {
            self.mutex.lock();
            const next = self.ready.take(only, cut);
            self.mutex.unlock();
            var e = next orelse return;
            events.fire(&e);
        }
    }

    /// `wgpuInstanceProcessEvents`: retires every device's finished submissions, then fires every ready callback. No lock is held
    /// while a device is retired: each device is pinned with a reference instead, so one that is being destroyed is skipped.
    pub fn processEvents(self: *Instance) void {
        var i: usize = 0;
        while (true) {
            self.mutex.lock();
            if (i >= self.devices.items.len) {
                self.mutex.unlock();
                break;
            }
            const d = self.devices.items[i];
            i += 1;
            const pinned = d.object.tryRetain();
            self.mutex.unlock();
            if (!pinned) continue;
            if (d.retire()) |lost| self.deliver(lost, d.lostMode());
            object.release(d);
        }
        self.fireReady(0, null);
    }
};

/// Why a callback fires without its work done.
const Abandon = enum { oom, cancelled };

/// A callback that cannot be queued (`oom`) or can never be pumped (`cancelled`) fires now instead of being lost, once, with the
/// matching status; what it would have handed over is freed. A loss report fires unchanged.
fn abandon(entry: events.Entry, why: Abandon) void {
    var e = entry;
    const text = if (why == .oom) "out of memory" else "the instance was released";
    switch (e.payload) {
        .adapter => |*a| {
            if (a.adapter) |h| object.release(object.cast(adapter_mod.Adapter, h, "wgpuInstanceRequestAdapter"));
            a.adapter = null;
            e.message = .init(text);
            a.status = if (why == .oom) c.WGPURequestAdapterStatus_Error else c.WGPURequestAdapterStatus_CallbackCancelled;
        },
        .device => |*d| {
            if (d.device) |h| object.release(object.cast(Device, h, "wgpuAdapterRequestDevice"));
            d.device = null;
            e.message = .init(text);
            d.status = if (why == .oom) c.WGPURequestDeviceStatus_Error else c.WGPURequestDeviceStatus_CallbackCancelled;
        },
        .map => |m| return m.run(m.ctx, m.token, if (why == .oom) .oom else .cancelled),
        .map_done => |*d| {
            e.message = .init(text);
            d.status = if (why == .oom) c.WGPUMapAsyncStatus_Error else c.WGPUMapAsyncStatus_CallbackCancelled;
        },
        .lost => {},
    }
    events.fire(&e);
}

fn backendName(backend: c.WGPUBackendType) []const u8 {
    return switch (backend) {
        c.WGPUBackendType_Null => "Null",
        c.WGPUBackendType_WebGPU => "WebGPU",
        c.WGPUBackendType_D3D11 => "D3D11",
        c.WGPUBackendType_D3D12 => "D3D12",
        c.WGPUBackendType_Metal => "Metal",
        c.WGPUBackendType_OpenGL => "OpenGL",
        c.WGPUBackendType_OpenGLES => "OpenGL ES",
        else => "requested",
    };
}

/// The allocator parent of instances made by `wgpuCreateInstance`: Debug builds leak-check through `DebugAllocator`, others use
/// the general purpose allocator.
pub const production_parent: Allocator = if (object.checked) std.heap.page_allocator else std.heap.smp_allocator;

/// `wgpuCreateInstance`: reads `WGZ_VK_VALIDATION` for Vulkan's validation layer and `WGZ_D3D12_DEBUG` for D3D12's debug layer.
pub fn createSystem() Allocator.Error!*Instance {
    return Instance.create(production_parent, true, .system, .{ .vulkan = envWanted("WGZ_VK_VALIDATION"), .d3d12 = envWanted("WGZ_D3D12_DEBUG") });
}

fn envWanted(comptime name: [:0]const u8) bool {
    return validationWanted(if (std.c.getenv(name)) |v| std.mem.span(v) else null);
}
