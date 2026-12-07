//! A software D3D12 and DXGI for the port's unit tests (`docs/design/d3d12-backend.md`, "The fake drivers"): the COM vtables the
//! backend calls and the entry points of `d3d.Entry`, answering from a `Config`. The instance, adapter, device and queue stack runs
//! against it with no driver, so enumeration, selection, the floor, device loss, the fence waits and teardown are tested on every
//! host. It checks what D3D12 leaves to the application, counting each breach as a violation on the shared software GPU
//! (`fake/gpu.zig`): a command allocator reset or released while a submission that used it has not completed, a list closed twice,
//! reset or executed while open, debug events left open or closed unopened, an event closed while a live fence still names it.
//!
//! A queue keeps its signals in order; a fence completes up to a signal when the GPU gets there: at once unless `auto_complete`
//! is off, when a wait with no timeout reaches it (the GPU drains), or when a test moves it (`setCompleted`). A removed device's
//! fences read `UINT64_MAX`. Global state, reset by every test; tests run one at a time.
const std = @import("std");
const d3d = @import("../d3d12.zig");
const gpu = @import("../fake/gpu.zig");
const hal = @import("../hal.zig");

const dc = d3d.c;
const HRESULT = d3d.HRESULT;

/// One fake adapter.
pub const Adapter = struct {
    name: []const u8 = "fake GPU",
    vendor_id: u32 = 0x8086,
    device_id: u32 = 0x56a0,
    dedicated_memory: u64 = 16 << 30,
    /// What `CheckInterfaceSupport` gives as the user-mode driver's version; 0 answers `DXGI_ERROR_UNSUPPORTED`.
    driver_version: u64 = 0x001f_0000_0065_15e6,
    /// The highest feature level; below 11_0, `D3D12CreateDevice` fails.
    feature_level: dc.D3D_FEATURE_LEVEL = dc.D3D_FEATURE_LEVEL_12_1,
    shader_model: dc.D3D_SHADER_MODEL = dc.D3D_SHADER_MODEL_6_6,
    binding_tier: dc.D3D12_RESOURCE_BINDING_TIER = dc.D3D12_RESOURCE_BINDING_TIER_3,
    heap_tier: dc.D3D12_RESOURCE_HEAP_TIER = dc.D3D12_RESOURCE_HEAP_TIER_2,
    uma: bool = false,
    /// The direct queue's timestamp ticks per second; 0 makes `GetTimestampFrequency` fail.
    timestamp_frequency: u64 = 12_000_000,
};

/// WARP as Windows reports it: a software adapter sharing the CPU's memory.
pub const warp: Adapter = .{
    .name = "Microsoft Basic Render Driver",
    .vendor_id = 0x1414,
    .device_id = 0x8c,
    .dedicated_memory = 0,
    .driver_version = 0x000a_0000_6578_0001,
    .shader_model = dc.D3D_SHADER_MODEL_6_7,
    .uma = true,
    .timestamp_frequency = 10_000_000,
};

/// What the fake answers.
pub const Config = struct {
    /// The hardware adapters, in high-performance order. `EnumAdapterByGpuPreference` lists WARP after them, flagged software,
    /// as Windows does; `EnumWarpAdapter` gives it alone.
    adapters: []const Adapter = &.{},
    warp: Adapter = warp,
    /// What `CreateDXGIFactory2` answers (it makes no factory unless `S_OK`).
    factory_result: HRESULT = d3d.S_OK,
    /// What `EnumAdapterByGpuPreference` answers in place of an adapter.
    enum_result: HRESULT = d3d.S_OK,
    /// Whether the debug layer is installed (`D3D12GetDebugInterface`).
    debug_layer: bool = false,
    /// The newest shader model the runtime knows: asked about a newer one, `CheckFeatureSupport` answers `E_INVALIDARG`.
    runtime_shader_model: dc.D3D_SHADER_MODEL = dc.D3D_SHADER_MODEL_6_7,
    /// `D3D12CreateDevice` fails with `E_OUTOFMEMORY` from this call on (counted from the reset), enumeration's included.
    fail_device_from: ?u32 = null,
    /// What `CreateCommandQueue` answers.
    create_queue_result: HRESULT = d3d.S_OK,
    /// A device method of `CreateFence`, `CreateCommandAllocator` and `CreateCommandList` that answers `E_OUTOFMEMORY` once
    /// `fail_after` calls of it have worked.
    fail_method: ?[]const u8 = null,
    fail_after: u32 = 0,
    /// Whether a queue's signals complete at once. Off, a fence moves when a wait with no timeout reaches it or the test moves it.
    auto_complete: bool = true,
    /// Whether `createEvent` fails.
    event_fails: bool = false,
    /// Called from inside a wait, to check what the port holds while it is there.
    on_wait: ?*const fn () void = null,
};

/// What the fake saw.
pub const Seen = struct {
    live_factories: i32 = 0,
    live_adapters: i32 = 0,
    live_devices: i32 = 0,
    live_queues: i32 = 0,
    live_fences: i32 = 0,
    live_allocators: i32 = 0,
    live_lists: i32 = 0,
    live_info_queues: i32 = 0,
    live_events: i32 = 0,
    debug_enabled: bool = false,
    /// `D3D12CreateDevice` calls, failed ones included, and the feature level the last asked for.
    device_calls: u32 = 0,
    last_min_feature_level: dc.D3D_FEATURE_LEVEL = 0,
    /// `EnumAdapterByLuid` and `EnumWarpAdapter` calls.
    luid_lookups: u32 = 0,
    warp_lookups: u32 = 0,
    executes: u32 = 0,
    executed_lists: u32 = 0,
    /// The value of the last `Signal` on a serial fence (a device's first).
    last_signal: u64 = 0,
    allocator_resets: u32 = 0,
    list_resets: u32 = 0,
    /// Waits, with the value and the milliseconds of the last.
    waits: u32 = 0,
    last_wait_value: u64 = 0,
    last_wait_ms: u32 = 0,
    labels_begun: u32 = 0,
    labels_ended: u32 = 0,
    /// Calls of `Config.fail_method` so far.
    method_calls: u32 = 0,
    /// The last label's text, its metadata and size.
    last_label: [32]u8 = @splat(0),
    last_label_metadata: u32 = 0,
    last_label_size: u32 = 0,
};

pub var config: Config = .{};
pub var seen: Seen = .{};

/// The live object of type `T` (one of the slot structs below) whose COM interface `this` is.
fn of(comptime T: type, this: anytype) *T {
    const com: *@FieldType(T, "com") = @ptrCast(this);
    return @fieldParentPtr("com", com);
}

/// A free slot of `slots`, marked used; a test that runs out has made far more than any test needs.
fn take(slots: anytype) usize {
    for (slots, 0..) |*s, i| if (!s.used) {
        s.* = .{ .used = true };
        return i;
    };
    @panic("fake_d3d12: out of slots");
}

/// The answer of an interface's `Release`: the object is gone (every reference the backend holds is the only one), or a
/// violation when it was already.
fn drop(s: anytype, live: *i32) c_ulong {
    if (gpu.bad(!s.used, @src())) return 0;
    s.used = false;
    live.* -= 1;
    return 0;
}

// ---------------------------------------------------------------- the factory and adapters

const Factory = struct {
    com: dc.IDXGIFactory6 = .{ .lpVtbl = @constCast(&factory_vtbl) },
    used: bool = false,
};
var factories: [8]Factory = @splat(.{});

const AdapterObj = struct {
    com: dc.IDXGIAdapter1 = .{ .lpVtbl = @constCast(&adapter_vtbl) },
    used: bool = false,
    /// Index into `config.adapters`, or null for WARP.
    index: ?usize = null,
};
var adapter_objs: [16]AdapterObj = @splat(.{});

/// The configuration of adapter `index` (null: WARP).
fn adapterConfig(index: ?usize) *const Adapter {
    return if (index) |i| &config.adapters[i] else &config.warp;
}

/// The LUID of adapter `index`: its position, WARP's after the hardware ones.
fn luidOf(index: ?usize) dc.LUID {
    return .{ .LowPart = @intCast((index orelse config.adapters.len) + 1), .HighPart = 0 };
}

fn newAdapter(index: ?usize, out: [*c]?*anyopaque) HRESULT {
    const i = take(&adapter_objs);
    adapter_objs[i].index = index;
    seen.live_adapters += 1;
    out.* = &adapter_objs[i].com;
    return d3d.S_OK;
}

fn factoryRelease(this: [*c]dc.IDXGIFactory6) callconv(.c) c_ulong {
    return drop(of(Factory, this), &seen.live_factories);
}

fn enumByPreference(_: [*c]dc.IDXGIFactory6, index: dc.UINT, preference: dc.DXGI_GPU_PREFERENCE, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(preference != dc.DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE or !d3d.sameGuid(riid, &d3d.iid.IDXGIAdapter1), @src());
    if (config.enum_result != d3d.S_OK) return config.enum_result;
    if (index < config.adapters.len) return newAdapter(index, out);
    if (index == config.adapters.len) return newAdapter(null, out);
    return d3d.DXGI_ERROR_NOT_FOUND;
}

fn enumWarp(_: [*c]dc.IDXGIFactory6, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(!d3d.sameGuid(riid, &d3d.iid.IDXGIAdapter1), @src());
    seen.warp_lookups += 1;
    return newAdapter(null, out);
}

fn enumByLuid(_: [*c]dc.IDXGIFactory6, luid: dc.LUID, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(!d3d.sameGuid(riid, &d3d.iid.IDXGIAdapter1), @src());
    seen.luid_lookups += 1;
    for (config.adapters, 0..) |_, i| if (luidOf(i).LowPart == luid.LowPart) return newAdapter(i, out);
    return d3d.DXGI_ERROR_NOT_FOUND;
}

const factory_vtbl: dc.IDXGIFactory6Vtbl = .{
    .Release = factoryRelease,
    .EnumAdapterByGpuPreference = enumByPreference,
    .EnumWarpAdapter = enumWarp,
    .EnumAdapterByLuid = enumByLuid,
};

fn adapterRelease(this: [*c]dc.IDXGIAdapter1) callconv(.c) c_ulong {
    return drop(of(AdapterObj, this), &seen.live_adapters);
}

fn getDesc1(this: [*c]dc.IDXGIAdapter1, desc: [*c]dc.DXGI_ADAPTER_DESC1) callconv(.c) HRESULT {
    const a = of(AdapterObj, this);
    const cfg = adapterConfig(a.index);
    desc.* = .{
        .VendorId = cfg.vendor_id,
        .DeviceId = cfg.device_id,
        .DedicatedVideoMemory = cfg.dedicated_memory,
        .AdapterLuid = luidOf(a.index),
        .Flags = if (a.index == null) dc.DXGI_ADAPTER_FLAG_SOFTWARE else 0,
    };
    const n = std.unicode.utf8ToUtf16Le(desc.*.Description[0 .. desc.*.Description.len - 1], cfg.name) catch 0;
    desc.*.Description[n] = 0;
    return d3d.S_OK;
}

fn checkInterfaceSupport(this: [*c]dc.IDXGIAdapter1, riid: [*c]const dc.GUID, version: [*c]dc.LARGE_INTEGER) callconv(.c) HRESULT {
    const cfg = adapterConfig(of(AdapterObj, this).index);
    if (!d3d.sameGuid(riid, &d3d.iid.IDXGIDevice) or cfg.driver_version == 0) return d3d.DXGI_ERROR_UNSUPPORTED;
    version.*.QuadPart = @bitCast(cfg.driver_version);
    return d3d.S_OK;
}

const adapter_vtbl: dc.IDXGIAdapter1Vtbl = .{ .Release = adapterRelease, .GetDesc1 = getDesc1, .CheckInterfaceSupport = checkInterfaceSupport };

// ---------------------------------------------------------------- devices and the debug layer

const DeviceObj = struct {
    com: dc.ID3D12Device = .{ .lpVtbl = @constCast(&device_vtbl) },
    used: bool = false,
    adapter: ?usize = null,
    /// The reason it was removed (`remove`), which `GetDeviceRemovedReason` answers.
    removed: ?HRESULT = null,
    /// Whether it has made its serial fence (its first).
    made_fence: bool = false,
};
var devices: [8]DeviceObj = @splat(.{});

/// A stored debug-layer message.
const Message = struct { severity: dc.D3D12_MESSAGE_SEVERITY, text: []const u8 };

const InfoQueue = struct {
    com: dc.ID3D12InfoQueue = .{ .lpVtbl = @constCast(&info_vtbl) },
    used: bool = false,
    messages: [8]Message = undefined,
    count: usize = 0,
};
var info_queues: [8]InfoQueue = @splat(.{});

const DebugObj = struct {
    com: dc.ID3D12Debug = .{ .lpVtbl = @constCast(&debug_vtbl) },
    used: bool = false,
};
var debugs: [2]DebugObj = @splat(.{});

fn createFactory(flags: dc.UINT, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(flags != 0, @src());
    if (config.factory_result != d3d.S_OK) return config.factory_result;
    _ = gpu.bad(!d3d.sameGuid(riid, &d3d.iid.IDXGIFactory6), @src());
    const i = take(&factories);
    seen.live_factories += 1;
    out.* = &factories[i].com;
    return d3d.S_OK;
}

fn createDevice(adapter: [*c]dc.IUnknown, min_level: dc.D3D_FEATURE_LEVEL, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const call = seen.device_calls;
    seen.device_calls += 1;
    seen.last_min_feature_level = min_level;
    _ = gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12Device), @src());
    const a = of(AdapterObj, @as([*c]dc.IDXGIAdapter1, @ptrCast(adapter)));
    if (gpu.bad(!a.used, @src())) return d3d.E_INVALIDARG;
    if (config.fail_device_from) |from| if (call >= from) return d3d.E_OUTOFMEMORY;
    if (adapterConfig(a.index).feature_level < min_level) return d3d.DXGI_ERROR_UNSUPPORTED;
    const i = take(&devices);
    devices[i].adapter = a.index;
    seen.live_devices += 1;
    out.* = &devices[i].com;
    return d3d.S_OK;
}

fn getDebugInterface(riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12Debug), @src());
    if (!config.debug_layer) return d3d.E_NOINTERFACE;
    out.* = &debugs[take(&debugs)].com;
    return d3d.S_OK;
}

fn debugRelease(this: [*c]dc.ID3D12Debug) callconv(.c) c_ulong {
    var dummy: i32 = 1;
    return drop(of(DebugObj, this), &dummy);
}

fn enableDebugLayer(_: [*c]dc.ID3D12Debug) callconv(.c) void {
    _ = gpu.bad(seen.live_devices != 0, @src()); // after a device is made it is too late
    seen.debug_enabled = true;
}

const debug_vtbl: dc.ID3D12DebugVtbl = .{ .Release = debugRelease, .EnableDebugLayer = enableDebugLayer };

fn deviceOf(this: [*c]dc.ID3D12Device) *DeviceObj {
    return of(DeviceObj, this);
}

fn deviceRelease(this: [*c]dc.ID3D12Device) callconv(.c) c_ulong {
    return drop(deviceOf(this), &seen.live_devices);
}

fn deviceQueryInterface(_: [*c]dc.ID3D12Device, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (!seen.debug_enabled or !d3d.sameGuid(riid, &d3d.iid.ID3D12InfoQueue)) return d3d.E_NOINTERFACE;
    const i = take(&info_queues);
    seen.live_info_queues += 1;
    out.* = &info_queues[i].com;
    return d3d.S_OK;
}

fn checkFeatureSupport(this: [*c]dc.ID3D12Device, feature: dc.D3D12_FEATURE, data: ?*anyopaque, size: dc.UINT) callconv(.c) HRESULT {
    const cfg = adapterConfig(deviceOf(this).adapter);
    switch (feature) {
        dc.D3D12_FEATURE_FEATURE_LEVELS => {
            const fl: *dc.D3D12_FEATURE_DATA_FEATURE_LEVELS = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(fl.*)), @src())) return d3d.E_INVALIDARG;
            var best: dc.D3D_FEATURE_LEVEL = 0;
            for (fl.pFeatureLevelsRequested[0..fl.NumFeatureLevels]) |l| if (l <= cfg.feature_level) {
                best = @max(best, l);
            };
            fl.MaxSupportedFeatureLevel = best;
        },
        dc.D3D12_FEATURE_SHADER_MODEL => {
            const sm: *dc.D3D12_FEATURE_DATA_SHADER_MODEL = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(sm.*)), @src())) return d3d.E_INVALIDARG;
            if (sm.HighestShaderModel > config.runtime_shader_model) return d3d.E_INVALIDARG;
            sm.HighestShaderModel = @min(sm.HighestShaderModel, cfg.shader_model);
        },
        dc.D3D12_FEATURE_D3D12_OPTIONS => {
            const o: *dc.D3D12_FEATURE_DATA_D3D12_OPTIONS = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(o.*)), @src())) return d3d.E_INVALIDARG;
            o.* = .{ .ResourceBindingTier = cfg.binding_tier, .ResourceHeapTier = cfg.heap_tier };
        },
        dc.D3D12_FEATURE_ARCHITECTURE1 => {
            const a: *dc.D3D12_FEATURE_DATA_ARCHITECTURE1 = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(a.*)), @src())) return d3d.E_INVALIDARG;
            a.UMA = @intFromBool(cfg.uma);
            a.CacheCoherentUMA = @intFromBool(cfg.uma);
        },
        else => return d3d.E_INVALIDARG,
    }
    return d3d.S_OK;
}

fn getDeviceRemovedReason(this: [*c]dc.ID3D12Device) callconv(.c) HRESULT {
    return deviceOf(this).removed orelse d3d.S_OK;
}

fn infoRelease(this: [*c]dc.ID3D12InfoQueue) callconv(.c) c_ulong {
    return drop(of(InfoQueue, this), &seen.live_info_queues);
}

fn storedMessages(this: [*c]dc.ID3D12InfoQueue) callconv(.c) u64 {
    return of(InfoQueue, this).count;
}

fn getMessage(this: [*c]dc.ID3D12InfoQueue, index: u64, msg: [*c]dc.D3D12_MESSAGE, length: [*c]dc.SIZE_T) callconv(.c) HRESULT {
    const q = of(InfoQueue, this);
    if (gpu.bad(index >= q.count, @src())) return d3d.E_INVALIDARG;
    const m = q.messages[@intCast(index)];
    const need = @sizeOf(dc.D3D12_MESSAGE) + m.text.len + 1;
    if (msg == null) {
        length.* = need;
        return d3d.S_OK;
    }
    if (gpu.bad(length.* < need, @src())) return d3d.E_INVALIDARG;
    const text: [*]u8 = @as([*]u8, @ptrCast(msg)) + @sizeOf(dc.D3D12_MESSAGE);
    @memcpy(text[0..m.text.len], m.text);
    text[m.text.len] = 0;
    msg.* = .{ .Severity = m.severity, .pDescription = text, .DescriptionByteLength = m.text.len + 1 };
    return d3d.S_OK;
}

fn clearMessages(this: [*c]dc.ID3D12InfoQueue) callconv(.c) void {
    of(InfoQueue, this).count = 0;
}

const info_vtbl: dc.ID3D12InfoQueueVtbl = .{ .Release = infoRelease, .GetNumStoredMessages = storedMessages, .GetMessageA = getMessage, .ClearStoredMessages = clearMessages };

// ---------------------------------------------------------------- queues, fences and command lists

const Signal = struct { fence: usize, value: u64 };

const QueueObj = struct {
    com: dc.ID3D12CommandQueue = .{ .lpVtbl = @constCast(&queue_vtbl) },
    used: bool = false,
    device: usize = 0,
    /// Signals not reached yet, in order.
    signals: [64]Signal = undefined,
    pending: usize = 0,
    /// Allocators whose lists were executed since the last signal.
    unsignalled: [16]usize = undefined,
    unsignalled_count: usize = 0,
};
var queues: [8]QueueObj = @splat(.{});

const FenceObj = struct {
    com: dc.ID3D12Fence = .{ .lpVtbl = @constCast(&fence_vtbl) },
    used: bool = false,
    device: usize = 0,
    /// A device's first fence, which counts its serials.
    serial: bool = false,
    completed: u64 = 0,
};
var fences: [16]FenceObj = @splat(.{});

const AllocatorObj = struct {
    com: dc.ID3D12CommandAllocator = .{ .lpVtbl = @constCast(&allocator_vtbl) },
    used: bool = false,
    device: usize = 0,
    /// The fence and value the last submission of its lists signalled, if any.
    fence: ?usize = null,
    inflight: u64 = 0,
};
var allocators: [64]AllocatorObj = @splat(.{});

const ListObj = struct {
    com: dc.ID3D12GraphicsCommandList = .{ .lpVtbl = @constCast(&list_vtbl) },
    used: bool = false,
    allocator: usize = 0,
    open: bool = true,
    events_open: u32 = 0,
};
var lists: [64]ListObj = @splat(.{});

fn removedDevice(d: usize) bool {
    return devices[d].removed != null;
}

/// Whether allocator `a`'s last submission has not completed (on a device that is not removed).
fn inFlight(a: *const AllocatorObj) bool {
    const f = a.fence orelse return false;
    return !removedDevice(a.device) and fences[f].completed < a.inflight;
}

fn createQueue(this: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_COMMAND_QUEUE_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(desc.*.Type != dc.D3D12_COMMAND_LIST_TYPE_DIRECT or !d3d.sameGuid(riid, &d3d.iid.ID3D12CommandQueue), @src());
    if (config.create_queue_result != d3d.S_OK) return config.create_queue_result;
    const i = take(&queues);
    queues[i].device = deviceIndex(this);
    seen.live_queues += 1;
    out.* = &queues[i].com;
    return d3d.S_OK;
}

/// Whether the device method `name` fails this time (`Config.fail_method`).
fn fails(comptime name: []const u8) bool {
    const m = config.fail_method orelse return false;
    if (!std.mem.eql(u8, m, name)) return false;
    seen.method_calls += 1;
    return seen.method_calls > config.fail_after;
}

fn deviceIndex(this: [*c]dc.ID3D12Device) usize {
    return (@intFromPtr(deviceOf(this)) - @intFromPtr(&devices)) / @sizeOf(DeviceObj);
}

fn createFence(this: [*c]dc.ID3D12Device, initial: u64, flags: dc.D3D12_FENCE_FLAGS, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(flags != dc.D3D12_FENCE_FLAG_NONE or !d3d.sameGuid(riid, &d3d.iid.ID3D12Fence), @src());
    if (fails("CreateFence")) return d3d.E_OUTOFMEMORY;
    const dev = deviceOf(this);
    const i = take(&fences);
    fences[i].device = deviceIndex(this);
    fences[i].completed = initial;
    fences[i].serial = !dev.made_fence;
    dev.made_fence = true;
    seen.live_fences += 1;
    out.* = &fences[i].com;
    return d3d.S_OK;
}

fn createAllocator(this: [*c]dc.ID3D12Device, kind: dc.D3D12_COMMAND_LIST_TYPE, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(kind != dc.D3D12_COMMAND_LIST_TYPE_DIRECT or !d3d.sameGuid(riid, &d3d.iid.ID3D12CommandAllocator), @src());
    if (fails("CreateCommandAllocator")) return d3d.E_OUTOFMEMORY;
    const i = take(&allocators);
    allocators[i].device = deviceIndex(this);
    seen.live_allocators += 1;
    out.* = &allocators[i].com;
    return d3d.S_OK;
}

fn createList(_: [*c]dc.ID3D12Device, node: dc.UINT, kind: dc.D3D12_COMMAND_LIST_TYPE, allocator: [*c]dc.ID3D12CommandAllocator, pso: [*c]dc.ID3D12PipelineState, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(node != 0 or kind != dc.D3D12_COMMAND_LIST_TYPE_DIRECT or pso != null or !d3d.sameGuid(riid, &d3d.iid.ID3D12GraphicsCommandList), @src());
    if (fails("CreateCommandList")) return d3d.E_OUTOFMEMORY;
    const i = take(&lists);
    lists[i].allocator = allocatorIndex(allocator);
    seen.live_lists += 1;
    out.* = &lists[i].com;
    return d3d.S_OK;
}

fn allocatorIndex(a: [*c]dc.ID3D12CommandAllocator) usize {
    return (@intFromPtr(of(AllocatorObj, a)) - @intFromPtr(&allocators)) / @sizeOf(AllocatorObj);
}

const device_vtbl: dc.ID3D12DeviceVtbl = .{
    .QueryInterface = deviceQueryInterface,
    .Release = deviceRelease,
    .CheckFeatureSupport = checkFeatureSupport,
    .CreateCommandQueue = createQueue,
    .CreateFence = createFence,
    .CreateCommandAllocator = createAllocator,
    .CreateCommandList = createList,
    .GetDeviceRemovedReason = getDeviceRemovedReason,
};

fn queueRelease(this: [*c]dc.ID3D12CommandQueue) callconv(.c) c_ulong {
    return drop(of(QueueObj, this), &seen.live_queues);
}

fn execute(this: [*c]dc.ID3D12CommandQueue, count: dc.UINT, submitted: [*c]const [*c]dc.ID3D12CommandList) callconv(.c) void {
    const q = of(QueueObj, this);
    seen.executes += 1;
    seen.executed_lists += count;
    for (submitted[0..count]) |raw| {
        const l = of(ListObj, @as([*c]dc.ID3D12GraphicsCommandList, @ptrCast(raw)));
        if (gpu.bad(l.open, @src())) continue;
        q.unsignalled[q.unsignalled_count] = l.allocator;
        q.unsignalled_count += 1;
    }
}

fn queueSignal(this: [*c]dc.ID3D12CommandQueue, fence: [*c]dc.ID3D12Fence, value: u64) callconv(.c) HRESULT {
    const q = of(QueueObj, this);
    if (removedDevice(q.device)) return d3d.DXGI_ERROR_DEVICE_REMOVED;
    const f = fenceIndex(fence);
    if (fences[f].serial) seen.last_signal = value;
    for (q.unsignalled[0..q.unsignalled_count]) |a| {
        allocators[a].fence = f;
        allocators[a].inflight = value;
    }
    q.unsignalled_count = 0;
    q.signals[q.pending] = .{ .fence = f, .value = value };
    q.pending += 1;
    if (config.auto_complete) drain(q, q.pending);
    return d3d.S_OK;
}

/// Lets the GPU reach the first `n` pending signals of `q`.
fn drain(q: *QueueObj, n: usize) void {
    for (q.signals[0..n]) |s| fences[s.fence].completed = @max(fences[s.fence].completed, s.value);
    std.mem.copyForwards(Signal, q.signals[0 .. q.pending - n], q.signals[n..q.pending]);
    q.pending -= n;
}

fn timestampFrequency(this: [*c]dc.ID3D12CommandQueue, frequency: [*c]u64) callconv(.c) HRESULT {
    const cfg = adapterConfig(devices[of(QueueObj, this).device].adapter);
    if (cfg.timestamp_frequency == 0) return d3d.E_FAIL;
    frequency.* = cfg.timestamp_frequency;
    return d3d.S_OK;
}

const queue_vtbl: dc.ID3D12CommandQueueVtbl = .{ .Release = queueRelease, .ExecuteCommandLists = execute, .Signal = queueSignal, .GetTimestampFrequency = timestampFrequency };

fn fenceIndex(f: [*c]dc.ID3D12Fence) usize {
    return (@intFromPtr(of(FenceObj, f)) - @intFromPtr(&fences)) / @sizeOf(FenceObj);
}

fn fenceRelease(this: [*c]dc.ID3D12Fence) callconv(.c) c_ulong {
    return drop(of(FenceObj, this), &seen.live_fences);
}

fn completedValue(this: [*c]dc.ID3D12Fence) callconv(.c) u64 {
    const f = of(FenceObj, this);
    return if (removedDevice(f.device)) d3d.removed_fence_value else f.completed;
}

fn setEventOnCompletion(this: [*c]dc.ID3D12Fence, value: u64, handle: dc.HANDLE) callconv(.c) HRESULT {
    const e = eventOf(handle) orelse return d3d.E_INVALIDARG;
    e.fence = fenceIndex(this);
    e.value = value;
    return d3d.S_OK;
}

const fence_vtbl: dc.ID3D12FenceVtbl = .{ .Release = fenceRelease, .GetCompletedValue = completedValue, .SetEventOnCompletion = setEventOnCompletion };

fn allocatorRelease(this: [*c]dc.ID3D12CommandAllocator) callconv(.c) c_ulong {
    const a = of(AllocatorObj, this);
    _ = gpu.bad(a.used and inFlight(a), @src());
    return drop(a, &seen.live_allocators);
}

fn allocatorReset(this: [*c]dc.ID3D12CommandAllocator) callconv(.c) HRESULT {
    const a = of(AllocatorObj, this);
    seen.allocator_resets += 1;
    if (gpu.bad(inFlight(a) or recordingInto(allocatorIndex(this)), @src())) return d3d.E_FAIL;
    return d3d.S_OK;
}

/// Whether a list still records into allocator `a`.
fn recordingInto(a: usize) bool {
    for (lists) |l| if (l.used and l.open and l.allocator == a) return true;
    return false;
}

const allocator_vtbl: dc.ID3D12CommandAllocatorVtbl = .{ .Release = allocatorRelease, .Reset = allocatorReset };

fn listRelease(this: [*c]dc.ID3D12GraphicsCommandList) callconv(.c) c_ulong {
    const l = of(ListObj, this);
    _ = gpu.bad(l.used and inFlight(&allocators[l.allocator]), @src());
    return drop(l, &seen.live_lists);
}

fn listClose(this: [*c]dc.ID3D12GraphicsCommandList) callconv(.c) HRESULT {
    const l = of(ListObj, this);
    if (gpu.bad(!l.open or l.events_open != 0, @src())) return d3d.E_FAIL;
    l.open = false;
    return d3d.S_OK;
}

fn listReset(this: [*c]dc.ID3D12GraphicsCommandList, allocator: [*c]dc.ID3D12CommandAllocator, pso: [*c]dc.ID3D12PipelineState) callconv(.c) HRESULT {
    const l = of(ListObj, this);
    seen.list_resets += 1;
    if (gpu.bad(l.open or pso != null, @src())) return d3d.E_FAIL;
    l.open = true;
    l.allocator = allocatorIndex(allocator);
    return d3d.S_OK;
}

fn beginEvent(this: [*c]dc.ID3D12GraphicsCommandList, metadata: dc.UINT, data: ?*const anyopaque, size: dc.UINT) callconv(.c) void {
    const l = of(ListObj, this);
    _ = gpu.bad(!l.open, @src());
    l.events_open += 1;
    seen.labels_begun += 1;
    seen.last_label_metadata = metadata;
    seen.last_label_size = size;
    const text: [*]const u8 = @ptrCast(data.?);
    const n = @min(size, seen.last_label.len);
    seen.last_label = @splat(0);
    @memcpy(seen.last_label[0..n], text[0..n]);
}

fn endEvent(this: [*c]dc.ID3D12GraphicsCommandList) callconv(.c) void {
    const l = of(ListObj, this);
    if (gpu.bad(l.events_open == 0, @src())) return;
    l.events_open -= 1;
    seen.labels_ended += 1;
}

const list_vtbl: dc.ID3D12GraphicsCommandListVtbl = .{ .Release = listRelease, .Close = listClose, .Reset = listReset, .BeginEvent = beginEvent, .EndEvent = endEvent };

// ---------------------------------------------------------------- events

const EventObj = struct {
    used: bool = false,
    /// The fence and value it was set to complete on, if any.
    fence: ?usize = null,
    value: u64 = 0,
};
var event_objs: [32]EventObj = @splat(.{});

fn eventOf(handle: dc.HANDLE) ?*EventObj {
    const p = handle orelse return null;
    const e: *EventObj = @ptrCast(@alignCast(p));
    return if (e.used) e else null;
}

/// Whether event `e` is signalled: its fence reached its value, or its device is removed (which signals every event).
fn signalled(e: *const EventObj) bool {
    const f = e.fence orelse return false;
    return removedDevice(fences[f].device) or fences[f].completed >= e.value;
}

fn createEvent() callconv(.c) dc.HANDLE {
    if (config.event_fails) return null;
    const i = take(&event_objs);
    seen.live_events += 1;
    return &event_objs[i];
}

fn waitEvent(handle: dc.HANDLE, ms: u32) callconv(.c) u32 {
    const e = eventOf(handle).?; // the backend waits only on an event it made
    seen.waits += 1;
    seen.last_wait_value = e.value;
    seen.last_wait_ms = ms;
    if (config.on_wait) |f| f();
    // Waiting with no timeout, the CPU lets the GPU run as far as the signal it waits for.
    if (ms == d3d.infinite and !signalled(e)) if (e.fence) |f| reach(f, e.value);
    if (!signalled(e)) return d3d.WAIT_TIMEOUT;
    e.fence = null; // an auto-reset event, and the fence forgets it once it fired
    return d3d.WAIT_OBJECT_0;
}

/// Drains the queue that signals `value` on fence `f` up to that signal, if one does.
fn reach(f: usize, value: u64) void {
    for (&queues) |*q| if (q.used) {
        for (q.signals[0..q.pending], 0..) |s, i| if (s.fence == f and s.value >= value) return drain(q, i + 1);
    };
}

fn closeEvent(handle: dc.HANDLE) callconv(.c) void {
    const e = eventOf(handle) orelse return gpu.violate(@src());
    // The fence would signal whatever reuses the handle.
    if (e.fence) |f| _ = gpu.bad(fences[f].used and !signalled(e), @src());
    e.used = false;
    seen.live_events -= 1;
}

// ---------------------------------------------------------------- the source and test controls

const entry: d3d.Entry = .{
    .createFactory = createFactory,
    .createDevice = createDevice,
    .getDebugInterface = getDebugInterface,
    .createEvent = createEvent,
    .waitEvent = waitEvent,
    .closeEvent = closeEvent,
};

/// The fake as the D3D12 backend's source, and no other backend's.
pub fn source() hal.Source {
    return .{ .d3d12 = .{ .fake = &entry } };
}

/// The fake's entry points, for tests that drive the backend directly.
pub fn entryPoints() *const d3d.Entry {
    return &entry;
}

/// Starts a test with `c`, forgetting every object and what was seen.
pub fn reset(c: Config) void {
    config = c;
    seen = .{};
    gpu.reset();
    factories = @splat(.{});
    adapter_objs = @splat(.{});
    devices = @splat(.{});
    info_queues = @splat(.{});
    debugs = @splat(.{});
    queues = @splat(.{});
    fences = @splat(.{});
    allocators = @splat(.{});
    lists = @splat(.{});
    event_objs = @splat(.{});
}

/// Sets every serial fence (a device's first) to read `value`, as the GPU would after finishing it; the signals up to it are
/// reached. The value may go backwards, to test that the port does not.
pub fn setCompleted(value: u64) void {
    for (&queues) |*q| if (q.used) {
        var n: usize = 0;
        while (n < q.pending and !(fences[q.signals[n].fence].serial and q.signals[n].value > value)) n += 1;
        drain(q, n);
    };
    for (&fences) |*f| if (f.used and f.serial) {
        f.completed = value;
    };
}

/// Removes every live device with `reason`: its calls fail, its fences read `UINT64_MAX` and its events are signalled.
pub fn remove(reason: HRESULT) void {
    for (&devices) |*d| if (d.used) {
        d.removed = reason;
    };
    gpu.dead = true;
}

/// Stores a debug-layer message in every live info queue.
pub fn addMessage(severity: dc.D3D12_MESSAGE_SEVERITY, text: []const u8) void {
    for (&info_queues) |*q| if (q.used) {
        q.messages[q.count] = .{ .severity = severity, .text = text };
        q.count += 1;
    };
}

/// Whether nothing the fake made is alive and nothing broke a rule.
pub fn expectNothingLive() !void {
    const t = std.testing;
    inline for (.{ "live_factories", "live_adapters", "live_devices", "live_queues", "live_fences", "live_allocators", "live_lists", "live_info_queues", "live_events" }) |f| {
        t.expectEqual(@as(i32, 0), @field(seen, f)) catch |e| {
            std.debug.print("fake_d3d12: {s} = {d}\n", .{ f, @field(seen, f) });
            return e;
        };
    }
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
}
