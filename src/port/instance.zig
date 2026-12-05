//! The instance: the Vulkan loader and `VkInstance`, the adapter list, the ready-callback list and the allocator every object
//! below it uses. It owns the allocator, so the Debug leak check runs when the last reference to anything under the instance is
//! dropped.
//!
//! A missing loader, a loader older than Vulkan 1.3 or a failed `vkCreateInstance` does not fail `wgpuCreateInstance`: the instance
//! answers every `requestAdapter` with `Unavailable` and a message, so an exe on a machine without Vulkan still starts.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const fault = @import("fault");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const adapter_mod = @import("adapter.zig");
const Device = @import("device.zig").Device;

const Allocator = std.mem.Allocator;
const vc = vk.c;
const log = std.log.scoped(.vulkan);

/// Instance extensions the port enables when the loader offers them: the surfaces of each platform and debug groups.
const wanted_extensions = [_][:0]const u8{ "VK_KHR_surface", "VK_KHR_win32_surface", "VK_KHR_android_surface", "VK_KHR_xcb_surface", "VK_EXT_debug_utils" };
const validation_layer: [:0]const u8 = "VK_LAYER_KHRONOS_validation";
const debug_utils: []const u8 = "VK_EXT_debug_utils";

/// Where the Vulkan entry points come from.
pub const Source = union(enum) {
    /// The system's loader, opened at runtime.
    system,
    /// A test double.
    fake: vk.InstanceGetter,
};

/// A running `VkInstance`.
pub const Live = struct {
    getter: vk.InstanceGetter,
    handle: vc.VkInstance,
    fns: vk.InstanceFns,
    messenger: vc.VkDebugUtilsMessengerEXT = null,
    /// Whether `VK_EXT_debug_utils` was enabled, so that the label commands of `fns` may be called.
    debug_utils: bool = false,
    /// Whether `Source.system` took a reference on the loader.
    holds_loader: bool,
    /// The surface extensions that were enabled.
    surfaces: SurfaceExtensions = .{},
};

/// Which surface extensions an instance was created with.
pub const SurfaceExtensions = struct {
    /// `VK_KHR_surface`: capabilities and presentation queries.
    base: bool = false,
    /// `VK_KHR_win32_surface`.
    win32: bool = false,
    /// `VK_KHR_android_surface`.
    android: bool = false,
    /// `VK_KHR_xcb_surface`.
    xcb: bool = false,
};

fn surfaceExtensions(enabled: []const [*:0]const u8) SurfaceExtensions {
    var out: SurfaceExtensions = .{};
    for (enabled) |e| {
        const name = std.mem.span(e);
        if (std.mem.eql(u8, name, "VK_KHR_surface")) out.base = true;
        if (std.mem.eql(u8, name, "VK_KHR_win32_surface")) out.win32 = true;
        if (std.mem.eql(u8, name, "VK_KHR_android_surface")) out.android = true;
        if (std.mem.eql(u8, name, "VK_KHR_xcb_surface")) out.xcb = true;
    }
    return out;
}

/// Whether the instance can serve adapters.
pub const State = union(enum) {
    live: Live,
    /// Why not; every `requestAdapter` answers `Unavailable` with this.
    unavailable: events.Message,
};

/// Whether `value` of the `WGZ_VK_VALIDATION` environment variable asks for the validation layer.
pub fn validationWanted(value: ?[]const u8) bool {
    const v = value orelse return false;
    return std.mem.eql(u8, v, "1");
}

/// Writes the extensions of `wanted` that `offered` lists into `out` and returns them.
pub fn pickExtensions(offered: []const vc.VkExtensionProperties, comptime wanted: []const [:0]const u8, out: *[wanted.len][*:0]const u8) []const [*:0]const u8 {
    var n: usize = 0;
    inline for (wanted) |w| {
        if (adapter_mod.hasExtension(offered, w)) {
            out[n] = w.ptr;
            n += 1;
        }
    }
    return out[0..n];
}

fn hasLayer(list: []const vc.VkLayerProperties, name: []const u8) bool {
    for (list) |*l| if (std.mem.eql(u8, std.mem.sliceTo(&l.layerName, 0), name)) return true;
    return false;
}

/// Where the validation layer's messages go; tests swap it to see them.
pub var message_sink: *const fn (level: std.log.Level, msg: []const u8) void = logMessage;

fn logMessage(level: std.log.Level, msg: []const u8) void {
    switch (level) {
        // What `log.<level>` does, in one line so every level shares it.
        inline else => |l| if (comptime std.log.logEnabled(l, .vulkan)) std.options.logFn(l, .vulkan, "{s}", .{msg}),
    }
}

test "an extension is found among the enabled ones by name" {
    const enabled = [_][*:0]const u8{ "VK_KHR_surface", "VK_EXT_debug_utils" };
    try std.testing.expect(hasExtension(&enabled, "VK_EXT_debug_utils"));
    try std.testing.expect(!hasExtension(&enabled, "VK_KHR_win32_surface"));
    try std.testing.expect(!hasExtension(&.{}, "VK_EXT_debug_utils"));
}

test "the default message sink logs at the layer's severity" {
    // Not .err (the test runner fails a test that logs one) nor .warn (it prints); the line is the same for every level.
    logMessage(.info, "layer says hi");
    logMessage(.debug, "layer says hi");
}

/// The log level of a `VkDebugUtilsMessageSeverityFlagBitsEXT`.
pub fn messageLevel(severity: vc.VkDebugUtilsMessageSeverityFlagBitsEXT) std.log.Level {
    if (severity & vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT != 0) return .err;
    if (severity & vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT != 0) return .warn;
    if (severity & vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_INFO_BIT_EXT != 0) return .info;
    return .debug;
}

/// The validation layer's callback: passes the message to `message_sink` at its severity and never aborts the call that triggered it.
pub fn debugMessage(severity: vc.VkDebugUtilsMessageSeverityFlagBitsEXT, _: vc.VkDebugUtilsMessageTypeFlagsEXT, data: [*c]const vc.VkDebugUtilsMessengerCallbackDataEXT, _: ?*anyopaque) callconv(.c) vc.VkBool32 {
    const msg: []const u8 = if (data != null and data.*.pMessage != null) std.mem.span(data.*.pMessage) else "";
    message_sink(messageLevel(severity), msg);
    return 0;
}

/// What a `Vulkan` bring-up that failed says.
fn unavailable(comptime fmt: []const u8, args: anytype) State {
    return .{ .unavailable = .print(fmt, args) };
}

/// The Vulkan side of the instance is separated from the rest so a failure leaves nothing half made.
fn bringUp(gpa: Allocator, source: Source, want_validation: bool) State {
    const getter = switch (source) {
        .system => vk.acquireLoader() catch return unavailable("the Vulkan loader {s} could not be opened", .{vk.library_name}),
        .fake => |g| g,
    };
    const holds = source == .system;
    var missing: []const u8 = "";
    const state = start(gpa, getter, holds, want_validation, &missing);
    if (std.meta.activeTag(state) == .unavailable and holds) vk.releaseLoader();
    return state;
}

fn start(gpa: Allocator, getter: vk.InstanceGetter, holds_loader: bool, want_validation: bool, missing: *[]const u8) State {
    const base = vk.BaseDispatch.load(@as(vc.VkInstance, null), getter, missing) catch return unavailable("the Vulkan loader lacks {s}", .{missing.*});
    if (base.vkEnumerateInstanceVersion == null) return unavailable("the Vulkan loader is version 1.0, 1.3 is needed", .{});
    var version: u32 = 0;
    vk.call(base.vkEnumerateInstanceVersion, .{&version}) catch |e| return unavailable("vkEnumerateInstanceVersion failed: {t}", .{e});
    if (version < vk.required_version) return unavailable("the Vulkan loader is version {d}.{d}, 1.3 is needed", .{ vk.versionMajor(version), vk.versionMinor(version) });

    var ext_count: u32 = 0;
    vk.call(base.vkEnumerateInstanceExtensionProperties, .{ null, &ext_count, null }) catch |e| return unavailable("vkEnumerateInstanceExtensionProperties failed: {t}", .{e});
    const offered = gpa.alloc(vc.VkExtensionProperties, ext_count) catch return unavailable("out of memory", .{});
    defer gpa.free(offered);
    vk.call(base.vkEnumerateInstanceExtensionProperties, .{ null, &ext_count, offered.ptr }) catch |e| return unavailable("vkEnumerateInstanceExtensionProperties failed: {t}", .{e});

    var chosen: [wanted_extensions.len][*:0]const u8 = undefined;
    const extensions = pickExtensions(offered[0..ext_count], &wanted_extensions, &chosen);

    var layers: [1][*:0]const u8 = undefined;
    var layer_count: usize = 0;
    if (want_validation) {
        var n: u32 = 0;
        vk.call(base.vkEnumerateInstanceLayerProperties, .{ &n, null }) catch {};
        if (gpa.alloc(vc.VkLayerProperties, n)) |props| {
            defer gpa.free(props);
            if (vk.call(base.vkEnumerateInstanceLayerProperties, .{ &n, props.ptr })) {
                if (hasLayer(props[0..n], validation_layer)) {
                    layers[0] = validation_layer.ptr;
                    layer_count = 1;
                }
            } else |_| {}
        } else |_| {}
    }

    const app: vc.VkApplicationInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "wgz",
        .pEngineName = "wgz",
        .apiVersion = vk.required_version,
    };
    const info: vc.VkInstanceCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
        .enabledLayerCount = @intCast(layer_count),
        .ppEnabledLayerNames = @ptrCast(&layers),
        .enabledExtensionCount = @intCast(extensions.len),
        .ppEnabledExtensionNames = @ptrCast(extensions.ptr),
    };
    var handle: vc.VkInstance = null;
    vk.call(base.vkCreateInstance, .{ &info, null, &handle }) catch |e| return unavailable("vkCreateInstance failed: {t}", .{e});

    const fns = vk.InstanceDispatch.load(handle, getter, missing) catch {
        // The destroy entry point may be the one that is missing; ask for it directly.
        if (getter.get(handle, "vkDestroyInstance")) |f| {
            const destroy: vc.PFN_vkDestroyInstance = @ptrCast(f);
            destroy.?(handle, null);
        }
        return unavailable("the Vulkan instance lacks {s}", .{missing.*});
    };
    var live: Live = .{ .getter = getter, .handle = handle, .fns = fns, .holds_loader = holds_loader, .surfaces = surfaceExtensions(extensions), .debug_utils = hasExtension(extensions, debug_utils) };
    if (layer_count != 0) createMessenger(&live, extensions);
    return .{ .live = live };
}

/// Whether `name` is among the enabled `extensions`.
fn hasExtension(extensions: []const [*:0]const u8, name: []const u8) bool {
    for (extensions) |e| if (std.mem.eql(u8, std.mem.span(e), name)) return true;
    return false;
}

/// Routes the validation layer's messages to `std.log` (needs `VK_EXT_debug_utils`).
fn createMessenger(live: *Live, extensions: []const [*:0]const u8) void {
    const create = live.fns.vkCreateDebugUtilsMessengerEXT orelse return;
    if (!hasExtension(extensions, debug_utils)) return;
    const info: vc.VkDebugUtilsMessengerCreateInfoEXT = .{
        .sType = vc.VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
        .messageSeverity = vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT,
        .messageType = vc.VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT | vc.VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT | vc.VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT,
        .pfnUserCallback = debugMessage,
    };
    vk.call(create, .{ live.handle, &info, null, &live.messenger }) catch |e| log.warn("no validation message sink: {t}", .{e});
}

/// An enumerated physical device.
const Candidate = struct { physical: vc.VkPhysicalDevice, desc: adapter_mod.Description };

/// The root object.
pub const Instance = struct {
    object: object.Object,
    /// Allocates the instance itself; with `use_debug_allocator` it also backs the leak-checking allocator.
    parent: Allocator,
    debug_allocator: if (object.checked) std.heap.DebugAllocator(.{}) else void,
    use_debug_allocator: bool,
    /// Guards the adapter list, the ready list and the device list.
    mutex: object.Mutex = .{},
    state: State,
    /// The physical devices, once enumerated.
    descs: []adapter_mod.Description = &.{},
    physicals: []vc.VkPhysicalDevice = &.{},
    enumerated: bool = false,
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
    pub fn create(parent: Allocator, use_debug_allocator: bool, source: Source, want_validation: bool) Allocator.Error!*Instance {
        const self = try parent.create(Instance);
        const debug = object.checked and use_debug_allocator;
        self.* = .{
            .object = .init(.instance),
            .parent = parent,
            .debug_allocator = if (object.checked) .{ .backing_allocator = parent } else {},
            .use_debug_allocator = debug,
            .state = undefined,
        };
        self.state = bringUp(self.allocator(), source, want_validation);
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

    /// The running Vulkan instance. Only adapters and devices call this, and they exist only for a live instance.
    pub fn live(self: *Instance) *Live {
        return &self.state.live;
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
        gpa.free(self.descs);
        gpa.free(self.physicals);
        self.devices.deinit(gpa);
        self.ready.deinit(gpa);
        switch (self.state) {
            .live => |*l| {
                if (l.messenger != null) l.fns.vkDestroyDebugUtilsMessengerEXT.?(l.handle, l.messenger, null);
                l.fns.vkDestroyInstance.?(l.handle, null);
                if (l.holds_loader) vk.releaseLoader();
            },
            .unavailable => {},
        }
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

    /// Enumerates the physical devices once. Caller holds the mutex.
    fn enumerate(self: *Instance, l: *const Live) !void {
        if (self.enumerated) return;
        const gpa = self.allocator();
        var count: u32 = 0;
        try vk.call(l.fns.vkEnumeratePhysicalDevices, .{ l.handle, &count, null });
        const handles = try gpa.alloc(vc.VkPhysicalDevice, count);
        errdefer gpa.free(handles);
        try vk.call(l.fns.vkEnumeratePhysicalDevices, .{ l.handle, &count, handles.ptr });
        if (count != handles.len) return error.Unknown; // a device appeared or went between the two calls
        const descs = try gpa.alloc(adapter_mod.Description, count);
        errdefer gpa.free(descs);
        for (handles, descs) |h, *d| d.* = try adapter_mod.describe(gpa, &l.fns, h);
        self.physicals = handles;
        self.descs = descs;
        self.enumerated = true;
    }

    /// Chooses an adapter for `options` and records the answer in `entry`.
    fn resolveAdapter(self: *Instance, options: ?*const c.WGPURequestAdapterOptions, entry: *events.Entry) void {
        const result = &entry.payload.adapter;
        self.mutex.lock();
        defer self.mutex.unlock();
        const l = switch (self.state) {
            .live => |*l| l,
            .unavailable => |m| {
                entry.message = m;
                result.status = c.WGPURequestAdapterStatus_Unavailable;
                return;
            },
        };
        self.enumerate(l) catch |e| {
            entry.message = .print("cannot enumerate the Vulkan devices: {t}", .{e});
            result.status = c.WGPURequestAdapterStatus_Error;
            return;
        };
        const o: c.WGPURequestAdapterOptions = if (options) |p| p.* else .{};
        const i = adapter_mod.select(self.descs, .{
            .low_power = o.powerPreference == c.WGPUPowerPreference_LowPower,
            .force_fallback = o.forceFallbackAdapter != 0,
            .backend = o.backendType,
        }) catch |e| {
            entry.message = switch (e) {
                error.BackendUnavailable => .print("the {s} backend is not available; the port only has Vulkan", .{backendName(o.backendType)}),
                error.NoAdapter => if (adapter_mod.limitRejection(self.descs)) |r|
                    .print("{s} is below WebGPU's minimum for {s}, so it is not a WebGPU adapter", .{ self.descs[r.index].name(), r.limit })
                else
                    .init(if (o.forceFallbackAdapter != 0) "no software Vulkan device (a CPU device type)" else "no Vulkan device with the features the port needs"),
            };
            result.status = c.WGPURequestAdapterStatus_Unavailable;
            return;
        };
        const a = adapter_mod.Adapter.create(self, self.physicals[i], &self.descs[i]) catch {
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

/// `wgpuCreateInstance`: reads `WGZ_VK_VALIDATION` for the validation layer.
pub fn createSystem() Allocator.Error!*Instance {
    const env: ?[]const u8 = if (std.c.getenv("WGZ_VK_VALIDATION")) |v| std.mem.span(v) else null;
    return Instance.create(production_parent, true, .system, validationWanted(env));
}
