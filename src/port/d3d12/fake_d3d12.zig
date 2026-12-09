//! A software D3D12 and DXGI for the port's unit tests (`docs/design/d3d12-backend.md`, "The fake drivers"): the COM vtables the
//! backend calls and the entry points of `d3d.Entry`, answering from a `Config`. The instance, adapter, device and queue stack runs
//! against it with no driver, so enumeration, selection, the floor, device loss, the fence waits and teardown are tested on every
//! host. It checks what D3D12 leaves to the application, counting each breach as a violation on the shared software GPU
//! (`fake/gpu.zig`): a command allocator reset or released while a submission that used it has not completed, a list closed twice,
//! reset or executed while open, debug events left open or closed unopened, an event closed while a live fence still names it.
//! It runs no shader: a compute pipeline's container is checked (its digest, its stage, its bindings against the root signature,
//! read with the emitter's own `wgsl.dxil`), and a dispatch checks the state of every resource its tables name and that no buffer
//! an earlier dispatch wrote through a UAV is read with no barrier between.
//!
//! A queue keeps its signals in order; a fence completes up to a signal when the GPU gets there: at once unless `auto_complete`
//! is off, when a wait with no timeout reaches it (the GPU drains), or when a test moves it (`setCompleted`). A removed device's
//! fences read `UINT64_MAX`. Global state, reset by every test; tests run one at a time.
const std = @import("std");
const d3d = @import("../d3d12.zig");
const gpu = @import("../fake/gpu.zig");
const hal = @import("../hal.zig");
const wgsl = @import("wgsl");
const dxil_container = wgsl.dxil.container;
const dxil_resources = wgsl.dxil.resources;

const dc = d3d.c;
const HRESULT = d3d.HRESULT;

/// One fake adapter.
pub const Adapter = struct {
    name: []const u8 = "fake GPU",
    vendor_id: u32 = 0x8086,
    device_id: u32 = 0x56a0,
    dedicated_memory: u64 = 16 << 30,
    /// `SharedSystemMemory`: the system memory it may use.
    shared_memory: u64 = 8 << 30,
    /// `MaxGPUVirtualAddressBitsPerResource`.
    va_bits: u32 = 40,
    /// What `CheckInterfaceSupport` gives as the user-mode driver's version; 0 answers `DXGI_ERROR_UNSUPPORTED`.
    driver_version: u64 = 0x001f_0000_0065_15e6,
    /// The highest feature level; below 11_0, `D3D12CreateDevice` fails.
    feature_level: dc.D3D_FEATURE_LEVEL = dc.D3D_FEATURE_LEVEL_12_1,
    shader_model: dc.D3D_SHADER_MODEL = dc.D3D_SHADER_MODEL_6_6,
    binding_tier: dc.D3D12_RESOURCE_BINDING_TIER = dc.D3D12_RESOURCE_BINDING_TIER_3,
    heap_tier: dc.D3D12_RESOURCE_HEAP_TIER = dc.D3D12_RESOURCE_HEAP_TIER_2,
    /// `D3D12_OPTIONS4.Native16BitShaderOpsSupported`.
    native_16bit: bool = true,
    /// `D3D12_OPTIONS1.WaveOps`.
    wave_ops: bool = true,
    /// `D3D12_OPTIONS1.Int64ShaderOps`.
    int64_ops: bool = true,
    /// `D3D12_OPTIONS9.AtomicInt64OnGroupSharedSupported`.
    atomic_int64_group_shared: bool = true,
    uma: bool = false,
    /// The direct queue's timestamp ticks per second; 0 makes `GetTimestampFrequency` fail.
    timestamp_frequency: u64 = 12_000_000,
    /// Formats `CheckFeatureSupport(FORMAT_SUPPORT)` fails for, beside the ones the fake does not know.
    missing_formats: []const dc.DXGI_FORMAT = &.{},
};

/// What a device supports of format `f` (`Support1`, `Support2`), as a feature level 12 GPU does: depth-stencil view formats are
/// depth targets, the formats shaders read depth through are sampled, colour formats do everything their kind allows (integer
/// ones no filtering, blending or resolve). Null for a format the fake does not know.
fn formatSupport(f: dc.DXGI_FORMAT) ?[2]u32 {
    const s1 = struct {
        fn of(comptime bits: anytype) u32 {
            var out: u32 = 0;
            inline for (bits) |b| out |= @as(u32, @intCast(b));
            return out;
        }
    }.of;
    const tex = s1(.{ dc.D3D12_FORMAT_SUPPORT1_TEXTURE1D, dc.D3D12_FORMAT_SUPPORT1_TEXTURE2D, dc.D3D12_FORMAT_SUPPORT1_TEXTURE3D, dc.D3D12_FORMAT_SUPPORT1_TEXTURECUBE });
    const load = s1(.{ dc.D3D12_FORMAT_SUPPORT1_SHADER_LOAD, dc.D3D12_FORMAT_SUPPORT1_MULTISAMPLE_LOAD });
    const filter = s1(.{dc.D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE});
    const target = s1(.{ dc.D3D12_FORMAT_SUPPORT1_RENDER_TARGET, dc.D3D12_FORMAT_SUPPORT1_MULTISAMPLE_RENDERTARGET, dc.D3D12_FORMAT_SUPPORT1_TYPED_UNORDERED_ACCESS_VIEW });
    const float_target = s1(.{ dc.D3D12_FORMAT_SUPPORT1_BLENDABLE, dc.D3D12_FORMAT_SUPPORT1_MULTISAMPLE_RESOLVE });
    const uav = s1(.{ dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_LOAD, dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_STORE });
    return switch (f) {
        dc.DXGI_FORMAT_D16_UNORM, dc.DXGI_FORMAT_D32_FLOAT, dc.DXGI_FORMAT_D24_UNORM_S8_UINT, dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT => .{ s1(.{ dc.D3D12_FORMAT_SUPPORT1_TEXTURE2D, dc.D3D12_FORMAT_SUPPORT1_DEPTH_STENCIL, dc.D3D12_FORMAT_SUPPORT1_MULTISAMPLE_RENDERTARGET }), 0 },
        dc.DXGI_FORMAT_R24_UNORM_X8_TYPELESS, dc.DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS => .{ tex | load | filter, 0 },
        dc.DXGI_FORMAT_X24_TYPELESS_G8_UINT, dc.DXGI_FORMAT_X32_TYPELESS_G8X24_UINT => .{ tex | load, 0 },
        dc.DXGI_FORMAT_R8_UINT, dc.DXGI_FORMAT_R8_SINT, dc.DXGI_FORMAT_R16_UINT, dc.DXGI_FORMAT_R16_SINT, dc.DXGI_FORMAT_R8G8_UINT, dc.DXGI_FORMAT_R8G8_SINT, dc.DXGI_FORMAT_R32_UINT, dc.DXGI_FORMAT_R32_SINT, dc.DXGI_FORMAT_R16G16_UINT, dc.DXGI_FORMAT_R16G16_SINT, dc.DXGI_FORMAT_R8G8B8A8_UINT, dc.DXGI_FORMAT_R8G8B8A8_SINT, dc.DXGI_FORMAT_R10G10B10A2_UINT, dc.DXGI_FORMAT_R16G16B16A16_UINT, dc.DXGI_FORMAT_R16G16B16A16_SINT, dc.DXGI_FORMAT_R32G32B32A32_UINT, dc.DXGI_FORMAT_R32G32B32A32_SINT => .{ tex | load | target, uav },
        else => if (bytesOf(f) != null and f != dc.DXGI_FORMAT_R8_TYPELESS and f != dc.DXGI_FORMAT_R16_TYPELESS and f != dc.DXGI_FORMAT_R32_TYPELESS) .{ tex | load | filter | target | float_target, uav } else null,
    };
}

/// WARP as Windows reports it: a software adapter sharing the CPU's memory.
pub const warp: Adapter = .{
    .name = "Microsoft Basic Render Driver",
    .vendor_id = 0x1414,
    .device_id = 0x8c,
    .dedicated_memory = 0,
    .shared_memory = 16 << 30,
    .va_bits = 32,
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
    /// Whether DXGI's debug layer is installed: a debug factory (`DXGI_CREATE_FACTORY_DEBUG`) and `DXGIGetDebugInterface1`.
    dxgi_debug_layer: bool = false,
    /// The newest shader model the runtime knows: asked about a newer one, `CheckFeatureSupport` answers `E_INVALIDARG`.
    runtime_shader_model: dc.D3D_SHADER_MODEL = dc.D3D_SHADER_MODEL_6_7,
    /// `D3D12CreateDevice` fails with `E_OUTOFMEMORY` from this call on (counted from the reset), enumeration's included.
    fail_device_from: ?u32 = null,
    /// What `CreateCommandQueue` answers.
    create_queue_result: HRESULT = d3d.S_OK,
    /// A method that fails once `fail_after` calls of it have worked: answering `E_OUTOFMEMORY` (`swapchain_failure` for the
    /// swapchain creations), or null for `GetFrameLatencyWaitableObject`. Each method that can is named where it checks (`fails`).
    fail_method: ?[]const u8 = null,
    fail_after: u32 = 0,
    /// What `CreateSwapChainForHwnd` and `CreateSwapChainForComposition` answer when they are `fail_method`.
    swapchain_failure: HRESULT = d3d.E_OUTOFMEMORY,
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
    /// Whether a device answers for `ID3D12Device1`, which makes pipeline libraries.
    device1: bool = true,
    /// What `CreatePipelineLibrary` answers for a library it is given bytes of (another driver's, say), making none unless `S_OK`.
    library_seed_result: HRESULT = d3d.S_OK,
};

/// What the fake saw.
pub const Seen = struct {
    /// Whether the last render pipeline made clips depth (`DepthClipEnable`; not for `depth_clip_control`'s unclipped depth).
    last_depth_clip: bool = true,
    /// Root constants set at `b1, space8` (the immediates), and the last such call: graphics or compute, and its words.
    immediate_sets: u32 = 0,
    last_immediates: struct { compute: bool = false, offset: u32 = 0, words: [16]u32 = @splat(0), count: u32 = 0 } = .{},
    live_factories: i32 = 0,
    live_adapters: i32 = 0,
    live_devices: i32 = 0,
    live_queues: i32 = 0,
    live_fences: i32 = 0,
    live_allocators: i32 = 0,
    live_lists: i32 = 0,
    live_info_queues: i32 = 0,
    live_dxgi_info_queues: i32 = 0,
    /// The flags of the last `CreateDXGIFactory2`.
    factory_flags: dc.UINT = 0,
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
    live_blobs: i32 = 0,
    live_root_signatures: i32 = 0,
    /// Null shader resource views written (an unbound element of a binding array).
    null_views: u32 = 0,
    /// Shader-visible descriptors written, `SetDescriptorHeaps` calls, descriptor tables set, and tables refused for a heap not
    /// bound or found overwritten (a freed range written again) when they executed.
    descriptors_written: u32 = 0,
    heap_sets: u32 = 0,
    tables_set: u32 = 0,
    unbound_tables: u32 = 0,
    stale_tables: u32 = 0,
    /// Heaps made, and buffer copies executed.
    heaps_made: u32 = 0,
    buffer_copies: u32 = 0,
    textures_made: u32 = 0,
    /// Copies between a buffer and a texture or two textures executed, footprints recorded and refused, and depth-stencil clears.
    texture_copies: u32 = 0,
    footprints: u32 = 0,
    bad_footprints: u32 = 0,
    depth_clears: u32 = 0,
    /// The flags of the last `MakeWindowAssociation`.
    window_flags: u32 = 0,
    /// The description the last swapchain was made with, and the frame latency it was given.
    swapchain_desc: dc.DXGI_SWAP_CHAIN_DESC1 = .{},
    max_latency: u32 = 0,
    /// Composition swapchains made, `SetMatrixTransform` calls and the last one's matrix.
    composition_swapchains: u32 = 0,
    matrix_sets: u32 = 0,
    matrix: dc.DXGI_MATRIX_3X2_F = .{},
    /// `ResizeBuffers` calls, with the size, count and format of the last.
    resizes: u32 = 0,
    last_resize: struct { count: u32 = 0, width: u32 = 0, height: u32 = 0, format: dc.DXGI_FORMAT = 0 } = .{},
    /// Presents made, with the sync interval and flags of the last.
    presents: u32 = 0,
    last_sync_interval: u32 = 0,
    last_present_flags: u32 = 0,
    /// Transitions and UAV barriers executed, and the transitions among them of one subresource.
    transitions: u32 = 0,
    subresource_transitions: u32 = 0,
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
    /// Pipeline state objects alive and made, and the shaders refused at their making (`createComputePipelineState` says why).
    live_pipelines: i32 = 0,
    pipelines_made: u32 = 0,
    bad_shaders: u32 = 0,
    /// Root signatures set for dispatches, and the dispatches executed, with the last one's size, the system constants it ran with
    /// (null when none were set), its pipeline and how many descriptors its tables named.
    compute_roots_set: u32 = 0,
    dispatches: u32 = 0,
    last_dispatch: struct { count: [3]u32 = .{ 0, 0, 0 }, constants: ?[3]u32 = null, pipeline: usize = 0, descriptors: u32 = 0 } = .{},
    /// Dispatches that read a buffer an earlier dispatch wrote through a UAV with no barrier between.
    uav_hazards: u32 = 0,
    /// Storage filters pushed on an info queue.
    storage_filters: u32 = 0,
    /// Draws executed, with what the last ran with: its system constants (null when none were set), its pipeline state, the
    /// strides of the vertex buffers it read, and how many descriptors its tables named.
    draws: u32 = 0,
    last_draw: struct { constants: ?[2]u32 = null, pipeline: usize = 0, strides: [16]u32 = @splat(0), descriptors: u32 = 0, topology: u32 = 0 } = .{},
    /// Graphics root signatures set, and the last blend factor set.
    graphics_roots_set: u32 = 0,
    blend_factor: [4]f32 = @splat(-1),
    /// Resolves executed; depth-stencil views set read-only by a pass, with the flags of the last.
    resolves: u32 = 0,
    read_only_depth: u32 = 0,
    read_only_flags: u32 = 0,
    /// Query heaps alive, timestamps written and copied out.
    live_query_heaps: i32 = 0,
    live_command_signatures: i32 = 0,
    /// `ExecuteIndirect` calls executed, and the records they ran.
    indirect_executes: u32 = 0,
    indirect_records: u32 = 0,
    timestamps: u32 = 0,
    query_copies: u32 = 0,
    /// Occlusion queries begun when their lists executed.
    occlusion_queries: u32 = 0,
    /// Pipeline libraries live and made; the states the bytes of the last one made held (null for none); and the states looked
    /// up and found, looked up and missed, and stored.
    live_libraries: i32 = 0,
    library_creates: u32 = 0,
    last_library_seed: ?u32 = null,
    library_loads: u32 = 0,
    library_misses: u32 = 0,
    library_stores: u32 = 0,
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
    const i = freeSlot(slots);
    slots[i] = .{ .used = true };
    return i;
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
    .CreateSwapChainForComposition = createSwapChainForComposition,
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
        .SharedSystemMemory = cfg.shared_memory,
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
    /// The message ids a storage filter denies (`PushStorageFilter`).
    denied: [8]dc.D3D12_MESSAGE_ID = undefined,
    denied_count: usize = 0,
};
var info_queues: [8]InfoQueue = @splat(.{});

const DebugObj = struct {
    com: dc.ID3D12Debug = .{ .lpVtbl = @constCast(&debug_vtbl) },
    used: bool = false,
};
var debugs: [2]DebugObj = @splat(.{});

/// DXGI's info queue (`DXGIGetDebugInterface1`), which holds DXGI's messages (`addDxgiMessage`) under its producer id.
const DxgiInfoQueue = struct {
    com: dc.IDXGIInfoQueue = .{ .lpVtbl = @constCast(&dxgi_info_vtbl) },
    used: bool = false,
    messages: [8]Message = undefined,
    count: usize = 0,
};
var dxgi_info_queues: [2]DxgiInfoQueue = @splat(.{});

fn createFactory(flags: dc.UINT, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(flags & ~@as(dc.UINT, dc.DXGI_CREATE_FACTORY_DEBUG) != 0, @src());
    seen.factory_flags = flags;
    if (flags & dc.DXGI_CREATE_FACTORY_DEBUG != 0 and !config.dxgi_debug_layer) return d3d.DXGI_ERROR_SDK_COMPONENT_MISSING;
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

fn getDxgiDebugInterface(flags: dc.UINT, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(flags != 0 or !d3d.sameGuid(riid, &d3d.iid.IDXGIInfoQueue), @src());
    if (!config.dxgi_debug_layer) return d3d.E_NOINTERFACE;
    seen.live_dxgi_info_queues += 1;
    out.* = &dxgi_info_queues[take(&dxgi_info_queues)].com;
    return d3d.S_OK;
}

fn dxgiInfoRelease(this: [*c]dc.IDXGIInfoQueue) callconv(.c) c_ulong {
    return drop(of(DxgiInfoQueue, this), &seen.live_dxgi_info_queues);
}

/// Only DXGI's own producer has messages; the port asks for no other.
fn dxgiProducer(producer: dc.DXGI_DEBUG_ID) bool {
    return !gpu.bad(!d3d.sameGuid(&producer, &d3d.dxgi_debug_dxgi), @src());
}

fn dxgiStoredMessages(this: [*c]dc.IDXGIInfoQueue, producer: dc.DXGI_DEBUG_ID) callconv(.c) u64 {
    if (!dxgiProducer(producer)) return 0;
    return of(DxgiInfoQueue, this).count;
}

fn dxgiGetMessage(this: [*c]dc.IDXGIInfoQueue, producer: dc.DXGI_DEBUG_ID, index: u64, msg: [*c]dc.DXGI_INFO_QUEUE_MESSAGE, length: [*c]dc.SIZE_T) callconv(.c) HRESULT {
    const q = of(DxgiInfoQueue, this);
    if (!dxgiProducer(producer) or gpu.bad(index >= q.count, @src())) return d3d.E_INVALIDARG;
    const m = q.messages[@intCast(index)];
    const need = @sizeOf(dc.DXGI_INFO_QUEUE_MESSAGE) + m.text.len + 1;
    if (msg == null) {
        length.* = need;
        return d3d.S_OK;
    }
    if (gpu.bad(length.* < need, @src())) return d3d.E_INVALIDARG;
    const text: [*]u8 = @as([*]u8, @ptrCast(msg)) + @sizeOf(dc.DXGI_INFO_QUEUE_MESSAGE);
    @memcpy(text[0..m.text.len], m.text);
    text[m.text.len] = 0;
    msg.* = .{ .Producer = producer, .Severity = @intCast(m.severity), .pDescription = text, .DescriptionByteLength = m.text.len + 1 };
    return d3d.S_OK;
}

fn dxgiClearMessages(this: [*c]dc.IDXGIInfoQueue, producer: dc.DXGI_DEBUG_ID) callconv(.c) void {
    if (dxgiProducer(producer)) of(DxgiInfoQueue, this).count = 0;
}

const dxgi_info_vtbl: dc.IDXGIInfoQueueVtbl = .{ .Release = dxgiInfoRelease, .GetNumStoredMessages = dxgiStoredMessages, .GetMessageA = dxgiGetMessage, .ClearStoredMessages = dxgiClearMessages };

fn deviceOf(this: [*c]dc.ID3D12Device) *DeviceObj {
    return of(DeviceObj, this);
}

fn deviceRelease(this: [*c]dc.ID3D12Device) callconv(.c) c_ulong {
    return drop(deviceOf(this), &seen.live_devices);
}

fn deviceQueryInterface(_: [*c]dc.ID3D12Device, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (config.device1 and d3d.sameGuid(riid, &d3d.iid.ID3D12Device1)) {
        const i = take(&device1s);
        out.* = &device1s[i].com;
        return d3d.S_OK;
    }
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
        dc.D3D12_FEATURE_D3D12_OPTIONS1 => {
            const o: *dc.D3D12_FEATURE_DATA_D3D12_OPTIONS1 = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(o.*)), @src())) return d3d.E_INVALIDARG;
            o.* = .{ .WaveOps = @intFromBool(cfg.wave_ops), .WaveLaneCountMin = 4, .WaveLaneCountMax = 32, .TotalLaneCount = 256, .Int64ShaderOps = @intFromBool(cfg.int64_ops) };
        },
        dc.D3D12_FEATURE_D3D12_OPTIONS9 => {
            const o: *dc.D3D12_FEATURE_DATA_D3D12_OPTIONS9 = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(o.*)), @src())) return d3d.E_INVALIDARG;
            o.* = .{ .AtomicInt64OnGroupSharedSupported = @intFromBool(cfg.atomic_int64_group_shared) };
        },
        dc.D3D12_FEATURE_D3D12_OPTIONS4 => {
            const o: *dc.D3D12_FEATURE_DATA_D3D12_OPTIONS4 = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(o.*)), @src())) return d3d.E_INVALIDARG;
            o.* = .{ .Native16BitShaderOpsSupported = @intFromBool(cfg.native_16bit) };
        },
        dc.D3D12_FEATURE_FORMAT_SUPPORT => {
            const fs: *dc.D3D12_FEATURE_DATA_FORMAT_SUPPORT = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(fs.*)), @src())) return d3d.E_INVALIDARG;
            for (cfg.missing_formats) |m| if (m == fs.Format) return d3d.E_FAIL;
            const s = formatSupport(fs.Format) orelse return d3d.E_FAIL;
            fs.Support1 = s[0];
            fs.Support2 = s[1];
        },
        dc.D3D12_FEATURE_ARCHITECTURE1 => {
            const a: *dc.D3D12_FEATURE_DATA_ARCHITECTURE1 = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(a.*)), @src())) return d3d.E_INVALIDARG;
            a.UMA = @intFromBool(cfg.uma);
            a.CacheCoherentUMA = @intFromBool(cfg.uma);
        },
        dc.D3D12_FEATURE_GPU_VIRTUAL_ADDRESS_SUPPORT => {
            const v: *dc.D3D12_FEATURE_DATA_GPU_VIRTUAL_ADDRESS_SUPPORT = @ptrCast(@alignCast(data.?));
            if (gpu.bad(size != @sizeOf(@TypeOf(v.*)), @src())) return d3d.E_INVALIDARG;
            v.* = .{ .MaxGPUVirtualAddressBitsPerResource = cfg.va_bits, .MaxGPUVirtualAddressBitsPerProcess = 47 };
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

/// Keeps the ids a filter denies out of the queue's storage; the fake takes a deny list of ids alone.
fn pushStorageFilter(this: [*c]dc.ID3D12InfoQueue, filter: [*c]dc.D3D12_INFO_QUEUE_FILTER) callconv(.c) HRESULT {
    const q = of(InfoQueue, this);
    const deny = filter.*.DenyList;
    if (gpu.bad(filter.*.AllowList.NumIDs != 0 or deny.NumCategories != 0 or deny.NumSeverities != 0 or deny.NumIDs > q.denied.len, @src())) return d3d.E_INVALIDARG;
    for (deny.pIDList[0..deny.NumIDs], q.denied[0..deny.NumIDs]) |id, *out| out.* = id;
    q.denied_count = deny.NumIDs;
    seen.storage_filters += 1;
    return d3d.S_OK;
}

const info_vtbl: dc.ID3D12InfoQueueVtbl = .{ .Release = infoRelease, .GetNumStoredMessages = storedMessages, .GetMessageA = getMessage, .ClearStoredMessages = clearMessages, .PushStorageFilter = pushStorageFilter };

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
    /// The shader-visible heaps bound (views, samplers) and the root signatures set, as recording leaves them.
    heaps: [2]?usize = .{ null, null },
    roots: [2]?usize = .{ null, null },
    /// The pipeline state set, the tables set for dispatches by root parameter, and the system constants set for them.
    pso: ?usize = null,
    compute_args: [64]?Table = @splat(null),
    constants: ?[3]u32 = null,
    /// Draws' state: the tables set by root parameter, the system constants, the topology, the vertex buffers and the index buffer.
    graphics_args: [64]?Table = @splat(null),
    draw_constants: ?[2]u32 = null,
    topology: u32 = 0,
    vertex: [16]?VertexView = @splat(null),
    index: ?IndexView = null,
    /// The occlusion query begun and not yet ended.
    active_query: ?QueryRef = null,
    /// The words of the immediates set under the root signature of dispatches (0) and of draws (1), as bits; and whether a root
    /// signature change took some away (a draw or dispatch under the new one needs them set again).
    immediates: [2]u32 = .{ 0, 0 },
    immediates_lost: [2]bool = .{ false, false },
    /// What it recorded since its last reset, executed in order by `ExecuteCommandLists`.
    cmds: std.ArrayList(Cmd) = .empty,

    /// A root signature change for `which` (0 dispatches, 1 draws) forgets the immediates set under the one before.
    fn forgetImmediates(l: *ListObj, which: usize) void {
        if (l.immediates[which] != 0) l.immediates_lost[which] = true;
        l.immediates[which] = 0;
    }

    /// Whether a draw or dispatch under root signature `r` runs with the immediates a signature change took away: it has
    /// immediates and none were set since.
    fn immediatesGone(l: *const ListObj, which: usize, r: usize) bool {
        for (roots[r].params[0..roots[r].count]) |p| {
            if (p.constants != 0 and p.register == 1) return l.immediates_lost[which] and l.immediates[which] == 0;
        }
        return false;
    }
};

/// A query of a heap, as the query commands name it.
const QueryRef = struct { heap: usize, index: u32 };

/// A vertex buffer view as set: the buffer, where it starts in it, how much of it, and the stride.
const VertexView = struct { res: usize, offset: u64, size: u32, stride: u32 };

/// An index buffer view as set.
const IndexView = struct { res: usize, offset: u64, size: u32, format: dc.DXGI_FORMAT };

/// A draw as recorded: its counts, its pipeline state, its system constants and view tables, and what the input assembler had.
const Draw = struct {
    indexed: bool,
    count: u32,
    instances: u32,
    first: u32,
    base_vertex: i32,
    first_instance: u32,
    pso: usize,
    constants: ?[2]u32,
    tables: [8]?Table,
    topology: u32,
    vertex: [16]?VertexView,
    index: ?IndexView,
};

/// A command as a list records it, with the descriptors it names already read (D3D12 reads a CPU descriptor when the command is
/// recorded, so its slot may be reused after).
const Cmd = union(enum) {
    transition: struct { res: usize, sub: u32, before: u32, after: u32 },
    uav: ?usize,
    clear: struct { view: Descriptor, color: [4]f32 },
    clear_ds: struct { view: Descriptor, flags: dc.D3D12_CLEAR_FLAGS, depth: f32, stencil: u8 },
    copy_region: struct { dst: Loc, src: Loc, at: [3]u32, box: ?dc.D3D12_BOX },
    table: Table,
    dispatch: Dispatch,
    targets: struct { count: u32, colors: [8]Descriptor, depth: ?Descriptor },
    blend_factor: [4]f32,
    draw: Draw,
    resolve: struct { dst: usize, dst_sub: u32, src: usize, src_sub: u32, format: dc.DXGI_FORMAT },
    timestamp: struct { heap: usize, index: u32 },
    begin_query: QueryRef,
    end_query: QueryRef,
    indirect: Indirect,
    resolve_queries: struct { heap: usize, first: u32, count: u32, dst: usize, offset: u64 },
    discard: struct { res: usize, sub: u32 },
    viewport: gpu.Viewport,
    scissor: gpu.Rect,
    stencil_ref: u32,
    copy: struct { dst: usize, dst_offset: u64, src: usize, src_offset: u64, size: u64 },
};
/// A descriptor table as set: `count` descriptors from `slot` of shader-visible heap `heap`, and what they were then (`gensOf`).
const Table = struct { heap: usize, slot: u32, count: u32, gens: u64 };

/// A dispatch as recorded: its size, its pipeline, the system constants set for it, and the view tables of its root signature.
const Dispatch = struct { count: [3]u32, pso: usize, constants: ?[3]u32, tables: [8]?Table };

/// One side of a `CopyTextureRegion`: a texture's subresource, or a footprint of a buffer.
const Loc = union(enum) {
    sub: struct { res: usize, index: u32 },
    foot: struct { res: usize, fp: dc.D3D12_PLACED_SUBRESOURCE_FOOTPRINT },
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
    .GetResourceAllocationInfo = resourceAllocationInfo,
    .CreateDepthStencilView = createDepthStencilView,
    .CreateRootSignature = createRootSignature,
    .CreateConstantBufferView = createConstantBufferView,
    .CreateShaderResourceView = createShaderResourceView,
    .CreateUnorderedAccessView = createUnorderedAccessView,
    .CreateSampler = createSampler,
    .CreateComputePipelineState = createComputePipelineState,
    .CreateGraphicsPipelineState = createGraphicsPipelineState,
    .CreateQueryHeap = createQueryHeap,
    .CreateCommandSignature = createCommandSignature,
};

// ---------------------------------------------------------------- pipeline libraries

/// A device's `ID3D12Device1` interface: only `CreatePipelineLibrary` and `Release`, all the port asks of it.
const Device1Obj = struct {
    com: dc.ID3D12Device1 = .{ .lpVtbl = @constCast(&device1_vtbl) },
    used: bool = false,
};
var device1s: [8]Device1Obj = @splat(.{});

fn device1Release(this: [*c]dc.ID3D12Device1) callconv(.c) c_ulong {
    const d = of(Device1Obj, this);
    if (gpu.bad(!d.used, @src())) return 0;
    d.used = false;
    return 0;
}

/// The most states a fake library holds.
const max_library_states = 32;

/// A pipeline library: the names of the states stored in it, those of the bytes it was made from first.
const LibraryObj = struct {
    com: dc.ID3D12PipelineLibrary = .{ .lpVtbl = @constCast(&library_vtbl) },
    used: bool = false,
    names: [max_library_states][20]u16 = undefined,
    count: u32 = 0,

    fn find(self: *const LibraryObj, name: [*c]const u16) bool {
        const want = std.mem.span(@as([*:0]const u16, @ptrCast(name)));
        for (self.names[0..self.count]) |*n| if (std.mem.eql(u16, std.mem.sliceTo(n, 0), want)) return true;
        return false;
    }
};
var libraries: [4]LibraryObj = @splat(.{});

/// The first bytes of a fake library's serialisation, which then holds its count of states and their names.
const library_magic = "FAKELIB\x00";

/// `CreatePipelineLibrary`: empty, or from the bytes `Serialize` wrote. Other bytes are a violation (the port hands the runtime
/// only bytes its own header vouches for); bytes `Config.library_seed_result` refuses make none.
fn createPipelineLibrary(_: [*c]dc.ID3D12Device1, blob: ?*const anyopaque, size: dc.SIZE_T, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12PipelineLibrary) or (size != 0) != (blob != null), @src())) return d3d.E_INVALIDARG;
    if (fails("CreatePipelineLibrary")) return d3d.E_OUTOFMEMORY;
    if (size != 0 and config.library_seed_result != d3d.S_OK) return config.library_seed_result;
    const i = take(&libraries);
    const lib = &libraries[i];
    seen.last_library_seed = null;
    if (size != 0) {
        const bytes = @as([*]const u8, @ptrCast(blob.?))[0..size];
        const count = if (bytes.len >= library_magic.len + 4) std.mem.readInt(u32, bytes[library_magic.len..][0..4], .little) else 0;
        if (gpu.bad(!std.mem.startsWith(u8, bytes, library_magic) or count > max_library_states or bytes.len != library_magic.len + 4 + count * 40, @src())) {
            lib.used = false;
            return d3d.E_INVALIDARG;
        }
        @memcpy(std.mem.sliceAsBytes(lib.names[0..count]), bytes[library_magic.len + 4 ..]);
        lib.count = count;
        seen.last_library_seed = count;
    }
    seen.library_creates += 1;
    seen.live_libraries += 1;
    out.* = &lib.com;
    return d3d.S_OK;
}

const device1_vtbl: dc.ID3D12Device1Vtbl = .{ .Release = device1Release, .CreatePipelineLibrary = createPipelineLibrary };

fn libraryRelease(this: [*c]dc.ID3D12PipelineLibrary) callconv(.c) c_ulong {
    return drop(of(LibraryObj, this), &seen.live_libraries);
}

/// A state stored under `name` is made again from `desc` (the fake keeps no compiled state); another name is `E_INVALIDARG`.
fn loadGraphicsPipeline(this: [*c]dc.ID3D12PipelineLibrary, name: [*c]const u16, desc: [*c]const dc.D3D12_GRAPHICS_PIPELINE_STATE_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (!of(LibraryObj, this).find(name)) return libraryMiss();
    seen.library_loads += 1;
    return createGraphicsPipelineState(null, desc, riid, out);
}

fn loadComputePipeline(this: [*c]dc.ID3D12PipelineLibrary, name: [*c]const u16, desc: [*c]const dc.D3D12_COMPUTE_PIPELINE_STATE_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (!of(LibraryObj, this).find(name)) return libraryMiss();
    seen.library_loads += 1;
    return createComputePipelineState(null, desc, riid, out);
}

fn libraryMiss() HRESULT {
    seen.library_misses += 1;
    return d3d.E_INVALIDARG;
}

/// Stores a live state under a new name; a name it has is `E_INVALIDARG`, as the runtime answers.
fn storePipeline(this: [*c]dc.ID3D12PipelineLibrary, name: [*c]const u16, state: [*c]dc.ID3D12PipelineState) callconv(.c) HRESULT {
    const lib = of(LibraryObj, this);
    if (gpu.bad(!of(PipelineObj, state).used or lib.count == max_library_states, @src())) return d3d.E_INVALIDARG;
    if (lib.find(name)) return d3d.E_INVALIDARG;
    const want = std.mem.span(@as([*:0]const u16, @ptrCast(name)));
    if (gpu.bad(want.len >= 20, @src())) return d3d.E_INVALIDARG;
    lib.names[lib.count] = @splat(0);
    @memcpy(lib.names[lib.count][0..want.len], want);
    lib.count += 1;
    seen.library_stores += 1;
    return d3d.S_OK;
}

fn librarySize(this: [*c]dc.ID3D12PipelineLibrary) callconv(.c) dc.SIZE_T {
    return library_magic.len + 4 + of(LibraryObj, this).count * 40;
}

fn librarySerialize(this: [*c]dc.ID3D12PipelineLibrary, data: ?*anyopaque, size: dc.SIZE_T) callconv(.c) HRESULT {
    const lib = of(LibraryObj, this);
    if (gpu.bad(data == null or size != librarySize(this), @src())) return d3d.E_INVALIDARG;
    if (fails("Serialize")) return d3d.E_OUTOFMEMORY;
    const out = @as([*]u8, @ptrCast(data.?))[0..size];
    @memcpy(out[0..library_magic.len], library_magic);
    std.mem.writeInt(u32, out[library_magic.len..][0..4], lib.count, .little);
    @memcpy(out[library_magic.len + 4 ..], std.mem.sliceAsBytes(lib.names[0..lib.count]));
    return d3d.S_OK;
}

const library_vtbl: dc.ID3D12PipelineLibraryVtbl = .{
    .Release = libraryRelease,
    .StorePipeline = storePipeline,
    .LoadGraphicsPipeline = loadGraphicsPipeline,
    .LoadComputePipeline = loadComputePipeline,
    .GetSerializedSize = librarySize,
    .Serialize = librarySerialize,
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
        // A list's targets end with it.
        flushClears();
        open_pass = null;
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
    for (&pipelines) |*p| if (p.used and p.touched) {
        p.touched = false;
        p.fence = f;
        p.inflight = value;
    };
    for (&query_heaps) |*h| if (h.used and h.touched) {
        h.touched = false;
        h.fence = f;
        h.inflight = value;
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
    if (fails("SetEventOnCompletion")) return d3d.E_OUTOFMEMORY;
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
    // A list may not close with an occlusion query open.
    if (gpu.bad(!l.open or l.events_open != 0 or l.active_query != null, @src())) return d3d.E_FAIL;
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
    l.heaps = .{ null, null };
    l.roots = .{ null, null };
    l.pso = null;
    l.compute_args = @splat(null);
    l.constants = null;
    l.active_query = null;
    l.immediates = .{ 0, 0 };
    l.immediates_lost = .{ false, false };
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
    .ClearDepthStencilView = clearDepthStencilView,
    .CopyTextureRegion = copyTextureRegion,
    .SetDescriptorHeaps = setDescriptorHeaps,
    .SetComputeRootSignature = setComputeRoot,
    .SetGraphicsRootSignature = setGraphicsRoot,
    .SetComputeRootDescriptorTable = setComputeTable,
    .SetGraphicsRootDescriptorTable = setGraphicsTable,
    .SetPipelineState = setPipelineState,
    .SetComputeRoot32BitConstants = setComputeConstants,
    .Dispatch = dispatch,
    .IASetPrimitiveTopology = setTopology,
    .IASetVertexBuffers = setVertexBuffers,
    .IASetIndexBuffer = setIndexBuffer,
    .SetGraphicsRoot32BitConstants = setGraphicsConstants,
    .DrawInstanced = drawInstanced,
    .DrawIndexedInstanced = drawIndexedInstanced,
    .OMSetBlendFactor = setBlendFactor,
    .ResolveSubresource = resolveSubresource,
    .BeginQuery = beginQuery,
    .EndQuery = endQuery,
    .ResolveQueryData = resolveQueryData,
    .ExecuteIndirect = executeIndirect,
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
    /// A buffer's state after the work executed so far.
    state: u32 = 0,
    /// A texture's: one per subresource (`mip + layer * mips + plane * mips * layers`), and how they are numbered.
    subs: []u32 = &.{},
    mips: u32 = 1,
    layers: u32 = 1,
    planes: u32 = 1,
    samples: u32 = 1,
    three_d: bool = false,
    /// A texture's `D3D12_RESOURCE_FLAGS` (a back buffer is a render target).
    flags: dc.D3D12_RESOURCE_FLAGS = 0,
    /// The swapchain whose back buffer it is (which holds one reference).
    swapchain: ?usize = null,
    /// Named by a list executed since the queue's last signal; then the fence and value of the signal after it.
    touched: bool = false,
    fence: ?usize = null,
    inflight: u64 = 0,
    /// A buffer a dispatch wrote through a UAV, with no barrier on it since.
    uav_written: bool = false,
};
var resources: [256]ResourceObj = @splat(.{});

fn resourceIndex(r: [*c]dc.ID3D12Resource) usize {
    return (@intFromPtr(of(ResourceObj, r)) - @intFromPtr(&resources)) / @sizeOf(ResourceObj);
}

/// The live resource `r` is, or null (a violation) when it was released.
fn liveResource(r: [*c]dc.ID3D12Resource) ?usize {
    const i = resourceIndex(r);
    if (gpu.bad(!resources[i].used, @src())) return null;
    return i;
}

/// How the fake stores a texel of a resource format: its bytes, and where each plane is in them (a depth-stencil texel holds its
/// depth, 2 or 4 bytes, then its stencil byte, padded).
const Layout = struct { texel: u32, planes: [2]gpu.PlaneRange, count: u32 = 1 };

/// The layout of resource format `f`, or null for one the fake does not make textures of.
fn layoutOf(f: dc.DXGI_FORMAT) ?Layout {
    return switch (f) {
        dc.DXGI_FORMAT_R24G8_TYPELESS, dc.DXGI_FORMAT_R32G8X24_TYPELESS => .{ .texel = 8, .planes = .{ .{ .off = 0, .size = 4 }, .{ .off = 4, .size = 1 } }, .count = 2 },
        else => {
            const n = bytesOf(f) orelse return null;
            return .{ .texel = n, .planes = .{ .{ .off = 0, .size = n }, .{ .off = 0, .size = 0 } } };
        },
    };
}

/// Bytes per texel of a single-plane format (a buffer footprint's or a texture's), or null for one the fake does not know.
fn bytesOf(f: dc.DXGI_FORMAT) ?u32 {
    return switch (f) {
        dc.DXGI_FORMAT_R8_UNORM, dc.DXGI_FORMAT_R8_SNORM, dc.DXGI_FORMAT_R8_UINT, dc.DXGI_FORMAT_R8_SINT, dc.DXGI_FORMAT_R8_TYPELESS => 1,
        dc.DXGI_FORMAT_R16_UNORM, dc.DXGI_FORMAT_R16_SNORM, dc.DXGI_FORMAT_R16_UINT, dc.DXGI_FORMAT_R16_SINT, dc.DXGI_FORMAT_R16_FLOAT, dc.DXGI_FORMAT_R16_TYPELESS => 2,
        dc.DXGI_FORMAT_R8G8_UNORM, dc.DXGI_FORMAT_R8G8_SNORM, dc.DXGI_FORMAT_R8G8_UINT, dc.DXGI_FORMAT_R8G8_SINT => 2,
        dc.DXGI_FORMAT_R32_FLOAT, dc.DXGI_FORMAT_R32_UINT, dc.DXGI_FORMAT_R32_SINT, dc.DXGI_FORMAT_R32_TYPELESS => 4,
        dc.DXGI_FORMAT_R16G16_UNORM, dc.DXGI_FORMAT_R16G16_SNORM, dc.DXGI_FORMAT_R16G16_UINT, dc.DXGI_FORMAT_R16G16_SINT, dc.DXGI_FORMAT_R16G16_FLOAT => 4,
        dc.DXGI_FORMAT_R8G8B8A8_UNORM, dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, dc.DXGI_FORMAT_R8G8B8A8_SNORM, dc.DXGI_FORMAT_R8G8B8A8_UINT, dc.DXGI_FORMAT_R8G8B8A8_SINT => 4,
        dc.DXGI_FORMAT_B8G8R8A8_UNORM, dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, dc.DXGI_FORMAT_R10G10B10A2_UINT, dc.DXGI_FORMAT_R10G10B10A2_UNORM, dc.DXGI_FORMAT_R11G11B10_FLOAT => 4,
        dc.DXGI_FORMAT_R32G32_FLOAT, dc.DXGI_FORMAT_R16G16B16A16_UNORM, dc.DXGI_FORMAT_R16G16B16A16_SNORM, dc.DXGI_FORMAT_R16G16B16A16_UINT, dc.DXGI_FORMAT_R16G16B16A16_SINT, dc.DXGI_FORMAT_R16G16B16A16_FLOAT => 8,
        dc.DXGI_FORMAT_R32G32B32A32_UINT, dc.DXGI_FORMAT_R32G32B32A32_SINT, dc.DXGI_FORMAT_R32G32B32A32_FLOAT => 16,
        else => null,
    };
}

/// A back buffer of `width` by `height` texels of `f`, in memory of its own (poisoned), with one reference, in `PRESENT`.
fn newTexture(width: u32, height: u32, f: dc.DXGI_FORMAT) usize {
    const i = take(&resources);
    const r = &resources[i];
    r.refs = 1;
    r.format = f;
    r.flags = dc.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    r.slot = freeSlot(&gpu.imgs);
    const texel = bytesOf(f).?;
    r.mem = newMem(@as(u64, width) * height * texel);
    r.owns_mem = true;
    r.subs = std.heap.page_allocator.alloc(u32, 1) catch @panic("fake_d3d12: out of memory");
    r.subs[0] = dc.D3D12_RESOURCE_STATE_COMMON;
    gpu.createImage(r.slot, .{ .texel = texel, .width = width, .height = height, .format = f, .swap = true });
    gpu.bindImage(r.slot, r.mem, 0);
    seen.live_resources += 1;
    return i;
}

/// Subresource `sub` of texture `r` as (mip, layer, plane).
fn subOf(r: *const ResourceObj, sub: u32) [3]u32 {
    return .{ sub % r.mips, (sub / r.mips) % r.layers, sub / (r.mips * r.layers) };
}

/// The index of (mip, layer, plane) of texture `r`.
fn indexOf(r: *const ResourceObj, mip: u32, layer: u32, plane: u32) u32 {
    return mip + layer * r.mips + plane * r.mips * r.layers;
}

/// A slot of `slots` nothing uses (any of the fake's arrays); a test that runs out has made far more than any test needs.
fn freeSlot(slots: anytype) usize {
    return for (slots, 0..) |s, i| {
        if (!s.used) break i;
    } else @panic("fake_d3d12: out of slots");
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
    } else {
        gpu.destroyImage(r.slot);
        std.heap.page_allocator.free(r.subs);
    }
    if (r.owns_mem) freeMem(r.mem);
    if (r.heap) |h| heaps[h].placed -= 1;
    r.* = .{};
    seen.live_resources -= 1;
    return 0;
}

fn resourceRelease(this: [*c]dc.ID3D12Resource) callconv(.c) c_ulong {
    return unref(resourceIndex(this));
}

const resource_vtbl: dc.ID3D12ResourceVtbl = .{ .Release = resourceRelease, .Map = mapResource, .Unmap = unmapResource, .GetGPUVirtualAddress = addressOf };

/// The bytes of texture resource `i`, as the GPU would see them.
pub fn textureBytes(i: usize) []u8 {
    return gpu.imageContents(resources[i].slot).?;
}

// ---------------------------------------------------------------- descriptor heaps

/// The distance between two descriptors of a heap.
const descriptor_increment = 32;

/// A view as a CPU descriptor holds it: the resource, the format it reads, and its subresources (`count` layers from `first` of mip
/// `mip`; every depth slice of a 3D texture's mip).
/// A depth-stencil view also keeps its read-only flags.
const Descriptor = struct { res: ?usize = null, format: dc.DXGI_FORMAT = 0, mip: u32 = 0, first: u32 = 0, count: u32 = 1, flags: u32 = 0 };

/// A view or sampler as a shader-visible heap holds it. All zeros is an empty slot, so a heap of a million of them costs only the
/// pages it uses (fresh pages are zero).
const ShaderDescriptor = extern struct {
    kind: Kind = .none,
    /// The resource's index plus one (0: none).
    res: u32 = 0,
    /// Counts the writes of the slot: a table set before a write sees another count when it executes.
    gen: u32 = 0,
    /// A texture view's subresources: `mips` mips from `mip` of `layers` layers from `layer`, of plane `plane`.
    range: Range = .{},

    /// Subresources of a texture a view shows.
    pub const Range = extern struct { mip: u8 = 0, mips: u8 = 0, plane: u8 = 0, pad: u8 = 0, layer: u16 = 0, layers: u16 = 0 };

    const Kind = enum(u32) { none = 0, cbv, srv, uav, sampler };
};

const DescriptorHeapObj = struct {
    com: dc.ID3D12DescriptorHeap = .{ .lpVtbl = @constCast(&descriptor_heap_vtbl) },
    used: bool = false,
    kind: dc.D3D12_DESCRIPTOR_HEAP_TYPE = 0,
    visible: bool = false,
    /// A CPU-only heap's descriptors, or a shader-visible one's.
    descs: []Descriptor = &.{},
    shader: []ShaderDescriptor = &.{},
};
var descriptor_heaps: [16]DescriptorHeapObj = @splat(.{});

fn createDescriptorHeap(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_DESCRIPTOR_HEAP_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    _ = gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12DescriptorHeap) or desc.*.NumDescriptors == 0, @src());
    if (fails("CreateDescriptorHeap")) return d3d.E_OUTOFMEMORY;
    // Render-target and depth-stencil heaps are never shader-visible; a shader-visible heap is at most D3D12's size.
    const cpu_only = desc.*.Type == dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV or desc.*.Type == dc.D3D12_DESCRIPTOR_HEAP_TYPE_DSV;
    const visible = desc.*.Flags == dc.D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
    const limit: u32 = if (desc.*.Type == dc.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER) dc.D3D12_MAX_SHADER_VISIBLE_SAMPLER_HEAP_SIZE else dc.D3D12_MAX_SHADER_VISIBLE_DESCRIPTOR_HEAP_SIZE_TIER_1;
    if (gpu.bad((cpu_only and visible) or (visible and desc.*.NumDescriptors > limit), @src())) return d3d.E_INVALIDARG;
    const i = take(&descriptor_heaps);
    const h = &descriptor_heaps[i];
    h.kind = desc.*.Type;
    h.visible = visible;
    if (visible) {
        h.shader = std.heap.page_allocator.alloc(ShaderDescriptor, desc.*.NumDescriptors) catch @panic("fake_d3d12: out of memory");
    } else {
        h.descs = std.heap.page_allocator.alloc(Descriptor, desc.*.NumDescriptors) catch @panic("fake_d3d12: out of memory");
        @memset(h.descs, .{});
    }
    seen.live_descriptor_heaps += 1;
    out.* = &h.com;
    return d3d.S_OK;
}

fn freeDescriptors(h: *DescriptorHeapObj) void {
    std.heap.page_allocator.free(h.descs);
    std.heap.page_allocator.free(h.shader);
    h.descs = &.{};
    h.shader = &.{};
}

fn descriptorHeapRelease(this: [*c]dc.ID3D12DescriptorHeap) callconv(.c) c_ulong {
    const h = of(DescriptorHeapObj, this);
    freeDescriptors(h);
    return drop(h, &seen.live_descriptor_heaps);
}

fn heapIndexOf(this: [*c]dc.ID3D12DescriptorHeap) usize {
    return (@intFromPtr(of(DescriptorHeapObj, this)) - @intFromPtr(&descriptor_heaps)) / @sizeOf(DescriptorHeapObj);
}

fn heapStart(this: [*c]dc.ID3D12DescriptorHeap, ret: [*c]dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) [*c]dc.D3D12_CPU_DESCRIPTOR_HANDLE {
    ret.* = .{ .ptr = (heapIndexOf(this) + 1) << 32 };
    return ret;
}

/// A shader-visible heap's GPU handles: the same numbers as its CPU handles, in another space.
fn gpuHeapStart(this: [*c]dc.ID3D12DescriptorHeap, ret: [*c]dc.D3D12_GPU_DESCRIPTOR_HANDLE) callconv(.c) [*c]dc.D3D12_GPU_DESCRIPTOR_HANDLE {
    _ = gpu.bad(!of(DescriptorHeapObj, this).visible, @src());
    ret.* = .{ .ptr = (heapIndexOf(this) + 1) << 32 | 1 << 63 };
    return ret;
}

const descriptor_heap_vtbl: dc.ID3D12DescriptorHeapVtbl = .{ .Release = descriptorHeapRelease, .GetCPUDescriptorHandleForHeapStart = heapStart, .GetGPUDescriptorHandleForHeapStart = gpuHeapStart };

/// The heap and slot a GPU handle names, or null (a violation) when it is in no live shader-visible heap.
fn gpuSlot(handle: dc.D3D12_GPU_DESCRIPTOR_HANDLE) ?struct { heap: usize, slot: u32 } {
    const raw = handle.ptr & ~(@as(u64, 1) << 63);
    const heap = (raw >> 32) -% 1;
    const offset = raw & 0xffff_ffff;
    if (gpu.bad(handle.ptr >> 63 == 0 or heap >= descriptor_heaps.len or offset % descriptor_increment != 0, @src())) return null;
    const h = &descriptor_heaps[heap];
    if (gpu.bad(!h.used or !h.visible or offset / descriptor_increment >= h.shader.len, @src())) return null;
    return .{ .heap = heap, .slot = @intCast(offset / descriptor_increment) };
}

/// The shader-visible descriptor a CPU handle names, or null (a violation) when it is in no live shader-visible heap of `kind`.
fn shaderDescriptorAt(handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE, kind: dc.D3D12_DESCRIPTOR_HEAP_TYPE) ?*ShaderDescriptor {
    const heap = (handle.ptr >> 32) -% 1;
    const offset = handle.ptr & 0xffff_ffff;
    if (gpu.bad(heap >= descriptor_heaps.len or offset % descriptor_increment != 0, @src())) return null;
    const h = &descriptor_heaps[heap];
    if (gpu.bad(!h.used or !h.visible or h.kind != kind or offset / descriptor_increment >= h.shader.len, @src())) return null;
    return &h.shader[offset / descriptor_increment];
}

/// Writes `kind` of resource `res` (null: none) into `d`.
fn writeShaderDescriptor(d: *ShaderDescriptor, kind: ShaderDescriptor.Kind, res: ?usize) void {
    writeTextureDescriptor(d, kind, res, .{});
}

/// Writes `kind` of resource `res` showing the subresources `range` (a texture view's) into `d`.
fn writeTextureDescriptor(d: *ShaderDescriptor, kind: ShaderDescriptor.Kind, res: ?usize, range: ShaderDescriptor.Range) void {
    d.* = .{ .kind = kind, .res = if (res) |r| @intCast(r + 1) else 0, .gen = d.gen +% 1, .range = range };
    seen.descriptors_written += 1;
}

/// A buffer's GPU address: its index in the top bits, so an address names its buffer and offset.
fn addressOf(this: [*c]dc.ID3D12Resource) callconv(.c) dc.D3D12_GPU_VIRTUAL_ADDRESS {
    const i = resourceIndex(this);
    _ = gpu.bad(!resources[i].used or !resources[i].buffer, @src());
    return @as(u64, i + 1) << 40;
}

fn createConstantBufferView(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_CONSTANT_BUFFER_VIEW_DESC, handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const d = shaderDescriptorAt(handle, dc.D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV) orelse return;
    const va = desc.*.BufferLocation;
    const i = (va >> 40) -% 1;
    const offset = va & ((1 << 40) - 1);
    if (gpu.bad(i >= resources.len or !resources[i].used or !resources[i].buffer, @src())) return;
    // 256-byte placement and size, inside the buffer.
    const size = desc.*.SizeInBytes;
    if (gpu.bad(offset % 256 != 0 or size == 0 or size % 256 != 0 or offset + size > gpu.bufs[resources[i].slot].size, @src())) return;
    writeShaderDescriptor(d, .cbv, i);
}

/// Whether a raw buffer view of `first` and `count` 4-byte elements fits buffer `r` and is named as one.
fn rawView(r: *const ResourceObj, f: dc.DXGI_FORMAT, raw: bool, first: u64, count: u32, stride: u32) bool {
    return f == dc.DXGI_FORMAT_R32_TYPELESS and raw and stride == 0 and count != 0 and (first + count) * 4 <= gpu.bufs[r.slot].size;
}

/// Whether `f` is a format a shader view of texture `r` may read, as `plane`.
fn shaderViewFormat(r: *const ResourceObj, f: dc.DXGI_FORMAT, plane: u32) bool {
    return switch (r.format) {
        dc.DXGI_FORMAT_R16_TYPELESS => f == dc.DXGI_FORMAT_R16_UNORM and plane == 0,
        dc.DXGI_FORMAT_R32_TYPELESS => f == dc.DXGI_FORMAT_R32_FLOAT and plane == 0,
        dc.DXGI_FORMAT_R24G8_TYPELESS => (f == dc.DXGI_FORMAT_R24_UNORM_X8_TYPELESS and plane == 0) or (f == dc.DXGI_FORMAT_X24_TYPELESS_G8_UINT and plane == 1),
        dc.DXGI_FORMAT_R32G8X24_TYPELESS => (f == dc.DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS and plane == 0) or (f == dc.DXGI_FORMAT_X32_TYPELESS_G8X24_UINT and plane == 1),
        else => linearOf(f) == linearOf(r.format) and plane == 0,
    };
}

fn createShaderResourceView(_: [*c]dc.ID3D12Device, res: [*c]dc.ID3D12Resource, desc: [*c]const dc.D3D12_SHADER_RESOURCE_VIEW_DESC, handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const d = shaderDescriptorAt(handle, dc.D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV) orelse return;
    if (res == null) {
        // A null descriptor, which reads zero: it needs a description of what it stands for.
        if (gpu.bad(desc == null or desc.*.ViewDimension == dc.D3D12_SRV_DIMENSION_BUFFER, @src())) return;
        seen.null_views += 1;
        return writeTextureDescriptor(d, .srv, null, .{});
    }
    const i = liveResource(res) orelse return;
    const r = &resources[i];
    if (gpu.bad(desc == null, @src())) return;
    const u = desc.*.unnamed_0;
    const ok = switch (desc.*.ViewDimension) {
        dc.D3D12_SRV_DIMENSION_BUFFER => r.buffer and rawView(r, desc.*.Format, u.Buffer.Flags == dc.D3D12_BUFFER_SRV_FLAG_RAW, u.Buffer.FirstElement, u.Buffer.NumElements, u.Buffer.StructureByteStride),
        dc.D3D12_SRV_DIMENSION_TEXTURE1D => !r.buffer and u.Texture1D.MostDetailedMip + u.Texture1D.MipLevels <= r.mips and shaderViewFormat(r, desc.*.Format, 0),
        dc.D3D12_SRV_DIMENSION_TEXTURE2D => !r.buffer and r.layers == 1 and !r.three_d and u.Texture2D.MostDetailedMip + u.Texture2D.MipLevels <= r.mips and shaderViewFormat(r, desc.*.Format, u.Texture2D.PlaneSlice),
        dc.D3D12_SRV_DIMENSION_TEXTURE2DARRAY => !r.buffer and u.Texture2DArray.MostDetailedMip + u.Texture2DArray.MipLevels <= r.mips and u.Texture2DArray.FirstArraySlice + u.Texture2DArray.ArraySize <= r.layers and shaderViewFormat(r, desc.*.Format, u.Texture2DArray.PlaneSlice),
        dc.D3D12_SRV_DIMENSION_TEXTURE2DMS => !r.buffer and r.samples > 1 and shaderViewFormat(r, desc.*.Format, 0),
        dc.D3D12_SRV_DIMENSION_TEXTURE3D => !r.buffer and r.three_d and u.Texture3D.MostDetailedMip + u.Texture3D.MipLevels <= r.mips and shaderViewFormat(r, desc.*.Format, 0),
        dc.D3D12_SRV_DIMENSION_TEXTURECUBE => !r.buffer and r.layers >= 6 and u.TextureCube.MostDetailedMip + u.TextureCube.MipLevels <= r.mips and shaderViewFormat(r, desc.*.Format, 0),
        dc.D3D12_SRV_DIMENSION_TEXTURECUBEARRAY => !r.buffer and u.TextureCubeArray.First2DArrayFace + 6 * u.TextureCubeArray.NumCubes <= r.layers and shaderViewFormat(r, desc.*.Format, 0),
        else => false,
    };
    if (gpu.bad(!ok, @src())) return;
    writeTextureDescriptor(d, .srv, i, srvRange(desc.*.ViewDimension, u));
}

fn createUnorderedAccessView(_: [*c]dc.ID3D12Device, res: [*c]dc.ID3D12Resource, counter: [*c]dc.ID3D12Resource, desc: [*c]const dc.D3D12_UNORDERED_ACCESS_VIEW_DESC, handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const d = shaderDescriptorAt(handle, dc.D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV) orelse return;
    const i = liveResource(res) orelse return;
    const r = &resources[i];
    if (gpu.bad(desc == null or counter != null, @src())) return;
    // A buffer made for unordered access (its UAV flag is kept as a texture's flags are), a texture made so.
    const flagged = if (r.buffer) r.heap_type == dc.D3D12_HEAP_TYPE_DEFAULT and r.flags & dc.D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS != 0 else r.flags & dc.D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS != 0;
    const u = desc.*.unnamed_0;
    const typed = !r.buffer and desc.*.Format == r.format;
    const ok = flagged and switch (desc.*.ViewDimension) {
        dc.D3D12_UAV_DIMENSION_BUFFER => r.buffer and rawView(r, desc.*.Format, u.Buffer.Flags == dc.D3D12_BUFFER_UAV_FLAG_RAW, u.Buffer.FirstElement, u.Buffer.NumElements, u.Buffer.StructureByteStride),
        dc.D3D12_UAV_DIMENSION_TEXTURE1D => typed and u.Texture1D.MipSlice < r.mips,
        dc.D3D12_UAV_DIMENSION_TEXTURE2D => typed and r.layers == 1 and !r.three_d and u.Texture2D.MipSlice < r.mips,
        dc.D3D12_UAV_DIMENSION_TEXTURE2DARRAY => typed and u.Texture2DArray.MipSlice < r.mips and u.Texture2DArray.FirstArraySlice + u.Texture2DArray.ArraySize <= r.layers,
        dc.D3D12_UAV_DIMENSION_TEXTURE3D => typed and r.three_d and u.Texture3D.MipSlice < r.mips,
        else => false,
    };
    if (gpu.bad(!ok, @src())) return;
    writeTextureDescriptor(d, .uav, i, uavRange(desc.*.ViewDimension, u));
}

fn rangeOf(mip: u32, mips: u32, plane: u32, layer: u32, layers: u32) ShaderDescriptor.Range {
    return .{ .mip = @intCast(mip), .mips = @intCast(mips), .plane = @intCast(plane), .layer = @intCast(layer), .layers = @intCast(layers) };
}

/// The subresources a shader resource view of dimension `dim` shows: none for a buffer view, the only other kind made.
fn srvRange(dim: dc.D3D12_SRV_DIMENSION, u: anytype) ShaderDescriptor.Range {
    return switch (dim) {
        dc.D3D12_SRV_DIMENSION_TEXTURE1D => rangeOf(u.Texture1D.MostDetailedMip, u.Texture1D.MipLevels, 0, 0, 1),
        dc.D3D12_SRV_DIMENSION_TEXTURE2D => rangeOf(u.Texture2D.MostDetailedMip, u.Texture2D.MipLevels, u.Texture2D.PlaneSlice, 0, 1),
        dc.D3D12_SRV_DIMENSION_TEXTURE2DARRAY => rangeOf(u.Texture2DArray.MostDetailedMip, u.Texture2DArray.MipLevels, u.Texture2DArray.PlaneSlice, u.Texture2DArray.FirstArraySlice, u.Texture2DArray.ArraySize),
        dc.D3D12_SRV_DIMENSION_TEXTURE2DMS => rangeOf(0, 1, 0, 0, 1),
        dc.D3D12_SRV_DIMENSION_TEXTURE3D => rangeOf(u.Texture3D.MostDetailedMip, u.Texture3D.MipLevels, 0, 0, 1),
        dc.D3D12_SRV_DIMENSION_TEXTURECUBE => rangeOf(u.TextureCube.MostDetailedMip, u.TextureCube.MipLevels, 0, 0, 6),
        dc.D3D12_SRV_DIMENSION_TEXTURECUBEARRAY => rangeOf(u.TextureCubeArray.MostDetailedMip, u.TextureCubeArray.MipLevels, 0, u.TextureCubeArray.First2DArrayFace, 6 * u.TextureCubeArray.NumCubes),
        else => .{},
    };
}

/// The subresources an unordered-access view of dimension `dim` shows: none for a buffer view, the only other kind made.
fn uavRange(dim: dc.D3D12_UAV_DIMENSION, u: anytype) ShaderDescriptor.Range {
    return switch (dim) {
        dc.D3D12_UAV_DIMENSION_TEXTURE1D => rangeOf(u.Texture1D.MipSlice, 1, 0, 0, 1),
        dc.D3D12_UAV_DIMENSION_TEXTURE2D => rangeOf(u.Texture2D.MipSlice, 1, 0, 0, 1),
        dc.D3D12_UAV_DIMENSION_TEXTURE2DARRAY => rangeOf(u.Texture2DArray.MipSlice, 1, 0, u.Texture2DArray.FirstArraySlice, u.Texture2DArray.ArraySize),
        dc.D3D12_UAV_DIMENSION_TEXTURE3D => rangeOf(u.Texture3D.MipSlice, 1, 0, 0, 1),
        else => .{},
    };
}

fn createSampler(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_SAMPLER_DESC, handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const d = shaderDescriptorAt(handle, dc.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER) orelse return;
    const s = desc.*;
    const mode_ok = for ([_]dc.D3D12_TEXTURE_ADDRESS_MODE{ s.AddressU, s.AddressV, s.AddressW }) |m| {
        if (m < dc.D3D12_TEXTURE_ADDRESS_MODE_WRAP or m > dc.D3D12_TEXTURE_ADDRESS_MODE_MIRROR_ONCE) break false;
    } else true;
    if (gpu.bad(!mode_ok or s.MaxAnisotropy < 1 or s.MaxAnisotropy > 16 or s.MinLOD > s.MaxLOD or s.ComparisonFunc == 0, @src())) return;
    writeShaderDescriptor(d, .sampler, null);
}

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
    const r = &resources[i];
    if (gpu.bad(r.buffer or r.flags & dc.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET == 0, @src())) return;
    var v: Descriptor = .{ .res = i, .format = r.format };
    if (desc != null) {
        // A view may read the texels as their sRGB or linear sibling, nothing else.
        _ = gpu.bad(linearOf(desc.*.Format) != linearOf(r.format), @src());
        v.format = desc.*.Format;
        const u = desc.*.unnamed_0;
        switch (desc.*.ViewDimension) {
            dc.D3D12_RTV_DIMENSION_TEXTURE2D => v.mip = u.Texture2D.MipSlice,
            dc.D3D12_RTV_DIMENSION_TEXTURE2DARRAY => v = .{ .res = i, .format = v.format, .mip = u.Texture2DArray.MipSlice, .first = u.Texture2DArray.FirstArraySlice, .count = u.Texture2DArray.ArraySize },
            dc.D3D12_RTV_DIMENSION_TEXTURE2DMS => _ = gpu.bad(r.samples == 1, @src()),
            dc.D3D12_RTV_DIMENSION_TEXTURE3D => {
                v.mip = u.Texture3D.MipSlice;
                // The fake clears a 3D view's whole mip, so it takes only views of all of it.
                _ = gpu.bad(!r.three_d or u.Texture3D.FirstWSlice != 0 or u.Texture3D.WSize != std.math.maxInt(u32), @src());
            },
            else => gpu.violate(@src()),
        }
        _ = gpu.bad((desc.*.ViewDimension == dc.D3D12_RTV_DIMENSION_TEXTURE2D) != (r.layers == 1 and r.samples == 1 and !r.three_d), @src());
    }
    if (gpu.bad(v.mip >= r.mips or v.first + v.count > r.layers, @src())) return;
    d.* = v;
}

/// The depth-stencil view format of a depth resource format.
fn dsvFormatOf(f: dc.DXGI_FORMAT) dc.DXGI_FORMAT {
    return switch (f) {
        dc.DXGI_FORMAT_R16_TYPELESS => dc.DXGI_FORMAT_D16_UNORM,
        dc.DXGI_FORMAT_R32_TYPELESS => dc.DXGI_FORMAT_D32_FLOAT,
        dc.DXGI_FORMAT_R24G8_TYPELESS => dc.DXGI_FORMAT_D24_UNORM_S8_UINT,
        dc.DXGI_FORMAT_R32G8X24_TYPELESS => dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT,
        else => 0,
    };
}

fn createDepthStencilView(_: [*c]dc.ID3D12Device, res: [*c]dc.ID3D12Resource, desc: [*c]const dc.D3D12_DEPTH_STENCIL_VIEW_DESC, handle: dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const d = descriptorAt(handle, dc.D3D12_DESCRIPTOR_HEAP_TYPE_DSV) orelse return;
    const i = liveResource(res) orelse return;
    const r = &resources[i];
    // A depth resource is typeless, so its views name their format.
    if (gpu.bad(r.buffer or r.flags & dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL == 0 or desc == null, @src())) return;
    if (gpu.bad(desc.*.Format != dsvFormatOf(r.format) or desc.*.Flags & ~@as(u32, dc.D3D12_DSV_FLAG_READ_ONLY_DEPTH | dc.D3D12_DSV_FLAG_READ_ONLY_STENCIL) != 0, @src())) return;
    var v: Descriptor = .{ .res = i, .format = desc.*.Format };
    const u = desc.*.unnamed_0;
    switch (desc.*.ViewDimension) {
        dc.D3D12_DSV_DIMENSION_TEXTURE2D => v.mip = u.Texture2D.MipSlice,
        dc.D3D12_DSV_DIMENSION_TEXTURE2DARRAY => v = .{ .res = i, .format = v.format, .mip = u.Texture2DArray.MipSlice, .first = u.Texture2DArray.FirstArraySlice, .count = u.Texture2DArray.ArraySize },
        dc.D3D12_DSV_DIMENSION_TEXTURE2DMS => _ = gpu.bad(r.samples == 1, @src()),
        else => gpu.violate(@src()),
    }
    _ = gpu.bad((desc.*.ViewDimension == dc.D3D12_DSV_DIMENSION_TEXTURE2D) != (r.layers == 1 and r.samples == 1), @src());
    if (gpu.bad(v.mip >= r.mips or v.first + v.count > r.layers, @src())) return;
    v.flags = desc.*.Flags;
    d.* = v;
}

/// The linear format of an sRGB one (and any other unchanged).
fn linearOf(f: dc.DXGI_FORMAT) dc.DXGI_FORMAT {
    return switch (f) {
        dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB => dc.DXGI_FORMAT_R8G8B8A8_UNORM,
        dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB => dc.DXGI_FORMAT_B8G8R8A8_UNORM,
        else => f,
    };
}

// ---------------------------------------------------------------- root signatures

/// A root parameter as the fake keeps it: a descriptor table of `count` descriptors of the view or the sampler heap, or constants.
const Param = struct { table: bool = false, samplers: bool = false, count: u32 = 0, constants: u32 = 0, register: u32 = 0 };

/// A serialized root signature: the parameters it was made of. Its bytes are the object itself.
const BlobObj = struct {
    com: dc.ID3DBlob = .{ .lpVtbl = @constCast(&blob_vtbl) },
    used: bool = false,
    params: [64]Param = undefined,
    count: u32 = 0,
    regs: [256]Register = undefined,
    reg_count: u32 = 0,
};
var blobs: [8]BlobObj = @splat(.{});

const RootObj = struct {
    com: dc.ID3D12RootSignature = .{ .lpVtbl = @constCast(&root_vtbl) },
    used: bool = false,
    params: [64]Param = undefined,
    count: u32 = 0,
    /// Every register its parameters declare, which a shader's bindings must be among.
    regs: [256]Register = undefined,
    reg_count: u32 = 0,
};
var roots: [32]RootObj = @splat(.{});

/// The register class of a range type (`b`, `t`, `u`, `s`).
const Register = struct { class: u32, space: u32, register: u32 };

/// `D3D12SerializeVersionedRootSignature`: checks the description as D3D12 does (version 1.1; tables of one heap each, with
/// ranges; no data flag on samplers; no root descriptors; no register declared twice) and keeps its parameters.
fn serializeRootSignature(desc: [*c]const dc.D3D12_VERSIONED_ROOT_SIGNATURE_DESC, out: [*c][*c]dc.ID3DBlob, errors: [*c][*c]dc.ID3DBlob) callconv(.c) HRESULT {
    if (errors != null) errors.* = null;
    if (gpu.bad(desc.*.Version != dc.D3D_ROOT_SIGNATURE_VERSION_1_1, @src())) return d3d.E_INVALIDARG;
    const d = desc.*.unnamed_0.Desc_1_1;
    if (gpu.bad(d.NumParameters > 64 or d.NumStaticSamplers != 0, @src())) return d3d.E_INVALIDARG;
    var regs: [256]Register = undefined;
    var n: usize = 0;
    var params: [64]Param = undefined;
    var cost: u32 = 0;
    for (d.pParameters[0..d.NumParameters], params[0..d.NumParameters]) |p, *out_p| switch (p.ParameterType) {
        dc.D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE => {
            const t = p.unnamed_0.DescriptorTable;
            if (gpu.bad(t.NumDescriptorRanges == 0, @src())) return d3d.E_INVALIDARG;
            const samplers = t.pDescriptorRanges[0].RangeType == dc.D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER;
            out_p.* = .{ .table = true, .samplers = samplers };
            for (t.pDescriptorRanges[0..t.NumDescriptorRanges]) |r| {
                const data = r.Flags & (dc.D3D12_DESCRIPTOR_RANGE_FLAG_DATA_VOLATILE | dc.D3D12_DESCRIPTOR_RANGE_FLAG_DATA_STATIC | dc.D3D12_DESCRIPTOR_RANGE_FLAG_DATA_STATIC_WHILE_SET_AT_EXECUTE) != 0;
                if (gpu.bad((r.RangeType == dc.D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER) != samplers or (samplers and data) or r.NumDescriptors == 0, @src())) return d3d.E_INVALIDARG;
                out_p.count = @max(out_p.count, r.OffsetInDescriptorsFromTableStart + r.NumDescriptors);
                for (0..r.NumDescriptors) |k| {
                    regs[n] = .{ .class = r.RangeType, .space = r.RegisterSpace, .register = r.BaseShaderRegister + @as(u32, @intCast(k)) };
                    n += 1;
                }
            }
            cost += 1;
        },
        dc.D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS => {
            const k = p.unnamed_0.Constants;
            out_p.* = .{ .constants = k.Num32BitValues, .register = k.ShaderRegister };
            regs[n] = .{ .class = dc.D3D12_DESCRIPTOR_RANGE_TYPE_CBV, .space = k.RegisterSpace, .register = k.ShaderRegister };
            n += 1;
            cost += k.Num32BitValues;
        },
        else => {
            gpu.violate(@src());
            return d3d.E_INVALIDARG;
        },
    };
    // A root signature holds 64 words, and each register is declared once.
    if (gpu.bad(cost > 64, @src())) return d3d.E_INVALIDARG;
    for (regs[0..n], 0..) |a, i| for (regs[i + 1 .. n]) |b| if (gpu.bad(std.meta.eql(a, b), @src())) return d3d.E_INVALIDARG;
    const i = take(&blobs);
    blobs[i].count = d.NumParameters;
    blobs[i].params = params;
    blobs[i].regs = regs;
    blobs[i].reg_count = @intCast(n);
    seen.live_blobs += 1;
    out.* = &blobs[i].com;
    return d3d.S_OK;
}

fn blobRelease(this: [*c]dc.ID3DBlob) callconv(.c) c_ulong {
    return drop(of(BlobObj, this), &seen.live_blobs);
}

fn blobPointer(this: [*c]dc.ID3DBlob) callconv(.c) ?*anyopaque {
    return of(BlobObj, this);
}

fn blobSize(_: [*c]dc.ID3DBlob) callconv(.c) dc.SIZE_T {
    return @sizeOf(BlobObj);
}

const blob_vtbl: dc.ID3D10BlobVtbl = .{ .Release = blobRelease, .GetBufferPointer = blobPointer, .GetBufferSize = blobSize };

fn createRootSignature(_: [*c]dc.ID3D12Device, node: dc.UINT, bytes: ?*const anyopaque, len: dc.SIZE_T, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (gpu.bad(node != 0 or !d3d.sameGuid(riid, &d3d.iid.ID3D12RootSignature) or len != @sizeOf(BlobObj), @src())) return d3d.E_INVALIDARG;
    const blob: *const BlobObj = @ptrCast(@alignCast(bytes.?));
    if (gpu.bad(!blob.used, @src())) return d3d.E_INVALIDARG;
    if (fails("CreateRootSignature")) return d3d.E_OUTOFMEMORY;
    const i = take(&roots);
    roots[i].params = blob.params;
    roots[i].count = blob.count;
    roots[i].regs = blob.regs;
    roots[i].reg_count = blob.reg_count;
    seen.live_root_signatures += 1;
    out.* = &roots[i].com;
    return d3d.S_OK;
}

fn rootRelease(this: [*c]dc.ID3D12RootSignature) callconv(.c) c_ulong {
    return drop(of(RootObj, this), &seen.live_root_signatures);
}

const root_vtbl: dc.ID3D12RootSignatureVtbl = .{ .Release = rootRelease };

/// The root signature `this` is, by index.
fn rootIndex(this: [*c]dc.ID3D12RootSignature) usize {
    return (@intFromPtr(of(RootObj, this)) - @intFromPtr(&roots)) / @sizeOf(RootObj);
}

fn setDescriptorHeaps(this: [*c]dc.ID3D12GraphicsCommandList, count: dc.UINT, list: [*c]const [*c]dc.ID3D12DescriptorHeap) callconv(.c) void {
    const l = recording(this) orelse return;
    l.heaps = .{ null, null };
    for (0..count) |k| {
        const i = heapIndexOf(list[k]);
        const h = &descriptor_heaps[i];
        // Shader-visible heaps only, one of each type.
        const slot: usize = if (h.kind == dc.D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER) 1 else 0;
        if (gpu.bad(!h.used or !h.visible or l.heaps[slot] != null, @src())) return;
        l.heaps[slot] = i;
    }
    seen.heap_sets += 1;
}

/// Sets the root signature of dispatches; another than the one set forgets the tables and constants set under it, as D3D12 does.
fn setComputeRoot(this: [*c]dc.ID3D12GraphicsCommandList, rs: [*c]dc.ID3D12RootSignature) callconv(.c) void {
    const l = recording(this) orelse return;
    const r = rootIndex(rs);
    if (gpu.bad(!roots[r].used, @src())) return;
    if (l.roots[0] != r) {
        l.compute_args = @splat(null);
        l.constants = null;
        l.forgetImmediates(0);
    }
    l.roots[0] = r;
    seen.compute_roots_set += 1;
}

/// Sets the root signature of draws, forgetting the tables and constants set under another, as `setComputeRoot`.
fn setGraphicsRoot(this: [*c]dc.ID3D12GraphicsCommandList, rs: [*c]dc.ID3D12RootSignature) callconv(.c) void {
    const l = recording(this) orelse return;
    const r = rootIndex(rs);
    if (gpu.bad(!roots[r].used, @src())) return;
    if (l.roots[1] != r) {
        l.graphics_args = @splat(null);
        l.draw_constants = null;
        l.forgetImmediates(1);
    }
    l.roots[1] = r;
    seen.graphics_roots_set += 1;
}

/// Records a descriptor table set for dispatches (`which` 0) or draws (1): the root signature set has the parameter as a table,
/// the heap it names is the one of its type bound, and the table is inside it. What the descriptors were then is noted, to find
/// them overwritten (a freed range written again) when it executes.
fn setTable(this: [*c]dc.ID3D12GraphicsCommandList, which: usize, index: dc.UINT, base: dc.D3D12_GPU_DESCRIPTOR_HANDLE) void {
    const l = recording(this) orelse return;
    const r = l.roots[which] orelse return gpu.violate(@src());
    const root = &roots[r];
    if (gpu.bad(!root.used or index >= root.count or !root.params[index].table, @src())) return;
    const p = root.params[index];
    const at = gpuSlot(base) orelse return;
    if (l.heaps[@intFromBool(p.samplers)] != at.heap) {
        seen.unbound_tables += 1;
        return gpu.violate(@src());
    }
    const h = &descriptor_heaps[at.heap];
    if (gpu.bad(at.slot + p.count > h.shader.len, @src())) return;
    const tab: Table = .{ .heap = at.heap, .slot = at.slot, .count = p.count, .gens = gensOf(h, at.slot, p.count) };
    record(l, .{ .table = tab });
    if (which == 0) l.compute_args[index] = tab else l.graphics_args[index] = tab;
    seen.tables_set += 1;
}

/// A sum of the write counts of `count` descriptors from `slot` of `h`.
fn gensOf(h: *const DescriptorHeapObj, slot: u32, count: u32) u64 {
    var sum: u64 = 0;
    for (h.shader[slot..][0..count], 0..) |d, k| sum +%= (@as(u64, d.gen) + 1) *% (k + 1);
    return sum;
}

fn setComputeTable(this: [*c]dc.ID3D12GraphicsCommandList, index: dc.UINT, base: dc.D3D12_GPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    setTable(this, 0, index, base);
}

fn setGraphicsTable(this: [*c]dc.ID3D12GraphicsCommandList, index: dc.UINT, base: dc.D3D12_GPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    setTable(this, 1, index, base);
}

/// What a table executes with: its descriptors as they were set (a range freed and written again since is a violation), each
/// written and naming a live resource.
fn runTable(t: anytype) void {
    const h = &descriptor_heaps[t.heap];
    if (!h.used or gensOf(h, t.slot, t.count) != t.gens) {
        seen.stale_tables += 1;
        return gpu.violate(@src());
    }
    for (h.shader[t.slot..][0..t.count]) |d| {
        if (gpu.bad(d.kind == .none or (d.res != 0 and !resources[d.res - 1].used), @src())) return;
    }
}

// ---------------------------------------------------------------- pipelines and dispatches

const PipelineObj = struct {
    com: dc.ID3D12PipelineState = .{ .lpVtbl = @constCast(&pipeline_vtbl) },
    used: bool = false,
    /// The root signature it was made over.
    root: usize = 0,
    /// Named by a list executed since the queue's last signal; then the fence and value of the signal after it.
    touched: bool = false,
    fence: ?usize = null,
    inflight: u64 = 0,
    /// A render pipeline's: what its attachments must be (formats, sample count), whether it writes depth or stencil, its topology
    /// type and strip cut value, and the vertex buffer slots its input layout reads.
    graphics: bool = false,
    rtv_count: u32 = 0,
    rtv_formats: [8]dc.DXGI_FORMAT = @splat(0),
    dsv_format: dc.DXGI_FORMAT = 0,
    samples: u32 = 1,
    depth_write: bool = false,
    stencil_write: bool = false,
    topology_type: u32 = 0,
    cut: u32 = 0,
    slots: u32 = 0,
};
var pipelines: [16]PipelineObj = @splat(.{});

/// The BYPASS digest, which a runtime from Agility SDK 1.615 on takes in place of the hash (the in-box one of Windows 10.0.26300
/// does) and an older one refuses. The fake refuses it as the older ones do; the port never writes it.
pub const bypass_digest: [16]u8 = @splat(1);

/// A shader D3D12 refuses: counted apart, so a test can see the fake caught it, and as a violation.
fn badShader() HRESULT {
    seen.bad_shaders += 1;
    gpu.violate(@src());
    return d3d.E_INVALIDARG;
}

/// The register class of a `PSV0` binding's.
fn rangeType(class: dxil_resources.Class) u32 {
    return switch (class) {
        .cbv => dc.D3D12_DESCRIPTOR_RANGE_TYPE_CBV,
        .srv => dc.D3D12_DESCRIPTOR_RANGE_TYPE_SRV,
        .uav => dc.D3D12_DESCRIPTOR_RANGE_TYPE_UAV,
        .sampler => dc.D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER,
    };
}

/// `CreateComputePipelineState`, checked as the runtime checks it: a live root signature and nothing else set but the shader, which
/// is a container of one compute program whose digest is its hash (`dxil.container.digest`), and whose every binding (`PSV0`) is
/// a register the root signature declares.
fn createComputePipelineState(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_COMPUTE_PIPELINE_STATE_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const d = desc.*;
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12PipelineState) or d.pRootSignature == null or d.NodeMask != 0 or d.Flags != 0 or d.CachedPSO.CachedBlobSizeInBytes != 0, @src())) return d3d.E_INVALIDARG;
    const r = rootIndex(d.pRootSignature);
    if (gpu.bad(!roots[r].used, @src())) return d3d.E_INVALIDARG;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    _ = shaderParts(arena.allocator(), d.CS, .compute, r) orelse return badShader();
    const i = take(&pipelines);
    pipelines[i].root = r;
    seen.live_pipelines += 1;
    seen.pipelines_made += 1;
    out.* = &pipelines[i].com;
    return d3d.S_OK;
}

/// A container's parts.
const Parts = @typeInfo(@typeInfo(@TypeOf(dxil_container.parse)).@"fn".return_type.?).error_union.payload;

/// The parts of the container `code`, checked as the runtime checks a shader: its size, its digest against its hash, a program of
/// `kind`, and every binding of its `PSV0` among root signature `r`'s registers. Null when it is refused.
fn shaderParts(a: std.mem.Allocator, code: dc.D3D12_SHADER_BYTECODE, kind: dxil_container.ShaderKind, r: usize) ?Parts {
    if (code.pShaderBytecode == null or code.BytecodeLength < dxil_container.header_size) return null;
    const bytes = @as([*]const u8, @ptrCast(code.pShaderBytecode.?))[0..code.BytecodeLength];
    if (!std.mem.eql(u8, bytes[0..4], &dxil_container.magic) or std.mem.readInt(u32, bytes[24..28], .little) != bytes.len) return null;
    if (!std.mem.eql(u8, bytes[dxil_container.digest_offset..][0..16], &dxil_container.digest(bytes))) return null;
    const parsed = dxil_container.parse(a, bytes) catch return null;
    const program = dxil_container.parseProgram(parsed.part("DXIL") orelse return null) catch return null;
    if (program.kind != kind) return null;
    const bindings = dxil_resources.readPsv(a, parsed.part("PSV0") orelse return null) catch return null;
    const root = &roots[r];
    for (bindings) |b| for (0..b.count) |k| {
        const want: Register = .{ .class = rangeType(b.class), .space = b.space, .register = b.register + @as(u32, @intCast(k)) };
        for (root.regs[0..root.reg_count]) |have| {
            if (std.meta.eql(have, want)) break;
        } else return null;
    };
    return parsed;
}

/// Bytes of a vertex attribute of input-layout format `f`, or null for one the fake does not take.
fn vertexBytes(f: dc.DXGI_FORMAT) ?u32 {
    return switch (f) {
        dc.DXGI_FORMAT_R32G32B32_FLOAT, dc.DXGI_FORMAT_R32G32B32_UINT, dc.DXGI_FORMAT_R32G32B32_SINT => 12,
        dc.DXGI_FORMAT_UNKNOWN => null,
        else => bytesOf(f),
    };
}

/// The locations a vertex shader's input signature (`ISG1`) reads as `LOC`, as a mask, or null for a part that does not parse or
/// puts an element, a system value included, past the 32 input registers (`D3D12_VS_INPUT_REGISTER_COUNT`).
fn vertexInputs(isg1: []const u8) ?u32 {
    if (isg1.len < 8) return null;
    const count = std.mem.readInt(u32, isg1[0..4], .little);
    const at = std.mem.readInt(u32, isg1[4..8], .little);
    if (at + @as(u64, count) * 32 > isg1.len) return null;
    var mask: u32 = 0;
    for (0..count) |k| {
        const e = isg1[at + k * 32 ..][0..32];
        const name_at = std.mem.readInt(u32, e[4..8], .little);
        if (name_at >= isg1.len) return null;
        const name = std.mem.sliceTo(isg1[name_at..], 0);
        const register = std.mem.readInt(u32, e[20..24], .little);
        if (register != std.math.maxInt(u32) and register >= dc.D3D12_VS_INPUT_REGISTER_COUNT) return null;
        // System values (SV_VertexID, SV_InstanceID) come from no buffer.
        if (std.mem.readInt(u32, e[12..16], .little) != 0) continue;
        if (!std.mem.eql(u8, name, "LOC")) return null;
        mask |= @as(u32, 1) << @intCast(std.mem.readInt(u32, e[8..12], .little));
    }
    return mask;
}

/// `CreateGraphicsPipelineState`, checked as the runtime checks it: a live root signature; a vertex shader and, if any, a pixel
/// shader, each checked as `shaderParts` checks one; an input layout of `LOC` elements of known formats with one for every location
/// the vertex shader reads; up to 8 render target formats and none past their count; a sample count of 1 or 4; a topology type.
fn createGraphicsPipelineState(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_GRAPHICS_PIPELINE_STATE_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const d = desc.*;
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12PipelineState) or d.pRootSignature == null or d.NodeMask != 0 or d.Flags != 0 or d.CachedPSO.CachedBlobSizeInBytes != 0, @src())) return d3d.E_INVALIDARG;
    if (gpu.bad(d.DS.pShaderBytecode != null or d.HS.pShaderBytecode != null or d.GS.pShaderBytecode != null or d.StreamOutput.NumEntries != 0, @src())) return d3d.E_INVALIDARG;
    const r = rootIndex(d.pRootSignature);
    if (gpu.bad(!roots[r].used, @src())) return d3d.E_INVALIDARG;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const vs = shaderParts(arena.allocator(), d.VS, .vertex, r) orelse return badShader();
    if (d.PS.pShaderBytecode != null) _ = shaderParts(arena.allocator(), d.PS, .pixel, r) orelse return badShader();
    const reads = vertexInputs(vs.part("ISG1") orelse return badShader()) orelse return badShader();
    var given: u32 = 0;
    var slots: u32 = 0;
    const elements = if (d.InputLayout.NumElements == 0) &[0]dc.D3D12_INPUT_ELEMENT_DESC{} else d.InputLayout.pInputElementDescs[0..d.InputLayout.NumElements];
    for (elements) |e| {
        const per_instance = e.InputSlotClass == dc.D3D12_INPUT_CLASSIFICATION_PER_INSTANCE_DATA;
        if (gpu.bad(!std.mem.eql(u8, std.mem.span(e.SemanticName), "LOC") or e.SemanticIndex >= 32 or vertexBytes(e.Format) == null or e.InputSlot >= 16 or e.InstanceDataStepRate != @intFromBool(per_instance), @src())) return d3d.E_INVALIDARG;
        given |= @as(u32, 1) << @intCast(e.SemanticIndex);
        slots |= @as(u32, 1) << @intCast(e.InputSlot);
    }
    if (gpu.bad(reads & ~given != 0, @src())) return d3d.E_INVALIDARG;
    const n = d.NumRenderTargets;
    if (gpu.bad(n > 8 or (d.SampleDesc.Count != 1 and d.SampleDesc.Count != 4) or d.PrimitiveTopologyType == dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_UNDEFINED or d.SampleMask == 0, @src())) return d3d.E_INVALIDARG;
    for (d.RTVFormats[n..]) |f| if (gpu.bad(f != dc.DXGI_FORMAT_UNKNOWN, @src())) return d3d.E_INVALIDARG;
    for (d.BlendState.RenderTarget[0..n], 0..) |b, k| {
        // D3D12 takes no colour factor for alpha.
        const colour = [_]dc.D3D12_BLEND{ dc.D3D12_BLEND_SRC_COLOR, dc.D3D12_BLEND_INV_SRC_COLOR, dc.D3D12_BLEND_DEST_COLOR, dc.D3D12_BLEND_INV_DEST_COLOR, dc.D3D12_BLEND_SRC1_COLOR, dc.D3D12_BLEND_INV_SRC1_COLOR };
        if (gpu.bad(b.BlendEnable != 0 and (std.mem.indexOfScalar(dc.D3D12_BLEND, &colour, b.SrcBlendAlpha) != null or std.mem.indexOfScalar(dc.D3D12_BLEND, &colour, b.DestBlendAlpha) != null), @src())) return d3d.E_INVALIDARG;
        // Dual-source blending reads `SV_Target1`, so it blends the one render target there is.
        const second = [_]dc.D3D12_BLEND{ dc.D3D12_BLEND_SRC1_COLOR, dc.D3D12_BLEND_INV_SRC1_COLOR, dc.D3D12_BLEND_SRC1_ALPHA, dc.D3D12_BLEND_INV_SRC1_ALPHA };
        for ([_]dc.D3D12_BLEND{ b.SrcBlend, b.DestBlend, b.SrcBlendAlpha, b.DestBlendAlpha }) |f| {
            if (gpu.bad(b.BlendEnable != 0 and std.mem.indexOfScalar(dc.D3D12_BLEND, &second, f) != null and (k != 0 or n != 1), @src())) return d3d.E_INVALIDARG;
        }
    }
    const i = take(&pipelines);
    const p = &pipelines[i];
    p.root = r;
    p.graphics = true;
    p.rtv_count = n;
    p.rtv_formats = d.RTVFormats;
    p.dsv_format = d.DSVFormat;
    p.samples = d.SampleDesc.Count;
    const ds = d.DepthStencilState;
    p.depth_write = ds.DepthEnable != 0 and ds.DepthWriteMask == dc.D3D12_DEPTH_WRITE_MASK_ALL;
    p.stencil_write = ds.StencilEnable != 0 and ds.StencilWriteMask != 0;
    p.topology_type = @intCast(d.PrimitiveTopologyType);
    p.cut = @intCast(d.IBStripCutValue);
    seen.last_depth_clip = d.RasterizerState.DepthClipEnable != 0;
    p.slots = slots;
    seen.live_pipelines += 1;
    seen.pipelines_made += 1;
    out.* = &p.com;
    return d3d.S_OK;
}

fn pipelineIndex(this: [*c]dc.ID3D12PipelineState) usize {
    return (@intFromPtr(of(PipelineObj, this)) - @intFromPtr(&pipelines)) / @sizeOf(PipelineObj);
}

/// Releases a pipeline state; one a submitted list still uses is a violation.
fn pipelineRelease(this: [*c]dc.ID3D12PipelineState) callconv(.c) c_ulong {
    const p = of(PipelineObj, this);
    if (p.fence) |f| _ = gpu.bad(p.used and fences[f].completed < p.inflight and !gpu.dead, @src());
    const out = drop(p, &seen.live_pipelines);
    p.* = .{};
    return out;
}

const pipeline_vtbl: dc.ID3D12PipelineStateVtbl = .{ .Release = pipelineRelease };

fn setPipelineState(this: [*c]dc.ID3D12GraphicsCommandList, pso: [*c]dc.ID3D12PipelineState) callconv(.c) void {
    const l = recording(this) orelse return;
    const i = pipelineIndex(pso);
    if (gpu.bad(!pipelines[i].used, @src())) return;
    l.pso = i;
}

/// Sets root constants of the immediates (`b1`): `count` words from `offset`, inside the parameter's.
fn setImmediateConstants(l: *ListObj, root: usize, compute: bool, index: dc.UINT, count: dc.UINT, data: ?*const anyopaque, offset: dc.UINT) void {
    const p = roots[root].params[index];
    if (gpu.bad(p.constants == 0 or count == 0 or offset + count > p.constants or data == null, @src())) return;
    l.immediates[@intFromBool(!compute)] |= (@as(u32, 1) << @intCast(count)) -% 1 << @intCast(offset);
    l.immediates_lost[@intFromBool(!compute)] = false;
    seen.immediate_sets += 1;
    seen.last_immediates = .{ .compute = compute, .offset = offset, .count = count };
    @memcpy(seen.last_immediates.words[0..count], @as([*]const u32, @ptrCast(@alignCast(data.?)))[0..count]);
}

/// Sets constants of a root parameter for dispatches: the system constants, all three words, or the immediates.
fn setComputeConstants(this: [*c]dc.ID3D12GraphicsCommandList, index: dc.UINT, count: dc.UINT, data: ?*const anyopaque, offset: dc.UINT) callconv(.c) void {
    const l = recording(this) orelse return;
    const r = l.roots[0] orelse return gpu.violate(@src());
    if (gpu.bad(index >= roots[r].count, @src())) return;
    if (roots[r].params[index].register == 1) return setImmediateConstants(l, r, true, index, count, data, offset);
    if (gpu.bad(roots[r].params[index].constants != 3 or count != 3 or offset != 0, @src())) return;
    l.constants = @as(*const [3]u32, @ptrCast(@alignCast(data.?))).*;
}

/// Records a dispatch, which needs a pipeline made over the root signature set, and every table that root signature has set.
fn dispatch(this: [*c]dc.ID3D12GraphicsCommandList, x: dc.UINT, y: dc.UINT, z: dc.UINT) callconv(.c) void {
    const l = recording(this) orelse return;
    const cmd = dispatchOf(l, .{ x, y, z }) orelse return;
    record(l, .{ .dispatch = cmd });
}

/// A dispatch of `count` with what `l` has set, or null (a violation) when it cannot dispatch.
fn dispatchOf(l: *ListObj, count: [3]u32) ?Dispatch {
    const pso = l.pso orelse {
        gpu.violate(@src());
        return null;
    };
    const r = l.roots[0] orelse {
        gpu.violate(@src());
        return null;
    };
    if (gpu.bad(pipelines[pso].root != r or pipelines[pso].graphics, @src())) return null;
    if (gpu.bad(l.immediatesGone(0, r), @src())) return null;
    var cmd: Dispatch = .{ .count = count, .pso = pso, .constants = l.constants, .tables = @splat(null) };
    var views: usize = 0;
    for (roots[r].params[0..roots[r].count], 0..) |p, k| if (p.table) {
        const tab = l.compute_args[k] orelse {
            gpu.violate(@src());
            return null;
        };
        // A group has one view table, and there are at most 8 groups.
        if (p.samplers) continue;
        cmd.tables[views] = tab;
        views += 1;
    };
    return cmd;
}

/// The state a shader-visible descriptor's resource must be in for a dispatch.
fn computeState(kind: ShaderDescriptor.Kind) u32 {
    return switch (kind) {
        .cbv => dc.D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER,
        .srv => dc.D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE,
        else => dc.D3D12_RESOURCE_STATE_UNORDERED_ACCESS,
    };
}

/// Executes a dispatch: every descriptor of its view tables (each as set, `runTable`) names a resource in the state its kind needs,
/// every subresource of a texture view's; no buffer it names was written through a UAV by an earlier dispatch with no barrier
/// between. A buffer it has as a UAV is then written. (Only buffers are held to the last rule; a texture's UAV, always a writable
/// storage binding since read-only ones became SRVs, is not tracked per subresource here.)
fn runDispatch(dis: Dispatch) void {
    pipelines[dis.pso].touched = true;
    var descriptors: u32 = 0;
    for (dis.tables) |maybe| if (maybe) |tab| {
        runTable(tab);
        for (descriptor_heaps[tab.heap].shader[tab.slot..][0..tab.count]) |d| {
            descriptors += 1;
            if (d.res == 0) continue; // a null view
            const r = &resources[d.res - 1];
            const want = computeState(d.kind);
            if (r.buffer) {
                if (r.uav_written) {
                    seen.uav_hazards += 1;
                    gpu.violate(@src());
                }
                _ = holds(r, want);
                continue;
            }
            const g = d.range;
            for (@as(usize, g.layer)..@as(usize, g.layer) + g.layers) |layer| for (@as(usize, g.mip)..@as(usize, g.mip) + g.mips) |mip| {
                _ = holdsSub(r, indexOf(r, @intCast(mip), @intCast(layer), g.plane), want);
            };
        }
    };
    for (dis.tables) |maybe| if (maybe) |tab| for (descriptor_heaps[tab.heap].shader[tab.slot..][0..tab.count]) |d| {
        if (d.kind == .uav and resources[d.res - 1].buffer) {
            resources[d.res - 1].uav_written = true;
            gpu.bufs[resources[d.res - 1].slot].shader_written = true;
        }
    };
    seen.dispatches += 1;
    seen.last_dispatch = .{ .count = dis.count, .constants = dis.constants, .pipeline = dis.pso, .descriptors = descriptors };
    if (gpu.log.dispatches < gpu.log.dispatch_log.len) gpu.log.dispatch_log[gpu.log.dispatches] = .{ .count = dis.count };
    gpu.log.dispatches += 1;
}

// ---------------------------------------------------------------- draws

/// The buffer and offset a GPU virtual address names (`addressOf`), or null (a violation) when it names no live buffer.
fn bufferAt(va: u64) ?struct { res: usize, offset: u64 } {
    const i = (va >> 40) -% 1;
    if (gpu.bad(i >= resources.len or !resources[i].used or !resources[i].buffer, @src())) return null;
    return .{ .res = i, .offset = va & ((1 << 40) - 1) };
}

fn setTopology(this: [*c]dc.ID3D12GraphicsCommandList, t: dc.D3D12_PRIMITIVE_TOPOLOGY) callconv(.c) void {
    const l = recording(this) orelse return;
    l.topology = @intCast(t);
}

/// Sets vertex buffer views, each inside its buffer.
fn setVertexBuffers(this: [*c]dc.ID3D12GraphicsCommandList, start: dc.UINT, count: dc.UINT, views: [*c]const dc.D3D12_VERTEX_BUFFER_VIEW) callconv(.c) void {
    const l = recording(this) orelse return;
    if (gpu.bad(start + count > l.vertex.len or views == null, @src())) return;
    for (views[0..count], start..) |v, slot| {
        const at = bufferAt(v.BufferLocation) orelse return;
        if (gpu.bad(v.SizeInBytes == 0 or at.offset + v.SizeInBytes > gpu.bufs[resources[at.res].slot].size, @src())) return;
        l.vertex[slot] = .{ .res = at.res, .offset = at.offset, .size = v.SizeInBytes, .stride = v.StrideInBytes };
    }
}

/// Sets the index buffer view: 16- or 32-bit indices inside the buffer.
fn setIndexBuffer(this: [*c]dc.ID3D12GraphicsCommandList, view: [*c]const dc.D3D12_INDEX_BUFFER_VIEW) callconv(.c) void {
    const l = recording(this) orelse return;
    if (gpu.bad(view == null, @src())) return;
    const v = view.*;
    const at = bufferAt(v.BufferLocation) orelse return;
    if (gpu.bad((v.Format != dc.DXGI_FORMAT_R16_UINT and v.Format != dc.DXGI_FORMAT_R32_UINT) or at.offset + v.SizeInBytes > gpu.bufs[resources[at.res].slot].size, @src())) return;
    l.index = .{ .res = at.res, .offset = at.offset, .size = v.SizeInBytes, .format = v.Format };
}

/// Sets constants for draws: the first two words of the root signature's three system constants (the first vertex and instance),
/// or the immediates.
fn setGraphicsConstants(this: [*c]dc.ID3D12GraphicsCommandList, index: dc.UINT, count: dc.UINT, data: ?*const anyopaque, offset: dc.UINT) callconv(.c) void {
    const l = recording(this) orelse return;
    const r = l.roots[1] orelse return gpu.violate(@src());
    if (gpu.bad(index >= roots[r].count, @src())) return;
    if (roots[r].params[index].register == 1) return setImmediateConstants(l, r, false, index, count, data, offset);
    if (gpu.bad(roots[r].params[index].constants != 3 or count != 2 or offset != 0, @src())) return;
    l.draw_constants = @as(*const [2]u32, @ptrCast(@alignCast(data.?))).*;
}

fn drawInstanced(this: [*c]dc.ID3D12GraphicsCommandList, vertices: dc.UINT, instances: dc.UINT, first: dc.UINT, first_instance: dc.UINT) callconv(.c) void {
    recordDraw(this, false, vertices, instances, first, 0, first_instance);
}

fn drawIndexedInstanced(this: [*c]dc.ID3D12GraphicsCommandList, indices: dc.UINT, instances: dc.UINT, first: dc.UINT, base_vertex: dc.INT, first_instance: dc.UINT) callconv(.c) void {
    recordDraw(this, true, indices, instances, first, base_vertex, first_instance);
}

/// Records a draw, which needs a render pipeline made over the root signature set for draws, every table that root signature has
/// set, and a topology.
fn recordDraw(this: [*c]dc.ID3D12GraphicsCommandList, indexed: bool, count: u32, instances: u32, first: u32, base_vertex: i32, first_instance: u32) void {
    const l = recording(this) orelse return;
    const cmd = drawOf(l, indexed, count, instances, first, base_vertex, first_instance) orelse return;
    record(l, .{ .draw = cmd });
}

/// A draw of these counts with what `l` has set, or null (a violation) when it cannot draw.
fn drawOf(l: *ListObj, indexed: bool, count: u32, instances: u32, first: u32, base_vertex: i32, first_instance: u32) ?Draw {
    const pso = l.pso orelse {
        gpu.violate(@src());
        return null;
    };
    const r = l.roots[1] orelse {
        gpu.violate(@src());
        return null;
    };
    if (gpu.bad(pipelines[pso].root != r or !pipelines[pso].graphics or l.topology == 0, @src())) return null;
    if (gpu.bad(l.immediatesGone(1, r), @src())) return null;
    var cmd: Draw = .{ .indexed = indexed, .count = count, .instances = instances, .first = first, .base_vertex = base_vertex, .first_instance = first_instance, .pso = pso, .constants = l.draw_constants, .tables = @splat(null), .topology = l.topology, .vertex = l.vertex, .index = l.index };
    var views: usize = 0;
    for (roots[r].params[0..roots[r].count], 0..) |p, k| if (p.table) {
        const tab = l.graphics_args[k] orelse {
            gpu.violate(@src());
            return null;
        };
        if (p.samplers) continue;
        cmd.tables[views] = tab;
        views += 1;
    };
    return cmd;
}

// ---------------------------------------------------------------- indirect commands

/// What a command signature's records are: a draw's, an indexed draw's or a dispatch's arguments, each led by `constants` words of
/// the root parameter `param` of root signature `root` when the signature sets them.
const SignatureObj = struct {
    com: dc.ID3D12CommandSignature = .{ .lpVtbl = @constCast(&signature_vtbl) },
    used: bool = false,
    kind: dc.D3D12_INDIRECT_ARGUMENT_TYPE = 0,
    stride: u32 = 0,
    constants: u32 = 0,
    param: u32 = 0,
    root: ?usize = null,
};
var signatures: [32]SignatureObj = @splat(.{});

/// The words of the arguments of a draw, an indexed draw or a dispatch, or null for another argument type.
fn argumentWords(kind: dc.D3D12_INDIRECT_ARGUMENT_TYPE) ?u32 {
    return switch (kind) {
        dc.D3D12_INDIRECT_ARGUMENT_TYPE_DRAW => 4,
        dc.D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED => 5,
        dc.D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH => 3,
        else => null,
    };
}

/// Makes a command signature of one draw, indexed draw or dispatch, led or not by constants of the system constants' root
/// parameter (register `b0`, which the root signature given has; D3D12 wants the root signature exactly when the signature sets
/// root arguments), whose stride is what its arguments take.
fn createCommandSignature(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_COMMAND_SIGNATURE_DESC, rs: [*c]dc.ID3D12RootSignature, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const d = desc.*;
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12CommandSignature) or d.NodeMask != 0 or d.NumArgumentDescs == 0 or d.NumArgumentDescs > 2, @src())) return d3d.E_INVALIDARG;
    const args = d.pArgumentDescs[0..d.NumArgumentDescs];
    const last = args[args.len - 1];
    const words = argumentWords(last.Type) orelse {
        gpu.violate(@src());
        return d3d.E_INVALIDARG;
    };
    var sig: SignatureObj = .{ .used = true, .kind = last.Type, .stride = d.ByteStride };
    if (args.len == 2) {
        const k = args[0].unnamed_0.Constant;
        if (gpu.bad(args[0].Type != dc.D3D12_INDIRECT_ARGUMENT_TYPE_CONSTANT or rs == null, @src())) return d3d.E_INVALIDARG;
        const r = rootIndex(rs);
        const want: u32 = if (last.Type == dc.D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH) 3 else 2;
        if (gpu.bad(!roots[r].used or k.RootParameterIndex >= roots[r].count or roots[r].params[k.RootParameterIndex].register != 0 or roots[r].params[k.RootParameterIndex].constants != 3, @src())) return d3d.E_INVALIDARG;
        if (gpu.bad(k.DestOffsetIn32BitValues != 0 or k.Num32BitValuesToSet != want, @src())) return d3d.E_INVALIDARG;
        sig.constants = want;
        sig.param = k.RootParameterIndex;
        sig.root = r;
    } else if (gpu.bad(rs != null, @src())) return d3d.E_INVALIDARG;
    if (gpu.bad(d.ByteStride != (words + sig.constants) * 4, @src())) return d3d.E_INVALIDARG;
    if (fails("CreateCommandSignature")) return d3d.E_OUTOFMEMORY;
    const i = take(&signatures);
    signatures[i] = sig;
    seen.live_command_signatures += 1;
    out.* = &signatures[i].com;
    return d3d.S_OK;
}

fn signatureIndex(this: [*c]dc.ID3D12CommandSignature) usize {
    return (@intFromPtr(of(SignatureObj, this)) - @intFromPtr(&signatures)) / @sizeOf(SignatureObj);
}

fn signatureRelease(this: [*c]dc.ID3D12CommandSignature) callconv(.c) c_ulong {
    return drop(of(SignatureObj, this), &seen.live_command_signatures);
}

const signature_vtbl: dc.ID3D12CommandSignatureVtbl = .{ .Release = signatureRelease };

/// An `ExecuteIndirect` as recorded: the signature, the most records, where the records and the count are, and the draw or
/// dispatch each record fills in (what the list had set when it was recorded).
const Indirect = struct {
    sig: usize,
    max: u32,
    args: usize,
    offset: u64,
    count: ?struct { res: usize, offset: u64 },
    call: union(enum) { draw: Draw, dispatch: Dispatch },
};

/// Records an `ExecuteIndirect`: a live signature; what a draw or dispatch of its kind needs set (for one that sets constants, the
/// root signature it was made with, set for its kind); a records buffer holding `max` records from `offset`, and a count buffer
/// holding a word at `count_offset`.
fn executeIndirect(this: [*c]dc.ID3D12GraphicsCommandList, sig_com: [*c]dc.ID3D12CommandSignature, max: dc.UINT, args: [*c]dc.ID3D12Resource, offset: u64, count_buf: [*c]dc.ID3D12Resource, count_offset: u64) callconv(.c) void {
    const l = recording(this) orelse return;
    const si = signatureIndex(sig_com);
    const sig = signatures[si];
    if (gpu.bad(!sig.used or max == 0, @src())) return;
    const a = liveResource(args) orelse return;
    if (gpu.bad(!resources[a].buffer or offset % 4 != 0 or offset + @as(u64, max) * sig.stride > gpu.bufs[resources[a].slot].size, @src())) return;
    var ind: Indirect = .{ .sig = si, .max = max, .args = a, .offset = offset, .count = null, .call = undefined };
    if (count_buf != null) {
        const ci = liveResource(count_buf) orelse return;
        if (gpu.bad(!resources[ci].buffer or count_offset % 4 != 0 or count_offset + 4 > gpu.bufs[resources[ci].slot].size, @src())) return;
        ind.count = .{ .res = ci, .offset = count_offset };
    }
    const dispatching = sig.kind == dc.D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH;
    if (sig.root) |r| if (gpu.bad(l.roots[@intFromBool(!dispatching)] != r, @src())) return;
    if (dispatching) {
        ind.call = .{ .dispatch = dispatchOf(l, .{ 0, 0, 0 }) orelse return };
    } else {
        ind.call = .{ .draw = drawOf(l, sig.kind == dc.D3D12_INDIRECT_ARGUMENT_TYPE_DRAW_INDEXED, 0, 0, 0, 0, 0) orelse return };
    }
    record(l, .{ .indirect = ind });
}

/// Executes an `ExecuteIndirect`: the records and count buffers in `INDIRECT_ARGUMENT`, then each record up to the count read (at
/// most `max`) run as its plain draw. Records a shader may have written run nothing (`gpu.Buf.shader_written`).
fn runIndirect(ind: Indirect) void {
    const sig = signatures[ind.sig];
    if (!holds(&resources[ind.args], dc.D3D12_RESOURCE_STATE_INDIRECT_ARGUMENT)) return;
    var n = ind.max;
    if (ind.count) |cnt| {
        if (!holds(&resources[cnt.res], dc.D3D12_RESOURCE_STATE_INDIRECT_ARGUMENT)) return;
        n = @min(n, std.mem.readInt(u32, gpu.bufferBytes(resources[cnt.res].slot, cnt.offset, 4).?[0..4], .little));
    }
    seen.indirect_executes += 1;
    // A fake runs no shader: records a shader may have written are not known, and run nothing.
    if (gpu.bufs[resources[ind.args].slot].shader_written) return;
    // The port's pre-pass rewrites every indirect call but a plain draw without constants (`indirect.zig`), so records the CPU
    // wrote are only ever a plain draw's: the fake runs those and takes no other.
    if (gpu.bad(ind.call != .draw or ind.call.draw.indexed or sig.constants != 0, @src())) return;
    var d = ind.call.draw;
    for (0..n) |k| {
        const bytes = gpu.bufferBytes(resources[ind.args].slot, ind.offset + k * sig.stride, sig.stride).?;
        d.count = std.mem.readInt(u32, bytes[0..4], .little);
        d.instances = std.mem.readInt(u32, bytes[4..8], .little);
        d.first = std.mem.readInt(u32, bytes[8..12], .little);
        d.first_instance = std.mem.readInt(u32, bytes[12..16], .little);
        seen.indirect_records += 1;
        runDraw(d);
    }
}

fn setBlendFactor(this: [*c]dc.ID3D12GraphicsCommandList, factor: [*c]const dc.FLOAT) callconv(.c) void {
    const l = recording(this) orelse return;
    record(l, .{ .blend_factor = if (factor == null) @splat(1) else factor[0..4].* });
}

/// The render targets the executing list set last, and the slot of `gpu.log.pass_log` its pass's record is in (null past them).
const OpenPass = struct { count: u32, colors: [8]Descriptor, depth: ?Descriptor, record: ?usize };
var open_pass: ?OpenPass = null;

/// A clear executed since the last command that was not one: counted as its pass's when the targets set next are its view's,
/// else as a zero-fill. `aspects` is a render target's 0, or a depth-stencil clear's flags.
const PendingClear = struct { view: Descriptor, aspects: dc.D3D12_CLEAR_FLAGS, depth: f32 = 0, stencil: u8 = 0 };
var pending_clears: [16]PendingClear = undefined;
var pending_count: usize = 0;

fn pendClear(p: PendingClear) void {
    if (pending_count == pending_clears.len) flushClears();
    pending_clears[pending_count] = p;
    pending_count += 1;
}

/// Counts the clears waiting as zero-fills.
fn flushClears() void {
    gpu.log.clears += @intCast(pending_count);
    pending_count = 0;
}

/// Whether two views show the same subresources.
fn sameView(a: Descriptor, b: Descriptor) bool {
    return a.res == b.res and a.mip == b.mip and a.first == b.first;
}

/// Whether a stencil plane's states let a depth-stencil view of `flags` be set on subresource `sub` of `r`: a read-only aspect in
/// `DEPTH_READ` (or `DEPTH_WRITE`), a written one in `DEPTH_WRITE` alone.
fn holdsDepth(r: *ResourceObj, sub: u32, read_only: bool) bool {
    r.touched = true;
    const st = r.subs[sub];
    if (st == dc.D3D12_RESOURCE_STATE_DEPTH_WRITE or (read_only and st & dc.D3D12_RESOURCE_STATE_DEPTH_READ != 0 and st & write_states == 0)) return true;
    gpu.violate(@src());
    return false;
}

/// Executes `OMSetRenderTargets`: each target in `RENDER_TARGET`, the depth-stencil view's planes in their depth state, and a pass
/// begins, whose record says what each depth aspect started with (the clears just before, which it counts as its own) and
/// keeps.
fn runTargets(tg: @FieldType(Cmd, "targets")) void {
    seen.target_sets += 1;
    seen.render_targets = tg.count;
    var rec: gpu.PassRecord = .{ .colors = tg.count };
    for (tg.colors[0..tg.count]) |v| {
        const r = &resources[v.res.?];
        rec.samples = r.samples;
        var layer = v.first;
        while (layer < v.first + v.count) : (layer += 1) _ = holdsSub(r, indexOf(r, v.mip, layer, 0), dc.D3D12_RESOURCE_STATE_RENDER_TARGET);
    }
    if (tg.depth) |v| {
        const r = &resources[v.res.?];
        rec.samples = r.samples;
        rec.depth = true;
        rec.stencil = r.planes == 2;
        const ro_depth = v.flags & dc.D3D12_DSV_FLAG_READ_ONLY_DEPTH != 0;
        const ro_stencil = v.flags & dc.D3D12_DSV_FLAG_READ_ONLY_STENCIL != 0;
        if (ro_depth or ro_stencil) seen.read_only_depth += 1;
        seen.read_only_flags = v.flags;
        _ = holdsDepth(r, indexOf(r, v.mip, v.first, 0), ro_depth);
        if (r.planes == 2) _ = holdsDepth(r, indexOf(r, v.mip, v.first, 1), ro_stencil);
        rec.depth_ops.store = if (ro_depth) .none else .store;
        rec.stencil_ops.store = if (ro_stencil) .none else .store;
    }
    // The clears just before on the pass's views are its own.
    for (pending_clears[0..pending_count]) |p| {
        const color = for (tg.colors[0..tg.count]) |v| {
            if (p.aspects == 0 and sameView(v, p.view)) break true;
        } else false;
        const depth = p.aspects != 0 and tg.depth != null and sameView(tg.depth.?, p.view);
        if (color) {
            gpu.log.pass_clears += 1;
        } else if (depth) {
            if (p.aspects & dc.D3D12_CLEAR_FLAG_DEPTH != 0) {
                gpu.log.pass_clears += 1;
                rec.depth_ops.load = .clear;
                rec.depth_clear = p.depth;
            }
            if (p.aspects & dc.D3D12_CLEAR_FLAG_STENCIL != 0) {
                gpu.log.pass_clears += 1;
                rec.stencil_ops.load = .clear;
                rec.stencil_clear = p.stencil;
            }
        } else gpu.log.clears += 1;
    }
    pending_count = 0;
    for (tg.colors[0..tg.count]) |v| resources[v.res.?].touched = true;
    var at: ?usize = null;
    if (gpu.log.passes < gpu.log.pass_log.len) {
        gpu.log.pass_log[gpu.log.passes] = rec;
        at = gpu.log.passes;
    }
    gpu.log.passes += 1;
    open_pass = .{ .count = tg.count, .colors = tg.colors, .depth = tg.depth, .record = at };
}

/// The topology type a draw's topology belongs to.
fn topologyType(t: u32) u32 {
    return switch (t) {
        dc.D3D_PRIMITIVE_TOPOLOGY_POINTLIST => dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_POINT,
        dc.D3D_PRIMITIVE_TOPOLOGY_LINELIST, dc.D3D_PRIMITIVE_TOPOLOGY_LINESTRIP => dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_LINE,
        dc.D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST, dc.D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP => dc.D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE,
        else => 0,
    };
}

/// Executes a draw: in a pass whose targets are the formats and sample count its pipeline was made for, the depth-stencil view's
/// format too, and not written through a read-only aspect; a topology of its pipeline's type; every descriptor of its view tables
/// (each as set) naming a resource in the state its kind needs (a shader resource in a shader-resource state); a buffer in
/// `VERTEX_AND_CONSTANT_BUFFER` at every slot its input layout reads; for an indexed draw an index buffer in `INDEX_BUFFER` whose
/// format is the one the pipeline cuts strips at.
fn runDraw(d: Draw) void {
    const p = &pipelines[d.pso];
    p.touched = true;
    const pass = open_pass orelse return gpu.violate(@src());
    if (gpu.bad(p.rtv_count != pass.count, @src())) return;
    for (pass.colors[0..pass.count], p.rtv_formats[0..pass.count]) |v, f| {
        if (gpu.bad(v.format != f or resources[v.res.?].samples != p.samples, @src())) return;
    }
    const dsv = pass.depth orelse Descriptor{};
    if (gpu.bad(dsv.format != p.dsv_format, @src())) return;
    if (pass.depth) |v| {
        if (gpu.bad(resources[v.res.?].samples != p.samples, @src())) return;
        if (gpu.bad((v.flags & dc.D3D12_DSV_FLAG_READ_ONLY_DEPTH != 0 and p.depth_write) or (v.flags & dc.D3D12_DSV_FLAG_READ_ONLY_STENCIL != 0 and p.stencil_write), @src())) return;
    }
    if (gpu.bad(topologyType(d.topology) != p.topology_type, @src())) return;
    var descriptors: u32 = 0;
    for (d.tables) |maybe| if (maybe) |tab| {
        runTable(tab);
        for (descriptor_heaps[tab.heap].shader[tab.slot..][0..tab.count]) |desc| {
            descriptors += 1;
            if (desc.res == 0) continue; // a null view
            const r = &resources[desc.res - 1];
            const shader_read = dc.D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE | dc.D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE;
            if (r.buffer) {
                if (desc.kind == .srv) {
                    _ = gpu.bad(r.state & shader_read == 0 and !(r.state == dc.D3D12_RESOURCE_STATE_COMMON and r.heap_type == dc.D3D12_HEAP_TYPE_DEFAULT), @src());
                } else _ = holds(r, computeState(desc.kind));
                continue;
            }
            const g = desc.range;
            for (@as(usize, g.layer)..@as(usize, g.layer) + g.layers) |layer| for (@as(usize, g.mip)..@as(usize, g.mip) + g.mips) |mip| {
                const sub = indexOf(r, @intCast(mip), @intCast(layer), g.plane);
                r.touched = true;
                if (desc.kind == .srv) {
                    _ = gpu.bad(r.subs[sub] & shader_read == 0, @src());
                } else _ = holdsSub(r, sub, dc.D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
            };
        }
    };
    var strides: [16]u32 = @splat(0);
    for (0..16) |slot| if (p.slots & (@as(u32, 1) << @intCast(slot)) != 0) {
        const v = d.vertex[slot] orelse return gpu.violate(@src());
        if (!holds(&resources[v.res], dc.D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER)) return;
        strides[slot] = v.stride;
    };
    if (d.indexed) {
        const ix = d.index orelse return gpu.violate(@src());
        if (!holds(&resources[ix.res], dc.D3D12_RESOURCE_STATE_INDEX_BUFFER)) return;
        const cut: u32 = if (ix.format == dc.DXGI_FORMAT_R16_UINT) dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_0xFFFF else dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_0xFFFFFFFF;
        if (gpu.bad(p.cut != dc.D3D12_INDEX_BUFFER_STRIP_CUT_VALUE_DISABLED and p.cut != cut, @src())) return;
    }
    seen.draws += 1;
    seen.last_draw = .{ .constants = d.constants, .pipeline = d.pso, .strides = strides, .descriptors = descriptors, .topology = d.topology };
    var info: gpu.Draw = .{
        .indexed = d.indexed,
        .count = d.count,
        .instances = d.instances,
        .first = d.first,
        .base_vertex = d.base_vertex,
        .first_instance = d.first_instance,
        .pipeline = d.pso,
        .sets = @splat(null),
        .viewport = seen.viewport,
        .scissor = seen.scissor,
        .stencil_reference = seen.stencil_ref,
        .vertex = @splat(null),
        .index = if (d.index) |ix| .{ .buffer = ix.res, .offset = ix.offset, .index_type = @intCast(ix.format) } else null,
    };
    for (d.vertex, &info.vertex) |v, *out| out.* = if (v) |x| .{ .buffer = x.res, .offset = x.offset } else null;
    if (gpu.log.draws < gpu.log.draw_log.len) gpu.log.draw_log[gpu.log.draws] = info;
    gpu.log.draws += 1;
}

// ---------------------------------------------------------------- resolves

fn resolveSubresource(this: [*c]dc.ID3D12GraphicsCommandList, dst: [*c]dc.ID3D12Resource, dst_sub: dc.UINT, src: [*c]dc.ID3D12Resource, src_sub: dc.UINT, f: dc.DXGI_FORMAT) callconv(.c) void {
    const l = recording(this) orelse return;
    const d = liveResource(dst) orelse return;
    const s = liveResource(src) orelse return;
    const dr = &resources[d];
    const sr = &resources[s];
    // A multisampled colour texture into a single-sampled one of its format, named in it.
    if (gpu.bad(dr.buffer or sr.buffer or sr.samples == 1 or dr.samples != 1 or linearOf(dr.format) != linearOf(sr.format) or linearOf(f) != linearOf(sr.format) or dst_sub >= dr.subs.len or src_sub >= sr.subs.len, @src())) return;
    record(l, .{ .resolve = .{ .dst = d, .dst_sub = dst_sub, .src = s, .src_sub = src_sub, .format = f } });
}

/// Executes a resolve, its source in `RESOLVE_SOURCE` and its destination in `RESOLVE_DEST`; the open pass's record counts it.
fn runResolve(rs: @FieldType(Cmd, "resolve")) void {
    const dr = &resources[rs.dst];
    const sr = &resources[rs.src];
    if (!holdsSub(sr, rs.src_sub, dc.D3D12_RESOURCE_STATE_RESOLVE_SOURCE) or !holdsSub(dr, rs.dst_sub, dc.D3D12_RESOURCE_STATE_RESOLVE_DEST)) return;
    // The fake averages 8-bit unorm channels only.
    const averages = switch (linearOf(sr.format)) {
        dc.DXGI_FORMAT_R8_UNORM, dc.DXGI_FORMAT_R8G8_UNORM, dc.DXGI_FORMAT_R8G8B8A8_UNORM, dc.DXGI_FORMAT_B8G8R8A8_UNORM => true,
        else => false,
    };
    const s = subOf(sr, rs.src_sub);
    const d = subOf(dr, rs.dst_sub);
    gpu.resolve(sr.slot, s[0], s[1], dr.slot, d[0], d[1], averages);
    seen.resolves += 1;
    if (open_pass) |p| if (p.record) |at| {
        gpu.log.pass_log[at].resolves += 1;
    };
}

// ---------------------------------------------------------------- queries

const QueryHeapObj = struct {
    com: dc.ID3D12QueryHeap = .{ .lpVtbl = @constCast(&query_heap_vtbl) },
    used: bool = false,
    count: u32 = 0,
    /// An occlusion heap; a timestamp heap otherwise.
    occlusion: bool = false,
    /// Each query's value, and whether a list executed so far wrote it.
    values: []u64 = &.{},
    written: []bool = &.{},
    /// Named by a list executed since the queue's last signal; then the fence and value of the signal after it.
    touched: bool = false,
    fence: ?usize = null,
    inflight: u64 = 0,
};
var query_heaps: [8]QueryHeapObj = @splat(.{});

/// The occlusion query running on the fake GPU, and what passed so far: the fake runs no shader, so each draw counts as one.
var occlusion_run: ?struct { query: QueryRef, passed: u64 = 0 } = null;

/// The value the next timestamp takes: ticks, one apart.
var clock: u64 = 1000;

fn createQueryHeap(_: [*c]dc.ID3D12Device, desc: [*c]const dc.D3D12_QUERY_HEAP_DESC, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    const occlusion = desc.*.Type == dc.D3D12_QUERY_HEAP_TYPE_OCCLUSION;
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12QueryHeap) or (desc.*.Type != dc.D3D12_QUERY_HEAP_TYPE_TIMESTAMP and !occlusion) or desc.*.Count == 0 or desc.*.NodeMask != 0, @src())) return d3d.E_INVALIDARG;
    if (fails("CreateQueryHeap")) return d3d.E_OUTOFMEMORY;
    const i = take(&query_heaps);
    const h = &query_heaps[i];
    h.count = desc.*.Count;
    h.occlusion = occlusion;
    h.values = std.heap.page_allocator.alloc(u64, h.count) catch @panic("fake_d3d12: out of memory");
    h.written = std.heap.page_allocator.alloc(bool, h.count) catch @panic("fake_d3d12: out of memory");
    @memset(h.written, false);
    seen.live_query_heaps += 1;
    out.* = &h.com;
    return d3d.S_OK;
}

fn queryHeapIndex(this: [*c]dc.ID3D12QueryHeap) usize {
    return (@intFromPtr(of(QueryHeapObj, this)) - @intFromPtr(&query_heaps)) / @sizeOf(QueryHeapObj);
}

/// Releases a query heap; one a submitted list still uses is a violation.
fn queryHeapRelease(this: [*c]dc.ID3D12QueryHeap) callconv(.c) c_ulong {
    const h = of(QueryHeapObj, this);
    if (h.fence) |f| _ = gpu.bad(h.used and fences[f].completed < h.inflight and !gpu.dead, @src());
    std.heap.page_allocator.free(h.values);
    std.heap.page_allocator.free(h.written);
    const out = drop(h, &seen.live_query_heaps);
    h.* = .{};
    return out;
}

const query_heap_vtbl: dc.ID3D12QueryHeapVtbl = .{ .Release = queryHeapRelease };

/// The query type the port writes and resolves the queries of heap `i` as: timestamps, or binary occlusion.
fn heapQueryType(i: usize) dc.D3D12_QUERY_TYPE {
    return if (query_heaps[i].occlusion) dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION else dc.D3D12_QUERY_TYPE_TIMESTAMP;
}

/// Records the start of a binary occlusion query of a live occlusion heap, inside a pass, while no other is open in the list.
fn beginQuery(this: [*c]dc.ID3D12GraphicsCommandList, heap: [*c]dc.ID3D12QueryHeap, kind: dc.D3D12_QUERY_TYPE, index: dc.UINT) callconv(.c) void {
    const l = recording(this) orelse return;
    const i = queryHeapIndex(heap);
    if (gpu.bad(!query_heaps[i].used or !query_heaps[i].occlusion or kind != dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION or index >= query_heaps[i].count or l.active_query != null, @src())) return;
    l.active_query = .{ .heap = i, .index = index };
    record(l, .{ .begin_query = .{ .heap = i, .index = index } });
}

/// Records a timestamp write (a live timestamp heap, a query it has), or the end of the open occlusion query.
fn endQuery(this: [*c]dc.ID3D12GraphicsCommandList, heap: [*c]dc.ID3D12QueryHeap, kind: dc.D3D12_QUERY_TYPE, index: dc.UINT) callconv(.c) void {
    const l = recording(this) orelse return;
    const i = queryHeapIndex(heap);
    if (gpu.bad(!query_heaps[i].used or kind != heapQueryType(i) or index >= query_heaps[i].count, @src())) return;
    if (query_heaps[i].occlusion) {
        const open = l.active_query orelse return gpu.violate(@src());
        if (gpu.bad(open.heap != i or open.index != index, @src())) return;
        l.active_query = null;
        return record(l, .{ .end_query = .{ .heap = i, .index = index } });
    }
    record(l, .{ .timestamp = .{ .heap = i, .index = index } });
}

/// Records a copy of written timestamps into a buffer, at an offset on 8 bytes, inside it.
fn resolveQueryData(this: [*c]dc.ID3D12GraphicsCommandList, heap: [*c]dc.ID3D12QueryHeap, kind: dc.D3D12_QUERY_TYPE, first: dc.UINT, count: dc.UINT, dst: [*c]dc.ID3D12Resource, offset: u64) callconv(.c) void {
    const l = recording(this) orelse return;
    const i = queryHeapIndex(heap);
    const d = liveResource(dst) orelse return;
    if (gpu.bad(!query_heaps[i].used or kind != heapQueryType(i) or count == 0 or first + count > query_heaps[i].count or !resources[d].buffer or offset % 8 != 0 or offset + count * 8 > gpu.bufs[resources[d].slot].size, @src())) return;
    record(l, .{ .resolve_queries = .{ .heap = i, .first = first, .count = count, .dst = d, .offset = offset } });
}

fn runTimestamp(ts: @FieldType(Cmd, "timestamp")) void {
    const h = &query_heaps[ts.heap];
    h.touched = true;
    clock += 1;
    h.values[ts.index] = clock;
    h.written[ts.index] = true;
    seen.timestamps += 1;
    if (gpu.log.timestamp_writes < gpu.log.timestamp_log.len) gpu.log.timestamp_log[gpu.log.timestamp_writes] = .{ .pool = ts.heap, .query = ts.index, .stage = 0 };
    gpu.log.timestamp_writes += 1;
}

/// Executes a copy of timestamps: each written, the buffer in `COPY_DEST`.
fn runResolveQueries(rq: @FieldType(Cmd, "resolve_queries")) void {
    const h = &query_heaps[rq.heap];
    h.touched = true;
    if (!holds(&resources[rq.dst], dc.D3D12_RESOURCE_STATE_COPY_DEST)) return;
    const bytes = gpu.bufferBytes(resources[rq.dst].slot, rq.offset, @as(u64, rq.count) * 8) orelse return gpu.violate(@src());
    for (0..rq.count) |k| {
        const q = rq.first + k;
        if (gpu.bad(!h.written[q], @src())) return;
        // A binary occlusion query resolves to 0 or 1.
        const v = if (h.occlusion) @intFromBool(h.values[q] != 0) else h.values[q];
        std.mem.writeInt(u64, bytes[k * 8 ..][0..8], v, .little);
    }
    seen.query_copies += 1;
}

// ---------------------------------------------------------------- swapchains

const SwapchainObj = struct {
    com: dc.IDXGISwapChain3 = .{ .lpVtbl = @constCast(&swapchain_vtbl) },
    used: bool = false,
    refs: u32 = 0,
    queue: usize = 0,
    /// The window it presents to; null for a composition swapchain, which has none.
    window: ?*Window = null,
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
    if (fails("CreateSwapChainForHwnd")) return config.swapchain_failure;
    const w = windowOf(h);
    if (!w.alive) return d3d.E_INVALIDARG;
    for (swapchains) |sc| if (sc.used and sc.window == @as(?*Window, w)) return d3d.E_ACCESSDENIED; // one swapchain per window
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

/// A composition swapchain: no window, so its size is the description's, and only `FLIP_SEQUENTIAL` with `SCALING_STRETCH`.
fn createSwapChainForComposition(_: [*c]dc.IDXGIFactory6, device: [*c]dc.IUnknown, desc: [*c]const dc.DXGI_SWAP_CHAIN_DESC1, output: [*c]dc.IDXGIOutput, out: [*c][*c]dc.IDXGISwapChain1) callconv(.c) HRESULT {
    const q = of(QueueObj, @as([*c]dc.ID3D12CommandQueue, @ptrCast(device)));
    const composition = desc.*.SwapEffect == dc.DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL and desc.*.Scaling == dc.DXGI_SCALING_STRETCH and
        desc.*.Width != 0 and desc.*.Height != 0;
    if (gpu.bad(!q.used or output != null or badSwapchainDesc(desc) or !composition, @src())) return d3d.E_INVALIDARG;
    if (fails("CreateSwapChainForComposition")) return config.swapchain_failure;
    const i = take(&swapchains);
    const sc = &swapchains[i];
    sc.refs = 1;
    sc.queue = queueIndex(q);
    sc.window = null;
    sc.desc = desc.*;
    seen.swapchain_desc = sc.desc;
    seen.live_swapchains += 1;
    seen.composition_swapchains += 1;
    makeBuffers(i);
    out.* = @ptrCast(&sc.com);
    return d3d.S_OK;
}

fn swapchainAddRef(this: [*c]dc.IDXGISwapChain3) callconv(.c) c_ulong {
    const sc = &swapchains[swapchainIndex(this)];
    if (gpu.bad(!sc.used, @src())) return 0;
    sc.refs += 1;
    return sc.refs;
}

/// Only a composition swapchain takes a transform (DXGI answers `DXGI_ERROR_INVALID_CALL` for any other).
fn setMatrixTransform(this: [*c]dc.IDXGISwapChain3, m: [*c]const dc.DXGI_MATRIX_3X2_F) callconv(.c) HRESULT {
    const sc = &swapchains[swapchainIndex(this)];
    if (gpu.bad(sc.window != null, @src())) return d3d.E_INVALIDARG;
    seen.matrix_sets += 1;
    seen.matrix = m.*;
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
    // The flags a swapchain was made with stay (tearing and the waitable cannot be added or dropped). A composition swapchain has
    // no window to take a zero size from.
    const no_size = sc.window == null and (width == 0 or height == 0);
    if (gpu.bad(flags != sc.desc.Flags or (f != 0 and !flipFormat(f)) or count > 16 or (count != 0 and count < 2) or no_size, @src())) return d3d.E_INVALIDARG;
    // Nothing the GPU still runs may name a back buffer.
    _ = gpu.bad(queues[sc.queue].pending != 0, @src());
    if (fails("ResizeBuffers")) return d3d.E_OUTOFMEMORY;
    dropBuffers(sc);
    if (count != 0) sc.desc.BufferCount = count;
    sc.desc.Width = if (width != 0) width else sc.window.?.width;
    sc.desc.Height = if (height != 0) height else sc.window.?.height;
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
    if (fails("GetFrameLatencyWaitableObject")) return null;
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
    _ = gpu.bad(back.subs[0] != dc.D3D12_RESOURCE_STATE_PRESENT, @src());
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
    .AddRef = swapchainAddRef,
    .Release = swapchainRelease,
    .SetMatrixTransform = setMatrixTransform,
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
    for (&swapchains) |*sc| if (sc.used and sc.window == @as(?*const Window, w) and sc.screen.len != 0) return sc.screen;
    return null;
}

/// What the swapchain `chain` (an `IDXGISwapChain1*`, a composition one say) last presented, or null when nothing was.
pub fn screenOfChain(chain: *anyopaque) ?[]const u8 {
    const sc = &swapchains[swapchainIndex(@ptrCast(@alignCast(chain)))];
    return if (sc.used and sc.screen.len != 0) sc.screen else null;
}

/// The references to the swapchain `chain` (an `IDXGISwapChain1*`).
pub fn chainRefs(chain: *anyopaque) u32 {
    return swapchains[swapchainIndex(@ptrCast(@alignCast(chain)))].refs;
}

/// Lets the swapchain on `w` have `n` more frames from its waitable (a frame the window finished showing).
pub fn freeFrames(w: *const Window, n: u32) void {
    for (&swapchains) |*sc| if (sc.used and sc.window == @as(?*const Window, w)) {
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
    record(l, .{ .clear = .{ .view = d.*, .color = color[0..4].* } });
}

fn clearDepthStencilView(this: [*c]dc.ID3D12GraphicsCommandList, dsv: dc.D3D12_CPU_DESCRIPTOR_HANDLE, flags: dc.D3D12_CLEAR_FLAGS, depth: dc.FLOAT, stencil: dc.UINT8, rect_count: dc.UINT, rects: [*c]const dc.D3D12_RECT) callconv(.c) void {
    const l = recording(this) orelse return;
    _ = gpu.bad(rect_count != 0 or rects != null, @src());
    const d = descriptorAt(dsv, dc.D3D12_DESCRIPTOR_HEAP_TYPE_DSV) orelse return;
    const i = d.res orelse return gpu.violate(@src());
    if (gpu.bad(!resources[i].used, @src())) return;
    // A stencil clear needs a stencil plane, and a clear clears something.
    const known: dc.D3D12_CLEAR_FLAGS = dc.D3D12_CLEAR_FLAG_DEPTH | dc.D3D12_CLEAR_FLAG_STENCIL;
    if (gpu.bad(flags == 0 or flags & ~known != 0 or (flags & dc.D3D12_CLEAR_FLAG_STENCIL != 0 and resources[i].planes != 2), @src())) return;
    // A read-only view's aspect is not cleared through it.
    if (gpu.bad((flags & dc.D3D12_CLEAR_FLAG_DEPTH != 0 and d.flags & dc.D3D12_DSV_FLAG_READ_ONLY_DEPTH != 0) or (flags & dc.D3D12_CLEAR_FLAG_STENCIL != 0 and d.flags & dc.D3D12_DSV_FLAG_READ_ONLY_STENCIL != 0), @src())) return;
    record(l, .{ .clear_ds = .{ .view = d.*, .flags = flags, .depth = depth, .stencil = stencil } });
}

/// Where a copy reads or writes (`what` names it in a violation), checked as D3D12 checks it when the copy is recorded: a live
/// resource of the kind the location's type says, a subresource it has, a footprint whose offset is placed on 512 bytes, whose
/// pitch is a multiple of 256 and holds a row, whose format is known, and which fits in the buffer.
fn locOf(loc: [*c]const dc.D3D12_TEXTURE_COPY_LOCATION) ?Loc {
    const i = liveResource(loc.*.pResource) orelse return null;
    const r = &resources[i];
    switch (loc.*.Type) {
        dc.D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX => {
            const index = loc.*.unnamed_0.SubresourceIndex;
            if (gpu.bad(r.buffer or index >= r.subs.len, @src())) return null;
            return .{ .sub = .{ .res = i, .index = index } };
        },
        dc.D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT => {
            const fp = loc.*.unnamed_0.PlacedFootprint;
            const f = fp.Footprint;
            if (gpu.bad(!r.buffer, @src())) return null;
            seen.footprints += 1;
            const texel = bytesOf(f.Format) orelse return badFootprint();
            if (fp.Offset % dc.D3D12_TEXTURE_DATA_PLACEMENT_ALIGNMENT != 0 or f.RowPitch % dc.D3D12_TEXTURE_DATA_PITCH_ALIGNMENT != 0) return badFootprint();
            if (f.Width == 0 or f.Height == 0 or f.Depth == 0 or f.RowPitch < f.Width * texel) return badFootprint();
            const end = fp.Offset + @as(u64, f.RowPitch) * (@as(u64, f.Height) * f.Depth - 1) + @as(u64, f.Width) * texel;
            if (end > gpu.bufs[r.slot].size) return badFootprint();
            return .{ .foot = .{ .res = i, .fp = fp } };
        },
        else => {
            gpu.violate(@src());
            return null;
        },
    }
}

/// A footprint D3D12 refuses: counted apart, so a test can see the fake caught it, and as a violation.
fn badFootprint() ?Loc {
    seen.bad_footprints += 1;
    gpu.violate(@src());
    return null;
}

fn copyTextureRegion(this: [*c]dc.ID3D12GraphicsCommandList, dst: [*c]const dc.D3D12_TEXTURE_COPY_LOCATION, x: dc.UINT, y: dc.UINT, z: dc.UINT, src: [*c]const dc.D3D12_TEXTURE_COPY_LOCATION, box: [*c]const dc.D3D12_BOX) callconv(.c) void {
    const l = recording(this) orelse return;
    const d = locOf(dst) orelse return;
    const s = locOf(src) orelse return;
    // One side is a texture's subresource; a buffer to a buffer is `CopyBufferRegion`.
    if (gpu.bad(d == .foot and s == .foot, @src())) return;
    record(l, .{ .copy_region = .{ .dst = d, .src = s, .at = .{ x, y, z }, .box = if (box == null) null else box.* } });
}

fn setRenderTargets(this: [*c]dc.ID3D12GraphicsCommandList, count: dc.UINT, handles: [*c]const dc.D3D12_CPU_DESCRIPTOR_HANDLE, single: dc.WINBOOL, depth: [*c]const dc.D3D12_CPU_DESCRIPTOR_HANDLE) callconv(.c) void {
    const l = recording(this) orelse return;
    // The views are read now, as D3D12 reads them; a pass has an attachment.
    if (gpu.bad(count > 8 or single != 0 or (count == 0 and depth == null), @src())) return;
    var cmd: Cmd = .{ .targets = .{ .count = count, .colors = undefined, .depth = null } };
    for (handles[0..count], cmd.targets.colors[0..count]) |h, *v| {
        const d = descriptorAt(h, dc.D3D12_DESCRIPTOR_HEAP_TYPE_RTV) orelse return;
        if (d.res == null) return gpu.violate(@src());
        v.* = d.*;
    }
    if (depth != null) {
        const d = descriptorAt(depth.*, dc.D3D12_DESCRIPTOR_HEAP_TYPE_DSV) orelse return;
        if (d.res == null) return gpu.violate(@src());
        cmd.targets.depth = d.*;
    }
    record(l, cmd);
}

fn discardResource(this: [*c]dc.ID3D12GraphicsCommandList, res: [*c]dc.ID3D12Resource, region: [*c]const dc.D3D12_DISCARD_REGION) callconv(.c) void {
    const l = recording(this) orelse return;
    const i = liveResource(res) orelse return;
    // The fake discards one whole subresource at a time.
    if (gpu.bad(region == null or region.*.NumRects != 0 or region.*.NumSubresources != 1 or region.*.FirstSubresource >= resources[i].subs.len, @src())) return;
    record(l, .{ .discard = .{ .res = i, .sub = region.*.FirstSubresource } });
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
        .clear, .clear_ds, .targets => {},
        else => flushClears(),
    }
    switch (cmd) {
        .transition => |tr| {
            const r = &resources[tr.res];
            r.touched = true;
            r.uav_written = false;
            seen.transitions += 1;
            // The state before must be the one each subresource it names is in, a write state is held alone, and a transition
            // changes something.
            _ = gpu.bad(tr.before == tr.after or (tr.after & write_states != 0 and @popCount(tr.after) != 1), @src());
            const all = dc.D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
            if (r.buffer) {
                // An upload or readback buffer stays in the state its heap pins.
                _ = gpu.bad(tr.sub != all or tr.before != r.state or r.heap_type != dc.D3D12_HEAP_TYPE_DEFAULT, @src());
                r.state = tr.after;
            } else if (tr.sub == all) {
                for (r.subs) |*st| {
                    _ = gpu.bad(st.* != tr.before, @src());
                    st.* = tr.after;
                }
            } else {
                if (gpu.bad(tr.sub >= r.subs.len, @src())) return;
                _ = gpu.bad(r.subs[tr.sub] != tr.before, @src());
                r.subs[tr.sub] = tr.after;
                seen.subresource_transitions += 1;
            }
        },
        .uav => |res| {
            seen.uav_barriers += 1;
            if (res) |i| {
                _ = gpu.bad(resources[i].state != dc.D3D12_RESOURCE_STATE_UNORDERED_ACCESS, @src());
                resources[i].uav_written = false;
            }
        },
        .clear => |cl| {
            const r = &resources[cl.view.res.?];
            var texel: [16]u8 = undefined;
            const n = encodeColor(cl.view.format, cl.color, &texel) orelse return gpu.violate(@src());
            var layer = cl.view.first;
            while (layer < cl.view.first + cl.view.count) : (layer += 1) {
                if (!holdsSub(r, indexOf(r, cl.view.mip, layer, 0), dc.D3D12_RESOURCE_STATE_RENDER_TARGET)) return;
                gpu.fillSubresource(r.slot, cl.view.mip, layer, null, texel[0..n]);
            }
            seen.clears += 1;
            seen.last_clear = cl.color;
            pendClear(.{ .view = cl.view, .aspects = 0 });
        },
        .clear_ds => |cl| {
            const r = &resources[cl.view.res.?];
            const lay = layoutOf(r.format).?;
            var layer = cl.view.first;
            while (layer < cl.view.first + cl.view.count) : (layer += 1) {
                if (cl.flags & dc.D3D12_CLEAR_FLAG_DEPTH != 0) {
                    if (!holdsSub(r, indexOf(r, cl.view.mip, layer, 0), dc.D3D12_RESOURCE_STATE_DEPTH_WRITE)) return;
                    var texel: [4]u8 = undefined;
                    switch (r.format) {
                        dc.DXGI_FORMAT_R16_TYPELESS => std.mem.writeInt(u16, texel[0..2], @intCast(unorm(cl.depth, 0xffff)), .little),
                        dc.DXGI_FORMAT_R24G8_TYPELESS => std.mem.writeInt(u32, &texel, unorm(cl.depth, 0xff_ffff), .little),
                        else => std.mem.writeInt(u32, &texel, @bitCast(cl.depth), .little),
                    }
                    gpu.fillSubresource(r.slot, cl.view.mip, layer, lay.planes[0], &texel);
                }
                if (cl.flags & dc.D3D12_CLEAR_FLAG_STENCIL != 0) {
                    if (!holdsSub(r, indexOf(r, cl.view.mip, layer, 1), dc.D3D12_RESOURCE_STATE_DEPTH_WRITE)) return;
                    gpu.fillSubresource(r.slot, cl.view.mip, layer, lay.planes[1], &.{cl.stencil});
                }
            }
            seen.depth_clears += 1;
            pendClear(.{ .view = cl.view, .aspects = cl.flags, .depth = cl.depth, .stencil = cl.stencil });
        },
        .copy_region => |cp| runCopy(cp.dst, cp.src, cp.at, cp.box),
        .table => |tab| runTable(tab),
        .dispatch => |dis| runDispatch(dis),
        .targets => |tg| runTargets(tg),
        .blend_factor => |f| seen.blend_factor = f,
        .draw => |d| {
            runDraw(d);
            if (occlusion_run) |*o| o.passed += 1;
        },
        .resolve => |rs| runResolve(rs),
        .timestamp => |ts| runTimestamp(ts),
        .begin_query => |q| {
            query_heaps[q.heap].touched = true;
            occlusion_run = .{ .query = q };
            seen.occlusion_queries += 1;
        },
        .end_query => |q| if (occlusion_run) |o| {
            query_heaps[q.heap].values[q.index] = o.passed;
            query_heaps[q.heap].written[q.index] = true;
            occlusion_run = null;
        },
        .indirect => |ind| {
            runIndirect(ind);
            if (occlusion_run) |*o| o.passed += 1;
        },
        .resolve_queries => |rq| runResolveQueries(rq),
        .discard => |dis| {
            const r = &resources[dis.res];
            r.touched = true;
            const want: u32 = if (r.flags & dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL != 0) dc.D3D12_RESOURCE_STATE_DEPTH_WRITE else dc.D3D12_RESOURCE_STATE_RENDER_TARGET;
            if (gpu.bad(r.subs[dis.sub] != want, @src())) return;
            const s = subOf(r, dis.sub);
            const plane = if (r.planes == 2) layoutOf(r.format).?.planes[s[2]] else null;
            const bytes = gpu.subresourceBytesOf(r.slot, s[0], s[1]).?;
            if (plane) |pl| {
                const texel = layoutOf(r.format).?.texel;
                var at: usize = 0;
                while (at < bytes.len) : (at += texel) @memset(bytes[at + pl.off ..][0..pl.size], gpu.discard_byte);
            } else @memset(bytes, gpu.discard_byte);
            seen.discards += 1;
            // The port discards only as it ends a pass: its attachments' (logged, as Vulkan's store ops are) and a resolve target's
            // (its initialization). The fake takes no other.
            if (gpu.bad(open_pass == null, @src())) return;
            const p = open_pass.?;
            const attached = for (p.colors[0..p.count]) |v| {
                if (v.res == dis.res) break true;
            } else if (p.depth) |v| v.res == dis.res else false;
            if (attached) gpu.log.discards += 1;
            // The open pass's depth-stencil view: the aspect of this plane is not kept.
            if (p.record) |at| if (p.depth) |v| if (v.res == dis.res and indexOf(r, v.mip, v.first, s[2]) == dis.sub) {
                if (s[2] == 0) gpu.log.pass_log[at].depth_ops.store = .discard else gpu.log.pass_log[at].stencil_ops.store = .discard;
            };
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

/// The texel `color` is in format `f`, written to `out`; returns its size, or null for a colour the fake cannot encode (any format
/// clears to zero; other colours only the back buffers' formats).
fn encodeColor(f: dc.DXGI_FORMAT, color: [4]f32, out: *[16]u8) ?usize {
    if (std.mem.allEqual(f32, &color, 0)) {
        const n = bytesOf(f) orelse return null;
        @memset(out[0..n], 0);
        return n;
    }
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
        dc.DXGI_FORMAT_R8G8B8A8_UNORM, dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, dc.DXGI_FORMAT_B8G8R8A8_UNORM, dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB => {
            const srgb = f == dc.DXGI_FORMAT_R8G8B8A8_UNORM_SRGB or f == dc.DXGI_FORMAT_B8G8R8A8_UNORM_SRGB;
            const bgra = linearOf(f) == dc.DXGI_FORMAT_B8G8R8A8_UNORM;
            for (0..4) |k| {
                const v = if (srgb and k < 3) srgbEncode(color[k]) else color[k];
                const at = if (bgra and k < 3) 2 - k else k;
                out[at] = @intCast(unorm(v, 255));
            }
            return 4;
        },
        else => return null,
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
    /// What a resource placed in it may be aligned on.
    alignment: u64 = placement,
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
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12Heap) or !known or !separated or d.SizeInBytes == 0 or d.SizeInBytes % placement != 0 or (d.Alignment != 0 and d.Alignment != placement and d.Alignment != dc.D3D12_DEFAULT_MSAA_RESOURCE_PLACEMENT_ALIGNMENT) or d.SizeInBytes % @max(d.Alignment, placement) != 0, @src())) return d3d.E_INVALIDARG;
    if (fails("CreateHeap")) return d3d.E_OUTOFMEMORY;
    const i = take(&heaps);
    heaps[i].size = d.SizeInBytes;
    heaps[i].kind = kind;
    heaps[i].flags = d.Flags;
    heaps[i].alignment = if (d.Alignment == 0) placement else d.Alignment;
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

/// The bytes and alignment of a texture of `desc` as the fake lays it out, or null when the fake cannot make it: its texels
/// packed per subresource, rounded up to 64 KiB, aligned on 64 KiB (4 MiB when multisampled).
fn textureSize(desc: *const dc.D3D12_RESOURCE_DESC) ?dc.D3D12_RESOURCE_ALLOCATION_INFO {
    const lay = layoutOf(desc.Format) orelse return null;
    const three_d = desc.Dimension == dc.D3D12_RESOURCE_DIMENSION_TEXTURE3D;
    var total: u64 = 0;
    var mip: u32 = 0;
    while (mip < desc.MipLevels) : (mip += 1) {
        const w = gpu.mipDim(@intCast(desc.Width), mip);
        const h = gpu.mipDim(desc.Height, mip);
        const depth: u64 = if (three_d) gpu.mipDim(desc.DepthOrArraySize, mip) else desc.DepthOrArraySize;
        total += @as(u64, w) * h * depth * desc.SampleDesc.Count * lay.texel;
    }
    const alignment: u64 = if (desc.SampleDesc.Count > 1) dc.D3D12_DEFAULT_MSAA_RESOURCE_PLACEMENT_ALIGNMENT else placement;
    return .{ .SizeInBytes = std.mem.alignForward(u64, total, placement), .Alignment = alignment };
}

/// Whether `desc` breaks a rule of texture resources (or names one the fake does not make): a known dimension and format, sizes
/// that fit it, one to four samples of a single-level 2D texture, no layout, an initial state of `COMMON`, and render-target and
/// depth-stencil flags only on formats that can be them (never both).
fn badTexture(desc: *const dc.D3D12_RESOURCE_DESC, state: dc.D3D12_RESOURCE_STATES) bool {
    if (layoutOf(desc.Format) == null) return true;
    const rt = desc.Flags & dc.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET != 0;
    const ds = desc.Flags & dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL != 0;
    const depth_format = dsvFormatOf(desc.Format) != 0;
    const dims = switch (desc.Dimension) {
        dc.D3D12_RESOURCE_DIMENSION_TEXTURE1D => desc.Height == 1,
        dc.D3D12_RESOURCE_DIMENSION_TEXTURE2D, dc.D3D12_RESOURCE_DIMENSION_TEXTURE3D => true,
        else => false,
    };
    const samples = desc.SampleDesc.Count == 1 or (desc.SampleDesc.Count == 4 and desc.Dimension == dc.D3D12_RESOURCE_DIMENSION_TEXTURE2D and desc.MipLevels == 1 and desc.DepthOrArraySize == 1 and (rt or ds));
    return !dims or desc.Width == 0 or desc.Height == 0 or desc.DepthOrArraySize == 0 or desc.MipLevels == 0 or !samples or
        desc.Layout != dc.D3D12_TEXTURE_LAYOUT_UNKNOWN or state != dc.D3D12_RESOURCE_STATE_COMMON or (rt and ds) or (ds != depth_format and (ds or depth_format)) or
        desc.Alignment != 0;
}

fn resourceAllocationInfo(_: [*c]dc.ID3D12Device, ret: [*c]dc.D3D12_RESOURCE_ALLOCATION_INFO, mask: dc.UINT, count: dc.UINT, descs: [*c]const dc.D3D12_RESOURCE_DESC) callconv(.c) [*c]dc.D3D12_RESOURCE_ALLOCATION_INFO {
    if (gpu.bad(mask != 0 or count != 1, @src())) return ret;
    // D3D12 answers `UINT64_MAX` for a description it refuses.
    ret.* = textureSize(@ptrCast(descs)) orelse .{ .SizeInBytes = std.math.maxInt(u64), .Alignment = 0 };
    return ret;
}

/// A texture of `desc` placed at `offset` of heap `h` (poisoned), every subresource in `COMMON`, with one reference.
fn newPlacedTexture(desc: *const dc.D3D12_RESOURCE_DESC, h: usize, offset: u64) usize {
    const lay = layoutOf(desc.Format).?;
    const three_d = desc.Dimension == dc.D3D12_RESOURCE_DIMENSION_TEXTURE3D;
    const i = take(&resources);
    const r = &resources[i];
    r.refs = 1;
    r.format = desc.Format;
    r.flags = desc.Flags;
    r.heap = h;
    r.mem = heaps[h].mem;
    r.mips = desc.MipLevels;
    r.layers = if (three_d) 1 else desc.DepthOrArraySize;
    r.planes = lay.count;
    r.samples = desc.SampleDesc.Count;
    r.three_d = three_d;
    r.slot = freeSlot(&gpu.imgs);
    r.subs = std.heap.page_allocator.alloc(u32, r.mips * r.layers * r.planes) catch @panic("fake_d3d12: out of memory");
    @memset(r.subs, dc.D3D12_RESOURCE_STATE_COMMON);
    gpu.createImage(r.slot, .{
        .texel = lay.texel,
        .width = @intCast(desc.Width),
        .height = desc.Height,
        .depth = if (three_d) desc.DepthOrArraySize else 1,
        .mips = r.mips,
        .layers = r.layers,
        .samples = r.samples,
        .three_d = three_d,
        .format = desc.Format,
    });
    gpu.bindImage(r.slot, r.mem, offset);
    heaps[h].placed += 1;
    seen.live_resources += 1;
    seen.textures_made += 1;
    return i;
}

fn createPlacedResource(this: [*c]dc.ID3D12Device, heap: [*c]dc.ID3D12Heap, offset: u64, desc: [*c]const dc.D3D12_RESOURCE_DESC, state: dc.D3D12_RESOURCE_STATES, clear: [*c]const dc.D3D12_CLEAR_VALUE, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (desc.*.Dimension != dc.D3D12_RESOURCE_DIMENSION_BUFFER) return placeTexture(this, heap, offset, desc, state, clear, riid, out);
    const h = &heaps[heapIndex(heap)];
    const end = offset + std.mem.alignForward(u64, desc.*.Width, placement);
    if (gpu.bad(!h.used or !d3d.sameGuid(riid, &d3d.iid.ID3D12Resource) or clear != null or badBuffer(desc, h.kind, state), @src())) return d3d.E_INVALIDARG;
    if (gpu.bad(h.flags != dc.D3D12_HEAP_FLAG_ALLOW_ONLY_BUFFERS or offset % placement != 0 or end > h.size, @src())) return d3d.E_INVALIDARG;
    if (fails("CreatePlacedResource")) return d3d.E_OUTOFMEMORY;
    const i = newBuffer(desc.*.Width, h.kind, state, h.mem, offset);
    resources[i].flags = desc.*.Flags;
    resources[i].heap = heapIndex(heap);
    h.placed += 1;
    out.* = &resources[i].com;
    return d3d.S_OK;
}

/// `CreatePlacedResource` of a texture: in a `DEFAULT` heap of its category (render or depth textures apart from the others), at an
/// offset of the alignment `GetResourceAllocationInfo` gives, inside the heap.
fn placeTexture(_: [*c]dc.ID3D12Device, heap: [*c]dc.ID3D12Heap, offset: u64, desc: [*c]const dc.D3D12_RESOURCE_DESC, state: dc.D3D12_RESOURCE_STATES, clear: [*c]const dc.D3D12_CLEAR_VALUE, riid: [*c]const dc.IID, out: [*c]?*anyopaque) HRESULT {
    const hi = heapIndex(heap);
    const h = &heaps[hi];
    if (gpu.bad(!h.used or !d3d.sameGuid(riid, &d3d.iid.ID3D12Resource) or clear != null or badTexture(desc, state), @src())) return d3d.E_INVALIDARG;
    const info = textureSize(desc).?;
    const target = desc.*.Flags & (dc.D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET | dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL) != 0;
    const category: dc.D3D12_HEAP_FLAGS = if (target) dc.D3D12_HEAP_FLAG_ALLOW_ONLY_RT_DS_TEXTURES else dc.D3D12_HEAP_FLAG_ALLOW_ONLY_NON_RT_DS_TEXTURES;
    if (gpu.bad(h.kind != dc.D3D12_HEAP_TYPE_DEFAULT or h.flags != category or offset % info.Alignment != 0 or h.alignment % info.Alignment != 0 or offset + info.SizeInBytes > h.size, @src())) return d3d.E_INVALIDARG;
    if (fails("CreatePlacedResource")) return d3d.E_OUTOFMEMORY;
    out.* = &resources[newPlacedTexture(desc, hi, offset)].com;
    return d3d.S_OK;
}

fn createCommittedResource(_: [*c]dc.ID3D12Device, props: [*c]const dc.D3D12_HEAP_PROPERTIES, flags: dc.D3D12_HEAP_FLAGS, desc: [*c]const dc.D3D12_RESOURCE_DESC, state: dc.D3D12_RESOURCE_STATES, clear: [*c]const dc.D3D12_CLEAR_VALUE, riid: [*c]const dc.IID, out: [*c]?*anyopaque) callconv(.c) HRESULT {
    if (gpu.bad(!d3d.sameGuid(riid, &d3d.iid.ID3D12Resource) or clear != null or flags != dc.D3D12_HEAP_FLAG_NONE or badBuffer(desc, props.*.Type, state), @src())) return d3d.E_INVALIDARG;
    if (fails("CreateCommittedResource")) return d3d.E_OUTOFMEMORY;
    const i = newBuffer(desc.*.Width, props.*.Type, state, newMem(desc.*.Width), 0);
    resources[i].flags = desc.*.Flags;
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

/// Lets subresource `sub` of texture `r` be used in state `want` by the command executing: it holds it (alone, for a write
/// state). The port transitions every texture itself, so nothing is promoted.
fn holdsSub(r: *ResourceObj, sub: u32, want: u32) bool {
    r.touched = true;
    const st = r.subs[sub];
    if (st & want == want and (want & write_states == 0 or st == want)) return true;
    gpu.violate(@src());
    return false;
}

/// The size of mip `mip` of texture `r`: width, height, and depth (1 unless 3D).
fn mipSize(r: *const ResourceObj, mip: u32) [3]u32 {
    const im = gpu.imgs[r.slot];
    return .{ gpu.mipDim(im.width, mip), gpu.mipDim(im.height, mip), if (r.three_d) gpu.mipDim(im.depth, mip) else 1 };
}

/// Whether the box `at` + `size` is inside `bound`, and not empty.
fn inside(at: [3]u32, size: [3]u32, bound: [3]u32) bool {
    for (at, size, bound) |a, s, b| if (s == 0 or @as(u64, a) + s > b) return false;
    return true;
}

/// The box of `b`: its start and its size.
fn boxOf(b: dc.D3D12_BOX) ?[2][3]u32 {
    if (b.right <= b.left or b.bottom <= b.top or b.back <= b.front) return null;
    return .{ .{ b.left, b.top, b.front }, .{ b.right - b.left, b.bottom - b.top, b.back - b.front } };
}

/// Whether a footprint's format is the one a copy of `plane` of texture `t` names: the plane's own (its depth's typeless 16 or 32
/// bits, its stencil's 8) for a depth texture, the texture's format or its sRGB sibling for a colour one.
fn footprintFits(t: *const ResourceObj, plane: u32, f: dc.DXGI_FORMAT) bool {
    return switch (t.format) {
        dc.DXGI_FORMAT_R24G8_TYPELESS, dc.DXGI_FORMAT_R32G8X24_TYPELESS => f == if (plane == 1) dc.DXGI_FORMAT_R8_TYPELESS else dc.DXGI_FORMAT_R32_TYPELESS,
        else => linearOf(f) == linearOf(t.format),
    };
}

/// Executes a `CopyTextureRegion`: checks the states, that the regions are inside their subresource and footprint, that a
/// footprint has the plane's format, and that a depth-stencil or multisampled subresource is copied whole; then moves the texels.
fn runCopy(dst: Loc, src: Loc, at: [3]u32, box: ?dc.D3D12_BOX) void {
    seen.texture_copies += 1;
    switch (src) {
        .foot => |f| {
            const b = &resources[f.res];
            const t = &resources[dst.sub.res];
            const s = subOf(t, dst.sub.index);
            const fp = f.fp.Footprint;
            const region = if (box) |bx| boxOf(bx) orelse return gpu.violate(@src()) else [2][3]u32{ .{ 0, 0, 0 }, .{ fp.Width, fp.Height, fp.Depth } };
            if (!copyChecks(t, s, f.fp, at, region[1], region[0])) return;
            if (!holds(b, dc.D3D12_RESOURCE_STATE_COPY_SOURCE) or !holdsSub(t, dst.sub.index, dc.D3D12_RESOURCE_STATE_COPY_DEST)) return;
            bufferImage(true, b, t, s, f.fp, region[0], at, region[1]);
        },
        .sub => |from| switch (dst) {
            .foot => |f| {
                const b = &resources[f.res];
                const t = &resources[from.res];
                const s = subOf(t, from.index);
                const region = if (box) |bx| boxOf(bx) orelse return gpu.violate(@src()) else [2][3]u32{ .{ 0, 0, 0 }, mipSize(t, s[0]) };
                if (!copyChecks(t, s, f.fp, region[0], region[1], at)) return;
                if (!holdsSub(t, from.index, dc.D3D12_RESOURCE_STATE_COPY_SOURCE) or !holds(b, dc.D3D12_RESOURCE_STATE_COPY_DEST)) return;
                bufferImage(false, b, t, s, f.fp, at, region[0], region[1]);
            },
            .sub => |to| {
                const a = &resources[from.res];
                const t = &resources[to.res];
                const s = subOf(a, from.index);
                const d = subOf(t, to.index);
                if (gpu.bad(from.res == to.res and from.index == to.index, @src())) return;
                if (gpu.bad(linearOf(a.format) != linearOf(t.format) or s[2] != d[2] or a.samples != t.samples, @src())) return;
                const region = if (box) |bx| boxOf(bx) orelse return gpu.violate(@src()) else [2][3]u32{ .{ 0, 0, 0 }, mipSize(a, s[0]) };
                if (gpu.bad(!inside(region[0], region[1], mipSize(a, s[0])) or !inside(at, region[1], mipSize(t, d[0])), @src())) return;
                // A depth-stencil or multisampled subresource is copied whole, with no box.
                const whole = a.flags & dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL != 0 or a.samples != 1;
                if (gpu.bad(whole and (box != null or !std.mem.allEqual(u32, &at, 0) or !std.mem.eql(u32, &mipSize(a, s[0]), &mipSize(t, d[0]))), @src())) return;
                if (!holdsSub(a, from.index, dc.D3D12_RESOURCE_STATE_COPY_SOURCE) or !holdsSub(t, to.index, dc.D3D12_RESOURCE_STATE_COPY_DEST)) return;
                const lay = layoutOf(a.format).?;
                gpu.copyImageImage(.{ .src = a.slot, .dst = t.slot, .src_mip = s[0], .dst_mip = d[0], .src_layer = s[1], .dst_layer = d[1], .layers = 1, .src_offset = region[0], .dst_offset = at, .extent = region[1], .plane = lay.planes[s[2]] });
            },
        },
    }
}

/// The checks of a copy between subresource `s` (mip, layer, plane) of texture `t`, at `tex_at` of size `size`, and footprint `fp`
/// at `foot_at`: the footprint has the plane's format, both regions are inside, and a depth-stencil texture's is its whole
/// subresource. Each failure is a violation.
fn copyChecks(t: *const ResourceObj, s: [3]u32, fp: dc.D3D12_PLACED_SUBRESOURCE_FOOTPRINT, tex_at: [3]u32, size: [3]u32, foot_at: [3]u32) bool {
    const f = fp.Footprint;
    if (gpu.bad(!footprintFits(t, s[2], f.Format) or t.samples != 1, @src())) return false;
    if (gpu.bad(!inside(foot_at, size, .{ f.Width, f.Height, f.Depth }) or !inside(tex_at, size, mipSize(t, s[0])), @src())) return false;
    const depth = t.flags & dc.D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL != 0;
    if (gpu.bad(depth and (!std.mem.allEqual(u32, &tex_at, 0) or !std.mem.eql(u32, &size, &mipSize(t, s[0]))), @src())) return false;
    return true;
}

/// Moves `size` texels between `fp` of buffer `b` at `foot_at` and subresource `s` of texture `t` at `tex_at`, into the texture
/// when `to_image`.
fn bufferImage(to_image: bool, b: *const ResourceObj, t: *const ResourceObj, s: [3]u32, fp: dc.D3D12_PLACED_SUBRESOURCE_FOOTPRINT, foot_at: [3]u32, tex_at: [3]u32, size: [3]u32) void {
    const f = fp.Footprint;
    const texel = bytesOf(f.Format).?;
    const lay = layoutOf(t.format).?;
    gpu.copyBufferImage(.{
        .to_image = to_image,
        .buf = b.slot,
        .img = t.slot,
        .mip = s[0],
        .base_layer = s[1],
        .layers = 1,
        .offset = tex_at,
        .extent = size,
        .buf_offset = fp.Offset + (@as(u64, foot_at[2]) * f.Height + foot_at[1]) * f.RowPitch + @as(u64, foot_at[0]) * texel,
        .row_texels = f.RowPitch / texel,
        .rows = f.Height,
        .plane = lay.planes[s[2]],
    });
}

/// What D3D12 does once an `ExecuteCommandLists` finishes: the buffers of the GPU's own go back to `COMMON`, and every write is done.
fn decay() void {
    for (&resources) |*r| if (r.used and r.buffer and r.heap_type == dc.D3D12_HEAP_TYPE_DEFAULT) {
        r.state = dc.D3D12_RESOURCE_STATE_COMMON;
        r.promoted = false;
        r.uav_written = false;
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
    .getDxgiDebugInterface = getDxgiDebugInterface,
    .createEvent = createEvent,
    .waitEvent = waitEvent,
    .closeEvent = closeEvent,
    .getClientRect = getClientRect,
    .serializeRootSignature = serializeRootSignature,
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
    for (&descriptor_heaps) |*h| freeDescriptors(h);
    for (&resources) |*r| std.heap.page_allocator.free(r.subs);
    for (&swapchains) |*sc| std.heap.page_allocator.free(sc.screen);
    for (&query_heaps) |*h| {
        std.heap.page_allocator.free(h.values);
        std.heap.page_allocator.free(h.written);
    }
    query_heaps = @splat(.{});
    occlusion_run = null;
    open_pass = null;
    pending_count = 0;
    clock = 1000;
    config = c;
    seen = .{};
    gpu.reset();
    factories = @splat(.{});
    adapter_objs = @splat(.{});
    devices = @splat(.{});
    info_queues = @splat(.{});
    debugs = @splat(.{});
    dxgi_info_queues = @splat(.{});
    queues = @splat(.{});
    fences = @splat(.{});
    allocators = @splat(.{});
    lists = @splat(.{});
    event_objs = @splat(.{});
    resources = @splat(.{});
    descriptor_heaps = @splat(.{});
    swapchains = @splat(.{});
    heaps = @splat(.{});
    blobs = @splat(.{});
    roots = @splat(.{});
    pipelines = @splat(.{});
    signatures = @splat(.{});
    device1s = @splat(.{});
    libraries = @splat(.{});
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
    addMessageId(severity, 0, text);
}

/// Stores a message of DXGI's debug layer (its severities number as D3D12's) in every live DXGI info queue.
pub fn addDxgiMessage(severity: dc.D3D12_MESSAGE_SEVERITY, text: []const u8) void {
    for (&dxgi_info_queues) |*q| if (q.used) {
        q.messages[q.count] = .{ .severity = severity, .text = text };
        q.count += 1;
    };
}

/// Stores a debug-layer message of id `id` in every live info queue whose storage filter lets it in.
pub fn addMessageId(severity: dc.D3D12_MESSAGE_SEVERITY, id: dc.D3D12_MESSAGE_ID, text: []const u8) void {
    for (&info_queues) |*q| if (q.used) {
        if (std.mem.indexOfScalar(dc.D3D12_MESSAGE_ID, q.denied[0..q.denied_count], id) != null) continue;
        q.messages[q.count] = .{ .severity = severity, .text = text };
        q.count += 1;
    };
}

/// Whether nothing the fake made is alive and nothing broke a rule.
pub fn expectNothingLive() !void {
    const t = std.testing;
    inline for (.{ "live_libraries", "live_factories", "live_adapters", "live_devices", "live_queues", "live_fences", "live_allocators", "live_lists", "live_info_queues", "live_dxgi_info_queues", "live_events", "live_swapchains", "live_resources", "live_descriptor_heaps", "live_heaps", "live_blobs", "live_root_signatures", "live_pipelines", "live_query_heaps", "live_command_signatures" }) |f| {
        t.expectEqual(@as(i32, 0), @field(seen, f)) catch |e| {
            std.debug.print("fake_d3d12: {s} = {d}\n", .{ f, @field(seen, f) });
            return e;
        };
    }
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
}

test "the fake counts a list closed with an occlusion query still open as a violation" {
    reset(.{});
    defer reset(.{});
    query_heaps[0] = .{ .used = true, .count = 2, .occlusion = true };
    lists[0] = .{ .used = true };
    const l = &lists[0];
    beginQuery(&l.com, &query_heaps[0].com, dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION, 0);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    _ = listClose(&l.com);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    // One that ended its query closes cleanly.
    lists[1] = .{ .used = true };
    beginQuery(&lists[1].com, &query_heaps[0].com, dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION, 0);
    endQuery(&lists[1].com, &query_heaps[0].com, dc.D3D12_QUERY_TYPE_BINARY_OCCLUSION, 0);
    _ = listClose(&lists[1].com);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
}

test "the fake counts a dispatch after a root signature change that took the immediates with it, until they are set again" {
    reset(.{});
    defer reset(.{});
    // Two signatures with the immediates (register b1) as root parameter 0, and a compute pipeline over each.
    for (0..2) |i| {
        roots[i] = .{ .used = true, .count = 1 };
        roots[i].params[0] = .{ .constants = 4, .register = 1 };
        pipelines[i] = .{ .used = true, .root = i };
    }
    const words = [4]u32{ 1, 2, 3, 4 };
    lists[0] = .{ .used = true };
    const l = &lists[0];
    setComputeRoot(&l.com, &roots[0].com);
    setPipelineState(&l.com, &pipelines[0].com);
    dispatch(&l.com, 1, 1, 1);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    setComputeConstants(&l.com, 0, 2, &words, 0);
    dispatch(&l.com, 1, 1, 1);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    // The same signature again keeps them; another forgets them.
    setComputeRoot(&l.com, &roots[0].com);
    dispatch(&l.com, 1, 1, 1);
    try std.testing.expectEqual(@as(u32, 0), gpu.log.violations);
    setComputeRoot(&l.com, &roots[1].com);
    setPipelineState(&l.com, &pipelines[1].com);
    dispatch(&l.com, 1, 1, 1);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    setComputeConstants(&l.com, 0, 4, &words, 0);
    dispatch(&l.com, 1, 1, 1);
    try std.testing.expectEqual(@as(u32, 1), gpu.log.violations);
    gpu.log.violations = 0;
}
