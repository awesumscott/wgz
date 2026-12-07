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
    /// Whether DXGI offers tearing (`DXGI_FEATURE_PRESENT_ALLOW_TEARING`).
    tearing: bool = true,
    /// Whether a present gives its frame back to the swapchain's waitable at once. Off, the frame stays queued (an occluded or
    /// slow window), so the next wait on the waitable times out.
    present_frees: bool = true,
    /// What a `Present` that is made answers (`DXGI_STATUS_OCCLUDED`, say).
    present_result: HRESULT = d3d.S_OK,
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
    live_swapchains: i32 = 0,
    live_resources: i32 = 0,
    live_descriptor_heaps: i32 = 0,
    live_heaps: i32 = 0,
    /// Heaps made, and buffer copies executed.
    heaps_made: u32 = 0,
    buffer_copies: u32 = 0,
    /// The flags of the last `MakeWindowAssociation`.
    window_flags: u32 = 0,
    /// The description the last swapchain was made with, and the frame latency it was given.
    swapchain_desc: dc.DXGI_SWAP_CHAIN_DESC1 = .{},
    max_latency: u32 = 0,
    /// `ResizeBuffers` calls, with the size, count and format of the last.
    resizes: u32 = 0,
    last_resize: struct { count: u32 = 0, width: u32 = 0, height: u32 = 0, format: dc.DXGI_FORMAT = 0 } = .{},
    /// Presents made, with the sync interval and flags of the last.
    presents: u32 = 0,
    last_sync_interval: u32 = 0,
    last_present_flags: u32 = 0,
    /// Transitions and UAV barriers executed.
    transitions: u32 = 0,
    uav_barriers: u32 = 0,
    /// Render-target clears executed, and the colour of the last.
    clears: u32 = 0,
    last_clear: [4]f32 = @splat(0),
    discards: u32 = 0,
    /// `OMSetRenderTargets` calls executed, and how many targets the last set.
    target_sets: u32 = 0,
    render_targets: u32 = 0,
    /// The viewport, scissor rectangle and stencil reference last set.
    viewport: gpu.Viewport = .{ .x = 0, .y = 0, .width = 0, .height = 0, .min_depth = 0, .max_depth = 0 },
    scissor: gpu.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    stencil_ref: u32 = 0,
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

fn factoryFeature(_: [*c]dc.IDXGIFactory6, feature: dc.DXGI_FEATURE, data: ?*anyopaque, size: dc.UINT) callconv(.c) HRESULT {
    if (gpu.bad(feature != dc.DXGI_FEATURE_PRESENT_ALLOW_TEARING or size != @sizeOf(dc.WINBOOL), @src())) return d3d.E_INVALIDARG;
    const out: *dc.WINBOOL = @ptrCast(@alignCast(data.?));
    out.* = @intFromBool(config.tearing);
    return d3d.S_OK;
}

fn makeWindowAssociation(_: [*c]dc.IDXGIFactory6, window: dc.HWND, flags: dc.UINT) callconv(.c) HRESULT {
    _ = gpu.bad(!windowOf(window).alive, @src());
    seen.window_flags = flags;
    return d3d.S_OK;
}

const factory_vtbl: dc.IDXGIFactory6Vtbl = .{
    .Release = factoryRelease,
    .EnumAdapterByGpuPreference = enumByPreference,
    .EnumWarpAdapter = enumWarp,
    .EnumAdapterByLuid = enumByLuid,
    .CheckFeatureSupport = factoryFeature,
    .MakeWindowAssociation = makeWindowAssociation,
    .CreateSwapChainForHwnd = createSwapChainForHwnd,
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
    /// What it recorded since its last reset, executed in order by `ExecuteCommandLists`.
    cmds: std.ArrayList(Cmd) = .empty,
};

/// A command as a list records it, with the descriptors it names already read (D3D12 reads a CPU descriptor when the command is
/// recorded, so its slot may be reused after).
const Cmd = union(enum) {
    transition: struct { res: usize, sub: u32, before: u32, after: u32 },
    uav: ?usize,
    clear: struct { res: usize, format: dc.DXGI_FORMAT, color: [4]f32 },
    targets: struct { count: u32, res: [8]usize },
    discard: usize,
    viewport: gpu.Viewport,
    scissor: gpu.Rect,
    stencil_ref: u32,
    copy: struct { dst: usize, dst_offset: u64, src: usize, src_offset: u64, size: u64 },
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
    .CreateDescriptorHeap = createDescriptorHeap,
    .GetDescriptorHandleIncrementSize = descriptorIncrement,
    .CreateRenderTargetView = createRenderTargetView,
    .CreateHeap = createHeap,
    .CreatePlacedResource = createPlacedResource,
    .CreateCommittedResource = createCommittedResource,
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
        for (l.cmds.items) |cmd| run(cmd);
    }
    decay();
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
    for (&resources) |*r| if (r.used and r.touched) {
        r.touched = false;
        r.fence = f;
        r.inflight = value;
    };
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
    l.cmds.clearAndFree(std.heap.page_allocator);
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
    l.cmds.clearRetainingCapacity();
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

const list_vtbl: dc.ID3D12GraphicsCommandListVtbl = .{
    .Release = listRelease,
    .Close = listClose,
    .Reset = listReset,
    .BeginEvent = beginEvent,
    .EndEvent = endEvent,
    .ResourceBarrier = resourceBarrier,
    .ClearRenderTargetView = clearRenderTargetView,
    .OMSetRenderTargets = setRenderTargets,
    .DiscardResource = discardResource,
    .RSSetViewports = setViewports,
    .RSSetScissorRects = setScissorRects,
    .OMSetStencilRef = setStencilRef,
    .CopyBufferRegion = copyBufferRegion,
};

// ---------------------------------------------------------------- windows

/// A window a test makes: its client size and whether it still exists. Its address is its HWND (`hwnd`).
pub const Window = struct {
    width: u32 = 64,
    height: u32 = 32,
    alive: bool = true,
};

/// The HWND of `w`.
pub fn hwnd(w: *Window) dc.HWND {
    return @ptrCast(w);
}

fn windowOf(h: dc.HWND) *Window {
    return @ptrCast(@alignCast(h));
}

/// `GetClientRect`: the window's client size, or a failure once it is gone.
fn getClientRect(h: dc.HWND, rect: *dc.RECT) callconv(.c) c_int {
    const w = windowOf(h);
    if (!w.alive) return 0;
    rect.* = .{ .left = 0, .top = 0, .right = @intCast(w.width), .bottom = @intCast(w.height) };
    return 1;
}

// ---------------------------------------------------------------- resources

/// A buffer or a texture. A texture's texels live on `fake/gpu.zig`'s images, in memory of its own; a buffer's bytes on its
/// buffers, in a heap or (committed) in memory of its own.
const ResourceObj = struct {
    com: dc.ID3D12Resource = .{ .lpVtbl = @constCast(&resource_vtbl) },
    used: bool = false,
    refs: u32 = 0,
    buffer: bool = false,
    /// Its slot of `gpu.imgs` or `gpu.bufs`, and the slot of `gpu.mems` it is in.
    slot: usize = 0,
    mem: usize = 0,
    /// Whether it owns `mem` (a texture, a committed buffer), or the heap it is placed in.
    owns_mem: bool = false,
    heap: ?usize = null,
    heap_type: dc.D3D12_HEAP_TYPE = dc.D3D12_HEAP_TYPE_DEFAULT,
    /// Promoted from `COMMON` by a use in the list executing (a buffer of the GPU's own).
    promoted: bool = false,
    /// Maps not unmapped.
    maps: u32 = 0,
    format: dc.DXGI_FORMAT = 0,
    /// Its state after the work executed so far.
    state: u32 = 0,
    /// The swapchain whose back buffer it is (which holds one reference).
    swapchain: ?usize = null,
    /// Named by a list executed since the queue's last signal; then the fence and value of the signal after it.
    touched: bool = false,
    fence: ?usize = null,
    inflight: u64 = 0,
};
var resources: [64]ResourceObj = @splat(.{});

fn resourceIndex(r: [*c]dc.ID3D12Resource) usize {
    return (@intFromPtr(of(ResourceObj, r)) - @intFromPtr(&resources)) / @sizeOf(ResourceObj);
}

/// The live resource `r` is, or null (a violation) when it was released.
fn liveResource(r: [*c]dc.ID3D12Resource) ?usize {
    const i = resourceIndex(r);
    if (gpu.bad(!resources[i].used, @src())) return null;
    return i;
}

/// Bytes per texel of the formats a back buffer can have.
fn texelSize(f: dc.DXGI_FORMAT) u32 {
    return if (f == dc.DXGI_FORMAT_R16G16B16A16_FLOAT) 8 else 4;
}

/// A texture of `width` by `height` texels of `f`, in memory of its own (poisoned), with one reference.
fn newTexture(width: u32, height: u32, f: dc.DXGI_FORMAT) usize {
    const i = take(&resources);
    const r = &resources[i];
    r.refs = 1;
    r.format = f;
    r.slot = freeSlot(&gpu.imgs);
    const texel = texelSize(f);
    r.mem = newMem(@as(u64, width) * height * texel);
    r.owns_mem = true;
    gpu.createImage(r.slot, .{ .texel = texel, .width = width, .height = height, .format = f, .swap = true });
    gpu.bindImage(r.slot, r.mem, 0);
    seen.live_resources += 1;
    return i;
}

/// A slot of `slots` (one of `fake/gpu.zig`'s arrays) nothing uses.
fn freeSlot(slots: anytype) usize {
    for (slots, 0..) |s, i| if (!s.used) return i;
    @panic("fake_d3d12: out of slots");
}

/// Drops one reference to resource `i`; the last frees it, which is a violation while a submission that uses it runs.
fn unref(i: usize) c_ulong {
    const r = &resources[i];
    if (gpu.bad(!r.used, @src())) return 0;
    r.refs -= 1;
    if (r.refs != 0) return r.refs;
    if (r.fence) |f| _ = gpu.bad(fences[f].completed < r.inflight and !gpu.dead, @src());
    if (r.buffer) {
        gpu.bufs[r.slot].segs.deinit(std.heap.page_allocator);
        gpu.bufs[r.slot] = .{};
    } else gpu.destroyImage(r.slot);
    if (r.owns_mem) freeMem(r.mem);
    if (r.heap) |h| heaps[h].placed -= 1;
    r.used = false;
    seen.live_resources -= 1;
    return 0;
}

fn resourceAddRef(this: [*c]dc.ID3D12Resource) callconv(.c) c_ulong {
    const r = &resources[resourceIndex(this)];
    r.refs += 1;
    return r.refs;
}

fn resourceRelease(this: [*c]dc.ID3D12Resource) callconv(.c) c_ulong {
    return unref(resourceIndex(this));
}

const resource_vtbl: dc.ID3D12ResourceVtbl = .{ .AddRef = resourceAddRef, .Release = resourceRelease, .Map = mapResource, .Unmap = unmapResource };

/// The bytes of texture resource `i`, as the GPU would see them.
pub fn textureBytes(i: usize) []u8 {
    return gpu.imageContents(resources[i].slot).?;
}

// ---------------------------------------------------------------- descriptor heaps

/// The distance between two descriptors of a heap.
const descriptor_increment = 32;

const Descriptor = struct { res: ?usize = null, format: dc.DXGI_FORMAT = 0 };

const DescriptorHeapObj = struct {
    com: dc.ID3D12DescriptorHeap = .{ .lpVtbl = @constCast(&descriptor_heap_vtbl) },
    used: bool = false,
    kind: dc.D3D12_DESCRIPTOR_HEAP_TYPE = 0,
    descs: []Descriptor = &.{},
};
var descriptor_heaps: [8]DescriptorHeapObj = @splat(.{});

fn createDescriptorHeap(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_DESCRIPTOR_HEAP_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12DescriptorHeap) or desc.*.NumDescriptors == 0, @src());
    if (fails("CreateDescriptorHeap")) return d3d.E_OUTOFMEMORY;
    // Render-target and depth-stencil heaps are never shader-visible.
    _ = gpu.bad(desc.*.Type == dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV and desc.*.Flags != dc.D3D12_DESCRIPTOR_HEAP_FLAG_NONE, @src());
    const i = take(&descriptor_heaps);
    descriptor_heaps[i].kind = desc.*.Type;
    descriptor_heaps[i].descs = std.heap.page_allocator.alloc(Descriptor, desc.*.NumDescriptors) catch @panic("fake_d3d12: out of memory");
    @memset(descriptor_heaps[i].descs, .{});
    seen.live_descriptor_heaps += 1;
    out.* = &descriptor_heaps[i].com;
    return d3d.S_OK;
}

fn descriptorHeapRelease(this: [*c]dc.ID3D12DescriptorHeap) callconv(.c) c_ulong {
    const h = of(DescriptorHeapObj, this);
    std.heap.page_allocator.free(h.descs);
    h.descs = &.{};
    return drop(h, &seen.live_descriptor_heaps);
}

fn heapStart(this: [*c]dc.ID3D12DescriptorHeap, ret: [*c]dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) [*c]dc.D3D12_CPU_DESCRIPTOR_HANDLE {
    const i = (@intFromPtr(of(DescriptorHeapObj, this)) - @intFromPtr(&descriptor_heaps)) / @sizeOf(DescriptorHeapObj);
    ret.* = .{ .ptr = (i + 1) << 32 };
    return ret;
}

const descriptor_heap_vtbl: dc.ID3D12DescriptorHeapVtbl = .{ .Release = descriptorHeapRelease, .GetCPUDescriptorHandleForHeapStart = heapStart };

fn descriptorIncrement(_: [*c]dc.ID3D12Device, _: dc.D3D12_DESCRIPTOR_HEAP_TYPE) callconv(.c) dc.UINT {
    return descriptor_increment;
}

/// The descriptor a CPU handle names, or null (a violation) when it is in no live heap of `kind`.
fn descriptorAt(handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE, kind: dc.D3D12_DESCRIPTOR_HEAP_TYPE) ?*Descriptor {
    const heap = (handle.ptr >> 32) -% 1;
    const offset = handle.ptr & 0xffff_ffff;
    if (gpu.bad(heap >= descriptor_heaps.len or offset % descriptor_increment != 0, @src())) return null;
    const h = &descriptor_heaps[heap];
    if (gpu.bad(!h.used or h.kind != kind or offset / descriptor_increment >= h.descs.len, @src())) return null;
    return &h.descs[offset / descriptor_increment];
}

fn createRenderTargetView(_: [*c]dc.ID3D12Device, res: [*c]dc.ID3D12Resource, desc: [*c]const dc.D3D12_RENDER_TARGET_VIEW_DESC, handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const d = descriptorAt(handle, dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV) orelse return;
    const i = liveResource(res) orelse return;
    var f = resources[i].format;
    if (desc != null) {
        _ = gpu.bad(desc.*.ViewDimension != dc.D3D12_RTV_DIMENSION_TEXTURE2D or desc.*.unnamed_0.Texture2D.MipSlice != 0, @src());
        // A view may read the texels as their sRGB or linear sibling, nothing else.
        _ = gpu.bad(linearOf(desc.*.Format) != linearOf(f), @src());
        f = desc.*.Format;
    }
    d.* = .{ .res = i, .format = f };
}

/// The linear format of an sRGB one (and any other unchanged).
fn linearOf(f: dc.DXGI_FORMAT) dc.DXGI_FORMAT {
    return switch (f) {
        dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB => dc.DXGI_FORMAT_R8G8B8A8_UNORM,
        dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB => dc.DXGI_FORMAT_B8G8R8A8_UNORM,
        else => f,
    };
}

// ---------------------------------------------------------------- swapchains

const SwapchainObj = struct {
    com: dc.IDXGISwapChain3 = .{ .lpVtbl = @constCast(&swapchain_vtbl) },
    used: bool = false,
    refs: u32 = 0,
    queue: usize = 0,
    window: *Window = undefined,
    desc: dc.DXGI_SWAP_CHAIN_DESC1 = .{},
    buffers: [16]usize = undefined,
    current: u32 = 0,
    /// The frame latency, and the frames the waitable lets an acquire have now.
    latency: u32 = 3,
    frames: u32 = 3,
    /// What the window shows: the texels of the last present.
    screen: []u8 = &.{},
};
var swapchains: [4]SwapchainObj = @splat(.{});

/// The formats a flip-model swapchain's buffers can have.
fn flipFormat(f: dc.DXGI_FORMAT) bool {
    return switch (f) {
        dc.DXGI_FORMAT_B8G8R8A8_UNORM, dc.DXGI_FORMAT_R8G8B8A8_UNORM, dc.DXGI_FORMAT_R16G16B16A16_FLOAT, dc.DXGI_FORMAT_R10G10B10A2_UNORM => true,
        else => false,
    };
}

fn swapchainIndex(this: [*c]dc.IDXGISwapChain3) usize {
    return (@intFromPtr(of(SwapchainObj, this)) - @intFromPtr(&swapchains)) / @sizeOf(SwapchainObj);
}

fn queueIndex(q: *QueueObj) usize {
    return (@intFromPtr(q) - @intFromPtr(&queues)) / @sizeOf(QueueObj);
}

/// The back buffers of swapchain `i`, as its description says, in `PRESENT`.
fn makeBuffers(i: usize) void {
    const sc = &swapchains[i];
    for (sc.buffers[0..sc.desc.BufferCount]) |*b| {
        b.* = newTexture(sc.desc.Width, sc.desc.Height, sc.desc.Format);
        resources[b.*].swapchain = i;
    }
    sc.current = 0;
}

/// Lets go of the back buffers of `sc`: their only reference must be the swapchain's.
fn dropBuffers(sc: *SwapchainObj) void {
    for (sc.buffers[0..sc.desc.BufferCount]) |b| {
        _ = gpu.bad(resources[b].refs != 1, @src()); // a back-buffer reference outstanding
        _ = unref(b);
    }
}

/// Whether `desc` breaks a rule of flip-model swapchains.
fn badSwapchainDesc(desc: *const dc.DXGI_SWAP_CHAIN_DESC1) bool {
    const effect = desc.SwapEffect == dc.DXGI_SWAP_EFFECT_FLIP_DISCARD or desc.SwapEffect == dc.DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
    const tearing = desc.Flags & dc.DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING != 0;
    return !effect or desc.BufferCount < 2 or desc.BufferCount > 16 or desc.SampleDesc.Count != 1 or !flipFormat(desc.Format) or
        desc.BufferUsage & dc.DXGI_USAGE_RENDER_TARGET_OUTPUT == 0 or (tearing and !config.tearing);
}

fn createSwapChainForHwnd(_: [*c]dc.IDXGIFactory6, device: [*c]dc.IUnknown, h: dc.HWND, desc: [*c]const dc.DXGI_SWAP_CHAIN_DESC1, full: [*c]const dc.DXGI_SWAP_CHAIN_FULLSCREEN_DESC, output: [*c]dc.IDXGIOutput, out: [*c][*c]dc.IDXGISwapChain1) callconv(.c) HRESULT {
    // A D3D12 swapchain is made on the queue that presents.
    const q = of(QueueObj, @as([*c]dc.ID3D12CommandQueue, @ptrCast(device)));
    if (gpu.bad(!q.used or full != null or output != null or badSwapchainDesc(desc), @src())) return d3d.E_INVALIDARG;
    if (fails("CreateSwapChainForHwnd")) return d3d.E_OUTOFMEMORY;
    const w = windowOf(h);
    if (!w.alive) return d3d.E_INVALIDARG;
    for (swapchains) |sc| if (sc.used and sc.window == w) return d3d.E_ACCESSDENIED; // one swapchain per window
    const i = take(&swapchains);
    const sc = &swapchains[i];
    sc.refs = 1;
    sc.queue = queueIndex(q);
    sc.window = w;
    sc.desc = desc.*;
    if (sc.desc.Width == 0) sc.desc.Width = w.width;
    if (sc.desc.Height == 0) sc.desc.Height = w.height;
    seen.swapchain_desc = sc.desc;
    seen.live_swapchains += 1;
    makeBuffers(i);
    out.* = @ptrCast(&sc.com);
    return d3d.S_OK;
}

fn swapchainQueryInterface(this: [*c]dc.IDXGISwapChain3, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (!d3d.sameGuid(riid, &d3d.iid.IDXGISwapChain3)) return d3d.E_NOINTERFACE;
    swapchains[swapchainIndex(this)].refs += 1;
    out.* = this;
    return d3d.S_OK;
}

fn swapchainRelease(this: [*c]dc.IDXGISwapChain3) callconv(.c) c_ulong {
    const sc = &swapchains[swapchainIndex(this)];
    if (gpu.bad(!sc.used, @src())) return 0;
    sc.refs -= 1;
    if (sc.refs != 0) return sc.refs;
    dropBuffers(sc);
    std.heap.page_allocator.free(sc.screen);
    sc.screen = &.{};
    sc.used = false;
    seen.live_swapchains -= 1;
    return 0;
}

fn getBuffer(this: [*c]dc.IDXGISwapChain3, index: dc.UINT, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const sc = &swapchains[swapchainIndex(this)];
    if (gpu.bad(index >= sc.desc.BufferCount or !d3d.sameGuid(riid, &d3d.iid.ID3D12Resource), @src())) return d3d.E_INVALIDARG;
    if (fails("GetBuffer")) return d3d.E_FAIL;
    const r = &resources[sc.buffers[index]];
    r.refs += 1;
    out.* = &r.com;
    return d3d.S_OK;
}

fn resizeBuffers(this: [*c]dc.IDXGISwapChain3, count: dc.UINT, width: dc.UINT, height: dc.UINT, f: dc.DXGI_FORMAT, flags: dc.UINT) callconv(.c) HRESULT {
    const sc = &swapchains[swapchainIndex(this)];
    seen.resizes += 1;
    seen.last_resize = .{ .count = count, .width = width, .height = height, .format = f };
    // The flags a swapchain was made with stay (tearing and the waitable cannot be added or dropped).
    if (gpu.bad(flags != sc.desc.Flags or (f != 0 and !flipFormat(f)) or count > 16 or (count != 0 and count < 2), @src())) return d3d.E_INVALIDARG;
    // Nothing the GPU still runs may name a back buffer.
    _ = gpu.bad(queues[sc.queue].pending != 0, @src());
    if (fails("ResizeBuffers")) return d3d.E_OUTOFMEMORY;
    dropBuffers(sc);
    if (count != 0) sc.desc.BufferCount = count;
    sc.desc.Width = if (width != 0) width else sc.window.width;
    sc.desc.Height = if (height != 0) height else sc.window.height;
    if (f != 0) sc.desc.Format = f;
    makeBuffers(swapchainIndex(this));
    return d3d.S_OK;
}

fn currentBackBuffer(this: [*c]dc.IDXGISwapChain3) callconv(.c) dc.UINT {
    return swapchains[swapchainIndex(this)].current;
}

fn setMaximumFrameLatency(this: [*c]dc.IDXGISwapChain3, latency: dc.UINT) callconv(.c) HRESULT {
    const sc = &swapchains[swapchainIndex(this)];
    if (gpu.bad(latency == 0 or latency > 16 or sc.desc.Flags & dc.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT == 0, @src())) return d3d.E_INVALIDARG;
    sc.latency = latency;
    sc.frames = @min(sc.frames, latency);
    seen.max_latency = latency;
    return d3d.S_OK;
}

fn latencyWaitable(this: [*c]dc.IDXGISwapChain3) callconv(.c) dc.HANDLE {
    const i = swapchainIndex(this);
    if (gpu.bad(swapchains[i].desc.Flags & dc.DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT == 0, @src())) return null;
    const e = take(&event_objs);
    event_objs[e].swapchain = i;
    seen.live_events += 1;
    return &event_objs[e];
}

fn present(this: [*c]dc.IDXGISwapChain3, sync_interval: dc.UINT, flags: dc.UINT) callconv(.c) HRESULT {
    const sc = &swapchains[swapchainIndex(this)];
    if (removedDevice(queues[sc.queue].device)) return d3d.DXGI_ERROR_DEVICE_REMOVED;
    const tearing = flags & dc.DXGI_PRESENT_ALLOW_TEARING != 0;
    _ = gpu.bad(sync_interval > 4 or (tearing and (sync_interval != 0 or sc.desc.Flags & dc.DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING == 0)), @src());
    const back = &resources[sc.buffers[sc.current]];
    _ = gpu.bad(back.state != dc.D3D12_RESOURCE_STATE_PRESENT, @src());
    seen.presents += 1;
    seen.last_sync_interval = sync_interval;
    seen.last_present_flags = flags;
    // The window shows the buffer; flip-discard leaves the buffer undefined for its next frame.
    const bytes = textureBytes(sc.buffers[sc.current]);
    if (sc.screen.len != bytes.len) {
        std.heap.page_allocator.free(sc.screen);
        sc.screen = std.heap.page_allocator.alloc(u8, bytes.len) catch @panic("fake_d3d12: out of memory");
    }
    @memcpy(sc.screen, bytes);
    @memset(bytes, gpu.poison_byte);
    sc.current = (sc.current + 1) % sc.desc.BufferCount;
    if (config.present_frees) sc.frames = @min(sc.latency, sc.frames + 1);
    return config.present_result;
}

const swapchain_vtbl: dc.IDXGISwapChain3Vtbl = .{
    .QueryInterface = swapchainQueryInterface,
    .Release = swapchainRelease,
    .Present = present,
    .GetBuffer = getBuffer,
    .ResizeBuffers = resizeBuffers,
    .GetCurrentBackBufferIndex = currentBackBuffer,
    .SetMaximumFrameLatency = setMaximumFrameLatency,
    .GetFrameLatencyWaitableObject = latencyWaitable,
};

/// What the window `w` shows: the texels of its swapchain's last present, or null when it has no swapchain or nothing was
/// presented.
pub fn screenOf(w: *const Window) ?[]const u8 {
    for (&swapchains) |*sc| if (sc.used and sc.window == w and sc.screen.len != 0) return sc.screen;
    return null;
}

/// Lets the swapchain on `w` have `n` more frames from its waitable (a frame the window finished showing).
pub fn freeFrames(w: *const Window, n: u32) void {
    for (&swapchains) |*sc| if (sc.used and sc.window == w) {
        sc.frames = @min(sc.latency, sc.frames + n);
    };
}

// ---------------------------------------------------------------- recording and executing

/// The list `this` is, which must be recording.
fn recording(this: [*c]dc.ID3D12GraphicsCommandList) ?*ListObj {
    const l = of(ListObj, this);
    if (gpu.bad(!l.open, @src())) return null;
    return l;
}

fn record(l: *ListObj, cmd: Cmd) void {
    l.cmds.append(std.heap.page_allocator, cmd) catch @panic("fake_d3d12: out of memory");
}

fn resourceBarrier(this: [*c]dc.ID3D12GraphicsCommandList, count: dc.UINT, barriers: [*c]const dc.D3D12_RESOURCE_BARRIER) callconv(.c) void {
    const l = recording(this) orelse return;
    _ = gpu.bad(count == 0, @src());
    for (barriers[0..count]) |b| {
        _ = gpu.bad(b.Flags != dc.D3D12_RESOURCE_BARRIER_FLAG_NONE, @src());
        switch (b.Type) {
            dc.D3D12_RESOURCE_BARRIER_TYPE_TRANSITION => {
                const tr = b.unnamed_0.Transition;
                const i = liveResource(tr.pResource) orelse continue;
                record(l, .{ .transition = .{ .res = i, .sub = tr.Subresource, .before = tr.StateBefore, .after = tr.StateAfter } });
            },
            dc.D3D12_RESOURCE_BARRIER_TYPE_UAV => {
                const r = b.unnamed_0.UAV.pResource;
                record(l, .{ .uav = if (r == null) null else liveResource(r) orelse continue });
            },
            else => gpu.violate(@src()),
        }
    }
}

fn clearRenderTargetView(this: [*c]dc.ID3D12GraphicsCommandList, rtv: dc.D3D12_CPU_DESCRIPTOR_HANDLE, color: [*c]const dc.FLOAT, rect_count: dc.UINT, rects: [*c]const dc.D3D12_RECT) callconv(.c) void {
    const l = recording(this) orelse return;
    _ = gpu.bad(rect_count != 0 or rects != null, @src());
    const d = descriptorAt(rtv, dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV) orelse return;
    const i = d.res orelse return gpu.violate(@src());
    if (gpu.bad(!resources[i].used, @src())) return;
    record(l, .{ .clear = .{ .res = i, .format = d.format, .color = color[0..4].* } });
}

fn setRenderTargets(this: [*c]dc.ID3D12GraphicsCommandList, count: dc.UINT, handles: [*c]const dc.D3D12_CPU_DESCRIPTOR_HANDLE, single: dc.WINBOOL, depth: [*c]const dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const l = recording(this) orelse return;
    _ = gpu.bad(count > 8 or single != 0 or depth != null, @src());
    var cmd: Cmd = .{ .targets = .{ .count = count, .res = undefined } };
    for (handles[0..count], cmd.targets.res[0..count]) |h, *r| {
        const d = descriptorAt(h, dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV) orelse return;
        r.* = d.res orelse return gpu.violate(@src());
    }
    record(l, cmd);
}

fn discardResource(this: [*c]dc.ID3D12GraphicsCommandList, res: [*c]dc.ID3D12Resource, region: [*c]const dc.D3D12_DISCARD_REGION) callconv(.c) void {
    const l = recording(this) orelse return;
    _ = gpu.bad(region != null, @src());
    record(l, .{ .discard = liveResource(res) orelse return });
}

fn setViewports(this: [*c]dc.ID3D12GraphicsCommandList, count: dc.UINT, v: [*c]const dc.D3D12_VIEWPORT) callconv(.c) void {
    const l = recording(this) orelse return;
    if (gpu.bad(count != 1, @src())) return;
    record(l, .{ .viewport = .{ .x = v.*.TopLeftX, .y = v.*.TopLeftY, .width = v.*.Width, .height = v.*.Height, .min_depth = v.*.MinDepth, .max_depth = v.*.MaxDepth } });
}

fn setScissorRects(this: [*c]dc.ID3D12GraphicsCommandList, count: dc.UINT, r: [*c]const dc.D3D12_RECT) callconv(.c) void {
    const l = recording(this) orelse return;
    if (gpu.bad(count != 1 or r.*.right < r.*.left or r.*.bottom < r.*.top, @src())) return;
    record(l, .{ .scissor = .{ .x = @intCast(r.*.left), .y = @intCast(r.*.top), .width = @intCast(r.*.right - r.*.left), .height = @intCast(r.*.bottom - r.*.top) } });
}

fn setStencilRef(this: [*c]dc.ID3D12GraphicsCommandList, reference: dc.UINT) callconv(.c) void {
    const l = recording(this) orelse return;
    record(l, .{ .stencil_ref = reference });
}

/// The states a resource can hold only alone.
const write_states: u32 = dc.D3D12_RESOURCE_STATE_RENDER_TARGET | dc.D3D12_RESOURCE_STATE_UNORDERED_ACCESS | dc.D3D12_RESOURCE_STATE_DEPTH_WRITE | dc.D3D12_RESOURCE_STATE_COPY_DEST;

/// Executes one recorded command on the software GPU, checking the states it needs.
fn run(cmd: Cmd) void {
    switch (cmd) {
        .transition => |tr| {
            const r = &resources[tr.res];
            r.touched = true;
            seen.transitions += 1;
            // Whole resources only (subresource transitions arrive with textures, B4); the state before must be the one it is in,
            // a write state is held alone, and a transition changes something.
            _ = gpu.bad(tr.sub != dc.D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES or tr.before != r.state or tr.before == tr.after, @src());
            // An upload or readback buffer stays in the state its heap pins.
            _ = gpu.bad(r.buffer and r.heap_type != dc.D3D12_HEAP_TYPE_DEFAULT, @src());
            _ = gpu.bad(tr.after & write_states != 0 and @popCount(tr.after) != 1, @src());
            r.state = tr.after;
        },
        .uav => |res| {
            seen.uav_barriers += 1;
            if (res) |i| _ = gpu.bad(resources[i].state != dc.D3D12_RESOURCE_STATE_UNORDERED_ACCESS, @src());
        },
        .clear => |cl| {
            const r = &resources[cl.res];
            r.touched = true;
            if (gpu.bad(r.state != dc.D3D12_RESOURCE_STATE_RENDER_TARGET, @src())) return;
            var texel: [8]u8 = undefined;
            const n = encodeColor(cl.format, cl.color, &texel);
            gpu.fillSubresource(r.slot, 0, 0, null, texel[0..n]);
            seen.clears += 1;
            seen.last_clear = cl.color;
            gpu.log.clears += 1;
        },
        .targets => |tg| {
            seen.target_sets += 1;
            seen.render_targets = tg.count;
            for (tg.res[0..tg.count]) |i| resources[i].touched = true;
        },
        .discard => |i| {
            const r = &resources[i];
            r.touched = true;
            if (gpu.bad(r.state != dc.D3D12_RESOURCE_STATE_RENDER_TARGET, @src())) return;
            @memset(textureBytes(i), gpu.discard_byte);
            seen.discards += 1;
            gpu.log.discards += 1;
        },
        .viewport => |v| seen.viewport = v,
        .scissor => |s| seen.scissor = s,
        .stencil_ref => |v| seen.stencil_ref = v,
        .copy => |cp| {
            const d = &resources[cp.dst];
            const s = &resources[cp.src];
            if (!holds(s, dc.D3D12_RESOURCE_STATE_COPY_SOURCE) or !holds(d, dc.D3D12_RESOURCE_STATE_COPY_DEST)) return;
            if (gpu.bad(gpu.bufferBytes(d.slot, cp.dst_offset, cp.size) == null or gpu.bufferBytes(s.slot, cp.src_offset, cp.size) == null, @src())) return;
            gpu.copyBuffer(s.slot, cp.src_offset, d.slot, cp.dst_offset, cp.size);
            seen.buffer_copies += 1;
        },
    }
}

/// The texel `color` is in format `f`, written to `out`; returns its size.
fn encodeColor(f: dc.DXGI_FORMAT, color: [4]f32, out: *[8]u8) usize {
    switch (f) {
        dc.DXGI_FORMAT_R16G16B16A16_FLOAT => {
            for (0..4) |k| std.mem.writeInt(u16, out[k * 2 ..][0..2], @bitCast(@as(f16, @floatCast(color[k]))), .little);
            return 8;
        },
        dc.DXGI_FORMAT_R10G10B10A2_UNORM => {
            const v = unorm(color[0], 1023) | unorm(color[1], 1023) << 10 | unorm(color[2], 1023) << 20 | unorm(color[3], 3) << 30;
            std.mem.writeInt(u32, out[0..4], v, .little);
            return 4;
        },
        else => {
            const srgb = f == dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB or f == dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB;
            const bgra = linearOf(f) == dc.DXGI_FORMAT_B8G8R8A8_UNORM;
            for (0..4) |k| {
                const v = if (srgb and k < 3) srgbEncode(color[k]) else color[k];
                const at = if (bgra and k < 3) 2 - k else k;
                out[at] = @intCast(unorm(v, 255));
            }
            return 4;
        },
    }
}

fn unorm(v: f32, max: u32) u32 {
    const clamped = std.math.clamp(v, 0, 1);
    return @intFromFloat(@round(clamped * @as(f32, @floatFromInt(max))));
}

fn srgbEncode(v: f32) f32 {
    const x = std.math.clamp(v, 0, 1);
    return if (x <= 0.0031308) x * 12.92 else 1.055 * std.math.pow(f32, x, 1.0 / 2.4) - 0.055;
}

// ---------------------------------------------------------------- heaps and buffers

const HeapObj = struct {
    com: dc.ID3D12Heap = .{ .lpVtbl = @constCast(&heap_vtbl) },
    used: bool = false,
    size: u64 = 0,
    kind: dc.D3D12_HEAP_TYPE = 0,
    flags: dc.D3D12_HEAP_FLAGS = 0,
    /// Its `gpu.mems` slot, and how many resources are placed in it.
    mem: usize = 0,
    placed: u32 = 0,
};
var heaps: [32]HeapObj = @splat(.{});

/// The alignment of a heap and of a buffer placed in one.
const placement = dc.D3D12_DEFAULT_RESOURCE_PLACEMENT_ALIGNMENT;

fn heapIndex(h: [*c]dc.ID3D12Heap) usize {
    return (@intFromPtr(of(HeapObj, h)) - @intFromPtr(&heaps)) / @sizeOf(HeapObj);
}

/// A slot of `gpu.mems` with `size` bytes.
fn newMem(size: u64) usize {
    const m = freeSlot(&gpu.mems);
    gpu.mems[m] = .{ .used = true, .data = std.heap.page_allocator.alloc(u8, @intCast(size)) catch @panic("fake_d3d12: out of memory") };
    return m;
}

fn freeMem(m: usize) void {
    std.heap.page_allocator.free(gpu.mems[m].data);
    gpu.mems[m] = .{};
}

fn createHeap(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_HEAP_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const d = desc.*;
    const kind = d.Properties.Type;
    const known = kind == dc.D3D12_HEAP_TYPE_DEFAULT or kind == dc.D3D12_HEAP_TYPE_UPLOAD or kind == dc.D3D12_HEAP_TYPE_READBACK;
    const separated = d.Flags == dc.D3D12_HEAP_FLAG_ALLOW_ONLY_BUFFERS or d.Flags == dc.D3D12_HEAP_FLAG_ALLOW_ONLY_NON_RT_DS_TEXTURES or d.Flags == dc.D3D12_HEAP_FLAG_ALLOW_ONLY_RT_DS_TEXTURES;
    // Heap tier 1 keeps buffers, textures and render or depth textures in heaps of their own, which the port does on every tier.
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12Heap) or !known or !separated or d.SizeInBytes == 0 or d.SizeInBytes % placement != 0 or (d.Alignment != 0 and d.Alignment != placement), @src())) return d3d.E_INVALIDARG;
    if (fails("CreateHeap")) return d3d.E_OUTOFMEMORY;
    const i = take(&heaps);
    heaps[i].size = d.SizeInBytes;
    heaps[i].kind = kind;
    heaps[i].flags = d.Flags;
    heaps[i].mem = newMem(d.SizeInBytes);
    seen.live_heaps += 1;
    seen.heaps_made += 1;
    out.* = &heaps[i].com;
    return d3d.S_OK;
}

fn heapRelease(this: [*c]dc.ID3D12Heap) callconv(.c) c_ulong {
    const h = of(HeapObj, this);
    _ = gpu.bad(h.used and h.placed != 0, @src()); // a resource placed in it still lives
    if (h.used) freeMem(h.mem);
    return drop(h, &seen.live_heaps);
}

const heap_vtbl: dc.ID3D12HeapVtbl = .{ .Release = heapRelease };

/// Whether `desc` breaks a rule of buffer resources, for a heap of `kind` (UAV only in `DEFAULT`) in `state`, which must be the
/// one each heap type pins (`GENERIC_READ` for upload, `COPY_DEST` for readback, `COMMON` for a buffer of the GPU's own).
fn badBuffer(desc: *const dc.D3D12_RESOURCE_DESC, kind: dc.D3D12_HEAP_TYPE, state: dc.D3D12_RESOURCE_STATES) bool {
    const want: u32 = switch (kind) {
        dc.D3D12_HEAP_TYPE_UPLOAD => dc.D3D12_RESOURCE_STATE_GENERIC_READ,
        dc.D3D12_HEAP_TYPE_READBACK => dc.D3D12_RESOURCE_STATE_COPY_DEST,
        else => dc.D3D12_RESOURCE_STATE_COMMON,
    };
    const uav = desc.Flags & dc.D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS != 0;
    return desc.Dimension != dc.D3D12_RESOURCE_DIMENSION_BUFFER or desc.Layout != dc.D3D12_TEXTURE_LAYOUT_ROW_MAJOR or desc.Width == 0 or
        desc.Height != 1 or desc.DepthOrArraySize != 1 or desc.MipLevels != 1 or desc.Format != dc.DXGI_FORMAT_UNKNOWN or
        desc.SampleDesc.Count != 1 or (desc.Alignment != 0 and desc.Alignment != placement) or (uav and kind != dc.D3D12_HEAP_TYPE_DEFAULT) or state != want;
}

/// A buffer resource of `size` bytes in heap type `kind`, at `offset` of memory slot `mem` (poisoned), with one reference.
fn newBuffer(size: u64, kind: dc.D3D12_HEAP_TYPE, state: u32, mem: usize, offset: u64) usize {
    const i = take(&resources);
    const r = &resources[i];
    r.refs = 1;
    r.buffer = true;
    r.heap_type = kind;
    r.state = state;
    r.slot = freeSlot(&gpu.bufs);
    r.mem = mem;
    gpu.bufs[r.slot] = .{ .used = true, .size = size };
    gpu.bindBuffer(r.slot, mem, offset);
    seen.live_resources += 1;
    return i;
}

fn createPlacedResource(_: [*c]dc.ID3D12Device, heap: [*c]dc.ID3D12Heap, offset: u64, desc: [*c]const dc.D3D12_RESOURCE_DESC, state: dc.D3D12_RESOURCE_STATES, clear: [*c]const dc.D3D12_CLEAR_VALUE, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const h = &heaps[heapIndex(heap)];
    const end = offset + std.mem.alignForward(u64, desc.*.Width, placement);
    if (gpu.bad(!h.used or !d3d.sameGuid(riid, &d3d.iid.ID3D12Resource) or clear != null or badBuffer(desc, h.kind, state), @src())) return d3d.E_INVALIDARG;
    if (gpu.bad(h.flags != dc.D3D12_HEAP_FLAG_ALLOW_ONLY_BUFFERS or offset % placement != 0 or end > h.size, @src())) return d3d.E_INVALIDARG;
    if (fails("CreatePlacedResource")) return d3d.E_OUTOFMEMORY;
    const i = newBuffer(desc.*.Width, h.kind, state, h.mem, offset);
    resources[i].heap = heapIndex(heap);
    h.placed += 1;
    out.* = &resources[i].com;
    return d3d.S_OK;
}

fn createCommittedResource(_: [*c]dc.ID3D12Device, props: [*c]const dc.D3D12_HEAP_PROPERTIES, flags: dc.D3D12_HEAP_FLAGS, desc: [*c]const dc.D3D12_RESOURCE_DESC, state: dc.D3D12_RESOURCE_STATES, clear: [*c]const dc.D3D12_CLEAR_VALUE, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12Resource) or clear != null or flags != dc.D3D12_HEAP_FLAG_NONE or badBuffer(desc, props.*.Type, state), @src())) return d3d.E_INVALIDARG;
    if (fails("CreateCommittedResource")) return d3d.E_OUTOFMEMORY;
    const i = newBuffer(desc.*.Width, props.*.Type, state, newMem(desc.*.Width), 0);
    resources[i].owns_mem = true;
    out.* = &resources[i].com;
    return d3d.S_OK;
}

fn mapResource(this: [*c]dc.ID3D12Resource, sub: dc.UINT, read: [*c]const dc.D3D12_RANGE, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const r = &resources[resourceIndex(this)];
    // Only memory the CPU can see maps; the CPU reads none of an upload heap's.
    if (gpu.bad(!r.buffer or sub != 0 or r.heap_type == dc.D3D12_HEAP_TYPE_DEFAULT, @src())) return d3d.E_INVALIDARG;
    _ = gpu.bad(r.heap_type == dc.D3D12_HEAP_TYPE_UPLOAD and (read == null or read.*.End > read.*.Begin), @src());
    if (fails("Map")) return d3d.E_OUTOFMEMORY;
    r.maps += 1;
    out.* = gpu.bufferContents(r.slot).?.ptr;
    return d3d.S_OK;
}

fn unmapResource(this: [*c]dc.ID3D12Resource, sub: dc.UINT, _: [*c]const dc.D3D12_RANGE) callconv(.c) void {
    const r = &resources[resourceIndex(this)];
    if (gpu.bad(sub != 0 or r.maps == 0, @src())) return;
    r.maps -= 1;
}

fn copyBufferRegion(this: [*c]dc.ID3D12GraphicsCommandList, dst: [*c]dc.ID3D12Resource, dst_offset: u64, src: [*c]dc.ID3D12Resource, src_offset: u64, size: u64) callconv(.c) void {
    const l = recording(this) orelse return;
    const d = liveResource(dst) orelse return;
    const s = liveResource(src) orelse return;
    if (gpu.bad(!resources[d].buffer or !resources[s].buffer or size == 0, @src())) return;
    record(l, .{ .copy = .{ .dst = d, .dst_offset = dst_offset, .src = s, .src_offset = src_offset, .size = size } });
}

/// Lets resource `r` be used in state `want` by the command executing: it holds it (alone, for a write state), or it is a buffer
/// of the GPU's own in `COMMON`, which D3D12 promotes to `want` (and a buffer promoted to read states to further read states).
fn holds(r: *ResourceObj, want: u32) bool {
    r.touched = true;
    const writes = want & write_states != 0;
    if (r.state & want == want and (!writes or r.state == want)) return true;
    const promotable = r.buffer and r.heap_type == dc.D3D12_HEAP_TYPE_DEFAULT;
    if (promotable and r.state == dc.D3D12_RESOURCE_STATE_COMMON) {
        r.state = want;
        r.promoted = true;
        return true;
    }
    if (promotable and r.promoted and !writes and r.state & write_states == 0) {
        r.state |= want;
        return true;
    }
    gpu.violate(@src());
    return false;
}

/// What D3D12 does once an `ExecuteCommandLists` finishes: the buffers of the GPU's own go back to `COMMON`.
fn decay() void {
    for (&resources) |*r| if (r.used and r.buffer and r.heap_type == dc.D3D12_HEAP_TYPE_DEFAULT) {
        r.state = dc.D3D12_RESOURCE_STATE_COMMON;
        r.promoted = false;
    };
}

// ---------------------------------------------------------------- events

const EventObj = struct {
    used: bool = false,
    /// The fence and value it was set to complete on, if any.
    fence: ?usize = null,
    value: u64 = 0,
    /// The swapchain whose frame-latency waitable it is: signalled while the swapchain has a frame to give.
    swapchain: ?usize = null,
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
    if (e.swapchain) |i| {
        const sc = &swapchains[i];
        if (sc.frames == 0) return d3d.WAIT_TIMEOUT;
        sc.frames -= 1;
        return d3d.WAIT_OBJECT_0;
    }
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
    .getClientRect = getClientRect,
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
    for (&lists) |*l| l.cmds.deinit(std.heap.page_allocator);
    for (&descriptor_heaps) |*h| std.heap.page_allocator.free(h.descs);
    for (&swapchains) |*sc| std.heap.page_allocator.free(sc.screen);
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
    resources = @splat(.{});
    descriptor_heaps = @splat(.{});
    swapchains = @splat(.{});
    heaps = @splat(.{});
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
    inline for (.{ "live_factories", "live_adapters", "live_devices", "live_queues", "live_fences", "live_allocators", "live_lists", "live_info_queues", "live_events", "live_swapchains", "live_resources", "live_descriptor_heaps", "live_heaps" }) |f| {
        t.expectEqual(@as(i32, 0), @field(seen, f)) catch |e| {
            std.debug.print("fake_d3d12: {s} = {d}\n", .{ f, @field(seen, f) });
            return e;
        };
    }
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
}
